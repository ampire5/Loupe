# WebKit File View pilot, 13 December 2026

## Scope

Build with `LOUPE_WEB_FILE_PILOT=1 scripts/make-app.sh --label 'Mission WebKit Pilot 13'` after setting up local dependencies. The separate pilot bundle opts in through Info.plist. Ordinary packages start native. View → WebKit File View (Pilot) switches the current tab. The shortcut is Control–Option–Command–W. A child tab inherits its parent's choice. Start, folders, full Recent and Favorites share WebKit in the pilot. Other sources and the photo viewer keep their native implementations.

The debug executable accepts `--web-file-bench` with `LOUPE_WEB_PILOT_FIXTURE` set to the absolute path of a disposable test folder. Its parent receives pilot screenshots and a separate catalog. Use a disposable LOUPE_CONFIG_DIR. With LOUPE_WEB_NEW_CATALOG=1 the catalog is named pilot-windowed, otherwise pilot-catalog. A repeat reuses the same directory. To measure a cold run choose a new parent. LOUPE_WEB_STRESS=1 adds three passes over 100 positions. The harness requires an unlocked desktop, a visible foreground window and a running NSApplication event loop. WebKit suspended animation frames in an occluded Swift Testing host. The fixture used 1,200 JPEGs and 100 child folders with 100 JPEGs each plus Long with 10,000 JPEGs (Frame 00000.jpg etc.) and Roll 001 as the second tab. The 21,200 entries were hard links to 12 synthetic JPEGs. This stresses indexing, cache reconciliation and reuse. It underrepresents large media, diverse decoders and slow storage.

## Findings

Apple M4 Max, arm64 debug, macOS 27.2.1, 1100 × 720 pt window, 384 px store. Raw data came from the existing thumbnail store. Photos used compressed JPEGs. Mosaics and image-only fallbacks used a serial utility encoder. Observations below are single runs, with the runs performed in order. Prior cache population, filesystem caches, startup and concurrent OS work can change results.

| Policy | Visible ready, min / median / max ms | WebContent peak RSS MiB | Scheme responses through stress |
| --- | --- | ---: | ---: |
| Stable content URL, default resource caching, 8 ms batching | 15 / 17 / 29 | 493.6 | 2,453 |
| Stable content URL, no-store, release discarded image sources, 8 ms | 21 / 25 / 30 | 132.5 | 7,390 |
| Serial URL, no-store, release discarded image sources, 3 ms | 16 / 19 / 30 | 135.5 | 7,390 |

The first run also populated many cold entries. The second and third runs used the resulting warm database. The last trial also removed content hashing. A 21-jump sample revisits seven positions three times after a rapid sweep, measuring from scroll request to the first animation frame where every intersecting image has positive naturalWidth. This is resource readiness, not GPU presentation or FPS. During the initial sweep in the final trial, even after two animation frames several jumps had empty tiles while a provisional listing was being checked. Initial range and first cover response were observed at 546 and 568 ms from startBrowsing, sampled every 20 ms. These include startup and layout. The pilot makes no claim to beat native File View.

The final 300-jump replay kept at most 24 mounted cards, 36 requested slots, 428 KiB compressed, and one queued mosaic. Worst measured synchronous CPU time in one range callback was 7.01 ms. Through that sample there were no missing scheme responses or capacity drops. These are measurements for this geometry only. The 240-index transport ceiling leaves headroom for larger displays and small cards. It is an experimental guard, not a proven upper bound for all displays. The two 24 MiB safety budgets cover the encoded window and waiting CGImages separately. One additional active encode, IPC buffers, the thumbnail catalog, the viewer and WebKit have independent memory costs. At this window size the peak queued image payload was under 0.5 MiB. Test extreme sizes and review drops before choosing production limits.

Process RSS was sampled approximately every 0.3 s using ps, tracking newly appearing WebKit processes and the host. The final run's individual peaks were 470.8 MiB host (including the real viewer), 135.5 MiB WebContent, 114.5 MiB GPU and 11.8 MiB networking. These are neither additive nor private-memory figures. WebContent settled around 130 MiB during the last two passes. This short run cannot establish absence of leaks. Use Instruments and Web Inspector for longer trials.

