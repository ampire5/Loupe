# Pilot 37 · Fullscreen viewer and inactive browser tabs

## Viewer

The unpinned viewer uses the center band from the interactive Pilot 36 prototype.
The hint ignores hit testing and accessibility navigation. The old windowed edge
policy and the pinned panel are unchanged. The tests inject pointer position and
button state, including a delayed pointer recheck, a drag, a menu, a return from
the system edge, narrow geometry, and the gap above a single 48 pt toolbar.
The integrated WebKit command test covers simulated fullscreen transitions, one
shared strip and moving a tab to another window and back. No test here drives
the actual macOS menu in a full-screen Space.

## What to reproduce

Use the [Pilot 36 fixture](2026-12-17-browser-pilot36.md), a fresh Debug process on
Apple M4 Max with Xcode 27.3, LOUPE_COMPARE_ONLY=direct and LOUPE_STRESS=tabs or
covers. The latter opens nine more tabs on the fixture root containing folder
mosaics. The photos run opens nine different 100-file folders after the large
folder. Select each in reverse order twice, then close nine and leave one open.
The first pass has nine switches because the last tab is already selected.
The bench requires a running document with a loaded image on every return.

All three completed runs below had an occluded window. These are lifecycle and
resource observations. They do not measure display presentation. Each row is
one run. The numbers are too close and too variable to infer a performance win
on photo-only tabs. A separate baseline attempt and a paint experiment timed
out when WebKit was occluded and are excluded.

| Build / fixture | 19 switches median / max ms | Peak MiB | Ten tabs MiB | One left MiB |
|---|---:|---:|---:|---:|
| 36 photos | 25.38 / 46.46 | 1818 | 1081 | 347 |
| 37 photos | 23.81 / 41.67 | 1850 | 1077 | 383 |
| 37 folders | 24.66 / 43.50 | 1841 | 1229 | 427 |

Footprint sampled about every 100 ms. The totals include the host and all
WebContent, GPU and Networking processes attributed by resource coalition or
responsible PID. Peak is the largest simultaneous sum. Ten tabs uses the last ten
samples with all 13 processes. One left uses the median 2–11 seconds after the
memory marker. Per-process charges can overlap. At the 37 photo peak the host
accounted for 741 MiB, WebContent 802, GPU 302 and Networking 5. After closing,
the photo run returned to four processes, with median contributions 298, 48,
32 and 5 MiB. Weak probes found zero surviving closed viewer controllers in both
37 runs. Additional host memory remains and the measurement cannot exclude leaks
in other objects or caches.

## Cache policy

Only the active and immediately preceding parked grid need decoded native mosaics
for a quick toggle. Defer the trim one main queue turn and recheck tab phase and
generation. Do not release the imminent destination. Keep the compressed image
window, current file lookup and listing. Older listing snapshots release their
secondary indexes. Dropping mosaics keeps covered IDs for correct re-request.

The folder run recorded 18,558,720 bytes summed at the nine separate initial load
checkpoints. This is not a simultaneous baseline. At the ten-tab checkpoint the
first eight tabs held zero native mosaic bytes. The last two retained 3,093,120
and 2,577,600 bytes. This reduces a specific per-tab cache, not the cost of having
one WebContent instance per page.

An experiment also hid older DOM grids with CSS. A visible replay reached
39.60 ms median switch time versus 25.34 ms with native trimming alone in a
partly visible replay. Occlusion varied, so the comparison is inconclusive.
The additional visibility change was removed to avoid a blank frame on return.
No page reconstruction, new background timer or global cache flush was added.

## Instruments

Xcode 27.3 Time Profiler, xctrace show on Main Thread and triage --style hangs,
separate from the timing passes. Both builds completed the ten-tab exercise.
The 36 trace had two microhangs of 266 and 334 ms. The 37 trace had two of
264 and 454 ms, during tab creation and closing nine tabs in a synchronous loop.
The latter is a stress teardown, not one interactive close. The 37 add-tab stack
included 96 ms in AppKit tab insertion (81 ms self). The batch close included
165 ms in NSWindow close (74 ms self) and 66 ms in windowWillClose (zero self).
These overlap. The traces ran alongside build or test work, so compare call
paths only. No causal link to trimming is established. Profile the actual
multi-close command in isolation before changing teardown order.
