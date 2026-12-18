# Zoom Lab 6.9

Apple M4 Max, arm64 Release, 60 Hz. Use HomeScreenKit c36886b, lab bundle
flags from the architecture map and a disposable config. Run the active-window
fixture three times with --native-folder-bench and LOUPE_TRACE59=1.
LOUPE_BENCH_PDF optionally adds a user-selected document. Do not commit
fixture paths, documents or trace logs.

## Main thread CPU

CLOCK_THREAD_CPUTIME_ID through synchronous layout, milliseconds.
The pilot and final runs both visited the five categories four times per
launch and switched six times between local folders of 16 and 260 images.

| Action | Pilot median | Final median | Final maximum |
| --- | ---: | ---: | ---: |
| Start category, first visit | 3.15 | 3.77 | 13.56 |
| Start category, repeat | 2.78 | 4.18 | 10.24 |
| Logical overview | 39.08 | 21.15 | 22.78 |
| First folder switch | 16.54 | 20.22 | 25.26 |
| Subsequent folder switch | 38.75 | 29.09 | 38.43 |

A sample of folder switches showed refreshHeader calling mountPoints,
standardizedFileURL and stat on the main thread. The header now reuses a
snapshot fetched off the main thread and refreshed at mount changes.
Both builds include multiple changes. The final sequence adds two windows,
a second Start tab and actual overview suspension. The differences do not
isolate any single change. The timings exclude asynchronous loading.

## Display and document checks

Three consecutive final runs passed after a previous run timed out waiting
for the active window. The fixture needs foreground access. It checks the
retained Metal frame on three park/resume cycles and four alternating window
switches, sidebar and grid focus, scroll, preview size, filmstrip visibility,
new tab state, logical overview, grid anchor, PDF and web collection handoff.
The folder and Start routes made no document load request before Places.
Three of 343 consecutive presentation intervals exceeded 20 ms across 21
traced flights. The longest was 50 ms. This measures presentation spacing,
not visible brightness changes. The neighbor check waits for a Metal
presentation receipt. The folder reported its first prepared frame with the
same selection after 65, 38 and 32 ms. This excludes animation completion.
The bench calls the browse action. Test physical pinch feel separately.

The PDF fixture checks page two across tab changes, grid reentry and viewer
changes. A 120-page SMB document also reached its first page in 413, 273
and 246 ms. The earlier revision policy rejected it because opening it
advanced ctime. The SMB key still changes with inode, size or mtime.