On two separate cold catalogs, the ordinary viewer kept preparing the playlist behind the web browser after opening an image. Counting thumbnail notifications before switching to AppKit yielded 2,980, versus 301 with pilot-only demand limited to the requested range and visible filmstrip. The latter was quiet for the last 500 ms. Covers have an independent queue. Disabling the pilot restores the user's normal preparation policy, which can resume work.

The real two-tab replay opened a native photo viewer, went back, jumped to item 4,492, typed a local folder query, opened a second folder in a different WKWebView, and returned. The other tab had an empty query. The original tab recovered item 4,492 and its query. Its native image window was empty while hidden. Filtering to one entry and switching back to AppKit kept that result. A separate local two-page isolation probe (40 synthetic cards per page) queued a 449 ms JavaScript task on one page. Another page responded in 0.18 ms while the busy page's probe took 449.45 ms. New WebContent processes were observed independently. Never assume a process per view. Shared main-thread work and GPU pressure can still stall the whole app.

## Pilot 2 regression checks

Debug build on Apple M4 Max. Set LOUPE_WEB_PROBE_PATH to an existing directory in addition
to the disposable fixture for the isolated ten-second probe. It samples main actor progress
every 16 ms, reports aggregate counts, skips screenshots and requires an image response.
The probe includes startup of the folder UI. Gaps are wall time, not CPU time.

| SMB folder with 6,089 entries | Result |
| --- | --- |
| Original | Watchdog stopped the run. All 889 sampled main-thread stacks were in SidebarTree.setChildren comparing incoming and prior children. Reading the names alone took 0.27 s. |
| Check only the branch containing the current path | Listing complete by 0.99 s. The main actor kept responding. One run had no range request despite a complete listing. |
| Prime live range during WebKit frame suspension | 22 image responses by 0.92 s. Largest main actor gap 119 ms. |
| Final event-driven grid and tree | Complete by 1.00 s, 11 image responses by 2.61 s, no stall over 10 s. Largest gap 482 ms. |

The old refresh compared every old row with the incoming list. Only a single immediate
child can contain the current path. The current directory needs no preserved child.
The change bounds the additional retention check to two linear scans after sorting.
The occasional initial pause still needs profiling on a foreground Release build.

The 10,000-image fixture exercised Command-Up and Command-Down across catalog updates,
selection, viewer return, folder search, a second tab, T overview and restoration at index
4,492. The harness explicitly sent visibility changes for the two tabs. WebKit reported
a hidden document, so the frame timing loops were skipped. These are functional results only.
The JPEG count and bytes in the footer measure the pilot's live encoded window only.
The volume reading is approximate and can be absent or stale on a disconnected mount.

## Pilot 3 UI and switching audit

Debug on the same M4 Max. The visible document completed 21 warm-cache jumps across the
10,000-image fixture in 21–29 ms per jump to all visible thumbnails by the JS readiness
probe. This is wall time to image readiness, not a physical scrolling or GPU presentation test.
The previous pilot explicitly cleared the DOM and JPEG store when hidden. The new two-tab
check returned to index 4,492 with 24 loaded cards, the same DOM image object and URLs,
and zero additional scheme responses. It explicitly delivers window visibility changes.
Retired tabs share the existing 240-slot and 24 MiB encoded-data budget. It does not bound
WebKit process memory. Switching to the viewer still drops the grid window.

The fixture also exercised single-click selection and double-click folder open, Command-Up
and Command-Down, the pinned parent action without changing folders, linked size changes,
overview at 3,000 × 700 and restoration of the search query. The 720 and 1,100 pt snapshots
cover the fixed toolbar, sidebar, captions and footer. The overview layout test checks the
460 pt search field and a centered card. The source menu uses fallback glyphs. The cache
counter toggles diagnostics. Escape stays in the WebKit interface.

### Outstanding parity work

- Start and special destinations still instantiate the native sidebar. Start requests only
  three recent entries, builds exactly three cards and limits the grid to three columns.
  Category tabs and responsive Continue are pending prototype review.
