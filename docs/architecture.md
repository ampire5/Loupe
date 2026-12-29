# Loupe architecture

Current code map. Start here, then read only the relevant subsystem and its tests. `Package.swift` is the authority
for target dependencies. Update this map when ownership, target boundaries, persistence or cancellation changes;
historical documents under `docs/superpowers/` explain decisions, not necessarily today's implementation.

## Targets and boundaries

| Target | Responsibility | Entry points |
|---|---|---|
| Loupe | AppKit lifecycle, windows, input, source adapters and coordination | `Sources/Loupe/AppDelegate.swift`, `Sources/Loupe/WindowRegistry.swift`, `Sources/Loupe/ViewerWindowController.swift` |
| LoupeCore | Navigation, image/cache policies, decoding, configuration and persistence | `Sources/LoupeCore/ImageCache.swift`, `Sources/LoupeCore/ThumbnailStore.swift` |
| LoupeRender | Metal resources, tiled pyramid loading and rendering | `Sources/LoupeRender/MetalPyramidLoader.swift`, `Sources/LoupeRender/TileRenderer.swift` |
| LoupeInspector | Reusable browser inspector presentation | `Sources/LoupeInspector/BrowserInspectorController.swift` |
| LoupeDirector | Built-in Director plugin activation, timing and composition policy, feedback scoring | `Sources/LoupeDirector/DirectorPlugin.swift`, `DirectorPolicy.swift`, `DirectorExample.swift` |
| LoupeSettings | SettingsKit integration and application settings pages | `Sources/LoupeSettings` |
| LoupeBench | Executable measurements of core/render/UI paths | `Sources/LoupeBench/main.swift` |

The executable assembles the targets. Core does not depend on the executable or render target; it uses loader
abstractions. System modules CTurboJPEG and CJXL expose native decoders; CHeif is also used by the bench.

## Ownership and lifetime

- `AppDelegate` owns the process-wide image cache, thumbnail store, database and position/recent/session stores.
  It creates windows through `WindowRegistry`; windows do not create independent copies of these caches.
- `WindowRegistry` retains one viewer controller per window, tracks window visibility and selects the cache's
  active session. `MissionTabSessions` owns the selected logical tab and inactive tab snapshots for each window.
- `ViewerWindowController` owns the AppKit view hierarchy, source adapters, panel presentation and one
  `ViewerSession`. `ViewerView` handles input/visual motion; `RenderLoop` owns the render thread.
  Both display clocks check the owning run loop before touching renderer state. A deferred
  callback from the main transaction during a Space switch leaves the pending frame for that owner.
  Check the gate with `--cinematic-bench --clock-owner` and fullscreen hide/return during motion
  with `--cinematic-bench --space-loss --use-renderer-receipt` and two photos in a debug build.
  `ActiveViewerContent` owns the mounted PDF reader or photo comparison and their visibility,
  replacement and teardown. The window mounts the view, coordinates focus and retains the underlying
  browser and viewer. Hiding suspends work without replacing the view. Overview suppresses PDF search
  and reading updates. Callbacks must still belong to the live reader or comparison. Closing preserves
  the final PDF tab snapshot or transient comparison flag for registry observers. The comparison pair
  remains registered until session teardown. See `ActiveViewerContentTests`.
  `SurfaceColourPreview` leases the visible photo to local control-surface clients via the opaque
  `colourToken` in the reply. A matching `colourBefore:<token>` bypasses both pages’ final correction
  cubes in the render snapshot. Release with `colourAfter:<token>`. The lease also ends on focus or photo
  change, Home, window closure, or 1.2 seconds without renewal. An absolute deadline rejects late renewals even when expiry is still queued. Folder settings and the live cubes stay
  intact. `SurfaceColourPreviewTests` covers expiration, repeated input and stale tokens.
  Raw trackpad contacts distinguish held folder and toolbar swipes from unpressed photo and filmstrip swipes.
  Primary click handling pairs light contacts for the status bar and plain presses for the browser. Force
  pressure invalidates both candidates before the mouse button is released. Horizontal
  swipes can reverse along the locked axis without lifting. Viewer slots sit in front of filmstrip chrome.
  While the pointer is in a shown slot, the floating filmstrip keeps its visibility so the slot's frame stays stable.
  `StripController` previews the trackpad candidate with a fixed centre mark and position count, then commits the
  viewer session on release from momentum or rest. The short visible snap can be interrupted from its last frame.
  A hover caption adds cached photo facts only after a longer dwell and discards stale reads on pointer movement.
  Trackpad travel past a folder boundary is capped relative to the end thumbnail, so a fling preserves the centre
  target and can reverse promptly. The tools occupy the area above the right edge and yield to an active scrub.
  `StripController` fits the configured height to the viewport and restores it on growth without writing settings.
  The floating strip's reveal zone follows the fitted thumbnail height, within 20–44 pt above the window edge
  or playback transport. The strip holds while the pointer is over its controls, slightly past the bottom of
  the window or using an interaction. Outside pointer monitoring exists only for that hold.
  `StripVisibilityMotion` animates the row and its tool capsule on their layers, leaving the overlay layout in place.
  AppKit feedback marks panel changes, zoom
  stops and limits, photo boundaries and committed folder changes. Logitech feedback uses MouseService.
- `WindowToolbarController` retains the native toolbar and hosts the guarded AppKit compatibility operations
  for fullscreen reveal. Switching sources preserves common native spacers and items shared by identity in the same order.
  `ViewerToolbarController` reflects the session's zoom state in the native controls. Switching between Manual and
  SmartZoom replaces only the preset group in the active toolbar. When File View is active, the viewer's next
  toolbar layout picks up the current group on return. The zoom percentage opens the full controls in narrow windows.
  `ViewerWindowController` reconciles `fullscreen-tabs`, the viewer pin and stats layout
  on tab strip layout, logical selection and settings changes. In the viewer, the default auto mode hides tabs and toolbar
  together. The shown mode keeps the whole header stable, and File View keeps its toolbar pinned.
  `MissionTabSessions.Snapshot` stores the fullscreen viewer pin per window with the tabs mode it overrides.
  Restoring only pinned tabs preserves this choice. File View never writes its own pin into the viewer preference.
  Changing `fullscreen-tabs` clears the override. Older snapshots use the configured mode.
  `ViewerToolbarVisibility` derives the windowed reveal, fullscreen and status decisions from the current intent.
  The controller applies native auto-hide before the final visibility command and leaves unselected tabs alone.
  Fullscreen entry installs AppKit's edge tracking before the active surface applies pinning to the native host.
  Returning from File View reapplies the viewer's windowed reveal policy as soon as the viewer toolbar is restored.
  Layout requests coalesce into one deferred main-queue update, skipped after close or
  fullscreen exit, to avoid mutating AppKit chrome during layout. This adds no polling or recurring timers.
  File View restores the saved sidebar preference when its window becomes active and when settings change.
- `ViewerSession` owns playlist, displayed cache entries, transform, spread and navigation intent. Loading and
  residency belong to the shared cache. `close()` stops watchers/tasks and unregisters its cache/thumbnail requests.
  Manual zoom and pan update the tab's bounded `AspectZoomMemory`. Pan-only SmartZoom records manual zoom
  edits and applies its subject framing to the remembered view. A new photo or revisit uses the latest framing
  within 2% of its oriented aspect ratio, including across folder changes. An unseen ratio uses the folder
  opening zoom. Fit modes are recalculated for the new photo, and free zoom follows the selected carry rule.
  Cache refinements keep the displayed view. Window snapshots store each tab's groups and optional Keep Zoom
  override and restore them before opening its content.
- `EmbeddedPlayback` is created per viewer only for filesystem media. Loupe owns media selection, the
  poster, provider activation and standalone handoff. FrameScrub supplies the remote picture, transport
  and playback engine through the separately installed `local.framescrub.playback` extension.
- `ViewerMetadataLoader` owns the viewer info panel's selected file, stat/result and read/pending task lifetime.
  The controller owns panel layout, hold policy and diagnostics. It applies the global information panel font size
  from `Config` at setup and when settings reload. `BrowserInspectorLoader` is the separate browser
  selection pipeline; it must not be confused with the viewer loader.

- `CheatSheetBindings` adapts `InputMap`, native menu shortcuts and gestures to the shared SettingsKit
  `CheatSheetView`. SettingsKit owns the dark HUD, search focus, scrolling and reflow. `ViewerWindowController`
  routes Escape and page scrolling while it is open. Settings uses the same `KeyMap.gestures` descriptions as
  read-only mouse table rows.

## Important flows

1. Finder/menu/argument or `loupe://open?path=…` → `AppDelegate` → `WindowRegistry.open` → controller → session playlist/focus.
   `OpenLink` decodes the percent-encoded absolute file or folder path before tab routing or instance handover.
   `OpenRequests` classifies external paths and drops on shared blocking slots. External events reach the router
   in their arrival order, with up to two batches probing ahead and 64 total pending. A drop retains its
   originating tab and is cancelled if that tab closes. [Open path measurements](bench/2026-11-26-open-requests.md).
   After delivering an external open event to the viewer, AppDelegate can request application activation on
   the next main-queue turn if the same app still has focus. Delayed results recheck the foreground app before
   bringing windows forward. The app menu uses the bundled image document
   types for its default-app commands and checks the application URL selected by Launch Services.
   Directory opens and sibling navigation prepare the playlist on `FolderPlaylistPreparation`. A named photo
   opens immediately while the names-only and stamped listings prepare the folder's selected sort off main.
   If the preference changes while listing, the shared preparation worker reorders the snapshot. The session
   checks its playlist generation and current folder before applying it. An explicit open can replace a
   snapshot of the same folder.
   A superseded direct folder open skips listing if it has yet to start. If its filesystem call is already
   running, cancellation discards the returned entries before filtering or preparing its playlist.
