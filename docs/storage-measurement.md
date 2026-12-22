# Local library contention measurement

Run the synthetic benchmark from a development build.

```sh
ANTHOLOGY_LIBRARY_TIMINGS=1 ANTHOLOGY_MCP_BENCHMARK=1 \
  build/tests/test-mcp build/src/anthology
```

The optional timing flag writes the worker, fixed operation name, queue wait, transaction elapsed time and worker thread CPU time to stderr. Durations are in microseconds. A negative `cpu_us` means the thread CPU clock was unavailable. See the [MCP scaling measurements](mcp.md#scaling-and-cancellation) for a comparison. The output contains no queries, titles, media IDs, paths, or account data. Execution includes transaction setup and commit or rollback. Queue wait is measured from submission to the owning worker until that worker begins execution.

The fixture creates a temporary 10,000-track playlist and 10,000 download requests. In each of seven rounds, it queues an empty incoming sync exchange, a 100-entry mirror refresh, a reconciliation of the existing downloads, and a playback checkpoint. It reads an MCP playlist page, searches the local library, and reads the first downloads page while those operations run. A separate fixture pass measures the playlist and search while a local test double simulates a slow provider request.

Both builds used the same development host and workload. The `0898511` baseline included timing probes and the benchmark fixture. The baseline’s downloads-list measurement runs its original full list query and per-job lookups. Its sync polls reached the existing five-second SQLite deadline in all seven rounds. The baseline harness recorded those interruptions and continued sampling. All seven polls completed after the change.

| End-to-end p95 | 0898511 (ms) | Updated (ms) |
| --- | ---: | ---: |
| Playlist page with simulated provider work | 0.68 | 0.55 |
| Local search with simulated provider work | 18.81 | 18.32 |
| Playlist page during concurrent library work | 7934.48 | 1.10 |
| Local search during concurrent library work | 29.75 | 26.87 |
| Initial downloads list during concurrent library work | 3447.60 | 0.22 |

| Concurrent operation | Before queue / execution (ms) | After queue / execution (ms) |
| --- | ---: | ---: |
| Sync poll | 0.06 / 5001.66 (deadline) | 0.01 / 97.49 |
| Playlist refresh | 5001.68 / 26.06 | 97.51 / 23.58 |
| Download reconciliation | 5027.45 / 2905.05 | 120.68 / 26.56 |
| Playback checkpoint | 7931.06 / 0.71 | 147.06 / 0.52 |
| Playlist page | 7931.67 / 0.50 | 0.01 / 0.83 |
| Local search | 0.01 / 29.48 | 0.01 / 26.69 |
| Initial downloads list | 0.07 / 3447.59 | 0.01 / 0.20 |

The transaction table reports the p95 independently for each duration. The initial download page contains 50 visible records and a lookahead record. The reader handles short committed snapshots while the writer continues using immediate transactions and full synchronous durability. The sync comparison uses empty inbound batches alongside other library operations.

## MCP playback and permission changes

See the [repeat MCP benchmark](mcp.md#10000-track-measurements) for three additional runs, concurrent client coverage and multilingual substring search costs.

The benchmark now ends with an adjacent move and undo of the same occurrence near the end of the synced 10,000-entry playlist. It checks the restored occurrence ID. This additional probe ran on both versions. The baseline used the source from `7e84d10` with just this extra measurement in the test harness. Three runs of each development build used fresh temporary libraries on the same host in order A, B, B, A, B, A. A was the baseline. The table shows median and range across runs, in milliseconds. The first five rows summarize per-run p95 values, with 35 samples each for ordinary calls and seven for concurrent calls. The final row measures one pair per run.

| Operation | Baseline median (range) | Updated median (range) |
| --- | ---: | ---: |
| Playlist page | 0.59 (0.54–0.71) | 0.55 (0.53–0.71) |
| Local search | 21.02 (20.72–25.65) | 10.39 (10.21–10.79) |
| Cached provider | 0.09 (0.08–0.27) | 0.11 (0.08–0.13) |
| Concurrent playlist page | 0.94 (0.90–1.13) | 0.92 (0.90–0.93) |
| Concurrent local search | 33.97 (33.55–37.79) | 24.04 (23.43–24.28) |
| Adjacent move and undo | 4244.39 (4211.65–5967.24) | 1.32 (1.25–1.56) |

The local search scans title and credit strings. ASCII labels now skip two Unicode normalization passes before and after case folding. The fixture uses ASCII track names, so the improvement will vary for multilingual collections. The existing Unicode path still handles non-ASCII strings. History and download permissions filter membership before ranking and pagination.

An adjacent playlist move previously loaded every occurrence twice and rewrote the entire list. It now exchanges two indexed ordinals in a single library transaction and updates only the corresponding entries and parent revision. The run-to-run ranges for page reads and warm provider cache hits overlap. The simulated cold provider delay stayed near 2.5 seconds and the fixture verified one provider call per run.