- Preserve the native model tests for listing revisions, selection, history, sidebar search
  and cancellation. Port renderer-specific interactions to the WebKit window fixture before
  removing native presentation branches and their dedicated layout tests.
- Exercise separate overlapping windows, trackpad gestures, pointer escape after resize,
  the full range of folder covers on slow volumes, keyboard focus and VoiceOver manually.
  Bench the Release build on Intel before treating the pilot as a replacement.

## Pilot 4 start and sidebar

Pilot 4 replaces the three-card Start presentation in the opt-in build. The native fallback
remains available to ordinary builds. Continue displays up to 12 items, Recent up to 24 within
the configured recent limit, and All Recent in that category opens the full native history.
Files and Favorites each receive up to 100 existing sidebar roots. Tools exposes three direct actions.

The debug harness uses 14 local fixture folders in an in-memory RecentStore. The final run on
M4 Max spent 50.1 ms of main-thread CPU entering Start and first observed an image response
at 412 ms wall time. Continue held 36 images across 12 cards and Recent showed all 14 entries.
The synchronous JavaScript click and forced layout times in ms for Files, Recent, Favorites,
Tools and Continue respectively were 4/3/1/1/1, 2/1/0/0/1 and 1/1/0/1/0. Millisecond rounding
can produce zero. This excludes compositing and frame delivery. Earlier runs peaked at 7 ms.
The first card stayed connected and switching back to the middle of the file grid retained
24 loaded items with zero additional scheme responses. The last session reported WebKit hidden,
so the frame timing loops were skipped. Earlier visible-session timings are recorded above.

The 1,920 pt integrated snapshot has nine columns with a 296 pt sidebar. The standalone
prototype has ten with its narrower sidebar. Review real network cover availability, keyboard
focus, physical gestures and window occlusion before removing the native fallback.

## Pilot 5 sizing, sources and tab handoff

The Debug fixture on Apple M4 Max opened a second controller with its own local WKWebView.
The first controller committed 202 pt on Start and 201 pt on the file grid, with 231 pt for
independently sized folders. After waiting for settings file work, a new controller reported
202, 201, 231 and Linked=false. The file target was then restored to 177 pt. The harness
requires an isolated LOUPE_CONFIG_DIR. The Start and folder-only preferences use a separate
test defaults suite. The native overview bench resizes, recreates the controller and checks
reflow at 500 and 3,000 pt. Its independent preference is isolated in the test too.

Full Recent received 14 entries in a native date group and loaded 14 of 14 images.
The test navigated to Favorites and back to Start. The kit tests cover opt-in sources,
image callbacks, native menu parity and switching unsupported sources back to native.
The 10,000-image grid retained the 24 loaded cards and original image nodes at index
4,492 with no additional scheme responses on return.

For the new-tab probe, add LOUPE_TAB_TRACE to the disposable fixture environment. Each
state transition records elapsed wall time, selection, running and ready flags, thumbnail
responses, window visibility and occlusion state. Snapshots can themselves delay a sample.
The following are individual runs, not distributions. CPU covers the synchronous newTab call.

| Variant | Main CPU ms | First sampled selected state |
| --- | ---: | --- |
| Show empty viewer, then build Start | 181.5 | 187 ms, no WKWebView yet. Ready by 373 ms |
| Stage in a separate window, then attach | 135.2 | 289 ms, document ready but paused until 359 ms |
| Bridge occlusion change | 114.4 | 339 ms, running and ready |
| Insert in group before building strip | 86.9 | 305 ms, running and ready |

The profile of the staged run showed redundant NSWindow tab group setup during strip refresh.
Inserting first removes this transient group. The trace showed roughly 190 ms from selection
to ready in the original run and a 70 ms occlusion lag in the staged run. The reveal watchdog
allows 220 ms after setup. Ignore a temporary hidden signal for up to 140 ms while the new
window remains selected, then resynchronize with AppKit. A genuinely occluded window parks.
The last trace reported occlusion, so the harness also explicitly tested resume. This is
evidence of handoff order, not proof of flicker-free compositor output. Test repeated rapid
opens, independent windows, full screen and slow storage on a physical display.

## Pilot 6 sidebar and retirement audit

