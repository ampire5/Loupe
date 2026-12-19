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
| LoupeSettings | SettingsKit integration and application settings pages | `Sources/LoupeSettings` |
| LoupeBench | Executable measurements of core/render/UI paths | `Sources/LoupeBench/main.swift` |

The executable assembles the targets. Core does not depend on the executable or render target; it uses loader
abstractions. System modules CTurboJPEG and CJXL expose native decoders; CHeif is also used by the bench.

## Ownership and lifetime

- `AppDelegate` owns the process-wide image cache, thumbnail store, database and position/recent/session stores.
  It creates windows through `WindowRegistry`; windows do not create independent copies of these caches.
- `WindowRegistry` retains viewer controllers, tracks native tab selection and visibility, and selects the cache's
  active session. A native tab is a separate window/controller/session.
- `ViewerWindowController` owns the AppKit view hierarchy, source adapters, panel presentation and one
  `ViewerSession`. `ViewerView` handles input/visual motion; `RenderLoop` owns the render thread.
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
- `WindowToolbarController` retains the native toolbar and applies the native bottom tab accessory's fullscreen
  minimum height. Switching sources preserves common native spacers and items shared by identity in the same order.
  `ViewerToolbarController` reflects the session's zoom state in the native controls. Switching between Manual and
  SmartZoom replaces only the preset group in the active toolbar. When File View is active, the viewer's next
  toolbar layout picks up the current group on return. The zoom percentage opens the full controls in narrow windows.
  `ViewerWindowController` reconciles `fullscreen-tabs`, the temporary B override and stats layout
  on native tab layout, selection and settings changes. In the viewer, the default auto mode hides tabs and toolbar
  together. The shown mode keeps the whole header stable, and File View keeps its toolbar pinned.
  `ViewerToolbarVisibility` derives the windowed reveal, fullscreen and status decisions from the current intent.
  The controller applies native auto-hide before the final visibility command and leaves unselected tabs alone.
  Fullscreen entry installs AppKit's edge tracking before the active surface applies pinning to the native host.
  Returning from File View reapplies the viewer's windowed reveal policy as soon as the viewer toolbar is restored.
  Layout requests coalesce into one deferred main-queue update, skipped after close or
  fullscreen exit, to avoid mutating AppKit chrome during layout. This adds no polling or recurring timers.
  When AppKit copies the outgoing tab's split divider position, File View treats sidebar collapse callbacks
  from an inactive tab as temporary. The incoming File View restores the saved sidebar visibility on activation.
  An incoming photo viewer collapses its parked sidebar again if the copied position opened it.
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
   The web pilot uses PilotStartPage. Zoom Lab 6.9 uses NativeStart69 in the retained window shell.
   Both cancel cover work when hidden and resume on return. `MissionTabStrip` observes the native tab group and reuses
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
   Read-only volumes and permission errors remain ordinary failures in single and batch removal.
   Trash failures on volumes without a Trash share one permanent-delete confirmation. Changed folders
   refresh through the current listing stream, or through a single reload for recursive views.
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
   `WindowRegistry.browseInNewTab` and start the new native tab in Home's browser. The original
   tab retains its listing, selection and viewport. `HomeBrowserView.showsFolderSectionControls`
   enables the sticky folder heading in mixed listings. The kit keeps the collapsed selection for
   restoration and excludes it from editing commands. See `NewTabRoutingTests` and the kit's
   `MixedFolderWindowTests`.
   Sidebar search uses the loaded tree under visible rows. Only an explicit Shift-/ search calls
   `IndexedFolderSearch`, using EverythingSearchUI's saved connection and EverythingCore's folder query.
   One result page is mapped against the current mount table via `ThumbnailStore.mountedShares()`.
   No result probes or mounts a share. The kit owns task cancellation and commits a folder only on open.
   See `IndexedFolderTests` and the kit's `SidebarFolderSearchTests`.
4. Viewer info selection → `ViewerMetadataLoader` → stat → thumbnail catalog metadata or `PhotoMetadataCache` →
   panel refresh. Size can publish before metadata. A replaced/stopped request cannot publish, even after returning
   to the same URL.
5. Session/position changes → app-owned stores → `StateDatabase`. The primary app opens the database and promotes
   the previous run on a worker before handing the stores to AppKit. AppKit captures window snapshots on the main
   actor. The session store runs listings, restoration reads and explicit mutations on its serial queue.
   A restored fullscreen window enters fullscreen through its selected native tab. Sessions store pinned tab
   indexes in native tab order alongside the selected tab. Pins keep Home windows in Last Session, and removing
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
The viewer loading indicator stops animating while Home covers it or the window is hidden. Reduce Motion
keeps its loading mark static.
Neural Upscale inference is an opt-in viewer mode. `FolderSettings` stores recursive model overrides separately from loupe.conf values. `ViewerUpscale` resolves the nearest folder rule against the installed catalog for the viewer and batch inputs. `ViewerUpscale` submits the settled current photo first.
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
SmartZoom target stepping uses Option-N/Option-Shift-N. Menu checkmarks follow the active folder.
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
For playback, WindowRegistry reports native tab visibility and activity. Navigation, leaving the viewer,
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

