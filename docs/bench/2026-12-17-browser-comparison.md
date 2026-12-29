# Browser comparison, Pilot 29

Apple M4 Max, Debug, 1100 × 720 pt. Eight separate app launches in four pairs.
The first and third pairs started with WebKit. The second and fourth started
with the native grid. Each process opened the same folder of 10,000 synthetic
local JPEG entries, then returned three times via the same 100-entry folder.
The persistent catalog and OS caches were warm. The process and in-memory
cache were new on each first visit. The fixture uses hard links to a small set
of images. Results do not characterize network storage or diverse large files.

Median milliseconds across four first visits or twelve returns per browser.
CPU is CLOCK_THREAD_CPUTIME_ID on the main thread, including polling. Elapsed
time is measured from the start of that action. Listing and thumbnail rows
are cumulative from the call to startBrowsing and must not be summed.

| Action | Native elapsed | WebKit elapsed | Native main CPU | WebKit main CPU |
| --- | ---: | ---: | ---: | ---: |
| Create window | 154.92 | 158.33 | 140.96 | 142.76 |
| First folder dispatch | 110.34 | 87.15 | 105.81 | 63.77 |
| First full listing and visible IDs | 386.78 | 458.12 | 244.02 | 225.99 |
| First selected thumbnail | 469.35 | 595.18 | 298.59 | 245.21 |
| Return dispatch | 57.65 | 55.45 | 57.62 | 54.78 |
| Return full listing and visible IDs | 181.29 | 192.73 | 83.11 | 89.06 |
| Return selected thumbnail | 315.10 | 210.16 | 86.60 | 92.06 |
| Right arrow to next selection on return | 1.29 | 1.13 | 1.29 | 0.94 |
| Right arrow to selected image on return | 1.31 | 1.59 | 1.31 | 1.02 |
| Jump to bottom on return | 1.56 | 21.32 | 1.56 | 8.50 |
| Jump back to top on return | 1.65 | 2.44 | 1.65 | 1.06 |

The first selected image was available in 441–478 ms with AppKit and 578–606 ms
with WebKit. On return, ranges were 307–335 ms and 197–228 ms respectively.
WebKit's main-thread cost on the first open was lower, while availability was
later. Returning to a folder improved thumbnail readiness with WebKit.
The next investigation should isolate page startup, initial range delivery
and first JPEG decode. Trace large jumps separately before changing prefetch.

## Interpretation and reproduction

Run the Debug executable with --web-file-bench, LOUPE_COMPARE_PROBE=1,
LOUPE_COMPARE_ONLY=native or direct, LOUPE_CONFIG_DIR set to a disposable
configuration and LOUPE_WEB_PILOT_FIXTURE set to the parent of Long and Roll 001.
See BrowserComparisonBench.swift. Keep the same catalog and run sequentially.
The replay uses a synthetic key-window state. All 32 recorded arrow checkpoints
reported visible windows. The first item is selected before every move.

The listing milestone requires a complete model and a nonempty visible range.
Thumbnail readiness checks selectedCardPicture in AppKit and a loaded image
with nonzero naturalWidth in the DOM. The tests poll these conditions every
10 ms, and sample movement at 1 ms. Native input is dispatched directly and
WebKit input crosses the page bridge. Jumps measure arrival of the destination
ID in viewport demand, which can be updated synchronously in AppKit and via
requestAnimationFrame and IPC in WebKit. A jump is not continuous scrolling.
These observations do not measure display scanout, frame pacing or total CPU.

A separate LOUPE_COMPARE_MEMORY=1 pass sampled phys_footprint one second after
the final round. Both windows were occluded at sampling time. AppKit host
254.30 MiB, WebKit host 166.67 MiB. The WebContent, network and GPU helper
processes were not attributed. Do not use these host-only samples to compare
total memory. Real Intel hardware, network folders and system-wide memory
measurements remain open.