WebFileBench sends a mouse click with detail 1 to the parent folder in the sidebar after
opening the 10k fixture. Pilot 5 timed out in the child. Pilot 6 opened the parent and
returned to the child. A programmatic click with detail 0 would miss this regression.
The grid retains single selection and double activation. HomeSidebarTests checks that
the first and second native mouse downs together open the folder once.

Before making WebKit the default, route file commands and rename through the focused
surface, cover Places, Sessions and Photos, and exercise recovery after repeated process
failure without falling back to the old browser. Keep native tool content independently
hostable. Test scoped folder search, keyboard navigation, presentation settings and focus
restoration in the page. HomeBrowserView and HomeSidebar still supply state to WebKit.
Move that state behind view-independent interfaces before removing the native views.
Replace control-specific tests with equivalent page interactions as each view retires.

## Pilot 7 tabs

The 1100 × 720 debug fixture reported 55.17 ms of main-thread CPU for Start.
WebFileBench waited for a nonempty tab image in both the folder and photo viewer.
Returning to the retained grid required zero additional image responses in this run.
These assertions check image availability, not image identity or compositor output.
MissionTabStripTests exercises pinned labels at 54, 63 and 100 pt. The largest
101 × 72 pt artwork uses a single 202 × 144 RGBA raster (about 114 KiB per tab).
Session tests exercise saving and reopening multiple pins, the last unpin and old snapshots.

## Pilot 8 restart and search

Run the debug WebFileBench twice with the same fresh LOUPE_SIZE_SUITE and fixture,
first with LOUPE_SIZE_PASS=write, then with LOUPE_SIZE_PASS=read. Use an isolated
LOUPE_CONFIG_DIR. The harness directs Settings writes to pilot-bench.conf beside the
fixture. The second process restored 212 pt photos, 195 pt independent folders, 204 pt
Start and 329 pt overview cards. Check that unlinking keeps the stored 195 even when
the slider starts at the HTML default.

The tab strip test drags the lower edge through its limit and reverses direction.
The registry test checks a pending folder's name and parent without creating a browser.
The catalog test checks a nested photo, missing file and a similarly named sibling.
The restore lookup samples at most 24 file IDs in the folder and 24 in up to 24
indexed descendants, matching the prior fixture's 24 mounted card budget. This is
a bounded fallback and can miss a sparsely populated cache. Check a cold network
mount and large tab groups on Intel before treating the sample size as tuned.

## Pilot 9 file editing

Use the debug --web-file-bench mode with LOUPE_EDIT_PROBE=1, an isolated
LOUPE_CONFIG_DIR and the existing LOUPE_WEB_PILOT_FIXTURE. Launch the test bundle as
a regular application. A background accessory process sometimes received DOM focus
without becoming the key window and correctly rejected file actions.

The edit probe made five folders and seven copies of one fixture photo in a temporary
directory. It exercised type selection, mixed rows in both directions, Home, End,
Shift selection and collapsed folders. F2 selected the basename. Escape left the file
alone. A duplicate target kept the editor open for correction. Retrying the name
preserved the existing target and moved the original on disk. Events were injected
in WKWebView. The menu path used the same browser entry point without clicking a menu.
FileViewWindowTests used a unique pasteboard and fixture-local Trash adapter. Verify
system Trash, restricted network volumes, IME and VoiceOver separately.

## Pilot 10 shared navigation and restored covers

Run the debug WebFileBench with LOUPE_PIN_PROBE=1 and an isolated fixture and configuration.
A fresh JPEG restored into a lazy pinned tab produced a 202 × 144 preview without constructing
a browser. ThumbnailStoreTests cover reopening the cache without another source read and
skipping unavailable or oversized files. The 8 MiB preflight is an experimental guard,
not a measured throughput threshold. Check slow volumes and memory before widening it.
LOUPE_SORT_PROBE=1 passed with the shared collection and sidebar, including viewer return
and name and date sorting against the injected search service.

## Pilot 11 tab lifecycle

