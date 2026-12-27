# Native direction

## Director overview and compact toolbar

Apple M4 Max, Debug, three neutral PNG fixtures. The isolated app has
LoupeContextEditor enabled. Run the photo transition bench with
`--director-toolbar`, then `--context-sidebar --direction-controls`.
The editor button opens a sheet directly at 1440 and 850 pt. The visible
toolbar item retained priority selection and profile at all three widths.
At 850 pt the item measured 324 × 24 pt and the sliders moved to Overview.
Slider tracks measured 108 × 24 pt at 1440 and 74 × 24 pt at 1200.
The bench selected Wow and returned to the default at each width.

| Main-thread CPU in ms | First | Second | Third |
| --- | ---: | ---: | ---: |
| Detail, 1440 pt | 0.40 | 0.25 | 0.26 |
| Creativity, 1440 pt | 0.33 | 0.29 | 0.24 |
| Detail, 1200 pt | 0.46 | 0.29 | 0.26 |
| Creativity, 1200 pt | 0.37 | 0.26 | 0.28 |
| Collage page | 13.52 | 3.90 | 3.79 |
| Open editor from sidebar | 242.60 | 122.25 | 135.56 |
| Return to Overview from Techniques | 3.89 | 4.81 | 3.84 |
| Change camera | 0.019 | 0.026 | 0.016 |

The sidebar times include dispatch and synchronous sidebar layout. Sheet
presentation animation, subsequent sheet layout and background planning
are excluded. Intel hardware and physical controller input remain unmeasured.

## Earlier director toolbar and manual travel

Apple M4 Max, arm64 Debug. Run the isolated photo transition bench with
three local fixtures and a fresh preference suite for each run. With
`--director-toolbar` the inline labels, percentages, profile and edit
button remained visible at 1440 and 1200 points. At 1440 the two sliders
measure 124 × 24 pt each. At 1200 they measure 90 × 24 pt. The old sliders
were 100 × 12 pt in both cases. Below 1180 points the Director button
presents vertically stacked controls. At 850 points the popover measured
352 points across. The longer inline tracks start at 1360 points.
Slider measurements include action dispatch and the synchronous part of
the change, excluding asynchronous replanning. Intel is unmeasured.

| Main-thread CPU in ms | First | Second | Third |
| --- | ---: | ---: | ---: |
| Detail, 1440 pt | 0.68 | 0.32 | 0.23 |
| Creativity, 1440 pt | 0.36 | 0.29 | 0.22 |
| Detail, 1200 pt after resize | 0.74 | 0.39 | 0.47 |
| Creativity, 1200 pt after resize | 0.49 | 0.40 | 0.42 |

With `--context-audit --manual-scroll`, count transition requests during
four manual steps and four precise travel inputs on a three-file playlist.
The probe uses the same canvas entry points as the input handler. It does
not synthesize physical mouse events. The configured dissolve is 240 ms.

| Mode | Steps before → after | Precise before → after |
| --- | ---: | ---: |
| Sequence | 4 → 0 | 4 → 0 |
| Story | 4 → 0 | 0 → 0 |

The separate `--context-audit --context-study` run checked reversal and
settled geometry at 6144 × 3456. No planned frame changed during
refinement. The zero baseline for precise Story travel on this fixture
does not exercise every possible adjacent boundary.

## Native visual features and policy editor

M4 Max, macOS 26, Debug. A local run on 16 cached JPEGs, one encode
at a time, measured 3.116 s on first invocation and 47.6 ms mean for the
remaining 15, including decode, preprocessing and quantization. Mean cosine
similarity against the laboratory outputs was 0.99966 for the full frame
and 0.99686 for regional tokens. These are numerical checks. They do not
assess editing quality. A separate isolated store populated from one cached
JPEG returned a 512-component scene and a 384-component regional vector
after a passive visit. No original file was present.

The serial worker retains only one JPEG in inference and releases model
instances after a quiet interval. Each disk record has 99,328 payload bytes
(1,024 for the frame plus 98,304 regional). The 4,800-entry cap holds about
455 MiB of payload plus SQLite overhead. Evict 128 records together and scan
at most 4,600 from the visited position to leave headroom. Older sets may
need recomputation. Changing model weights requires a new cache generation.

With fixed laboratory feature inputs and subject boxes, the same imported
profile at detail 100 and creativity 75 produced 788 steps without vectors
and 792 with vectors. The comparator found differences around 43 of 290
anchors, retaining all 290 sources. This compares the native planner with
and without precomputed evidence. It excludes cache warming. A separate
90-plan control sweep reported zero invalid references or order reversals.

| Main-thread CPU, ms in the real editor | First | Return 1 | Return 2 |
| --- | ---: | ---: | ---: |
| Open sheet | 226.02 | 75.68 | 76.28 |
| Adjust technique weight | 0.07 | 0.06 | 0.07 |

The control measurement excludes the asynchronous preview. Intel hardware
was unavailable. Run the sidebar command below to repeat.

## Earlier directed configuration