Web Images also uses a retained Home page. Settings hold a SearXNG address and a destination folder. Loupe
remembers the last query and each server’s engine selection in preferences. `SearXNGClient` discovers image
engines and fetches results with optional original pixel dimensions. `WebImageSearch` appends unique originals
in server order and owns cancellation and page retry. The saved minimum resolution applies to each submitted
sequence using only the dimensions supplied by SearXNG. An unfiltered page determines whether pagination can
continue. Editing the query preserves the submitted sequence and scroll position until submission. Changing the engine selection discards the sequence. Changing the resolution starts a
new sequence for the submitted query. An open viewer keeps its original query, filter and order. Back and
double-clicking an image reuse the Home page and its scroll position. Thumbnail size and captions are saved
display options.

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
the same visit. WindowRegistry supplies native tab visibility. Hidden content, uncommitted scrub
previews and Web Images do not advance history.

File View and coverage use the same chunked utility reads. A partial read can supply known dates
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

## Navigation release candidate

`scripts/make-app.sh --navigation-rc` enables the logical workspace and Metal grid
under the ordinary Loupe identity, with its file types, URL scheme and regular cache.
The separate experimental build keeps its own workspace. The candidate uses the
existing release database. At launch, `MissionWorkspace` reads its own windows.json
and falls back to converting the previous native session when no logical snapshot is
available. It applies the restore preference, preserving selected identity when
grouping pinned tabs. See `MissionTabImportTests` and `MissionWorkspaceStartupTests`.

The registry leaves the native last-session record intact for rollback. Other state,
including file positions, is still shared. Conversion keeps the visible destination.
It cannot reconstruct native window geometry, a parked viewer beneath Home, gallery
playback or per-window aspect zoom memories. Named sessions remain in the database.

## Photo transitions

`ViewerView` classifies keyboard, mouse and trackpad steps using one cadence.
Only a successful file change commits the timing sample. The first step plays immediately.
Intervals below 160 ms suppress motion until a gap of 240 ms, without queuing input.
For repeated deliberate steps, the effect uses at most 60% of the last interval
so the next photo has time to present a still frame. A pause restores the configured
duration. Verify with `--photo-transition-bench --configured-step --cadence-check`.
Slideshow steps are independent. See `PhotoTransitionPolicyTests`.
A pending photo blend or slide retains its source instead of inserting a thumbnail placeholder.
Test first visits with `--photo-transition-bench --cold-pair` and two matching inputs first.
`ViewerSession` owns one generation from input to the first renderable replacement. A newer intent or scrub
retires the prior effect immediately. Renderer handoff occurs once with the replaced photo and the new
snapshot. `RenderLoop` uses one bounded GPU copy of an earlier positively presented photo in compatible
output geometry and color. A static generation keeps its capture during presentation retries.
An identical redraw can confirm visibility if the original blit succeeded but its drawable
was skipped. Receipts never cross a generation, owner, or output change.
If a replacement arrives before the outgoing presentation callback, the render thread can
defer up to two display ticks without blocking. The single BGRA8 surface is capped at 81 MiB
for a 6144 × 3456 backing store. Use `--photo-transition-bench --configured-step` with
an isolated configuration and Cinematic Motion off for manual steps. Add `--wheel-step`
for a discrete notch. Dissolve accepts a matching unnamed profile when the
uploaded image already uses the sRGB transfer curve. The layer composites the next photo in linear light for Dissolve, or moves
both photo frames for Short Slide. The current photo can register a presentation once its pixels appear.
Morph, Dreamy and CrossWarp use the MIT-licensed MTTransitions fragments in
`LoupeRender/PhotoPort.swift` (see `third_party/MTTransitions`). Selected pipelines compile
off the render path. During these three effects only, the renderer draws the new page directly
into one private surface of the same bounded size as the saved frame. The composite samples
both surfaces into the drawable. Cancel, completion and memory pressure release the pair
after GPU work retires. Missing pipeline, incompatible output or allocation failure cut
directly to the new picture. No image analysis, flow maps or new decode work.
See `PhotoPortTests` for endpoint, alpha and midpoint pixel checks.
The saved style and duration are in Interface. Duration accepts 0–1500 ms and defaults to 300 ms. Off and Reduce Motion keep the direct rendering path.
See `PhotoTransitionPolicyTests`, `PhotoTransitionCompositeTests`, `--photo-transition-bench` and
`--file-view-history-bench --during-photo-transition`.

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
Slideshow routes retain the shorter subject window. See `CinematicArrivalTests`.

`CinematicPath` interpolates the center and scale within the selected profile and movement limits. It visits up to four distinct subject groups, preferring pan at an already enlarged scale, and returns once to the first stop on a multi-stop route. Slideshow routes retain the two-stop limit.
`ViewerView` gives the camera temporary ownership of the visible transform, keeps the tab's framing
memory separate and relinquishes ownership before processing a manual gesture. Hidden and superseded
visits cancel their route. The camera settles on a static view when motion is disabled by accessibility.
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