Use the debug WebFileBench with LOUPE_SORT_PROBE=1. The linked layout check compares the
photo and folder geometry before and after resizing, then checks square mode and independent
width restoration in a second controller. The viewer path checks that no external demand
survives. At a middle position in the 10,000-item fixture, park the tab and verify that the
request empties. Resume and require a new visible prefix and the same anchor ID.
Keyboard probes require the actual key window, the current document and a focused grid.

On M4 Max, three isolated debug starts used 57.3, 64.4 and 69.5 ms of main-thread CPU in
startEmpty. These are individual samples, excluding asynchronous page readiness. The sort
probe passed the linked and separate checks, viewer return and resume at the same anchor.
Linked card widths measured 178.25 and 368.5 pt at two slider positions. At the end of
the 10,000-item sweep the probe reported 16 mounted cards with 16 loaded, peak 20 mounted
and 24 requested. The isolated edit probe passed. The full multi-window run lost key-window
status before the menu and tab-switch checks. Those checks remain open on this build.

## Pilot 12 reusable web presentation

HomeScreenWebTests mounts an independent WKWebView with 400 synthetic clips, a real
sidebar row and in-memory JPEGs. The same test reloads the document and verifies that the
replacement message handler works. A separate test checks range bounds, stale generations
and offscreen keyboard selection. These tests require no Loupe target or start fragment.

On M4 Max the isolated debug sort replay spent 53.3 ms of main-thread CPU in startEmpty.
At the end of the 10,000-item sweep, 16 of 16 mounted images were loaded. Through the
subsequent viewer return and middle-position resume, peaks reached 24 DOM cards and
32 requested slots. The search provider was injected. The pin probe returned 202 × 144.
The macOS console was locked during verification. Recheck foreground keyboard routing,
window handoff and native focus tests in an unlocked session before retiring the fallback.

## Pilot 13 live editing

In a debug BrowserLiveUITests run on M4 Max an atomic stylesheet save was observed
in computed style after 105 ms (20 ms sample interval). The test kept the original DOM
node and verified that HTML and JS changes during suspension produced a single reload
on resume. The watcher coalesces saves for 90 ms with 20 ms leeway. This is a single
observation of save latency, excluding native builds. The signed Live UI app passed the
10,000-entry sort replay, including the viewer round trip and parked-tab demand checks.

## Pilot 18, locked desktop

Apple M4 Max, arm64 debug, local synthetic fixture, isolated settings. The WebKit document
reported hidden. The scripted navigation and host measurements below do not measure display
latency, 120 Hz scrolling or key-window behavior.

- With LOUPE_FOLD_PROBE=1, select all five folders and seven JPEGs, click the WebKit
  disclosure, inspect native selectedEntries, select all again, expand. Ordered command
  counts were 12, 7 and 7. The folded set contained only files. No user files are edited.
- LOUPE_PIN_PROBE=1 returned a 202 × 144 preview. Two processes using one isolated size
  suite restored Start 204, overview 329, photos 212 and folders 195 with linking disabled.
- LOUPE_SORT_PROBE=1 checked native navigation, viewer return, parking and resumed image demand,
  and sort requests to an injected indexed provider. New-tab main thread CPU was 54.8 ms
  in this run. At the 10,000-photo landing point 16/16 DOM images were loaded. Through
  resume the observed peaks were 24 DOM cards, 32 resident indices, 523 KiB of compressed
  slots and 7.35 ms CPU for a range. These are sample peaks, not limits or process RSS.
  Both frame-driven sweep and stress paths explicitly skipped the hidden document.
- BrowserGridBridgeTests separately replayed 300 range changes over 10,000 synthetic clips
  without frame callbacks, checking 20 visible IDs, 32 slots and 16 KiB of dummy data per
  range. The independent WebKit clip host checked immediate and deferred JPEG delivery on
  successive document loads. This exercises the shared adapter without a HomeBrowserView.

## Pilot 19

Apple M4 Max, arm64 debug, locked session, isolated settings and the same synthetic photo
fixture. The application replay opened Recent, Favorites, Sessions (empty) and Places
(29 entries) in one WebKit document. It also checked a missing directory, an empty
filter, clearing the filter and native targets across folding (12 → 7 → 7).
Separate processes verified the pin preview and saved sizes. The indexed lookup was injected.

