# Tab overview

Apple M4 Max, macOS 27.2.1, arm64 debug. Run
`.build/debug/Loupe --tab-overview-bench FIRST.png SECOND.png SAMPLE.pdf CLIP.mp4`
with two local photos, a PDF and a video. The benchmark uses real AppKit tab groups in a
1050 × 720-point window with photos, File View, Home, comparison, and deferred PDF and video
tabs. Each group opens the overview five times. CPU time is measured on the main thread.

| Tabs | First show (ms) | Return (ms, range) | Peak retained preview bytes at rest |
| ---: | ---: | ---: | ---: |
| 1 | 19.04 | 2.88–3.86 | 257,280 |
| 15 | 20.18 | 12.44–15.85 | 1,991,360 |
| 30 | 19.03 | 11.85–13.55 | 2,058,240 |

The fixture checks the Window menu route, focus ownership, native mouse and key routing,
held Escape over floating PDF navigation, preview replacement, and an unchanged Last Viewed
timestamp during overview. Preview bytes count retained images in the overview and exclude
AppKit and other viewer caches. Intel hardware and VoiceOver still need checks.

## Pinning, reordering and closing

The management workload also exercises two native groups, stable pin order, filtered keyboard
navigation, a close veto, and restoration of an open PDF at 250% with its reading point.
It selects the File menu by the native Cmd+W key equivalent. With
`LOUPE_TAB_OVERVIEW_BENCH_FULLSCREEN=only`, a separate functional check enters native full screen,
opens the overview, pins a tab, restores the tab order and dismisses the overview. The normal
AppKit turns between actions let focus and the window transition settle.

| Group of 30 tabs | Main-thread CPU (ms) |
| --- | ---: |
| First show with management controls | 38.65 |
| Return with management controls | 21.40–22.29 |
| Native moves in either direction | 11.31–12.34 |
| Show and normalize the native pin order | 24.96–25.70 |

A small native menu probe used a closable and a nonclosable auxiliary panel while the viewer
remained the main window. Cmd+W closed the closable panel and kept both windows open for the
nonclosable panel. The repeat workload exercises the drop commit path. Physical drag and
VoiceOver still require checks.
