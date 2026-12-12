# PDF coverage, named locations and subject pan

Apple M4 Max, macOS 27.2.1, arm64 debug, 2× backing scale. The benchmarks use native AppKit windows and local synthetic files. CPU measurements use the main thread clock. The PDF coverage window starts at 1080 × 720 points and grows to 1600 × 720 points for the same-document comparison. The photo window is 940 × 660 points. The subject trace uses the same oriented landmarks for every run and records the haptic setting before input.

| Scenario | Main-thread CPU (ms) | Wall time (ms) |
| --- | ---: | ---: |
| Initial PDF page layout | 1.72–4.71 | 186–356 to coverage |
| Direct page jump and rotated two-page spread | 4.23–5.45 | 188–199 to coverage |
| Continuous fit across several pages | 6.81–7.61 | 188–189 to coverage |
| Longest deferred PDF sample and settle callback | 0.081 sample, 0.447 callback | |
| Open the PDF comparison | 38.66–41.06 | 11–20 for the companion to open |
| Jump to a named location at 300% | 0.147–0.387 | |
| Return from a named location at 300% | 0.213–0.267 | |
| Open the location name sheet | 71.90 first, 39.42 repeat | |
| Mouse pan trace with detents enabled | 1.48 first, 0.58–0.65 repeats | |
| Mouse pan trace with detents disabled | 1.34 first, 0.60–0.67 repeats | |
| Precise scroll, release and momentum trace with haptics off | 1.04 | |

Two coverage runs each crossed mixed page sizes, crop boxes and local rotations. They counted the destination of a direct jump and both pages of a visible spread. Rapid jumps left intermediate pages uncredited. The source viewport remained authoritative during a rendered internal link preview and stopped recording while the tab overview covered it. An ordered-out window resumed after reveal. Distinct panes counted independently, and both panes of the same PDF refreshed their label after only the right pane moved. The final coverage runs reported 34 and 36 viewport samples. A separate local APFS volume exercised an actual File View move and case-only rename with both PDF coverage and bookmarks. The revision witness checks all bytes up to 24 KiB and three regions of larger files.

The named-location bench exercised same-page anchors with duplicate names at 300%, Fit Width, changed viewport width and rotation, RTL, old sessions, two windows and a reopened state store. The first AppKit name sheet cost 71.90 ms on its opening action. It exceeded the approximate 50 ms control-action goal in this run. The warm action stayed within that goal. The coverage runs produced one PDFKit warning about drawing a page whose document was nil, with both runs completing their assertions.

The subject trace used enabled and disabled runs, synthetic mouse motion and precise AppKit scroll events. It checked independent axes, breakaway, a competing scroll during a held mouse drag, a nonzero release, momentum on the free axis and cancellation. The current native tuning uses 4 points of approach, 10 points of signed travel to release, 2 points of clearance, a 240-point-per-second bypass and an 8-point fallback for untimed samples. Practical calibration with physical devices remains open.

```sh
.build/debug/Loupe --pdf-page-visibility-bench ORIGINAL.pdf REPLACEMENT.pdf
.build/debug/Loupe --pdf-bench DOCUMENT.pdf --location-bookmarks SHORTER.pdf
.build/debug/Loupe --subject-pan-bench PHOTO.png
```

Intel, VoiceOver and SMB remain open for separate runs.
