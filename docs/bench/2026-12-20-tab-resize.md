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

## Unified toolbar with tabs below the commands

On the same M4 Max and macOS 27.3, the debug build now uses the native bottom
accessory for both surfaces. The earlier expanded title row and icon canvas
compensation are retired. These runs use the same 384 events, 118 pt starting
height and 46 pt compact check. Run each window alone so another test window
does not take key status and end the drag.

| Surface | Drag CPU p95 (ms) | Mount CPU p95 (ms) | Cycle CPU p95 (ms) | Peak cycle (ms) | Horizontal jump (pt) |
| --- | ---: | ---: | ---: | ---: | ---: |
| File View | 0.079 | 0.770 | 6.867 | 14.065 | 0 |
| Viewer | 0.093 | 0.973 | 7.565 | 8.779 | 0 |
| Fullscreen viewer | 0.115 | 5.056 | 8.655 | 14.267 | 0 |

The fullscreen cycle still exceeds 8.33 ms at p95, so retain the 60 Hz preference.
With LOUPE_TAB_RESIZE_CAPTURE=1, LOUPE_TAB_RESIZE_WIDE=1 widens the window to
1800 pt after measurement for visual inspection. At 1040 pt the strip occupied
the full window width below a 52 pt toolbar. The viewer status measures 36 pt.
The native toolbar check also passed File View return, path resizing, fullscreen
pinning and auto-hide. Intel performance remains unmeasured.

## Preview anchoring and fullscreen pointer coordinates

On the same M4 Max, a 3 s sample at 1 ms intervals during the original grid
drag showed AppKit resizing the scroll view and reconciling document and clip
frames during layout. The original horizontal scroll probe missed two effects.

- A 64 to 78 pt card changed its text inset from 36 to 13 pt. At 2:1 portrait
  height to width, dragging from 100 to 168 pt moved the caption about 40 pt
  sideways. The portrait now fits within a fixed column. The kit regression
  checks a single title origin across five heights, including 64 and 65 pt.
- In fullscreen the top of the strip moved 48 pt in *host window coordinates*
  during a 48 pt drag. The earlier replay sent fixed local positions, so it
  could not exercise this feedback. The revised probe constructs each event
  from a fixed screen path and checks the final height on every return.
  MissionTabHostTests also holds the screen pointer stationary while moving
  the accessory window by 18 pt.

All timings below are main-thread milliseconds from a debug build. The
scheduling of the display link varies between runs. The cycle includes work
between input events and is not a measurement of actual display presentation.

| Grid, 384 events | Drag CPU p95 | Mount CPU p95 | Cycle CPU p95 |
| --- | ---: | ---: | ---: |
| Before, instrumented | 0.077 | 0.836 | 8.385 |
| Top-origin document, synchronized layout and native buttons | 0.081 | 0.837 | 6.960 |
| With committed-height cover composition | 0.092 | 0.853 | 7.253 |

Final screen-coordinate replay (384 events each, four returns to 118 pt)
reported zero horizontal scroll jumps and zero measured top, artwork and
caption placement errors in all three modes. Cycle CPU p95 was 9.045 ms
for File View, 7.935 ms for the windowed viewer and 8.426 ms fullscreen.
This does not establish uninterrupted 120 Hz playback.

## Window drag regression

The transparent resize grip inherited `mouseDownCanMoveWindow == true` on macOS
27.3. The original probe called the grip directly and bypassed window dispatch.
The new probe sends down, drag and up through the accessory's NSWindow, checks
that the grip rejects window dragging, observes actual growth on every pass and
checks the document window's complete frame at every step and after release.

The M4 Max debug replay passed 384 events per surface, four returns to the
starting height and a compact/expanded toggle. Window frame, horizontal scroll
and top, caption and artwork placement all had zero measured drift. Cycle CPU
p95 measured 7.204 ms in File View, 8.259 ms in the viewer and 8.065 ms in
fullscreen. These are synthetic AppKit events, not physical mouse input.
