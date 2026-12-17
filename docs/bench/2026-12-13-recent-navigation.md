# Recent navigation in a native tab

The first navigation change uses the existing HomeScreenKit browser and the registry's native tab group.
Run `scripts/test.sh --filter 'NewTabRoutingTests|RecentNavigationTests'` from the package root.

## Scope of the timing

On an Apple M4 Max, arm64 debug build targeting macOS 26, the AppKit test creates a viewer with
a 1100 × 720 content area, three demo collections and no persistent database. It measures
`startEmpty()` through synchronous layout with `CLOCK_THREAD_CPUTIME_ID`.
The first sample includes creating Home inside an existing window. Each pair of returns follows
a visit to Favorites and then Files. The test verifies browser identity and the navigation bar's
visibility, and checks that opening and dismissing the overview keeps the browser on the start page.

| Run | First visit (ms) | Returns from Favorites (ms) | Returns from Files (ms) |
| --- | ---: | --- | --- |
| Mission Navigation 2 | 37.24 | 2.33, 0.98, 1.34 | 1.02, 0.95, 1.33 |
| Mission Navigation 3 | 45.95 | 3.55, 1.00, 0.97 | 1.15, 0.90, 0.93 |

The window is laid out offscreen. These values exclude window creation, waiting for data, thumbnail
decoding, GPU presentation and input latency. The toolbar measurement warning also appears in the
baseline architecture run. Before distribution, check live window resizing, focus and accessibility,
and repeat on Intel with a populated history and cold and warm caches.

## Mixed folder

HomeScreenKit's `MixedFolderWindowTests` uses an offscreen 1100 × 720 AppKit window on the same
M4 Max with a fake source listing 100 folders and 80 files. It times button dispatch through
synchronous layout with the main thread CPU clock. The test verifies a single listing,
bounded live cards, the selected image callback and the return to the original scroll offset.

| Round | Collapse (ms) | Expand (ms) | Jump to files (ms) | Back (ms) |
| --- | ---: | ---: | ---: | ---: |
| 1 | 15.98 | 4.29 | 2.71 | 3.16 |
| 2 | 2.03 | 3.61 | 2.76 | 3.18 |
| 3 | 1.93 | 3.50 | 2.44 | 2.86 |
| 4 | 1.83 | 3.44 | 2.45 | 2.92 |

With Mission Navigation 3 the same four rounds measured 12.18 ms for the first collapse and 1.53–1.67 ms for later collapses. Expand took 3.10–3.72 ms, jump 2.20–2.27 ms and return 2.66–2.95 ms. This isolates layout. No file in a child folder was decoded. Before release, repeat with real
media on Intel and SMB, check pinned tab pictures and focus on an unlocked display, exercise
Everything with mounted shares, and measure the first detailed frame after opening a photo.

## Integration checks

Mission Navigation 3 passed 42 selected Loupe tests and 85 selected HomeScreenKit tests. An earlier full kit run had three failing tests on a locked
screen. All three also failed on an isolated checkout of 0.16.2 (fd4956b) in the same session.
Repeat `tabLeavesFieldsAlone`, `commandFFocusesField` and
`toastHidesAfterFadeAndReshowStaysVisible` with an unlocked display. Sidebar tests use an injected
index. The app tests use synthetic mappings and do not send a query to the user's server.
