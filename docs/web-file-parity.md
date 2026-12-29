# File View parity before retiring the AppKit grid

This is a source audit of the mission-navigation checkout. “Shared” means the routes reach the same native state or action. “Gap” identifies a difference in the current implementation. “Verify” identifies behavior that depends on a live window, hardware, assistive technology or external services. Existing tests and recorded runs are evidence for their stated cases. See the [Pilot 18 checks](bench/2026-12-13-web-file-view.md#pilot-18-locked-desktop) for the automated subset.

Loupe source and test paths below are relative to its repository. Paths beginning with HomeScreenKit refer to the sibling kit repository.

## Retirement and FrameScrub reuse

The shared grid can already be hosted independently. HomeScreenKit's
`Package.swift` builds `HomeScreenWeb` against `HomeScreenModel`, and
`BrowserGridBridgeTests.standaloneClipGridAndSidebar` supplies an independent clip
fixture. Use that boundary for FrameScrub. Its host still needs to supply entries,
thumbnail demand, actions and window lifecycle. The fixture uses a simulated clip source.

- **Production routing and recovery.** [Packaging](../scripts/make-app.sh)
  still opts into direct hosting. [DirectFolderHost.load](../Sources/Loupe/DirectFolderHost.swift)
  routes unsupported destinations to the old browser. [WebFilePilot](../Sources/Loupe/WebFilePilot.swift)
  invokes the native route on page failure or repeated process termination.
  The controller's `handoffFolder` creates a replacement tab. Same-folder recovery
  carries history, filter, selection including ranges, recursion, the name field
  selection and scroll anchor. Verify non-folder recovery and sidebar focus.
- **Browser commands and presentation.** The direct header supports the progress
  popover and sibling folder menus. The matrix below records card layouts and
  detailed listing feedback that still need a direct route or a product decision. Exercise saved settings, slow listings,
  errors and recovery before removing their native entry points.
  [Direct host header](../Sources/Loupe/DirectFolderHost.swift)
- **Viewer chrome.** The grouped viewer and browser already move one tab strip
  between mounts. The Web command row covers both window modes once ready.
  Startup and failures still require the native toolbar. Verify physical fullscreen
  entry, system menu handoff and recovery before deleting native toolbar views. Preserve AppKit window groups,
  tab transfer and Spaces behavior, and continue to use the native menus,
  popovers and action dispatch. [Viewer command presentation](../Sources/Loupe/ViewerWindowController.swift)
- **Live acceptance.** Before removing compatibility routes, exercise physical
  mouse and trackpad input, OS file and tab drag, focus and VoiceOver after tab
  changes and fullscreen, and real Photos and configured services. The matrix
  and replacement checks below cover the scenarios left open by automated checks.

## Pilot 29

The pilot supports folder posters, horizontal cards and a single-column list.
The View menu and Option-Command-1 through 3 use the same folder setting as
AppKit. Still verify detailed column metadata, manual keyboard navigation and
cross-window drag with physical input. Viewer overflow preserves keyboard focus
when a group moves. See the [paired runs](bench/2026-12-17-browser-comparison.md).

## Pilot 28

HomeScreenKit owns the native tab strip and its host protocol. Loupe owns the
registry adapter, window groups and viewer rendering. The standalone WebKit test
uses 400 synthetic clips and checks deferred image delivery, keyboard navigation
past the resident window, multi-selection, grid options and sidebar focus.

DirectFolderBench replays detach and rejoin, overview and return to the grid.
It serializes a filtered multi-selection and restores it before switching to AppKit.
ViewerCommandPanelTests simulates process loss and verifies the single retry and
stale callback guards. Physical input, Spaces and real video decoding remain separate.

## Pilot 27

Arrow keys recover grid focus from window chrome and non-editing page controls.
The direct replay checks all four directions, Command-Up to the parent,
Command-Down to open, button and switch focus, and range input protection.
It can simulate the key window in debug builds. Verify physical focus after
switching apps, editing a name and using the sidebar with VoiceOver.

## Pilot 26

The viewer keeps its retained WebKit command row on fullscreen entry. A pinned
header reserves the height of both rows. A floating header uses the slot animation
and reserves no height. The fullscreen reveal band spans 8–36 pt below the content
edge with an 85 ms dwell. Touching the system edge suppresses reveal until the
pointer retreats past the band. WindowToolbarRevealTests simulates pointer motion.
DirectFolderBench exercises three policy cycles without changing macOS Spaces,
then checks primary selection and scroll after handing a filtered folder to AppKit.

## Pilot 25

The windowed photo viewer now uses a WebKit command row under the existing AppKit
tab strip. The row uses native comparison, scaling, profile and subject menus and
the same numeric position and zoom popovers. The native toolbar remains available
during page startup, on WebKit failure and in fullscreen. The pilot keeps the
existing native reveal policy. No change to rendering, decode or thumbnail demand.

DirectFolderBench opens a filtered item, switches between actual size and fit,
steps both ways, opens overflow at 390 pt, opens the native zoom popover, joins
a second window and returns the same tab strip to the browser. Run the direct
probe with LOUPE_TAB_CAPTURE=1 only when an image of the grid is needed.
Check mouse focus, VoiceOver, native menu tracking, manual drag between windows
and transitions to fullscreen on a live desktop before retiring AppKit controls.

## Pilot 24

The WebKit grid owns sorting and inspection. The compatibility menu restores native
commands on handoff. The header follows sidebar visibility changes from the page,
disables name filtering on Start and checks folder recursion support before offering it.
DirectFolderBench checks the filter and sidebar button across Start and a folder.
The viewer toolbar remains native pending approval of the responsive HTML prototype.

## Pilot 23

One MissionTabStrip per window moves between the browser and the grouped viewer.
The accessory and the browser slot reserve space without holding duplicate controls.
NewTabRoutingTests checks instance identity on repeated returns, moves between windows
and the native handoff. The viewer toolbar remains native. Keep the compatibility
browser until live focus, full-screen reveal, drag and drop and service checks pass.

## Pilot 22

[DirectToolPage](../Sources/Loupe/DirectToolPage.swift) hosts native services in the direct window.
Photos uses the WebKit grid with the existing Photos library provider. The compatibility
browser remains available. The [locked replay](bench/2026-12-13-web-file-view.md#pilot-22)
checks the tool container with local stand-ins. It does not exercise accounts or real library access.
Verify keyboard and pointing-device input, focus after tab changes, drag and drop, remote
providers and accessibility before deleting the old grid.

## Pilot 21

[DirectFolderHost](../Sources/Loupe/DirectFolderHost.swift) runs the primary surfaces
in a regular viewer window with no HomeBrowserView. The standard build retains its
previous routing. Photos, Everything results, Web Images and Library require the older
adapter. Switching to it ends direct hosting in that window. Keep both paths while
checking live keyboard focus, plugin actions, file mutations, external providers,
accessibility, drag and drop and multiwindow behavior. The [direct replay](../Sources/Loupe/DirectFolderBench.swift)
uses real providers and synthetic input. Its snapshot covers the WebKit surface only.

## Pilot 20

[Source attachment](../Sources/Loupe/BrowserSourceTarget.swift) supports both native and direct
tab delivery. [WebFolderProbe](../Sources/Loupe/WebFolderProbe.swift) exercises the real
folder provider, thumbnail store and WebKit independently of the native browser. The normal
window still owns the AppKit adapter for its viewer, commands and fallback. See the
[locked checks](bench/2026-12-13-web-file-view.md#pilot-20).

## Pilot 19

[Window adapter](../Sources/Loupe/WebFileWindowHost.swift) owns the remaining native grid integration.
The [renderer](../Sources/Loupe/WebFilePilot.swift) consumes model state and sends typed commands.
The standalone clip host uses the shared kit without either Loupe type. Native fallback and
the application-specific source pages remain required. See the [locked checks](bench/2026-12-13-web-file-view.md#pilot-19).

## Parity matrix

| Area | AppKit baseline and WebKit route | Difference or verification needed | Evidence |
| --- | --- | --- | --- |
| Destinations | Direct grids cover folders, Recent, Favorites, Places, Sessions and Photos. Everything, Web Images and Library use hosted native pages. | **Verify** real service results, page focus and live library changes in a visible window. | [Pilot scope and lifecycle](../Sources/Loupe/WebFilePilot.swift), [source routing](../Sources/Loupe/LoupeHomeSource.swift), [PhotosBrowserTests](../Tests/LoupeTests/PhotosBrowserTests.swift). |
| Navigation and history | Back, Forward, Up, Open Folder, Start and source actions reach the same native location and history. The Web sidebar adds a virtual tree and ancestor controls. | **Verify.** Revisit the same location through history, sidebar search and viewer return with the same selection and anchor. Check sibling submenus on slow mounted volumes. | HomeScreenKit `HomeBrowserView.goBack`, `goUp`, `siblingsAsked`, `BrowserHistoryTests`, `HomeSidebarTests`. [Replay record](bench/2026-12-13-web-file-view.md). |
| Card activation | Single click selects, double click and Return activate, Command/Shift/middle activation routes through the shared `HomeClick` dispatch. Card messages use listing generation, window range or validated keyboard focus. | **Verify.** Single-selection sources now forward Command/Shift to HomeClick. Test Recent and Favorites with physical mouse events and check exact destination. | HomeScreenKit `HomeBrowserView.clicked`, `pilotClick`, `HomeClick.from`, `BrowserGridBridge.action` and `BrowserGridBridgeTests`. |
| Grid geometry and appearance | Both render folders and files in sections. WebKit has Fit/Square, folder and photo sizes, section fold/jump, date groups for Recent and independent Start sizing. | **Gap.** All three folder layouts are available. The list uses the existing summary line and lacks native column headers. Fit/Square follows the configured memory scope. Captions follow grid names, and metadata uses a saved preference. Width persistence has recorded coverage. Check mixed aspect and card size shortcuts after live settings changes. | [Settings application](../Sources/Loupe/ViewerWindowController.swift), [appearance message](../Sources/Loupe/WebFilePilot.swift), HomeScreenKit `HomeBrowserView+CardStyle.swift`, `grid.js` (`syncSizes`, `updateCard`), `HomeBrowserLayoutTests`, `FileViewControlsTests`. |
| Card states and facts | WebKit shows images, text labels, context actions, last-viewed, unseen, paired, progress and an availability label from its JSON card. | **Gap.** Both presentations now share unavailable, unreadable and offline dimming. Source symbols, file format/date, sort-dependent detail and waiting/cover state differ. BrowserCardState and BrowserGridCard now supply shared facts and marks. Verify access failures, broken images, PDF and video posters, archive covers and slow folders. | [Card payload](../Sources/Loupe/WebFilePilot.swift), HomeScreenKit `HomeBrowserView.item(for:)`, `pilotItem`, `setUnavailable`, `HomeBrowserGridTests`, `HomeBrowserReviewTests`, `FileViewCardAppearanceTests`. |
| Loading, empty and errors | The listing is shared. The pilot publishes loading, cached, partial, complete or error and an empty hint. The native grid has a skeleton, loading/checking line, slow elapsed hint, detailed listing failure and relist toast. | **Gap.** The page now receives the failure reason, waiting flag and empty filter message. Recovery hints, detailed progress and elapsed time remain native. Verify where native toasts stack over WKWebView before relying on them for late failures. Exercise empty folder, empty filter, slow share, inaccessible folder and failed relist separately. | [Phase and empty payload](../Sources/Loupe/WebFilePilot.swift), HomeScreenKit `HomeBrowserView.updateLoading`, `listFailed`, `setProgress`, `grid.js` (`updateHeader`), `HomeBrowserViewTests`, `HomeBrowserReturnTests`. |
| Name filter and sort | The native mission header owns the name filter. Web Command-F calls it. Sorting and list arrangement share the same collection, and the Web grid sends button and Option-number actions. Sidebar folder search is separate and supports current branch and indexed global search. | **Verify.** Dismissing an empty filter now resolves the visible WebKit or AppKit responder. Verify filter and sort through switching, relisting and reopening the viewer; include actual indexed configuration, errors and IME. | [Host callbacks](../Sources/Loupe/ViewerWindowController.swift), [search bridge](../Sources/Loupe/WebFilePilot.swift), HomeScreenKit `MissionNavigationBar.showFilter` and its button action, `BrowserFilterTests`, `HomeBrowserFilterTests`, `BrowserGridBridgeSidebarActionTests`, [search probes](bench/2026-12-13-web-file-view.md). |
| Selection and section folding | The collection owns ordered selection and range extension. Both paths use that state for group commands. | **Verify.** BrowserCollection owns disclosure. Arrow movement skips unavailable candidates, including offscreen rows in batches of up to 64. HomeBrowserPilotTests and BrowserGridBridgeKeyboardTests cover these paths. Verify Shift ranges, Command toggles, all-visible selection, ordered export and exact action targets with folded folders. | HomeScreenKit `grid.js` (`fold`, `gridKeyboardDestination`), `HomeBrowserView.updatePilotPresentation`, `actionableSelection`, `handleKey`, `BrowserSelectionTests`, [FileViewWindowTests](../Tests/LoupeTests/FileViewWindowTests.swift). |
| Context menus | The Web grid asks AppKit for the same source menu and selects the clicked item only if it is outside the selection. Place and folder actions keep native dispatch. Start has its own native menu for recent cards. | **Verify.** The deferred menu checks card ID, index and folding. Shift-F10 targets the focused selection. Verify native invocation with keyboard and VoiceOver, native same-selection versus other-card routing, and menus over sidebar search results. The Web sidebar currently suppresses native row menus during search. | [Menu dispatch](../Sources/Loupe/WebFilePilot.swift), HomeScreenKit `HomeBrowserView.pilotContextMenu` and `HomeSidebar.menu(forLine:)`, `HomeBrowserPilotTests`, [FileViewWindowTests](../Tests/LoupeTests/FileViewWindowTests.swift). |
| File editing | The Web grid supplies an inline rename field. The host checks request generation, focus epoch and selection revision, and shares the file rename operation. AppKit commands still dispatch Select All, Copy, Paste, Move and Trash through current grid focus. | **Verify.** Repeat F2, Return, Escape, conflict/retry, focus movement during a pending edit, and real keyboard/menu paths with an active text editor versus grid focus. The existing edit probe uses injected events. Test actual Trash and a restricted volume. | [Pilot editing](../Sources/Loupe/WebFilePilot.swift), [focus and file commands](../Sources/Loupe/ViewerWindowController.swift), HomeScreenKit `HomeBrowserRenameTests`, [edit replay](bench/2026-12-13-web-file-view.md). |
| Scroll and gestures | Both retain a stable anchor. WebKit keeps a bounded visible range and restores by ID and offset. AppKit's grid handles pinch and modifier-wheel sizing through `GridScrollView`; Web sizing uses native menu commands and HTML controls. | The grid now handles pinch and Command-wheel through the size bridge. **Verify.** Compare precise wheel, trackpad, reverse scrolling and resize during motion with the same anchor and selection. Check hardware browser history buttons and custom bindings. | HomeScreenKit `GridScrollView.swift`, `BrowserGridBridge.scroll`, `HomeBrowserAnchorTests`, `BrowserAnchorTests`, [scroll replay](bench/2026-12-13-web-file-view.md). |
| Drag and drop | The native Home host registers file URL drops and passes them to the window open router. The native sidebar provides favorites reorder. AppKit owns tab-strip dragging and sidebar width is adjustable in either surface. | WebKit sends verified Favorites moves to the same persistence command as AppKit. **Verify.** Drop a file and folder over the Web grid and sidebar, cancel, and check one delivery to the intended tab. Test tab reorder/detach with an active Web grid. | HomeScreenKit `HomeView.draggingEntered`, `HomeSidebar.draggingUpdated`, `grid.js` (`finishSideDrag`), `HomeSidebarTests`, [window drop route](../Sources/Loupe/ViewerWindowController.swift), [NewTabRoutingTests](../Tests/LoupeTests/NewTabRoutingTests.swift). |
| Tabs and focus | AppKit keeps native tab/controller ownership, overview, pins, restore and accessory previews. A parked Web tab cancels image/search work, retains document state within the image budget, and restores the anchor. A first process failure reloads; a repeated failure switches to native. | **Gap.** The pilot still needs a fallback that can survive retirement of the old host. Its page reload snapshot restores an anchor, while transient DOM focus and control state need a recovery contract. **Verify.** Retain per-tab filter, selected card, grid/sidebar scroll and focus across hide/return, overview, detach/rejoin, independent window occlusion and fullscreen. | [Pilot lifecycle](../Sources/Loupe/WebFilePilot.swift), [tab routing tests](../Tests/LoupeTests/NewTabRoutingTests.swift), [tab strip tests](../Tests/LoupeTests/MissionTabStripTests.swift), [bench lifecycle results](bench/2026-12-13-web-file-view.md). |
| Inspector and accessories | AppKit owns browser inspector, mission header and strip, viewer and toolbar. Web favorite and inspector buttons call native actions. The grid footer shows selection and JPEG counters and cached volume capacity. | **Verify.** Check native inspector placement and selection updates over WKWebView, progress popover reachability, status text at narrow widths, sidebar reveal and pointer escape, and chrome restoration after leaving File View. The Web footer exposes different status controls from the native path/status rows. | [Host wiring](../Sources/Loupe/ViewerWindowController.swift), [pilot appearance and status](../Sources/Loupe/WebFilePilot.swift), HomeScreenKit `HomeBrowserView.updateSubtitle` and `updatePathBar`, [BrowserInspectorPresentationTests](../Tests/LoupeInspectorTests/BrowserInspectorPresentationTests.swift). |
| Accessibility | WebKit supplies a virtualized listbox, options with names and selected state, a tree with virtualized rows, labelled controls and status text. Native sidebar rows also expose disclosure, press and Show Menu actions. | **Verify.** Test VoiceOver traversal across virtualized ranges, menu action, disclosure, selection, editing and cursor return when a surface hides. Test keyboard-only access and enlarged text. Check that the selected/focused option stays announced through a refresh and that a parked pane leaves the accessibility tree. | HomeScreenKit `grid.html`, `grid.js` (`makeCard`, `updateCard`, `makeSideRow`), `HomeSidebar` accessibility methods, `BrowserGridBridgeTests.standaloneClipGridAndSidebar`. |

## Replacement checks

1. Preserve the shared collection, listing, selection, history and sidebar tests. Run LOUPE_FOLD_PROBE=1 before testing destructive commands. Cover source-specific activation, error status, appearance settings and modifier gestures at the surface that owns them.
2. Run the existing [WebFileBench](../Sources/Loupe/WebFileBench.swift) and the [documented probes](bench/2026-12-13-web-file-view.md) in an unlocked foreground session. The last documented full multi-window run lost key-window status before the menu and switch checks. Injected DOM events and native command tests cover different paths.
3. Exercise first visit, repeated return and idle behavior on the slowest supported Intel Mac and the same corpus as AppKit. Compare main-thread CPU, physical scrolling, visible cover readiness and memory. Include network storage, missing thumbnails and many parked tabs. Repeat process termination after an active filter and after a tab switch.

## Viewer toolbar inventory

[ViewerToolbarController](../Sources/Loupe/ViewerToolbarController.swift) defines 17 item identifiers.
Keep the same actions, enabled states and menu choices when a different surface is approved.

| Native items | Contract to preserve |
| --- | --- |
| back, navigation | Return to the browser and move between items in either direction. |
| zoom, zoomSet, zoomModes, smartModes, keepZoom, smartZoom | Incremental and exact scale, manual and smart presets, persistence and advanced options. |
| status | Current media state, choices, context actions and information. |
| comparison | Choose the first item, reflect availability and compare with the current item. |
| autoColour, strength, vibranceSwitch, vibrance | Independent switches, continuous adjustments and current values. |
| strip, stats, scaling | Filmstrip and statistics visibility, scaling choices. |

Preserve narrow-window overflow, keyboard equivalents, VoiceOver and current-window targeting.
[ViewerWindowController](../Sources/Loupe/ViewerWindowController.swift) owns separate windowed
and fullscreen visibility preferences. Verify menu tracking, system reveal, exit from fullscreen,
drag between windows and focus on a physical unlocked desktop before replacing this surface.
