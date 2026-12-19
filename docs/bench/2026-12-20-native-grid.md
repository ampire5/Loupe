# Native grid preparation

Apple M4 Max, arm64 debug build. Run the lab bundle with a disposable
`LOUPE_CONFIG_DIR` and `--native-folder-bench --grid-cell-probe`. The fixture
creates 260 JPEG files. It times 800 main-thread passes over 96 resident
identities with square tiles, overlay names and metadata, yielding between
passes. The clock is CLOCK_THREAD_CPUTIME_ID. Demand and waiting for the
display are outside the timed region.

| Preparation of 96 cards | Median CPU ms | p95 CPU ms |
| --- | ---: | ---: |
| Dictionary per card, including unused detail | 0.622 | 0.752 |
| Native state and inline badges | 0.458 | 0.492 |

In the 1 ms sample, 53 samples under cell55 were attributed to the old
card dictionary call, including 22 at its return expression. Inline badges
replace the detail line, so the renderer now skips building that string.
The result measures the CPU work of cell preparation only. The atlas, GPU,
frame pacing, Intel hardware and other layouts need separate measurements.

The former slot patch queue waited at least 3 ms before marking a frame dirty.
Its consumer discarded the slot set. The native display link now coalesces
resident changes itself. The removed delay is a scheduling change and is
excluded from the table. Actual presentation depends on the display deadline.