Directed is the default for users without an explicit choice. The existing detail
band supplies the initial detail, and creativity starts at 90 unless saved. These
measurements use maximum settings so they can be compared with the preview below.

| Measure | Editorial, shared | Directed, shared | Directed, cached | Directed, refreshed |
| --- | ---: | ---: | ---: | ---: |
| Photos shown | 290 | 290 | 290 | 290 |
| Steps | 653 | 799 | 562 | 803 |
| Close photos with two or more partner sets | 32 | 65 | 57 | 62 |
| Close photos shown once | 28 | 1 | 13 | 1 |
| Consecutive similar views | 13 | 13 | 5 | 10 |
| Steps continuing a layout past three | 88 | 21 | 9 | 26 |
| Potential partial crops | 61 | 50 | 59 | 69 |
| Potential face cuts | 2 | 3 | 27 | 5 |

The refreshed replay filled the 124 missing entries in memory from local previews.
The application schedules missing detection when visiting folders. The replay
did not write to the catalog. No oval inset qualified in the shared 6K run.
The longest additional planning pass observed across the six shared drafts was
22.7 ms off the main thread. Changing the first, middle, insertion, missing and
shift conditions below changed 40, 33, 63, 24 and 6 anchors respectively.
Middle removals and insertions still affect more anchors than Editorial.

| Main-thread CPU, ms on M4 Max, Debug | First visit | Return 1 | Return 2 |
| --- | ---: | ---: | ---: |
| Enter Collage | 16.39 | 5.36 | 4.42 |
| Enable Directed | 6.51 | 8.70 | 5.13 |
| Change detail | 1.17 | 1.47 | 1.19 |
| Change creativity | 1.19 | 1.10 | 0.85 |
| Change weight | 1.55 | 1.33 | 1.51 |
| Return to Editorial | 4.30 | 8.68 | 5.27 |

## Earlier preview baseline

### Method

Apple M4 Max, arm64, macOS 26 deployment target. A local read-only replay linked the
Debug planning objects and projected the resulting scenes at 6144 × 3456. Six folders
contained 29, 13, 20, 26, 71 and 131 photos. These are development measurements on one
catalog. No catalog, model configuration or image fixtures are required by the unit tests.

Compare Editorial at Study with Experimental at 100% detail and 100% creativity,
inherited priority and automatic panels. Replay each once with ordinary cached
subjects (166 photos with regions) and once with shared subject annotations (283).
The second condition isolates the planner from differences in index coverage.
The editor does not read extra annotations at runtime.

### Outcomes

| Measure | Cached Editorial | Cached Experimental | Shared Editorial | Shared Experimental |
| --- | ---: | ---: | ---: | ---: |
| Photos shown | 290 | 290 | 290 | 290 |
| Steps | 466 | 542 | 653 | 751 |
| Close photos with two or more partner sets | 25 | 57 | 32 | 64 |
| Close photos shown once | 37 | 14 | 28 | 3 |
| Consecutive similar views | 3 | 5 | 13 | 13 |
| Steps continuing a layout past three | 46 | 10 | 88 | 17 |
| Potential partial crops | 59 | 61 | 61 | 53 |
| Potential face cuts | 27 | 27 | 2 | 1 |

The 87 close photos were classified independently by subject area or a prominent
combination. Different crops with the same partners count once. Partial crops count
steps with a substantial region showing 30–70% of its box. These are warnings, not
human ratings. With the same targeted comparisons, using the full profile zoom
instead of a 1.4× ceiling yielded 71 warnings on shared annotations and 72 on cached
annotations. Retain the lower ceiling for comparison partners. Existing close views
keep fit, subject to manual overrides and the presentation path.

| Changed anchors on shared annotations | Editorial | Experimental |
| --- | ---: | ---: |
| Remove first | 106 | 38 |
| Remove middle | 27 | 28 |
| Reinsert in first third | 53 | 57 |
| Drop middle annotations | 38 | 19 |
| Shift boxes horizontally by ±0.3% of width | 29 | 7 |

Compare surviving anchors by page count, mask, ordered sources, slot IoU over
0.94 and crop IoU over 0.90. Changes in the number of preceding steps previously
flipped zoom parity on unrelated frames. Experimental now selects close framing
from the shot and the explicit variation. The bounded history uses the original
draft to avoid propagating a changed winner. Keep the feature optional while
insertions, partial crops and repeat counts still regress in some conditions.

The extra pass operates on existing metadata. It does not decode files, load a
model or request scans. Window uses its current width and existing five-anchor
blocks. Story uses at most the largest current context width (11). Extending the
history beyond this would require new timing and stability measurements.

## Reproduction

Run SequenceDirectionTests and DirectorStabilityTests. For the native panel,
run a Debug bundle with isolated config and preferences and the arguments below.
The benchmark uses a real AppKit window and measures main-thread CPU including
layout via CLOCK_THREAD_CPUTIME_ID.

```
--photo-transition-bench --context-sidebar --direction-controls a.jpg b.jpg c.png
```

