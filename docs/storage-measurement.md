# Local library contention measurement

Run the synthetic benchmark from a development build.

```sh
ANTHOLOGY_LIBRARY_TIMINGS=1 ANTHOLOGY_MCP_BENCHMARK=1 \
  build/tests/test-mcp build/src/anthology
```

The optional timing flag writes worker, fixed operation name, queue wait, and transaction execution time to stderr. The output contains no queries, titles, media IDs, paths, or account data. Execution includes transaction setup and commit or rollback. Queue wait is measured from submission to the owning worker until that worker begins execution.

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
