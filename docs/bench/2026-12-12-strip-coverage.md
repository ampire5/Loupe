# Filmstrip viewing coverage

Apple M4 Max, macOS 27.2.1, arm64 debug. Run
`.build/debug/Loupe --strip-coverage-bench FIRST.png LAST.png`
with two local photos. The 1050 × 720-point viewer uses these photos at the edges of an ordered
list, with generated file identities between them. The history database is local. List setup is
outside the timed interval. The benchmark measures main-thread CPU for showing the strip
with `CLOCK_THREAD_CPUTIME_ID`, and wall time until the coverage read is complete.

| Files | First show CPU (ms) | Return CPU (ms) | First coverage ready (ms) |
| ---: | ---: | ---: | ---: |
| 1 | 1.71 | 0.90–2.04 | 7 |
| 100 | 3.37 | 1.64–2.44 | 3 |
| 12,000 | 3.85 | 2.15–3.04 | 100 |
| 100,000 | 7.09 | 6.00–7.04 | 840 |

With 80,002 recorded views in the 100,000-position list, revealing the map used 12.05 ms of
main-thread CPU and successive history slices finished in 1.20 s. Returning to a populated map
reuses its bins. A source change while work is in flight must replace that map and suppress the
old result.

The workload checks floating and beside placements, disabling coverage, a readable photo in an
unlistable directory, dragging to the last file, plain and modified Escape during a drag, held
Escape, competing scroll, and cancellation when tab overview opens. The synthetic events take
the native window route. The benchmark also moves a viewed file away and reuses its old path,
checking that the new file is unviewed. Intel, VoiceOver and physical device checks remain open.
