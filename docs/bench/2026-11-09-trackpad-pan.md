# Trackpad panning

Apple M4 Max, macOS 27.2 (26B123), debug build. The benchmark opened a real
`ViewerWindowController` with a generated 2048 × 2048 PNG at 200% zoom and
replayed precise AppKit events through `ViewerView.scrollWheel(with:)`. Each
round contained 125 repetitions of the same five-event sequence. The four
nonzero events were (1, 6), (1, 8), (8, 1) and (−10, −15), followed by an
empty end event. The first event in the timed sequence cleared the old
threshold so both builds moved the image four times. The regression test
separately checks the first sub-threshold delta, turning and momentum.

Main-thread CPU per event (`CLOCK_THREAD_CPUTIME_ID`), in ms. Each cell is
median / p99. A three-second `sample` at 1 ms intervals overlapped the first
part of the replay.

| Change | Round 1 | Round 2 | Round 3 | Round 4 |
| --- | ---: | ---: | ---: | ---: |
| Before | 0.371 / 1.035 | 0.376 / 0.901 | 0.635 / 2.116 | 0.791 / 1.773 |
| Axis lock confined to button gestures | 0.372 / 0.762 | 0.372 / 0.622 | 0.699 / 1.890 | 0.766 / 1.835 |
| Also reuse rules within each status update | 0.303 / 0.761 | 0.260 / 0.796 | 0.613 / 1.999 | 0.676 / 1.991 |
| Same code, sampler disabled | 0.654 / 2.001 | 0.618 / 2.058 | 0.701 / 1.994 | 0.682 / 1.956 |

Before the fix, the replay with a (1, 2) first delta left the photo at its
starting point. The old filter accumulated motion to its four-point
threshold and then projected subsequent deltas onto the chosen axis.
The filter took only a few stack samples. Most samples inside the event
handler went through transform updates into the window controller. The
status refresh resolved the current photo's rules four times and the shown
photo's once. The stacks included folder path standardization and
filesystem calls (`faccessat` and `stat`).

Reusing the already resolved rules removes four lookups when the current
and shown URLs match, or three when the status still describes a different
photo. Across the corresponding sampled rounds, the median CPU fell by
0.069–0.112 ms per event from the gesture-only change. The p99 results
varied. Without the sampler the late-round rise did not repeat.

The replay covers work inside the event handler. Hardware input to display
latency and Intel performance were outside these measurements.

## November 27 presentation timing

Two release launches from 9f10032 on the M4 Max ran the local-media
`interactive` replay with `LOUPE_DEBUG=1` and the default display-link and
drawable settings. The display ran at 60 Hz. Each process replayed both a
first pan and a repeat. The table uses 93 distinct presented generations per
process from the steady part of these pans, starting 200 ms after gesture
begin. Durations are p50 / p95 in milliseconds.

| Interval | Launch 1 | Launch 2 |
| --- | ---: | ---: |
| Scroll handler's pan marker to render snapshot update | 0.10 / 0.20 | 0.10 / 0.20 |
| Snapshot update to latch decision | 3.90 / 7.60 | 4.10 / 7.60 |
| Latch decision to frame submission marker | 0.10 / 0.20 | 0.10 / 0.20 |
| Submission marker to GPU completion handler | 1.70 / 1.80 | 1.70 / 1.80 |
| GPU completion handler to drawable's reported presentation time | 48.10 / 48.30 | 48.00 / 48.10 |
| Pan marker to reported presentation | 53.80 / 57.50 | 54.00 / 57.60 |

The submission marker follows `commands.commit()`. The GPU completion
handler reports asynchronous completion and command-buffer duration. Median
GPU duration was 1.22 ms in both launches. The pan marker comes from replayed
AppKit input. Hardware input delay and physical panel response are outside
the trace. To reproduce, use the interactive replay described in
[the File View measurements](2026-11-16-file-view-scroll.md), enable debug
logging and run `python3 scripts/pan-stages.py <log> [<log> ...]`. The report
joins the update, frame, GPU and first presentation messages by
generation. It requires chronologically ordered markers, a draw latch and a
snapshot update within 2 ms of its preceding scroll marker. The timestamps have
0.1 ms resolution. Synchronous debug output is active throughout.

The two earlier latency-one runs and the two two-drawable runs also spent
48.0–48.1 ms median between GPU completion notification and reported
presentation. All three configurations have similar presentation delays.
The current render loop already samples the transform after its late latch.
These results support retaining the current latch timing and defaults.