## WebKit folder pilot

`ViewerWindowController.syncWebFilePilot` lazily creates a `WebFilePilot` per opted-in Start, folder, Recent, Favorites, Places or Sessions tab.
`WindowRegistry` still owns the tab group. A native navigation row can change tabs or switch
back to AppKit independently of a page reply. Each local page gets a separate nonpersistent
data store. Pages can share OS resources. No process affinity is required. The optional HomeScreenWeb product owns BrowserDocument, BrowserPage, BrowserImageStore and
BrowserGridBridge. The Loupe adapter provides the trusted PilotStartPage fragment, photo
labels, app commands, sort preferences, search providers and recovery policy.
WebFilePilot accepts a WebFileWindowHost. The HomeView adapter in WebFileWindowHost.swift
attaches the overlay, forwards window events, routes native menus and commands,
and detaches the callbacks on teardown. The adapter still uses HomeBrowserView for native
presentation, navigation effects, rename and the fallback. No native browser is required
by HomeScreenWeb or by the standalone clip source test.

FolderBrowserSource, PhotosBrowserSource and CollectionSource deliver through BrowserSourceTarget.
LoupeHomeSource propagates that weak target to all three providers. Photos forwards
album navigation and last-opened identity to the target. It stops picture requests and
library observation on pause. On return the direct host supplies the selection in the
new listing request, avoiding a second automatic reload. See PhotosBrowserTests.
HomeBrowserView implements the normal command and card callbacks. BrowserTabSourceTarget
writes facts, review state, summaries and last-viewed dates into the logical tab. Its host
retains the target and supplies callbacks for visible images, invalidation and navigation.
With LOUPE_WEB_FILE_PILOT=1 and LOUPE_DIRECT_FOLDERS=1 at packaging time,
ViewerWindowController installs DirectFolderHost in the ordinary window. Start, Places,
Favorites, folders, Photos, Recent and Sessions share BrowserTab and LoupeHomeSource without
constructing HomeBrowserView. MissionNavigationBar reads history, crumbs and filter
from the host. A breadcrumb chevron requests only its parent from FolderBrowserSource.
Places retain their source order. Folder entries use the parent's sort off the main actor.
Navigation, parking, hiding and teardown invalidate the menu and cancel its request.
WebFilePilot reports sidebar visibility changes to the header through
onSidebarVisibility, including changes initiated by the web page. DirectFolderHost
and the compatibility host disable the name filter on Start. MissionSidebarAdapter supplies roots and favorites. NativeFileBrowserCommands
validates the live provider and menu selection before dispatch. The window owns the
viewer, plugins and comparison. BrowserInspectorController consumes the selected entry.
Temporary occlusion parks demand. Opening a photo hides the grid and preserves the tab.
A direct folder handoff snapshots history, primary and range selection, anchor,
name and kind filter, recursion and the focused name field selection before retiring
the old tab. HomeBrowserView.resumeFolder applies the listing state before the
native listing can publish. A visible handoff takes priority over a photo underneath
the browser. A different destination drops the snapshot. SessionSnapshot.Browser
stores optional filter, recursion and BrowserSelection.Bookmark alongside the
original primary ID, anchor and grid style. Older sessions decode without these fields.
The direct header and View menu use the same progress panel. DirectFolderHost
forwards FolderBrowserSource progress and validates the location before dispatching
pause, preparation and cancellation. See DirectFolderProgressTests.
ViewerWindowController resolves BrowserGridAppearance through TabGridStyle,
folder settings and global grid names. Metadata visibility uses local preferences.
BrowserDocument.routeNavigation handles focus recovery from window controls.
The host still checks the active surface, phase and location before forwarding input.
DirectToolPage hosts Everything, Web Images and Library in retained native views.
It parks the responder and hides unused pages from accessibility while WebKit suspends
its grid and thumbnail demand. Each tool lays out inside the available bounds so its
intrinsic size cannot drive the window size. The navigation bar keeps Back, Forward,
Start and Open while hiding grid commands. The controller handles service callbacks.
See DirectToolPageTests. On explicit handoff to native browsing or an unsupported
destination, the controller closes the direct
tab, removes its observers and creates a fresh browser model for the legacy host.
That window stays on the adapter afterward. Exercise DirectFolderBench via
LOUPE_DIRECT_PROBE=1 and the isolated WebFileBench fixture.

### Logical window pilot

The opt-in LoupeLogicalTabs bundle flag selects MissionWorkspace. The packaging switch
LOUPE_LOGICAL_TABS=1 enables its direct browser and web dependencies together.
Other launches retain native routing. The pilot uses its own state database, thumbnail
cache and logical windows file. Settings shared by the app still use the ordinary config.

