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
