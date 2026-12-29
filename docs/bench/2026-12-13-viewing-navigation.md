# Photo navigation and PDF link previews

Apple M4 Max, macOS 27.2.1, arm64 debug, 2× backing scale. The benchmarks use real AppKit windows and local synthetic media. Main-thread figures are CPU time in milliseconds. Wall time includes the asynchronous work and the intentional dwell where applicable.

| Action | Main-thread CPU (ms) | Wall time (ms) |
| --- | ---: | ---: |
| Show FolderStrip for the first time | 1.80 | |
| Jump to an unseen photo | 0.017–0.047 | 74–143 to confirmed presentation |
| Advance or reverse one screen on a tall scan | 0.460–0.665 | 50–67 to Metal presentation |
| Advance a screen on the EXIF-oriented panorama | 0.416 | 92 to Metal presentation |
| Start a PDF link hover at 300% | 0.021–0.079 | 360–365 to the rotated destination preview |
| Start a PDF link hold at 300% | 0.037–0.060 | 409–412 to the reading card |
| Release the held PDF preview | 0.199–0.241 | |

The 1050 × 720-point viewer opens the first and last of five photos and confirms two presentations. The first unseen command takes it to the second photo. The open FolderStrip updates from 3/5 to 3/6 and back after an external add and delete. The File View folder card updates from 4/5 to 5/5 after a new confirmation. The native Return key opens a photo from a filtered File View with three photos on disk. The unseen command follows that filter.

The long-image viewer starts at 940 × 660 points. The pinned strip reduces the drawable from 1880 × 1216 to 1880 × 982 pixels. Three rounds exercise the end stop, held Space, fresh Space and the entry at the end of the previous long file. Further checks cover synthetic precise pan with old and new momentum, the saved centre, EXIF orientation, a pinned strip across a scan-to-panorama swap, and yielding to text editing, modal sheets, spread and comparison.

Four PDF rounds exercise hover and hold at 300% in a 1000 × 700-point window. The preview keeps the reading position and yields to Find, the page editor, Escape and Return. The workload also checks release after focus loss, an address-only link, device-independent bounds, same-path replacement, an unavailable file, the 320-point toolbar, tab overview and close. A recorded key-window loss causes a sample to restart.

Run the benchmarks with local fixtures and the debug executable.

```sh
.build/debug/Loupe --strip-coverage-bench FIRST.png LAST.png --unseen-only
.build/debug/Loupe --long-image-bench SCAN.png NORMAL.png ORIENTED-PANORAMA.jpg
.build/debug/Loupe --pdf-bench DOCUMENT.pdf --link-preview
```

The regression suite also covers the 100,000-file strip, windowed and fullscreen tab overview, preserved PDF search positions in native tabs, search contention across two windows and continuation at result 10,001. Physical devices, VoiceOver, Intel Macs and SMB remain open for separate runs.
