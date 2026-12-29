# Photo comparison window

The real-window debug workload opens two source tabs, sets different zoom and pan in each,
then opens and closes the comparison five times. It checks the menu names the first source,
waits for the shared scale, switches panes with Shift-Tab, checks the active filename and
accessibility label, sends a zoom
key, toggles linking, runs Match Visual Scale without re-linking, switches away and back, and checks both sources'
saved views. With two files in the same directory it also opens a File View selection in the viewer,
steps to the other photo, checks that File View returns to that photo, then extends the selection
with Shift-arrow and opens comparison.

Run it with the SwiftPM debug binary and two files of equal proportions. Put only those files
in their directory to exercise File View.

```sh
Loupe --photo-comparison-bench /tmp/photos/original.jpg /tmp/photos/resized.jpg
```

For a functional run on a locked desktop, set `LOUPE_BENCH_OCCLUDED=1`. For an occluded
comparison window the workload supplies the visibility and cache-activity inputs the selected
tab normally receives from AppKit. Each such override is logged. Use an unlocked desktop
for window visibility and presentation timings.

## Measurements

MacBook Pro, Apple M4 Max, with a 6000 × 4000 JPEG and a 3000 × 2000 resize. Times are main-thread
CPU milliseconds measured with `CLOCK_THREAD_CPUTIME_ID` in the real AppKit window. Both originals
were already open for the repeated runs. A fresh comparison tab was built in each round.

| Action | Rounds | Median | Maximum |
| --- | ---: | ---: | ---: |
| Open a comparison tab | 5 | 115.194 | 127.226 |
| Return to an open comparison tab | 5 | 6.535 | 6.738 |
| Linked keyboard zoom | 5 | 0.093 | 0.103 |
| Unlink | 5 | 0.031 | 0.044 |
| Match Visual Scale | 5 | 0.012 | 0.012 |
| Open from File View selection | 1 | 127.610 | 127.610 |

The control timings cover action dispatch and view updates submitted by the action. Decode, Metal
presentation and native click animation run outside these measurements. There is no Intel measurement.

An unlocked M4 Max session on November 29 passed all five comparison rounds and the File View selection check using ordinary window visibility.

A later November 29 debug run on the M4 Max with 2400 × 1600 and 1200 × 800 JPEGs in `/tmp` passed
the return-to-frame and comparison checks. The median comparison-tab creation cost was 109 ms of
main-thread CPU, the median return 6 ms, and the single File View comparison open 148 ms.
The windows used the benchmark's occlusion override, so these are workload costs without a visible
presentation measurement.

## December 12 comparison commands

The bundled AppKit probe used two equal-proportion JPEGs with the same filename in different branches.
It checked the File and toolbar commands in both source directions, including distinct origin labels. Five
rounds opened the shared Zoom menu, exercised linked Actual Size and Fit, exercised independent Actual Size,
and verified that both source-tab transforms survived. The run used the fixture's occlusion fallback.

| Action | Median main-thread CPU | Maximum |
| --- | ---: | ---: |
| Open comparison tab | 148.895 ms | 164.546 ms |
| Both at 100% | 0.254 ms | 0.305 ms |
| Fit both | 0.138 ms | 0.208 ms |
| Active pane at 100% | 0.072 ms | 0.080 ms |
| Return to comparison | 11.881 ms | 13.330 ms |

A local app test exercised a companion path that was missing, then corrupt, then restored. Repeating Retry
while the failed side was loading shared the request, and the healthy pane kept its framing. The cache suite
also exercises a reader that resumes answering, the same URL in two sessions, and a close during a pending read.
The network timeout variant uses an injected reader failure. Live SMB recovery and Intel are still unmeasured.
