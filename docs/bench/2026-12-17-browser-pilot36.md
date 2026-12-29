# Pilot 31–36 measurements

Apple M4 Max, Xcode 27.3, Debug, local persistent catalog, 10,000 synthetic local JPEG
entries using hard links. Same [method and milestones as Pilot 30](2026-12-17-browser-optimization.md).
Three launches each with three returns per launch, varying order. Four additional
launches for the final provisional-index change were performed later. All timing
logs in the table reported visible at selection. Medians in ms. Native and WebKit
have different picture readiness signals. No measurement here is a display timestamp.

| Milestone | Native | 30 | 32 | 33 | 34 | 36 |
|---|---:|---:|---:|---:|---:|---:|
| First dispatch | 111.50 | 84.40 | 70.93 | 74.41 | 75.78 | 70.68 |
| Listing and visible IDs | 380.25 | 403.79 | 367.85 | 382.78 | 395.06 | 386.39 |
| First selected picture | 475.25 | 484.86 | 447.30 | 463.25 | 621.37 | 411.32 |
| Main CPU to first picture | 273.45 | 204.32 | 196.61 | 189.22 | 196.54 | 150.56 |
| Return dispatch | 21.15 | 44.03 | 41.99 | 7.31 | 7.99 | 8.61 |
| Return selected picture | 278.56 | 197.96 | 200.32 | 173.23 | 174.42 | 172.75 |
| Return main CPU to picture | 44.64 | 81.23 | 77.36 | 41.46 | 43.61 | 45.94 |
| Jump to bottom IDs on return | 1.51 | 1.64 | 1.60 | 1.53 | 1.46 | 1.45 |
| Jump to last picture on return | — | 25.58 | 26.62 | 24.73 | 24.93 | 25.09 |
| Jump to first picture on return | — | 21.72 | 21.26 | 21.34 | 21.19 | 20.76 |

32 shares a single lazy mount snapshot across each breadcrumb refresh. 33 pairs the last two
complete snapshots with indexes so a trip to a sibling and back needs no synchronous
index rebuild. The limit reflects the two working directories in this replay. Earlier
listings still restore with a rebuild. 34 reuses geometry between layouts and avoids
label writes on image-only patches. It showed little difference on disjoint jumps.
35 added diagnostics. 36 prepares the provisional catalog index concurrently and rechecks
cancellation and the admission gate before publication. First-picture times ranged
from 400 to 474 ms on the four final launches. Small samples and the slower 34
runs preclude a worst-case latency claim.

## Profile and stress

Time Profiler, xctrace show on Main Thread and triage --style hangs. Final recording
reported an occluded window. Treat the following as diagnostic counts only.
Main thread inclusive sample weight was 717 ms across the run, compared with 901 ms
in the earlier Pilot 30 recording. Header refresh went from 72 to 28 ms, remember
109 to 2 ms, sendRequest 24 to 1 ms. All three functions had zero leaf samples.
No hangs were reported. A frame deadline can be missed without a recorded hang.

LOUPE_STRESS=scroll drives three passes of 100 disjoint jumps with two frame callbacks
per jump. Pilot 35 mounted up to 24 cards, requested up to 32 slots and peaked at
383 KiB of compressed images. Worst two-frame times were 39, 37 and 37 ms. There
were 13 stale updates, zero missing responses and zero reported drops. A separate
LOUPE_COMPARE_SHARE run on a mounted SMB folder of 6,089 entries yielded the first
entries at 728 ms, a picture at 846 ms and a complete listing at 7654 ms.
The network location is supplied privately. No share paths are stored in source.

## Memory investigation

One launch per condition in this diagnostic series. Approximately 100 ms between
samples. Each snapshot sums proc_pid_rusage physical footprint of the isolated
host and all associated WebKit processes, resolved by resource coalition or responsible
PID. Medians of simultaneous totals from seconds 2–11 after the marker. Charges may
overlap. Values in MiB. No inference about leaks from a single run.

| Condition | GPU peak | Simultaneous peak | Settled |
|---|---:|---:|---:|
| 35, visible 1100 × 720 | 423 | 1074 | 285 |
| 35, visible 640 × 480 | 273 | 771 | 212 |
| 35, visible 1100 × 720 with thumbnail painting suppressed | 231 | 811 | 258 |
| 36, occluded | 410 | 829 | 239 |
| 36, ten tabs, occluded, settled after closing nine | 409 | 1896 | 421 |

Pilot 31 was a diagnostic run on the 30 binary. vmmap at 231 MiB GPU footprint
showed 202.5 MiB dirty owned unmapped graphics. Suppressing thumbnail painting
while keeping requests and DOM image loads reduced GPU peak in this experiment.
This implicates graphics surfaces and drawing. It does not identify a specific
allocation or prove a cache leak. Neither reducing the user's window nor hiding images
is a production fix. The GPU peak remains an open issue.

The ten-tab probe uses real NSWindow tabs, explicit visibility notifications and
two reverse passes. The first 9 switches had median 32.41 ms, the next 10 had
median 21.47 ms to an active page with a loaded image. At most 13 processes
were measured together, falling to four after closing nine tabs. The host and GPU
were still above a clean cold start. The occluded run does not establish presentation
latency on an active desktop. See [migration audit](../browser-migration-pilot36.md).

## Final exposed-window verification

A separate visible Pilot 36 launch reached 877 MiB at peak and 284 MiB settled.
The independent GPU peak was 425 MiB. At the total peak, the contributions were
286 MiB host, 424 GPU, 162 WebContent and 5 Networking. The different timing of
host and GPU peaks makes single-run differences unreliable.

Ten visible-window tabs peaked at 2183 MiB across 13 processes. At that moment the
host accounted for 729 MiB, WebContent instances 995, GPU 453 and Networking 6.
The first pass of nine switches took a median 32.21 ms and the second pass of ten
21.84 ms. The maximum was 48.09 ms. After closing nine tabs the group returned to
four processes, with 496 MiB settled. This is 212 MiB above a single-tab run.
Check host allocations over multiple open-close cycles before attributing retention
to the WebKit processes.

The final 300-jump replay again reached 24 DOM cards, 32 slots, 383 KiB encoded,
zero misses and zero drops. 17 stale updates were discarded. Worst two-frame
durations were 40, 43 and 38 ms. The first image was present on return to the top.

An early network replay stopped at 300 cached entries because hasComplete accepts
provisional results. Its completion time is invalid. The Debug network probe now
requires a non-provisional, complete and non-partial listing.
The corrected warm replay observed entries after 275 ms, a picture after 286 ms
and all 6089 verified entries after 469 ms. The much slower first run and warm
replay have different cache states and cannot be used as a speedup ratio.
