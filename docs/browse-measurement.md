# Remote browse measurement

The benchmark opens the remote search view at 1,000 × 760 on headless Wayland with software OpenGL. A single synthetic response supplies the video results without artwork. Each number is the median of three fresh debug-build processes for that result count. The same fixture ran against `0898511` and the final virtualized browse view.

```sh
for results in 200 1000 3000; do
  GDK_BACKEND=wayland build/tests/test-browse --benchmark "$results"
done
```

| Results | Added widgets before → after | Added RSS before → after (MiB) | Main-thread CPU before → after (ms) | Search submit CPU before → after (ms) |
| ---: | ---: | ---: | ---: | ---: |
| 200 | 13,604 → 1,222 | 67.32 → 22.91 | 169.91 → 51.18 | 76.39 → 1.31 |
| 1,000 | 68,004 → 1,684 | 263.84 → 24.33 | 896.15 → 59.12 | 451.34 → 7.16 |
| 3,000 | 204,004 → 1,684 | 738.30 → 25.52 | 2,091.55 → 67.86 | 1,116.61 → 19.60 |

Widget and resident memory measurements subtract the mapped empty search view. Main-thread CPU uses `CLOCK_THREAD_CPUTIME_ID` from search submission through a 500 ms layout window. Submit CPU samples the same clock at the end of the search response handler. The audit's pre-render sample used a different measurement boundary.
