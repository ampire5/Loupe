# Zoom Lab 6.9.2 native input checks

Apple M4 Max, 14 physical cores, macOS 27.3, arm64 Release, isolated configuration.
These are event delivery and navigation probes in a visible window. They use local
synthetic JPEGs and AppKit events. They do not measure panel latency, input-device
firmware, or access to large originals on network storage.

Run the lab app with `--native-folder-bench` on an active display. Run each
environment switch separately. A normal run with none of the switches still
exercises the two-window path, grid, viewer, tabs, PDF and web collections.

| Switch | Workload | Required result |
| --- | --- | --- |
| `LOUPE_RAPID_PAIRS=1` | Four successive clicks 60, 100 or 140 ms apart. At 100 ms the last click moves 5 pt. | The same viewport, selection and scroll position return after the fourth click. |
| `LOUPE_CHAPTER_BENCH=1` | Folders with 260 and 3 JPEGs. Enter and leave overview, reverse at the edge, then move in both directions. | Preview samples come from the catalog. Reversing leaves the location unchanged. Both destination grids present. |
| `LOUPE_RMB_PROBE=1` | Right press, 40 vertical drag events 3 pt apart, release. | The scale increases and the photo remains open. |

Before routing continued mouse sequences to the active canvas, the 60 ms
series could leave the viewer open after click four. A counter change alone
did not fix the failure. After routing, all three series returned to the grid.
One intermediate run measured 24.31, 16.42 and 20.65 ms of main-thread CPU
on click two and 5.82, 11.01 and 11.38 ms on click four. Each CPU measurement
includes mouse down and up. Waiting for the next frame is outside this timing.

On the same build, right-button zoom event CPU including press and release
was 1.48 ms median, 2.38 ms at sorted index 39 of 42, 2.98 ms maximum.
The cold chapter run with no thumbnail database passed both directions.
The ten direct input calls used 0.024 to 0.392 ms each. The final probe
adds a temporary catalog to check the warm path.

The chapter sample window is one row, at most six JPEGs. The probe covers
a three-image neighbor. It does not establish that six is optimal. The cap
prevents speculative work proportional to the number of files. The atlas
uses its normal upload lanes, cache and per-frame decode budget. Each gesture
uses a single sibling lookup and serial preview reads. A fast release waits
at most 650 ms for a missing target before reverting. Momentum cannot start
a new chapter. A reversal, tab change or new listing discards the pending work.

## Final release observations

The warm run retrieved all three catalog images, reversed without changing
the original scroll offset and navigated in both directions. Ten scroll input
calls took 0.031–0.414 ms of main-thread CPU. The probe feeds five 45 ms
steps and checks completion by polling, so its end-to-end elapsed time is
not the per-frame input cost. The final zoom probe measured 1.37 ms median
and 2.58 ms p95 for event handling, with a 3.18 ms maximum.

Across the fast click traces, 47 recorded consecutive presentation intervals
were 16.7 ms at display precision. In a separate full run without a concurrent
build, the first three ordinary opens and returns yielded 94 intervals.
Median and p95 were 16.7 ms. Two first-to-second frame gaps on return were
50 ms. In the inspected gap GPU work completed for both intervening drawables,
but the presentation trace had no positive presentation timestamp for either.
First visible opening frames arrived in 88–108 ms in that run. The issue is
not proven to be a GPU throughput bottleneck. Two earlier attempts timed out
while waiting for window focus. Report failed runs separately from frame gaps.
