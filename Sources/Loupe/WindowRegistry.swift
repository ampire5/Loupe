import AppKit
import LoupeCore
import PDFKit
import StashKitUI

/// The viewer windows and their logical tab sessions (spec §2.1, §3.1). The session of
/// the last key viewer window is the cache's active one; it stays active while the app is in the background. Every
/// session is told whether its window can be seen. New tabs and windows (⌘T, ⌘N, the tab bar's +) are made here, and
/// every open from outside goes through `open` (spec §2.2).
@MainActor final class WindowRegistry {
    private struct Entry {
        let controller: ViewerWindowController
        var observers: [NSObjectProtocol]
        /// `activityRank`: larger = key more recently; 0 = never key.
        var rank = 0
        /// The visibility last sent to the session; nil before the first.
        var visible: Bool?
    }

    private var entries: [Entry] = []
    private var nextRank = 1
    /// The last key viewer window's controller; nil before the first and after the last closed. When it closes, the
    /// tab its group shows next or else the last key one left takes over (`closed`).
    private(set) var active: ViewerWindowController?
    /// The last viewer window closed (not when the app quits with windows open).
    var onLastClosed: (() -> Void)?
    /// The app is quitting (`applicationWillTerminate`): the windows closing then hand the active session to none.
    var restoringStartup = false
    var isQuitting = false {
        didSet {
            guard isQuitting, !oldValue else { return }
            for entry in entries { entry.controller.stopPresentationsForWindowClose() }
            dismissTabOverview(restoreFocus: false)
        }
    }
    /// A new controller with the app's shared stores, already added (`AppDelegate.makeController`).
    var makeController: (() -> ViewerWindowController)?
    var framingLibrary: FramingLearningLibrary?
    var selectedComparisonPhoto: URL?
    var tabOverviewSources: ((ViewerWindowController, Int) -> TabOverviewSources)?
    var tabOverviewThumbnailInvalidations: ((ThumbnailStore, TabOverviewThumbnailEpoch) async -> AsyncStream<Void>)?
    var onTabOverviewVisibilityChange: ((ViewerWindowController, Bool) -> Void)?
    weak var overviewOwner: ViewerWindowController?
    var overview: TabOverviewController?
    private var overviewRefreshScheduled = false
    private var missionTabRefreshScheduled = false
    private var overviewThumbnailObserver: NSObjectProtocol?
    private var overviewInvalidationTask: Task<Void, Never>?
    var overviewThumbnailEpoch: TabOverviewThumbnailEpoch?
    var overviewThumbnailSubscriptionReady = false
    let openRequests: OpenRequests

    init(openRequests: OpenRequests = OpenRequests()) {
        self.openRequests = openRequests
    }

    isolated deinit { stopObservingOverviewThumbnails() }

    var controllers: [ViewerWindowController] { entries.map(\.controller) }

    func hasViewer(_ controller: ViewerWindowController) -> Bool { index(of: controller) != nil }

    /// The controller of the main window if it is a viewer, else `active` — for menu actions.
    var current: ViewerWindowController? {
        if let main = NSApp.mainWindow, let entry = entries.first(where: { $0.controller.window === main }) {
            return entry.controller
        }
        return active
    }

    /// Observes key, occlusion, miniaturize and close of the controller's window. The first one added becomes active at
    /// once: the launch's photo is planned without waiting for the window to become key.
    func add(_ controller: ViewerWindowController) {
        guard let window = controller.window, !entries.contains(where: { $0.controller === controller }) else { return }
        controller.registry = self
        controller.framingLibrary = framingLibrary
        controller.onStashPick = { [weak self, weak controller] pick in
            guard let self, let controller else { return false }
            return self.stashPick(pick, in: controller)
        }
        let center = NotificationCenter.default
        func observe(_ name: Notification.Name,
                     _ action: @escaping @MainActor (WindowRegistry, ViewerWindowController) -> Void) -> NSObjectProtocol {
            center.addObserver(forName: name, object: window, queue: .main) { [weak self, weak controller] _ in
                MainActor.assumeIsolated { if let self, let controller { action(self, controller) } }
            }
        }
        let observers = [
            observe(NSWindow.didBecomeKeyNotification) { $0.becameKey($1) },
            observe(NSWindow.didResignKeyNotification) { registry, controller in
                guard let window = controller.window, registry.tabOverview(in: window) != nil else { return }
                DispatchQueue.main.async { [weak registry, weak window] in
                    guard let registry, let window, !window.isKeyWindow, registry.tabOverview(in: window) != nil else { return }
                    registry.dismissTabOverview()
                }
            },
            observe(NSWindow.didChangeOcclusionStateNotification) { registry, _ in registry.refreshVisibility() },
            observe(NSWindow.didMiniaturizeNotification) { registry, _ in registry.refreshVisibility() },
            observe(NSWindow.didDeminiaturizeNotification) { registry, _ in registry.refreshVisibility() },
            observe(NSWindow.willCloseNotification) { $0.closed($1) },
            observe(NSWindow.didEnterFullScreenNotification) { registry, _ in registry.scheduleLastSave() },
            observe(NSWindow.didExitFullScreenNotification) { registry, _ in registry.scheduleLastSave() },
        ]
        entries.append(Entry(controller: controller, observers: observers))
        if active == nil { activate(controller) }
        scheduleTabOverviewRefresh()
        scheduleMissionTabRefresh()
        scheduleLastSave()
    }

    /// `TabFacts.lastActive`: larger = key more recently.
    func activityRank(_ c: ViewerWindowController) -> Int {
        entries.first { $0.controller === c }?.rank ?? 0
    }

    private struct OpenDestination {
        let controller: ViewerWindowController
        let logicalID: Int?
        let current: Bool
        let facts: TabFacts

        @MainActor func select() {
            if let logicalID { controller.missionSelect(logicalID) }
        }
    }