WindowRegistry owns window transfers and the overview. MissionTabSessions allocates IDs
per window. ViewerWindowController captures the outgoing filter, selection, anchor, grid
style, history and viewer state before rebinding DirectFolderHost. WebFilePilot invalidates
the previous page identity even for two tabs in the same location. The browser listing
gate drops late responses. Inactive tabs own value snapshots and optional small previews.
ViewerSession.openLogicalTab explicitly restores the view even for identical file URLs.
The native renderer stays in its window. Moving a tab gives the receiving window a new
local ID and transfers the snapshot before releasing the sender.

ViewerCommandPanel borrows the grid WKWebView and mounts the command row in a shadow root.
BrowserDocument owns navigation and process recovery. The grid returns to its mount on
exit. MissionToolbarStyle is an app preference. Its notification updates the native bar,
grid and viewer row. DirectFolderHost forwards Finder drops to the same cancellable
controller path as HomeView. Dedicated plugin pages and legacy fallback are separate.

AppDelegate restores only the active session of each window at launch and warms other
covers from the catalog, serially. MissionTabSessionStore coalesces pending writes and
atomically replaces windows.json off the main thread. Quit drains the writer. Folder
history stacks survive an in-process move. Relaunch restores the current location only.
The HomeView adapter and native viewer controls remain required for unsupported routes,
failure recovery and command state. Do not infer parity from the one-view grid benchmark.

ViewerWindow uses MissionTitleAction to route unmodified single presses on empty
navigation, folder header and tab strip backgrounds to AppKit window dragging.
Double-clicks on those same backgrounds zoom the window.
Native controls, resize edges and the system title bar keep their input. The file header
validates its current generation and the viewer validates the active command panel before
forwarding zoomWindow. ViewerCommandPanel sizes More from the measured tray and closes
it on loss of window focus. See MissionTitleTests and ViewerCommandPanelTests.
Inside More, vertical arrows on buttons follow the rendered rows. Up from the
first row returns to More. Range inputs retain their native arrow handling.
See ViewerCommandLayoutTests for both toolbar styles.

Logical window menu commands route through WindowRegistry and the active
MissionTabSessions. Ctrl-Tab and its reverse leave editors with marked text,
modal sheets and the overview alone. Reopen Closed Tab retains a per-window
stack bounded by ClosedTabs.limit. A reopened tab gets a new ID and returns to
its earlier index within the unpinned group. A transfer moves the existing state
into the receiving pin group without recording a close. A pinned tab cannot
be closed with Close Tab. Close Window is independent.

The Open sheet accepts files and folders in logical windows and checks the
window and originating tab before routing a result. Copy Path and Show in Finder
use fileMenuURLs from the visible selection, PDF or current photo. An empty grid
selection never borrows a URL from the viewer underneath. MissionRelaunchBench
exercises the menu routes, filter editor and return to the grid before relaunch.

Exercise MissionBench with LOUPE_STRESS=mission, the existing --web-file-bench fixture
and --mission-qa for the extended UI and move assertions. MissionNetworkBench takes an
optional mounted LOUPE_COMPARE_SHARE. Measure cached images and completed listings
separately. MissionRelaunchBench uses a separate debug bundle and an isolated workspace.

The debug WebFolderProbe attaches the same WebFilePilot and FolderBrowserSource directly to
an NSWindow. It supplies test navigation and image demand without native browser construction.
It deliberately omits menus, file mutations and the viewer. Run LOUPE_INDEPENDENT_PROBE=1
with the isolated WebFileBench fixture. See BrowserTabSourceTargetTests.

WebFilePilot defers anchor restoration until a listing can resolve the saved ID. During a
refresh only a plain pointer selection may cross one generation when the displayed location,
index and stable identity agree. Opening, modified selection and file operations retain their
normal generation checks. BrowserGridBridge validates Favorites reorder against the current
sidebar revision and both root tokens before HomeView calls the native persistence handler.
Pinch and Command-wheel use the same size commit as the grid slider.
The initial local document is the only permitted navigation. A reload rotates the script
handler and stale callbacks cannot publish into the replacement document. Its script works with listing indices, not file URLs.