In the final sort replay, startEmpty used 49.94 ms of main-thread CPU. The 10,000-photo
landing showed 16 loaded cards out of 16. Through park and resume, observed peaks were
24 DOM cards, 32 resident indices, 523 KiB compressed and 7.33 ms CPU for a range.
These are single observations. Startup, cache population and concurrent compilation can
move the results. The hidden document skipped both frame-driven traces.

The separate clip host opened 400 entries via BrowserTab.open, attached the sidebar,
reloaded the WebKit document, received immediate and deferred JPEGs, projected the
unseen mark and selected the second clip via a DOM click. No native browser was created.
The 300-range replay checks slot residency separately from the interactive clip test.
114 selected Loupe tests passed. HomeScreenKit passed 786 of 789 tests. The same
three tests failed as on Pilot 18 (tabLeavesFieldsAlone, commandFFocusesField and
toastHidesAfterFadeAndReshowStaysVisible). Recheck with a key window on an unlocked desktop.

## Pilot 20

Apple M4 Max, arm64 debug, locked session. Use LOUPE_INDEPENDENT_PROBE=1 with the same
isolated fixture to bypass viewer construction. The host uses the real FolderBrowserSource
and ThumbnailStore. The first run exposed an anchor consumed by the empty loading snapshot.
A second run exposed a selection lost during verification. After the fixes, four consecutive
processes loaded all 20 mounted cards, clicked the second item, jumped to 45% of a 10,000-file
folder, navigated to its 1,301-entry parent and back, parked and resumed. The saved first
index was 4,492 in each run. The last run peaked at 36 resident IDs, 24 DOM cards and
428 KiB of compressed data. Neither process memory nor physical scroll latency was measured.

The full window sort replay used 58.06 ms main thread CPU for startEmpty. At the landing
point 16/16 mounted cards loaded. Through resume it peaked at 32 resident indices, 24 DOM
cards, 523 KiB compressed and 7.38 ms CPU per range. Navigation, filtering, missing folder,
folding, pin preview, size restart and injected search order passed. Hidden-page frame
traces were skipped. Four Node tests cover gesture deltas, lifecycle reset and a
Favorites drop over an expanded branch with revision replacement. Physical input, native
menu tracking and window movement require a foreground session.

## Remaining checks

Compare with native on the same real corpus and physical scrolling trace, including prolonged reverse scrolling, 120 Hz, Intel, SMB, RAW, rotation, unreadable files, actual Everything configuration, many inactive tabs, drag interactions, large accessibility text and VoiceOver. Include selection, restoration, and process termination in manual checks. Verify preview-to-full transitions separately. The pilot covers Start, direct folder browsing, Places, Sessions, full Recent and Favorites. Some native browser commands, trackpad interactions, table/card variants and keyboard editing are not fully represented.

## References