    /// The router sees saved destinations of inactive logical tabs as well as
    /// the live viewer in each window. IDs are local to this synchronous route.
    private func openDestinations() -> [OpenDestination] {
        var destinations: [OpenDestination] = []
        for entry in entries {
            let owner = entry.controller
            var live = owner.tabFacts(rank: entry.rank)
            live.tab = destinations.count
            let sessions = owner.missionSessions
            destinations.append(.init(controller: owner, logicalID: sessions?.selected, current: true, facts: live))
            guard let sessions else { continue }
            for tab in sessions.tabs where tab.id != sessions.selected {
                let gallery: String?
                if case .gallery(let id, _, _, _, _, _) = tab.gallery { gallery = id } else { gallery = nil }
                let viewer = tab.viewer
                let folder = viewer.flatMap { $0.isFileURL ? OpenRouter.folder(of: $0) : nil }
                let facts = TabFacts(tab: destinations.count, window: live.window, current: viewer,
                                     folder: folder, stashGallery: gallery, lastActive: entry.rank)
                destinations.append(.init(controller: owner, logicalID: tab.id, current: false, facts: facts))
            }
        }
        return destinations
    }

    func scheduleMissionTabRefresh() {
        guard !isQuitting, !missionTabRefreshScheduled else { return }
        missionTabRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.missionTabRefreshScheduled = false
            guard !self.isQuitting else { return }
            for entry in self.entries {
                let controller = entry.controller
                guard controller.window != nil else { continue }
                controller.refreshMissionTabs()
            }
        }
    }

    // MARK: Tab Overview

    var canShowTabOverview: Bool { keyOverviewWindow != nil }

    private var keyOverviewWindow: NSWindow? {
        guard !isQuitting, NSApp.modalWindow == nil, let window = NSApp.keyWindow,
              window.attachedSheet == nil, entries.contains(where: { $0.controller.window === window && $0.controller.missionSessions != nil }),
              (window.firstResponder as? NSTextView)?.hasMarkedText() != true else { return nil }
        return window
    }

    func showTabOverview() {
        guard let window = keyOverviewWindow else { return }
        showTabOverview(in: window)
    }

    /// The window-taking entry point also lets the debug bench run in an occluded WindowServer session.
    func showTabOverview(in window: NSWindow) {
        if let active = tabOverview(in: window) {
            active.requestAnimatedCancel()
            return
        }
        guard !isQuitting, let anchor = entries.first(where: { $0.controller.window === window })?.controller,
              window.contentView != nil, anchor.missionSessions != nil else { return }
        showLogicalOverview(anchor)
    }

    func tabOverview(in window: NSWindow) -> TabOverviewController? {
        overview?.window === window ? overview : nil
    }

    /// A content transition may remove the responder that was behind the overview.
    func dismissTabOverview(in window: NSWindow, restoreFocus: Bool) {
        guard tabOverview(in: window) != nil else { return }
        dismissTabOverview(restoreFocus: restoreFocus)
    }

    func dismissTabOverview(restoreFocus: Bool = true) {
        let owner = overviewOwner
        overviewOwner = nil
        stopObservingOverviewThumbnails()
        overview?.dismiss(restoreFocus: restoreFocus)
        if let owner { onTabOverviewVisibilityChange?(owner, false) }
    }

    func observeOverviewThumbnails(for overview: TabOverviewController, in store: ThumbnailStore) {
        overviewThumbnailObserver = NotificationCenter.default.addObserver(forName: .thumbnailChanged, object: nil,
                                                                            queue: .main) { [weak overview] note in
            guard let url = note.object as? URL else { return }
            MainActor.assumeIsolated { overview?.thumbnailChanged(url) }
        }
        let epoch = TabOverviewThumbnailEpoch()
        overviewThumbnailEpoch = epoch
        guard let tabOverviewThumbnailInvalidations else {
            overviewThumbnailSubscriptionReady = true
            return
        }
        overviewInvalidationTask = Task(priority: .utility) { [weak self, weak overview] in
            let changes = await tabOverviewThumbnailInvalidations(store, epoch)
            guard !Task.isCancelled, self?.overviewThumbnailEpoch === epoch else { return }
            self?.overviewThumbnailSubscriptionReady = true
            overview?.thumbnailSourcesInvalidated()
            for await _ in changes {
                guard !Task.isCancelled, self?.overviewThumbnailEpoch === epoch else { return }
                overview?.thumbnailSourcesInvalidated()
            }
        }
    }

    private func stopObservingOverviewThumbnails() {
        overviewThumbnailEpoch?.invalidate()
        overviewThumbnailEpoch = nil
        overviewThumbnailSubscriptionReady = false
        if let overviewThumbnailObserver { NotificationCenter.default.removeObserver(overviewThumbnailObserver) }
        overviewThumbnailObserver = nil
        overviewInvalidationTask?.cancel()
        overviewInvalidationTask = nil
    }

    /// A preview source changed without opening or navigating its tab.
    func tabOverviewContentChanged() { scheduleTabOverviewRefresh() }

    func scheduleTabOverviewRefresh() {
        guard overview?.window != nil, !overviewRefreshScheduled else { return }
        overviewRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            overviewRefreshScheduled = false
            refreshTabOverview()
        }
    }

    private func refreshTabOverview() {
        guard let overview, let window = overview.window else { return }
        guard overview.stillOwnsWindow(window), !window.isMiniaturized,
              let anchor = overviewOwner, hasViewer(anchor), anchor.missionSessions != nil else {
            dismissTabOverview()
            return
        }
        refreshLogicalOverview(anchor)
    }

    /// The File menu can keep its normal behavior for windows outside the overview.
    func canCloseFocusedTabInOverview(in window: NSWindow) -> Bool? {
        guard let overview = tabOverview(in: window) else { return nil }
        guard let id = overview.focusedID, let owner = overviewOwner else { return false }
        return canCloseLogicalOverviewTab(id, owner: owner)
    }

    /// The overview owns Close Tab even when the last tab is protected or there are no matches.
    func closeFocusedTabInOverview(in window: NSWindow) -> Bool {
        guard let overview = tabOverview(in: window) else { return false }
        overview.closeFocusedTab()
        return true
    }

    func tabOverviewCard(for controller: ViewerWindowController, rank: Int, number: Int,
                                 pinned: Bool = false) -> TabOverviewCard {
        let source = tabOverviewSources?(controller, rank) ?? TabOverviewSources()
        let facts = source.facts ?? TabFacts(tab: Self.tabID(controller), window: 0,
            current: controller.isShowingHome ? nil : controller.pdfReader?.url ?? controller.session.playlist?.current,
            folder: nil, stashGallery: nil, lastActive: rank)
        return Self.tabOverviewCard(for: controller, facts: facts, sources: source, number: number, pinned: pinned)
    }

    private static func tabOverviewCard(for controller: ViewerWindowController, facts: TabFacts,
                                        sources: TabOverviewSources, number: Int, pinned: Bool) -> TabOverviewCard {
        typealias Kind = TabOverviewCard.Kind
        typealias Preview = TabOverviewCard.Preview
        let session = controller.session
        let title = controller.missionSessions?.current.title ?? controller.window?.title ?? "Loupe"
        func card(_ kind: Kind, name: String = title, folder: String = "", preview: Preview = .none) -> TabOverviewCard {
            TabOverviewCard(id: facts.tab, number: number, name: name.isEmpty ? "Loupe" : name, folder: folder,
                            kind: kind, rank: facts.lastActive, preview: preview, pinned: pinned)
        }
        func parent(_ url: URL) -> String {
            guard url.isFileURL else { return "" }
            return (ArchivePath.split(url)?.archive ?? url.deletingLastPathComponent()).path
        }
        func images(_ urls: [URL]) -> Preview {
            guard !urls.isEmpty else { return .none }
            let revisions = urls.map { url -> FileStamp? in
                if session.entry?.url == url { return session.entry?.sourceStamp }
                if session.shownCompanion?.url == url { return session.shownCompanion?.sourceStamp }
                return nil
            }
            return .files(urls, applyingOrientation: session.appliesOrientation, revisions: revisions)
        }
        func mediaKind(_ url: URL) -> Kind {
            if PDFFile.matches(url) { return .pdf }
            return PlaybackMedia.candidate(url) == .video ? .video : .photo
        }
        if let tab = controller.pending {
            switch tab {
            case .file(let path, let view):
                let url = URL(fileURLWithPath: path, isDirectory: false)
                let kind = mediaKind(url)
                let preview: Preview = kind == .pdf ? .pdfCover(url, savedView: view) : images([url])
                return card(kind, name: ArchivePath.shortName(url), folder: parent(url), preview: preview)
            case .homeOver(let home, let path?, _, _) where home == .folders:
                let folder = URL(fileURLWithPath: path, isDirectory: true)
                return card(.fileView, name: folder.lastPathComponent, folder: folder.path)
            case .home(let home), .homeOver(let home, _, _, _): return card(.home, name: WindowTitle.title(of: home))
            case .gallery: return card(.gallery, name: WindowTitle.text(of: tab))
            }
        }
        if let pdf = controller.pdfReader {
            let preview: Preview
            if let document = pdf.canvas.document, let raster = sources.pdfPageImage {
                preview = .pdfPage(page: pdf.pageIndex, document: ObjectIdentifier(document), raster: ObjectIdentifier(raster))
            } else {
                preview = .none
            }
            return card(.pdf, name: pdf.url.lastPathComponent, folder: parent(pdf.url), preview: preview)
        }
        if controller.isShowingComparison {
            let folders = sources.comparisonFiles.map(parent)
            let distinctFolders = folders.first == folders.last ? folders.prefix(1) : folders[...]
            return card(.comparison, folder: distinctFolders.joined(separator: " ↔ "), preview: images(sources.comparisonFiles))
        }
        if controller.isShowingHome {
            if case .folder(let folder) = controller.directFolder?.location ?? controller.browserView?.location, folder.isFileURL {
                if FolderShell67.enabled, controller.directFolder != nil {
                    return card(.fileView, name: folder.lastPathComponent, folder: folder.path, preview: .folderArtwork(folder))
                }
                let cover = sources.folderCoverFiles
                return card(.fileView, name: folder.lastPathComponent, folder: folder.path,
                            preview: cover.isEmpty ? .none : .folderCover(cover, revisions: sources.folderCoverStamps))
            }
            return card(.home, name: title.isEmpty ? WindowTitle.title(of: controller.shownTab) : title)
        }
        guard let url = facts.current else { return card(.empty) }
        if let list = session.playlist, let pages = session.currentPages, let second = pages.second {
            return card(.spread, folder: parent(url), preview: images([list.files[pages.first], list.files[second]]))
        }
        let folder = facts.folder.flatMap { $0 == url ? nil : $0.path } ?? parent(url)
        return card(mediaKind(url), name: ArchivePath.shortName(url), folder: folder, preview: images([url]))
    }

    private func overviewPDFRaster(for card: TabOverviewCard, owner: Int) -> CGImage? {
        guard case .pdfPage(let page, let document, let raster) = card.preview,
              card.id == owner, let tab = tabController(owner), overviewOwner === tab, let pdf = tab.pdfReader,
              pdf.pageIndex == page, let accepted = pdf.canvas.document, ObjectIdentifier(accepted) == document,
              let image = tabOverviewSources?(tab, card.rank).pdfPageImage, ObjectIdentifier(image) == raster else { return nil }
        return image
    }

    func tabOverviewPictures(for card: TabOverviewCard, maxPixel: Int, owner: Int) async -> TabOverviewPreviewResult {
        guard !Task.isCancelled else { return TabOverviewPreviewResult() }
        if case .pdfPage = card.preview {
            guard let image = overviewPDFRaster(for: card, owner: owner) else { return TabOverviewPreviewResult() }
            return TabOverviewPreviewResult(images: [await TabOverviewModel.resizedPreview(image, maxPixel: maxPixel)])
        }
        guard overviewThumbnailSubscriptionReady, let epoch = overviewThumbnailEpoch,
              card.id == owner, let tab = tabController(owner), overviewOwner === tab else { return TabOverviewPreviewResult() }
        let store = tab.session.thumbnails
        return await Self.tabOverviewThumbnails(for: card.preview, maxPixel: maxPixel, store: store, epoch: epoch)
    }

    static func tabOverviewThumbnails(for preview: TabOverviewCard.Preview, maxPixel: Int, store: ThumbnailStore,
                                              epoch: TabOverviewThumbnailEpoch) async -> TabOverviewPreviewResult {
        switch preview {
        case .folderArtwork(let folder):
            guard let image = await FolderArtwork.shared.resolve(folder, store: store), !Task.isCancelled else { return .init() }
            return .init(images: [await TabOverviewModel.resizedPreview(image, maxPixel: maxPixel)])
        case .none, .pdfPage: return TabOverviewPreviewResult()
        case .pdfCover(let url, let view):
            guard await TabOverviewModel.pendingPDFStartsAtFirstPage(view),
                  let receipt = await store.tabOverviewThumbnail(url, maxPixel: maxPixel, applyingOrientation: true)
            else { return TabOverviewPreviewResult() }
            let confirmed = await store.currentTabOverviewThumbnails([url: receipt], epoch: epoch)
            return TabOverviewPreviewResult(images: [confirmed.images[url]], publication: confirmed.publication)
        case .folderCover(let candidates, let revisions):
            for url in candidates {
                guard !Task.isCancelled else { return TabOverviewPreviewResult() }
                if let receipt = await store.tabOverviewThumbnail(url, maxPixel: maxPixel, applyingOrientation: true,
                                                                 expectedStamp: revisions[url]) {
                    let confirmed = await store.currentTabOverviewThumbnails([url: receipt], epoch: epoch)
                    if let image = confirmed.images[url] {
                        return TabOverviewPreviewResult(images: [image], publication: confirmed.publication)
                    }
                }
            }
            return TabOverviewPreviewResult()
        case .files(let urls, let orientation, let revisions):
            var receipts: [URL: TabOverviewThumbnail] = [:]
            for (url, stamp) in zip(urls, revisions) {
                guard !Task.isCancelled else { return TabOverviewPreviewResult() }
                receipts[url] = await store.tabOverviewThumbnail(url, maxPixel: maxPixel, applyingOrientation: orientation,
                                                                 expectedStamp: stamp)
            }
            let confirmed = await store.currentTabOverviewThumbnails(receipts, epoch: epoch)
            return TabOverviewPreviewResult(images: urls.map { confirmed.images[$0] }, publication: confirmed.publication)
        }
    }

    // MARK: Opening (spec §2.2)

    /// A filesystem probe can finish after the user has switched applications.
    static func canActivate(after previousApp: NSRunningApplication?) -> Bool {
        NSApp.isActive || (previousApp != nil && NSWorkspace.shared.frontmostApplication == previousApp)
    }

    /// A file, folder or Stash gallery from outside the tab (Finder, `open`, the Dock, a hand-over, ⌘O): to the tab that
    /// already shows it, else to a new tab, a new window or the front tab by `open-in`; the tab it lands in comes
    /// forward, wherever it is (hidden, miniaturized, in a full-screen Space). `force`: a new tab or window whatever is
    /// open (`OpenForce`).
    /// `from`: the front tab (without: the current one, else the last key one left). The tab it lands in is made
    /// active before it is asked to open: its photo is read at once, not once the app is in front and its Space shown.
    /// `stashPick`: the click a Stash gallery is opened for (the tab it lands in enters it).
    /// `openIn`: instead of `open-in` (a Recent card's plain click: `.replace`, this tab). `returnTo`: the Home tab ⌘W
    /// goes back to when it lands in `from` itself.
    func open(_ target: OpenTarget, force: OpenForce? = nil, openIn: OpenIn? = nil, from: ViewerWindowController? = nil,
              stashPick: StashGalleryPick? = nil, returnTo: HomeTab? = nil, recursive: RecursivePhotoListing? = nil,
              activating: Bool = true, unseenNameFilter: String? = nil, preservingRestoredTabs:Bool = false) {
        guard !isQuitting else { return }
        if let from, !hasViewer(from) { return }
        let front = from ?? current ?? lastKey
        // A live photo session owns its playlist, watchers and playback. Keep it in its own tab.
        var destination = openIn ?? Settings.shared.config.openIn
        if case .file(let url) = target, PDFFile.matches(url), front?.session.playlist != nil,
           destination == .replace { destination = .tab }
        let destinations = openDestinations()
        let frontID = destinations.first { $0.current && $0.controller === front }?.facts.tab
        let decision = OpenRouter.route(target, tabs: destinations.map(\.facts), front: frontID,
                                        openIn: destination, force: force, preservingRestoredTabs:preservingRestoredTabs)
        DebugLog.log("open \(Self.describe(target)): \(decision)")
        switch decision {
        case .focus(let tab, let url):
            guard destinations.indices.contains(tab) else { return }
            let match = destinations[tab]
            let controller = match.controller
            match.select()
            activate(controller)
            if let recursive {
                controller.open(target, recursive: recursive)
            } else if let url {
                controller.open(url, unseenNameFilter: unseenNameFilter)
            } else if let unseenNameFilter, case .file(let picked) = target {
                controller.setUnseenNameFilter(unseenNameFilter, for: picked)
            }
            controller.bringToFront(activating: activating)
        case .newTab(let tab):
            let anchor = destinations.indices.contains(tab) ? destinations[tab].controller : front
            if let viewer = anchor, let sessions = viewer.missionSessions {
                switch target {
                case .folder(let url):
                    viewer.missionAdd(url)
                case .file(let url):
                    viewer.missionAdd(url.deletingLastPathComponent())
                    viewer.open(url, recursive: recursive, unseenNameFilter: unseenNameFilter)
                case .stashGallery, .photos:
                    viewer.missionAdd(sessions.current.folder)
                    viewer.open(target, stashPick: stashPick, recursive: recursive, unseenNameFilter: unseenNameFilter)
                }
                viewer.bringToFront(activating: activating)
                return
            }
            // A transient comparison has no logical tab session. Open its new tab in a
            // logical workspace window rather than attaching an AppKit tab to it.
            guard let (controller, fullScreen) = makeWindow(from: anchor, key: activating) else { return }
            activate(controller)
            controller.open(target, stashPick: stashPick, recursive: recursive, unseenNameFilter: unseenNameFilter)
            controller.bringToFront(activating: activating)
            if fullScreen && activating { controller.enterFullScreen() }
        case .newWindow:
            guard let (controller, fullScreen) = makeWindow(from: front, key: activating) else { return }
            activate(controller)
            controller.open(target, stashPick: stashPick, recursive: recursive, unseenNameFilter: unseenNameFilter)
            controller.bringToFront(activating: activating)
            if fullScreen && activating { controller.enterFullScreen() }
        case .replace(let tab):
            guard destinations.indices.contains(tab) else { return }
            let controller = destinations[tab].controller
            activate(controller)
            controller.open(target, stashPick: stashPick, returnTo: controller === from ? returnTo : nil,
                            recursive: recursive, unseenNameFilter: unseenNameFilter)
            controller.bringToFront(activating: activating)
        }
    }

    /// A gallery clicked in `controller`'s Stash: true when another tab takes it (spec §2.3) — a ⌘-click opens it in a
    /// new tab and a ⇧-click in a new window, whether it is open elsewhere or not; else the tab showing it, which then comes forward. Else the click
    /// opens it in its own tab, whatever `open-in` says.
    private func stashPick(_ pick: StashGalleryPick, in controller: ViewerWindowController) -> Bool {
        if pick.newWindow || pick.newTab {
            open(.stashGallery(id: pick.id), force: pick.newWindow ? .window : .tab, from: controller, stashPick: pick)
            return true
        }
        let destinations = openDestinations()
        let front = destinations.first { $0.current && $0.controller === controller }?.facts.tab
        let decision = OpenRouter.route(.stashGallery(id: pick.id), tabs: destinations.map(\.facts), front: front,
                                        openIn: .replace)
        guard case .focus(let tab, _) = decision, tab != front, destinations.indices.contains(tab) else { return false }
        let match = destinations[tab]
        DebugLog.log("stash pick gallery \(pick.id): shown in another tab")
        match.select()
        match.controller.bringToFront()
        return true
    }

    private static func tabID(_ controller: ViewerWindowController) -> Int { controller.session.cacheID.raw }

    private func tabController(_ tab: Int) -> ViewerWindowController? {
        entries.first { Self.tabID($0.controller) == tab }?.controller
    }

    private static func describe(_ target: OpenTarget) -> String {
        switch target {
        case .file(let url): url.lastPathComponent
        case .folder(let url): url.lastPathComponent + "/"
        case .stashGallery(let id): "gallery \(id)"
        case .photos: "Photos album"
        }
    }

    // MARK: New tabs and windows

    /// New Tab and the tab bar's + open Start in their own tab, including from File View.
    /// Without an existing window, the first window opens on the same page.
    func newTab(beside anchor: ViewerWindowController? = nil) {
        if let anchor = anchor ?? current, let sessions = anchor.missionSessions {
            anchor.missionAdd(sessions.current.folder, start: true)
            return
        }
        makeWindow(from: anchor ?? current)?.0.startEmpty()
    }

    func openMissionItem(_ url: URL, force: OpenForce?, from viewer: ViewerWindowController) {
        guard !isQuitting, hasViewer(viewer), viewer.missionSessions != nil else { return }
        guard url.hasDirectoryPath else {
            open(.file(url), force: force, from: viewer)
            return
        }
        switch force {
        case nil: viewer.startBrowsing(url)
        case .tab: browseInNewTab(url, beside: viewer)
        case .window:
            guard let (other, fullScreen) = makeWindow(from: viewer) else { return }
            other.startBrowsing(url)
            if fullScreen { other.enterFullScreen() }
        }
    }

    func browseInNewTab(_ folder: URL, beside anchor: ViewerWindowController) {
        if anchor.missionSessions != nil { anchor.missionAdd(folder); return }
        makeWindow(from: anchor)?.0.startBrowsing(folder)
    }

    /// ⌘N: a window of its own, cascaded from `from`'s (the current one's without) at its size. From a window in full
    /// screen with `new-window-fullscreen=follow` it enters full screen in its own Space, and Stash or the Open panel
    /// comes once it is there.
    func newWindow(from anchor: ViewerWindowController? = nil) {
        guard let (controller, fullScreen) = makeWindow(from: anchor ?? current) else { return }
        if fullScreen {
            controller.enterFullScreen { [weak controller] in controller?.startEmpty() }
        } else {
            controller.startEmpty()
        }
    }

    // MARK: Browser tab keys

    var canReopenTab: Bool { current?.missionSessions?.canReopen == true }

    func reopenClosedTab() { current?.missionReopen() }

    /// Whether the key window is a viewer's showing Home on a folder: View › as Posters / as Cards / as List and
    /// ⌥⌘1–⌥⌘3 apply.
    var keyWindowCanChooseCardStyle: Bool {
        guard let window = NSApp.keyWindow else { return false }
        return entries.first { $0.controller.window === window }?.controller.canChooseCardStyle ?? false
    }

    /// ⌘1…⌘9, ⌥⌘→ / ⌥⌘←: a tab of the key window's group. False (the menu goes on) when the key window is not a
    /// viewer's; a key with no tab to go to does nothing.
    func tabKey(_ key: BrowserTabKeys.Key) -> Bool {
        guard let window = NSApp.keyWindow,
              let viewer = entries.first(where: { $0.controller.window === window })?.controller,
              let sessions = viewer.missionSessions,
              let index = sessions.tabs.firstIndex(where: { $0.id == sessions.selected }) else { return false }
        if let target = BrowserTabKeys.index(key, selected: index, count: sessions.tabs.count) {
            viewer.missionSelect(sessions.tabs[target].id)
        }
        return true
    }

    func openComparison(_ files: [URL], from source: ViewerWindowController) {
        guard files.count == 2, files[0] != files[1] else { return }
        // Keep comparisons transient and outside the source logical workspace.
        guard let (controller, fullScreen) = makeWindow(from: source, key: false) else { return }
        controller.missionSessions = nil
        controller.useDirectFolders = false
        controller.showComparison(files)
        controller.showWindow(nil)
        controller.bringToFront()
        if fullScreen { controller.enterFullScreen() }
        // A native toolbar menu may open a window without delivering its key notification
        // in this turn. Route cache ownership explicitly, as with an ordinary file opened in a tab.
        DispatchQueue.main.async { [weak self, weak controller] in
            guard let self, let controller, let window = controller.window,
                  !isQuitting, hasViewer(controller) else { return }
            if active !== controller, window.isKeyWindow {
                activate(controller)
            }
            refreshVisibility()
        }
    }

    /// A new window on screen, empty, cascaded from `front`'s; `fullScreen`: it is to enter full screen (`front` is in
    /// it and `new-window-fullscreen=follow`).
    private func makeWindow(from front: ViewerWindowController?, key: Bool = true) -> (ViewerWindowController, fullScreen: Bool)? {
        let front = front?.window
        guard let controller = makeController?(), let window = controller.window else { return nil }
        let frontInFullScreen = front?.styleMask.contains(.fullScreen) ?? false
        if let front, !frontInFullScreen {
            window.setFrame(NSRect(origin: window.frame.origin, size: front.frame.size), display: false)
            // Its top left on the front window's, then one step down and right.
            window.cascadeTopLeft(from: window.cascadeTopLeft(from: NSPoint(x: front.frame.minX, y: front.frame.maxY)))
        }
        if controller.missionSessions == nil { MissionWorkspace.configure(controller) }
        window.tabbingMode = .disallowed
        if key { controller.showWindow(nil) }
        else {
            window.orderFront(nil)
            window.makeFirstResponder(controller.viewerView)
        }
        return (controller, frontInFullScreen && Settings.shared.config.newWindowFullScreen == .follow)
    }

    // MARK: Sessions (Home spec §2.6)

    /// Where Last Session and the named sessions are kept; nil: none (a secondary instance).
    var sessions: SessionStore?
    /// The file browser's pins and last folder, the positions it opens folders on, and every store a rename must
    /// update (file browser spec §4.3).
    var browserPlaces: BrowserPlaces?
    var positions: FolderPositions?
    var pathStores: [any PathMoving] = []
    private var lastSaveScheduled = false
    /// Session restores not done yet (`open(session:)`): their windows come one per turn, and a snapshot taken meanwhile
    /// would leave the ones not made yet out of Last Session (a quit during the restore keeps the one saved before).
    private var restoresUnderway = 0
    /// The windows as they were before the closes of this turn of the run loop (a window of several tabs closes them
    /// one by one): saved when they leave none, so Last Session keeps every tab of the last window.
    private var beforeCloses: SessionSnapshot?

    /// The viewer windows front to back, each with its tabs in the tab bar's order. Front to back is by the last time a
    /// window (any of its tabs) was key, then by `NSApp.orderedWindows`: for windows in full-screen Spaces that is the
    /// order they were made in, not the one on screen, and the window left in front would not be restored in front.
    func snapshot() -> SessionSnapshot {
        var seen = Set<ObjectIdentifier>()
        var groups: [(rank: Int, window: SessionSnapshot.Window)] = []
        let ours = Set(entries.compactMap { $0.controller.window.map(ObjectIdentifier.init) })
        let ordered = NSApp.orderedWindows.filter { ours.contains(ObjectIdentifier($0)) }
            + entries.compactMap(\.controller.window)
        for window in ordered {
            guard seen.insert(ObjectIdentifier(window)).inserted,
                  let controller = entries.first(where: { $0.controller.window === window })?.controller,
                  !controller.isShowingComparison else { continue }
            controller.captureMission()
            let saved: SessionSnapshot.Window
            if let sessions = controller.missionSessions {
                saved = sessions.namedWindow(frame: window.frame, screen: window.screen?.localizedName,
                                             fullScreen: window.styleMask.contains(.fullScreen))
            } else {
                // A standalone controller used by a viewer harness has a single destination.
                let memory = controller.zoomMemorySnapshot
                saved = .init(frame: window.frame, screen: window.screen?.localizedName,
                              fullScreen: window.styleMask.contains(.fullScreen), selected: 0,
                              tabs: [controller.sessionTab()], zoomMemories: memory.isEmpty ? nil : [0: memory])
            }
            groups.append((activityRank(controller), saved))
        }
        // A stable sort: windows never key keep the system's order behind those that were.
        let windows = groups.enumerated().sorted { ($0.element.rank, -$0.offset) > ($1.element.rank, -$1.offset) }
            .map(\.element.window)
        return SessionSnapshot(windows: windows)
    }

    /// A tab's photo changed: Last Session follows.
    func contentChanged() {
        scheduleLastSave()
        scheduleTabOverviewRefresh()
        scheduleMissionTabRefresh()
    }

    /// Last Session in 2 s (one snapshot for a burst of changes).
    private func scheduleLastSave() {
        guard !MissionWorkspace.usesReleaseProfile, sessions != nil, !lastSaveScheduled else { return }
        lastSaveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self else { return }
            self.lastSaveScheduled = false
            guard !self.isQuitting, !self.entries.isEmpty, self.restoresUnderway == 0 else { return }
            self.sessions?.saveLast(self.snapshot())
        }
    }

    /// Captures the open windows on the main actor before the app flushes the session queue.
    func stageLastForQuit() {
        guard !MissionWorkspace.usesReleaseProfile else { return }
        guard let sessions, !entries.isEmpty, restoresUnderway == 0 else { return }
        sessions.saveLast(snapshot())
    }

    /// The windows of `session` next to those open (Home spec §2.6). `first`: an empty window to take the first
    /// session window. `appendingTo` instead adds all saved tabs to an existing logical window. Only each selected tab
    /// opens at once; full-screen windows go to full screen one after another. `completion` once the windows are up.
    /// The session's front window is made first and alone made key (one activation, one plan for the cache); the others
    /// one per turn of the main thread, each ordered below the one made before it without becoming key, so a
    /// restore of many windows is no one long block and input gets through between them (spikes/rust/REPORT.md §3.4).
    func open(session: SessionSnapshot, first: ViewerWindowController? = nil, appendingTo: ViewerWindowController? = nil,
              whileCurrent: (() -> Bool)? = nil,
              canActivate: @escaping () -> Bool = { true }, completion: (() -> Void)? = nil) {
        let paths = session.windows.flatMap(\.tabs).compactMap { tab -> String? in
            if case .file(let path, _) = tab, path.hasPrefix("/") { return path }
            return nil
        }
        restoresUnderway += 1
        Task { [weak self] in
            let found = await HomeGrid.availability(of: paths, timeout: .seconds(1))
            guard let self else { return }
            guard !isQuitting, whileCurrent?() != false else {
                restoresUnderway -= 1
                scheduleLastSave()
                return
            }
            let steps = SessionRestorePlan.steps(session) { found[$0] ?? nil }
            if let appendingTo {
                defer { restoresUnderway -= 1; scheduleLastSave(); completion?() }
                guard hasViewer(appendingTo) else { return }
                if appendingTo.missionSessions == nil { MissionWorkspace.configure(appendingTo) }
                guard let tabs = appendingTo.missionSessions else { return }
                appendingTo.captureMission()
                guard tabs.append(steps.compactMap(Self.importedWindow)) else { return }
                appendingTo.activateMission()
                appendingTo.warmMissionCovers()
                scheduleMissionTabRefresh()
                return
            }
            let restore = Restore(steps: steps, tabCount: session.tabCount, canActivate: canActivate, completion: completion)
            restore.turn {
                guard let front = steps.first, let lead = self.restoreWindow(front, reused: first, below: nil, restore) else { return }
                lead.bringToFront(activating: canActivate())
                restore.lead = lead
                restore.below = lead.window
            }
            self.restoreNext(restore, index: 1)
        }
    }

    /// A session restore under way: what it made so far and the main thread's CPU time it took.
    private final class Restore {
        let steps: [SessionRestorePlan.WindowStep]
        let tabCount: Int
        let canActivate: () -> Bool
        let completion: (() -> Void)?
        let screens = NSScreen.screens.map(\.visibleFrame)
        let main: CGRect
        /// The window the next one goes under: the one made last.
        weak var below: NSWindow?
        /// The front window's selected tab.
        weak var lead: ViewerWindowController?
        /// In the order made, front to back.
        var fullScreen: [ViewerWindowController] = []
        var cpu = 0.0, longest = 0.0

        init(steps: [SessionRestorePlan.WindowStep], tabCount: Int, canActivate: @escaping () -> Bool,
             completion: (() -> Void)?) {
            self.steps = steps
            self.tabCount = tabCount
            self.canActivate = canActivate
            self.completion = completion
            main = NSScreen.main?.visibleFrame ?? screens.first ?? .zero
        }

        func turn(_ work: () -> Void) {
            let started = ThreadCPU.milliseconds()
            work()
            let spent = ThreadCPU.milliseconds() - started
            cpu += spent
            longest = max(longest, spent)
        }
    }

    /// The session's window at `index` in this turn and the next one in the next turn; after the last, the full-screen
    /// ones go to full screen back to front, so the front one is the last to take its Space and stays in front.
    private func restoreNext(_ restore: Restore, index: Int) {
        guard index < restore.steps.count else {
            DebugLog.log("session opened: \(restore.steps.count) windows, \(restore.tabCount) tabs; main \(Int(restore.cpu)) ms "
                         + "CPU, longest turn \(Int(restore.longest)) ms")
            restoresUnderway -= 1
            scheduleLastSave()   // the windows as restored: each made one asked for it while the restore was out
            return restoreFullScreenWindows(restore.fullScreen, front: restore.lead,
                                            whileAllowed: restore.canActivate, completion: restore.completion)
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard !isQuitting else { restoresUnderway -= 1; return }
            restore.turn {
                let lead = self.restoreWindow(restore.steps[index], reused: nil, below: restore.below, restore)
                if let window = lead?.window { restore.below = window }
            }
            self.restoreNext(restore, index: index + 1)
        }
    }

    /// One session window with its tabs, its selected tab the group's. `below` nil: the front window, shown and made
    /// key as any new window; else ordered below it, not key (no activation: it becomes active when the user goes
    /// to it). Returns the selected tab's controller.
    private func restoreWindow(_ step: SessionRestorePlan.WindowStep, reused: ViewerWindowController?, below: NSWindow?,
                               _ restore: Restore) -> ViewerWindowController? {
        guard let lead = reused ?? makeController?(), let window = lead.window else { return nil }
        if lead.missionSessions == nil { MissionWorkspace.configure(lead) }
        if reused == nil {
            window.setFrame(SessionFrames.fit(step.frame, screens: restore.screens, main: restore.main), display: false)
            window.tabbingMode = .disallowed
            if let below {
                window.order(.below, relativeTo: below.windowNumber)
                window.makeFirstResponder(lead.viewerView)
            } else {
                lead.showWindow(nil)
            }
        }
        guard let sessions = lead.missionSessions else { return nil }
        guard let snapshot = Self.importedWindow(step), sessions.restore(snapshot) else { return nil }
        lead.activateMission()
        if step.tabs.indices.contains(step.selected), case .home(let home, let unavailable?, _) = step.tabs[step.selected] {
            lead.restore(.home(home, notAvailable: unavailable, keeps: nil))
        }
        lead.warmMissionCovers()
        if step.fullScreen { restore.fullScreen.append(lead) }
        scheduleMissionTabRefresh()
        return lead
    }

    private static func importedWindow(_ step: SessionRestorePlan.WindowStep) -> MissionTabSessions.Snapshot? {
        let tabs = step.tabs.map { tab -> SessionSnapshot.Tab in
            switch tab {
            case .open(let saved), .lazy(let saved): return saved
            case .home(let home, _, _): return .home(home)
            }
        }
        let saved = SessionSnapshot.Window(frame: step.frame, screen: step.screen,
                                           fullScreen: step.fullScreen, selected: step.selected, tabs: tabs,
                                           zoomMemories: step.zoomMemories, pinnedTabs: Array(step.pinnedTabs))
        return MissionTabSessions.importing(saved)
    }

    /// Enter native fullscreen one window at a time, back to front. Each transition takes its own Space.
    func restoreFullScreenWindows(_ controllers: [ViewerWindowController], front: ViewerWindowController?,
                                  whileAllowed: @escaping () -> Bool, completion: (() -> Void)? = nil) {
        guard !controllers.isEmpty else { completion?(); return }
        enterFullScreenInTurn(Array(controllers.reversed()), whileAllowed: whileAllowed) { [weak self, weak front] in
            if let self, let front, !isQuitting, whileAllowed(), hasViewer(front) { front.bringToFront() }
            completion?()
        }
    }

    private func enterFullScreenInTurn(_ controllers: [ViewerWindowController], whileAllowed: @escaping () -> Bool,
                                       completion: (() -> Void)?) {
        guard !isQuitting, whileAllowed(), let next = controllers.first(where: { hasViewer($0) }) else {
            completion?()
            return
        }
        next.bringToFront()
        let remaining = Array(controllers.drop(while: { $0 !== next }).dropFirst())
        next.enterFullScreen { [weak self] in
            self?.enterFullScreenInTurn(remaining, whileAllowed: whileAllowed, completion: completion)
        }
    }

    // MARK: Activity

    private func becameKey(_ controller: ViewerWindowController) {
        if let owner = overviewOwner {
            if owner === controller { return }
            DispatchQueue.main.async { [weak self, weak controller, weak owner] in
                guard let self, let controller, controller.window?.isKeyWindow == true else { return }
                if let owner, self.overviewOwner === owner { self.dismissTabOverview() }
                self.becameKey(controller)
            }
            return
        }
        scheduleLastSave()
        if active !== controller {
            activate(controller)
        } else if let i = index(of: controller) {
            entries[i].rank = bumpRank()
        }
        refreshVisibility()
    }

    /// `controller` becomes the active session, the previous one inactive (it keeps what it has).
    private func activate(_ controller: ViewerWindowController) {
        guard let i = index(of: controller) else { return }
        let previous = active
        active = controller
        entries[i].rank = bumpRank()
        if let previous, previous !== controller, let p = index(of: previous) {
            let visible = Self.isVisible(previous)
            entries[p].visible = visible
            previous.session.setActivity(active: false, visible: visible, lastActive: entries[p].rank)
            previous.playbackVisibilityChanged(visible, active: false)
            previous.browserVisibilityChanged(visible)
            previous.photosVisibilityChanged(visible)
        }
        let visible = Self.isVisible(controller)
        entries[i].visible = visible
        controller.session.setActivity(active: true, visible: visible, lastActive: entries[i].rank)
        controller.playbackVisibilityChanged(visible, active: true)
        controller.browserVisibilityChanged(visible)
        controller.photosVisibilityChanged(visible)
        if DebugLog.isEnabled { controller.viewerView.watchSharp(session: controller.session.cacheID.raw) }
        controller.rememberFullScreenAsActive()
    }

    /// Tells each session whose window's visibility changed.
    private func refreshVisibility(refreshOverview: Bool = true) {
        for i in entries.indices {
            let controller = entries[i].controller
            let visible = Self.isVisible(controller)
            guard visible != entries[i].visible else { continue }
            entries[i].visible = visible
            controller.session.setActivity(active: controller === active, visible: visible, lastActive: entries[i].rank)
            controller.playbackVisibilityChanged(visible, active: controller === active)
            controller.browserVisibilityChanged(visible)
            controller.photosVisibilityChanged(visible)
        }
        if refreshOverview { scheduleTabOverviewRefresh() }
        scheduleMissionTabRefresh()
    }

    /// On screen, not miniaturized, and the selected tab of its group: the occlusion of a tab hidden behind another of
    /// its group is not documented.
    private static func isVisible(_ controller: ViewerWindowController) -> Bool {
        guard let window = controller.window else { return false }
        return window.occlusionState.contains(.visible) && !window.isMiniaturized
    }

    /// The window closed: its controller is let go (the session and the render loop went with `windowWillClose`).
    /// If it was the active one, another takes over at once — the next key window may be Settings, another app's or
    /// one in another Space, and none would make a viewer active: the tab its group selects (known once the close is
    /// done), else the last key one left. A later key change re-activates as usual.
    private func closed(_ controller: ViewerWindowController) {
        guard let i = index(of: controller) else { return }
        if !isQuitting, !restoringStartup, controller.missionSessions != nil,
           !entries.contains(where: { $0.controller !== controller && $0.controller.missionSessions != nil }) {
            MissionWorkspace.save([controller])
        }
        controller.stopPresentationsForWindowClose()
        if sessions != nil, beforeCloses == nil {
            beforeCloses = snapshot()
            DispatchQueue.main.async { [weak self] in self?.beforeCloses = nil }
        }
        entries[i].observers.forEach(NotificationCenter.default.removeObserver)
        entries.remove(at: i)
        scheduleMissionTabRefresh()
        if let window = controller.window, tabOverview(in: window) != nil {
            dismissTabOverview(restoreFocus: false)
        } else {
            scheduleTabOverviewRefresh()
        }
        if entries.isEmpty {
            // The last window (all its tabs) keeps its place in Last Session.
            if !MissionWorkspace.usesReleaseProfile, !isQuitting, let sessions, let before = beforeCloses {
                sessions.saveLast(before)
                Task { await sessions.flush() }
            }
            active = nil
            onLastClosed?()
            return
        }
        scheduleLastSave()
        guard active === controller, !isQuitting else { return }
        if let next = lastKey { activate(next) }
    }

    /// The controller that was key most recently.
    private var lastKey: ViewerWindowController? { entries.max { $0.rank < $1.rank }?.controller }

    private func index(of controller: ViewerWindowController) -> Int? {
        entries.firstIndex { $0.controller === controller }
    }

    private func bumpRank() -> Int {
        defer { nextRank += 1 }
        return nextRank
    }
}