Each viewer controller retains a HomeScreenModel `BrowserTab` shared by HomeView and WebFilePilot.
It owns BrowserCollection, SidebarNavigation, the viewport anchor, BrowserListingLoader and
BrowserImageDemand. HomeSource conforms to BrowserListingSource. The loader chooses direct
or recursive streams and rejects superseded responses. BrowserTab+Listing handles cached
verification, late partials, failures and the transition to complete. BrowserTab.cards
holds facts, summary, review and availability state. BrowserGridBridge.card projects
these values with the current resident image URL. HomeBrowserView applies listing events
and routes media demand to the native source. WebKit reports bounded visible and preload IDs
to the tab. The browser suppresses native cards during external presentation.
The controller maps visibility and overview to visible, parked or hidden. Parking drops demand
while allowing reuse of the bounded JPEG window. Opening the viewer releases that window.
Closing the tab cancels the subscription and pending sidebar reads before detaching WebKit.
The compatibility adapter can change renderers in place. Direct handoff replaces the tab model. BrowserGridBridge validates listing generations, sequence numbers and resident identities
before forwarding image demand. It projects sidebar ranges and resolves typed card actions.
WebFilePilot supplies the current focus state and routes actions to native commands.
The mission header resolves the visible content responder on filter dismissal. The page reports
folder disclosure with its place and generation. BrowserCollection applies the same visible offset to
selection, contextual actions and native bulk commands, then echoes disclosure on listing refresh.
HomeScreenWeb BrowserGridPatches coalesces resident slot updates. WebFilePilot supplies the payload
and completes each send. Clearing the window retires scheduled work and late acknowledgments.
HomeScreenModel TabOverviewNavigation owns filtering, focus, grid steps and pinned ordering.
TabOverviewController caches the live IDs and search text and still owns AppKit window operations. The sidebar model
resolves actions into destinations. BrowserGridBridge.sidebarAction checks the visible revision and resolves ordinary rows
or search results through the same command path. HomeView.routeSidebar dispatches destinations.
BrowserTab.navigate prepares history and parent transitions. The host still resolves volume
roots, loads the destination, routes new tabs and builds menus. `BrowserPage` keeps a visible DOM range and requests
a small directional margin via the reply handler. A newer listing supersedes the generation.
Unchanged visible revisions can survive catalog verification. Sidebar replies use a separate
revision. The sidebar range carries the ancestors of its first visible row from HomeScreenKit's
indexed parent links. Choosing an ancestor scrolls and focuses the tree. A single click on a folder name
opens it. The disclosure only expands or collapses a branch. Grid cards select on a single
click and open on a double-click. Local search uses the loaded tree, global search uses the configured
Everything host. Each page keeps separate local and global folder orders.
HomeScreenModel SidebarSearch owns per-tab debouncing, result limits and cancellation. Parking
preserves completed results and resumes an interrupted query on return. Loupe adapts indexed
sort fields to its provider. Local ranking, name and path comparison happen before the bounded result cutoff.
Everything receives the requested name, path or modified-date order in its first request.
The page waits for the matching search ID before accepting rows after a sort change.

In the compatibility pilot, Start and folder presentation share the same local document and sidebar. The native Start view
keeps the existing browser route and suspends its controls, accessibility and image requests.
PilotStartPage builds each category on its first visit. WebFilePilot validates the Start revision
and indices before forwarding actions to navigateFromStart or recentChosen. It rechecks recent
identity before opening. A separate Start revision lets root changes refresh Files and Favorites
without replacing recent cards. The JPEG store is shared between these mutually exclusive surfaces.
Switching destinations cancels cover preparation and retires the previous image slots.

Recent, Favorites and Sessions opt in via pilotSourceIDs. Places has its own opt-in.
The host enables these on attach and restores native presentation on detach.
BrowserCollection owns the ordered entries and date groups. HomeBrowserView supplies supported sort keys and menu actions.
WebFilePilot validates BrowserLocation and the generation, then forwards the bounded viewport
through LoupeHomeSource to CollectionSource for Recent and Sessions or FolderBrowserSource
for Favorites and Places. Arrow movement checks unavailable offscreen candidates through
BrowserGridBridge.keyboardDestination. Type-ahead rejects hits after a change of focus,
selection, fold, listing generation or tab lifetime.
Only directories request disk space. Switching sources invalidates the previous range.
The WebKit grid commits the photo target through browser-card-size. Linked folder posters share the photo geometry, including square mode.
The direct and compatibility hosts resolve folder-cards through FolderBrowserSource.
The existing View menu changes the inherited folder setting. BrowserGridAppearance
sends folderStyle on reset and appearance changes without reopening the collection.
Horizontal cards and list rows scale their covers separately from photo geometry.
See BrowserFolderLayoutTests, DirectFolderBench and the
[comparative benchmark](bench/2026-12-17-browser-comparison.md). The Start width, independent
folder width and link state are app preferences. TabOverviewController owns its own width preference.

WindowRegistry.stageBrowserTab inserts a pilot tab into the existing group before building the
strip. It reveals the tab after the first Start or grid layout message, with a bounded fallback.
The previous selection is checked again to avoid taking focus after a different tab was chosen.
A short handoff guard bridges AppKit's delayed occlusion notification. See the Pilot 5 trace
in the WebKit bench document for the timing data and remaining presentation checks.