2. Session focus → `ImageCache` planning → file read/decode/Metal pyramid → qualifying entry → session →
   `ViewerView`/`RenderLoop` snapshot → `TileRenderer`. Keep the shown image pinned until its replacement is ready.
   The loader supplies Metal allocation estimates for planning and upload reservations, and actual allocation sizes
   for resident levels. The cache uses them for its limits and eviction. Full eviction clears the textures
   before dropping the pyramid, including when a hidden viewer still holds a reference to it. The process
   footprint also includes rendering surfaces and resources held by other subsystems. When inactive full
   photos compete for the keep share, `CacheOwners` ranks resident level 0 by the observed full-decode
   latency per extra byte above preview. A JXL preview that delivered level zero supplies that timing too.
   The active session keeps its current photo and visible pages stay
   pinned. See the [four-tab cache replay](bench/2026-11-24-photo-cache-memory.md#cost-sensitive-tab-retention-at-2-gib).
3. Home browser → `LoupeHomeSource`, `FolderBrowserSource` or `PhotosBrowserSource` → streamed listings and
   thumbnail requests. The app supplies data; HomeScreenKit owns browser UI, selection and sorting interaction.
   New Tab (⌘T and the native plus) opens `MissionStartPage` through `WindowRegistry.newTab`.
   Folder opens, new windows and session restoration keep their own routes. The retained page
   is a browser destination. The native fallback shows up to three recent collections.
   The retained window shell uses NativeStart69. Leaving Start cancels cover work and returning resumes it. `MissionTabStrip` observes logical tab state and reuses
   prepared pictures from `CompactTabPreview`. Home reserves the strip's height inside its
   split panes to keep the system titlebar above the File View controls.
   See `NewTabRoutingTests`, `MissionTabStripTests` and `RecentNavigationTests`.
   A viewer cancels a pending same-tab Recent availability check when a newer card is chosen or the user leaves Recent.
   Explicit opens in new tabs and windows keep their independent checks.
   File View uses the kit's ordered multi-selection for context and Edit menu commands. `FileViewCommands`
   reads and writes file URLs through the system clipboard. `FolderBrowserSource` runs one filesystem batch
   at a time off the main thread through `BrowserFileActions`. Moves update the same path stores as renames.
   File cards use the same standardized path as `BrowseTarget`, including for aliases such as `/tmp` and
   `/private/tmp`. Returning from a photo in an already-open folder keeps the browser instance and its filter
   and selects the viewed frame. Loupe presents an action to clear a name filter when it hides the frame or all matches.
   `NativeFolderPresentation` retains the return card's identity through provisional listings and layout changes
   until the completed grid presents that card in its viewport. The current photo takes precedence over a saved
   browser anchor, including on return to a restored tab or a recursive listing. `ZoomTransit` waits for matching
   current geometry and texture for the reverse flight. If the bounded animation wait expires, the viewport request
   still resolves with the listing. User navigation cancels the pending reveal. See `--navigation-return-probe`.
   Read-only volumes and permission errors remain ordinary failures in single and batch removal.
   Trash failures on volumes without a Trash share one permanent-delete confirmation. Changed folders
   refresh through the current listing stream, or through a single reload for recursive views.
   File View pauses the covered viewer's folder watcher. The browser owns visible listing updates;
   the viewer records missed folder events and refreshes on return when needed.
   Local File View folders send one stamped filesystem listing. Shares can still send names ahead of stamps.
   A remembered or catalog listing can supply the grid while live enumeration runs. Closing or changing the
   listing discards a finished enumeration that has lost its request.
   For a newly opened folder with stamped photos, the source submits a thumbnail request with no visible
   files while HomeScreenKit orders the grid. The store reconciles the catalog before or alongside layout.
   The viewport then chooses the thumbnails to generate. The listing token guards delayed preparation.
   File View checks the filesystem type of ZIP, CBZ and CBR paths in its listing worker. `ArchivePath` shares the last
   known types with file readers and UI callers so a directory with that suffix can use ordinary file entries
   without synchronous filesystem checks during presentation. ZIP entries keep their existing URL and catalog keys.
   `ArchiveReader` reads CBZ through the ZIP directory and streams CBR members through the libarchive linked
   statically by `CArchive` from the pinned recipe in `scripts/build-deps.sh`.
   Solid RAR4 members share a dictionary and are decoded in order with libunarr.
   `FolderBrowserSource` normalizes the URLs used by photo marks in the background task that orders them.
   A new listing cancels that preparation and only the current listing can publish its marks.
   Grid and sidebar favorite commands share `BrowserPlaces`. It keeps the existing ordered `browser_pins` rows,
   commits changes before publishing them, and notifies every Home window sharing the store. The sidebar separates
   Favorites from system Places and exposes the same ordered folders as a separate Favorites source.
   The source uses the normal folder cover queue and resolves each favorite's catalog location independently.
   File View displays a partial cover from the catalog before listing a folder whose full cover is missing.
   The same queue request completes the cover, and the preview follows the request's cancellation and layout checks.
   A local folder cover can prepare two selected images concurrently within the existing background reader and
   decode pools. It publishes them in selection order. Share and archive covers prepare one at a time.
   Recursive browsing sends flattened image entries through the existing thumbnail and viewing-history flow.
   Opening a photo from that grid passes its listing, root sort and name filter through WindowRegistry to the
   viewer. ViewerSession shows the photo while a shared worker prepares the sequence. Later opens and navigation
   cancel unfinished preparation. The resulting snapshot supports normal file thumbnails and viewing history;
   single-folder watches and re-reads do not replace it.
   The walk is cancelled when the browser changes listing. The thumbnail catalog keeps its last successful
   result in a separate table by volume and folder and serves it provisionally during a fresh walk.
   New-tab folder commands from both the sidebar and the grid go through
   `WindowRegistry.browseInNewTab` and start the new logical tab in the window's browser. The original
   tab retains its listing, selection and viewport. `HomeBrowserView.showsFolderSectionControls`
   enables the sticky folder heading in mixed listings. The kit keeps the collapsed selection for
   restoration and excludes it from editing commands. See `NewTabRoutingTests` and the kit's
   `MixedFolderWindowTests`.
   Sidebar search uses the loaded tree under visible rows. Only an explicit Shift-/ search calls
   HomeScreenKit's `HomeEverything.IndexedFolderSearch` in both the native shell and HomeView.
   Everything sorts folders by name, path, modification date or indexed byte size before paging.
   The kit maps one page against a mount snapshot, displays the indexed sizes beside parent paths
   and cancels superseded searches. No result probes or mounts a share. See the kit's
   `IndexedFolderTests` and `SidebarFolderSearchTests`.
4. Viewer info selection → `ViewerMetadataLoader` → stat → thumbnail catalog metadata or `PhotoMetadataCache` →
   panel refresh. Size can publish before metadata. A replaced/stopped request cannot publish, even after returning
   to the same URL.
5. Session/position changes → app-owned stores → `StateDatabase`. The primary app opens the database and promotes
   the previous run on a worker before handing the stores to AppKit. AppKit captures window snapshots on the main
   actor. The session store runs listings, restoration reads and explicit mutations on its serial queue.
   The workspace snapshot saves native fullscreen state per window. Startup builds the saved windows,
   then enters fullscreen for the recorded windows sequentially, back to front. Older workspace files
   use the legacy active-window fullscreen preference for their first window. The Sessions destination
   prompts on open: add all saved tabs to the current logical window with fresh local IDs, or restore
   their saved window groups in new windows. Sessions store pinned tab
   indexes alongside the selected logical tab. Pins keep Home windows in Last Session, and removing
   the final pin can replace an otherwise plain Home session. On a normal launch with full-session restoration
   disabled, the app restores only those pins, retaining their window groups and selected tab when it was pinned.
   Startup reads the previous run's snapshot only. It and the Sessions listing leave the current run's debounced
   snapshot alone. Save Session As checks the name and writes in the same transaction. Replacement confirmation
   is tied to the record's revision, so a later edit or recreation requires confirmation again.
   [Session command measurements](bench/2026-11-26-sessions-and-metadata.md#session-commands).
6. Shared subject detections → `CompositionOptions` and `SubjectFraming.composition` → physical circle support and
   protected regions → `SubjectComposition.resolve` → feasible pan before minimum outzoom. `BrowseFraming` owns
   cross-photo centre memory; current-photo constraints always win. The profile editor owns only its draft;
   `DetectorProfileFiles` serializes profile writes, and tab/folder options use the existing config layering.
   When the context editor is enabled, `ViewingProfile` gives each detector profile and Vision a saved
   version and a persistent working copy in detector preferences. `ViewerWindowController` selects one
   working copy for the app, layers its framing and transition keys over folder values, and applies camera
   overrides to the underlying profile. Context and montage preferences mirror that selection for the
   existing viewer controls. A different window reconciles on activation, avoiding background replanning
   during a drag. Story filters, replay position, manual pan and zoom stay local. The explicit profile
   editor still writes the underlying detector rules. See `ViewingProfileTests` and the two-window
   `LOUPE_BENCH_VIEWING_PROFILES` path in `ZoomCarryBench` (isolated preferences only).
   `ThumbnailStore` also exposes category counts and paged all-of queries through `SubjectIndex`
   in Catalog.db. A file_subjects insert projects Vision and mapped detector boxes into subject_hits
   in the same transaction. Each subject_scans row retains analysis identity, orientation, version
   and searched kinds. Only one analysis may satisfy a combination. Files changed or removed lose
   every scan, while clearing thumbnail bytes preserves them. Removing the catalog removes this index.
   Historical import is explicit. `LoupeBench subject-index <Catalog.db> [category ...]` populates the
   index without opening photos. App callers request one cancellable batch at a time, pausing on an
   unchanged cursor during foreground loads. See `ThumbnailDatabaseTests`.
   File › Search Objects imports historical detections before presenting the query.
   Start › Collections and File › Collections navigate to `LibraryPage.location`. The viewer captures
   the folder and photo before leaving the viewer. `LoupeHomeSource` creates one retained `LibraryPage`
   per host. `DirectToolPage` parks it during grid navigation and restores it on Back. Hidden pages
   cancel searches and suspend thumbnail tasks. `LibraryBrowser` owns the native navigation row.
   `CollectionWeb` keeps one Svelte page for the catalog and Filters. CategoryPageState retains the
   combination and scope. Filters.svelte sends label edits and grouping changes to the driver.
   It cancels superseded searches and checks the generation on result requests. LibraryFacets
   streams the matching rows once on a separate read-only connection. LibrarySearch resolves
   volumes and groups those hits. Only display strings and page indices cross to WebKit.
   A person can match elsewhere in the set independently of the photo-level predicates.
   `LibraryCollection` opens short-lived read-only catalog connections off the store actor for the
   set list, facet ranking and the detailed frame map. Cached artwork stays with ThumbnailStore.
   `CollectionWeb` hosts the year feed, studios, cards and set map in a bundled Svelte page
   (`Web/Collections`). The bridge maps tracks to selected grid entries
   in natural file order. Opening the full set goes through ordinary folder or archive navigation.
   The host handles local Back and Forward before leaving Collections. ViewerWindow sends
   side-button events through MouseButtons also when the folder grid is parked. Opening a
   frame keeps the collection route below the ordered viewer playlist. The track count opens
   a filtered grid instead. App.svelte derives a topicPager from the groups and order.
   Page and display-mode changes reuse the prepared order and preserve the per-set match index. App.svelte retains each topic's controls and page on Back.
   For compound queries, LibrarySearch attaches the catalog studio to each group. CollectionWeb
   keeps the current query rows, applies studio selection and order off the main actor and shares
   that order between previews, Open Grid and the viewer. Changing the presentation reuses the query.
   Exercise with LibraryCollectionTests, LibraryResultOrderTests and debug --library-bench.
   ViewerWindowController.showLibraryMatches captures the viewer photo, File View selection or
   context-clicked entry before presenting LibraryMatches. Its SwiftUI tasks read scoped facets
   and submit a single-label LibraryFilter independently of the retained Collections filters.
   The draggable overlay stays within the window and retains its top-left position across photos.
   Closing removes the host and transient event monitor. Pinning reuses the host.
   A map request resolves the
   folder by volume and path on page activation and expires on hide. CollectionWeb passes
   the selected photo's natural-order index to Map.svelte for the matching folder only.
   Pinning in the viewer retains a window-local LibraryMatches host next to the
   photo. updatePinnedLabels follows infoPhoto and releases the host on hide.
   Scope changes cancel outstanding reads. Previous rows remain visible without hit testing or
   accessibility until the next result replaces them, including an empty result. Set scope stays
   stable across siblings. Both File View inspectors use BrowserInspectorController.installSupplement
   to host the same LibraryMatches card after the summary. Inactive inspectors clear the card and
   cancel its tasks. The inspector target has no dependency on application navigation.
   Cast and genre directories share CollectionRoute.topic. LibraryCollection.readTopic
   deduplicates providers, orders matching IDs within sets and checks the mount
   snapshot without probing each file. Only counts and availability cross to the web
   view. The native driver validates the topic, set and index and checks the map again
   before opening a filtered playlist. topics.mjs pages the grouped results without
   materializing every photo in the DOM. On a label artwork miss, labelCover checks
   lower-ranked cached examples before attempting mounted originals. Global facets
   count missing mounts separately. Exercise LibraryCollectionTests, topics.test.mjs
   and --library-bench --history-only.
   ViewerWindowController.goToSetOnDisk takes the current playlist photo or the result
   card's first file. It skips the intervening results history entry when returning to
   the retained catalog. DirectFolderHost resolves the selection against the live listing.
   `CategoryPageState` owns history, current folder and frame navigation for the page.
   LibraryCollection.readMap keeps the highest above-threshold score for each label and frame.
   CollectionWeb supplies ordered hits and parallel scores to Map.svelte. timeline.mjs draws
   short gaps in genre tracks without changing the hit lists or search. The filmstrip requests
   up to nine neighboring previews. In the photo viewer, StripController handles ordered
   file playlists without registering a folder listing. ThumbnailStore.sourceCell reads the
   individual catalog thumbnail or uses the cancellable cover lane on a miss. Hiding the
   strip or switching tabs cancels these source loads. Frame actions validate the active set and index and request
   immediate cinematic arrival through ViewerSession.openSource, subject to viewer settings.
   The web page receives display metadata and opaque IDs. Only the native bridge resolves a URL,
   fetches a thumbnail, opens a file, or submits a query. Scheme tasks cancel on stop, queued
   work pauses while hidden. Filters.svelte owns the search controls. A failed web document can
   be reloaded through Refresh Index. See [the measurements](bench/collections-rendering.md)
   and debug --collection-web-bench.
   File › Catalog Maintenance opens CatalogMaintenanceWindow. CatalogMaintenance reads
   one folder at a time per worker on a separate read-only connection. MountedFiles
   verifies mount identity for negative results and rejects incomplete probes. No
   filesystem probe runs in a write transaction. The user can optimize only or approve
   removal. A second pass rechecks candidates and the thumbnail store checks the
   catalog generation, file ID, location and revision before deleting in small transactions.
   Stop preserves committed batches. See CatalogMaintenanceTests, MountedFilesTests
   and [maintenance measurements](bench/catalog-maintenance.md).
   PassiveLibrary on ThumbnailStore records real window visits in library_visits when stamped
   thumbnail requests have file IDs. The subtree walk does not register visits. CollectionSets
   includes visited folders, previously scored folders and folders with current object hits. LibraryBrowser checks a revision on
   activation. Passive work is off by default without a configured detector or preview worker.
   Only the default catalog projects saved detections. With explicit required providers,
   detections stay in the subject index for framing and object search. LibraryObjects combines
   current subject hits, object scores and positive count labels at read time.
   Attention saliency stays in the framing index because it does not identify an object. It counts each
   matching file once per kind. LibraryCollection uses the same projection for set maps, topic
   membership, offline counts and fallback artwork. The unfiltered directory uses the label
   index for counts and cover candidates. Scoped queries start from eligible files.
   LibraryTerm.attention supplies optional local directory priorities. CollectionWeb
   sends the family priority with each tag. The Attention order in categories.mjs
   uses photo counts for ties and leaves the topic playlist and cast order alone.
   Web/Collections/categories.mjs groups events with genres and quantity refinements with
   their parent objects. LibraryBrowser keeps one active quantity per object in a combination.
   On enable or a detector/provider change, PassiveLibrary walks previously visited or
   analyzed folders by ID, yielding to recent visits. The sweep uses cached previews only.
   PassiveDetection checks each pass against subject_scans, including successful empty scans,
   and writes revision-checked preview hits without replacing file_subjects. Preview keys
   hash the single pass identity. The external manifest includes missingProviders, existingScores
   from required providers and available primary hits. Reset, pause and input cancel inference.
   SequenceEvidence reads existing scores and current subject scans in natural folder order
   after a passive pass, including already classified folders. It computes proximity separately
   from classifier cues with two spatial matches. Two observations within three images
   confirm an accent run. A bridged gap can carry a phase without a direct model score.
   The passive worker applies only changed sequence-v1 rows in revision-checked batches
   and yields to navigation. These binary event facets feed collection maps and search.
   They never satisfy a missing classifier. PassiveFolder tracks changes to file
   identities, scans, detections and scores using SQLite triggers. The worker
   reuses a completed folder revision while provider and detector inputs match,
   sharing natural order with the sequence pass. See PassiveLibraryTests.
   In Zoom Lab the passive worker also measures one cached thumbnail at a time
   after classification. CropQuality decodes off the store actor. The catalog
   stores the 12 × 12 descriptor in crop_quality, separate from searchable
   labels. Stamp changes and deletion invalidate it. Input cancels the pass.
   A missing thumbnail is skipped without requesting source bytes.
   With LibraryPreviewExecutable configured it retains
   a bounded queue of folder identities after navigation, resolves missing unclassified
   previews one at a time through ThumbnailStore.generate at cover priority, and checks
   volume, file ID and stamp before caching. The child only receives staged previews.
   It yields to viewer input,
   cache activity, manual indexing and pause. Resetting the store cancels queued work.
   An optional LibraryPriorityExecutable handles one independent per-image
   LibraryPriorityProvider from LibraryRequiredProviders. PriorityPreview queues
   only missing scores for the selected item, then up to two neighbors on either
   side in viewer order. Window and Story also submit the key viewer’s actual
   sources and forecast (up to five distinct files in one directory), even
   if masks are complete. This independent pass does not reorder temporal
   providers. The normal thumbnail generator supplies the JPEGs.
   After a 200 ms settling period the shared worker can use ready previews
   before unrelated thumbnail jobs finish. Its short neural-engine pass can
   run during a camera move. It retains an in-flight neighbor on a step and
   cancels on a different set, pause, or reset. The regular pass retries misses.
   After 900 ms without input the regular pass starts with the batch containing
   the selected file. Positions retain folder order for sequence classifiers.
   Passive score commits notify LibraryMatches for the affected folder. Its
   Analysis menu reuses LibraryCommands for an explicit reanalysis. Manual work
   waits for the passive worker to finish. After cancellation the external
   process retains its slot and staging files until its termination handler runs.
   ViewerThumbnailQueue serializes complete window registrations. It keeps
   one running operation and replaces the waiting snapshot on each move.
   Closing replaces the pending snapshot with unregistration. A weak drain
   callback lets ViewerSession.prefetchActions read scores for the current
   file and up to two neighbors on either side. Navigation and close cancel the
   previous read. Passive and manual score commits refresh the window. ThumbnailStore
   queries existing scores by registered file ID and stamp at utility priority.
   Neither first display nor rendering awaits a score or starts inference.
   CameraAction reads an optional camera-actions.json array once from the local
   configuration directory. An example rule is
   `{"provider":"activity-v1","label":"play","subjects":["cat+toy"],"threshold":0.65,"scale":1.1,"speed":1.15,"dwell":0.9,"grammar":"exchange"}`.
   CameraStory uses the strongest supported labels on up to two neighbors each
   way in viewer order, stopping at folder boundaries. Unknown neighbors cannot
   establish a change of scene. CameraSet streams scores for the physical folder
   on an independent read-only connection at utility priority, counting one
   label per qualifying file. ViewerSession keeps only the histogram, cancels
   it on folder change, context disable or close, and coalesces refreshes for
   500 ms after score notifications. Within-folder navigation reuses the result.
   At least six votes are needed for prevalence (recurring at 50% or more,
   rare at 20% or less). Neither context source can introduce a new subject.
   A changed file stamp invalidates the histogram. A refreshed histogram only
   requires a new plan when the applicable prevalence category changes.
   Manual analysis reports committed changes even when interrupted.
   Optional grammar values are dialogue, exchange, parallel, progression,
   cadence, observation and accent. They bias eligible opening shots, transitions
   inside the montage and Flow sequences. Explicit photo transition settings
   still govern navigation. See CameraStoryTests.
   ZoomRules.applyActions requires scene context, allowed subject kinds and
   nearby detections for a pair or one distinct location for a single subject.
   Smart framing and CinematicPath consume the selected regions. MontageAnalysis
   attaches timing to the winning interaction. MontagePlayback stages late results
   for the next new phrase or rebuild, preserving paused views and scrub history.
   See CameraActionTests and MontagePlaybackTests.
   `SequenceLab`, `MontagePlayback` and `CinematicController` signal transport changes to
   `ViewerView`. It coalesces synchronous stop/start pairs and samples only the active engine.
   `ViewerWindowController` binds that state to the toolbar, sidebar and short transport cue.
   The readouts in `StatsBar` and `ViewerToolbarStatusView` sample the running clock at 10 Hz
   without calling the image status, framing or layout planners. Holds use elapsed wall time.
   Pause, an unavailable clock, loss of visibility and teardown stop the sampling task.
   See `MontagePlaybackTests`, `ViewerToolbarWorkflowTests`, `ViewerToolbarStatusTests` and
   the isolated `LOUPE_BENCH_TRANSPORT` path in `ZoomCarryBench`.
   `DirectorCaption` combines the event map and beat with the layout actually presented.
   `SequenceLab` attaches it to `ContextReadout` after fallback and crop decisions.
   The single-photo transport uses the active montage segment and current event.
   `DirectorStatus` feeds the compact and expanded toolbar, stats line and tooltips.
   The stored plan and its duration remain independent of status visibility.
   See PassiveLibraryTests and the debug --passive-bench.
   AnalysisMenu in LibraryBrowser controls the same LibraryCommands job as the File menu and can
   rerun the selected set. LibraryRequiredProviders lists the local classifier revisions expected
   for passive coverage. When set, it also limits classifier and JSON imports to these providers. Existing scores of another provider no longer exclude a file when this
   list is configured. LibraryCommands writes a device hint beside the temporary manifest while
   the child runs. Auto requests NE in the foreground and GPU in the background. Visible camera
   motion requests pause even with a manual device preference. The external worker owns model
   selection and must honor hints between predictions. See [analysis timing](bench/library-analysis.md).
   PredictionReview reads all scores, including subthreshold ones, for LibraryReviewProvider on
   a separate connection. LibraryReview writes manual judgments to library_review, isolated from
   search and classifier imports. File deletion or revision invalidates them. Clearing the catalog
   also clears reviews. Test with PassiveLibraryTests and --passive-bench MANIFEST --review.
   File > Indexing > Index Folders or Archives can rerun the configured classifier even for already indexed photos.
   Its separate archive option expands only direct archive children of the chosen folders off the
   main actor. File > Indexing > Reanalyze uses the visible folder or current photo’s parent without expansion.
   Manual analysis accepts folders and archives. LibraryCommands lists ZIP, CBZ and CBR through
   ArchiveReader and checks the archive stamp before analysis and before importing results.
   LibraryIndexer keeps each member’s existing virtual URL. For archives, classifierInput stages
   JPEG previews under catalog IDs in the private job directory. The review sheet reads the selected
   original through ArchiveReader and checks the member stamp. Run --passive-bench MANIFEST
   --review --archive to exercise both passes and the review window with a temporary ZIP.
   The full-resolution local analyzer runs only on explicit user request via LibraryCommands.
   The command writes revision-bound records in a temporary directory, waits off the main actor,
   terminates the child on cancellation and imports the completed output in checked batches.
   `LibraryCommands` owns one cancellable indexing job for explicitly selected folders, skips
   subfolders and symlinks, and hands one file at a time to `LibraryIndexer` on `ThumbnailStore`.
   The reader and detector use a background task and yield to foreground loads between stages.
   Indexing and viewer framing share Vision and ModelDetector. An optional second model
   runs serially for an explicit label list, releasing the model lock between passes.
   DetectorSetup.analysisID includes the active supplement and labels. Cancellation or
   inference failure discards both passes before persistence. Optional classifier imports use
   `library_scores` with independent provider identity and revision checks. No network service
   is needed. `LibrarySearch` resolves mounted volumes and groups matches in natural filename order
   against catalogued images. `CollectionSource` supplies result covers and the existing browser grid.
   The viewer opens an ordered playlist for a selected group or the grid's photos.
   See [Object search](object-search.md), `LibrarySearchTests` and the debug `--library-bench`.
   With selected protection and positive `adaptive-context`, `SmartComposition` separates
   required subjects from additional mapped detections. `SubjectComposition.resolve` compares the protected
   group and a wider framing using the actual viewport. The worst lost fraction per additional category
   determines how much scale the wider view can give up. Other protected head classes remain required.
   See `AdaptiveFramingTests`.
7. Zoom menu crop shortcuts (⌥1/⌥2, plus Shift to save and advance) route only to the key viewer; repeats and
   attached sheets and text input are rejected. `MainMenu` admits only these Option-digit commands alongside
   the existing Command/Control shortcuts. The viewer shows intent/file confirmation after successful persistence.
   Normal-viewing confirmations and frozen per-object notes are independent; missing labels remain unknown.
   Explicit reference command → `ViewerView` commits the zoom target and stops inertia/elastic motion →
   `ViewerFramingLearning` freezes source/profile/input/desired transform, using the same clamped centre as rendering
   and removing historical elastic residuals from replay input → decoded
   cache entry's `sourceStamp` checked against off-main stat → fresh `SubjectFinder` detection on the captured image
   → private `FramingReferenceStore`. All enabled custom classes and Vision face/person/object/saliency remain evidence.
8. `FramingLearningWindow` → `FramingLearningCoordinator` → serial utility `FramingFitter`: tune proposal geometry,
   generate bounded instance/neighborhood candidates, learn their score from reference differences. Reports include
   overall X/Y/scale and per-instance placement/visibility/cut errors. Validation series never train the model.
   New crops stay in an existing photo’s series and inherit that series’ reservation. Changing a series’ reservation
   is explicit. Before fitting, standardized paths and series are checked across both sets and conflicts name the photo or series.
   The report weights reserved series equally and compares baseline and fitted loss on the same samples. It
   measures the best crop from the proposals used for selection and marks any baseline fallback. The learning
   window can reveal the largest validation regressions before the explicit Apply or Save action.
9. Explicit Apply installs a tab policy; Save persists it atomically with references. Each Detail/Overview policy
   has a stable external baseline and its own internal proposal parameters; applying one cannot change the other's
   fingerprint. `ViewerSession.smartFraming` uses an asynchronous predicted crop when ready, otherwise the existing
   chain. Prediction identity includes frozen geometry/detections/detector context, and manual input rejects late work.

7. Filesystem playlist or Home listing → `PlaybackMedia` → video poster or animated GIF/WebP frame-zero
   poster. Regular GIF and WebP photos use the image viewer. Video paths stay in playlist order, sit alone
   in two-page mode, and skip the photo cache. ThumbnailStore requests video posters using its existing
   catalog and worker limits. AVFoundation generates the still and reads stream facts from the same asset when
   the system can decode it. Card badges use the stream's display dimensions and frame rate. Older video cache
   entries that hold only poster dimensions are rebuilt on demand.
   The photo cache, thumbnail store and metadata readers use a complete first frame cut from a bounded
   GIF prefix. The provider receives the untouched file descriptor for playback and seeking.
8. Play or `playback-autoplay` → `EmbeddedPlayback` → ExtensionKit discovery and the remote `player` scene.
   A protocol handshake precedes the read-only file descriptor. The poster stays visible until the
   provider acknowledges its first picture, or when the extension is unavailable. XPC errors arrive on
   the connection's queue and dispatch to the main actor. Detached scenes discard errors and pending
   frame requests. Protocol v4 advertises
   the provider's active playback key bindings. Loupe owns Scrub Lock and captures modifier gestures at
   the window. It keeps the route through the momentum tail and discards the tail when the session ends.
   FrameScrub maps captured events to playback actions using its own input settings. Loupe handles a right
   click on the poster. The remote FrameScrub picture receives its own button events and toggles playback
   on release within click slop. Loupe receives wheel events over both surfaces. A vertical wheel event
   can claim the press for frame stepping and cancels a pending click in the provider. The viewer keeps
   the first input owner and consumes the scrub's momentum after release. A first step on the poster opens the
   provider paused at the requested frame. The host sends one frame-step request at a time and folds
   further travel into one pending delta. Plain arrows navigate
   Loupe outside the lock, and Option-Shift-arrows step the provider. Protocol v5 toggles play/pause
   with Space in the viewer and defines a fixed transport row. The floating strip and its reveal zone
   start above that row, and scroll over the transport cannot turn into file navigation. A beside strip
   keeps its own space below the player. The host forwards indirect three-finger touches from the
   picture to its existing playlist recognizer and cancels any provider scroll that started with two fingers.
   A left double click on the picture goes back to the folder. Protocol v6 routes Auto Color
   and vibrance to FrameScrub Core. Standalone handoff asks for the last presented timestamp and sends
   a paused FrameScrub link.

## Threads, cancellation and persistence

The package uses Swift 6 language mode without blanket default actor isolation.
`ViewerSession` and AppKit coordination run on the main actor. `ImageCache`, `ThumbnailStore` and
`PhotoMetadataCache` isolate shared state in actors. `FileReader` and `DecodePool` bound I/O/decoding. Thumbnail
activity follows foreground cache work; keep the existing foreground/background priority relationship.
During single-photo stepping at fit resolution, the cache can start planned JPEG previews up to three positions
ahead once a read confirms the folder is local. The reader checks each target on its existing I/O pool.
A direction change cancels pending directional reads that are no longer needed. Neighbour decodes use the
shared utility slots and the current photo keeps its reserved capacity. [Navigation measurements](bench/2026-11-22-local-regression.md#november-27-directional-jpeg-previews).
`ThumbnailStore` can start the key window's visible thumbnail jobs before building the rest of a stale plan.
Once current-photo work ends, one on-screen thumbnail job can start during the background delay.
The File View margin and work for other windows still wait for the normal delay.
Cell readers share an in-flight decode at the same URL, pixel size and orientation. Changing the source revision
or clearing the cache invalidates the corresponding decode result as well as its cached cells.
`RenderLoop` passes locked snapshots to its own thread, pauses the display link at rest and stops it on close.
Autonomous photo motion (`ViewerMotion`) is sampled on the Metal drawable's target presentation clock.
`CinematicFlight` and `ZoomFlight` evaluate the existing camera and anchored zoom curves; `InertialFlight`
advances the existing pan, rubber-band and right-drag coast solvers. A presentation carries its transform and
inertia state back to the main actor for gesture takeover and detent feedback. Each flight owns its latest presentation
receipt, so asynchronous callbacks from replaced flights cannot overwrite it. Flight retirement is identity-checked,
including when a terminal transform synchronously cancels or replaces its route. AppKit retains route scheduling,
native input phases, visibility, cache decisions and window ownership. The main motion notification updates the
viewer and overlays without replaying folder, listing and session updates. Status and inspector text refresh at
up to 10 Hz during movement; ordinary changes and terminal frames use the full notification path. Render motion
does not late-latch to the input phase. The render link draws the endpoint and becomes idle, and a changed photo,
viewport, hidden window, grid cover or new gesture cancels the obsolete flight. PDF pointer motion remains in the PDF viewer.
See [autonomous motion measurements](bench/2026-12-21-autonomous-motion.md), `ViewerMotionTests`,
`--cinematic-bench --cadence-probe --cadence-manual --cadence-stall` and `--motion-probe`.
The viewer loading indicator stops animating while Home covers it or the window is hidden. Reduce Motion
keeps its loading mark static.
Neural Upscale inference is an opt-in viewer mode. `FolderSettings` stores recursive model overrides separately from loupe.conf values. `ViewerUpscale` resolves the nearest folder rule against the installed catalog for the viewer and batch inputs. `ViewerUpscale` submits the settled current photo first.
Single-photo montages select the same enhanced texture as ordinary pages using the largest projected crop scale.
Sequence and Story follow the displayed lead independently of the playlist anchor. ViewerUpscale owns one
cancellable lead load through ImageCache, including archive members. SequenceLab refreshes the submitted textures
in place. Only matching full-source panels in the working colour space receive the result. Native region patches
retain their own crop coordinates. RenderPages and PhraseFlight keep the source orientation with each panel.
The shared readout follows the actual lead texture even when a collage has no single zoom percentage.
The process-wide service runs foreground requests alone and bounds speculative inference to the next configured
playlist entries in the direction of travel. Navigation, scrubbing, hiding the viewer, and model or mode changes
withdraw obsolete requests. Navigation retains requests still ahead and adopts an in-flight request for the
destination. In a spread the viewer tracks a second page request with independent lookup and cancellation state. The current page gets foreground priority. Both results use their own source scale, geometry and saved-copy identity in the render loop. A serialized saved-copy lookup runs separately from inference. Lookahead reuses the image cache's
resident source or its shared reader and utility decode pool. The viewer can present a completed texture before
its AVIF is committed. A worker that has rendered a requested copy finishes saving it across navigation. The background budget drops under memory pressure, and the measured Mac can run two saving
2× CPU + GPU lookahead requests. Cancellation is checked between Core ML tiles and before committing a file.
The process-wide LRU budgets retained output texture slices, including aprons and reduced levels.
The texture upload detects transparency for display. The inference worker composites SDR source pixels over black during its existing full-resolution readback and passes opaque RGB to the model.
The shared catalog reads model interfaces off the main thread and caches model factors by revision.
Each viewer chooses a model for 2× and 4×. Model overrides, lookahead depth, automatic saving and the explicitly saved default mode persist locally.
`SavedUpscale` writes source-revision-keyed AVIFs in the parent folder's hidden `.loupe-upscales` directory.
For an archive member, this directory sits beside the archive, and the key includes both the archive name and member path.
The AVIF stores upright pixels and records the source orientation in EXIF; the viewer restores the stored axes
for its alternate pyramid. The viewer prefers a valid saved alternate when opening a photo. Show Original is a
per-photo presentation override and preserves the viewing geometry.

`StatsBar` uses the counted folder position from `ViewerSession.imageStatus` to fill a short track above
the photo counter. Navigation replaces a single Core Animation hold and fade. Zoom and EXIF updates
leave it alone. See `SlotStatsLayoutTests`.

The status bar pairs upscale state with zoom and reports the displayed result's oriented dimensions beside the
source dimensions. The worker measures processing through texture creation. The timing follows the in-memory
result and is absent for a copy decoded from disk.
Changing the model, scale or model settings explicitly can rebuild the open photo. Automatic saving defaults on.
File View checks the directory once per folder during listing and shows the enhanced thumbnail on the marked original card.
When the viewer returns to File View, the folder source requests images for the current viewport.
A saved-copy change refreshes the listing and replaces the displayed thumbnail when the updated image is ready.
Archive listings accept the same explicit refreshes as directories and stay idle between saves.
File View also submits an explicit batch with the current viewer's model and scale. The shared scheduler
runs one batch image at a time. Foreground inference and memory pressure interrupt the current batch item,
which retries when the scheduler is available. Lookahead waits while the batch runs. The batch saves AVIFs
independently of the viewer's automatic-save setting, skips saved or promoted revisions, and refreshes affected
File View folders on completion or cancellation.
`UpscaleReplacement` confirms and serializes same-format JPEG and PNG replacement, keeping the original in
`.loupe-upscales/Originals`. A revision marker prevents a promoted file from being picked up by another automated
upscale. The operation panel outlives the originating viewer, stops between files, and retains remaining work
and failures independently. Each successful replacement records the backup and promoted file identities.
Restore stages a copy of the backup, verifies both identities, and swaps it into place atomically. A conflicting
edit is put back or preserved for manual recovery. A volume without atomic exchange still exposes the backups in Finder.
See [local model setup and controls](upscale.md).

A / Shift-A control the existing Lanczos limiter and its default. MetalFX uses the system spatial scaler
without an additional anti-ringing stage. Retired experimental MetalFX-limiter config and folder keys
are ignored when reading old state; they are absent from the schema, UI and render snapshots.
`DebandSettings` adds opt-in pre-scaling cleanup in `DebandCache`/`DebandKernels`. The render-thread cache
holds at most two weakly source-keyed FP16 tile windows of the selected resident level, within 1/32 of physical
RAM capped at 1 GiB. The visible input plus reconstruction padding is filtered; a fitting image can occupy the
complete level, but no pyramid is duplicated. Global tile coordinates and compact columns/slice offsets preserve
sampler, apron and EXIF geometry. The original remains immutable. Cache hits reuse cleanup across final colour/grain
changes; settings, source or coverage changes invalidate/replace bounded entries. Source reads use encoded views
where available, with linear-light unpremultiplication for alpha. Double recomputes its first-pass neighborhood;
Reference samples immutable originals with at most four iterations. No history, worker queue or timer is added.
Inactive/empty frames release cleanup caches. Allocation/budget failure keeps the original and emits one scoped
notice through RenderLoop's main-actor callback to the viewer toast. Completed/in-flight GPU buffers retain
resources normally; the cache budget is retained storage, not a process peak-memory guarantee.
Deband's private shader library and pipeline compile only on first active use on the render thread. MSL transfer
functions are shared with the normal library. Its buffer ABI is 64 bytes. Resample/compose reuse their former
padding for compact slice offsets without changing strides. MetalFX chooses encoded FP16 perceptual input/output
only for a cleaned frame, retaining sub-code values without changing processing mode. The compose pass encodes;
the final pass decodes each sampled texel before bilinear mixing. Limiting references the actual FP16 composed
input (half-rounding encoded values when reconstructing the first checker). Off keeps the original RGB8 path.
Reference adaptation provenance and LGPL license live in `third_party/libplacebo` and are copied into the app.
`MetalFXSource` supplies source geometry for final grain positioning and alpha coverage; its 16-byte
uniform also selects FP16 output decoding for debanding. No luminance limiter or image-profile luma
cache is retained. Grain remains fused into the final output shader.
`EffectFolderKeys` groups deband and grain modes with their parameters. N/J toggle the current
folder through `FolderSettings`, with the normal nearest-parent inheritance and asynchronous DB
persistence. Shift-N/Shift-J call the existing viewer `saveAsDefault` path for all parameters of the
effect: explicit values in other folders stay intact; redundant current-folder entries are removed
only when their inherited replacement matches. A failed save leaves folder entries intact.
Last non-off modes live as private metadata in the same bounded folder entries/DB batches; config
layering, folder override UI and default saving exclude that metadata. No schema or timer is added.
SmartZoom group stepping stays in the panel. The photo key map and device actions
do not cycle groups. Side taps retain browser history and PDF page navigation
through BrowserButtons and InputMap.readerMouse. Menu checkmarks follow the active folder.
The app wires `ConfigSettingsStore` Quality filter editors to merged folder values and a folder-write
callback. Controls read the effective mode/parameters (including parent inheritance), write only the
current folder, and leave saved defaults untouched. With no photo they edit the defaults. Own-only
values remain separate for removable override notes. Folder/viewer changes refresh both editor values
and notes via a scoped settings-store notification; opening Settings refreshes cached editor values.
Explicit Shift commands still save the complete effective parameter group through the normal default path.
`GrainSettings` (including `grain-stage=before|after`, default before) travels in the resampling snapshot.
Before-upscale grain is a discrete field in original stored image
coordinates, independently bilinear-filtered into each output path using full source extent and level geometry.
It moves/zooms with the photo, independent of resident pyramid level; MetalFX never receives it as input.
Minification uses a fixed four-stratum filter and attenuates unresolved noise, keeping cost bounded.
Its radius approaches zero at 100% and is computed once per frame in `grainState`, then passed in the 40-byte grain uniforms.
After-upscale grain instead samples immutable banks in physical output pixels; its size/phase stay fixed through
zoom, pan and viewport clipping. Both stages use the same final output overlay, alpha coverage and color order.
J preserves the stage; neither stage feeds noise into MetalFX or allocates another pass/viewport buffer.
All output shaders apply this nonadaptive monochrome grain
after color correction, weighted by source alpha, before output-curve encoding. The immutable White/Fine/Soft/AV1/
Particles banks are prepared lazily on the render thread and cached by `MetalContext` behind a separate grain lock,
so file I/O never holds the pipeline-cache lock. Missing banks are cached as unavailable and leave the image intact.
Banks and their provenance/license are SwiftPM resources copied into the app by `make-app.sh`. Off binds only a
small zero texture; enabled grain has no masks, temporal seeds, full-screen intermediates, worker or recurring work.
The model cache owns loading, preflight and inference on one utility serial queue; only Sendable detection
values and booleans leave it. Vision/CoreML model references never escape the queue.
Clearing a window’s `SubjectFinder` queue (Manual mode or close) invalidates running requests and crops as well as
queued photos. Generation checks suppress stale callbacks, skip work after catalog/proxy reads and stop between
Vision stages and model crops, including before loading a model after waiting for its serial queue. A Vision call
already executing can finish; no subsequent stage starts for that request.
Viewer inspectors share a utility `DecodePool` for stat and EXIF. Where the machine budget permits, one slot stays
available for stat when EXIF reads have filled their slots. Replacing a selection withdraws its queued stat and
metadata wait. `PhotoMetadataCache` coalesces readers of the same source version and cancels a queued read when
its last waiter leaves. Cold catalog location lookups share the same pool. A blocking call already started retains
its slot until it returns. [Viewer metadata measurements](bench/2026-11-26-sessions-and-metadata.md#viewer-metadata).
Navigation uses cancellation plus request identity checks because a cancelled filesystem/decode call may finish.
For playback, WindowRegistry reports window visibility and activity. Navigation, leaving the viewer,
hiding, and disconnect invalidate the remote scene and XPC connection. Cancelling an open also invalidates
its selection check. The blocking descriptor open and viewer poster have separate single-slot pools shared by
windows. They keep their slots until the blocking calls return. A poster alone does not start a playback or
indexing process. `make-app.sh` includes `Contents/Extensions/Loupe.appexpt` in the installed app and in
distribution builds so macOS can discover the Playback extension point. The default local build omits the
declaration, so opening copies of it does not add Playback entries to System Settings.
Home reachability and free-space checks share a utility `DecodePool`, capped at four calls and half the physical
cores. Their async deadlines cancel pending admission without waiting for a blocked kernel call; that call retains
its slot and path reservation until it actually returns. Reachability submits only a bounded batch of task waiters
and treats missing or timed-out answers as unavailable for cover reads. A cancelled cover that never acquired its
limiter slot does not release one.
Places keeps a system root navigable when the check has no answer, so the sidebar can reveal the current folder
under that root. A negative check dims the place. Sidebar Favorites publish the saved order with cached status
and share one background directory check across Home windows for the same set of paths. Unavailable or
unanswered folders stay in order and dimmed. Mount changes restart the check and refresh cached system Places.

`StateDatabase` backs positions, folder settings, recent folders, sessions and file viewing history. Thumbnail
catalog data is owned by `ThumbnailStore`. `Settings` and config stores handle user configuration; panel/window
preferences also use UserDefaults. Check each store's flush/lifetime contract before changing persistence.
On return to Loupe, `AppDelegate` refreshes visible folders and requests a file snapshot from `Settings`.
A serial utility worker reads `loupe.conf`, `detector.conf`, `input.conf` and any changed Dock icon source.
`Settings` validates the revision and the remembered detector preferences on the main actor before publishing
settings, bindings and show-blurry changes. The key bindings table uses the accepted input snapshot, and explicit
edits update the active input map before the table announces them.
The same worker merges and atomically writes `loupe.conf` changes from menus, the Settings window and
viewer default saves. Pending edits coalesce by key. Menu changes appear immediately and remain in memory
on write failure, while explicit saves acknowledge their result after writing. Quit commits the current
Settings field and drains pending writes before replying to AppKit. A failed drain offers a retry.

`AppDelegate` owns a shared `FramingLearningLibrary`, its private atomic reference/policy store and event-driven
foreground gate. Cache `.current` activity pauses the single app-wide fit; no timer polls at rest. Each viewer owns
`ViewerFramingLearning`; its learning window owns a coordinator. Close cancels work before its mutation commit cutoff;
an already-started atomic write finishes. Dataset revisions reject stale apply/undo, and tab policies stay transient.
`ViewerFramingLearning` also prepares a native optional object menu from fresh captured-image detections (one preparation
per viewer), checks source revision before and after detection, and stores source/intent-specific notes separately
from reference targets. It binds the viewer's plain right-click action when SmartZoom's saved **Object feedback on
right-click** option is enabled. The Zoom menu also exposes **Object Feedback under Pointer…**. A viewer-owned
one-step dataset checkpoint uses the exact post-edit revision to reject undo after any intervening mutation.
Object notes and comparison votes are collected explicitly and are not yet used by the fitter. Input actions expose
confirmations, object menu, comparison, undo and intent switching to the existing mouse/key binding system.
Manual viewing without an automatic origin captures Fit as the replay baseline. No historical crop is migrated.
Stored samples preserve source revision, detector mapping/thresholds, viewport, Auto/Pan input and Detail/Overview
intent. Changed sources must be recaptured, not restamped from newer pixels or silently treated as missing objects.

The File Associations page in LoupeSettings queries Launch Services for each concrete media or comic type. Individual and bulk actions share a sequential assignment queue and verify the resulting default after each system prompt.

## Shared packages

HomeScreenKit supplies Home/browser, chrome, filmstrip and slots; InfoPanelKit supplies viewer panel UI;
SettingsKit supplies settings controls; StashKit supplies server/path/web integration. Logitech input in the app
comes through `MouseClient` from MouseService; LogiHIDPP supplies shared hardware types and lower-level support.
See [kit release workflow](kits.md); change kits on the app's branch name and consume released tags.

The Everything Home source uses the versioned `EverythingSearchUI` product of EverythingMac and
HomeScreenKit's page source. The app opens resolved file URLs through its normal window controller. Folder results
go to File View. The page owns its search session and suspends requests off-screen. The shared package saves the
latest search and library in the host app’s preferences. The sidebar shows Everything when Network Everything has
a saved connection. Back from an opened photo returns to the same search page.

`LoupeHomeSource` registers built-in `CollectionProvider` actions for live search and local browsing.
The Collections Sources menu passes the displayed actor or topic as an editable draft. Only Search
submits it to the configured server. The local action opens the save root in the folder browser
even without a server. Providers own their destinations and do not expose paths to the web bridge.

`WebImagesPageState` collects the first N filtered results in order, sharing the submitted sequence
and requesting at most five extra pages per action. This bounds searches where sizes are missing.
Settings selects the result limit. Stop, hiding the page, replacing the search or changing the root
cancels remaining work. Published files stay in place. `WebImageAlbum` uses the original cache,
checks ImageIO dimensions and format, and saves serially with exclusive publication. The folder
has a readable query prefix and stable query digest. Files use the URL digest and detected extension.
These are ordinary local folders, independent of the analysis catalog and slot plugins.
Exercise with WebImageAlbumTests and WebImageViewerTests.

Web Images also uses a retained Home page. Settings hold a SearXNG address and a destination folder. Loupe
remembers the last query and each server’s engine selection in preferences. `SearXNGClient` discovers image
engines and fetches results with optional original pixel dimensions. `WebImageSearch` appends unique originals
in server order and owns cancellation and page retry. The saved minimum resolution applies to each submitted
sequence using only the dimensions supplied by SearXNG. An unfiltered page determines whether pagination can
continue. Editing the query preserves the submitted sequence and scroll position until submission. Changing the engine selection discards the sequence. Changing the resolution starts a
new sequence for the submitted query. An open viewer keeps its original query, filter and order. Back and
double-clicking an image reuse the Home page and its scroll position. Thumbnail size and captions are saved
display options along with the crop toggle. `WebResults` appends metadata to WebResults.svelte,
which filters loaded rows by site and orientation and returns the original sequence index on click.
`GalleryDriver` shares a bounded, cancellable thumbnail queue implementation between Web Images
and Collections. Each view has its own instance. Only the native resolver can read thumbnail URLs.
The debug library bench checks mode changes, literal result titles and filtered index mapping.

`WebImageViewer` supplies session-scoped URLs to the source-ordered playlist. At a page boundary it can resume
an advance while that result still has focus. `WebImageReader` resolves those URLs at the existing image-cache
boundary and delegates other URLs to `PhotosReader`. Thumbnail and original downloads use separate bounded
temporary stores. The grid, strip and viewer share decoded thumbnails kept with the cached files. The viewer
prepares the next and previous thumbnails after the selected thumbnail, one at a time, starting speculative
downloads only while the thumbnail network pool is idle. Navigation and hiding the viewer cancel that work.
The optional original prefetch starts after the current image is displayed and uses the same original store
and per-file limit as on-screen reads. The saved depth is one to three originals in each direction. The
viewer queues the nearest first. The saved concurrency defaults to one and is capped at three and one
quarter of physical cores, with a minimum of one. Background transfers start when the on-screen pool is idle
and use separate slots. The temporary store can retain up to seven files at maximum depth. The viewer adopts an in-flight prefetch of its newly
selected original. Lowering the depth discards work outside the new range. Disabling prefetch or leaving
the viewer cancels speculation. Loupe removes both temporary stores on quit. A failed original
can still show its thumbnail and offer the source-page action. Saving copies the original bytes via an exclusive
rename in the chosen folder. Web Images does not write file positions or Recent history. See the
[Web Images window measurements](bench/2026-11-18-web-images.md).

## Where to change and verify

| Change | Read first | Verification |
|---|---|---|
| Window/tab routing | `Sources/Loupe/WindowRegistry.swift` | `Tests/LoupeTests`, session/tab core tests |
| Navigation, zoom, spread | `Sources/Loupe/ViewerSession.swift`, `Sources/LoupeCore/ViewTransform.swift` | `Tests/LoupeCoreTests`, relevant viewer tests |
| SmartZoom composition/profiles | `CompositionOptions.swift`, `SmartComposition.swift`, `SubjectComposition+Protection.swift`, `DetectorProfileEditor.swift` | circle composition/protection/browsing and native editor tests |
| Reference learning and learned selection | `FramingReference.swift`, `FramingReferenceStore.swift`, `FramingCandidates.swift`, `FramingFitter.swift`, `ViewerFramingLearning.swift`, `FramingLearningCoordinator.swift` | `Framing*Tests`, real `--framing-learning-bench` window workload |
| Decode/cache scheduling | `Sources/LoupeCore/ImageCache.swift`, `Sources/LoupeCore/ThumbnailStore.swift` | cache tests and `docs/bench` |
| Browser inspector | `Sources/LoupeCore/BrowserInspectorLoader.swift`, `Sources/LoupeInspector` | `Tests/LoupeInspectorTests`, `LoupeBench inspector` |
| Mixed media and optional playback | `Sources/LoupeCore/PlaybackMedia.swift`, `Sources/Loupe/EmbeddedPlayback.swift` | `Tests/LoupeCoreTests/PlaybackMediaTests.swift`, signed app pair on local files and SMB |
| Viewer metadata | `Sources/Loupe/ViewerMetadataLoader.swift` | `Tests/LoupeTests/ViewerMetadataLoaderTests.swift` |
| Rendering | `Sources/Loupe/RenderLoop.swift`, `Sources/LoupeRender` | serial render pass in `scripts/test.sh` |

Use `scripts/test.sh` for everyday tests and `scripts/test.sh full` before merging renderer/transform changes;
see [testing policy](testing.md). Run `python3 scripts/kits-check.py --no-fetch` after local dependency work.
UI performance requires real-window CPU measurements; a model-only microbench cannot establish window latency.

## Slot plugins

`ViewerSlotsController` registers configured HTTPS plugin pages as HomeScreenKit slot tabs. It prepares each
assigned page even when the slot starts hidden and keeps it loaded until the tab is dropped. The shared slot
chrome draws the panel backdrop. `SlotPluginPanel` gives the configured main-frame origin a versioned bridge
for action declarations, completion and opening same-origin HTTPS pages in the default browser. A committed
navigation or web process termination clears declarations and pending actions.

File › Plugins and the File View context menu dispatch through the same controller. The viewer supplies the
displayed photo, and File View supplies its ordered local selection. The page first receives paths when a user
invokes its action. See [slot plugin configuration and bridge](slot-plugins.md).

## Gesture ownership

`GestureAxisLock` in Core fixes the first intentional scroll axis through momentum; a new non-momentum
begin resets it immediately. Phase-less scrolling re-arms after a 0.25 s gap. Loupe's `ViewerView` filters deltas
for button and folder gestures. Precise events that reach photo panning use both original deltas from the first
event through momentum. FrameScrub's `GestureRouter` filters before command routing. Pointer right-drag
zoom and right-button scrolling keep their first owner until release. Button recognition ignores zero deltas;
middle-button scrolling must cross a wheel step (12 precise points or one notched unit) before cancelling a click.
State is local to the existing input owners; no polling, new queues or dependencies are introduced.

`ZoomStopGesture` owns continuous stop state for right-button drag, pinch and thumb-wheel Pause.
An axis fit stop gives the displayed transform its Fit Width or Fit Height mode while the gesture rests there.
The wheel zoom step and right-button coast use the same mode when they land on an axis fit stop.
Zoom & Pan settings use `Config.toggleZoomStop` for the three standard checkboxes and a SettingsKit text draft
for the complete ordered list. The page shows breakaway only in Adaptive mode.
In Adaptive mode the gesture tracks, holds at a stop or departs with that stop suppressed until clearance.
Signed raw input from capture drives breakaway (`zoom-stop-breakaway`, scale doublings), and only excess
travel moves the view after release. Early capture applies when entering the approach zone. Inside the zone,
fine adjustment stays free up to the exact stop. Raw-input speed narrows the approach zone and reduces the
breakaway threshold chosen at capture, down to full bypass with crossing feedback. Fixed mode holds in the approach direction until reversal or a new gesture.
Mouse inertia keeps the drag's mapping, lands on the first eligible stop it crosses and stays idle if the drag
releases on a stop. The minimum and maximum zoom remain limits, with the existing optional stretch.
`ViewerView` discards stop state on cancellation, when a different photo replaces the current one, or when
the window loses key status or changes fullscreen state.
Pinch and thumb-wheel end events discard their state. Right-button release can hand its state to mouse inertia.
For a montage, right-drag, pinch and thumb-wheel gestures own the panel under
the pointer. Stops use that panel's Fit Width and Fit Height and the same
physical-pixel percent landmarks as the normal viewer. For both single-photo
and context panels, ViewerView hands mouse releases to PanelCoast on its
existing display link when the corresponding pan or zoom inertia is enabled.
The released cell must still match its owner, source crop and rectangle.
Zoom carries the original gesture through the first eligible stop. New input,
playback, a changed cell or a hidden viewer ends the coast. Horizontal
Cinema scrubbing still resumes playback.
See the [Soft Detents / Semantic Stops](../AGENTS.md#soft-detents--semantic-stops) interaction guidelines.

`SubjectPanController` is optional and defaults off. `ViewerView` snapshots the current photo's cached subject boxes
for one mouse or precise scroll gesture. A bound on-arrival analysis may supply boxes even with SmartZoom off.
The finder only exposes boxes verified for the decoded image owner, including after same-path replacement.
Only reachable centres become stops. `PanDetent` resolves each axis
in window points and applies only excess displacement at breakaway. A held axis contributes no mouse coast or
trackpad momentum. The perpendicular axis keeps the original motion. Replacing the photo, changing zoom,
losing visibility and taking over with a reading or camera command discard the gesture. Photo Navigation and
accessibility actions use the same reachable centres and an independent one-point pan. See `PanDetentTests`
and `--subject-pan-bench`.

## Confirmed photo views

`FileViewHistory` stores the date of the latest confirmed presentation of each photo in `file_views`. A
`FileViewReceipt` ties a successful renderer callback to a bounded write reservation and a visibility
interval. The viewer admits the visible parts of a spread together. Comparison panes confirm
independently. Their `FileViewVisit` survives a temporary cover so a later valid callback can complete
the same visit. WindowRegistry supplies window visibility. Hidden content, uncommitted scrub
previews and Web Images do not advance history.

File View and coverage use the same chunked utility reads. The grid merges
history and live changes by original listing URL. Only the update path resolves
an incoming history key to a listing entry, avoiding per-card path normalization
when the viewport changes. A partial read can supply known dates
for Last Viewed while leaving coverage unknown. Ordered coverage uses positions in the specific
list, independent of the last open position. Path moves update persisted and cached history, and
late callbacks keep the newer date. See `ViewingCoverageTests` and `--file-view-history-bench`.

`StripController` passes the active playlist order and current position to `StripCoverageView`.
The view reads H1 history only while the strip and its controls are visible and the session has a
successful listing or an authoritative source order. A shared utility lane
projects ordered membership into width-dependent bins. Confirmed visits update the affected bins.
Changing the list, losing visibility or disabling the map cancels old work, and unconfirmed coverage
has its own display state. A path move also invalidates a map still showing the same order. Adjacent
move notices coalesce without being reordered across presentation dates. A drag moves the candidate
marker until release. The controller commits
that position through the filmstrip scrub path once, with cancellation leaving the viewer at its
starting position. A coverage press owns strip input until it ends, and opening the tab overview
cancels the press before the overview receives input. See `CoverageBinsTests` and
`--strip-coverage-bench`.

The unseen-photo commands use `UnseenRoute` on a complete history snapshot of the active playlist.
The strip owns the pending request and verifies the listing generation, selection and history epoch
before committing one jump through the ordinary scrub path. Recent accepted presentations are checked
under the history lock before commit, including receipts still waiting for storage. Folders and archives count confirmed unique
presentations against their own immediate photo membership. File View and FolderStrip reuse complete
cover listings. A cached count alone leaves coverage unknown. A confirmed presentation refreshes the
affected folder card. The saved position supplies the resume target and visit date. File View passes
the name filter to unseen navigation and keeps its ordinary playlist order. See `UnseenRouteTests` and `--strip-coverage-bench FIRST LAST --unseen-only`.

## Recent viewing progress

The viewer and active File View pass complete nonrecursive membership to `RecentStore`. A visit token rejects
older callbacks after Remove, Clear or a fresh entry. `ResumeSummary` compares bounded memberships off the
main actor and reads distinct photo presentations from `FileViewHistory`. Snapshot availability controls which
counts appear after a restart. A complete viewer order also corrects the durable position of the same photo
for that visit. The current position, viewed count, remaining count and new arrivals remain
separate. PDFs pair their existing current page with revision-scoped coverage from `FolderPositions`.

`CollectionSource` publishes the compact card fields in their existing order. The selected Recent item also
shows its detailed counts in a Loupe-owned strip. Closing or leaving Recent cancels in-flight enrichment.
Ordinary activation uses `RecentOpen` to resume the saved position. Continue from First Unseen reads a
bounded listing through Home's shared I/O pool and validates the current sort, active visit and history
checkpoint before switching photos. See
`ResumeSummaryTests` and `--recent-resume-bench FIRST LAST PDF`.

## Neighbour loading

A wheel burst can reveal the chapter divider after starting inside the grid. Only a new
burst at that divider can cross it. Physical folders and enabled archives share the
same sibling ordering, including the fallback when the parent listing is stale.
For the window probe, set `LOUPE_CHAPTER_BENCH=1` and `LOUPE_CHAPTER_TEST_ZIP` to
a local ZIP containing photo0.jpg through photo2.jpg to check an archive round trip. A stale parent listing that omits the current folder
is refreshed once. See `FolderChapterTests`.

For a neighbour with a full allocation, `ImageCache` retains the original decode when
its preview already requires decoding every pixel. The existing gate and full upload
reservation still apply. Preview-only neighbours and inexpensive previews are unchanged.

## Navigation session migration

The default application bundle uses the logical workspace and Metal grid under
the ordinary Loupe identity, with its file types, URL scheme and regular cache.
The separate Zoom Lab keeps its own workspace. The application uses the existing
release database. At launch, `MissionWorkspace` reads its own windows.json
and falls back to converting the previous native session when no logical snapshot is
available. It applies the restore preference, preserving selected identity when
grouping pinned tabs. AppDelegate probes launch arguments concurrently with
workspace restore. It holds Finder and handover requests in the bounded queue
until the restored windows own their tabs. WindowRegistry and OpenRouter preserve
the selected file of a restored tab on cold open. They can focus an exact match.
Quit and last-window close skip snapshot replacement while startup is incomplete.
See `MissionTabImportTests`, `MissionWorkspaceStartupTests`, `OpenRouterTests` and
the isolated cold-file case in `NativeWorkspaceRelaunchBench`.

The registry leaves the previous last-session record available for migration. File positions and other
shared state use the existing database. Named sessions convert to logical windows on restore, keeping
the selected destination, pinned order, and available viewer state.

## Photo transitions

`ViewerView` classifies keyboard, mouse and trackpad steps using one cadence.
Only a successful file change commits the timing sample. The first step plays immediately.
By default, intervals below 160 ms suppress motion until a gap of 240 ms.
A change of direction resets rapid-step suppression while retaining effect pacing.
A reversal inside the debounce interval gets at least that interval for its effect,
bounded by the configured duration.
Interface → Photo Transitions sets Debounce and Resume after in milliseconds.
Zero debounce disables rapid-step suppression for transitions. The resume threshold
is at least the debounce interval. Input is never queued. The camera keeps its
own 160/240 ms thresholds. Held keys, scrubbing and Reduce Motion still bypass effects.
With a photo open, the transition and optical flow editors use folder settings.
Y toggles the effect and restores the last enabled style. Shift-Y saves all
\`Config.transitionFolderKeys\` as global defaults through the viewer's standard
save path, including Off. Folder effect memory and the global last enabled style
allow re-enabling without losing the choice. Test both states with
\`--photo-transition-bench --configured-step --transition-defaults\`, using disposable
\`LOUPE_CONFIG_DIR\` and \`LOUPE_GRAIN_PREFERENCES_SUITE\` values and Cinematic Motion off.
For repeated deliberate steps, the ordinary effect uses at most 60% of the last interval
so the next photo has time to present a still frame. A pause restores the configured
duration. Verify with `--photo-transition-bench --configured-step --cadence-check`.
Optical flow with the wheel or mouse buttons reserves 85 ms for a still or
uses 60% of the interval when that gives more time to the effect, capped at
the requested duration. For an interrupted flow the renderer can promote the
frozen incoming texture after confirmed presentation of a positive blend.
This needs matching owner and output and excludes held or released scrubs.
Use `--cadence-check --wheel-step` with same-profile inputs for this path.
Slideshow steps are independent. See `PhotoTransitionPolicyTests`.
A pending photo blend or slide retains its source instead of inserting a thumbnail placeholder.
Test first visits with `--photo-transition-bench --cold-pair` and two matching inputs first.
`ViewerSession` owns one generation from input to the first renderable replacement. A newer intent or scrub
retires the prior effect immediately. Renderer handoff occurs once with the replaced photo and the new
snapshot. `RenderLoop` retains the last positively presented photo in compatible
output geometry and color while a newer capture awaits its presentation receipt.
Two reusable capture surfaces at most preserve that source across skipped refinements.
A static generation keeps its capture during presentation retries.
Moving snapshots wait for an outstanding capture receipt before recycling its texture;
a bounded refresh brings the stored source up to date when the camera stops.
The last forward grid-opening frame can supply that capture once the live photo
fills its final geometry. Thumbnail, mixed grid and reverse frames never qualify.
Check the first arrow and subsequent paused steps with Zoom Lab's
`--native-folder-bench --navigation-window --grid-transition-probe` on an active display.
An identical redraw can confirm visibility if the original blit succeeded but its drawable
was skipped. Receipts never cross a generation, owner, or output change.
If a replacement arrives before the outgoing presentation callback, the render thread can
defer up to two display ticks without blocking. Each BGRA8 capture surface is capped at 81 MiB
for a 6144 × 3456 backing store. Use `--photo-transition-bench --configured-step` with
an isolated configuration and Cinematic Motion off for manual steps. Add `--wheel-step`
for a discrete notch or \`--paused-step\` to wait one second after the outgoing capture.
For matching ICC table curves, \`PhotoTransfer\` reuses the uploaded inverse table
and adds a 256-entry forward table. Optical Flow analyzes profile-decoded samples.
All blends use UNORM views and the profile's transfer tables for linear mixing.
Table-curve Dissolve uses a second bounded surface like Morph. Hardware sRGB
Dissolve keeps its single-surface path. On retag the layer still defers one frame.
Equivalent RGB matrix profiles with matching primaries, curves and white and
black points retain their capture without conversion. For differing matrix RGB
profiles, a single GPU pass converts the previous capture to the incoming
space in linear light before blending or estimating motion. Unsupported colour
transforms still cut directly to the new photo.
The unconverted texture lives only until that command buffer completes.
The layer composites the next photo in linear light for Dissolve, or moves
both photo frames for Short Slide. The current photo can register a presentation once its pixels appear.
Morph, Dreamy and CrossWarp use the MIT-licensed MTTransitions fragments in
`LoupeRender/PhotoPort.swift` (see `third_party/MTTransitions`). Selected pipelines compile
off the render path. During these three effects, the renderer draws the new page directly
into one private surface of the same bounded size as the saved frame. The composite samples
both surfaces into the drawable. Cancel, completion and memory pressure release the pair
after GPU work retires. Missing pipeline, incompatible output or allocation failure cut
directly to the new picture.
Optical Flow Smooth is the default. Optical Flow Raw shares the estimator and uses iterative inverse warping. `LoupeRender/PhotoOpticalFlow.swift` compiles its Metal pipelines off the render path.
On the first valid replacement draw it estimates motion in both directions on an aspect-preserving preview,
refines the finest block estimates, applies optional image-guided smoothing and estimates visibility from consistency.
An ordinary optical-flow effect prepares that analysis under the outgoing frame and starts
its animation clock from the positive presentation receipt, so preparation time cannot
skip the first part of the motion. Held scrubs continue to defer analysis until movement.
Analysis and compositing use the same ordered GPU command queue. The incoming surface and its flow maps remain
immutable for the generation; later display ticks reuse its draw receipts and only composite both surfaces.
Cancellation, output changes, failed encoding and memory pressure retire the pair. The ordinary final draw resumes
normal refinements. Interface exposes analysis size, warp, smoothing, adaptive smoothing, subpixel refinement and
occlusion. Defaults are 1920 px longest side, 100% warp, 100% Smooth smoothing, 80% Raw smoothing, and all three improvements enabled.
See `PhotoPortTests` for endpoint, alpha and midpoint pixel checks.
The saved style and duration are in Interface. Duration accepts 0–1500 ms and defaults to 600 ms. Off and Reduce Motion keep the direct rendering path.
See `PhotoTransitionPolicyTests`, `PhotoTransitionCompositeTests`, `--photo-transition-bench` and
`--file-view-history-bench --during-photo-transition`.
Use `--photo-transition-bench --configured-step --collage-check` for six
deliberate alternating steps with a three-panel SmartZoom collage. Add
`--wheel-step` to exercise the wheel path.

## Context editor

Director is a statically linked native plugin. Standard and distribution
bundles advertise availability via LoupeContextEditor. Setting
`LOUPE_CONTEXT_EDITOR=0` when packaging a standard build hides the plugin.
File → Plugins → Director writes only the local `plugins.director.enabled`
preference. It defaults to false even when profiles exist. MissionWorkspace
captures activation once per launch so all windows and background analysis
agree. Debug context replays may opt in for one process. The plugin has no
dependency on the viewer or its catalog. The host owns the AppKit and Metal
adapters, scheduling, profile persistence and example storage. Disabling
the plugin leaves local data intact. See DirectorPluginTests,
ViewerToolbarStatusTests and ViewerMouseWorkflowTests.

ContextSettings.swift owns context preferences and the readout. ViewerEventIndex.swift
owns the cancellable metadata snapshot. SequenceLabPlan.swift builds the shared plan
and Story chapters. SequencePlanning.swift owns WindowSchedule, cancellable
windowScript assembly and the shared order of editorial passes. SequenceWindow.swift
directs an individual Window phrase. DetailLimit.swift owns projection and frozen
sample history. SequenceSingle.swift creates single-photo pages. SequenceLab.swift
owns the canvas, playback, prefetch and texture delivery.

DirectorFeatures.swift supplies optional visual similarity to Directed. Users
provide their own compatible compiled Core ML models in Application Support
under Loupe/DirectorModels/v1. Scene takes planar RGB [1,3,256,256] in 0…1
and returns 512 floats. Regions takes normalized RGB [1,3,224,224] and
returns 16 × 16 row-major tokens of 384 floats each. Both inputs are named x.
Change the cache suffix and model directory together when changing the
feature space. For visited sets the single PassiveLibrary worker uses cached
JPEGs after labels and geometry. It checks cancellation between models and
before writing, and drops idle models after 30 seconds. The store actor owns
the disposable Catalog.db.director-v1 SQLite connection, separate from
the catalog schema. Keys include catalog identity, file ID, reference-date
mtime and size. Oldest entries rotate out above 4,800 records. No original is
opened for similarity alone. Absent weights, cache misses and inference
failure leave geometric scoring available. A new planning snapshot samples
tokens per detected region in batches of 32. The live sequence stays frozen.

DirectorPolicy.swift stores independent Window and Story policies and the
previous edit in the viewing profile. SmartZoomPanel opens DirectorEditor
for an isolated draft. The subject and technique tables share the draft
with their selected-row controls. Cinema settings (pace, camera and zoom
guard) are shared by both director modes. DirectorReview replays the current snapshot off-main,
cancels superseded work and compares proposed layouts, crops and appearances.
Side panels eligible for reflection carry a sampling flag through MontageTile
to the Metal fragment. No source pixels are changed. See DirectorCacheTests,
SequenceDirectionTests and the real-window benchmark in PhotoTransitionBench.

During Cinema playback SequenceLab.resume resolves a CameraRoute in
SequenceDirection.swift from the first submitted solo crop, eligible motifs,
display pixels and frozen DetailLimit evidence. Focus chooses one endpoint.
Explore can add a second stop. Still keeps the directed composition.
The route shares the edit clock, anticipates decode demand at its closest
stop, survives pause and is discarded on a cut or projection change.
Replay, manual framing, collages and native patches retain their own framing.
PhotoTransitionBench --director-motion checks both modes with a neutral
fixture and real frame submissions.

SequenceDirection.swift owns the default Directed pass over finished automatic
Window phrases and Story chapters. ContextSettings.Direction stores independent depth,
creativity, attention profile and per-subject weights. Profiles with no explicit choice inherit Directed at their existing detail band.
Explicit Reference and Editorial choices are retained. SequenceCollection.swift
owns bounded history, partner search and protected presentation of comparisons,
including orientation-aware slots and film strips. SequenceEditorial.swift can
convert an inspection to a magnified inset if it clears the subject. For visited
folders, PassiveLibrary can rebuild an evicted preview to complete a missing
detector pass even with all labels present. Background catalog traversal still
reads only cached previews. Completion invalidates future planning snapshots. SequenceLabPlan.plannedShot retains large subject evidence
separately from crop candidates. Motifs compete by their strongest individual priority,
with bonuses for existing close views and interactions. The pass reads a bounded
history of the input draft, so newly selected partners cannot affect distant rankings.
It shares the existing cancellable off-main planning tasks. Compare reports both
draft sizes in the inspector and submits the original edit. The renderer uses the
beat's originalFrames for fit and wantsDetail for stable zoom after earlier edits.
Manual framing and explicit zoom presets take precedence. Single, fixed panel
counts and highlights keep their existing layout paths. See SequenceDirectionTests
and the [native direction measurements](bench/native-direction.md).

The viewer toolbar offers Classic, Single, Sequence (internally Window) and
Story. Classic and Single leave ViewerView in charge. The other two mount
a click-through SequenceLab subview. ViewerView owns per-viewer ContextSettings.
DirectorToolbar and the Collage page share the selected profile, mode and
exact Directed detail and creativity percentages. Dragging previews the
number locally and commits once on release. Single and legacy planners retain
the four discrete detail bands. Classic hides both sliders. The profile menu
uses the same setDetector path as the sidebar. Directed keeps its selection
priority and Director button inline even below 1180 points, where the sliders
are available in the editor. Overview drafts selection, detail, creativity,
framing, zoom limits and playback together. Subjects and Techniques own the
independent per-mode weights and placement. Review starts its baseline and
comparison only when visited. Only Apply writes the draft.
The Collage sidebar edits live. It exposes priority, camera and pace directly
and groups the remaining options under Framing, Layout and Quality.
The page also sets window width and ordered themes. Lab preferences restore width and detail. A separate key remembers the explicit
mode at the first eligible multi-file photo visit in a new viewer. The initial
default is Single. A restored canvas starts paused. Temporary replay and
automatic fallback leave the saved choice alone. For static Smart Zoom Auto, SequenceLabPlan.singleFrames keeps a
full overview and tests projected inserts against earlier views. MontagePlayback
holds only geometry for the current image. Detailed and Study consume up to
three and six stops respectively before normal navigation. A fixed single
cell starts with the overview and can show individual crops on later stops.
Locked layouts and explicit playback retain their own composition rules.
SequenceLab publishes a ContextReadout from drawable tiles.
ViewerWindowController overlays the unique one-based grid numbers and step
on the ordinary status. Optional per-cell crop diagnostics go to the sidebar.
ViewerView resolves button chords, wheel direction and key actions before
sending steps, scrubs and panel adjustments to the visible canvas. Window
uses one composition per anchor in Quick and up to two regular steps in Balanced.
New preferences default to seven. Adaptive (width zero) resolves to three,
five, seven or eleven from changes in action, subject overlap and focus.
For annotated windows the opening pairs a complete lead with a neighboring
view. The last composition can introduce the next source. Auto carries the
previous grid item into the opening and previews the final item before its
own visit. Close shots keep their full frame in a bridge. Balanced and
higher levels also give those shots a dedicated stop.
Detailed distributes projected details across stable groups of up to three
grid anchors. A two-cell limit keeps details with their own anchor. Portrait
inserts can use full-height columns. SequenceLabPlan checks actual slot
geometry, magnification and repeated views before emitting inspection steps.
The draw pass protects detected faces again at the current window dimensions.
ViewerThumbnailQueue publishes a readiness signal per listing so cold Window and
whole-set planning can await stamped IDs. Each cancelled consumer removes its
own continuation. A replacement listing invalidates the old signal while the
shared queue drains the current operation and the latest pending request. SubjectIndex.compositionSubjects reads matching
preview scans when full annotations are missing. It never promotes a preview to a
full analysis. The planner uses a snapshot of detector framing and the same
SequenceEvidence run detector as the catalog, breaking at folder and grid gaps.
A global cue can time a shot without supplying a spatial target.
Study extends the Detailed pass. EditMemory considers the last four beats of a
fixed window phrase or story, drops redundant extra inspections and varies repeated
automatic pages. Manual panel counts bypass it. Replay uses the recorded beats.
The planning pass compares projected scale, overlap and a 4×4 sample
of the existing CropQuality maps. It may exchange a repeated support
target or omit a redundant Study extension. Detailed coverage, explicit
series and anchor visits survive. Projected views live only in EditMemory.
SequenceActs.swift groups adjacent chapters into acts using a shared subject,
a continuing evidence run or a short return. Folder and grid gaps break an act.
The act peak guides Adaptive reach, preview suppression, feature selection and
reading time. A fixed window retains its width. SequenceLayoutIntent.swift
assigns an editorial purpose to a beat and scores feasible layout families.
The View and profile menus open Director Inspector from the submitted caption.
It reports act and chapter bounds, evidence phase, local purpose, window
choice and composition without invoking the planner or reading feedback.

For automatic Window pages SequencePage.swift compares landscape splits,
a protected diagonal seam and an optional column of related photographs.
The phrase worker projects heads and the shared subject into each cell.
A weak repeated insert may become a short strip or a horizontal comparison
within reach. Beat.pageCrops records normalized crops for the chosen slots.
The detail history drops a precomputed crop when it substitutes a target
or reduces its ceiling. The renderer uses these crops only for matching
slots and aspect ratios. Manual framing retains priority. A rejected
insert can fall back to a planned solo crop. Warmup includes the projected
scale without increasing the texture budget.

SequenceSpread.swift and SequenceOblique.swift run after automatic page
selection on the planning worker. A rail fits the primary view beside related
views. Framing retains a full canvas beneath up to three disjoint cards.
Mask values 32 through 36 select the inward trim, with rounded interior
corners. An adaptive diagonal splits two full-height images along opposite
corners of their overlap (40 and 41). The planner tests protected regions
on both sides. CardSpread stores normalized rectangles and crops. Warmup,
Metal presentation and manual hit testing share this geometry. Texture
replacement never chooses the layout. Window may borrow a related source
within reach. Story retains the original chronology.

For landscape pairs the shared-height pass intersects the seam intervals
permitted by projected subject corners before allocating the two cells.
Localized detections constrain a broad scene hint. Window can approach an
exact width fit from a solo overview when both crops contain the protected
regions. Manual zoom patches only the selected tile of the submitted frame
using its signed panel key. The remaining slots, masks and exclusions stay
fixed through the gesture and texture refinement. Framing feathers inward
on exposed edges, leaving the outside screen edge opaque.

ForegroundMap.swift uses the single passive preview worker for visited
folders when composition analysis is enabled. It checks idle state, cancellation
and file identity around Vision analysis of an oriented cached thumbnail.
The key window seeds a bounded queue with the current photo and its
neighbors. SequenceLab refines this order with visible panels, predicted
pages and nearby sources. ThumbnailStore checks the current window owner
and publishes both forecasts in one actor turn. Home in visible-only mode
restricts priority candidates to the viewport. Starting a background read
can interrupt a folder pass while leaving an active priority mask intact.
Completed entries include negative results.
ThumbnailStore prioritizes requested supporting previews behind the current
focus. A stamp-matched in-memory JPEG can reach Vision before the batched
thumbnail commit, even while the focus classifier awaits another file.
Show Subjects publishes available masks before reading supplemental boxes.
CatalogStats counts the Catalog.db and Thumbs.db file families separately.
Stored person-mask payload bytes are included in the catalog and exclude
empty result markers. New input
supersedes stale requests. Priority writes notify the viewer individually,
folder scans in batches. The worker reuses a Vision person-instance request. Missing
instances, dense coverage or sparse edge pixels trigger a fresh balanced
person segmentation request for that photo. Its support can trim each label
independently. Strong disagreement preserves the original labels. With no
instances the combined support supplies a single silhouette. Each photo gets
its own handler. General foreground extraction is outside this pass.
The catalog stores a version byte (2) and up to four local instance planes
at 160 × 160 (3,200 bytes each). A header alone records an empty result.
Legacy rows are skipped until the next passive visit replaces them.
File change and deletion invalidate them. SubjectDetector also keeps
occupied strips when a normal object scan already produced a mask. Old
rectangle-only data remains valid. SubjectCrop remaps the strips.

SequenceLabPlan.index reads ready maps with the metadata snapshot. No load
or presentation callback reopens the plan. SequenceOutline.swift associates
detections with a local instance by sampled coverage, retains ambiguous
interactions and uses pose context when a silhouette is absent. Single reads
the same snapshot through ViewerMontage. SequenceScene scores continuity
across adjacent shots by shared annotations and projected size and position.
An instance index is meaningful only within its source photograph.

For a two-view spread, mask 42 carries 33 normalized seam positions. Mask
37 carries a foreground instance for a Reference corner overlay. Editorial
uses a single contact edge. SequenceOutline projects 32 strips into the
inset, bounds the slope and extends each row all the way to the screen edge.
It accepts a supporting straight line for near-linear outlines. The resulting
cell-local matte (Metal 39) stays fixed under manual pan and zoom. Vision
data in the catalog is unchanged. Mask 38 blends disjoint circular or oval
insets into one continuous lead. SequenceEditorial checks the corners of
each target, mask overlap and lead clearance before replacing a film row.
After repeat removal, an eligible static close view can restore a fully
off-screen subject in a single ellipse. Both cells use the same source.
The planner compares circular, tall and wide apertures against the available
background. SequencePage.fillOverview applies optional screen coverage to
a static single overview in SequenceSingle and SequenceActs. SequenceLab
applies the same protection when no planned crop is available.
The lead crop and inset are frozen as a pair so later samples cannot swap
the restored subject or move the camera. Reference keeps the prior edit.
The planner
checks the projected strips against protected regions and keeps the ordinary
layout when clearance is insufficient. Hit testing and Metal consume the
same spread geometry. The second MontageTile carries the immutable boundary
in fragment buffer 4. Manual zoom preserves it across texture replacements.
SequenceOccupancy.swift rejects isolated specks before estimating the usable
silhouette. SequenceActs fits remaining cells after layout selection, tests
corner clearance before replacing landscape triptychs, and checks adjacent
crops for repeats. The original bit planes remain available to the renderer.
The Editor panel stores the optional Reference director in the viewing
profile. The default Editorial pass also evaluates feasible protected splits
and two previous stops along each candidate path. SequenceLab reserves
the next page first and estimates peak demand across the bounded forecast.
In tests, LOUPE_REPLAY_SHEET accepts an existing output directory for
local Window comparisons using scripts/director-sheet.html. Each report
contains grid numbers and projected geometry. Images stay external.
SequenceSpace compares candidate column widths and translations before
freezing a page. Landscape pairs can use two full-width rows or a clear
corner. Preview and arrival cues preserve the selected source and subject,
while ordered series keep their own slots. A related portrait may occupy an empty corner if its
head fits the circle and the main subject remains clear. Scene association
is local and does not assert identity. SequenceOccupancy compares projected
strip details and checks the outgoing and incoming views by source and crop
independently of divider style and panel order.
The optional Screen fill target in ContextSettings belongs to the viewing
profile. It defaults to off for older profiles. SequenceSpace compares the
overall and worst-cell coverage of automatic landscape pairs and proposes
splits from the protected bounds. SequenceActs can release a sparse pair
if both photos already occur together in a nearby series. SequenceSpace
rechecks the opening camera move against the new slot before freezing it.
For landscape overviews with a detector covering most of the photo,
SequencePage keeps the focal group inside the crop and scores alternative
offsets against secondary regions, zoom limits and native resolution.
SequenceActs checks same-source Window inserts against final card sizes
before counting stops. It uses the renderer's gain test and checks selected
inspection targets for edge fragments and poor legibility. A weak insert
can become a full-screen inspection if the target fits at a useful gain
within native resolution. Story keeps mandatory inspection targets. SequenceOutline ranks
cutouts by edge continuity, local exposure and sharpness when available.

ViewerSession ensures that the playlist has a thumbnail registration before
the director or Show Subjects reads catalog IDs. A corrected provisional
location, new labels or a completed mask pass marks the next event index and
Window batch for fresh analysis, even with diagnostics off. Existing pages
retain their geometry. Show Subjects starts with frozen shot masks and boxes.
Missing diagnostics can come from the catalog after registration. The caption
marks supplemental data so it is distinguishable from the original plan.
The priority queue preserves an in-flight head when only its forecast changes.
PassiveLibrary starts a visited batch at the selected photo and restores
natural order before temporal classification. It publishes the first subject
scan and first mask separately, then batches notifications. The first mask
can run immediately. Remaining classifier inputs reuse the same bounded JPEG
batch for masks after scores are imported. The folder pass covers remaining
thumbnails before crop scoring. See the [cold set measurements](bench/director-cold.md). Both paths use the same serial
worker and validate the catalog stamp before publishing.
Mask status distinguishes pending analysis, empty results, missing registration,
unavailable data, preview-only masks and masks linked to the plan.
SubjectOverlayView tints a single image. Montage panels sample masks at
Metal buffer 5 and region rectangles at 7, both in original coordinates
even when the sampled texture is a native patch. Switching diagnostics resubmits the current
geometry without advancing playback or waiting on inference.
The montage panel uniform reserves bit 31 for a deliberately reflected
photo. The lower bits hold mask counts, region counts and the mask offset.
The shader reflects the overlay coordinates only when it reflects the photo.
See ContourTests, ContextReplayTests and MontageRendererTests.

ViewerWindowController forwards completed full-screen transitions to
SequenceLab. A changed aspect triggers one background replan with the
new backing dimensions. Window restores the anchor and step, including
the exit beat, and Story recomposes around its active lead.

Classic is persisted as context 3 and displayed first. It bypasses the
montage and timeline while preserving the zoom mode and collage settings.
Single, Window and Story keep their existing identifiers. A paused solo
panel reports its projected source scale in place of the playback clock.

Independent context panels normally fade overscan to a neutral matte in
montageSample. MontageOptions.mirrorContextMargins opts Window and Story
into reflected overscan, including solo frames. MontageFrame carries the
flag through RenderLoop to TileRenderer. Sharpness and the first-panel
fold remain independent. Switching the margin treatment only redraws.
Ordinary single-source montage reflection settings retain their original
meaning. Neither path uses texture readiness to choose geometry.
Portrait targets use a separate framing envelope derived from face, ear, nose and
neck positions. Raw face rectangles stay available for masks and adjacent crops.
SequenceLabPlan reads quality maps in the same bounded batches as subject data.
It compares local detail with other candidate regions and adjacent shots with
matching action in the same folder. Inspection ordering, prominent close-ups and
highlight selection use the resulting penalty and projected pixel budget.
ViewerMontage takes the available map from the single-image event snapshot
when configuring a visit. Late analysis leaves displayed pages alone.
When a descriptor is absent the planner can still use geometry and native size.
See ContextReplayTests for the optional local ranking audit.

NativeDetail in LoupeRender checks the dimensions of the resident image
against the oriented source. Single requires the original. Window and Story
also accept a matching aspect at half resolution or finer for softness only.
Reduced readings stay local to the sequence and carry their scale in the
Collage report. Only original measurements enter ViewerEventIndex.
NativeDetail waits for frame traffic to
subside and issues a single small asynchronous blit on the upload queue.
It never initiates file reads, pyramid upgrades or synchronous GPU waits.
One probe is admitted across windows. The caller keeps each region's
focus, cleanliness, independent confidence estimates and patch counts.
ViewerEventIndex checks neighbors then the current source for Single. SequenceLab checks the
displayed and upcoming cached sources for Window and Story. A reset or
close cancels the corresponding work. The first visit to an inspection
freezes even a missing measurement. DetailHistory identifies a stop by
grid number and script position, storing evidence by source URL because
the window can rebase its indices. A later
score has no render callback. NativeDetail discounts incoherent variation,
paired edge overshoot, repeated block boundaries and signs of enlargement.
It checks adjacent gradient correlation, linear ramps and periodic changes in
edge strength along both axes. Below the ordinary edge threshold it compares
luminance differences over one, four and eight pixels to separate broad
transitions from flat fields. The blit covers thirteen 32 × 32 patches per
subject, up to eight subjects (832 KiB including row padding). The CPU
examines five first and stops if four agree on strong, clean detail.
At least three informative samples are required. The second strongest
focus estimate preserves sharp detail among smoother areas. Disagreement
reduces confidence. A separate upper quantile estimates repeated artifacts,
including chroma residuals. A reduced sample carries zero confidence for
cleanliness. See NativeDetailTests and the
[resampling measurements](bench/native-detail.md). A missing native sample
falls back to local preview legibility, including an absolute edge deficit
in regions with sufficient contrast, and then to the source pixel budget alone. DetailLimit applies the profile’s Zoom guard
to local evidence at the projected backing scale, using a cached estimate of
display pixel pitch. ContextSettings.zoomCeiling optionally tightens the
adaptive limit. Both the Collage panel and DirectorEditor expose this
choice. A monitor change reprojects the frozen evidence. Native patches use the corrected crop before dispatch.
SequenceLabPlan.prepareQuality snapshots available original samples for
crop ranking on the planning worker. Single snapshots them when ordering
candidate targets. DetailLimit.forecast projects the subject footprint
using backing pixels and physical pitch. The quality curve used to rank
crops is inverted at 55, 70 or 85 for Gentle, Normal or Strict.
The manual ceiling can tighten this result. Late samples never reorder
an existing edit. An explicit guard edit may adopt
newly available evidence and reproject the same stop. ContextReadout
reports requested and shown pixel percentages, the active ceiling and evidence
source per automatic cell in the Collage panel. A moving route labels the
opening composition. The tooltip gives patch counts, confidence, physical size, projected
quality and the relative priority of the limits.
Single publishes this report even for one page with diagnostics hidden.
Explicit zoom, registered spreads and panel
framing retain priority. Off keeps ordinary thumbnail quality rules.

A selection within the current Story listing seeks to the selected lead
or keeps that URL through indexing. A change of listing preserves the displayed
lead only when the selection itself did not change. A hidden canvas defers
refinement until the next visible session update. The 1920-pixel navigation
pass can use a JPEG XL DC preview near that size. Final refinement keeps
the requested resolution. On a cache miss, SequenceLab.Decoder resolves
archive members through ArchiveReader on the decode pool for both panel
images and native regions. See SequenceArchiveTests, ViewerMouseWorkflowTests and the
[large-image measurements](bench/native-detail.md).

SequenceLab prepares the next composition at its estimated pixel demand
using the same aggregate budget as refinement. New sources take precedence
over upgrades to retained sources. Stale private copies yield first.
Foreground presentation never awaits this work. A completed refinement
resubmits the existing MontageFrame with replacement textures, preserving
the resolved geometry, camera phase and masks. Only a timeline tick or
an explicit edit should move the camera. See NativeDetailTests,
SequenceLabTests and the paced photo transition bench.
Session updates cancel pending refinements satisfied by newly resident levels.
The quality worker checks again around texture upload to avoid replacing a sharper
cache entry with a smaller private copy. See ContextReplayTests and SequenceLabTests.
The inspection pass compares the opening partner and later targets in a
common full-height cell. A changed cell shape cannot justify the same
detail. Contact sheets use a common fill crop and reject large reflected
margins or clipped subjects. Dense rows limit seam spread to preserve the
boundaries between photographs.
Manual zoom and pan override automatic framing. SequenceLab stores the visible
tile in backing pixels. Both SequenceLab and MontagePlayback implement
PanelZoomTarget, whose shared methods create and advance MontageZoomGesture
for the selected image and cell. Pinch, right drag and thumb wheel resolve stops from this geometry.
Zoom steps use the same cell with ViewTransform.zoomStepped. A change of
owner, panel bounds or image size invalidates the gesture.
In Window, SequenceLabPlan indexes the leading action separately from tags
and keeps localized subject boxes by kind. With five or more candidates,
Balanced and higher can reserve the exit for a confirmed change and the
opening for its arrival. Detailed and Study can add chronological strips of
matching crops at local peaks in subject movement. Beat.cut records the
decision and Beat.matched carries the normalized targets into drawBeat.
These decisions use cached metadata and do not request extra analysis.
SequenceLabPlan.direct can frame a confirmed arrival with the previous
and following states, or emphasize the middle of a matched three-shot
series. A local peak in subject movement can use a curved split. A
photo can host a circular insert if the subject and intersecting
faces fit inside the circle. Shot.lensFrame projects the actual visible
image and protected regions to a corner in top-left coordinates. Both
automatic and user-selected circles stay within the photo. An unsafe
placement falls back to the plain pair without moving the main image
into a side column to make room for a detached circle. Window plans one
optional forward move on the opening overview, with at least 1.35× gain.
Beat.cameraCrop eases toward the protected destination and holds until
the cut. Comparisons and supporting details get a static dwell. The
clock sleeps through static holds and samples elapsed time on interruption.
Study holds the lead for successive compositions, with up to four extra
candidate regions per source. The lead and partner use staggered targets
and different magnification budgets. Final slot projections are compared
with the partner and previously shown regions before committing a stop.
Compilation applies the same extra coverage within chapters. Compilation adds inspections inside chapter boundaries
and restores the lead by identity when the detail level changes.
Backward entry restores the previous anchor's last composition. Panel count
and neighborhood size are separate. An insert can share the lead's decoded
image with an independent crop. Compilation keeps the grid selection and
steps to a readable point of each shot. Precise travel seeks continuously.
In Cinema, ViewerView sends horizontal right drags to SequenceLab.scrub
at 145 points per second. Release resumes with the same velocity decay as
MontageFlight. A vertical drag keeps the ordinary panel zoom gesture.
SequenceLab separates playback intent from its cancellable clock. A cut
stops the clock until the composition is drawable. Refinement belongs to
that composition and survives motion ticks. Hiding, Reduce Motion or an
explicit pause stops playback. With Flow disabled, Window previews one beat.
Story and Compilation play through the last beat and stop. Play at the end
restarts the timeline. ViewerView records playback intent before pausing on
right press. A click checks gesture ownership before button release. Cinema
and the Story or Compilation timeline use this click for playback. Chords,
scrubs and vertical zoom do not complete a click.
With Cinema and Flow enabled, Window cycles through the current anchor's
planned steps without changing grid selection. Compilation waits for Play
and cycles its timeline when Flow is active. Static Single detail stops
yield to MontagePlayback when Cinema starts.

The composition profile supplies emphasis and camera constraints. Changing
camera emphasis, intensity or maximum zoom invalidates the Window scripts
and their pinned shot metadata. Matching image textures remain reusable.
The overlay editor uses MontageOptions.preferCloseUps to override the
profile's detail preference independently of Window width and Detail.
Detailed can use reserve regions when close-ups are preferred. Timing
applies the same emphasis factors as MontageTiming and adds the camera
pause to preferred detail holds. The playback clock, seeks and readout
use the same duration function.

SequenceLabPlan reads catalog subjects and camera actions in cancellable batches.
Window prepares the current five-anchor block and both adjacent blocks off
the main thread. The viewer, local replay and review sheets use the same
windowScript pass. It yields between blocks and throws on cancellation before
publishing. Playlist ranges are zero-based, events and cold visits use one-based
grid numbers, and script keys are local to the metadata slice. A previously
cold visit suppresses new event input for its planning block. Event presentation
on entry remains per visit. Automatic joins compare consecutive blocks only
after local edits finish. See DirectorStabilityTests and ContextReplayTests. Indexing adds up to width minus one on each side for edge
windows. SequenceLabPlan.reel ranks at most one dense series per block,
anchored to grid order. SequenceLab keeps the scripts for navigation and
prefetch, pins overlapping shot metadata by URL across nearby reloads and
remaps preview pyramids when local indices shift. The same grid, metadata,
settings and viewport reproduce the same composition in either direction.
When two dense candidates have the same number of cells, movement of shared
subjects within the scene breaks the tie in Detailed and Study. In Auto,
SequenceLabPlan.paceInspections writes a per-cell zoom ceiling into the
beat after selecting the accent. This preserves the targets and the cell
assignments. A single insert keeps its full scale. In Detailed and Study,
closePair can add one large detail next to a smaller overview if the
backing pixel budget and projected gain justify it. This decision runs in
the same off-main reel pass. Matched series, locked counts and manual zoom retain their
own rules. Compilation indexes the current local playlist. ThumbnailStore.headerFacts
supplies oriented source sizes in batches. CinematicPath uses those dimensions
and the viewer's backing pixel size at indexing to choose candidate subjects. SequenceDirector chooses a route over up to four candidates
per photo using cumulative screen distance, scale changes and the per-photo
ranking. Missing geometry breaks continuity. Each beat stores target indices.
Growing compilation layouts subdivide the previous composition, with the
previous slots restored at zero progress.

ViewerView owns one ViewerEventIndex per viewing surface. Playlist.listingID
is stable across moves, changes on replacement or resort, and is excluded
from value equality. A utility task reads metadata in cancellable batches
of 32 and constructs an immutable SequenceLabPlan with event roles, scores
and a grid-number index. The shared snapshot retains measurement summaries and
fingerprints instead of raster masks, row bands and quality maps. Single and
Window restore a local range. For Story beyond one catalog batch, StoryDetails
uses a read-only StoryCatalog off the main thread, keeping up to one batch of
detail records plus the visible page. A changed fingerprint rejects the new
measurement until the next plan. The viewer cancels work
on replacement, analysis refresh, relevant camera changes and teardown.
A new context canvas reuses this task and its result. Window can open from
a bounded local query while the full index is still cold. It adopts the
map on subsequent anchors and keeps cold anchors stable within the canvas.
Story waits for the shared result. Single uses the same roles to prioritize
static montage targets and adjust cinematic holds and automatic endings.
The viewer leaves existing visits intact when the background scan finishes.

In Single, ViewerView keeps the explicit Play or Pause choice across photo
changes. Cancelling an outgoing camera flight leaves that choice intact.
MontagePlayback.configure applies it when building the next photo, and
ordinary cinematic arrivals also respect Pause. Changing context, Cinema
or Flow returns control to the profile. See ViewerMouseWorkflowTests and
the Single pass of `--photo-transition-bench --director-navigation`.

The toggle-director action (Option-G or middle hold) and Classic toolbar
button use ViewerView.toggleDirector. This temporary comparison keeps the
configured zoom and spread preferences intact. ViewerSession applies Fit
and single-page navigation while plainPhoto is active. A second press uses
the current lead and the prior Director mode. ContextSettings keeps the
last explicit Director selection separately from a saved Classic preference.

Window → Story enters at the current grid photo when the chosen themes
include it. Exiting a timeline explicitly selects its lead grid position
through ViewerSession.selectContextLead. This requires a matching listingID.
Timeline travel itself does not navigate the grid. SequenceLab applies montage
options before starting a replacement load. An in-flight load takes precedence
over recomposing a retained timeline. Both timeline paths publish through
apply, which ignores cancelled tasks and releases the indexing handle even
when no beat matches.

SequenceLabPlan.index applies ZoomRules.applyActions separately to each
photo using catalog candidates and detected regions. A grounded cue exposes
the union of its members through CameraAction.interactionBounds. A localized
pair from MontageEdit.analyze can propose a shared crop without naming an
action. Unverified catalog tags remain searchable. Face boxes still protect
crop edges. A grounded track takes priority over unrelated face tracks.

SequenceAccents.swift scores matched subjects using backing-pixel cell
sizes, profile weights and the catalog quality map. Optional detector
owner roles in panel-priorities.json are portrait-companion, featured-detail
and visibility-required. The last role requires light, contrast and edge
evidence for standalone inserts. Detection geometry remains available to
the interaction resolver. An unambiguous portrait can include a nearby
companion when no grounded action takes precedence. The existing bounded
native probe shares its eight samples between ordinary and series targets.
DetailHistory freezes each displayed decision on first use.
SequenceAccents also ranks one optional close view per Window phrase
and spaced inserts at Story inspection boundaries. The face track and
profile-selected subjects compete on projected size, legibility and
sampling budget. A single portrait needs no thematic tag. A multi-face
frame can use a unique spatial association with a portrait companion.
A matched overview stays beside the insert for scene continuity.
A spotlight can revisit a subject already established by an action.
For this optional insert and compact inspections, the edge comparison
uses the lower of the local and whole-frame references. Absolute light,
contrast and sharpness floors still apply. Visibility-required subjects
retain their original eligibility check at indexing. An existing three-cell
inspection may spend more of the screen sampling budget on one small
feature before closePair checks for duplicate coverage.

Adaptive Window can interrupt repeated pairs within a fixed five-anchor
phrase. A vertical series uses one subject across photos. A second row
requires another matched subject and two unused photos. Story restricts
these comparisons to already introduced sources in the current chapter.

SequenceTheme.swift infers a recurring subject within the bounded,
contiguous reach. A grounded action or portrait takes precedence. At
width five and above, a second subject needs repeated spatial association
and legibility. The theme weights comparisons and orders adjacent inspection
beats, preserving cuts and source membership. Debug readouts expose the
selected subject and companion. The peak uses immutable shot evidence so
a late event-index result cannot change the order.

SequenceExposure.swift is the optional final metadata pass for automatic
Detailed and Study layouts. Window forecasts each immutable five-anchor
phrase. Story accounts for up to twelve preceding beats within the chapter.
The planning worker weights inferred themes by normalized panel area and
nominal reading seconds. A wide event receives partial credit. Exact
region aliases share one key. For Automatic focus a replacement must
reduce the sum of squared screen seconds after reprojecting the candidate.
An explicit preferred focus may override that balance. Subject visibility,
sampling and crop protection still apply. A plain outgoing bridge may
become a settled overview if the next page repeats the pair in reverse.
The pass leaves no navigation history, starts no image requests and
does not depend on texture arrival or time spent paused.

SequencePage.swift identifies screen-shaped resolution outliers against
adjacent originals in the same folder. Automatic Window and Story reserve
a whole page for these. Protected wide shots also skip the smaller
bridge when a fitted lead would use less than 78% of the cell. Fixed
counts keep their existing source selection. If a two-column split leaves
a cell below 75% fill, a distinct detail may join the same two sources.
A three-panel Window inspection may allocate two stacked landscape views
beside a tall detail (folio). The planner checks protected crops and fill
before committing the slots. The renderer and prefetcher share that geometry.

SequenceScene.swift runs on the planning worker after exposure balancing
in automatic Detailed and Study edits. Within the frozen Window phrase
or Story chapter it assigns scene roles in runs of up to eight stops.
Scene changes and folder boundaries break the run. A bounded dynamic
program compares protected page alternatives, fill, legibility, repeated
geometry, thematic continuity and normalized detail samples from the
catalog quality map. It keeps up to six recent detail descriptors within
one planning call. The first Window anchors can also compare a homologous
area on the preceding source without reading navigation history. Static
duplicates may coalesce within one anchor. Required inspection choices,
explicit cuts and camera moves stay separate. Debug mode shows the role.
Reading floors for accents and releases influence the playback clock.

SequenceNative.swift follows scene selection. It can tighten one
supporting card in a Window phrase or a rate-dependent group of
Story beats. Only readable, protected subjects qualify. The planner
stores the crop in original coordinates and extends the reading hold.
For large upright JPEGs and opaque JPEG XL images SequenceLab requests
one padded region through TurboJPEGDecoder or JXLDecoder on the decode
pool. The latter streams disjoint output spans to the clipped buffer
through libjxl. It still processes the first frame. A resident pyramid
can serve the region through a bounded snapshot with weak backing.
Speculation prefers cached bytes. An upcoming source with a preview
and no pending visible refinements can read cold within two stops.
Navigation retains a matching upcoming request through intermediate
steps and cancels a request outside the forecast. Only the
matching submitted crop can use the tile, with UVs remapped on a copy
of the frame. Manual framing and decode failures retain normal textures.

SequenceRhymes.swift finishes the same immutable plan after native accents.
It compares consecutive two-panel inspections and can hold a common wide
crop while a related detail changes. Native accents and camera moves keep
their framing. A short history of six stops in Detailed or ten in Study
identifies a changed motif after a contrasting insert. Scene and folder
changes reset the history, as do chapter boundaries in Story. The pass
preserves source order and panel count. SequenceExposure uses the resulting
role for reading time and DirectorCaption carries it to the viewer.
SequenceScene and SequenceWindow compare the layout, surrounding sources, cut,
inspection role and projected cell before penalizing similar detail crops across
pages. Within-page comparisons still check the raw crop.

View → More Like This and the toolbar profile menu capture the current page
when the user opens the command. ViewerView retains only the submitted panel
geometry and source URLs for the current context. DirectorExample.Book stores
explicit reasons, local source references, framing and timing in profile-scoped
defaults. Selecting the same reason again removes it. The most recent mark
can also be removed after navigation. No image bytes are copied. When loading
a plan, SequenceLab snapshots DirectorTaste for the active profile and mode.
Selected reasons weight only their own features (theme, panel count, crop
area or rhythm). The playing edit stays immutable.

SequenceSubjects samples individual regions from the cached DirectorGrid.
It uses reciprocal matches within a scene and drops ambiguous links. Passive
analysis fills missing grids from available previews while idle. With no
grid, geometric matching uses a shorter reach.

SequenceDirection invokes SequenceShotSearch on the planning worker before
refining inserts. Directed edits at depth 40 or above with positive creativity
can select alternate framing and panel geometry. Short runs score establishing
views, interactions, follow-ups, details and releases together. Search keeps
eight paths across at most twelve stops or thirty seconds. It checks
cancellation between stops and preserves anchor order. Normal gives spatial
coverage more weight. Wow can promote an already contextualized detail.
Collection history and the search use projected area and reading time.
The latter discounts recent exposure using a 16 × 16 mask per crop.
The final ledger accounts for pauses during rolls after phrases are known.
After episode assignment, quietStep marks small internal changes within one
lead. SequenceLab.readableSteps skips them in direct and buffered navigation.
Automatic timing retains them. SequenceLab.ViewPositions indexes the final
edit once. Loading and status count the same manual stops, keeping a quiet
phase at its preceding stop and numbering Best Moments separately.
See ShotSearchTests and docs/bench/director-coverage.md.

SequenceContinuity.swift compares legal final layouts on the planning worker.
Editorial keeps a bounded path of six stops in Detailed or eight in Study.
It estimates the screen position and span of visible targets, scores cuts,
and can hold the lead or translate a protected crop on the same display.
Window finishes its fixed group of anchors together. Story uses the supplied
order and can retain the prior lead as a supporting view. An act's mapped
peak and following overview can earn extra dwell. No page is inserted or
reordered in this pass. Inspector notes expose comparisons and timing choices.

The toolbar and StatsBar share DirectorStatus. ContextReadout supplies the rendered lead's
playlist index and native size. ImageStatus.showLead uses its URL for cached metadata, position
and progress while the session retains its independent navigation anchor. Folder labels use the
submitted lead during context playback and survive a position-only note. Cinema owns playback controls
in every context. Smart Zoom keeps manual navigation in Window and Story.

After automatic direction, SequenceOccupancy.finalStops compares consecutive
stills within a lead. For implicit inspection lenses it also projects the
source crops into the actual cells with the screen budget. joinWindows
runs again after direction and across five-anchor boundaries. It retains
a visit for each playlist item, even if both sides have only one page.
SequenceDirection.completeViews checks single-panel coverage after local collection choices in
both modes. It compares crop overlap, honours subject and technique exclusions, and tests
source resolution before adding detail. DirectorEditor uses separate row models and fills its subject and technique menus on first opening. It separates subject priorities from
editing techniques and opens DirectorReview on per-photo coverage.

DirectorEditor offers Wow as an opt-in selection priority in Direction.
It uses the same saved Direction.Profile for Sequence and Story. It gives
readable joint subjects and strong framing more weight and reduces the
cost of repeating a topic. Explicit topic gaps, disabled techniques, Solo,
duplicate checks and zoom limits still apply. SequencePhrases favors
promotion, reveal and match cuts within the existing motion budget.
SequenceEpisodes scores accepted lead views at their projected cell size.
A high score can shift the peak and shorten flexible lead-in holds to
reserve up to two seconds for the peak within the 30 second budget.
Outside episodes, isolated local maxima can receive a shorter hold.
Beat.spotlight carries the score into edit notes and camera timing. A
single camera move arrives earlier on a push or holds before a retreat.
This changes neither the approved endpoints nor the color pipeline.

SequenceFraming projects each proposed insert through the planning zoom guard
at the intended cell size. Its composition score protects the target and
nearby faces, accounts for margins and empty space, and permits nested
details. Novelty measures change from the most similar previous view.
SequenceNative applies the same assessment to extreme shots. Beat.editNotes
surfaces the scale, scores and a skipped alternative when available.

SequenceCollection remembers accepted partners and topics. From depth 85
a group can return after a gap for another topic. completeViews can allow
two individual details at 85 and three at 95 with More, subject to quality,
coverage and policy. Before spaceSolos, refineInserts checks the last five
accepted pages within the chapter and folder, tries alternate framing and
preserves a stable comparison anchor when another panel changes. This
pass uses existing metadata and never requests a decode. See the
[coverage replay](bench/director-coverage.md) and DirectorStabilityTests.

After finalStops, SequenceEpisodes.groupReveals can move a free comparison
behind a related wide/detail pair within the same lead. SequenceCamera
then reads adjacent accepted single-photo views.
Within a scene it may reverse the second wide/detail pair to cut between
related details at similar scale. It keeps lead order and the set of visits.
CameraCue marks an establishing hold, continuous zoom, matched close view
or release. SequenceExposure sets reading floors using scene density and
event emphasis. SequenceLab takes the preceding submitted crop only on
automatic advance within one photo. It resolves the live destination after
the zoom guard and includes the tightest endpoint in staged quality demand.
A joined move replaces the ordinary cut. Manual travel, Still and reduced
motion retain discrete views. See SequenceDirectionTests.

SequencePhrases annotates edges of this edit. Once roll holds and camera
times are known, SequenceEpisodes chooses non-overlapping runs of 4–12
stops with a common visible motif and at least two neighbouring photos.
It preserves joined moves and phrase boundaries, prefers about 22 seconds
and assigns a nominal 15–30 seconds including extra reading time on the
peak. Free camera moves can follow the topic. Explicit crops stay intact.
The last five episodes in this edit can inform a return to a shared
visible subject after another episode if the action or framing changed.
Folder and chapter changes clear this memory. Calm passages accentuate
the peak. Brisk passages shorten flexible development holds, subject to
the same camera and layout floors. A brisk passage gets a calm successor.
SequenceActs reports the topic, role, rhythm, returns and nominal length. Playback speed,
manual input and time spent waiting for pixels are outside that budget.

SequenceLab accumulates signed steps during indexing and carries excess
steps across Sequence windows. A delayed status shows the pending move
or target while the previous drawable is held for panel readiness.
ViewerSession marks a single-page JXL focus with active context sources
as panelPlayback. CachePlan then requests compressed bytes only. ImageCache
can start neighbour reads once the current bytes arrive. Clearing the
context restores the ordinary preview and full-resolution plan.

SequencePlanning.windowScript runs phrase and episode planning after the final cross-block
join. Blocks keep independent phrase membership and share motion memory
over the scheduled range. Match cuts compare subject scale and position projected through the
actual planned slots and crops. When a single pose is associated with
each visible subject, nose, ear and neck landmarks inform head direction
and lean. Ambiguous poses fall back to geometry. Each phrase stores the expected incoming and
outgoing panel keys, stage, focus and reason. A roll or build can reserve
several consecutive edges. A cooldown leaves ordinary stops between phrases.
A chapter or folder boundary clears the topic and technique history. The planner uses the existing
technique weights, depth and creativity, never creates pages or changes the
Solo pass, and leaves the reference edit and highlights alone. DirectorReview
separates changes to transitions from changes to content. Its attentionLedger
counts distinct projected crops, holds, returns after absence and nominal
area-weighted seconds. Beat.screenFractions normalizes nominal slot areas
after subtracting insets. It feeds CollectionHistory when choosing partners,
theme exposure and the review ledger. A distinct crop contributes its peak
share to full-screen equivalents. Holds add seconds without raising that
peak unless the crop grows. Intermediate motion samples do not enter the ledger. For a multi-cell roll
the stationary intervals between shifts share their seconds among visible
cells without adding visits. PhraseFlight uses one travel interval and two
stationary intervals per intermediate cell, with a separate final hold.
The planner estimates steps from projected tiles and playback resolves
the actual shift from the two submitted arrangements.
Promotion requires spatial overlap with the enlarged crop. Closely spaced
whole-row sweeps and cascades incur a larger style penalty than film rolls
or single-cell shifts. MotionMemory also charges a shared, decaying cost
across styles. A full-row sweep costs more than movement confined to film.
Reserved edges stay together. Recovery continues across chapter boundaries
within the planned sequence and resets at a new folder.

SequenceLab supplies PhraseRequest for a discrete edge. ViewerView validates
the preceding URLs and the motion preference. RenderLoop installs PhraseFlight
atomically with the new pages, using its presentation clock and the preceding
resident submission. At 6K the render thread holds the prior composition
until the flight has a presentation receipt or four preparation ticks have
elapsed. It then starts the motion clock without shifting the colour clock.
The flight samples source-preserving rectangles and
per-panel colour entries in either direction. Montage mask 60 selects the
frontmost moving rectangle in the existing Metal pass. A per-tile bit
preserves the background outside a single photo during overscan. The fixed leads in
a film can be shared. Each rendered sample uses at most eight tiles. No
additional catalog request, timer or full-screen transition surface is needed.
An incompatible geometry falls back to the ordinary transition. Cancellation,
manual travel, a replacement page and the final frame release the old pages.
See PhraseTests, MontageRendererTests and the [coverage replay](bench/director-coverage.md).

DirectorPolicy.solo stores optional per-subject overrides in each mode's
existing policy. Fewer is the default. Shot.jointSubject requires a localized
region with at least two members on this source. A one-object action still
carries event timing and subject priority. No folder or neighborhood vote
establishes a pair. SequenceDirection.motifs supplies theme weights independent
of Solo. detailTopics ranks optional detail stops and camera destinations
within a photo. Prefer the joint region or grounded action, then readable
portraits and independent subjects, then supporting details. Skip automatic
extra magnification for an already tight subject. Keep profile order within
each rank and use the existing crop, resolution and overlap checks.

After assembly, spaceSolos checks matched regions and implicit inspection
lenses against the source in each cell, including cells borrowed from other
photos. Normal leaves solo inserts alone. Fewer and Rare suppress weak or
redundant solos and require two and five lead visits respectively between
starts of the same solo topic in a draft. Never excludes recognized solo
targets on a photo with a joint subject. Required visits and mixed pages
keep their other cells and use original framing for the blocked subject.
Unclassified regions are preserved. ContextReplayTests with LOUPE_SOLO_AUDIT
compares all rates in Story and Sequence, tracks one-object cues separately,
and checks that sets without pairs are unchanged across Solo settings.

The Collage page hosts the context editor. ContextSettings persists mix,
accent, hold and both shot frequencies. Changing mix, focus or frequency
rebuilds the plan through the existing cancellable path. In Window and
Story, Close-ups thins optional same-source pairs or adds distinct
readable inspections before exposure ranking. Extreme independently
controls the eligibility of existing slots for near-native accents.
Off disables those promotions. Rare visits alternate Window phrases,
Normal visits each phrase and Often can use two parts of a phrase.
Story uses chapter groups of 24, 12 or 7 beats with a minimum separation
of 12, 6 or 4 beats. Profile only bypasses both edits. Hold affects playback timing directly without
replanning. The nominal score does not include user pauses, transition
time or playback overrides. Profile only bypasses the exposure pass.
Best Moments keeps its own timing.

SequenceFilm.swift compares two leads with a strip of two to six details
and a three-row page with two leads between strips of two or three.
The middle can carry the details or establish the scene. Two detail rows
require distinct related subjects. The planner tests metadata only, within
the eight-source render budget. It retains the shorter panorama and column
fallbacks. It checks projected crops, resolution, shared subject visibility
and scale differences. Film strips compare each projected detail with
all earlier cells in its row, falling back to box and crop overlap for
small regions. Wide windows can sample the start,
strongest change and end. Story supplies a history range in its own chapter.
finishSeries resolves redundant returns, promotes a readable related detail
or leaves one still overview. Playback allows time for the configured
transition before the reading interval. Manual steps remain discrete.
ContextReplayTests audits reach, layout cadence and immediate source reuse.

SequenceLabPlan uses the existing playlist. One parent folder selects
Story. Themes filter in playlist order. A gap or confirmed change of action
or motif starts a scene. The director can emphasize an interior change using
motion and pace. A linear pass compares interior changes across the
story for the strongest hold. Repeated motifs reopen in chronological
order. Three-frame strips are limited to one per chapter with at least
eight edit positions between them. In Window automatic comparisons and
dense features compete within a fixed five-anchor phrase. Extra detail revisits material already introduced in that
scene. Multiple parents select Compilation. Selected themes form ordered
chapters with first-match ownership. With no selection, chapters follow
first motif appearance. Detail changes time and inspection coverage in both.

SequenceLab.Resident consults the session ImageCache for each visible source
and during lookahead. A compatible upright opaque RGB pyramid shares
textures in the context working space chosen from the viewer or sRGB.
TiledImage.snapshot retains a bounded suffix of levels and a weak link to
the original. TileRenderer resolves montageSource at encoding so a resident
original can supply finer levels even beyond the 8192 decode cap. The
snapshot remains usable after eviction. SequenceLab budgets retained levels
by actual pixel area, estimates requests from oriented dimensions and
prioritizes both adjacent cuts over more distant sources. Finishing a visible
job defers a second forecast until the current warm batch completes. Matching complete compressed bytes
also bypass the cold refinement delay. Fallback decoding applies orientation
and converts to the common color space. Cached thumbnail proxies can go
straight to refinement. Missing proxies get a navigation preview up to 1920 pixels.

SequenceLab.beginStaging holds the last drawable and defers the new dwell
clock until all required sources are available. SequenceLab.refine combines
the resolution needs of repeated crops by source. While staging, only retained
levels count toward ordinary cell readiness. A borrowed weak backing can be
evicted between the readiness check and encoding. Completion of the final
foreground job or native patch calls finishStaging to revalidate the current
composition. The next cut replaces that intent. A missing preview still
pauses playback. When every panel has pixels, a failed upgrade submits
the complete layout at available resolution. The ordinary delayed refinement
retries once and suppresses further failed requests for that source until
the next cut. Slow preparation and errors use the viewer toast.
Matching jobs survive partial cuts. Obsolete jobs are cancelled and may not
publish after ImageIO returns. Sharp images remain available for reversal
within the existing pixel budget. Reindexing cancels jobs and remaps both
quality tiers by URL and revision. Quality redraws preserve normalized crops
and skip transitions. Preview, refinement and proxy conversion share a
DecodePool with one to three workers based on a quarter of physical cores,
reserving foreground capacity when possible. Blocking ImageIO operations
run outside the Swift cooperative executor. DecodePool.runCancellable shares
a cancellation flag with Dispatch workers between stages. The worker owns
its slot until it returns. Queued prefetch jobs can gain or relinquish visible
priority, while independent missing panels start before joining existing flights.
A bounded ten-image preview cache covers eight slots
and two nearby images. After a foreground presentation, a utility task looks
up to two steps ahead, or three if the nominal remaining step budget
at entry is at least two seconds. Within an episode the forecast extends
through the remaining stops in the travel direction. The two nearest
stops take precedence over the peak and other distant requests. For a
source first appearing only in cells up to one third of the viewport
area, only enlargements within two stops increase the warm target.
Larger first appearances use the maximum across the episode forecast.
An already visible compact source can wait until its return is near.
Visible compact cells omit the 1920-pixel overview floor. They still
request the full backing-pixel projection through the tightest planned
crop, sharing the largest demand among cells using the same source.
Native inserts retain their separate region path. First steps and rapid
scans defer speculative JXL work for 180 ms. Consecutive steps 180–1500 ms
apart start preparation immediately. A shared JXL request finishes before
the forecast checks the decoded dimensions for an imminent upgrade.
Visible JXL
reads scope a user-initiated process activity to the request, allowing
idle sleep. SequenceLabPlan.upcoming crosses
already planned Window passages in either direction. At most two
ordinary sources are prepared. Two near requests can run together when
the pool has two background slots, visible refinement is idle and both
targets fit the pixel budget. Otherwise admission is serial. A new visit
cancels the forecast loop. Useful decodes keyed by source can pass to the
next forecast or directly to staging. The utility pool keeps a foreground
slot reserved on machines with multiple slots. Each activity ends when
its decode finishes. Staging checks all projected sizes before submission.
Reindex and close cancel the shared decodes and the native region task.
Index changes remap retained sources
by URL. During initial indexing accumulated discrete steps or continuous
timeline travel can be applied when the plan arrives. Geometric hit regions
are computed from the final displayed crops. Loading, errors and progress remain AppKit overlays.
ViewerView.presentContext submits an immutable RenderPages snapshot to the
existing RenderLoop. Its optional montageImages array follows panel order
and can reference the same pyramid twice. ViewerSession prioritises visible
sources in the existing thumbnail and ColorCorrector queues. For photos
without listing stamps, ColorCorrector takes the coarsest resident tile
through the background upload queue, keeping results local to visible panels.
RenderPages.montageColors carries independent fades into the Metal pass,
which applies the cubes before blending the seams. Playback, keyboard,
wheel notches and trackball roller steps use the configured photo transition.
ViewerView.wheelStep routes discrete navigation through the same wheel gate
in Single and through SequenceLab.discreteStep in Window and Story. Key,
wheel and ring steps share PhotoTransitionPolicy.Cadence. Repeats and bursts
cut without an effect, even between crops of the same source. Only playback
can start a long editorial phrase. A manual step
pauses playback and preserves the outgoing frame. Continuous trackpad travel
interrupts the transition even when the new composition has the same lead URL.
The manual flag survives asynchronous window indexing
and prevents Flow from restarting on the next anchor. In Smart Single, a
wheel change of photo suppresses the pending automatic camera at arrival. Story scores full-size slot
arrangements by usable area and lead share. Jumps across multiple beats
during scrubbing skip the transition, as do individual scrub crossings. For Window dissolves PhotoTransitionRenderer includes
submission time up to a quarter of the transition. RenderLoop interpolates
compatible full-height panel boundaries. MontageFrame.layoutMask carries
diagonal or curved seam direction and rectangular or circular inset
ordering into the eight-source Metal pass. For rectangular inserts with
softness enabled, bit 4 selects an inward feather. Bits 0 through 3 narrow
the left, top, right and bottom edges near faces or localized subjects. Panel hit testing uses the
same boundary equations as the shader.
ContextSettings.Shape overrides the static two-panel geometry in Window
and both timeline modes. Shape changes redraw the same beat without a
new script or transition. Rounded overlays use layout 5 with a signed
distance mask in Metal and matching corner hit tests. Circle and diagonal
masks are also independent of animation. Same-image inserts that lose
detail at overlay size retry the regular split before being removed.
Best Moments is an optional suffix of the timeline. SequenceLabPlan.highlights
scores primary shots from the filtered edit, prioritizes scene diversity
and rejects nearby repeats. Its fixed pool is bounded by the selected
Window width. Adaptive picks the smallest supported size covering the
selected scenes, up to eleven. The playback clock and scrubbing use the
same beats. A separate replay count appears in the status bar. The last
replay stops even with Flow enabled. Play Best Moments can enter the suffix
without changing the persistent end preference. A size-limited protected
camera move is evaluated against the current panel, with its endpoint
included in visible refinement demand.
Story and Compilation scrubs drive panel geometry directly. Optional
Context playback and individual steps share the viewer transition settings and Reduce Motion policy.
Leaving Context cancels its pending work and invalidates the ordinary viewer
snapshot so Single redraws even when the selection never moved. See
SequenceLabTests, MontageRendererTests and the [window benchmark](bench/2026-12-22-montage.md).

## Collages and Flow

For Auto, MontagePlayback chooses the close lead before counting panels. The
static assignment reserves an overview where useful, then allocates distinct
subjects or details with at least 1.4× projected scale over a containing shot.
Before playing a phrase the viewer samples five positions in each split after
pixel limiting. A conflicting split gets a validated alternative or fewer
panels. MontageEdit stores the normalized allocation with the beat for forward
playback and reverse seeking. Locked grids preserve the user layout.

CompositionOptions carries the optional `montage-emphasis` from a detector
profile into MontageEdit.Scene. The default `narrative` preserves action-first
ranking. In `wide` and `detail`, CameraActions keeps grounded cues for timing
and protection while leaving the explicit subject chain intact. Analysis
orders the eligible subjects, MontageEdit selects leads, endings and cuts,
and MontageTiming combines pacing with the user's speed and dwell controls.
Wide and detail limit automatic grids to two panels. Contrast favors distant
subjects and more frequent splits. Manual panel counts still take precedence.

The viewer stores panel count, seam shape and width, mirroring of the layout, pose,
context, Flow and camera tuning in shared persistent `MontageOptions`. Changes
propagate to open windows. The standalone Collage popover and the advanced
sidebar share the same controls. Selecting a grid preserves the zoom workflow.
Only Cinema automatically activates a saved Flow preference. One panel without Flow uses the
ordinary viewer and camera until explicit playback. `ViewerToolbarController` and
the Collage and Behavior pages of `SmartZoomPanel` route through the window's
shared actions. Photo transition style and duration still use folder settings.
The default transition is Dissolve. Explicit settings take precedence.

The reflection controls are independent of layout flipping and seam softness.
Missing reflection fields in saved MontageOptions follow the profile with
soft margins. In contrast mode, profile-driven and automatic folds require
two matching mirrored skeletons, at least five corresponding landmarks and
an unobstructed axis. The flight computes this axis once. Fold, turn and
relay beats fade the reflection in and out on the source clock, including
reverse seeks. Resting frames have no automatic interior fold. Explicit
fixed-axis effects remain available in any profile.
MontageOptions.Reflection plans a fold for the first panel. Auto tests gaps
around the lead against protected details and members in oriented image
coordinates. A still uses its assigned crop. MontageFlight stores a fixed
source axis for the phrase so scrubbing cannot move the cut between subjects.
Explicit symmetric modes use the current panel center. MontageFrame carries
the fold and margin treatment through RenderLoop to MontageUniforms. The
fragment folds UVs before tile lookup. Sharp margins skip the four extra
filter taps and attenuation. One-panel frames bypass both effects.

`ViewerView.prepareMontage` checks `ViewerSession.cinematicVisit` and discards
geometry on a new visit, including a replacement image at the same URL.
While an eligible photo transition waits for its destination, the outgoing collage
keeps its published snapshot until the incoming photo can replace it.
A pan can invalidate a camera request without invalidating the current composition.
Late detections can complete a pending start. During interaction, manual
framing or an established timeline, ViewerMontage retains new inputs for
the next plan. Seeking restores the scene stored with the phrase. Manual
take selection offsets the scene opening independently of layout variation.
Cinema reserves horizontal right-button drags for montage time, including
starting a take on the current photo if there is no montage timeline yet.
In Manual and SmartZoom, `PhotoScrubGesture` locks horizontal navigation separately from a SmartZoom
down-then-sideways layout change. `RenderLoop` holds the transition at the
requested fraction until release. Horizontal travel must clear a 20-point
dead zone and dominate vertical movement. The viewer samples displacement
again on mouse-up. If the capture is cancelled while held, the session
returns to the origin after cache adoption, provided the navigation generation
and the destination still match. Below halfway the viewer returns to the source,
otherwise presentation continues from the held fraction.
`SubjectFinder` can add Vision body landmarks to cached boxes from the existing
oriented proxy on its serial work queue. The current visit requests poses.
Neighbour prefetch stays on ordinary boxes. The generation check drops obsolete
pose work before or after a blocking Vision stage. The application checks image
identity again on delivery. `MontageEdit.analyze` ranks subject groups and insert
candidates separately. Optional user preferences next to detector.conf are
independent of the inference cache. The optional `paired` list in
`panel-priorities.json` identifies categories whose adjacent, similarly sized
detections may form one framing region. `SubjectBoxes.pairedForFraming` works
on a copy for SmartZoom and Cinema. Different known owners cannot be paired.
The optional `paired-lower-limbs` list groups variants of one detected distal
limb category even when the two detections have different positions and sizes.
Matching ankle landmarks let the pair's crop include visible knees and hips.
The overlay still has the source detections. Optional `inset` categories
supply one simultaneous insert per parent. `SubjectBoxes.inspectionRoute`
retains up to two distinct detections for successive shots of a single subject.
Independent paired regions without inset detections leave that inspection available.
`MontageEdit` uses a common scale for that pan and limits further visits using
the existing phrase history. Hands and wrists do not become independent
inserts or route stops. A wrist close to a configured `contact` category
can propose a joint frame. This geometric cue cannot establish an action.
`MontageEdit` plans phrases, fits panel
geometry to the scene and limits enlargement using source and drawable pixels.
Automatic collage crops adapt to the available source pixels, including larger
photos that can exceed the camera's nominal magnification without exceeding native
resolution. Manual adjustments use the normal viewer's scale limits. Automatic
layouts keep a dominant close-up when an added panel cannot reveal a distinct
subject or enlarge a detail beyond its size in the original photo.
Panel framing accounts for the soft mask at internal seams and removes
discretionary crop padding before exposing reflected margins. A subject's
required bounds and the native pixel budget can still require overscan.
For multi-panel candidates `CompositionOptions.layoutOptions` excludes type,
hold and ending weights. The ordinary camera retains its framing preferences.
Group rank uses confidence and proximity. Hold and ending preferences remain
available to playback. `MontageFrame.distribute` runs once per proposed grid
during a rebuild. It checks projected size and overlap after native limiting,
reserves at most one overview and rejects redundant inserts. The same comparison
validates the static grid and sampled moving splits: overlapping panels at comparable
image density require a distinct visible subject or meaningful wider coverage. Auto can retry
with fewer panels. Figure sequences reuse the planned inserts. Keep layout
retains normalized cell geometry per viewer across visits. New Layout discards
that template. No photo pixels or subjects are stored in the template. `MontageTiming`
maps playback time to source time for independent move and dwell adjustments.

`MontagePlayback` owns playback on the main actor. Its cancellable sleep covers
one phrase. `MontageEdit.frame` applies zoom and region protection to the
two endpoints before interpolating scale in log space. During playback the
viewer only applies the pixel limit, without reassigning an overview
based on a moving seam. Pausing captures the latest presented time, removes the motion and
publishes the sampled panel geometry atomically with motion removal. Flow keeps up to six earlier phrases for reverse
scrubbing and a bounded record of recent transitions and sequences. View teardown,
a change of owner or an input interruption cancels the outstanding wake.
`MontageEdit.landscapeAllowance` supplies a shared exception to the native
limit when a landscape photo fits the display width at 1:1 and a native
crop would leave less than 1.55× magnification over Fit. The photo can be
slightly taller than the display. A Smart Auto opening can fit the width
when the face band fits and the width fit stays within the pixel budget.
The split validator also checks combined coverage at similar magnifications
to catch adjoining slices that individually have little overlap.
Smart framing, the camera path, panel allocation, manual panel zoom and the
last pixel clamp use the same scale budget. Actual source headroom still
governs inset eligibility. A crop must still pass the protection solver.
`RenderLoop` samples immutable `MontageFlight` on its presentation clock.
`TileRenderer.encodeMontage` selects a resident level per panel. Ordinary
collages share a pyramid. Zoom Lab can supply one pre-oriented pyramid per
panel in a common color space. One Metal pass combines the panels and seams before the ordinary
transition. Pipeline compilation runs at utility QoS on first use. Direct
bilinear sampling skips per-panel MetalFX and deband passes. See
[montage measurements](bench/2026-12-22-montage.md), `MontageAnalysisTests`,
`MontageEditTests`, `MontagePlaybackTests` and `MontageRendererTests`.

## Cinematic motion

Zoom Lab 7.6.2 defaults cinematic motion on for enabled Smart Zoom. An explicit
configuration still wins. After a successful Metal opening, ZoomTransit releases
the grid and starts the camera from the visible landing transform. Disjoint
subjects of the same type can form separate stops. The viewer receives focus
before transition capture is re-enabled on leaving the browser.

`ViewerSession` ties the carried ordinary starting frame and profile targets to the current photo visit. A visit
includes the photo source revision, decoded image identity and SmartZoom settings revision. Cached and
late subject results pass the same visit check before `CinematicController` can use them. The viewer
binds a one-shot appearance request to the carried single-photo render snapshot. `RenderLoop` resolves
the request after unblended photo pixels are encoded successfully and positively presented. Movement
also waits for any photo transition that owns the visit. The presentation timeout
includes the configured transition duration. Manual camera routes allow two seconds
after presentation for late analysis while the same visit remains untouched.
For a rapid or repeated step, ViewerSession carries CameraArrival.afterBurst until the
decoded photo arrives. CinematicController defers motion for the cadence settling interval
after presentation. A superseding visit or gesture cancels the wait. A notched wheel
invalidates SmartZoom only when a step is accepted or a folder gesture claims the event.
Camera eligibility is evaluated on the incoming photo. A missing presentation receipt
allows one fresh render of the same visit before static framing takes over.
See `--cinematic-bench --cached-input` for keyboard and wheel coverage with Optical Flow Smooth. On detection timeout,
an untouched automatic visit releases its framing to the ordinary subject glide.
Director derives rear-view cues from the optional detector-wide `director-rear` list through
`DetectorFraming` and `CameraAttention`. `CinemaDirector` precomputes resting scores for protected
candidates. `CinematicSubjects.groupedDetails` checks existing detection boxes for configured
context cues or distinct people. Director defers group-only singles before route coverage is scored.
A tighter pair from the profile may follow a broader composition. This path reads no catalog scores.
`CinematicTiming` adjusts the relative emphasis of the selected stops. For compatible
Director moves, `CinematicController` advances the target index to the second destination and sends
one immutable flight through the intermediate transform. The render clock samples position and
log scale with a shared tangent. Cancellation still retires one flight and creates no midpoint timer.
`FinalCrop` in `SubjectComposition+Protection.swift` resolves extra magnification from a fixed base.
`SubjectFraming.interactionBounds` records the closest nearby pair from the first matching
two-part Director context rule during composition. A positive crop can pull toward the pair
when both regions are visible. This reuses the existing boxes and protection solver.
`FinalCrop.subjectBounds` exposes the normalized union of selected objects and their
interaction region for reframing a planned shot in a different viewport.
`ViewerSession.smartFraming` uses the folder and profile percentage for ordinary Auto after selection.
`CinematicController` applies it only after choosing the endpoint. The controller retains one base
composition for adjustment on the same visit and viewport, replacing it on the next route.
See `CinemaDirectorTests` and `CinematicArrivalTests`.
Slideshow routes retain the shorter subject window. See `CinematicArrivalTests` and
`--cinematic-bench --round-trip --use-renderer-receipt` with two still photos.

`CinematicPath` eases logarithmic scale and interpolates the center by the change in viewport size to keep a
shared screen anchor stationary. A leading combination establishes the group view. Members also listed as
individual targets can follow in descending profile weight, with chain order breaking ties. Each close-up
must gain at least 15% in scale over the group after protection and intensity are applied. Other targets are
checked against the actual visited boxes so gaps between group members remain available. Auto derives the destination from centered
Fit independently of the live starting transform. Pan uses the ordinary scale and the profile overflow
policy. The optional close-up bias increases the size and strength of individual Auto targets. `CinematicPlan` in `CinematicRoute.swift` chooses the endpoint before
scoring detours between up to four views. Subtle, Cinematic and Explore allow two, three and four moves
respectively. `CinematicController` owns the schedule and uses `CinematicMove` for distance-based timing
and a bounded pull-back on long pans. Slideshows cap the route at two moves. Static framing applies the
chosen endpoint. See [Cinematic SmartZoom](cinematic-smart-zoom.md) and `CinematicRouteTests`.

With adaptive context enabled, Auto establishes the composition before considering close-ups.
Multiple instances of a single leading kind can open as a group and end together. Individual stops
use ordinary selected protections so a wide establishing shot does not suppress detail.

`ViewerView` gives the camera temporary ownership of the visible transform, keeps the tab's framing
memory separate and relinquishes ownership before processing a manual gesture. Hidden and superseded
visits cancel their route. The camera settles on a static view when motion is disabled by accessibility.
`SmartZoomPanel` is a native retained page in `ViewerSlotsController`. For a named profile,
`Config.applyingProfileCamera` overlays validated `DetectorSetup.Mode.camera` values on the folder
configuration, then applies this tab's camera draft. Manual remains off. The toolbar and panel derive ZoomWorkflow from SmartZoom mode and effective
camera playback. ViewerWindowController switches both together, with a tab-local playback
override for Vision. ViewerSession.go calls beforeMove only after finding a destination so
an unsuccessful step preserves the current visit. Camera saves only those
settings through `DetectorProfileFiles`. Framing and the editor save the composition with the camera.
The profile chart reads effective camera settings and priority counts from the panel snapshot.
On first display, the panel reads an optional user-owned camera catalog on a utility task.
`CameraRecipe` validates a complete scene and mood grid against the profile camera keys.
Its optional priorities reorder existing rules and update individual weights. The window
applies this draft in `folderConfig` before SmartZoom and Cinema resolve their targets.
Explicit folder and tab overrides continue to apply. Revert clears both drafts. Saving a
recipe also persists its chain and weights. New profiles get an independent copy.
An optional local sample of detected regions drives a histogram of simulated Cinema endings.
The panel evaluates it on a utility task 45 ms after the latest input, cancelling on replacement or hide.
`CameraProfileChart` in `CameraStyleBuilder.swift` binds both menus to the rule selected when
the menu opened. `ViewerWindowController` stages pause and final weights per named profile,
applies them in `folderConfig` and clears them on Revert or successful save. `CinematicPath`
copies both maps to the plan so replay and playback use the same routing and timing.
The sample is read once per panel and never invokes image loading or detection.
`CinematicPlan.subject(for:)` identifies the rule behind each original stop before final
cropping. `CinematicController.Configuration.flight` selects the actual landing index for
both playback and the simulation, so an uninterrupted passage contributes no intermediate hold.
Trying a recipe applies one tab draft through the Cinema workflow. Creating a profile opens
the existing editor with a copy of the current priorities and the selected camera settings.
Vision uses `Settings.editConfigFile` for global defaults. Framing and Tools are created on first use.
The controller publishes route start and end to the sidebar and skips per-frame group evaluation.
`ZoomRules(config:editingProfile:)` keeps the editable profile accessible while its detector is unavailable.
The viewer uses the ordinary initializer and continues to fall back to Vision.
A named profile can carry a bounded detector-specific reference table in `director-style`.
`DirectorStyle` scores nearby Auto crops inside the ordinary protection solver. The
`scene-context` flag changes reference weights using the current category counts.
Pan-only and explicit steady centers bypass this step. The private reference table stays
in the detector profile and is retained in learned profile snapshots.
`cinematic-attention` enables `CameraAttention` on the existing plan. It checks
per-subject visibility and detail, including partial crops during interpolated moves,
before reordering or dropping stops. The chosen ending and required group opening stay fixed.
`CinematicSubjects` selects independent stops from the cached boxes. Isolated hand
details, small border fragments with intact alternatives, and weak foreground patches
within a person may remain in group context without becoming individual close-ups.
An unlabelled saliency region yields to recognized subjects. The plan keeps eligible
automatic endings separate from intermediate targets, including protected wider variants.
In Director mode, `CinematicPath` also proposes up to two wider protected variants.
`CinemaDirector` ranks ordered paths of at most three stops using a frozen linear
model. Automatic can vary among the leading composition and its eligible highest-weight
members, or distinct instances of a leading kind. Secondary targets can still connect
the route. The viewer's `CinematicController`
counts actual play starts per URL for the latest 64 photos and cycles through up to
five near-scoring distinct routes. It retains no pixels and does not persist history.
For Director and attention-enabled playback, CinematicPath associates protected views
with their subject kinds. CinematicTiming scores the selected route once, including
its endpoint, using profile weights, centrality, detail gains and a second readable
subject. CameraAttention estimates readable detail from the projected short side
relative to viewport height. CinematicPath softens Auto magnification above a detail-dependent threshold (1.9–3× Fit)
before applying intensity and rechecking protection. CinemaDirector and CinematicTiming
discount excess magnification against the centered Fit baseline, independent of
the live starting zoom. DirectorScene supplies reference geometry and weighted category co-occurrence.
CinematicPlan also checks up to four tighter protected crops per eligible ending.
Automatic playback can use a closer crop if the detail or style gain outweighs
the extra zoom. It preserves target visibility except for an already clipped
person surrounding the selected detail. Explicit protection always applies. CinematicController stores the resulting pause and travel multipliers and clears
them on slideshow adoption. No scoring occurs during animation.
The expandable comparison in `SmartZoomPanel` computes weighted reference summaries
and Auto crop estimates using a copy of the tab's browse state and available boxes.
It cancels outstanding work on collapse, replacement or hide.
See `CinemaDirectorTests`, `DirectorStyleTests` and the [SmartZoom panel measurements](bench/director-framing.md).
The Interface settings control movement independently of the photo-transition style. View › Preview
Cinematic Motion runs one route for the current photo. See `CinematicPathTests` and `--cinematic-bench`.

## Photo slideshow

`PhotoShowController` owns the explicit Play, Pause and Stop commands and one cancellable wait.
The wait runs from a positive presentation of the current photo. With camera movement enabled,
the final composition must also present before the controller advances. The viewer can share
the camera's first Fit receipt or request a new ordinary frame from the same render path.
Each receipt and wake is tied to the current play attempt and visit.

`ViewerSession` advances the slideshow by one item in the existing order and uses its normal cache
and history path. Its automatic step surfaces a failed file and stops at the end of the current list.
The window pauses the slideshow before forwarding manual input to its existing handler. Losing
visibility or key focus also pauses. Play resumes from the visible photo. PDF, video, comparison,
tab overview, Home and long-image reading do not run the slideshow. The dwell setting is independent
of camera movement and photo transitions. See `PlaybackSequenceTests`, `--slideshow-bench` and
`--slideshow-soak`.

## Reading long images

`LongImageController` keeps the reading position in the oriented image. `ViewerView` supplies the
drawable area after pinned panels, handles the reading gesture, and leaves presentation confirmation
with `ViewerSession`. The built-in Space binding can advance a screen while reading is enabled. Explicit
bindings can advance or skip in either direction. A held key stops at the edge until the next press.
See `LongImageRouteTests` and the [AppKit and Metal benchmark](bench/2026-12-13-viewing-navigation.md).

ThumbnailDatabase installs its existing SQLite busy timeout before accessing either cache
header. A short lock at startup must not immediately disable the disk cache for the session.
See ThumbnailDatabaseTests.openingWaitsForBriefCatalogHeaderLock.

## Native browser and logical tabs

`ViewerWindowController` mounts one `DirectFolderHost` per window. Start, Places,
Favorites, folders, Photos, Recent and Sessions share `BrowserTab` and `LoupeHomeSource`.
`NativeFolderPresentation` coordinates the native sidebar, Start view and Metal grid.
`MissionNavigationBar` owns history, breadcrumbs, filtering and toolbar commands.
A breadcrumb chevron requests only its parent from `FolderBrowserSource`; places
retain source order, and folder entries use the parent's sort off the main actor.
Navigation, parking, hiding and teardown cancel pending menu requests.

`FolderBrowserSource`, `PhotosBrowserSource` and `CollectionSource` deliver through
the weak `BrowserSourceTarget` propagated by `LoupeHomeSource`.
`BrowserTabSourceTarget` records facts, review state, summaries and last-viewed dates
in the browser tab, and forwards visible images, invalidation and navigation to
the host. `NativeFileBrowserCommands` validates the active provider and selection
before dispatch. The window owns the viewer, plugin panels and comparison.
`BrowserInspectorController` consumes the selected entry. DirectFolderHost validates
the location when dispatching progress-panel pause, preparation and cancellation.
See `DirectFolderProgressTests`.

`BrowserTab` in HomeScreenModel owns `BrowserCollection`, `SidebarNavigation`,
viewport anchor, listing loader and image demand. The loader chooses direct or
recursive streams and rejects superseded responses, reconciling cached listings
with verification, partial updates and failures. `BrowserGridBridge` in HomeScreenKit
keeps generations, resident identities and the bounded demand window. It retains
unchanged visible revisions during verification. Resident image and mark changes invalidate
`Native55` directly. Its single display link coalesces changes and stops when clean.
`NativeFolderPresentation` records the viewport anchor from the full demand window,
including folder mosaics outside the JPEG slots. `GridCardText` formats state and
optional detail for Metal. See [grid measurements](bench/2026-12-20-native-grid.md). The native grid checks its hit map
against the current listing before accepting an action. Type-ahead searches a
cancellable snapshot off the main actor and rejects stale hits. F2 opens
`GridRenameEditor` with the selected name and selection length, and the commit
checks the current focus, generation and selection revision before invoking the
source rename. Leaving the grid or changing generations cancels editing.

The source prepares streamed indexes, file positions and stamps off main before
publishing. Provisional catalog listings also prepare their indexes and never
supply verified stamps. The two most recent complete snapshots retain their indexes.
`FolderBrowserSource` submits the viewport to the bounded thumbnail store and cover
queue. With `thumbs-ahead=folder`, the same requests also prepare the remaining photos
and covers of the visible folders' subfolders for the catalog. `visible` and `off`
limit generation to the requested files. `ThumbnailStore.encodedCell` checks revision before returning stored JPEG.
Native covers reuse decoded mosaics. `BrowserImageStore` encodes image-only fallbacks
on a serial utility task and drops obsolete slots. Parked windows share one extra
image window's slot and byte limits. The preceding parked browser trims its images
one main-queue turn after parking, only if it has remained parked. A viewer
transition releases thumbnail demand. Closing cancels the listing and pending
sidebar work, then detaches the native presentation.

`DirectToolPage` retains Everything, Web Images and Library pages, suspending
the inactive grid and parking unused tool views outside hit testing and
accessibility. An unsupported browser destination can hand off to HomeView.
That handoff records history, selection, anchor, filter, recursion and filter
field selection before retiring the direct host. HomeBrowserView resumes
the listing state before publishing. Older `SessionSnapshot.Browser` records
still decode without these optional fields.

### Logical windows

All viewer windows use `MissionWorkspace` with logical tabs. The release bundle uses the ordinary Loupe
application support directory. Its logical windows file takes precedence over
the previous native session snapshot. When that file is absent, startup imports
the previous session, or its pinned projection when full restoration is disabled.
The isolated Zoom Lab retains its own profile.

`WindowRegistry` owns transfers and overview. `MissionTabSessions` allocates IDs
per window. `ViewerWindowController` captures the outgoing filter, selection,
anchor, grid style, history and viewer state before reusing the direct browser.
The presentation invalidates the previous listing identity even for two tabs
in the same location. Inactive tabs hold value snapshots and optional small
previews. `ViewerSession.openLogicalTab` restores the view even when file URLs
are identical. A transfer assigns a local receiving ID and moves the snapshot
before releasing the sender. The renderer stays in its window.

`MissionTabSessionStore` coalesces pending writes and atomically replaces
windows.json off main. Quit drains the writer. Startup opens only the active
session of each window and warms other covers from the catalog serially.
Folder history survives in-process transfers; relaunch restores the current location.

`MissionTitleAction` routes unmodified presses on empty navigation and tab strip
backgrounds to AppKit dragging. Double-clicks zoom the window. Logical window menu
commands route through the registry and active session. Ctrl-Tab and its reverse
leave marked text, modal sheets and overview alone. Reopen Closed Tab retains
a bounded per-window stack; reopening creates a new ID and returns to the
previous index in the unpinned group. A pinned tab cannot be closed by Close Tab.
The Open sheet validates the window and initiating tab before routing its result.
Copy Path and Show in Finder use the visible selection, PDF or current photo.
An empty browser selection never borrows a URL from the viewer underneath.
See `NewTabRoutingTests`, `BrowserTabSourceTargetTests` and
`NativeFolderWindowBench` for native routes and populated collection fixtures.
`NativeWorkspaceRelaunchBench` uses a separate debug bundle identified by
local.loupe.mission-check. Run with LOUPE_DEBUG=1, isolated LOUPE_RELAUNCH_DIR,
LOUPE_CONFIG_DIR and LOUPE_CACHE_DIR, session-restore=last, and
LOUPE_NATIVE_RELAUNCH_FIXTURE containing Roll 001 with 100 photos. LOUPE_RELAUNCH_PHASE=seed exercises native filter focus and tab commands,
then terminates normally to flush the workspace. The restore phase verifies
persisted tab identity, pin order, photo, toolbar style and return to Start.

## Tab overview

AppKit owns windows and Spaces. Each controller owns a MissionWindowTabs
coordinator and at most one interactive HomeScreenKit MissionTabStrip.
MissionWindowTabs retains one LoupeTabHost adapter with weak controller and
registry references. It supplies the group's tab previews, uses the registry
as the drag domain and routes commands back through its live tab checks.
The grouped viewer and native File View share one full-width bottom titlebar accessory
below the unified toolbar. AppKit owns window controls, toolbar grouping and button sizes.
The two-line viewer status fits within 36 pt. The strip resizes its own accessory without
changing toolbar style or titlebar height, and File View pins both rows in fullscreen.
A single viewer hides the strip. Browser compatibility hosts reserve their own content mount.

`ViewerToolbarStatusView` keeps labels, progress and controls above a dark, within-window HUD backdrop.
A nested NSGlassEffectView in NSToolbar can blur even higher sibling layers on macOS 27.
The native `ViewerToolbarController` dispatches commands through `Actions`, numeric popovers and native menus.
The windowed `WindowToolbarRevealController` uses the native content layout edge, cancels pending hides during
menu tracking and numeric popovers, and rechecks the pointer after dismissal or the hide delay. AppKit owns
the fullscreen reveal of both native rows. `ViewerToolbarVisibility` chooses auto-hide or pinning from logical
tab count, current surface and settings. See `WindowToolbarRevealTests` for intent, cancellation and pointer
reveal; `ViewerToolbarWorkflowTests` for native action routing; `NewTabRoutingTests` for strip retention.
Photo tabs use MissionTabSessions.Tab.stripTitle for a stable folder caption.
The overview and window keep file names. The selected photo can borrow two
decoded neighbors from StripController via missionPhotoContext. This adds no
thumbnail requests. HomeScreenKit fits the current photo in the center and
dims available side images, dropping them when the tab becomes inactive.
The strip keeps tab width and horizontal scrolling stable during a vertical drag. HomeScreenKit coalesces
height changes to the display cadence while the pointer moves; the active mount consumes its local displayed
height. The full-width bottom edge owns drag and double-click actions.
Wheel events over the strip reach its horizontal scroll view before general viewer or playback input routing.
MissionTitleAction defers to visible titlebar accessories before testing underlying content.
The resize grip opts out of AppKit window dragging. Double-click toggles compact titles
and the last expanded previews. Preferences and cross-window refresh are committed after the gesture.
See [tab resize measurements](bench/2026-12-20-tab-resize.md).
The strip resolves dragged logical IDs against the live registry. Reordering and transfers update the
window's tab snapshots and preserve the selected identity and pin order. See `NewTabRoutingTests` for routing. The compact picture also backs the titlebar tab strip. `CompactTabPreview` downscales an already displayed
browser card, strip cell or PDF preview on a shared serial actor. The controller can
also read a resident grid JPEG or an existing thumbnail cell. A visible viewer with the direct browser includes the current item in normal thumbnail demand even with the filmstrip hidden. The shared raster is 202 × 144 pixels for the largest preview at 2x. Each tab keeps the latest pending
source and one small raster. Changing the represented item clears the previous picture, and closing
cancels the conversion. The accessory never participates in hit testing. The registry updates its pin.
`WindowRegistry.snapshot()` records pin indices in each saved window after excluding
transient comparisons. `SessionRestorePlan` validates the indices. Ordinary launch restores
the pinned projection when full restore is disabled. Explicit file opens retain precedence.
The last unpin can replace an otherwise omitted Home-only session.
Lazy tabs take their title and parent from the saved path. WindowRegistry requests one
catalog cover at a time per restored group. ThumbnailStore uses the existing location
lanes to look up a cached JPEG for the file, folder or indexed descendant. On a pinned regular
JPEG file miss only, the store may generate a cell while the viewer is idle after a size and
stamp check (experimental 8 MiB input limit). Folder covers stay cache-only. Neither path
opens a browser or enumerates directories. See ThumbnailStoreTests and the debug pin probe.
Activation and close invalidate a pending result. See `SessionStoreTests`,
`SessionSnapshotTests` and `SessionRestorePlanTests`.

With the browser focused and the standard strip binding, T opens the overview outside active name
typing. In the photo viewer T continues to toggle the strip. See `CompactTabPreviewTests` and
[the navigation measurements](bench/2026-12-13-recent-navigation.md).

`WindowRegistry` owns the overview for the current logical window, using the live `MissionTabSessions` IDs and order.
`TabOverviewController` presents a collection view inside the selected window and restores its previous
first responder on dismissal. Opening the grid leaves the current tab active. The window forwards navigation
to the grid before sending input to the underlying viewer. Search matches tab titles and content locations.
Filtering and reordering preserve the focused logical tab ID. Pins are stored in each tab snapshot and
ordered ahead of unpinned tabs. Filtering disables drag reordering when it hides any cards. The close
button and File menu close the focused logical tab through the registry, retaining close confirmation
and Reopen Closed Tab behavior.
Visible cells request one preview at a time from ready thumbnail data or a resident PDF page.
For native folders the registry first uses an opaque resident JPEG slot, preferring the selection.
The preview decodes off-main and validates the slot and folder before publishing.
The overview drops results after reuse or dismissal and releases its byte-bounded cache on memory
pressure. Thumbnail lookup cannot read the original. The overlay suspends photo history
confirmation for the covered viewer and comparison panes. Preview invalidation uses the existing
thumbnail catalog and PDF backing lifetimes, with one thumbnail subscription while the overview
is visible. See `NativeFolderWindowBench` for logical overview navigation and cancellation.

## Photo comparison

File View's ordered selection and the viewer's two-step toolbar and File menu actions route to `WindowRegistry`.
The registry holds the selected photo URL, which supplies the filename in both menus, and opens a transient
viewer tab for a fixed pair. In a logical-tab workspace the comparison opens in a separate
transient window outside logical sessions. When names collide, both menus and the panes show distinguishing origins.
Compact origins switch together and the canvas accessibility label keeps the full distinguishing text.
Session
snapshots and Reopen Closed Tab skip comparison tabs. Source viewers keep their own playlists and transforms.

`PhotoComparisonView` gives each photo a clipped Metal surface with its own `ViewTransform`.
`PhotoComparison` owns matching proportions, common zoom limits and the common pan delta. Proportion matching
tolerates one pixel of rounding on the shorter edge of the smaller photo, capped at a 0.5% relative aspect difference.
Each pane becomes interactive when its own preview arrives. A gesture that changes a lone preview’s framing
keeps the pair unlinked when the other
preview arrives. An untouched proportional pair starts at matching visual scale. The Match Visual Scale action
changes the other pane once and preserves the Link Pan & Zoom choice. The active
filename has a checkmark and the canvas accessibility label identifies the active photo. Both URLs
are current in the tab's existing `ImageCache` session, using its current and companion slots. The normal
bounded decode and render paths supply previews and full pyramids. Comparison uses the configured
orientation and rendering defaults. The pane zoom menus and shared Fit and Actual Size commands apply
individual scales for the linked pair, or change just the active pane when unlinked. Each pane retains its
desired centre. A failed pane can retry its URL through the current cache session. Only the focused pages of
a visible session can reset, and sessions displaying the same URL share the retry. Cache notifications refresh
the failed pane while the healthy one keeps its transform.
`PhotoDetail.swift` evaluates a page at its drawable scale for both comparison labels and render
presentation measurements. Each render page carries the original oriented thumbnail size when seeded.
The step gate can still advance on failure without treating that as a sharp rendered frame.
A pane marks its zoom percentage as Preview while its resident levels
are too coarse for the renderer’s drawable-pixel scale. Seeded entries carry the thumbnail’s native dimensions
so that stretching it into a pyramid level cannot count as detail. Cache updates refresh the label and its
accessibility value even when the transform stays fixed. Hiding the tab clears both render snapshots and withdraws its
foreground plan. Activating the tab revalidates both source revisions. Closing unregisters its cache
session and stops both render loops. See `PhotoComparisonTests` and the real-window
[`--photo-comparison-bench` workload](bench/2026-11-24-photo-comparison.md).


## PDF reading

`OpenRouter` keys filesystem PDFs by document path for Finder grouping and tab reuse.
`BrowserListingSource` lists them in File View. `Playlist.mediaExtensions` excludes them and
`FolderPlaylistPreparation` removes them from recursive photo sequences.
`ThumbnailStore` schedules a Core Graphics first-page cover through its existing read and decode limits
(`PDFFile.cover`). The database keeps the encoded cover with its revision.

`ViewerWindowController` mounts `PDFReaderView` in the same window layout as photo comparison.
The PDF control strip collapses with Option-Command-T. Find and Go to Page reveal it.
In continuous two-up mode PDFKit keeps vertical spacing and gets zero horizontal margins.
PDFKit still centers unequal pages within its document-wide columns.
The reader publishes a PDF view string with the page, scale, fit mode, spread layout, direction,
continuous scrolling and margin preference. Optional extras carry the normalized center in page
space, local page rotations, bookmarks, paper color mode and sidebar pin. A session snapshot takes precedence over the per-file record.
Legacy page numbers still work. FolderPositions keeps an independent set of up to 1000 PDF paths in
`pdf_views`, sharing the folder write queue, rename handling and quit flush. The reader writes its current
view and uses shared per-document bookmark state for panes of the same path. Named location bookmarks keep
the page-space anchor and scale relative to fit. `PDFBookmarkStore` hydrates a bookmark record off the main
thread and preserves edits and explicit empty lists in `pdf_bookmarks`, independently of the limited reading
position cache. File View moves migrate the saved record and retire the old path's readers as writers. Return from Bookmark and Return to Reading keep separate transient origins. See
`PDFLocationBookmarkTests` and `--pdf-bench FILE --location-bookmarks OTHER`.

`PDFPageVisibility` confirms distinct cropped pages from two matching PDFKit viewport samples. The reader and
both comparison panes sample their own visible clip after layout. Hidden windows, inactive logical tabs, the tab
overview and detached temporary previews stay outside coverage. `FolderPositions` stores the resulting ranges
by document and file revision in `pdf_page_coverage`, separate from `pdf_views` and its saved anchors.
It flushes with the existing position queue. File View moves carry the state to the actual relocated revision.
A replacement starts with no coverage. No document text or passwords enter either record. The toolbar's
shown count moves to Reading Options when it cannot fit. See `PDFPageCoverageTests` and
`--pdf-page-visibility-bench ORIGINAL REPLACEMENT`. See the
[PDF coverage and subject-pan measurements](bench/2026-12-13-pdf-coverage-and-subject-pan.md).
After a successful open, the reader reports the page and total to the window. `RecentStore`
keys each PDF card by its document path and updates progress in place. A restored tab enters
Recent on its first page turn. `CollectionSource` uses the PDF itself for the cover and
`RecentOpen` routes it back through file opening. See `RecentStoreTests` and `PDFReaderBench`.
PDFKit owns the live document, links, text selection and precise device scrolling.
The window forwards input to the reader before PDFKit starts text tracking. Photos and PDFs share
`KeyboardLayout.viewerBinding` and the effective input map. PDF menu items and bound mouse actions
use the reader's action dispatcher. The reader derives page and spread scales from `ViewTransform`,
including page breaks in document units. The fitted axis stays centered during pan. Continuous mode
keeps vertical scrolling available. Ignore Page Margins uses normalized bounds from `PDFFile.contentBounds`
without changing the original page or its annotation coordinates. `PDFMarginGuide` combines comparable
nearby scans after checking their margins at the original pixel grid. Oversized or uncertain scans use
the full page. Ordinary vector pages keep their existing per-page fit. The bounded sample cache survives
discarded preview rasters, with document
revision and page rotation as owners. A page or spread visit freezes the resulting fit and explicit Fit can
refresh it. `--pdf-bench FILE --scan-margin-fit` exercises fitted reading, late analysis and return.
`PDFPointer` translates window-space drag deltas into the magnified clip view and uses the photo
velocity tracker, coast, right-drag stops and thumb zoom. A display link runs only for a coast
or to reopen the wheel gate on the next frame. Resigning key, losing visibility and closing stop motion.
An unmodified press over a link stays pending until release over the same annotation. Crossing the drag
threshold transfers the gesture to pan. Option-drag and non-link annotations pass through to PDFKit.
`PDFLinkPreview` owns the temporary local preview or external URL detail. Its raster work uses a bounded
independent document and verifies the reader and file revision before publishing. Closing, losing the
window or opening the tab overview cancels it. Preview input leaves the reader's saved navigation
unchanged until an explicit follow. See `PDFLinkPreviewTests` and `--pdf-bench FILE --link-preview`.
The reader follows local destinations through PDFKit and observes its navigation history, page and scale
to keep the controls current. The toolbar occupies a fixed row above each reader, including in fullscreen.
AppKit owns the screen-edge menu reveal. The toolbar fits whole control groups to the available width, with a compact
continuous scrolling toggle and a menu for hidden commands. A dedicated worker opens documents
independently of search. Each reader owns a `PDFSearchCoordinator` and a separate search document.
A shared lane schedules one bounded page slice at a time. It gives a fresh Next or Previous
request the first slice, then rotates between readers. Within a reader, the explicit result takes
priority over filling the result list. Only page indexes, text ranges and bounded snippets leave the worker.
Hiding the tab or leaving search releases the search document and preserves the published list
and its cursor. The reader also releases the search document after completing its work. Find or
Next results resumes with a fresh worker document at the verified revision. Both opening paths
check the file revision before and after the synchronous PDFKit open.
On SMB, a read can change ctime. PDFPageCoverage.Revision therefore compares device,
inode, size and nanosecond modification time there. Local files also compare ctime.
An in-place SMB rewrite preserving both size and mtime can escape detection.
A new query clears the list. Document and request generations reject stale callbacks.
Closing also cancels loading and drops the PDFKit document. Passwords are used only in memory.
The reader records the first search origin before showing results. Return to Reading cancels search
and restores that reader's page anchor, zoom, layout and navigation panel. The running reader alone
holds the origin and its recent queries. PDFKit continues to own Back and Forward. Neither search
context enters saved views or session snapshots.

`PDFPreviews` renders whole crop boxes with an independent Core Graphics document on one serial worker.
It prioritizes current pages, then adjacent spreads. Fast turns bias the queue in the reading
direction. At higher scales a delayed refinement keeps the previous backing until a larger image is ready.
Margin fitting includes neighboring pages of similar proportions. At most one reader owns the cache. Hiding, closing,
changing readers and memory pressure release its images. Moving cancels obsolete jobs between draws.
The reader matches visible page geometry after layout to attach the backing below native tiles. On an
unrecognized layer layout PDFKit draws normally.

`PDFNightProtection` keeps a bounded page-classification cache for each reader and submits one
eligible page at a time through the serial preview worker. It checks the source revision and
inspects drawing operators within capped local PDF streams. Original paper stays visible while
classification is pending. An image or uncertain page keeps the whole visible spread in its
original colors. Verified plain pages share one Dark Paper filter across the preview backing
and native tiles in that reader's clip. The choice is saved with the reading state. See
`NightPagePolicyTests` and `--pdf-bench FILE --night-protection`.

`PDFNavigation` reuses vertical table cells for pages, contents, bookmarks and search results.
Pinned navigation takes space and a left-edge hover shows an overlay. The bottom scrubber floats over the
document after an explicit page turn or jump and dismisses after a short idle period. Hover and drag keep an
already visible scrubber open. Losing the key window, hiding the tab or closing dismisses it.
One serial worker draws visible thumbnails and reads outline destinations. The sidebar and scrubber share
its bounded, in-memory cache keyed by reader, page and local rotation. Reuse cancels pending thumbnail jobs.
Closing discards the reader's entries and memory pressure clears the cache.
Search streams page-local match snippets to the table in bounded batches.
The next result batch continues from the first omitted character range. `PDFTools` uses independent
documents for local Vision OCR, region capture, PDF extraction and PNG export. A comparison mounts
a second reader with independent controls and shares page and relative center under a reentry guard.
The window supplies history callbacks for both files. The session snapshot stores the primary tab.
See `PDFFileTests` and the [real-window benchmark](bench/2026-12-12-pdf.md).

### Zoom Lab presentation

Build the isolated lab with `LOUPE_ZOOM_LAB=1 scripts/make-app.sh`.
The lab bundle keeps its workspace separate from Mission. The native ViewerToolbarController supplies the
viewer commands including Nearby Photos.
NativeFolderPresentation keeps folder navigation and model ownership. WindowScene55 owns the window grid,
Atlas55 supplies Loupe typography and the device to HomeScreenKit’s GridMetal, and RenderLoop presents the grid or viewer on the
same drawable. ZoomTransit borrows the selected card until viewer presentation. A logical
tab change cancels pending navigation and drops the prior transition origin.

In Zoom Lab 7.6.1, ChapterScrollView routes ordinary travel through NSScrollView.
At the edge FolderChapter translates the current cells by the signed scroll distance
on Native55's display link. The first 94 points expose the sibling name and known
metadata, the cached folder artwork and a directional arrow. ChapterScrollView
settles a partial forward gesture at the divider. Only a new burst at that stop
or an explicit confirmation can enter the next listing. A click outside the
divider cancels. The header previews the destination in the final 38 percent
of travel. Cancelling restores the source heading. Momentum never confirms navigation.
Travel beyond the divider during sibling lookup is limited to half a viewport
and starts a preview when the listing arrives. A fresh event is needed to
finish that delayed transition. Further travel starts a cancellable lookup of the sorted listing, from the catalog
or a background names pass. Only the first or last viewport enters the scene.
Its layout uses FolderGridLayout. Reversing to zero or pressing Escape cancels
the work and leaves the current grid intact. Once the divider passes the viewport,
DirectFolderHost opens the sibling at the matching edge. Ordinary directory
revisits use the BrowserHistory anchor. Search and recursive results retain
ordinary scrolling.

A downward right drag scales the current grid into FolderCarousel. Each discrete
wheel event retargets the same flight by one folder. Horizontal and phased input
track displacement. Clicking the center or pressing Return opens the focused folder. An upward
right drag commits the folder hit at mouse-down, including either side card.
Missing the cards leaves the carousel open. NativeFolderPresentation validates the generation and location around
sibling lookup. The carousel keeps a moving window of up to seven folders
and a reference to one raster per folder. The preview saturates at the carousel depth.
While no sibling is known, the original grid and heading stay fully visible.
Carousel titles use the atlas’s dark caption veil and light text. A second right drag down goes up a level.

FolderBrowserSource publishes validated adaptive cover images into FolderArtwork.
The shared, cost-limited cache uses the folder path, independent of viewport,
selection and thumbnail shape. A refresh invalidates the changed folder.
Tabs, their overview, native Start, carousel, and chapter previews reuse the available CGImage.
The parent, carousel and chapter divider can borrow the same atlas texture key.
On a miss ThumbnailStore.navigationFolderArtwork uses the folder-card sampler,
remembered file and adaptive composition in the utility lane. A validated parent
card wins over an in-flight reconstruction. The same cost-limited cache retains
the decoded cover samples. Folder tabs use the committed strip height and nominal
card width at 2×. The serial composer retains the primary photo and can use up
to four samples. A lone portrait stays centered above a fixed caption.
During live resize the strip retains its rasters. On refresh, LoupeTabHost
deduplicates resident folders with stale dimensions and schedules one serial
utility pass per window. A changed request or host teardown cancels the pass.
FolderArtwork checks record identity before publishing and keeps a single
tab size per folder. CompactTabPreview passes the resulting folder raster
through without conversion and downsamples viewer images preserving their aspect.
The tab strip uses matching artwork geometry. The
carousel transforms the live source grid at index zero and only requests
artwork for the neighbors. The chapter divider fits it inside 81 × 54 points.
FolderGridLayout.squareGap controls both axes of square photo grids and their
chapter previews. Captions below the tile reserve a separate text row.
GridTextSize is a persistent window-independent choice in View and the caption
context menu. Native55 invalidates visible text on selection. Atlas55 passes
the chosen value to its worker alongside the frame, keeping preferences off
the rendering thread. The caption cache key includes the font size.
The cold-opening probe uses presentation receipts only. Tab changes invalidate
pending delivery. ZoomTransit retains the borrowed tile or live cover until
the viewer presents actual image content. Failed or superseded visits and
window teardown cancel the wait. See FolderChapterTests, AdaptiveFolderCoverTests,
NativeFolderWindowBench and NativeColdOpeningBench.

Native folder mosaics travel as CGImage references from FolderBrowserSource
through NativeFolderPresentation to Atlas55. The presentation retains the current demand window
and reuses a texture key when the very same raster arrives again. Visible
cards outrank prefetch. On dense grids folders can use the remaining native
BrowserImageDemand capacity up to 512 IDs while encoded photo slots remain
bounded at 240. Each parked page accounts for the borrowed cover rasters.
The legacy JPEG route is available for the isolated [cover benchmark](bench/zoom72.md).

TabOverviewController uses cached previews for compositor-driven transitions.
Motion generation guards prevent a delayed choice after dismissal. Both
logical and window tab groups go through the same cancellation path. External
teardown is immediate. Reduce Motion bypasses the expansion.

The [native input probes](bench/zoom692.md) run separately with
LOUPE_CHAPTER_BENCH=1, LOUPE_RAPID_PAIRS=1 or LOUPE_RMB_PROBE=1 alongside
--native-folder-bench. The chapter probe also checks inward activation,
unconfirmed wheel travel, overview cancellation and switching logical tabs.
See [7.0 presentation measurements](bench/zoom70.md) for the return probe.

NeighborOverview uses the session playlist and ThumbnailStore directly. The grid button
toggles the persistent view. Hold Option for a temporary view, or pinch down from Fit.
NeighborZoom owns the detent and gesture state. NeighborOverview owns the visible indices,
in-memory JPEG window, hit testing and geometry. It replaces filmstrip demand while active,
coalesces thumbnail notifications, and submits a GridFrame61 to the viewer render loop.
Release, Escape, loss of focus and tab changes cancel pending work, remove only this
owner’s frame and restore filmstrip demand. Selecting another photo uses the strip scrub path.
Arrow keys move a separate focus and Return opens it. Command-Up or a second
pinch inward goes from persistent neighbors to the folder. The transition carries
only visible rectangles in window coordinates keyed by path. Native55 maps them
into its viewport when presenting the destination. NavigationPinch commits one
level per completed gesture. Pinching on the local grid goes up or opens the
card under the initial pointer if the generation and hit map are still valid.
For local folders DirectFolderHost mounts FolderShell67. Its AppKit viewport, header
and status bar own the available space. The shared zoom control feeds ViewerWindowController.resizeBrowserCards,
which defers saving until a slider drag rests. DirectFolderHost retains one HomeScreenKit
HomeSidebar in FolderShell67 and applies SidebarNavigation presentations to it.
SidebarEdge68 handles resizing, edge tracking and overlay animation. Hiding the
browser suspends the panel’s search and stops pointer monitoring. The tab strip resize target is centered on its grip.
Both grips use HomeScreenKit MissionResizeCursor with tracking clipped to the
actual hit target. Only a drag retains the cursor outside that target.
The header shares a mount snapshot refreshed off the main thread at creation
and after mount notifications.

NativeStart69 owns the five Start categories and the top-level Sessions and Collections destinations, and recycles StartCard69 buttons.
Compare invokes the shared photo picker while keeping the native browser and its logical tab intact.
An unavailable source falls back to Recent within the current logical tab.
The logical tab keeps the category, offsets and selected recent in memory.
NativeFolderPresentation validates the current Start revision, handles actions and supplies
CGImage covers from ThumbnailStore. Leaving Start cancels the serial worker.
In Zoom Lab 7.6.2 DirectFolderHost.attachShell installs the native shell.
Places, Recent, Favorites, Sessions and Photos use the same Metal viewport as
folders. BrowserTab owns the listing and input actions. Native55 positions the
Recent date sections, and NativeFolderPresentation passes the current collection images
directly to the atlas. Folder-specific gestures and photo opening flights
remain scoped to local folder listings. FolderChrome67 owns header and status.
NativeFolderPresentation retains the bounded image store. NativeFolderWindowBench
--native-document-lifetime checks
both the real routes and populated collection fixtures without opening Photos.
The native File View uses the same window NSToolbar as the photo viewer.
WindowToolbarController switches item sources on entry and return. DirectFolderHost
retains the file source. MissionNavigationBar owns navigation actions, grouped
history, and the flexible breadcrumb and filter item. The tab mount follows the
window content layout guide. Only the compatibility host embeds a separate row.
NativeFolderWindowBench checks item visibility, tab geometry and the path after return.
MissionNavigationBar routes the lower history buttons and sibling menu. Sorting and thumbnail shape use single-selection AppKit
segments. Sizing uses one slider. The native collection grid and status use the same shell as folders.
For local photos FolderGridLayout resolves automatic labels onto square tiles
and below fitted images. NativeFolderPresentation reads BrowserCardState facts, reuses
FileFactsText badges and passes original pixel dimensions to Atlas55. The Metal
pass uses the existing caption texture cache. It never probes a file or measures
the original from its thumbnail. Metadata and filename visibility are independent.
The viewer uses its release toolbar. StripController hides the filmstrip and
suspends its pointer monitors while the browser or overview covers the viewer.

When switching folders Native55 clears the hit map and keeps the previous
drawable during the existing 180 ms share timeout. New demand proceeds while
empty thumbnail results wait for an image or the deadline. A revision check
discards stale receipts. Viewer-to-viewer navigation defers folder restoration
until the browser returns. PDFKit bypasses photo transitions and owns the
current document URL and reading position. See [6.8 measurements](bench/zoom68.md).

NativeFolderPresentation coordinates the Swift listing, preferences and anchor with WindowScene55.
HomeScreenModel supplies FolderGridLayout and NavigationPinch through LoupeCore aliases.
The layout derives both sections in constant space and maps arrows between sections.
GridMetal.GridTransition projects the cells and their hit rectangles together. Native55 owns
scrolling, visible indices, hit testing and keyboard focus. GridRenameEditor owns the
transient AppKit field. BrowserGridBridge maps the viewport to card identities.
The native grid resolves idle name-entry shortcuts through the same window binding map as the viewer window.
An active name search keeps its subsequent characters, and text editors receive their own keys.
BrowserImageStore supplies resident JPEG bytes and texture revisions directly.
One parked Native55 retains the last confirmed Metal frame and caption masks.
Parking another grid releases that frame. GridMetal.GridAtlas batches adjacent quads using the
same texture into an immutable buffer, preserving painter order. Its serial worker accepts one
replaceable waiting request. A clear invalidates older generations. Native55 validates the window
and page again after preparation, then accepts the texture map on presentation.

The header metadata menu persists Always and Hidden as the existing Boolean and Hover as a string.
New profiles use Hover. GridMetadataMode notifies mounted pages. Automatic Square names follow the
pointer and selection in Hover mode. Facts follow only the pointer. Explicit label placement remains
independent. The same menu stores Square Photos on Hover independently in MissionSquareHover.
Native55 cancels a 200 ms dwell on card change and samples SquareHover on its display link.
The presented texture supplies the aspect ratio. Expand paints the card last inside the viewport,
Fit shrinks its media within the original square, and Auto Pan sweeps the crop once.
All three retain the original tile hit map and reserve no layout space. One departing
card can return over 180 ms while the next card shows metadata. Native55 passes the hit point
in grid coordinates to the card menu. Scroll, navigation,
pause and focus loss discard hover. Reduce Motion retains contextual text.
See SquareHoverTests, GridCaptionTests and [scroll and hover measurements](bench/2026-12-20-native-grid.md).

Timed native grid reveals use a GridScrollMotion owned by Native55. The grid
prepares the viewport and one viewport of travel, including placeholder geometry
outside the bounded image-demand window. RenderLoop translates the prepared
quads at the drawable's presentation timestamp. Incomplete coverage limits
travel until another prepared interval arrives. GridScrollDelivery retains one
replaceable main-actor receipt and synchronizes the clip view and projected hit
map to actual presentations. Preparation resumes when half of the extra
viewport is traversed and follows resident image updates. Manual scroll and
input, a layout or listing change, hiding and teardown retire the flight. The
last presented offset is the starting point for new input. With no pending
motion or preparation, both display links idle. Arrow navigation enables the
finite reveal when moving a selected card into view. Reduce Motion keeps
immediate reveals. Sideways folder transitions also sample their translation,
fade and decoration phase on the render clock using the same prepared quads.
GridSlideDelivery keeps only the latest pending presentation for the active
transition. Before hit testing, manual input consumes that presentation
and retires the transition so later callbacks cannot replace its hit map.
The variable per-card layout, carousel and chapter projections retain their
existing host-driven geometry path. The GPU and CPU reference projection tests
live under HomeScreenKit's GridMetalTests.

General → Home exposes `tab-captions` and `zen-mode`. Zen temporarily suppresses grid text,
tab strip and overview captions, and recent cover labels. Tab and grid preferences stay intact.
LoupeTabHost passes folder paths to MissionTabStrip for distinguishing identical folder names without disk access.
MissionTabStrip.showsCaptions controls the label layers and their veil, preserving accessible names.
The app continues to own settings, tab identity, media demand and viewer handoff.

ZoomTransit retains the browser card ID separately from the normalized playlist URL.
Return validates that exact card, generation, display scale and window geometry.
After a photo step, NativeFolderPresentation resolves the current BrowserTab identity
and Native55 keeps a fully visible card in place or centers the destination row.
ZoomTransit can consume that viewport's prepared frame before normal submission.
A single pending return waits at most 180 ms for its texture. A missing texture
falls back to normal grid presentation. Reduce Motion still reveals the target.
Only a confirmed return frame installs the new hit map. Scroll, leaving the listing,
hiding the window or replacing the logical tab cancels outstanding work.

GridFlight interpolates from the last presented progress. Return, an outward
pinch or a double-click during the reverse flight can resume the retained viewer
without reopening its file. A manual zoom or pan changes the live transform and
finishes the remaining grid fade within the minimum reversal interval. The render
thread rejects older progress receipts and the main actor rejects stale completions.
See GridFlightTests and [continuous navigation measurements](bench/2026-12-20-continuous-navigation.md).
Opening58 maps one source rectangle and crop to the current ViewTransform.
RenderLoop composites a resident viewer image under the fading thumbnail
using the same geometry, converting to the grid color space during overlap.
PreparedGrid60 independently fades surrounding cards into the viewer background.
For the reverse flight, renderer ownership stays on the render thread. RenderLoop
invalidates the Metal display link before acquiring drawables directly on a
view display link. It restores the normal driver on completion and cancellation,
and invalidates both drivers on shutdown. The main thread never waits for a drawable.
During movement RenderLoop uses bilinear sampling for the live page and restores the
viewer filters at rest. A dropped final presentation can retry up to three times,
only while the render loop still owns that transition. See [6.7 measurements](bench/zoom67.md).

Exercise FolderGridLayoutTests, FolderChromeTests and GridCaptionTests. On an active Mac
display run the lab bundle with --native-folder-bench and LOUPE_TRACE59=1 for timing.
The fixture checks native navigation before any document load, window activation,
Start categories, tab overview, PDFKit, and a round trip through native Places.
Set LOUPE_BENCH_PDF to a local or mounted PDF for an additional reader check.
Use a disposable configuration directory. See [6.9 measurements](bench/zoom69.md).

### Pointing controls

The process-specific pointing port routes discrete commands to the active viewer.
MouseService owns physical input assignments. The shared MouseClient translates
logical buttons, native wheel metadata and haptic patterns without a hardware
driver dependency in Loupe. Contract 1.4 supplies the calibration snapshot for
the active application's profile over the existing XPC connection.
CameraMotionInput uses MouseClient's direct motion capture and maps its scaled
travel to the existing montage or sequence clock, with one pending 8 ms batch
at most. Escape, disconnect, sheet, focus loss and photo changes end capture.

Native wheel metadata preserves the original event for AppKit scrolling surfaces.
After bound mouse gestures, ViewerView treats a tagged native ring report as
one zoom increment. PDFPointer and time scrubbing retain DiscreteWheelInput
grouping using the configured step size. Legacy
markers retain the established two-report step; a current profile can specify
one or more reports. File View and the directory sidebar receive native scroll
deltas and acceleration.


### Trackball photo input

MouseService supplies the unique motion source in PointingProfile independently
of calibration. A missing source disables automatic capture. The existing upper
right motion binding sends `toggleScrub` with that source. Loupe accepts it as
`togglePan` and reserves `toggleTimeScrub` for explicit cinematic scrubbing.
The optional `trackball-pan-auto` setting captures the ball on photo or video open.
Selecting an already displayed Director lead moves the playlist anchor without rearming capture.
Automatic capture skips the revealed toolbar so the pointer can leave the controls.
Successful automatic photo capture temporarily suppresses viewer tabs, the windowed
toolbar, info, filmstrip and all three slot edges. In full screen the native toolbar
stays installed in auto-hide mode to avoid interrupting its reveal animation. Image Status and its `I`
command follow the user's toolbar pin and status preferences throughout capture,
suspension and release. ViewerWindowController
restores the current settings on release or suspension. Slot pins and toolbar
preferences stay intact. Manual capture and video scrubbing keep their controls.
Navigation follows the playlist even when a video has no photo cache entry.
On video, pointing commands `cinema` and `playCamera` use the same playback
toggle as Space. During capture the ring always browses the queue on video.
Horizontal ball motion uses FrameScrub's 240 input units per second at 1×,
scaled by the MouseService calibration and `trackball-video-speed`. The
nominal frame rate defaults to 30 until metadata arrives. Fractional motion
stays local. The provider accepts one frame request at a time and combines
travel while busy. A first step opens the poster paused at the requested frame.
Pan and zoom resume on the next photo. The key
viewer suspends capture while covered or inactive. Escape, a second press,
disconnect and motion from another mouse return control to the pointer.

ViewerView sums both Game Controller axes in physical pixels until the next
display frame. Positive Y is converted to the viewer's downward axis. A single
display link runs while travel or zoom remains. The ring uses the opposite sign for browsing and zoom. It steps through photos on the
mouse wheel transition path. The right roller zooms the panel under the pointer
or the entire canvas during capture. Setting `trackball-ring-zoom=yes` swaps
these roles in both modes.
During capture a multi-panel MontageFrame carries one viewport transform.
TileRenderer selects levels at the projected scale. The Metal fragment maps
drawable positions back into canvas coordinates before sampling seams, masks
and photos. Pointer hit testing uses the same inverse transform. Single cells
retain their individual framing. Each new composition starts at fit.

The Mouse & Trackpad page sets `trackball-pan-speed` (0.6 physical pixels per
count) and `trackball-zoom-speed` (3.6 doublings per 52 reports).

MouseService counts reports using Pulses per step for each control in the app profile.
The legacy `trackball-roller-step` key is read for compatibility and has no effect.
The ring retains every native report for zoom. Only complete steps browse the queue.
A reversal, a one-second gap or a stride change discards incomplete travel.
Single-photo ring steps update the playlist directly,
without waiting for the previous render or queueing work for later frames.
Capture stays active during loading, with pan suspended until the image matches.

Ring transitions use the keyboard timing budget, including optical flow.
For adjacent step intervals within a factor of 1.5, use the mean and compensate
for half the last gap's deviation. Larger speed changes follow the new rate
immediately. This only changes transition duration. The actual timestamps
still drive burst detection. Run `--photo-transition-bench --ring-cadence`
with three local photos to compare arrow keys,
regular ring reports and alternating 295/385 ms gaps. The first and midpoint
times are relative to 340 ms slots. A midpoint of -1 means the next step
interrupted the effect before its halfway frame.

TrackballZoom feeds signed report travel to ThumbZoom before interpolating
the presentation in log scale. Each report uses 1/52 of the configured trackball
zoom speed, based on the full-turn measurements in MouseService docs/tb900.md.
A Fixed stop absorbs same-direction input for 150 ms from capture, including
the ease to the exact mark. Reversals release immediately. Adaptive follows
`thumb-zoom-stops` for pass-through feedback or travel-based release. The 75 ms ease is a presentation choice. Reduce Motion applies the target
immediately. TrackballTests covers reversal, exact endpoints, adaptive stops
and fractional linked pan. Ordinary wheels and right drags retain their input
paths.


Run the debug viewer with `--photo-transition-bench --wheel-transitions`
and three local JPEG fixtures. Add `--raw-flow` to check Optical Flow Raw.
The bench requires a foreground window and counts presented intermediate
frames in both directions in Single, Window and Story.


### Folder previews and grid state

MissionTabSessions stores GridTabAppearance per logical tab. ViewerWindowController captures
and restores it on DirectFolderHost because logical tabs reuse the same host. FolderChrome67
changes mode, density and minimal details. Native55 owns transient pointer position.
NativeFolderPresentation uses FolderArtwork's matching in-memory samples for cover, poster,
sheet and strip cells. GridMetal composites the selected samples in one bounded upload per cover variant.
CoverCards retains up to four samples with the mosaic and charges both against its LRU byte
limit. FolderBrowserSource republishes cached samples on return. The visible demand window holds
references until a card leaves. Pointer motion never starts folder enumeration or thumbnail decoding.


DirectFolderHost supplies HomeGridTools to MissionNavigationBar. FolderChrome67 mounts
the shared glass control groups below the tabs, alongside sibling navigation and favorites.
NativeFolderWindowBench exercises the actual preview buttons in the mounted glass group.
The window keeps global actions and breadcrumbs. FolderBrowserSource provides the
visible pending cover count for the status bar. Native55 records a demand only after
the bridge accepts it and measures readiness against the requested variant.
Fit and Square apply to both folder and photo slots. Native55 forwards the shape to
NativeFolderPresentation, which lays out source images in unit coordinates. Fit strips
distribute width by aspect. GridMetal fits or clips each sample in its destination within the cover.
The folder bench can exercise both controls with mixed photo aspects using LOUPE_GRID_SHOT.
