# Full-screen toolbar reveal

Recorded on 2026-10-29: macOS 27.0.1 (26A434), 14 logical processors,
3072 × 1728-point display. Geometry diagnostics recorded no titles, filenames,
or image data. Intel has not been measured.

## Cause

Loupe explicitly removed `.autoHideToolbar` from the full-screen presentation
options and implemented its own screen-edge mouse monitor, calling
`toolbar.isVisible = true` independently from the system's window-control reveal.
The first toolbar platter moved from x=10 to x=96 pt. Intermediate positions
were 15, 25, 44, 54, 73, and 82 pt; first visible sample at 65 ms, final x at
317 ms. Layer presentation/model frames agreed and no layer animation keys
were present: AppKit was updating layout throughout the reveal.

Disabling implicit Core Animation did not fix this (user confirmed).
`.expanded` added a separate window-controls row and was rejected. An owned
variable-width spacer also failed in the real toolbar: AppKit centred its view
inside a cached item container, producing feedback and further movement. The
simple nested-NSView regression harness did not reproduce this native container
behaviour. Both workarounds and the temporary geometry probe were removed.

## Change

Use the native `.autoHideToolbar` presentation policy. Home and the viewer share
that policy; Home no longer attempts to keep its toolbar pinned in full screen.
One NSToolbar remains attached to the window for its lifetime. Its source items
switch between Home and the viewer; the same item instances retain their actions,
selection, and custom views. There is no custom edge monitor, hide timer, moving
spacer, or private frame modification.

## Real-window integration check

`NativeToolbarBench` (debug only, `--native-toolbar-bench`) creates the actual
ViewerWindowController with an empty session and disposable configuration. It
enters full screen, checks that the system accepted `.autoHideToolbar`, and runs
three Home/viewer switches. After allowing AppKit's deferred item attachment to
complete, both sets of controls have a native full-screen host and the NSToolbar
object stays unchanged. It also checks disable/enable with the toolbar shortcut,
Home while the viewer toolbar is disabled, restoring that disabled state, and
exiting full screen with `.unified` style. All checks passed.

| Round | Show Home, main-thread CPU | Return to viewer, main-thread CPU |
| --- | ---: | ---: |
| First | 44.442 ms | 4.537 ms |
| Return 1 | 14.723 ms | 4.463 ms |
| Return 2 | 17.502 ms | 3.842 ms |

CPU uses `CLOCK_THREAD_CPUTIME_ID` via ThreadCPU. The deferred-attachment waits
are excluded from these CPU timings. This verifies real native hosting and state
transitions. The user subsequently confirmed the native reveal and reported that
the app also felt faster. Intel timings remain unmeasured.

## Rejected internal browser bar trial

A trial build added a 48 pt opaque navigation bar above Home in full screen. It
stays attached with Home and collapses when the viewer is shown or full screen
ends. The native toolbar and its presentation policy remain attached as before.
The bar forwards sort commands to the existing browser toolbar control and uses
the browser's navigation and card-style actions. Path components are assembled
from URLs without filesystem reads.

The extended `NativeToolbarBench` passed on the same local Mac on 2026-10-29,
using a debug build and disposable configuration. It verified all three rounds'
bar visibility and height, hiding on return to the viewer, native toolbar hosting,
full-screen exit, and selecting Date with the internal sort control (including
the matching direction indicator).

| Round | Show Home, main-thread CPU | Return to viewer, main-thread CPU |
| --- | ---: | ---: |
| First | 53.151 ms | 4.595 ms |
| Return 1 | 16.569 ms | 4.846 ms |
| Return 2 | 17.058 ms | 4.078 ms |

An internal sort action took 0.574 ms of main-thread CPU. These are debug-build
measurements, not a controlled before/after comparison with the release numbers
above. No increasing cost over the return rounds was observed. Intel remains
unmeasured. Release bundle label: `File View Toolbar Trial`.

## Superseded by the Photos implementation

The internal-bar trial was rejected and removed on 2026-10-30. Home now pins the
existing native toolbar, while the viewer restores its native autohiding policy.
See [the Photos investigation and verification](2026-10-30-photos-toolbar.md).

## First reveal after restoring File View