The browser handles enclosing-folder and open-selection commands from both native and WebKit input.
WebKit reports whether its grid owns DOM focus. MainMenu redirects clipboard and Select All
actions only while the key viewer has a focused local grid. Before a file command commits,
WebFilePilot verifies DOM focus again and checks the activation epoch, listing generation
and BrowserCollection selection revision.
F2 and the card menu share HomeBrowserView.beginRename. For pilot folders it sends the
editable name and selection length to the page. WebFilePilot binds the editor token to a
single native selection and generation. Only a proposed name crosses back. The kit calls
the existing source rename and reconciles the listing. Changing the selection rejects
a stale commit. Closing the page or changing generations dismisses the editor.
ViewerWindowController.fileViewKey routing reaches WebFilePilot.routeNavigation when
window chrome has focus. The key window hands arrows to pilot.navigateGrid
with a place token. Command-Up and Command-Down reach the host directly.
WebKit handles its own focused controls, sidebar, text fields and grid.
DirectFolderBench replays these routes with an injected key-window state
only when the desktop cannot activate the debug probe.
Arrow navigation uses the rendered row geometry. Home and End may leave the resident
window, so keyboard destinations are checked against the current native listing and
place token. Type selection searches a cancellable snapshot off the main actor. It
does not send the collection to the page.
A place token survives listing refreshes within the folder. Card actions still require the listing
generation. The native tab strip and the document route overview to the same window registry.
Parked pages discard scheduled grid and tree work. When an active page has suspended animation frames,
incoming events coalesce via a microtask. The footer reads selection and JPEG window counters in the
existing replies plus a cached mount snapshot on folder changes. ThumbnailStore.cachedVolumeSpace
uses MNT_NOWAIT off the main actor. Stale capacity replies are ignored.

For streamed folder listings, FolderBrowserSource builds the entry lookup, file positions and stamps
on the concurrent executor before publishing. It rechecks cancellation and the listing token after
the await. Provisional catalog listings also prepare their index before admission and
never supply verified stamps. The two most recent complete snapshots retain their indexes
alongside the listing. Older in-memory restores still construct positions on demand.
See the [migration audit](browser-migration-pilot36.md) and [measurements](bench/2026-12-17-browser-pilot36.md).
See [Pilot 30 measurements](bench/2026-12-17-browser-optimization.md).

`FolderBrowserSource` submits the viewport to the existing store and cover queue. In a pilot
tab `ViewerSession` limits filmstrip generation to the visible request too. `ThumbnailStore.encodedCell`
checks revision before returning stored JPEG bytes. `BrowserImageStore` encodes mosaics and
image-only fallbacks on a serial utility task. It drops obsolete slots and batches notifications.
The scheme handler only serves resident bytes under opaque addresses with no-store.
On tab or window occlusion and during overview, native requests pause and WebKit keeps its DOM.
Parked windows together share one additional image window's slot and compressed-byte limits.
When parking a new window, WebFilePilot defers trimming the preceding parked page
one main queue turn so a just-resumed page can opt out. Only still-paused sources
release their decoded mosaics and older snapshot indexes. Their listings, current
index and cover IDs survive. The next visible request can ask for evicted covers again.
See [the fullscreen and inactive-tab measurements](bench/pilot37.md).
On return, listing revisions determine reuse. Eviction, opening the viewer, or leaving the folder
releases this window. Closing unregisters the bridge. The first content-process
termination reloads and restores the anchor. A repeated failure returns to native browsing.

See the kit’s `BrowserGridBridgeTests` and `BrowserImageStoreTests`, `HomeBrowserPilotTests`, `WebFileBench` and the
[measurement protocol and remaining checks](bench/2026-12-13-web-file-view.md).

### Debug tab experiment

WebFileBench routes classic, single, pool and state replays to LabTwenty. LabDeck
keeps 20 logical folder sessions separately from one or three DirectFolderHost
instances inside one viewer. LabTabPool owns LRU assignment only. A slot transition
parks its old tab before rebinding. The new session supplies its selection,
filter and viewport. The isolated lab uses a separate bundle ID and disposable
fixture. Release keeps the window registry and the native tab group.
See [the experiment and its limitations](bench/pilot40.md).

### Live UI development

Build a separate debug app with `scripts/make-app.sh --live-ui`. It has its own bundle ID
and does not register document or URL handlers. It uses the real host and filesystem.
Open `build/Loupe Live UI.app` and edit the trusted checkout used to build it.
The grid and sidebar live in HomeScreenKit's `Sources/HomeScreenWeb/WebUI/grid.{html,css,js}`.
The Start fragment lives in Loupe's `Sources/Loupe/WebUI/start.{html,css,js}`.
The kit must be a writable development checkout for grid edits. A moved checkout needs a rebuild.
The debugger can also opt in with `LOUPE_LIVE_UI=1` when running the WebKit pilot.

In Debug, WebFilePilot shares a BrowserLiveUI session, suspends updates for parked tabs,
and restores the folder anchor from the browser model after a document reload. Unsaved
inline edits and other document-local state can reset on HTML or JS changes. CSS updates
leave the page in place. Swift changes still require a rebuild. No local HTTP server is used.
The Release app uses SwiftPM embedded resources. Its binary excludes the watcher and switches.

## Tab overview

