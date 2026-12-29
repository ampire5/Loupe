# Native grid preparation

## Wheel delivery, 2026-12-25

MouseService's TB900 measurements (`docs/tb900.md` in that repository)
recorded 52 discrete reports over 1.224 s, with accelerated fixed-point
deltas reaching 12.45. An application-wide Discrete rule with two reports
per step and a one-line output would deliver only 26 one-line events for
that trace. Native mode delivers all 52 original events to scrolling views.
The two-report navigation step is applied at the photo and PDF views.

`PhotoWheelInputTests` replays native marked, unmarked and precise events,
including reversal. The expected two-report step count and the original
scroll delta are preserved. This checks input delivery, not render latency;
the physical-wheel trace has not been rerun with the new build.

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

## Square scrolling and hover

Apple M4 Max, macOS 27.3, arm64 debug, 1040 × 720 window, approximately
60 Hz presentation. Run the lab bundle in an isolated configuration with
`--native-folder-bench --grid-scroll-probe --grid-hover-probe`. The fixture
uses 260 synthetic 1600 × 1067 JPEGs on local storage. Each run consists of
four one-second linear sweeps, alternating down and up. Gaps use presented
frames. The table reports the highest per-sweep p95 and maximum gap, total
presentations, mean cumulative main-thread CPU and GPU times per 1.1 s
observation, and largest end-of-sweep atlas snapshot.

| Build | Frames | p95 ms | Max ms | CPU ms | GPU ms | Atlas MiB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Original, metadata always visible | 222 | 16.67 | 50.00 | 144.20 | 12.13 | 47.91 |
| Shared renderer, hover metadata | 222 | 16.67 | 50.00 | 133.60 | 10.47 | 47.96 |
| Skip empty history | 222 | 16.67 | 50.00 | 121.31 | 10.42 | 47.96 |
| Final, shared arrow navigation | 222 | 16.67 | 66.67 | 175.60 | 10.73 | 47.96 |
| Final, auxiliary window A | 222 | 16.67 | 50.00 | 191.30 | 10.41 | 47.96 |
| Final, auxiliary window B | 221 | 16.67 | 50.00 | 170.64 | 10.97 | 47.96 |
| Final, main window repeat | 221 | 16.67 | 50.00 | 181.43 | 10.43 | 47.96 |

A sample of the intermediate build showed file existence checks under
`Native55.tick → demand55 → FolderBrowserSource.showHistory → quicklyStandardized`
for the temporary path. Empty history now returns before normalization.
Final CPU totals exceed the single baseline despite stable p95 gaps. The
measurements do not isolate the cause or demonstrate an overall speedup.
Test release builds on Intel and network folders separately.

In the key window the hover probe presented 10 frames, stopped at rest and
cancelled on scroll. Auxiliary windows without key focus are excluded from
hover checks. A concurrent run without presented frames was discarded.
The navigation probe passed three rounds of 36 interruptions before the
arrow-key routing move. The tab resize probe recorded zero scroll jumps
over 384 actions. Main-thread CPU p95 was 0.179 ms and maximum 9.336 ms.
Cycle time including yield reached 234.78 ms with p95 7.33 ms. Mount p95
was 0.744 ms.

## History lookup during scrolling

An earlier 1 ms sample of the square scroll fixture showed
`Native55.tick → demand55 → showHistory → quicklyStandardized` reaching
file existence checks. Skipping empty history still left the same loop
when dates existed. FileViewHistory returns dates keyed by original
listing URLs. Live view updates now use the matching entry URL too, so
the viewport can merge both maps directly. Source validation still
checks the active folder once per request.

Apple M4 Max, macOS 27.3, Swift 6 optimized standalone replay. Time 300
iterations of the old loop and `FolderBrowserSource.listedDates` using
CLOCK_THREAD_CPUTIME_ID. Use 96 synthetic file URLs with explicit file
hints, persisted dates for the first 48 and newer dates for the last 60.
The old loop gets normalized change keys, the new loop gets listing
keys. Assert identical output before timing.

| Path prefix | Old median / p95 CPU ms | New median / p95 CPU ms |
| --- | ---: | ---: |
| /private/tmp | 0.347 / 0.455 | 0.030 / 0.033 |
| /Media | 0.067 / 0.070 | 0.036 / 0.037 |

This isolates date lookup. It does not measure end-to-end latency or
explain the first sweep's 50 ms presentation gap.

## Motion checks

Run the debug lab bundle on an active display with Reduce Motion off and
`--native-folder-bench --grid-scroll-probe --grid-motion-stall`.
After the regular sweeps, the probe inserts a 45 ms main-thread stall in
each direction and requires a new moving sample both sampled and presented
inside that interval. It checks monotonic travel, final clip alignment,
idle presentation and interruption by an immediate jump. Use
`--grid-hover-probe` with a key window for mouse input.

HomeScreenKit's GridTranslationTests also renders into an offscreen Metal
target at 2×. A 64 pt translation of a prepared three-row scene in either
direction must match a fresh layout within one channel level. A textured
card sampled at two times must change crop and settle on the static crop.
These checks work without a visible window and cannot establish display
cadence.
