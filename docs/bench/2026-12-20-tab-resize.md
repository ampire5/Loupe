# Logical tab strip live resizing

Measured on 2026-12-20, M4 Max (14 physical cores), macOS 27.3, arm64 debug build with the 27.3 SDK. The native-folder bench creates a folder of 260 synthetic images, eight logical tabs and a 1040 pt window. Four rounds of 48 pt down/up drags produce 384 mouse events at approximately 8 ms intervals. After each event the probe lays out the actual window and records main-thread CPU time (`CLOCK_THREAD_CPUTIME_ID`), wall time, horizontal scroll origin and actual height changes. The frame cycle additionally includes main-thread CPU used while yielding for the display link. Run `Loupe --native-folder-bench --tab-resize-probe`; `LOUPE_TAB_RESIZE_FULLSCREEN=1` exercises a pinned toolbar and tabs in the photo viewer.

| Change | Drag CPU median (ms) | Drag CPU p95 (ms) | Maximum horizontal jump (pt) | Mount CPU p95 (ms) | Cycle CPU p95 (ms) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Original | 5.852 | 7.281 | 64 | — | — |
| Stable widths and scroll position | 5.974 | 8.323 | 0 | — | — |
| Persist and refresh only after release | 7.535 | 8.596 | 0 | — | — |
| Coalesce by display frame | 0.155 | 0.208 | 0 | 1.934 | 9.321 |
| Retain artwork and geometry, final windowed run | 0.056 | 0.119 | 0 | 0.982 | 8.778 |
| Fullscreen viewer, unrestricted display link | 0.067 | 0.118 | 0 | 6.20 | 12.15 |
| Fullscreen viewer, prefer 60 Hz | 0.061 | 0.116 | 0 | 6.20 | 12.37 |

A `sample` of the original gesture attributed 50 stack samples to title-row updates (`MissionExpandedTitleRow.updateGeometry`, `setExpandedTitleRowHeight`) and 11 to `NSUserDefaults.setObject`, alongside `scheduleMissionTabRefresh`, `TabChip.layout` and `ArtworkView.layout`. Fixed widths eliminate scroll adjustments. Deferred persistence removes cross-window refresh and preference writes during input; isolated event timing did not improve by itself. Frame coalescing moves titlebar layout out of the input event, and stable artwork/caption geometry reduces the work of each frame. Fullscreen AppKit layout costs more than windowed layout, so the fullscreen display link requests 60 Hz to allow approximately 16.7 ms per frame. Final full-cycle maxima were 16.85 ms windowed and 20.87 ms fullscreen. These measurements do not guarantee a frame rate on every display.

The real-window probe also double-clicks away from the center of the resize edge and verifies the 46 pt compact height, restoration of the previous expanded height and unchanged scroll origin. Intel hardware was unavailable for this measurement.

For the toolbar regression, `LOUPE_TAB_RESIZE_VIEWER=1` opens a photo in the windowed viewer and checks the real native standalone control widths against the 46 pt bezel height on the expanded AppKit titlebar. The nearby-photo button and keep-zoom control both measured 46 pt wide after expanding the image canvas. A separate unit regression covers the standalone toggle and button templates, including commands that go into overflow at 1040 pt. The integrated windowed viewer run had drag CPU median 0.065 ms, p95 0.116 ms, cycle p95 11.008 ms and zero scroll jumps; its maximum cycle was 34.507 ms.