AppKit owns window groups and Spaces. Each controller owns a MissionWindowTabs
coordinator and at most one interactive HomeScreenKit MissionTabStrip.
MissionWindowTabs retains one LoupeTabHost adapter with weak controller and
registry references. It supplies the group's tab previews, uses the registry
as the drag domain and routes commands back through its live tab checks.
Browser hosts reserve a
MissionTabMount below their 48 pt MissionNavigationBar. The grouped viewer mounts that same strip above the
pilot command row in both window modes when available. Native fallback uses
a retained bottom titlebar accessory. A single viewer hides the strip.

ViewerWindowController owns one lazy ViewerCommandPanel per pilot window with a
photo. Its WKWebView loads embedded WebUI/viewer.html. The view sends command IDs,
slider values and popover anchors to its owner. ViewerToolbarController dispatches
through the existing Actions, status popovers and native menus. The session, folder
config and native status remain authoritative. The panel coalesces state updates
to one in flight and one latest pending snapshot. It never receives image pixels.
Toolbar Lab 1 opts in via LoupeToolbarAccessory (or --accessory-lab).
ViewerTitleAccessory hosts the retained strip and a dedicated ViewerCommandPanel
WKWebView in the title bar. The browser keeps its own web view. The main viewer
window remains the command owner even when AppKit moves the accessory to a
separate fullscreen window. AppKit handles fullscreen reveal with autoHideToolbar
and fullScreenMinHeight. The windowed pinned row uses contentLayoutGuide without
a second inset. Windowed unpinned rows retain the floating overlay. Parking the
viewer removes the accessory and returns the strip to the browser. The debug
MissionBench --accessory-lab exercise optionally enters a real Space with
--check-native-fullscreen.

In the default pilot, WindowToolbarRevealController tracks the top edge and the current panel height.
In fullscreen the selected viewer uses an invisible full-width reveal band 24–76 pt
below the content view top. A 90 ms dwell reveals the group. Movement inside
the band does not restart the timer. Crossing the top 4 pt or tracking a menu
disarms reveal until the pointer retreats below 96 pt. Menu tracking, numeric
popovers and overflow suspend hiding. On dismissal the controller checks the
pointer after layout, including when no mouse move arrives. It checks again at
the end of the hide delay. Pinned panels bypass pointer tracking.
StripVisibilityMotion animates both rows as one layer. Only the pinned header
reserves image space, excluding overflow. Home and custom viewers park the row.
An unready page or failed WebKit
process leaves the native toolbar in charge. ViewerCommandPanel attempts one
document reload after process loss and discards replies from obsolete navigations
or activations. Only a visible panel in the selected key window can dispatch
commands. The row moves only groups that cross an overflow boundary. Keyboard activation
is carried with the command so asynchronous dispatch preserves focus. See
ViewerCommandPanelTests and ViewerCommandLayoutTests. DirectFolderBench covers real WebKit
dispatch, tab transfer and simulated fullscreen policy changes. WindowToolbarRevealTests
uses injected pointer positions to check edge arbitration and cancellation. ViewerToolbarWorkflowTests covers the action mapping. The window keeps one compact picture callback.
The strip stores its height in UserDefaults (54–100 pt, initially 63). Dragging
the bottom edge updates the browser inset and viewer mount. A hidden accessory
must reserve no full-screen height. enterBrowser and updateBrowserPanels apply
the same toolbar and panel policy to direct and compatibility hosts.
See NewTabRoutingTests.directGridSharesItsStripAcrossGroupedViewerAndFallback. The strip resolves dragged IDs against the live registry. Reordering removes
the old membership before insertion because a duplicate AppKit tab item can otherwise survive a
later detach and crash on return. See `NewTabRoutingTests` for the reorder, detach, rejoin and
filter retention sequence. The compact picture also backs the native tab accessory. `CompactTabPreview` downscales an already displayed
browser card, strip cell or PDF preview on a shared serial actor. The controller can
also read a resident pilot JPEG or an existing thumbnail cell. A visible pilot viewer includes the current item in normal thumbnail demand even with the filmstrip hidden. The shared raster is 202 × 144 pixels for the largest preview at 2x. Each tab keeps the latest pending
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

`WindowRegistry` owns the overview for the current AppKit tab group, using its live tab IDs and order.
`TabOverviewController` presents a collection view inside the selected window and restores its previous
first responder on dismissal. Opening the grid bypasses tab activation, including deferred opens.
The window forwards navigation to the grid before sending input to the underlying viewer.
Search matches the name, folder and open media paths, including both files of a spread or comparison
and paths inside archives. File View cover images are excluded. Filtering and reordering preserve the focused tab ID.
The controller resolves a selected card in the live group before acting. Pinning lives with the
window until it closes. The registry puts pinned windows first in the native group on entry and
during live group changes, then derives card order and numbers from AppKit. Reordering preserves the
selected window and suppresses transient key and visibility updates during the native mutation.
Filtering disables drag reordering when it hides any cards. The close button and File menu use the native close path for
the focused card. The overview protects the last tab and retains native close confirmation and
Reopen Closed Tab behavior.

