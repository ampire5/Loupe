import AppKit
import HomeChrome
import LoupeCore
import LoupeRender
import LoupeSettings
import MouseClient
import MouseContract
import UniformTypeIdentifiers

/// App lifecycle, the main menu and the ways a file arrives: Finder / `open` (open events),
/// a path argument (`swift run Loupe photo.jpg`) and File › Open….
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate {
    /// The viewer windows (tabs) and which one is in front.
    private let registry = WindowRegistry()
    /// The process-wide photo cache (M2): every viewer reads from it. Made after the first config read.
    private var cache: ImageCache<MetalPyramidLoader>?
    /// The app's one thumbnail store (one per cache directory): every window's strip asks it.
    let library = LibraryCommands()
    private let catalogMaintenance = CatalogMaintenanceWindow()
    private var thumbnails: ThumbnailStore?
    /// Finishes once the store knows the cache's activity (`connect`); every session waits for it.
    private var thumbnailsReady: Task<Void, Never>?
    /// Tells the cache about system memory pressure; primary instance only.
    private var pressureMonitor: MemoryPressureMonitor?
    private struct ExternalOpen {
        let request: OpenRequests.Request
        let previousApp: NSRunningApplication?
    }
    /// Launch can receive file events before the first window or the secondary handover is ready.
    private var pendingExternalOpens: [ExternalOpen] = []
    private weak var launchViewer: ViewerWindowController?
    private let launchFullScreen = ViewerWindowController.lastFullScreen
    private var externalOpensReady = false
    private var externalOpenGeneration = 0
    private let framingLibrary = FramingLearningLibrary(store: FramingReferenceStore(
        directory: (AppDelegate.stateDirectory ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".loupe"))
            .appendingPathComponent("Learning", isDirectory: true)))
    /// The photo last viewed in each folder, kept across launches; flushed on quit. In memory only until the
    /// primary instance has opened the database.
    private var positions = FolderPositions(database: nil)
    /// Home's Recent (`Loupe.db`); nil in a secondary instance.
    private(set) var recent: RecentStore?
    /// Last Session and the named ones (`Loupe.db`); nil in a secondary instance.
    private(set) var sessions: SessionStore?
    /// The scaling values saved per folder (`S`, `A`), kept across launches; flushed on quit. Made only by the
    /// primary instance.
    private var folderSettings: FolderSettings?
    /// True for a launch that handed over to an already running Loupe and is quitting: it builds no window,
    /// no cache, and writes neither `Loupe.db` nor defaults.
    private var isSecondary = false
    private var handOverObserver: NSObjectProtocol?
    private var settingsObserver: NSObjectProtocol?
    /// The layout the menus' key equivalents show; a reload that changes it shows them again (`refreshShownKeys`).
    private var menuInputMap: InputMap?
    private var observedShowBlurry: ShowBlurry?
    private let pluginMenu = NSMenu(title: "Plugins")
    /// `LOUPE_AUTOPAN` (debug): the synthetic pan driver for latency runs.
    private var autoPan: AutoPan?
    /// The Logitech mouse through MouseService (M4c spec §3.1; MouseService's core spec): the `MX_*` buttons and the
    /// thumb wheel `input.conf` binds, and the haptics. Made after the first window is up, by the primary instance only.
    private var mouseClient: MouseClient?
    var motionProfile: PointingProfile { mouseClient?.pointingProfile ?? .empty }
    /// What the mouse was last asked to divert and watch; a reload that changes it sends a new wish.
    private var divertedInputs: (controls: Set<PointerControl>, watched: Set<PointerControl>, thumbWheel: Bool)?
    /// The settings window's store over loupe.conf, made on the first ⌘, (`Settings.settingsStore` holds it weakly).
    private var settingsStore: ConfigSettingsStore?
    /// What refreshes the settings window's folder notes (`observeFolderNotes`).
    private var folderNoteObservers: [NSObjectProtocol] = []
    /// Set when the app quits: windows closing then are not the user closing the photo windows.
    private var isTerminating = false

    private static let openFileNotification = Notification.Name("local.loupe.openFile")

    private struct StateStores: Sendable {
        let positions: FolderPositions
        let recent: RecentStore
        let sessions: SessionStore
        let folderSettings: FolderSettings
        let browserPlaces: BrowserPlaces
    }

    private var controlSurface: ControlSurfacePort?
    private var pointingControls: ControlSurfacePort?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let primary = Self.primaryInstance() {
            becomeSecondary(primary)
            return
        }
        NSWindow.allowsAutomaticWindowTabbing = false
        CameraMotionInput.prepare()
        pointingControls = ControlSurfacePort(name: "local.loupe.pointing.v1.\(getpid())") { [weak self] request in
            guard NSApp.modalWindow == nil, let viewer = self?.registry.current else { return [:] }
            viewer.pointingCommand(request, profile: self?.mouseClient?.pointingProfile ?? .empty)
            return [:]
        }
        controlSurface = ControlSurfacePort(name: "local.loupe.controlSurface") { [weak self] request in
            guard NSApp.modalWindow == nil, let viewer = self?.registry.current, viewer.window?.attachedSheet == nil else {
                return ["status": "No viewer"]
            }
            return viewer.controlSurfaceReply(request)
        }
        // The Dock icon (~10 ms for an alternate's .icns) waits until the window is up.
        Settings.shared.reload(applyingIcon: false)
        Icons.set = Icons.Set(rawValue: Settings.shared.config.iconSet.rawValue) ?? .sf   // before the first icon
        let launchFrontmost = NSWorkspace.shared.frontmostApplication
        observeHandOver()
        Task { [weak self] in
            let stores = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let database = Self.openStateDatabase()
                    let sessions = SessionStore(database: database)
                    sessions.beginRun()   // the run before becomes Last Session; this run saves beside it
                    continuation.resume(returning: StateStores(
                        positions: FolderPositions(database: database), recent: RecentStore(database: database),
                        sessions: sessions, folderSettings: FolderSettings(database: database),
                        browserPlaces: BrowserPlaces(database: database)))
                }
            }
            guard let self, !isTerminating else { return }
            finishPrimaryLaunch(stores, launchFrontmost: launchFrontmost)
        }
    }

    private func finishPrimaryLaunch(_ stores: StateStores, launchFrontmost: NSRunningApplication?) {
        positions = stores.positions
        recent = stores.recent
        sessions = stores.sessions
        registry.sessions = sessions
        registry.framingLibrary = framingLibrary
        Task { [weak self] in
            guard let self else { return }
            do { try await framingLibrary.reload() }
            catch { DebugLog.log("Framing references: \(error.localizedDescription)") }
        }
        let folderSettings = stores.folderSettings
        self.folderSettings = folderSettings
        Settings.shared.folderSettings = folderSettings
        let browserPlaces = stores.browserPlaces
        registry.browserPlaces = browserPlaces
        registry.positions = positions
        var pathStores: [any PathMoving] = [positions, folderSettings, browserPlaces]
        if let recent { pathStores.append(recent) }
        if let sessions { pathStores.append(sessions) }
        registry.pathStores = pathStores
        let config = Settings.shared.config
        // One reader for photos and thumbnails: the generator's lowest priority then really yields to the viewer
        // (spec §3.6). Four threads: the viewer's two, and two only background reads may use. The thumbnails decode
        // in a pool of their own, at utility QoS.
        let reader = WebImageReader(fallback: PhotosReader(fallback: FileReader(threads: 4)))
        let pool = DecodePool()
        // pyramid-filter: read by the loader at each upload, set again on every reload (Settings).
        let pyramidFilter = PyramidFilterSetting(config.pyramidFilter)
        Settings.shared.pyramidFilter = pyramidFilter
        let cache = ImageCache(loader: MetalPyramidLoader(filter: pyramidFilter), reader: reader, pool: pool,
                               limits: CacheLimits(config: config))
        self.cache = cache
        Settings.shared.cache = cache
        pressureMonitor = MemoryPressureMonitor(cache: cache)
        var thumbnailLog: (@Sendable (String) -> Void)?
        if DebugLog.isEnabled { thumbnailLog = { line in DebugLog.log(line) } }
        let thumbnails = ThumbnailStore(directory: Self.thumbnailDirectory, reader: reader,
                                        thumbSize: config.thumbSize, limitBytes: config.thumbCacheBytes,
                                        cachedBytes: { await cache.cachedBytes($0, stamp: $1) }, log: thumbnailLog)
        self.thumbnails = thumbnails
        registry.pathStores.append(thumbnails)   // a folder renamed in the browser keeps its card's summary
        Settings.shared.thumbnails = thumbnails
        thumbnailsReady = Self.connect(cache, to: thumbnails, framingGate: framingLibrary.gate, detector: config.detectorSetup)
        registry.makeController = { [unowned self] in self.makeController() }
        registry.tabOverviewSources = { $0.tabOverviewSources(rank: $1) }
        registry.tabOverviewThumbnailInvalidations = { await $0.tabOverviewInvalidations(epoch: $1) }
        registry.onTabOverviewVisibilityChange = { $0.setTabOverviewVisible($1) }
        // Active as it is added: its first photo is planned at once.
        let controller = makeController()
        // The first window takes the place and size it was left at and keeps them; the others cascade from the front one.
        controller.window?.setFrameUsingName(ViewerWindowController.frameName)
        controller.window?.setFrameAutosaveName(ViewerWindowController.frameName)
        pluginMenu.delegate = self
        let menu = Self.makeMainMenu(pluginMenu: pluginMenu)
        menu.editMenu?.delegate = self
        menu.onTabKey = { [weak self] key in self?.registry.tabKey(key) ?? false }
        menu.onLogicalTabStep = { [weak self] key in
            guard let viewer = NSApp.keyWindow?.windowController as? ViewerWindowController,
                  viewer.missionSessions != nil, viewer.window?.attachedSheet == nil,
                  !viewer.isTabOverviewVisible, NSApp.modalWindow == nil,
                  (viewer.window?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
            return self?.registry.tabKey(key) ?? false
        }
        menu.canChooseCardStyle = { [weak self] in self?.registry.keyWindowCanChooseCardStyle ?? false }
        NSApp.mainMenu = menu
        menuInputMap = Settings.shared.inputMap
        Settings.shared.configWriteFailed = { [weak self] keys, error in self?.showConfigWriteFailure(keys, error: error) }
        observeSettings()
        observeLastViewerClose()
        let activating = WindowRegistry.canActivate(after: launchFrontmost)
        if activating {
            controller.showWindow(nil)
            NSApp.activate()
        } else {
            controller.window?.orderFront(nil)
            controller.window?.makeFirstResponder(controller.viewerView)
        }
        // Off the launch path, like the Dock icon: `start()` opens the receivers synchronously. `follow` takes the
        // app's state as it is then, so a `didBecomeActive` that came before is not missed.
        DispatchQueue.main.async { self.startMouseClient() }
        // `LOUPE_SCREEN=<index into NSScreen.screens>` (debug): the window starts on that screen, so scripted runs
        // always measure the same display.
        if DebugLog.isEnabled, let i = ProcessInfo.processInfo.environment["LOUPE_SCREEN"].flatMap(Int.init),
           NSScreen.screens.indices.contains(i), let window = controller.window {
            let area = NSScreen.screens[i].visibleFrame, size = window.frame.size
            window.setFrameOrigin(NSPoint(x: area.midX - size.width / 2, y: area.midY - size.height / 2))
            DebugLog.log("window on screen \(i): \(NSScreen.screens[i].frame.size)")
        }
        refreshStashItem()
        finishLaunchOpening(in: controller, after: launchFrontmost)
        #if DEBUG
        NativeWorkspaceRelaunchBench.checkLaunch(controller)
        #endif
        DispatchQueue.main.async { Settings.shared.applyAppIcon() }
        // `LOUPE_CHEATSHEET` (debug): the `?` sheet open from the start, to look at it without pressing a key.
        if DebugLog.isEnabled, ProcessInfo.processInfo.environment["LOUPE_CHEATSHEET"] != nil { controller.toggleCheatSheet() }
        if DebugLog.isEnabled, ProcessInfo.processInfo.environment["LOUPE_SUBJECTS"] != nil { controller.toggleSubjects(nil) }
        // `LOUPE_SETTINGS=<page id>` (debug): the settings window open from the start (empty: on its last page).
        if DebugLog.isEnabled, let page = ProcessInfo.processInfo.environment["LOUPE_SETTINGS"] {
            DispatchQueue.main.async { self.openSettings(page: page.isEmpty ? nil : page) }
        }
        if DebugLog.isEnabled, let seconds = AutoPanPath.seconds(environment: ProcessInfo.processInfo.environment) {
            let environment = ProcessInfo.processInfo.environment
            let mode = AutoPanPath.mode(environment: environment)
            autoPan = AutoPan(seconds: seconds,
                              scale: environment["LOUPE_AUTOPAN_SCALE"] == nil && mode == .zoom ? 2 : AutoPanPath.scale(environment: environment),
                              mode: mode, controller: controller)
            autoPan?.begin()
        }
    }

    /// A viewer window with the app's shared cache, thumbnails, positions and folder settings, in the registry.
    private func makeController() -> ViewerWindowController {
        guard let cache, let thumbnails, let folderSettings else { preconditionFailure("made before the shared stores") }
        let controller = ViewerWindowController(cache: cache, thumbnails: thumbnails, thumbnailsReady: thumbnailsReady,
                                                positions: positions, folderSettings: folderSettings, recent: recent)
        MissionWorkspace.configure(controller)
        registry.add(controller)
        return controller
    }

    /// `~/Library/Caches/Loupe`, made if missing; nil (memory-only thumbnails) if it cannot be. Worked out once, at
    /// launch (the store), not again on each Settings open.
    /// `LOUPE_CACHE_DIR=<folder>` (debug): the thumbnails and the catalog there instead, so a bench starts from an
    /// empty cache and leaves the user's alone.
    private static let thumbnailDirectory: URL? = {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        var directory = caches.appendingPathComponent(!MissionWorkspace.usesReleaseProfile ? "Loupe Mission" : "Loupe", isDirectory: true)
        if DebugLog.isEnabled, let path = ProcessInfo.processInfo.environment["LOUPE_CACHE_DIR"], !path.isEmpty {
            directory = URL(fileURLWithPath: path, isDirectory: true)
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            FileHandle.standardError.write(Data("loupe: could not create \(directory.path): \(error.localizedDescription)\n".utf8))
            return nil
        }
        return directory
    }()

    /// Forwards the cache's activity to the store, in order (the cache calls its handler inside its actor, so the
    /// values go through a stream rather than a task each, which could overtake one another), and the store's
    /// status changes to every strip. The task returned finishes once the first activity reached the store: the
    /// store starts out `.idle`, so the sessions hold their first request until then. Nonisolated: the forwarding
    /// never waits for the main thread.
    nonisolated private static func connect(_ cache: ImageCache<MetalPyramidLoader>, to store: ThumbnailStore, framingGate: FramingWorkGate, detector: DetectorSetup) -> Task<Void, Never> {
        let (activities, sink) = AsyncStream.makeStream(of: CacheActivity.self)
        return Task {
            if LibraryCommands.usesPreviewWorker || (detector.detects && !UserDefaults.standard.bool(forKey: "DisablePassiveLibrary")) {
                await store.enablePassiveLibrary(LibraryCommands.passiveClassifier, providers: LibraryCommands.providers, detector: detector, priority: LibraryCommands.priorityPreview, cropQuality: MissionWorkspace.contextEditorEnabled, analyzeDirector: MissionWorkspace.contextEditorEnabled)
            }
            await store.setOnThumbnail { url in
                Task { @MainActor in NotificationCenter.default.post(name: .thumbnailChanged, object: url) }
            }
            // On the store's actor: the main thread is told asynchronously, never waited for.
            await store.setOnVolumeAnswered { volume in
                Task { @MainActor in NotificationCenter.default.post(name: .coverVolumeAnswered, object: volume) }
            }
            // Some client's covers counted anew, or a pause began or ended: Home's progress (coalesced there).
            await store.coverQueue.setOnProgress { _ in
                Task { @MainActor in NotificationCenter.default.post(name: .thumbsProgressChanged, object: nil) }
            }
            await withCheckedContinuation { (first: CheckedContinuation<Void, Never>) in
                Task {
                    await cache.setOnActivity { sink.yield($0) }   // yields the current activity at once
                    var waiting: CheckedContinuation<Void, Never>? = first
                    for await activity in activities {
                        await framingGate.setBusy(activity == .current)
                        await store.setViewerActivity(activity)
                        waiting?.resume()
                        waiting = nil
                    }
                }
            }
        }
    }

    private func finishLaunchOpening(in controller: ViewerWindowController, after previousApp: NSRunningApplication?) {
        launchViewer = controller
        let earlyCount = pendingExternalOpens.count
        registry.restoringStartup = true
        // Probe arguments and read the workspace concurrently. Keep Finder
        // and handover requests queued until every window has its own tabs.
        let restoration = Task { [weak self, weak controller] in
            let windows = await MissionWorkspace.startupWindows(
                sessions:self?.sessions, restoreAll:Settings.shared.config.sessionRestore == .last)
            guard let self, let controller, self.canUseLaunchViewer(controller) else { return }
            await self.restoreStartup(windows,in:controller)
        }
        registry.openRequests.submit(.arguments(Array(CommandLine.arguments.dropFirst()))) {
            [weak self, weak controller] targets in
            Task { @MainActor [weak self, weak controller] in
                await restoration.value
                guard let self, !self.isTerminating, !self.registry.controllers.isEmpty else { return }
                self.registry.restoringStartup = false
                let pending = self.pendingExternalOpens
                self.pendingExternalOpens = []
                self.externalOpensReady = true
                let restored = self.launchViewer == nil
                if !targets.isEmpty { self.routeExternal(targets,after:previousApp,preserve:restored) }
                for (index,event) in pending.enumerated() {
                    if !targets.isEmpty, index < earlyCount, case .finder = event.request { continue }
                    self.queueExternal(event,preserve:restored)
                }
                if targets.isEmpty, self.externalOpenGeneration == 0, let controller {
                    self.startUnusedViewer(controller)
                }
            }
        }
    }

    private func startUnusedViewer(_ controller:ViewerWindowController) {
        guard launchViewer === controller, canUseLaunchViewer(controller) else { return }
        launchViewer = nil
        controller.startEmpty()
        if launchFullScreen, NSApp.isActive { controller.enterFullScreen() }
    }

    private func canUseLaunchViewer(_ controller: ViewerWindowController) -> Bool {
        !isTerminating && registry.hasViewer(controller) && registry.current === controller
            && controller.session.playlist == nil && !controller.session.entersFromOutside
            && !controller.isShowingHome && !controller.isShowingComparison
    }

    private func restoreStartup(_ windows:[MissionTabSessions.Snapshot],in controller:ViewerWindowController) async {
        guard let first = windows.first, controller.missionSessions?.restore(first) == true else { return }
        launchViewer = nil
        var fullScreen = [ViewerWindowController]()
        if first.fullScreen ?? self.launchFullScreen { fullScreen.append(controller) }
        controller.activateMission()
        controller.warmMissionCovers()
        var origin = controller.window?.frame.origin ?? .zero
        for snapshot in windows.dropFirst() {
            await Task.yield()
            guard !self.isTerminating, self.registry.hasViewer(controller) else { return }
            let other = self.makeController()
            guard other.missionSessions?.restore(snapshot) == true else { other.window?.close(); continue }
            origin = other.window?.cascadeTopLeft(from: NSPoint(x: origin.x, y: origin.y + (controller.window?.frame.height ?? 0))) ?? origin
            other.window?.order(.below, relativeTo: controller.window?.windowNumber ?? 0)
            other.activateMission()
            other.warmMissionCovers()
            if snapshot.fullScreen == true { fullScreen.append(other) }
            origin = other.window?.frame.origin ?? origin
        }
        self.registry.restoreFullScreenWindows(fullScreen, front: controller, whileAllowed: { [weak self] in
            guard let self else { return false }
            return !self.isTerminating && NSApp.isActive
        })
    }

    /// Finder, the Dock and loupe://open links share the same tab routing.
    func application(_ application: NSApplication, open urls: [URL]) {
        let urls = urls.compactMap { OpenLink.fileURL(for: $0) }
        guard !urls.isEmpty, !isTerminating else { return }
        let previousApp = NSWorkspace.shared.frontmostApplication
        if isSecondary, externalOpensReady {
            Self.postHandOver(paths: urls.map(\.path), after: previousApp)
        } else {
            queueExternal(ExternalOpen(request: .finder(urls), previousApp: previousApp))
        }
    }

    private func queueExternal(_ event: ExternalOpen, preserve:Bool = false) {
        let finder: Bool
        let expectsTarget: Bool
        switch event.request {
        case .finder:
            finder = true
            expectsTarget = true
        case .handover(let paths):
            finder = false
            expectsTarget = !paths.isEmpty
        case .arguments:
            return
        }

        guard externalOpensReady else {
            if pendingExternalOpens.count < OpenRequests.maxPendingBatches {
                pendingExternalOpens.append(event)
            } else if finder {
                NSSound.beep()
            }
            return
        }

        let generation = expectsTarget ? externalOpenGeneration &+ 1 : externalOpenGeneration
        let accepted = registry.openRequests.submit(event.request) { [weak self] targets in
            guard let self, !self.isTerminating else { return }
            if targets.isEmpty {
                if !finder, WindowRegistry.canActivate(after: event.previousApp) {
                    (self.registry.current ?? self.registry.controllers.last)?.bringToFront()
                }
                // A rejected handover path leaves an unused launch window eligible for its usual fallback.
                if expectsTarget, generation == self.externalOpenGeneration, let controller = self.launchViewer {
                    self.startUnusedViewer(controller)
                }
                return
            }
            self.routeExternal(targets, after: event.previousApp,preserve:preserve)
        }
        if accepted { externalOpenGeneration = generation }
        else if finder { NSSound.beep() }
    }

    private func routeExternal(_ targets: [OpenTarget], after previousApp: NSRunningApplication?, preserve:Bool = false) {
        guard !isTerminating, !registry.controllers.isEmpty else { return }
        for target in targets {
            let activating = WindowRegistry.canActivate(after: previousApp)
            // The first result fills the original launch viewer if no other action has used it.
            // A new event may have arrived while the previous session was being read.
            if let controller = launchViewer, canUseLaunchViewer(controller) {
                launchViewer = nil
                controller.open(target)
                controller.bringToFront(activating: activating)
                if activating, launchFullScreen { controller.enterFullScreen() }
            } else {
                registry.open(target, activating: activating, preservingRestoredTabs:preserve)
            }
        }
        // If ordering the viewer couldn't activate Loupe, ask Launch Services to bring the running
        // application forward after the open event returns. Honor a switch to another app in the meantime.
        guard !NSApp.isActive, WindowRegistry.canActivate(after: previousApp) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isTerminating, !self.registry.controllers.isEmpty, !NSApp.isActive,
                  WindowRegistry.canActivate(after: previousApp) else { return }
            NSRunningApplication.current.activate(options: [])
        }
    }

    /// The delegate form of `NSApplication.didBecomeActiveNotification`: loupe.conf may have been edited
    /// in another app while this one was in the background.
    func applicationDidBecomeActive(_ notification: Notification) {
        guard !isSecondary, !isTerminating, sessions != nil else { return }
        let timing = SettingsIOTiming()
        defer { timing.finish("activation-handler") }
        Settings.shared.reloadInBackground()
        for controller in registry.controllers {
            // Files may have come or gone while Loupe was in the background (spec §4.5): each tab that can be seen
            // re-reads its folder, the others once they are shown (`FolderWatcher`).
            controller.forgetFolderListings()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isSecondary else { return .terminateNow }
        guard !isTerminating else { return .terminateLater }
        isTerminating = true
        SettingsPanel.endEditing()
        registry.controllers.forEach { $0.flushCardSize() }
        let front = registry.current
        if externalOpensReady && !registry.restoringStartup {
            MissionWorkspace.save(registry.controllers.sorted { a, b in a === front && b !== front })
        }
        let initialDrain = Settings.shared.stopFileWorkForQuit()
        Task {
            var settingsWrites = initialDrain
            while true {
                await settingsWrites?.value
                guard let failure = Settings.shared.quitWriteFailure() else { break }
                guard await retrySettingsWritesAtQuit(failure.keys, error: failure.error) else { break }
                settingsWrites = Settings.shared.stopFileWorkForQuit()
            }
            registry.isQuitting = true   // closing a window will no longer start the next one's reads
            registry.openRequests.cancel()
            registry.stageLastForQuit()
            await sessions?.flush()
            await MissionWorkspace.store.flush()
            await WebImageFiles.clearTemporaryFiles()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        for controller in registry.controllers { controller.playbackVisibilityChanged(false, active: false) }
        if let handOverObserver { DistributedNotificationCenter.default().removeObserver(handOverObserver) }
        if !isSecondary {
            // Keep the legacy preference for launches without a workspace snapshot.
            for controller in registry.controllers { controller.session.recordView() }
            registry.active?.rememberFullScreenAtQuit()
            positions.flush()
            recent?.flush()
            folderSettings?.flush()
        }
    }

    /// `Loupe.db` in Application Support, or nil (positions and folder settings then live in memory for this
    /// run) when it cannot be opened.
    nonisolated private static var stateDirectory: URL? {
        return MissionWorkspace.directory
    }

    nonisolated private static func openStateDatabase() -> StateDatabase? {
        guard let directory = stateDirectory else { return nil }
        do {
            return try StateDatabase(directory: directory)
        } catch {
            FileHandle.standardError.write(Data("loupe: \(directory.path)/Loupe.db unusable, keeping folder state in memory: \(error)\n".utf8))
            return nil
        }
    }

    // MARK: Single instance

    /// The different running copy of Loupe that launched before us and so must keep running, if any.
    /// Keyed by bundle id, or by executable path for a raw binary launch with no bundle.
    private static func primaryInstance() -> NSRunningApplication? {
        func instance(_ app: NSRunningApplication) -> RunningInstance? {
            guard let key = app.bundleIdentifier ?? app.executableURL?.path else { return nil }
            return RunningInstance(pid: app.processIdentifier, key: key, launchDate: app.launchDate)
        }
        guard let me = instance(.current) else { return nil }
        let apps = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }
        guard let primary = SingleInstance.primary(over: me, among: apps.compactMap(instance)) else { return nil }
        return apps.first { $0.processIdentifier == primary.pid }
    }

    /// Passes this launch's file to the running instance and quits without ever building a window.
    private func becomeSecondary(_ primary: NSRunningApplication) {
        isSecondary = true
        DebugLog.log("single instance: handing over to pid \(primary.processIdentifier)")
        let previousApp = NSWorkspace.shared.frontmostApplication
        // We are the active app; on macOS 14+ the primary's own activate() may be refused unless we yield.
        NSApp.yieldActivation(to: primary)
        let earlyCount = pendingExternalOpens.count
        registry.openRequests.submit(.arguments(Array(CommandLine.arguments.dropFirst()))) {
            [weak self] targets in
            guard let self, !self.isTerminating else { return }
            let argument: URL?
            if case .file(let url)? = targets.first { argument = url } else { argument = nil }
            if let argument {
                Self.postHandOver(paths: [argument.path], after: previousApp)
            } else if self.pendingExternalOpens.isEmpty {
                Self.postHandOver(paths: [], after: previousApp)
            }
            for (index, event) in self.pendingExternalOpens.enumerated() {
                guard case .finder(let batch) = event.request, argument == nil || index >= earlyCount else { continue }
                Self.postHandOver(paths: batch.map(\.path), after: event.previousApp)
            }
            self.pendingExternalOpens = []
            self.externalOpensReady = true
            // A Finder open event can still arrive after launch; application(_:open:) forwards it while we wait.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { NSApp.terminate(nil) }
        }
    }

    private static func postHandOver(paths: [String], after previousApp: NSRunningApplication?) {
        // The receiver rechecks this original foreground app after validating the paths.
        DistributedNotificationCenter.default().postNotificationName(
            openFileNotification, object: nil,
            userInfo: ["paths": paths, "activationOrigin": previousApp?.processIdentifier ?? 0,
                       "sender": NSRunningApplication.current.processIdentifier], deliverImmediately: true)
    }

    private func observeHandOver() {
        handOverObserver = DistributedNotificationCenter.default().addObserver(
            forName: Self.openFileNotification, object: nil, queue: .main
        ) { [weak self] note in
            let paths = note.userInfo?["paths"] as? [String] ?? []
            let origin = (note.userInfo?["activationOrigin"] as? NSNumber)?.int32Value
            let sender = (note.userInfo?["sender"] as? NSNumber)?.int32Value
            MainActor.assumeIsolated {
                guard let self, !self.isSecondary, !self.isTerminating else { return }
                let previousApp: NSRunningApplication?
                if let origin {
                    previousApp = origin > 0 ? NSRunningApplication(processIdentifier: origin) : nil
                } else {
                    previousApp = NSWorkspace.shared.frontmostApplication   // handover from an older build
                }
                // A foreground secondary can quit while this process is probing the path. Take its
                // yielded activation while it still has focus, then recheck focus before showing results.
                let primary = NSRunningApplication.current
                if let previousApp, let sender, sender == previousApp.processIdentifier,
                   sender != primary.processIdentifier, NSWorkspace.shared.frontmostApplication == previousApp,
                   let key = primary.bundleIdentifier ?? primary.executableURL?.path,
                   key == (previousApp.bundleIdentifier ?? previousApp.executableURL?.path) {
                    primary.activate(options: [])
                }
                self.queueExternal(ExternalOpen(request: .handover(paths), previousApp: previousApp))
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Closing the last photo window quits Loupe, as before the settings window: an open settings window closes with it
    /// (a field being edited is written first), so the last-window rule above still applies. Not while quitting.
    private func observeLastViewerClose() {
        registry.onLastClosed = { [weak self] in
            guard let self, !self.isTerminating else { return }
            DebugLog.log("last viewer closed: settings window closes too")
            SettingsPanel.close()
            PlaybackExtensionSettings.close()
        }
    }

    @objc func closeTab(_ sender: Any?) {
        if let window = NSApp.keyWindow, let viewer = window.windowController as? ViewerWindowController,
           viewer.registry?.closeFocusedTabInOverview(in: window) == true { return }
        if let viewer = NSApp.keyWindow?.windowController as? ViewerWindowController,
           let tabs = viewer.missionSessions, (tabs.tabs.count > 1 || tabs.current.pinned) {
            viewer.missionClose(tabs.selected)
            return
        }
        NSApp.sendAction(#selector(NSWindow.performClose(_:)), to: nil, from: sender)
    }

    /// File › Reopen Closed Tab (⇧⌘T): the tab closed last, beside the current one.
    @objc func reopenClosedTab(_ sender: Any?) { registry.reopenClosedTab() }

    @objc func showLibraryMatches(_ sender: Any?) { registry.current?.showLibraryMatches() }

    @objc func goToSetOnDisk(_ sender: Any?) {
        guard let viewer = registry.current, let file = viewer.libraryFileOnDisk else { return }
        viewer.goToSetOnDisk(file)
    }

    func analyzeCollection(_ folder: URL? = nil) {
        guard let thumbnails, let viewer = registry.current else { return }
        library.handle(folder == nil ? 1 : 5, viewer: viewer, store: thumbnails, folder: folder)
    }

    @objc func libraryCommand(_ sender: NSMenuItem) {
        guard let thumbnails, let viewer = registry.current else { return }
        if sender.tag == 6 {
            guard let folder = viewer.libraryFolder, folder.isFileURL else { return }
            library.handle(5, viewer: viewer, store: thumbnails, folder: folder)
        } else {
            library.handle(sender.tag, viewer: viewer, store: thumbnails)
        }
    }

    @objc func openDocument(_ sender: Any?) {
        if let viewer = registry.current, viewer.missionSessions != nil {
            viewer.chooseMissionItem()
            return
        }
        let panel = ViewerWindowController.makeOpenPanel()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        registry.open(.file(url))
    }

    /// File › Open in New Tab… / Open in New Window… while the key window is not a viewer (Settings), the same way as
    /// New Tab: a viewer's own come first in its responder chain.
    @objc func openInNewTab(_ sender: Any?) { openPicked(force: .tab) }
    @objc func openInNewWindow(_ sender: Any?) { openPicked(force: .window) }

    private func openPicked(force: OpenForce) {
        if let viewer = registry.current, viewer.missionSessions != nil {
            viewer.chooseMissionItem(force: force)
            return
        }
        let panel = ViewerWindowController.makeOpenPanel()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        registry.open(.file(url), force: force)
    }

    /// File › Home (⇧⌘H) while the key window is not a viewer (Settings): Home in the current viewer tab.
    @objc func showHomeScreen(_ sender: Any?) { registry.current?.showHome() }

    /// File › Clear Recent: every Recent card goes (Home spec §2.3); a Home on screen shows it at once.
    @objc func clearRecent(_ sender: Any?) {
        recent?.hideAll()
        for controller in registry.controllers where controller.isShowingRecent {
            controller.showHome(tab: .recent)
        }
    }

    /// Window › Next Tab (⌘⇧]) and Previous Tab (⌘⇧[): the key window's tab group, as ⌃Tab / ⌃⇧Tab.
    @objc func showNextTab(_ sender: Any?) {
        _ = registry.tabKey(.next)
    }
    @objc func showPreviousTab(_ sender: Any?) {
        _ = registry.tabKey(.previous)
    }

    @objc func showTabOverview(_ sender: Any?) { registry.showTabOverview() }

    #if DEBUG
    static func checkTabOverviewMenuRoute() -> Bool {
        let oldDelegate = NSApp.delegate
        let oldWindows = NSApp.windowsMenu
        let oldHelp = NSApp.helpMenu
        let delegate = AppDelegate()
        NSApp.delegate = delegate
        defer {
            NSApp.delegate = oldDelegate
            NSApp.windowsMenu = oldWindows
            NSApp.helpMenu = oldHelp
        }
        let menu = makeMainMenu(pluginMenu: NSMenu())
        let action = #selector(showTabOverview(_:))
        guard let item = menu.item(withTitle: "Window")?.submenu?.items.first(where: { $0.action == action }) else {
            return false
        }
        return NSApp.sendAction(action, to: item.target, from: item)
    }

    static func sendBenchCloseTabMenuShortcut(in window: NSWindow) async -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeKey()
        let deadline = ContinuousClock.now + .seconds(2)
        while NSApp.keyWindow !== window && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        guard NSApp.keyWindow === window,
              let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                          timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                          characters: "w", charactersIgnoringModifiers: "w",
                                          isARepeat: false, keyCode: 13) else { return false }
        let oldDelegate = NSApp.delegate
        let oldMain = NSApp.mainMenu
        let oldWindows = NSApp.windowsMenu
        let oldHelp = NSApp.helpMenu
        let delegate = AppDelegate()
        NSApp.delegate = delegate
        defer {
            NSApp.delegate = oldDelegate
            NSApp.mainMenu = oldMain
            NSApp.windowsMenu = oldWindows
            NSApp.helpMenu = oldHelp
        }
        let menu = makeMainMenu(pluginMenu: NSMenu())
        NSApp.mainMenu = menu
        return withExtendedLifetime(delegate) { menu.performKeyEquivalent(with: event) }
    }
    #endif

    /// File › New Tab (⌘T) while the key window is not a viewer (Settings): a tab in the current viewer's window. A
    /// viewer's own `newWindowForTab` comes first in its responder chain.
    @objc func newWindowForTab(_ sender: Any?) { registry.newTab() }

    /// File › New Window (⌘N), the same way.
    @objc func newViewerWindow(_ sender: Any?) { registry.newWindow() }

    /// Reveal each archive once, even when several of its members are selected.
    @objc func showInFinder(_ sender: Any?) {
        guard let urls = registry.current?.fileMenuURLs, !urls.isEmpty else { return }
        var seen = Set<URL>()
        let items = urls.map { ArchivePath.split($0)?.archive ?? $0 }.filter { seen.insert($0).inserted }
        NSWorkspace.shared.activateFileViewerSelecting(items)
    }

    @objc func copyPath(_ sender: Any?) {
        guard let urls = registry.current?.fileMenuURLs, !urls.isEmpty else { return }
        let text = urls.map(ArchivePath.copyText).joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Loupe › About Loupe: the standard panel naming the build (BuildInfo), its credits selectable to copy.
    @objc func showAbout(_ sender: Any?) {
        let build = BuildInfo(info: Bundle.main.infoDictionary ?? [:])
        let credits = NSAttributedString(string: build.credits, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular),
            .foregroundColor: NSColor.labelColor,
        ])
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationVersion: build.version, .version: build.short, .credits: credits,
        ])
        NSApp.activate()
    }

    /// Loupe › Settings… (⌘,): the settings window, made with its store on the first call.
    @objc func showSettings(_ sender: Any?) {
        openSettings(page: nil)
    }

    @objc private func showFileAssociations(_ sender: Any?) {
        openSettings(page: "file-associations")
    }

    func openSettings(page: String?) {
        let settings = Settings.shared
        if settingsStore == nil {
            settingsStore = ConfigSettingsStore(
                fileURL: settings.fileURL, current: { Settings.shared.config }, reload: { Settings.shared.reload() },
                folder: { [weak self] in self?.settingsFolder() },
                // `clear` announces itself (`.folderSettingsChanged`, Settings.folderSettings).
                clearFolder: { [weak self] key, url in self?.folderSettings?.clear([key], for: url) },
                folderValues: { [weak self] url in self?.folderSettings?.values(for: url) ?? [:] },
                editFolder: { [weak self] key, value, url in
                    guard let folders = self?.folderSettings else { return }
                    if key == "deband" || key == "grain" || key == "photo-transition" {
                        let previous = folders.values(for: url)[key] ?? Settings.shared.config.text(forKey: key)
                        folders.setEffectMode(key, value, remembering: previous, for: url)
                    } else { folders.set(key, value, for: url) }
                }, editFile: { settings.editConfigFile($0) })
            observeFolderNotes()
        }
        guard let store = settingsStore else { return }
        settings.settingsStore = store
        let context = SettingsPanelContext(configURL: settings.fileURL, inputURL: settings.inputFileURL,
                                           iconChoices: { Settings.appIconChoices() },
                                           iconChoice: { Settings.appIconChoice($0) }, iconFolder: Settings.userIcons,
                                           translateKey: { KeyboardLayout.translate(keyCode: $0, shift: $1) },
                                           inputFileText: { Settings.shared.inputText },
                                           applyInputText: { Settings.shared.adoptInputText($0) },
                                           menuRows: { MenuShortcuts.rows() },
                                           catalogDirectory: Self.thumbnailDirectory,
                                           clearThumbnails: { [weak self] in
                                               await self?.confirmAndClearThumbnails() ?? false
                                           }, showPlaybackExtensions: { PlaybackExtensionSettings.show() })
        store.folderContextDidChange()
        SettingsPanel.show(store: store, context: context, page: page)
    }

    private func showConfigWriteFailure(_ keys: [String], error: Error) {
        guard !isTerminating else { return }
        if let window = NSApp.keyWindow, !(window.windowController is ViewerWindowController), window.attachedSheet == nil {
            let alert = NSAlert(error: error)
            alert.messageText = "Could not save loupe.conf"
            alert.informativeText = keys.joined(separator: ", ") + "\n" + error.localizedDescription
            alert.beginSheetModal(for: window)
        } else {
            registry.current?.showConfigWriteFailure()
        }
    }

    private func retrySettingsWritesAtQuit(_ keys: [String], error: Error) async -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Could not save loupe.conf"
        alert.informativeText = keys.joined(separator: ", ") + "\n" + error.localizedDescription
        alert.addButton(withTitle: "Retry")
        alert.addButton(withTitle: "Quit Without Saving")
        if let window = NSApp.keyWindow, window.attachedSheet == nil {
            return await withCheckedContinuation { result in
                alert.beginSheetModal(for: window) { response in
                    result.resume(returning: response != .alertSecondButtonReturn)
                }
            }
        }
        return alert.runModal() != .alertSecondButtonReturn
    }

    /// The settings window's folder (spec §4.3): the viewer's folder and what it records for itself (an ancestor's
    /// values are not this folder's, and «Use Default» could not drop them); nil before the first photo.
    private func settingsFolder() -> (url: URL, values: [String: String])? {
        guard let folderSettings, let folder = registry.current?.currentFolder else { return nil }
        return (url: folder, values: folderSettings.ownValues(for: folder))
    }

    /// The folder notes follow the viewer's folder, its values and the window in front. Made with the settings
    /// window, never at launch.
    private func observeFolderNotes() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [.folderSettingsChanged, .viewerFolderChanged, NSWindow.didBecomeMainNotification,
                                          NSWindow.didBecomeKeyNotification]
        for name in names {
            folderNoteObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.settingsStore?.folderContextDidChange()
                    SettingsPanel.refreshFolderOverrides()
                }
            })
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(cleanUpThumbnails(_:)) {
            return thumbnails != nil && registry.current != nil && !catalogMaintenance.running && Settings.shared.config.thumbCacheBytes > 0
        }
        if item.action == #selector(showLibraryMatches(_:)) { return registry.current?.matchContext != nil }
        if item.action == #selector(goToSetOnDisk(_:)) { return registry.current?.libraryFileOnDisk != nil }
        if item.action == #selector(libraryCommand(_:)) {
            if item.tag == 6 {
                let folder = registry.current?.libraryFolder
                item.title = folder?.isFileURL == true
                    ? "Reanalyze “" + (folder?.lastPathComponent ?? "") + "”" : "Reanalyze Current Folder"
                return folder?.isFileURL == true && library.validate(item)
            }
            return registry.current != nil && library.validate(item)
        }
        if item.action == #selector(showInFinder(_:)) || item.action == #selector(copyPath(_:)) {
            return registry.current?.hasFileMenuTarget == true
        }
        if item.action == #selector(closeTab(_:)) {
            if let window = NSApp.keyWindow, let viewer = window.windowController as? ViewerWindowController,
               let allowed = viewer.registry?.canCloseFocusedTabInOverview(in: window) { return allowed }
            if let viewer = NSApp.keyWindow?.windowController as? ViewerWindowController,
               let tabs = viewer.missionSessions, tabs.current.pinned { return false }
            let action = #selector(NSWindow.performClose(_:))
            let nativeItem = NSMenuItem(title: item.title, action: action, keyEquivalent: item.keyEquivalent)
            guard let target = NSApp.target(forAction: action, to: nil, from: nativeItem) else { return false }
            return (target as? NSMenuItemValidation)?.validateMenuItem(nativeItem) ?? true
        }
        if item.action == #selector(reopenClosedTab(_:)) { return registry.canReopenTab }
        if item.action == #selector(showTabOverview(_:)) { return registry.canShowTabOverview }
        if item.action == #selector(showNextTab(_:)) || item.action == #selector(showPreviousTab(_:)) {
            if let viewer = NSApp.keyWindow?.windowController as? ViewerWindowController,
               let tabs = viewer.missionSessions { return tabs.tabs.count > 1 && !viewer.isTabOverviewVisible }
            return false
        }
        return true
    }

    @objc func cleanUpThumbnails(_ sender: Any?) {
        guard let thumbnails, let window = registry.current?.window else { return }
        catalogMaintenance.run(store: thumbnails, window: window)
    }

    /// File › Clear Thumbnail Cache…: after a confirmation, every thumbnail goes (the open folders' are made again).
    @objc func clearThumbnailCache(_ sender: Any?) {
        Task { await confirmAndClearThumbnails() }
    }

    /// The menu's and Settings › Performance › Catalog's: false when there is no store or the user cancelled.
    func confirmAndClearThumbnails() async -> Bool {
        guard let thumbnails else { return false }
        let alert = NSAlert()
        alert.messageText = "Clear the thumbnail cache?"
        alert.informativeText = "All thumbnails are deleted. Those of the open folders are made again in the background."
        alert.addButton(withTitle: "Clear")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        DebugLog.log("thumbnails: clear")
        await thumbnails.clear()
        NotificationCenter.default.post(name: .thumbnailsCleared, object: nil)
        return true
    }

    /// An input.conf edit (read again on activation) moves the menus' keys: an item shows its action's new first key,
    /// or none when the file left it without one.
    private func observeSettings() {
        let center = NotificationCenter.default
        observedShowBlurry = Settings.shared.config.showBlurry
        settingsObserver = center.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let store = self.thumbnails, !UserDefaults.standard.bool(forKey: "DisablePassiveLibrary") {
                    let detector = Settings.shared.config.detectorSetup
                    Task {
                        if detector.detects || LibraryCommands.usesPreviewWorker {
                            await store.enablePassiveLibrary(LibraryCommands.passiveClassifier,
                                providers: LibraryCommands.providers, detector: detector, priority: LibraryCommands.priorityPreview, cropQuality: MissionWorkspace.contextEditorEnabled, analyzeDirector: MissionWorkspace.contextEditorEnabled)
                        } else { await store.disablePassiveLibrary() }
                    }
                }
                let updatedShowBlurry = Settings.shared.config.showBlurry
                if updatedShowBlurry != self.observedShowBlurry {
                    self.observedShowBlurry = updatedShowBlurry
                    // A photo waiting to be sharp enough may qualify under the new rule.
                    self.registry.controllers.forEach { $0.session.refresh() }
                }
                self.divertMouseInputs()
                self.refreshStashItem()
                self.registry.controllers.forEach { $0.stashSettingsChanged() }
                guard let menu = NSApp.mainMenu, Settings.shared.inputMap != self.menuInputMap else { return }
                self.menuInputMap = Settings.shared.inputMap
                NSMenuItem.refreshShownKeys(in: menu)
            }
        }
    }

    // MARK: Logitech mouse (M4c spec §3.1, §5)

    /// The mouse after the window is up (MouseService is asked off the launch path): the bound `MX_*` buttons and, with
    /// a `+MX_THUMB` binding, the thumb wheel diverted while Loupe is in front (the service decides), the side buttons
    /// watched or taken by `mx-side-buttons` (§12.1), their events into `MouseButtons`, and the mouse as
    /// `MouseHaptics`' player. No service or no mouse: nothing arrives, nothing fails. The mouse's own settings (haptic
    /// strength, panel force) are the service's.
    private func startMouseClient() {
        let client = MouseClient()
        mouseClient = client
        client.onPointingProfile = { [weak self] _ in self?.registry.current?.refreshTrackball() }
        MouseButtons.shared.heardSideButtons = { [weak client] in client?.watchedControls ?? [] }
        client.observeControls { control, pressed, time in Self.button(control, pressed: pressed, at: time) }
        client.onThumbWheel = { [weak client] delta, touching, phase, time in
            Self.thumbWheel(delta: delta, touching: touching, phase: phase,
                            stepsPerRevolution: client?.device.thumbWheelStepsPerRevolution, at: time)
        }
        client.onAvailability = { DebugLog.log("mx MouseService \($0 ? "connected" : "not available")") }
        divertMouseInputs()
        client.start()
        MouseHaptics.shared.player = MouseServiceHapticPlayer(client: client)
    }

    /// Diverts what the layout binds, plus the side buttons with `mx-side-buttons=take`, and watches them with `watch`
    /// (M4c spec §12.1), when that changed since the last call (a reload of input.conf or loupe.conf).
    private func divertMouseInputs() {
        guard let mouseClient else { return }
        let map = Settings.shared.inputMap
        let side = Settings.shared.config.mxSideButtons
        let wanted = (controls: map.divertedControls.union(side.divertedControls), watched: side.watchedControls,
                      thumbWheel: map.wantsThumbWheel || Settings.shared.config.thumbWheelZoom)
        if let divertedInputs, divertedInputs == wanted { return }
        divertedInputs = wanted
        DebugLog.log("mx divert \(wanted.controls.map(\.rawValue).sorted()) watch \(wanted.watched.map(\.rawValue).sorted()) "
                     + "thumb wheel \(wanted.thumbWheel)")
        mouseClient.wantControls(divert: wanted.controls, watch: wanted.watched, thumbWheel: wanted.thumbWheel)
    }

    /// A button by its control ID goes to `MouseButtons` like an AppKit button; an unknown ID is ignored. A watched
    /// side button (`mx-side-buttons=watch`) comes the same way as a diverted one, through `AppKitButtonFilter`. Times
    /// are the service's, on NSEvent's clock (`systemUptime`).
    private static func button(_ control: PointerControl, pressed: Bool, at time: TimeInterval) {
        guard !keyWindowShowsTabOverview else { return }
        DebugLog.log("mx \(pressed ? "pressed" : "released") \(control)")
        guard let b = MouseButton(control: control) else { return }
        guard pressed else {
            MouseButtons.shared.mouseRelease(b, at: time)
            return
        }
        // Watched, not taken: the system delivers it too (only the side buttons, with `mx-side-buttons=watch`).
        let watched = Settings.shared.config.mxSideButtons == .watch && SideButtonsMode.watch.watchedControls.contains(control)
        MouseButtons.shared.mousePress(b, at: time, watched: watched)
    }

    /// The thumb wheel: a held button's binding first, else (`thumb-wheel-zoom`) the key window's zoom, or on Home the
    /// card size. The turn size comes with the mouse's description; a step without it (which should not happen) cannot
    /// be scaled to `input.conf`'s steps and is dropped.
    private static func thumbWheel(delta: Int, touching: Bool, phase: ThumbPhase,
                                   stepsPerRevolution: Int?, at time: TimeInterval) {
        guard !keyWindowShowsTabOverview else { return }
        DebugLog.log("mx thumb wheel \(delta) touching \(touching) \(phase) per turn \(stepsPerRevolution ?? 0)")
        guard let perTurn = stepsPerRevolution,
              !MouseButtons.shared.thumbWheel(delta: delta, stepsPerRevolution: perTurn),
              Settings.shared.config.thumbWheelZoom else { return }
        if let controller = NSApp.keyWindow?.windowController as? ViewerWindowController, controller.isShowingHome {
            controller.homeThumbWheel(delta: delta, stepsPerRevolution: perTurn)
        }
        if let pdf = (NSApp.keyWindow?.windowController as? ViewerWindowController)?.pdfReader {
            pdf.pointer.thumbWheel(delta: delta, perTurn: perTurn, began: phase == .began, ended: phase == .ended, at: time)
            return
        }
        MouseButtons.shared.target()?.thumbWheelZoom(delta: delta, stepsPerRevolution: perTurn,
                                                     began: phase == .began, ended: phase == .ended, at: time)
    }


    private static var keyWindowShowsTabOverview: Bool {
        (NSApp.keyWindow?.windowController as? ViewerWindowController)?.isTabOverviewVisible == true
    }

    /// File › Stash Library's tag, to find it again (`refreshStashItem`).
    private static let stashItemTag = 0x5354

    /// File › Stash Library shows only with `stash-url`.
    private func refreshStashItem() {
        let item = NSApp.mainMenu?.items.lazy.compactMap { $0.submenu?.item(withTag: Self.stashItemTag) }.first
        item?.isHidden = Settings.shared.config.stashURL == nil
    }

    private static func makeMainMenu(pluginMenu: NSMenu) -> MainMenu {
        let main = MainMenu()

        let app = NSMenu(title: "Loupe")
        app.addItem(withTitle: "About Loupe", action: #selector(showAbout(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Settings…", action: #selector(showSettings(_:)), keyEquivalent: ",")
        app.addItem(withTitle: "Make Loupe Default for…", action: #selector(showFileAssociations(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Loupe", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit Loupe", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(submenu: app, title: "Loupe")

        let file = NSMenu(title: "File")
        file.addItem(withTitle: "New Window", action: #selector(newViewerWindow(_:)), keyEquivalent: "n")
        // The standard selector: the tab bar's + sends it too.
        file.addItem(withTitle: "New Tab", action: #selector(newWindowForTab(_:)), keyEquivalent: "t")
        file.addItem(withTitle: "Open…", action: #selector(openDocument(_:)), keyEquivalent: "o")
        let people = file.addItem(withTitle: "Collections…", action: #selector(libraryCommand(_:)), keyEquivalent: "k")
        people.keyEquivalentModifierMask = [.command, .option]
        people.tag = 4
        file.addItem(withTitle: "Photo & Set Labels…", action: #selector(showLibraryMatches(_:)), keyEquivalent: "k")
        file.addItem(withTitle: "Go to Set on Disk", action: #selector(goToSetOnDisk(_:)), keyEquivalent: "r")
            .keyEquivalentModifierMask = [.option, .command]
        let indexing = NSMenu(title: "Indexing")
        file.addItem(submenu: indexing, title: indexing.title)
        func indexCommand(_ title: String, tag: Int) {
            indexing.addItem(withTitle: title, action: #selector(libraryCommand(_:)), keyEquivalent: "").tag = tag
        }
        indexCommand("Index Folders or Archives…", tag: 1)
        if LibraryCommands.analyzer != nil { indexCommand("Reanalyze Current Folder", tag: 6) }
        indexCommand("Stop Indexing", tag: 3)
        indexing.addItem(.separator())
        indexCommand("Search Objects…", tag: 0)
        indexCommand("Import Classifier Results…", tag: 2)
        file.addItem(withTitle: "Open in New Tab…", action: #selector(openInNewTab(_:)), keyEquivalent: "o")
            .keyEquivalentModifierMask = [.command, .option]
        file.addItem(withTitle: "Open in New Window…", action: #selector(openInNewWindow(_:)), keyEquivalent: "o")
            .keyEquivalentModifierMask = [.command, .shift]
        file.addItem(withTitle: "Show in Finder", action: #selector(showInFinder(_:)), keyEquivalent: "r")
        file.addItem(withTitle: "Copy Path", action: #selector(copyPath(_:)), keyEquivalent: "c")
            .keyEquivalentModifierMask = [.command, .option]
        file.addItem(.separator())
        file.addItem(withTitle: "Compare Selected Photos", action: #selector(ViewerWindowController.compareSelectedPhotos(_:)),
                     keyEquivalent: "")
        file.addItem(withTitle: "Select for Comparison", action: #selector(ViewerWindowController.selectForComparison(_:)),
                     keyEquivalent: "")
        file.addItem(withTitle: "Compare with Selected Photo", action: #selector(ViewerWindowController.compareWithSelectedPhoto(_:)),
                     keyEquivalent: "")
        file.addItem(withTitle: "Batch Upscale", action: #selector(ViewerWindowController.batchUpscaleFileViewItems(_:)),
                     keyEquivalent: "")
        file.addItem(withTitle: "Cancel Batch Upscale", action: #selector(ViewerWindowController.cancelBatchUpscale(_:)),
                     keyEquivalent: "")
        file.addItem(.separator())
        // A viewer's own `showHomeScreen` comes first in its responder chain.
        file.addItem(withTitle: "Home", action: #selector(showHomeScreen(_:)), keyEquivalent: "h")
            .keyEquivalentModifierMask = [.command, .shift]
        // Retitled Show Sidebar while it is hidden; on Home only.
        file.addItem(withTitle: "Hide Sidebar", action: #selector(ViewerWindowController.toggleHomeSidebar(_:)),
                     keyEquivalent: "s").keyEquivalentModifierMask = [.control, .command]
        // Retitled Show Path Bar while it is hidden; on Home only, Finder's key.
        file.addItem(withTitle: "Hide Path Bar", action: #selector(ViewerWindowController.toggleHomePathBar(_:)),
                     keyEquivalent: "p").keyEquivalentModifierMask = [.option, .command]
        // Retitled Back to Recent / Back to Stash (ViewerWindowController validates it); in Stash's page ⌘[ is the page's.
        file.addItem(withTitle: "Back", action: #selector(ViewerWindowController.goBack(_:)), keyEquivalent: "[")
        file.addItem(withTitle: "Save Web Image Original", action: #selector(ViewerWindowController.saveWebImage(_:)), keyEquivalent: "")
        file.addItem(withTitle: "Open Web Image Source Page", action: #selector(ViewerWindowController.openWebImageSource(_:)), keyEquivalent: "")
        file.addItem(withTitle: "Retry Web Image Results", action: #selector(ViewerWindowController.retryWebImageResults(_:)), keyEquivalent: "")
        file.addItem(submenu: pluginMenu, title: pluginMenu.title)
        file.addItem(withTitle: "Clear Recent", action: #selector(clearRecent(_:)), keyEquivalent: "")
        // Home's own keys (⌘= / ⌘− / ⌘0, ⌘ + wheel, pinch, the MX side wheel); listed here to be found in Help.
        file.addItem(withTitle: "Larger Cards", action: #selector(ViewerWindowController.largerCards(_:)), keyEquivalent: "")
        file.addItem(withTitle: "Smaller Cards", action: #selector(ViewerWindowController.smallerCards(_:)), keyEquivalent: "")
        file.addItem(withTitle: "Default Card Size", action: #selector(ViewerWindowController.defaultCardSize(_:)),
                     keyEquivalent: "")
        file.addItem(withTitle: "Save Session As…", action: #selector(ViewerWindowController.saveSessionAs(_:)),
                     keyEquivalent: "")
        file.addItem(.separator())
        file.addItem(withTitle: "Catalog Maintenance…", action: #selector(cleanUpThumbnails(_:)), keyEquivalent: "")
        file.addItem(withTitle: "Clear Thumbnail Cache…", action: #selector(clearThumbnailCache(_:)), keyEquivalent: "")
        file.addItem(.separator())
        // Shown only with `stash-url` (`refreshStashItem`).
        let stash = file.addItem(withTitle: "Stash Library", action: #selector(ViewerWindowController.showStashLibrary(_:)),
                                 keyEquivalent: "l")
        stash.keyEquivalentModifierMask = [.command, .shift]
        stash.tag = stashItemTag
        file.addItem(.separator())
        // ⌘W closes the tab, ⇧⌘W the window with all its tabs, ⇧⌘T brings the last closed tab back, as in a browser.
        file.addItem(withTitle: "Close Tab", action: #selector(closeTab(_:)), keyEquivalent: "w")
        file.addItem(withTitle: "Close Window", action: #selector(ViewerWindowController.closeWindow(_:)), keyEquivalent: "w")
            .keyEquivalentModifierMask = [.command, .shift]
        file.addItem(withTitle: "Reopen Closed Tab", action: #selector(reopenClosedTab(_:)), keyEquivalent: "t")
            .keyEquivalentModifierMask = [.command, .shift]
        main.addItem(submenu: file, title: "File")

        // The first responder routes text editing and File View clipboard actions.
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Move Items Here", action: #selector(ViewerWindowController.moveFileViewItemsHere(_:)),
                     keyEquivalent: "v").keyEquivalentModifierMask = [.command, .option]
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Move to Trash", action: #selector(ViewerWindowController.trashFileViewItems(_:)),
                     keyEquivalent: "\u{8}")
        main.addItem(submenu: edit, title: "Edit")
        main.editMenu = edit

        let view = NSMenu(title: "View")
        let appearance = MissionToolbarMenu.shared.make()
        view.addItem(withTitle: appearance.title, action: nil, keyEquivalent: "").submenu = appearance
        if FolderShell67.enabled {
            let text = GridTextMenu.shared.make()
            view.addItem(withTitle: text.title, action: nil, keyEquivalent: "").submenu = text
        }
        view.addItem(.separator())
        let slots = NSMenu(title: "Slots")
        for (title, selector, key) in [("Left Slot", #selector(ViewerWindowController.toggleLeftSlot(_:)), "\u{f702}"),
                                       ("Right Slot", #selector(ViewerWindowController.toggleRightSlot(_:)), "\u{f703}"),
                                       ("Bottom Slot", #selector(ViewerWindowController.toggleBottomSlot(_:)), "\u{f701}")] {
            let item = slots.addItem(withTitle: title, action: selector, keyEquivalent: key)
            item.keyEquivalentModifierMask = [.control, .command]
        }
        view.addItem(submenu: slots, title: "Slots")

        // How Home's browser draws a folder's folders and archives (folder cards spec): ⌥⌘1–⌥⌘3 (`CardStyleKeys`; ⌘
        // digits are the tabs'), on Home on a folder only, checked at its style (ViewerWindowController validates
        // them; `CardStyleMenuReset` unchecks them where no viewer answers). Elsewhere `MainMenu` lets the keys go on.
        for (index, title) in ["Folder Posters", "Folder Cards", "Folder List"].enumerated() {
            let item = view.addItem(withTitle: title, action: #selector(ViewerWindowController.chooseCardStyle(_:)),
                                    keyEquivalent: String(index + 1))
            item.keyEquivalentModifierMask = [.option, .command]
            item.tag = index
        }
        view.delegate = CardStyleMenuReset.shared
        // The toolbar pill's popover for the key window's Home (thumbs-ahead spec): also there while a narrow window
        // hides the pill; off with nothing being prepared.
        view.addItem(withTitle: "Thumbnails…", action: #selector(ViewerWindowController.showThumbsProgress(_:)),
                     keyEquivalent: "")
        view.addItem(.separator())
        // AppKit retitles this item "Exit Full Screen" while the window is in full screen.
        let fullScreen = view.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullScreen.keyEquivalentModifierMask = [.control, .command]
        view.addItem(.separator())
        let toolbar = view.addItem(withTitle: "Toggle Toolbar", action: #selector(ViewerWindowController.toggleViewerToolbar(_:)),
                                   keyEquivalent: "t")
        toolbar.keyEquivalentModifierMask = [.option, .command]
        // The same pin as `T` in the viewer, whose key it shows; the checkmark is the pin (ViewerWindowController
        // validates it). `F` toggles full screen in the viewer too; the item shows the macOS-standard key.
        let strip = view.addItem(withTitle: "Thumbnail Strip", action: #selector(ViewerWindowController.toggleThumbnailStrip(_:)),
                                 keyEquivalent: "")
        strip.showKey(of: .toggleStrip)
        // The same as `⇧T`, whose key it shows: beside ↔ over, written to loupe.conf; checked while `beside`.
        let placement = view.addItem(withTitle: "Strip Beside the Photo",
                                     action: #selector(ViewerWindowController.toggleStripPlacement(_:)), keyEquivalent: "")
        placement.showKey(of: .toggleStripPlacement)
        // The same as `I`, whose key it shows; the checkmark reflects the status card's visibility.
        let stats = view.addItem(withTitle: "Image Status", action: #selector(ViewerWindowController.toggleStatsBar(_:)),
                                 keyEquivalent: "")
        stats.showKey(of: .cycleStats)
        // Retitled Hide Info while the panel is open (ViewerWindowController validates it).
        view.addItem(withTitle: "Show Info", action: #selector(ViewerWindowController.toggleInfoPanel(_:)), keyEquivalent: "i")
        // The same as `⇧G`, whose key it shows; checked while this window shows what Vision found.
        let subjects = view.addItem(withTitle: "Show Subjects", action: #selector(ViewerWindowController.toggleSubjects(_:)),
                                    keyEquivalent: "")
        subjects.showKey(of: .toggleSubjects)
        view.addItem(.viewerKey("Toggle Photo Transitions", .togglePhotoTransition))
        view.addItem(.viewerKey("Save Photo Transitions as Default", .savePhotoTransition))
        view.addItem(withTitle: "Preview Cinematic Motion",
                     action: #selector(ViewerWindowController.previewCinematicMotion(_:)), keyEquivalent: "")
        if MissionWorkspace.contextEditorEnabled {
            view.addItem(withTitle: "Director Inspector", action: #selector(ViewerWindowController.inspectDirector(_:)), keyEquivalent: "")
            view.addItem(withTitle: "More Like This…", action: #selector(ViewerWindowController.moreLikeThis(_:)), keyEquivalent: "")
        }
        let photoShow = NSMenu(title: "Photo Slideshow")
        photoShow.addItem(withTitle: "Play", action: #selector(ViewerWindowController.playPhotoShow(_:)), keyEquivalent: "")
        photoShow.addItem(withTitle: "Pause", action: #selector(ViewerWindowController.pausePhotoShow(_:)), keyEquivalent: "")
        photoShow.addItem(withTitle: "Stop", action: #selector(ViewerWindowController.stopPhotoShow(_:)), keyEquivalent: "")
        view.addItem(submenu: photoShow, title: photoShow.title)
        // The Dock icon picker (Settings), the same choices as the settings window's `app-icon` pop-up.
        let icon = view.addItem(withTitle: "App Icon…", action: #selector(Settings.showIconPicker(_:)), keyEquivalent: "i")
        icon.keyEquivalentModifierMask = [.control, .option, .command]
        icon.target = Settings.shared
        // The session's mode in every window, checked (Settings); `P` is its Next Mode item, `⇧P` the item below.
        view.addItem(submenu: Settings.shared.makePanIndicatorsMenu(), title: "Pan Indicators")
        view.addItem(.viewerKey("Save Pan Indicators as Default", .savePanIndicators))
        view.addItem(.separator())
        // Two pages (spread spec 2026-10-23): the same as `D` and `⌥D`, whose keys they show, checked at the window's
        // folder values (ViewerWindowController validates them); Right to Left has no key and writes the folder's
        // `spread-direction`; `⇧D` saves.
        let spread = view.addItem(withTitle: "Two Pages", action: #selector(ViewerWindowController.toggleTwoPages(_:)),
                                  keyEquivalent: "")
        spread.showKey(of: .toggleSpread)
        let shift = view.addItem(withTitle: "Shift Pages", action: #selector(ViewerWindowController.toggleShiftPages(_:)),
                                 keyEquivalent: "")
        shift.showKey(of: .shiftSpread)
        view.addItem(withTitle: "Right to Left", action: #selector(ViewerWindowController.toggleRightToLeft(_:)),
                     keyEquivalent: "")
        view.addItem(withTitle: "Landscape Pages Alone",
                     action: #selector(ViewerWindowController.toggleLandscapeAlone(_:)), keyEquivalent: "")
        view.addItem(.viewerKey("Save Two Pages as Default", .saveSpread))
        let navigation = NSMenu(title: "Photo Navigation")
        for (title, action) in [
            ("Next Unseen Photo", KeyAction.nextUnseen), ("Previous Unseen Photo", .previousUnseen),
            ("First Unseen Photo", .firstUnseen), ("Next Reading Screen", .nextReadingScreen),
            ("Previous Reading Screen", .previousReadingScreen), ("Skip to Next File", .skipReadingFile),
            ("Skip to Previous File", .skipReadingFileBack),
        ] {
            let item = NSMenuItem.viewerKey(title, action)
            item.action = #selector(ViewerWindowController.performPhotoNavigation(_:))
            navigation.addItem(item)
        }
        navigation.addItem(.separator())
        navigation.addItem(withTitle: "Center Next Subject", action: #selector(ViewerWindowController.centerPanSubject(_:)),
                           keyEquivalent: "").tag = 1
        navigation.addItem(withTitle: "Center Previous Subject", action: #selector(ViewerWindowController.centerPanSubject(_:)),
                           keyEquivalent: "").tag = -1
        let finePan = NSMenu(title: "Pan One Point")
        for (index, direction) in ["Left", "Right", "Up", "Down"].enumerated() {
            finePan.addItem(withTitle: direction, action: #selector(ViewerWindowController.panSubjectOnePoint(_:)),
                           keyEquivalent: "").tag = index
        }
        navigation.addItem(submenu: finePan, title: finePan.title)
        view.addItem(submenu: navigation, title: navigation.title)
        main.addItem(submenu: view, title: "View")

        main.addItem(submenu: Settings.shared.makeZoomMenu(), title: "Zoom")
        main.addItem(submenu: Settings.shared.makeScalingMenu(), title: "Scaling")
        main.addItem(submenu: Settings.shared.makeColourMenu(), title: "Colour")

        // AppKit supplies the window list; the tab commands operate on logical sessions.
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        window.addItem(.separator())
        // `}` / `{` with ⌘ match the shifted bracket keys used for tab navigation.
        window.addItem(withTitle: "Next Tab", action: #selector(showNextTab(_:)), keyEquivalent: "}")
        window.addItem(withTitle: "Previous Tab", action: #selector(showPreviousTab(_:)), keyEquivalent: "{")
        let overview = window.addItem(withTitle: "Tab Overview…", action: #selector(showTabOverview(_:)),
                                      keyEquivalent: "")
        overview.showKey(of: .showTabOverview)
        window.addItem(.separator())
        main.addItem(submenu: window, title: "Window")
        NSApp.windowsMenu = window

        // macOS puts its search over every menu item at the top of the help menu.
        let help = NSMenu(title: "Help")
        help.addItem(.viewerKey("Keyboard Shortcuts", .cheatSheet))
        main.addItem(submenu: help, title: "Help")
        NSApp.helpMenu = help

        return main
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if let main = NSApp.mainMenu as? MainMenu, menu === main.editMenu {
            main.updateEditTargets()
            return
        }
        guard menu === pluginMenu else { return }
        menu.removeAllItems()
        let actions = registry.current?.slotPluginActions() ?? []
        let plugin = MissionWorkspace.directorPlugin
        if plugin.available {
            let requested = plugin.requested(in: .standard)
            let title = requested == plugin.enabled ? "Director" : "Director (Restart Required)"
            let item = menu.addItem(withTitle: title, action: #selector(toggleDirectorPlugin(_:)), keyEquivalent: "")
            item.state = requested ? .on : .off
            item.target = self
            if !actions.isEmpty { menu.addItem(.separator()) }
        }
        for action in actions {
            let item = menu.addItem(withTitle: action.label, action: #selector(runSlotPluginAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = action.id
        }
        if menu.items.isEmpty {
            let item = NSMenuItem(title: "No Plugin Actions", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
    }

    @objc private func toggleDirectorPlugin(_ sender: NSMenuItem) {
        let plugin = MissionWorkspace.directorPlugin
        let enable = !plugin.requested(in: .standard)
        plugin.setRequested(enable, in: .standard)
        guard enable != plugin.enabled else { return }
        let alert = NSAlert()
        alert.messageText = enable ? "Director will turn on next time you open Loupe." : "Director will turn off next time you open Loupe."
        alert.informativeText = "Your viewing profiles and settings stay on this Mac."
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    @objc private func runSlotPluginAction(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        registry.current?.invokeSlotPluginAction(id)
    }

}

/// The menu bar admits ⌘/⌃ shortcuts and explicit ⌥1/⌥2 crop commands. Other items (Hide, Quit, Open…, Show in Finder, Close,
/// Enter Full Screen, Show Info) carries one, and the plain keys the View, Zoom, Scaling and Colour items show (`T`, `S`,
/// `0`, …) are the viewer's, which it claims before the menu is asked (`ViewerView.performKeyEquivalent`). Declining
/// them here keeps them typing in any other key window: the modal Open panel's search field and Go To Folder sheet would
/// otherwise lose `t`, `i` or `?` to a View item (a matching item takes the key even when disabled). The Zoom, Scaling
/// and Colour menus also decline them through their delegate (`Settings.menuHasKeyEquivalent`).
///
/// The browser's tab chords no item carries (⌘1…⌘9, ⌥⌘→ / ⌥⌘←, `BrowserTabKeys`) go to `onTabKey` first; it declines
/// them outside a viewer window. ⌥⌘1–⌥⌘3 (`CardStyleKeys`) reach View › as Posters / as Cards / as List only while
/// the key window can choose a card style: elsewhere (the settings window and its key recorder, the Open panel) a
/// disabled item would take them.
final class MainMenu: NSMenu {
    weak var editMenu: NSMenu?

    func updateEditTargets() {
        let viewer = NSApp.keyWindow?.windowController as? ViewerWindowController
        let target = MainActor.assumeIsolated { viewer?.routesGridEditing == true ? viewer : nil }
        for item in editMenu?.items ?? [] {
            switch item.action {
            case #selector(NSText.copy(_:)), #selector(NSText.paste(_:)): break
            case #selector(NSText.selectAll(_:)), #selector(ViewerWindowController.selectGridFiles(_:)):
                let action = target == nil ? #selector(NSText.selectAll(_:)) : #selector(ViewerWindowController.selectGridFiles(_:))
                if item.action != action { item.action = action }
            default: continue
            }
            if item.target !== target { item.target = target }
        }
    }

    var onTabKey: ((BrowserTabKeys.Key) -> Bool)?
    var onLogicalTabStep: ((BrowserTabKeys.Key) -> Bool)?
    var canChooseCardStyle: (() -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags
        if event.type == .keyDown, event.keyCode == 48,
           flags.intersection([.control, .command, .option]) == .control,
           onLogicalTabStep?(flags.contains(.shift) ? .previous : .next) == true { return true }
        // Only the explicit Option-digit crop commands enter the menus without Command/Control.
        // Their delegate still requires a key photo viewer and leaves text input alone.
        let cropKey = event.type == .keyDown && [UInt16(18), 19].contains(event.keyCode)
            && flags.intersection([.command, .control, .option]) == [.option]
        guard !flags.isDisjoint(with: [.command, .control]) || cropKey else { return false }
        if event.type == .keyDown,
           CardStyleKeys.match(keyCode: event.keyCode, command: flags.contains(.command), shift: flags.contains(.shift),
                               option: flags.contains(.option), control: flags.contains(.control)) != nil,
           canChooseCardStyle?() != true {
            return false
        }
        if event.type == .keyDown,
           let key = BrowserTabKeys.match(keyCode: event.keyCode, command: flags.contains(.command),
                                          shift: flags.contains(.shift), option: flags.contains(.option),
                                          control: flags.contains(.control)),
           onTabKey?(key) == true {
            return true
        }
        updateEditTargets()
        return super.performKeyEquivalent(with: event)
    }
}

/// The View menu's delegate: before it opens or matches a key, its card style items lose their checkmark, which the
/// key viewer's `validateMenuItem` puts back on its style; with no viewer answering (the settings window in front)
/// none stays checked from before.
@MainActor final class CardStyleMenuReset: NSObject, NSMenuDelegate {
    static let shared = CardStyleMenuReset()

    func menuNeedsUpdate(_ menu: NSMenu) {
        for item in menu.items where item.action == #selector(ViewerWindowController.chooseCardStyle(_:)) {
            item.state = .off
        }
    }
}

private extension NSMenu {
    func addItem(submenu: NSMenu, title: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        addItem(item)
    }
}

/// `MouseHaptics`' player: the pattern on the Logitech mouse through MouseService, strong plays at their strength.
@MainActor private final class MouseServiceHapticPlayer: HapticPlaying {
    private let client: MouseClient

    init(client: MouseClient) { self.client = client }

    func play(_ pattern: PointerHapticPattern, strength: UInt8?) {
        client.play(pattern, strength: strength)
    }
}