The Story sweep uses detail 0, 30, 60, 80 and 100 crossed with creativity 0, 50 and
100 in each folder. All 90 plans retained every source and its anchor order.
The Window replay covered all 290 anchors at width 11. The replay reports planned
geometry. It does not measure disk latency, Metal presentation or Intel performance.

## Preview measurements

| Main-thread CPU, ms | First visit | Return 1 | Return 2 |
| --- | ---: | ---: | ---: |
| Enter Collage | 15.75 | 3.63 | 3.64 |
| Enable Experimental | 5.81 | 6.90 | 3.51 |
| Change detail | 1.03 | 0.88 | 0.83 |
| Change creativity | 0.85 | 0.77 | 0.74 |
| Change weight | 1.06 | 1.05 | 0.99 |
| Return to Editorial | 3.52 | 6.68 | 3.35 |

A separate pass over the ready draft took 1.97, 0.95, 0.97, 0.72, 5.91 and
9.88 ms wall time in folder order. These are single observations of the additional
pass, excluding metadata preparation, baseline planning and rendering. Larger
collections and cold startup still need end-to-end measurement.

## Full-size coverage and profile editor

On Apple M4 Max, arm64 Debug, the isolated photo transition bench used three
local fixtures. With `--context-audit --manual-scroll` the displayed lead
matched both status surfaces on forward and reverse wheel steps in Sequence
and Story. Wheel and trackpad input started zero transitions. The toolbar
bench passed at 850, 1200 and 1440 points. With `--context-sidebar
--direction-controls`, main-thread CPU milliseconds for the profile sheet
were as follows (no active preview, CLOCK_THREAD_CPUTIME_ID).

| Action | First | Return 1 | Return 2 |
| --- | ---: | ---: | ---: |
| Open profile | 69.13 | 59.83 | 66.88 |
| Select techniques, action only | 0.06 | 0.06 | 0.06 |
| Change technique weight | 0.04 | 0.03 | 0.02 |

An offline Story replay at 6144 × 3456, automatic panels, maximum depth
and creativity, with 38 annotated photos, went from 116 to 195 steps.
Single-panel steps rose from 27 to 99. All 38 leads received a single-panel
view. 54 additional detail views covered 37 distinct photos. No three
consecutive single-panel steps shared a lead. At depth 50 the same input
remained at 113 steps. These are planning counts, not a visual quality score.
At 1920 × 1080 all 38 had a detail view. On a separate 131-photo low-resolution
set, the source-pixel and crop loss check rejected all 124 eligible sources
at 6K. At 1080p 78 received a solo detail. No Intel measurement in this pass.

## Automatic zoom and window boundaries

On Apple M4 Max, arm64 Debug, the isolated toolbar, sidebar and manual-travel
benches passed. Opening the profile with its two zoom controls took 257.38,
110.20 and 98.73 ms main-thread CPU during concurrent builds. No Intel run.
The offline Sequence replay used seven sets (328 sources), maximum detail,
a 6144 × 3456 projection and cached metadata. Before and after counts
were 1443 and 1429 steps. Fifty adjacent pairs still shared source IDs
and had similar or unspecified explicit crops. None matched the final
duplicate predicate. Different lens targets, layouts and intentional
transitions can share sources. The replay does not compare rendered pixels.

Synthetic cases include an identical three-panel stop across anchors 5
and 6, two distinct lenses which coincide at the constrained display scale,
a 3× requested enlargement with no native probe, and a high-contrast edge
with bright and dark halos. These are regression fixtures. The automatic
pixel budgets are heuristic, not a calibrated model of viewing distance.

## Director camera and profile table

Apple M4 Max, arm64 Debug, three rounds of the isolated
`--context-sidebar --direction-controls` bench. Main-thread CPU in ms
including action dispatch and host layout. No Intel measurement.

| Action | First | Second | Third |
| --- | ---: | ---: | ---: |
| Open profile | 259.43 | 119.86 | 117.60 |
| Switch to techniques | 0.35 | 0.26 | 0.25 |
| Change technique weight | 0.15 | 0.10 | 0.11 |
| Switch to Cinema | 4.71 | 4.56 | 4.94 |
| Change camera mode | 0.02 | 0.02 | 0.02 |

With `--director-motion`, use the normal window clock and a deterministic
subject on a 6144 × 4096 photo. Submitted normalized width went from
1.031 to 0.978 to 0.927 in Sequence and 1.031 to 0.976 to 0.925 in Story.
A 90 ms pause with forced refresh preserved the exact rectangle in both.
Manual travel left both clocks stopped. A separate two-subject test checks
both rests, aspect and intermediate bounds over 101 samples.

Offline planning estimate at maximum detail, Explore, 6144 × 3456.
Seven sets, 328 sources. Use explicit page crops or fitted frames in their
absence, with no live native probes. Of 371 directed solo pages in Sequence,
62 had a move and 18 had a second target. Story had 67 and 19 of 403.
Three sets lacked targets and a fourth had low resolution. The first
high-resolution set alone produced 40 moves including 16 second targets
in 62 solo pages in Sequence. These are candidate counts, not a visual
assessment or measurements of live playback frequency.