On an M4 Max with macOS 27.2.1, a fullscreen File View window restored a
two-tab fullscreen session with File View over a synthetic photo on the
selected tab. After leaving File View, a pointer probe measured the time from
entering the top screen edge until the centre of a native toolbar item reached
30 pt inside the display. The restored window stayed key during both initial attempts.

| Entry policy | First hover | Second hover | After switching apps |
|---|---:|---:|---:|
| File View entered with native edge tracking disabled | Still hidden after 1.35 s | Still hidden after 1.35 s | 292 ms |
| Native edge tracking installed on entry | 425 ms | 410 ms | 401 ms |
| Native edge tracking installed on entry, original window left open | 437 ms | 353 ms | 360 ms |
| Mixed File View and photo-view tabs, updated entry policy | 432 ms | 424 ms | 395 ms |

The original window could be closed or left open and the old policy still
missed the initial hover. Requesting AppKit's native auto-hide policy on entry
initializes edge tracking. Once the host exists, File View pins the retained
toolbar and the viewer can restore auto-hide on the same host.
The legacy run with an inactive photo-view tab also revealed the toolbar. Its
first hover took 430 ms.

## Viewer toolbar visibility on December 12

| Viewer state or event | Current effect |
| --- | --- |
| Windowed, toolbar enabled, no explicit unpin | Keep the viewer toolbar visible. |
| Windowed, toolbar enabled, B unpins | Reveal at the window's top edge and allow the status bar while the toolbar is hidden. |
| Windowed, toolbar disabled, no explicit pin | Hide the viewer toolbar and stop the reveal controller. |
| Selected fullscreen viewer, Auto tabs, toolbar enabled | Let AppKit hide and reveal the toolbar and tab bar. |
| Selected fullscreen viewer, shown tabs or explicit pin | Keep the header visible. An explicit unpin takes precedence over the shown-tabs preference. |
| Selected fullscreen File View | Keep its toolbar visible and pinned. Return to the viewer restores its reveal policy. |
| Selected fullscreen comparison | Hide the toolbar explicitly, after configuring native auto-hide. |
| Fullscreen tab switched during transition | Leave the previous tab's toolbar alone. Apply the selected tab's policy again when the native host is ready. |
| Fullscreen entry fails | Reset native auto-hide, restore windowed preference and reapply the windowed reveal controller. |
| Close or exit before layout reconciliation | The deferred update leaves the closed window or windowed toolbar alone. |

## December 19 — separate native tab and toolbar rows

Measured in an isolated Loupe debug bundle on arm64 macOS 27.3, with a
1040 × 720 window displaying a synthetic local folder. AppKit's expanded
trailing accessory behaves differently depending on the linked SDK, even on
the same running OS. The executable retained a macOS 26.0 deployment target
in both runs.

| Link SDK | Accessory frame in File View | Native path toolbar frame | Result |
| --- | --- | --- | --- |
| 26.0 | x 78, y 562, 962 × 158 | x 151, y 570, 666 × 32 | Toolbar overlaps accessory; its controls cannot reliably receive hits. |
| 27.3 | x 78, y 602, 962 × 118 | x 151, y 570, 666 × 32 | Native toolbar lies entirely below the 118 pt tab strip. |

The build scripts now pass the active SDK version to the linker. A guarded
runtime check preserves the previous layout when either the OS or the link SDK
is older. In a 3072 × 1728 real fullscreen window, the expanded title row was
118 pt above a 51 pt toolbar. Pinned content ended at y 1559, while automatic
hiding restored its top to y 1728. The direct-folder benchmark exercised
logical tabs in both fullscreen viewer and File View, including live auto-hide
and re-pinning and the return to windowed mode. The path control also grew
and returned with a 260 pt window resize.

The actual native-toolbar benchmark recorded main-thread CPU time for three
File View visits and returns (92.982 / 11.441 ms, 61.313 / 10.483 ms,
58.713 / 10.079 ms). Pinning the fullscreen header cost 0.976 ms and unpinning
0.483 ms. The sort action cost 1.610 ms. These measurements are from the arm64
Mac; the older SDK fallback and Intel performance have not been measured on
an Intel Mac.