The design uses [WebKit's process model](https://docs.webkit.org/Getting%20Started/Introduction.html), Apple's [process pool deprecation](https://developer.apple.com/documentation/webkit/wkwebviewconfiguration/processpool), [script messages with replies](https://developer.apple.com/documentation/webkit/wkusercontentcontroller/addscriptmessagehandler(_:contentworld:name:)), and a [custom URL scheme](https://developer.apple.com/documentation/webkit/wkurlschemehandler). The handler finishes synchronously with a memory lookup so [cancellation](https://developer.apple.com/documentation/webkit/wkurlschemehandler/webview(_:stop:)) never leaves an outstanding disk task. See also [WebKit switches](https://webkit.org/blog/15054/an-html-switch-control/), [memory timelines](https://webkit.org/blog/6425/memory-debugging-with-web-inspector/), and [grid windowing](https://web.dev/articles/virtualize-long-lists-react-window).

## Pilot 21

On an Apple M4 Max with a locked desktop, three fresh Debug processes ran
LOUPE_DIRECT_PROBE=1 against the isolated WebFileBench data. Synchronous main-thread
CPU in ViewerWindowController.startEmpty (CLOCK_THREAD_CPUTIME_ID) was 26.80, 26.57
and 25.90 ms. This excludes async WebKit work, first paint and app launch.

Each replay visited Start, 14 Recent entries, empty Sessions, Places and 10,000 images
in an ordinary viewer controller. It checked the tab preview, selection, menu creation,
inspector toggle, filter, parent and Back. A rename changed a temporary copy on disk.
Applying the saved session in the same window restored the selected ID and viewport.
Parking released demand. A WebKit double click opened the selected file in the viewer.
Return reused the host. Turning off the pilot handed the folder to the AppKit adapter.
The PNG captures WKWebView only.

Adapter checks passed for folding, pins, search ordering and writing then reading sizes
across two processes. The hidden document skipped the frame stress loop. Physical input,
full screen, remote volumes and Intel performance still need live verification.

## Pilot 22

Apple M4 Max, locked desktop, Debug. The direct replay mounts local substitutes for
Everything, Web Images and Library. It verifies retained search text across navigation,
parking and Back, followed by the same 10,000-image replay as Pilot 21. An intrinsic
search field size previously shrank the host to 1100 × 159 pt and left the scroll
viewport at zero height. With independent content frames the host stayed 1100 × 720 pt,
the web surface 1100 × 609 pt and the scroll viewport 490 pt high. Opening a photo and
returning kept the ten matching entries, selection and filter. The shot is a WebKit
snapshot of the grid. It excludes the embedded tool pages and window chrome.

PhotosBrowserTests.directGridReturnsToAlbumWithoutNativeBrowser uses an in-memory
library to enter an album and check the selected asset after viewer return. Tool tests
check focus and section selection without service requests. This does not measure
real PhotoKit delivery, network results or interactive scrolling. The focused run
passed 174 Loupe tests, 23 kit tests and four JavaScript tests.

## Pilot 23

On Apple M4 Max, Debug, NewTabRoutingTests exercised two windows in one
AppKit group. The direct host kept the same strip through three viewer visits,
returns to Start and an explicit compatibility handoff. The compatibility test
also reorders, detaches and rejoins a tab before checking identity and filter.
Pilot 22 failed both identity checks. An initial plain accessory wrapper shrank
the row from 63 to 36 pt. Giving the wrapper an intrinsic height and correcting
its frame after insertion restored 63 pt on every visit (126 px capture).

| Synchronous main-thread CPU, ms | First | Second | Third |
| --- | ---: | ---: | ---: |
| Hide browser and lay out grouped viewer | 8.54 | 3.38 | 2.87 |
| Show Start and lay out window | 3.27 | 2.77 | 3.77 |

CLOCK_THREAD_CPUTIME_ID includes synchronous window layout and test checks.
This measures the shell without opening media. It excludes async WebKit work,
decoding, compositing and physical presentation. It is not comparable to the
Zoom Lab photo-open benchmark. The focused run passed 175 tests serially.
One filmstrip hover deadline had failed in the earlier concurrent run.
Verify full-screen menu reveal, drag and focus on a physical display.

## Pilot 28 checks

On Apple M4 Max, a Debug run of NewTabRoutingTests used
CLOCK_THREAD_CPUTIME_ID around the synchronous AppKit handoff from the direct
Start page to a grouped viewer without a photo and back. Each step includes
layout. The test checks that the tab strip retains its identity.

| Round | Show grouped viewer, ms | Return to Start, ms |
| --- | ---: | ---: |
| First | 8.32 | 2.61 |
| Second | 2.99 | 2.88 |
| Third | 2.63 | 2.08 |

The separate direct replay measured 31.11 ms of main-thread CPU for startEmpty.
The replay opened an actual fixture photo, detached and rejoined its window via
WindowRegistry, used the toolbar in both configurations, opened overview and
returned to the filtered folder. It also encoded and decoded a session containing
a two-item selection and a scroll anchor inside 1,000 matches out of 10,000 files.
The native fallback retained both IDs. Key status and fullscreen policy are
simulated. Capture is opt-in through LOUPE_TAB_CAPTURE.

These times exclude WebKit process work, photo decoding and time to visible
pixels. Physical tab dragging, macOS menu reveal, VoiceOver, Intel, network
storage and a matched comparison with the old browser still need measurement.