Visible cells request one preview at a time from ready thumbnail data or a resident PDF page.
For pilot folders the registry first uses an opaque resident JPEG slot, preferring the selection.
The preview decodes off-main and validates the slot and folder before publishing.
The overview drops results after reuse or dismissal and releases its byte-bounded cache on memory
pressure. Thumbnail lookup cannot read the original. The overlay suspends photo history
confirmation for the covered viewer and comparison panes. Preview invalidation uses the existing
thumbnail catalog and PDF backing lifetimes, with one thumbnail subscription while the overview
is visible. See `--tab-overview-bench`.

## Photo comparison

File View's ordered selection and the viewer's two-step toolbar and File menu actions route to `WindowRegistry`.
The registry holds the selected photo URL, which supplies the filename in both menus, and opens a transient
viewer tab for a fixed pair. When names collide, both menus and the panes show distinguishing origins.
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
both comparison panes sample their own visible clip after layout. Hidden windows and native tabs, the tab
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

Build with matching HomeScreenKit sources and LOUPE_LOGICAL_TABS=1 LOUPE_ZOOM_LAB=1 scripts/make-app.sh.
The lab bundle enables LoupeNativeFolderShell and LoupeNativeViewerCommands and keeps
its workspace separate from Mission. The native ViewerToolbarController supplies the
viewer commands including Nearby Photos. ViewerCommandPanel remains for the web pilot.
WebFilePilot keeps folder navigation and model ownership. WindowScene55 owns the window grid,
Atlas55 prepares bounded visible textures, and RenderLoop presents the grid or viewer on the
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
Missing the cards leaves the carousel open. WebFilePilot validates the generation and location around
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
the decoded cover samples. A real tab composes its own 2.42:1 mosaic from those
samples on the serial utility actor, then caches it with the card; grid scrolling
does not compose tab artwork. CompactTabPreview passes that small folder raster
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
through WebFilePilot to Atlas55. The pilot retains the current demand window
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
and status bar own the available space. FolderChrome67 previews slider changes locally
and commits through the existing host actions. DirectFolderHost retains one HomeScreenKit
HomeSidebar in FolderShell67 and applies SidebarNavigation presentations to it.
SidebarEdge68 handles resizing, edge tracking and overlay animation. Hiding the
browser suspends the panel’s search and stops pointer monitoring. The tab strip resize target is centered on its grip.
Both grips use HomeScreenKit MissionResizeCursor with tracking clipped to the
actual hit target. Only a drag retains the cursor outside that target.
The header shares a mount snapshot refreshed off the main thread at creation
and after mount notifications.

NativeStart69 owns the five Start categories and recycles StartCard69 buttons.
The logical tab keeps the category, offsets and selected recent in memory.
WebFilePilot validates the current Start revision, handles actions and supplies
CGImage covers from ThumbnailStore. Leaving Start cancels the serial worker.
In Zoom Lab 7.6.2 DirectFolderHost.attachShell installs the native shell.
Places, Recent, Favorites, Sessions and Photos use the same Metal viewport as
folders. BrowserTab owns the listing and input actions. Native55 positions the
Recent date sections, and WebFilePilot passes the current collection images
directly to the atlas. Folder-specific gestures and photo opening flights
remain scoped to local folder listings. FolderChrome67 owns header and status.
BrowserDocument still owns the image store. The native shell never requests
its WKWebView. The alternate web pilot, debug editor and plugins retain their
own WebKit routes. NativeFolderWindowBench --native-document-lifetime checks
both the real routes and populated collection fixtures without opening Photos.
The native File View uses the same window NSToolbar as the photo viewer.
WindowToolbarController switches item sources on entry and return. DirectFolderHost
retains the file source. MissionNavigationBar owns navigation actions, grouped
history, and the flexible breadcrumb and filter item. The tab mount follows the
window content layout guide. Only the compatibility host embeds a separate row.
NativeFolderWindowBench checks item visibility, tab geometry and the path after return.
History belongs to MissionNavigationBar. The folder title opens that same bar’s
sibling menu on demand. Sorting and thumbnail shape use single-selection AppKit
segments. Sizing uses one slider. The native collection grid and status use the same shell as folders.
For local photos FolderGridLayout resolves automatic labels onto square tiles
and below fitted images. WebFilePilot reads BrowserCardState facts, reuses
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

WebFilePilot coordinates the Swift listing, preferences and anchor with WindowScene55.
FolderGridLayout in LoupeCore derives both sections in constant space. Native55 owns
scrolling, visible indices, hit testing and keyboard focus. GridRenameEditor owns the
transient AppKit field. BrowserGridBridge and BrowserImageStore are Swift types shared
with the web presentation. Local folder demand uses resident JPEG bytes directly.
One parked Native55 retains the last confirmed Metal frame and caption masks.
Parking another grid releases that frame. Atlas55 batches adjacent quads using the
same texture into an immutable buffer, preserving painter order.

ZoomTransit retains the browser card ID separately from the normalized playlist URL.
Return validates that exact card, generation, display scale and window geometry.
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
