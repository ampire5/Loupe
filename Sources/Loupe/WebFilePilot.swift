import AppKit
import EverythingCore
import LoupeCore
import HomeScreenKit
import HomeScreenModel
import HomeScreenWeb
import WebKit

/// One document per opted-in viewer. Window controls, menus and the image viewer
/// remain in AppKit, even while the document is busy or recovering.
@MainActor final class WebFilePilot: NSObject {
    private let tab: BrowserTab
    private let collection: BrowserCollection
    private let navigation: SidebarNavigation
    private weak var home: (any WebFileWindowHost)?
    private weak var folders: FolderBrowserSource?
    private let document: BrowserDocument
    private let gridBridge: BrowserGridBridge
    var web: WKWebView { document.web }
    var existingWeb: WKWebView? { document.webIfCreated }
    private var contentWindow: NSWindow? { shell?.window ?? existingWeb?.window }
    var images: BrowserImageStore { document.images }
    var recents: () -> [RecentEntry] = { [] }
    var navigateStart: ((MissionStartPage.Route) -> Void)?
    var openRecent: ((RecentEntry, HomeCardAction) -> Void)?
    var startStore: ThumbnailStore?
    private var startEntries: [RecentEntry] = []
    private var startPlaces: [HomeSidebarRow] = []
    private var startFavorites: [HomeSidebarRow] = []
    private var startWork: Task<Void, Never>?
    var onDocumentReady: (() -> Void)?
    private var onPageReady: (() -> Void)?
    func revealWhenReady(_ reveal: @escaping () -> Void) {
        onPageReady = reveal
        // The cold Pilot 4 trace needed ~190 ms after the tab was selected to
        // reach its first layout. A stalled content process cannot hold the tab.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(220)) { [weak self] in
            self?.finishReveal()
        }
    }

    private func finishReveal() {
        let callback = onPageReady
        onPageReady = nil
        callback?()
    }

    private var startPublished = false
    private var startRevision = 0
    var showsStart: Bool { running && location == MissionStartPage.location }
    var native: (() -> Void)?
    var pending56: Motion56?
    private var neighborTask: Task<Void, Never>?

    /// Only the visible, unsearched and nonrecursive File View participates in edge navigation.
    var chapterChrome: FolderChrome67? { shell?.chrome }
    var chapterSource: URL? {
        guard running, nativeGrid, tab.phase == .visible, !resetQueued,
              lastGrid == collection.location, !searching, !collection.filter.isActive,
              let owner = labOwner, owner.isShowingHome, let host = owner.directFolder,
              host.page === self, !host.target.includesSubfolders,
              case .folder(let url) = collection.location, url.isFileURL,
              ArchivePath.split(url) == nil else { return nil }
        return url
    }

    struct Sibling: Sendable {
        let url: URL
        let ordinal: Int
        let total: Int
        let photos: Int?
        let folders: Int?
        let bytes: Int64?
    }

    func chapterTarget(from source: URL, step: Int) async -> Sibling? {
        guard chapterSource == source, step == -1 || step == 1 else { return nil }
        let ticket = generation
        let target = await siblingWindow(around: source, radius: 1)[step]
        guard !Task.isCancelled, generation == ticket, chapterSource == source else { return nil }
        return target
    }

    func chapterStrip(from source: URL, around center: URL, radius: Int) async -> [Int: Sibling] {
        guard chapterSource == source, center.deletingLastPathComponent().quicklyStandardized.path ==
                source.deletingLastPathComponent().quicklyStandardized.path else { return [:] }
        let ticket = generation
        let slice = await siblingWindow(around: center, radius: min(4, max(1, radius)))
        guard !Task.isCancelled, generation == ticket, chapterSource == source else { return [:] }
        return slice
    }

    func chapterSort(_ folder: URL) -> BrowserSort { folders?.sort(for: .folder(folder)) ?? .standard }
    private var chapterEnd: URL?
    func openChapter(_ target: URL, from source: URL, fromEnd: Bool = false) {
        guard chapterSource == source, target.quicklyStandardized.path != source.quicklyStandardized.path,
              target.quicklyStandardized.deletingLastPathComponent().path == source.quicklyStandardized.deletingLastPathComponent().path,
              let host = labOwner?.directFolder, host.page === self else { return }
        chapterEnd = fromEnd ? target : nil
        host.load(.folder(target), rememberingViewport: false)
    }

    nonisolated static func chapterContainers(_ entries: [BrowserEntry], archives: Bool) -> [BrowserEntry] {
        entries.filter { $0.kind == .folder || (archives && $0.kind == .archive) }
    }

    private func siblingWindow(around source: URL, radius: Int) async -> [Int: Sibling] {
        guard let folders else { return [:] }
        let path = source.quicklyStandardized.path
        let parent = source.quicklyStandardized.deletingLastPathComponent()
        guard parent.path != path,
              let entries = try? await folders.folders(in: parent), !Task.isCancelled else { return [:] }
        let sort = folders.sort(for: .folder(parent))
        let archives = Settings.shared.config.archiveFolders || ArchivePath.isArchive(source)
        let job = Task.detached(priority: .userInitiated) { () -> [Int: Sibling] in
            var candidates = Self.chapterContainers(entries, archives: archives)
            // The cached parent listing may predate the current directory,
            // especially when browsing a share directly. Retry names only if
            // the catalog cannot locate the directory we are already showing.
            if !candidates.contains(where: { $0.url.quicklyStandardized.path == path }), !Task.isCancelled {
                if let live = try? BrowserListingSource.names(parent, archives: archives, part: { _ in !Task.isCancelled }) {
                    candidates = Self.chapterContainers(live, archives: archives)
                }
            }
            let sorted = sort.order(candidates)
            guard !Task.isCancelled,
                  let center = sorted.firstIndex(where: { $0.url.quicklyStandardized.path == path }) else { return [:] }
            var result: [Int: Sibling] = [:]
            for offset in -radius...radius where sorted.indices.contains(center + offset) {
                let entry = sorted[center + offset]
                result[offset] = Sibling(url: entry.url, ordinal: center + offset + 1, total: sorted.count,
                    photos: entry.summary?.photos ?? entry.count, folders: entry.summary?.folders,
                    bytes: entry.summary?.bytes)
            }
            return result
        }
        return await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
    }

    private func neighbor(_ step: Int) {
        guard case .folder(let url) = collection.location, step == -1 || step == 1 else { return }
        neighborTask?.cancel()
        neighborTask = Task { [weak self] in
            guard let self, let target = await siblingWindow(around: url, radius: 1)[step]?.url,
                  !Task.isCancelled, running, collection.location == .folder(url) else { return }
            labOwner?.directFolder?.load(.folder(target))
        }
    }
    private var openTicket = 0
    weak var labOwner: ViewerWindowController?
    var native55: Native55? { labOwner?.scene55.grid(for:self) }
    private var seq55=0
    private var documentEpoch = 0
    private(set) var webFolderRanges = 0
    private var shell: FolderShell67? {
        guard FolderShell67.enabled else { return nil }
        return labOwner?.directFolder?.gridMount
    }
    private var nativeGrid: Bool { shell?.local == true }
    private var nativeStart: NativeStart69? { showsStart ? shell?.startPage : nil }
    private var gridReady: Bool { nativeGrid || nativeStart != nil || ready }
    private var focusOnMount = false

    func focusContent(in window: NSWindow) {
        if let nativeStart {
            window.makeFirstResponder(nativeStart)
            return
        }
        if nativeGrid {
            if let grid = native55, !grid.isHidden {
                grid.focus()
            } else {
                // Do not leave keyboard navigation on the sidebar while the listing arrives.
                window.makeFirstResponder(nil)
                focusOnMount = true
            }
        } else {
            window.makeFirstResponder(web)
        }
    }

    private func configureShell() {
        guard let shell else { return }
        let grid = currentSurface != nil
        shell.configure(local: grid, pinned: sidebarVisible)
        guard grid else { focusOnMount = false; return }
        shell.changed = { [weak self] in self?.presentFolderGrid() }
        shell.chrome?.showSiblings = { [weak self] sender in
            self?.labOwner?.directFolder?.header.showCurrentSiblings(from: sender)
        }
        shell.chrome?.send = { [weak self] message in _ = self?.receive(message) }
        shell.chrome?.liveSize = { [weak self] photo, folder, linked in
            self?.liveTargets = (photo, folder, linked)
            self?.presentFolderGrid()
        }
    }
    private var liveTargets: (photo: CGFloat, folder: CGFloat, linked: Bool)?
    private var nativeAnchor: BrowserAnchor?
    private(set) var nativePlaceChanged = true
    private(set) var retainedGridRevision = false
    private let editor = GridRenameEditor()

    // The shell owns the viewport even before the Start document loads.
    @discardableResult private func presentFolderGrid() -> Bool {
        guard let shell, shell.local, running, !resetQueued, !showsStart,
              lastGrid == collection.location, currentSurface != nil,
              total55 > 0, let owner = labOwner, owner.directFolder != nil, let home else { return false }
        let style = gridAppearance?(collection.location)
        let collectionCards = currentSurface != "folder"
        let saved = Self.preferences.integer(forKey: "FolderThumbnailWidth")
        let preferences = FolderGridLayout.Preferences(
            photoTarget: liveTargets?.photo ?? home.webSize.rounded(),
            folderTarget: liveTargets?.folder ?? CGFloat((110...310).contains(saved) ? saved : 195),
            linked: true,
            folderStyle: .init(rawValue: style?.folderStyle.rawValue ?? "") ?? .posters,
            square: style?.style.rawValue == "square", independentFolderCoverAspect: true,
            captionPlacement: collectionCards ? .below : (.init(rawValue: style?.names.rawValue ?? "") ?? .below),
            metadata: collectionCards || (style?.metadata ?? false), namesBelowFrom: GridMetrics().namesBelowFrom)
        let input = FolderGridPresentation(bounds: shell.viewport.bounds, preferences: preferences, generation: generation,
            count: total55, folders: count55, folded: first55 > 0, referenceWidth: shell.bounds.width)
        guard owner.scene55.present(self, input, shell.viewport) else { return false }
        if focusOnMount, let window = shell.window {
            focusOnMount = false
            if window.firstResponder === window || window.firstResponder == nil { native55?.focus() }
        }
        nativePlaceChanged = false
        if let end = chapterEnd, collection.location == .folder(end), total55 > 0 {
            native55?.seek(1)
            chapterEnd = nil
        } else if let anchor = nativeAnchor, let index = anchor.target(count: total55, index: collection.index(of:)) {
            native55?.reveal(index, offset: anchor.offset)
        }
        nativeAnchor = nil
        return true
    }

    func nativeFramePresented() { if running && native55 != nil { finishReveal() } }

    private static let labScript = Task.detached(priority: .userInitiated) { () -> String? in
        guard let url = Bundle.main.url(forResource: "renderer", withExtension: "js") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }
    var overview: (() -> Void)?
    private var spaceTask: Task<Void, Never>?
    private var space = ""

    private func readSpace(_ url: URL) {
        spaceTask?.cancel()
        space = ""
        let lookup = Task.detached(priority: .utility) { ThumbnailStore.cachedVolumeSpace(for: url.path) }
        spaceTask = Task { [weak self] in
            guard let capacity = await lookup.value, !Task.isCancelled,
                  let self, running, lastURL == url else { return }
            let free = ByteCountFormatter.string(fromByteCount: capacity.free, countStyle: .file)
            let total = ByteCountFormatter.string(fromByteCount: capacity.total, countStyle: .file)
            space = "≈ \(free) free of \(total)"
            send("volume", space)
        }
    }

    var gridAppearance: ((BrowserLocation) -> BrowserGridAppearance)?
    var onGridChange: ((BrowserGridAppearance.Change, BrowserLocation) -> Void)?
    var filter: (() -> Void)?
    var onFolderPictureChange: (() -> Void)?
    var generation: Int { gridBridge.generation }
    private(set) var ready = false
    private(set) var running = false
    var ranges: Int { gridBridge.ranges }
    private(set) var rejected = 0
    private(set) var patches = 0
    var peakWindow: Int { gridBridge.peakWindow }
    private(set) var peakDOM = 0
    private(set) var phases: [String] = []
    private(set) var worstRange = 0.0
    private var active = false
    private var resetQueued = false
    private var restore: BrowserAnchor?
    #if DEBUG
    func restoreLabAnchor(_ anchor: BrowserAnchor) {
        restore = anchor
        invalidate()
    }
    #endif
    // Borrow the existing cover raster until it leaves the demand window.
    // Never re-encode a native mosaic just to decode it again in Atlas55.
    var benchEncodeCovers = false
    private var expandedIDs: [Int:String]?
    private var expandedRanks: [String:Int]?
    private var nativeCovers: [String: (image: CGImage, key: String)] = [:]
    private var coverRevision: UInt64 = 0
    private var coverBytes: Int {
        nativeCovers.values.reduce(0) { $0 + $1.image.bytesPerRow * $1.image.height }
    }
    private var byID: [String: Int] { expandedRanks ?? gridBridge.byID }
    private var ids: [Int: String] { expandedIDs ?? gridBridge.ids }
    private lazy var patchQueue = BrowserGridPatches(
        isReady: { [weak self] in self?.running == true && self?.gridReady == true },
        isResident: { [weak self] index in self?.ids[index] != nil },
        send: { [weak self] slots, finish in
            guard let self else { finish(); return }
            if let native55 { native55.invalidateFrame();finish();return }
            let updates = slots.compactMap { self.item($0) }
            guard !updates.isEmpty else { finish(); return }
            self.patches += 1
            let payload: [String: Any] = ["gen": self.generation, "items": updates, "stats": self.metrics]
            self.document.send("patch", payload) { _ in finish() }
        })
    private var location: BrowserLocation?
    private var lastURL: URL?
    private var lastGrid: BrowserLocation?
    static let gridSources: Set<String> = [HomeCollections.recent, HomeFavorites.sourceID, HomeCollections.sessions]
    private var currentSurface: String? {
        Self.gridSurface(collection.location) ?? (home?.webPhotosInfo == nil ? nil : "photos")
    }

    static func gridSurface(_ location: BrowserLocation) -> String? {
        switch location {
        case .places: return "places"
        case .source(HomeCollections.sessions): return "sessions"
        case .folder: return "folder"
        case .source(HomeCollections.recent): return "recent"
        case .source(HomeFavorites.sourceID): return "favorites"
        default: return nil
        }
    }

    private static let preferences: UserDefaults = {
        if ProcessInfo.processInfo.environment["LOUPE_WEB_PILOT_FIXTURE"] != nil {
            let suite = ProcessInfo.processInfo.environment["LOUPE_SIZE_SUITE"] ?? UUID().uuidString
            return UserDefaults(suiteName: "Loupe.PilotBench." + suite)!
        }
        return .standard
    }()
    private var startSize: Int {
        let n = Self.preferences.integer(forKey: "StartThumbnailWidth")
        return (110...280).contains(n) ? n : 150
    }
    private func gridSizes(_ browser: any WebFileWindowHost) -> [String: Any] {
        let defaults = Self.preferences
        let separate = shell == nil && defaults.bool(forKey: "SeparateFolderScale")
        let folder = defaults.integer(forKey: "FolderThumbnailWidth")
        return ["photo": Int(browser.webSize.rounded()), "linked": !separate,
                "folder": (110...310).contains(folder) ? folder : 0]
    }

    private func commitSize(_ msg: [String: Any], browser: any WebFileWindowHost) {
        guard let value = msg["value"] as? Int else { return }
        if showsStart {
            if msg["surface"] as? String == "start", (110...280).contains(value) {
                Self.preferences.set(value, forKey: "StartThumbnailWidth")
            }
            return
        }
        guard msg["surface"] as? String == "grid", msg["place"] as? Int == placeToken, lastGrid == collection.location,
              (60...480).contains(value) else { return }
        if case .folder = collection.location, let linked = msg["linked"] as? Bool {
            Self.preferences.set(!linked, forKey: "SeparateFolderScale")
            if let folder = msg["folder"] as? Int, (110...310).contains(folder) {
                Self.preferences.set(folder, forKey: "FolderThumbnailWidth")
            }
        }
        liveTargets = nil
        defer { presentFolderGrid() }
        if Int(browser.webSize.rounded()) != value { browser.webSize = CGFloat(value) }
        if Settings.shared.config.browserCardSize != value {
            Settings.shared.saveAsDefault(["browser-card-size": String(value)])
        }
    }
    private var placeToken = 0
    private var restarting = false
    private var sidebarRevision = 0
    private var sideQueued = false
    var indexedSearch: @MainActor (String, SearchSort) async throws -> [URL] = {
        try await IndexedFolderSearch.folders(matching: $0, sort: $1)
    }
    lazy var sidebarLookup: SidebarSearch.IndexedLookup = { [weak self] query, field, ascending in
        let key: String
        switch field {
        case .name: key = "name"
        case .path: key = "path"
        case .dateModified: key = "date_modified"
        }
        guard let lookup = self?.indexedSearch else { return [] }
        return try await lookup(query, SearchSort(field: key, ascending: ascending))
    }
    private lazy var sidebarSearch = SidebarSearch(presentation: { [weak self] in
        self?.navigation.presentation
    }, indexedLookup: sidebarLookup, didChange: { [weak self] in
        self?.scheduleSide()
    })
    var onSidebarVisibility: ((Bool) -> Void)?
    private(set) var sidebarVisible = true {
        didSet { if oldValue != sidebarVisible { configureShell(); onSidebarVisibility?(sidebarVisible) } }
    }
    private var stopped = false

    #if DEBUG
    private static let liveUI: BrowserLiveUI? = {
        guard Bundle.main.object(forInfoDictionaryKey: "LoupeLiveUI") as? Bool == true ||
                ProcessInfo.processInfo.environment["LOUPE_LIVE_UI"] == "1" else { return nil }
        let start = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("WebUI", isDirectory: true)
        return BrowserLiveUI(start: start, renderStart: PilotStartPage.render)
    }()
    #endif

    init(home: any WebFileWindowHost, folders: FolderBrowserSource) {
        tab = home.webTab
        collection = home.webTab.collection
        navigation = home.webTab.sidebar
        self.home = home
        self.folders = folders
        sidebarVisible = home.isSidebarVisible
        let nativeShell = FolderShell67.enabled && home is DirectFolderHost
        let page = BrowserDocument(startFragment: nativeShell ? "" : PilotStartPage.fragment, itemName: "photo",
                                   itemsName: "photos", globalSearchName: "Everything")
        document = page
        gridBridge = BrowserGridBridge(tab: home.webTab, images: page.images)
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(syncToolbarStyle), name: .missionToolbarStyleChanged, object: nil)
        page.receive = { [weak self] in self?.receive($0) }
        page.onReady = { [weak self] in self?.pageReady() }
        #if DEBUG
        if let live = Self.liveUI {
            page.enableLiveUI(live)
            page.onLiveReload = { [weak self] in
                guard let self else { return }
                documentEpoch &+= 1
                restore = self.home?.webAnchor
                ready = false
                invalidateEditFocus()
                clearWindow()
            }
        }
        #endif
        page.onTermination = { [weak self] in self?.processTerminated() }
        page.onFailure = { [weak self] in if self?.nativeGrid != true { self?.native?() } }
        let receiveEvent: (WebFileWindowEvent) -> Void = { [weak self] in self?.receiveWindowEvent($0) }
        if nativeShell, let host = home as? DirectFolderHost {
            host.attachShell(event: receiveEvent)
        } else {
            home.attachWebGrid(web, sources: Self.gridSources, event: receiveEvent)
        }
        images.changed = { [weak self] i in
            guard let self, running else { return }
            if showsStart { publishCover(i); return }
            if case .folder = self.collection.location { onFolderPictureChange?() }
            patchQueue.mark(i)
        }
        if !nativeShell {
            DispatchQueue.main.async { [weak self] in if let self, !self.stopped { self.load() } }
        }
    }

    private(set) var requestedDocument = false
    private func load() {
        if FolderShell67.enabled, let host = home as? DirectFolderHost { host.mountGrid(web) }
        requestedDocument = true
        documentEpoch &+= 1
        invalidateEditFocus()
        ready = false
        document.load()
    }

    // All parked tabs together share one additional live window's limits.
    private final class Parked {
        weak var page: WebFilePilot?
        init(_ page: WebFilePilot) { self.page = page }
    }
    private static var parked: [Parked] = []

    private func leavePool() {
        Self.parked.removeAll { $0.page == nil || $0.page === self }
    }

    private func discardPage() {
        folders?.trimParkedImages()
        if native55?.frozen63 == true {
            native55?.pause(true)
            existingWeb?.isHidden=true
        }
        if labOwner?.directFolder?.container.coveringViewer == true { labOwner?.zoomTransit.end() }
        clearWindow()
        if ready { send("park", ["gen": generation, "retain": false]) }
    }

    private func parkWindow() {
        images.pause()
        leavePool()
        // A single warm return target. Trim its predecessor once, without
        // disturbing the WebKit document, selection, filter or scroll anchor.
        if let previous = Self.parked.first(where: { $0.page != nil })?.page {
            // The destination of a tab switch can still be parked in this turn.
            let token = previous.generation
            DispatchQueue.main.async { [weak previous] in
                guard let previous, !previous.running, !previous.stopped,
                      previous.generation == token, previous.tab.phase == .parked,
                      Self.parked.first?.page !== previous else { return }
                previous.folders?.trimParkedImages()
            }
        }
        var bytes = images.bytes + coverBytes
        var count = images.ranks.count
        Self.parked.removeAll { entry in
            guard let page = entry.page, !page.running else { return true }
            guard bytes + page.images.bytes + page.coverBytes <= images.budget,
                  count + page.images.ranks.count <= BrowserImageStore.maxItems else {
                if page.native55?.frozen63 == true {
                    let token = page.generation
                    DispatchQueue.main.async { [weak page] in
                        guard let page, !page.running, !page.stopped, page.generation == token,
                              page.tab.phase == .parked, !Self.parked.contains(where: { $0.page === page }) else { return }
                        page.discardPage()
                    }
                } else { page.discardPage() }
                return true
            }
            bytes += page.images.bytes + page.coverBytes
            count += page.images.ranks.count
            return false
        }
        if !images.ranks.isEmpty { Self.parked.insert(Parked(self), at: 0) }
        send("park", ["gen": generation, "retain": true])
    }

    func overviewPreview(for folder: URL) -> String? {
        guard lastURL == folder, let browser = home, collection.location == .folder(folder) else { return nil }
        if let id = browser.webSelection, let index = byID[id], let url = images.src(index) { return url }
        return images.firstPreview
    }

    func sync() {
        guard !stopped, tab.phase != .closed, let browser = home, let folders else { return }
        let visible = tab.phase == .visible
        let folder: Bool
        if case .folder = collection.location { folder = true } else { folder = false }
        let start = collection.location == MissionStartPage.location
        let grid = currentSurface != nil
        // Viewer suspends demand too. Share the parked-tab budget only for local folders.
        let keepWindow = tab.phase == .parked || (tab.phase == .hidden && folder && grid)
        let next = visible && (grid || start)
        if !next { focusOnMount = false }
        if !next || location != collection.location { cancelZoomWork() }
        if active != grid || location != collection.location {
            active = grid
            if folder {
                folders.onPilotJPEG = { [weak self] id, data in
                    guard let self, running, let i = byID[id] else { return }
                    images.jpeg(data, at: i)
                }
            } else { folders.onPilotJPEG = nil }
            browser.webGrid = grid
        }
        guard next != running || location != collection.location else {
            if next && start && !startPublished { refreshStart(force: true) }
            if !next && !keepWindow && !images.ranks.isEmpty { leavePool(); discardPage() }
            return
        }
        leavePool()
        let moved = location != collection.location
        pending56=nil
        if moved,case .folder(let old)=location,case .folder(let new)=collection.location,visible {
            pending56=native55?.departure(old,new)
        }
        location = collection.location
        configureShell()
        shell?.showStart(start)
        invalidateEditFocus()
        if !next || moved {
            if !nativeGrid { labOwner?.scene55.detach(self) }
            else {
                // Freeze the last drawable under Viewer until the common cover finishes.
                let covering = labOwner?.directFolder?.container.coveringViewer == true
                let crossing = moved && visible && (pending56 != nil || (nativeGrid && native55?.confirmed62 != nil))
                if tab.phase == .parked && !moved && !covering {
                    native55?.park63()
                } else {
                    native55?.pause((moved && !crossing) || (!visible && !covering))
                }
                if crossing, let grid=native55 {
                    // A disconnected share must never leave an old directory on screen.
                    grid.expireHold()
                }
            }
        }
        running = next
        #if DEBUG
        document.pauseLiveUI(!running)
        #endif
        home?.pilotSidebarActive = running
        shell?.setSidebarActive(running)
        existingWeb?.isHidden = nativeGrid || (shell != nil && start) || !running && labOwner?.directFolder?.container.coveringViewer != true
            && native55?.frozen63 != true && !(tab.phase == .parked && start && startPublished)
        startWork?.cancel()
        startWork = nil
        if moved {
            sidebarSearch.clear()
            restore = browser.webAnchor
            if start || startPublished { discardPage() }
        }
        if running {
            browser.webPaused = false
            patchQueue.schedule()
            folders.isPaused = false
            if !moved { restore = browser.webAnchor }
            if start { refreshStart(force: true) } else { invalidate() }
            scheduleSide()
            sidebarSearch.setPaused(false)
        } else {
            browser.webPaused = true
            if active { folders.isPaused = true } else if visible { folders.isPaused = false }
            sidebarSearch.setPaused(true)
            if keepWindow && !moved && (nativeGrid || ready) && (!images.ranks.isEmpty || startPublished || native55?.frozen63 == true) { parkWindow() }
            else { discardPage() }
        }
    }

    private func cancelZoomWork() {
        neighborTask?.cancel(); neighborTask=nil; pending56=nil
        openTicket &+= 1
    }
    func stop() {
        cancelZoomWork()
        guard !stopped else { return }
        onPageReady = nil
        invalidateEditFocus()
        spaceTask?.cancel()
        startWork?.cancel()
        leavePool()
        labOwner?.scene55.detach(self)
        stopped = true
        running = false
        sidebarSearch.clear()
        clearWindow()
        document.stop()
        existingWeb?.removeFromSuperview()
        home?.detachWebGrid()
        folders?.onPilotJPEG = nil
    }

    private func receiveWindowEvent(_ event: WebFileWindowEvent) {
        guard !stopped else { return }
        switch event {
        case let .rename(entry, index, length): beginRename(entry, index: index, length: length)
        case .appearance: updateAppearance()
        case .listing: invalidate()
        case .restore(let anchor): restore = anchor
        case .sidebar: scheduleSide()
        case .reveal(let id):
            guard running, let i = collection.index(of: id) else { return }
            if resetQueued { restore = BrowserAnchor(id: id, offset: 0, index: i) }
            else if let native55 { native55.reveal(i) }
            else { send("reveal", i) }
        case .patch(let id):
            guard running else { return }
            if id.isEmpty { patchQueue.mark(contentsOf: ids.keys) }
            else if let i = byID[id] { patchQueue.mark(i) }
        case let .image(id, image):
            guard running, let i = byID[id] else { return }
            if nativeGrid, !benchEncodeCovers, i < count55 || currentSurface != "folder" {
                if let image {
                    if nativeCovers[id]?.image === image { return }
                    coverRevision &+= 1
                    let folder = tab.cards.entry(id, in: collection)?.url
                    let shared = folder.flatMap { FolderArtwork.shared.textureKey(image, for: $0) }
                    nativeCovers[id] = (image, shared ?? "cover-\(coverRevision)")
                } else { nativeCovers.removeValue(forKey: id) }
                native55?.invalidateFrame()
            } else { images.image(image, at: i) }
        }
    }

    func beginLogicalTab(anchor: BrowserAnchor?) {
        labOwner?.zoomTransit.end()
        labOwner?.zoomTransit.forget62()
        cancelZoomWork()
        invalidateEditFocus()
        nativeAnchor = nil
        nativePlaceChanged = true
        liveTargets = nil
        lastGrid = nil
        restore = anchor
        clearWindow()
    }

    private func clearWindow(samePlace: Bool = false) {
        startWork?.cancel()
        startWork = nil
        startPublished = false
        startEntries.removeAll()
        startFavorites.removeAll()
        startPlaces.removeAll()
        expandedIDs = nil; expandedRanks = nil
        nativeCovers.removeAll()
        gridBridge.reset(samePlace: samePlace)
        patchQueue.reset()
    }

    private func publishCover(_ slot: Int) {
        guard showsStart, startPublished, let src = images.src(slot) else { return }
        send("startImage", ["gen": startRevision, "i": slot / 3, "part": slot % 3, "src": src])
    }

    func refreshStart(force: Bool = false) {
        guard showsStart, gridReady, let startStore else { return }
        let roots = navigation.presentation.startRoots
        let recent = recents()
        let changed = !startPublished || recent != startEntries
        let rootsChanged = roots.favorites != startFavorites || roots.places != startPlaces
        guard force || changed || rootsChanged else { return }
        if changed {
            clearWindow()
            startEntries = recent
            let slots = Array(0..<(recent.count * 3))
            if nativeStart == nil { images.retain(slots, visible: slots.count) }
        }
        if changed || rootsChanged { startRevision += 1 }
        startFavorites = roots.favorites
        startPlaces = roots.places
        startPublished = true
        if let page = nativeStart {
            let revision = startRevision
            page.action = { [weak self] action, i, view in
                self?.handleStart(["action": action, "i": i, "gen": revision], sender: view)
            }
            page.search = { [weak self] in self?.focusSearch($0) }
            page.resized = { [weak self] size in
                guard let self, showsStart, let home else { return }
                commitSize(["surface": "start", "value": size], browser: home)
            }
            page.update(recent, places: startPlaces, favorites: startFavorites, size: startSize)
            finishReveal()
        } else {
            let rows = recent.map { entry in
                var detail = ((entry.path as NSString).deletingLastPathComponent as NSString).lastPathComponent
                if let index = entry.index, let count = entry.count { detail += " · \(index + 1) / \(count)" }
                else if let file = entry.file { detail = file }
                return ["title": entry.displayTitle, "detail": detail]
            }
            send("start", ["size": startSize, "gen": startRevision, "keepCards": !changed, "entries": rows, "favorites": startFavorites.map(\.title),
                           "places": startPlaces.map(\.title)])

        }

        guard startWork == nil, !recent.isEmpty else { return }
        let token = generation
        startWork = Task(priority: .utility) { [weak self] in
            // One catalog read at a time. Show one cover per item before filling mosaics.
            for pass in 0...1 {
                for (i, entry) in recent.enumerated() where entry.gallery == nil {
                    guard !Task.isCancelled, self?.generation == token, self?.showsStart == true else { return }
                    let base = i * 3
                    if entry.kind == .folder, self?.nativeStart != nil {
                        if pass == 0, self?.hasStartPicture(base) == false,
                           let image = await FolderArtwork.shared.resolve(entry.url, store: startStore) {
                            guard !Task.isCancelled, self?.generation == token else { return }
                            self?.putStartPicture(image, at: base)
                            continue
                        }
                        if self?.hasStartPicture(base) == true { continue }
                    }
                    if pass == 0, let url = entry.coverURL, self?.hasStartPicture(base) == false {
                        var image = await startStore.catalogThumbnail(url, maxPixel: 384)
                        if image == nil, !Task.isCancelled { image = await startStore.cover(url, maxPixel: 384) }
                        guard !Task.isCancelled, self?.generation == token else { return }
                        if let image { self?.putStartPicture(image, at: base) }
                    } else if pass == 1, entry.kind == .folder, self?.hasStartPicture(base + 2) == false {
                        let samples = await startStore.folderSamples(entry.url, limit: 3)
                        var part = entry.coverURL == nil ? 0 : 1
                        for url in samples where url != entry.coverURL && part < 3 {
                            guard !Task.isCancelled, self?.generation == token else { return }
                            if self?.hasStartPicture(base + part) == true { part += 1; continue }
                            if let image = await startStore.catalogThumbnail(url, maxPixel: 192) {
                                guard !Task.isCancelled, self?.generation == token else { return }
                                self?.putStartPicture(image, at: base + part)
                                part += 1
                            }
                        }
                    }
                }
            }
        }
    }

    private func hasStartPicture(_ slot: Int) -> Bool {
        if let nativeStart { return nativeStart.hasPicture(slot) }
        return images.src(slot) != nil
    }

    private func putStartPicture(_ image: CGImage, at slot: Int) {
        if let nativeStart { nativeStart.put(image, at: slot) }
        else { images.image(image, at: slot) }
    }

    private func handleStart(_ message: [String: Any], sender: NSView? = nil) {
        guard startPublished, collection.location == MissionStartPage.location,
              message["gen"] as? Int == startRevision, let action = message["action"] as? String else { return }
        let i = message["i"] as? Int ?? -1
        switch action {
        case "menu":
            guard startEntries.indices.contains(i) else { return }
            let anchor = sender ?? web
            let point: NSPoint
            if let sender, let window = sender.window {
                point = sender.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            } else {
                guard let x = message["x"] as? Double, let y = message["y"] as? Double,
                      (0...web.bounds.width).contains(x), (0...web.bounds.height).contains(y) else { return }
                point = NSPoint(x: x, y: web.isFlipped ? y : web.bounds.height - y)
            }
            let revision = startRevision
            DispatchQueue.main.async { [weak self] in
                guard let self, showsStart, startPublished, startRevision == revision else { return }
                let menu = NSMenu()
                for (tag, title) in ["Open in New Tab", "Open in New Window", "Copy Path"].enumerated() {
                    let item = menu.addItem(withTitle: title, action: #selector(startMenuAction(_:)), keyEquivalent: "")
                    item.target = self
                    item.tag = tag
                    item.representedObject = [revision, i]
                }
                menu.popUp(positioning: nil, at: point, in: anchor)
            }
        case "open", "newTab":
            guard startEntries.indices.contains(i) else { return }
            let entry = startEntries[i]
            guard let live = recents().first(where: { $0.path == entry.path && $0.gallery == entry.gallery }) else {
                refreshStart(); return
            }
            openRecent?(live, action == "open" ? .open : .openNewTab)
        case "place", "favorite":
            let list = action == "place" ? startPlaces : startFavorites
            guard list.indices.contains(i), !list[i].isDimmed else { return }
            home?.performWebCommand(.navigate(list[i].location))
        case "overview": overview?()
        case "chooseFolder": navigateStart?(.chooseFolder)
        case "files": navigateStart?(.files)
        case "recent": navigateStart?(.recent)
        case "favorites": navigateStart?(.favorites)
        case "sessions": navigateStart?(.sessions)
        case "webImages": navigateStart?(.webImages)
        case "compare": navigateStart?(.compare)
        default: break
        }
    }

    @objc private func startMenuAction(_ item: NSMenuItem) {
        guard showsStart, let token = item.representedObject as? [Int], token.count == 2,
              token[0] == startRevision, startEntries.indices.contains(token[1]) else { return }
        let entry = startEntries[token[1]]
        guard let live = recents().first(where: { $0.path == entry.path && $0.gallery == entry.gallery }) else { return }
        openRecent?(live, item.tag == 0 ? .openNewTab : item.tag == 1 ? .openNewWindow : .copyPath)
    }

    func invalidate() {
        guard running, !resetQueued else { return }
        resetQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            resetQueued = false
            guard running, gridReady, let browser = home, let surface = currentSurface else { return }
            let url: URL?
            let title: String
            if case .folder(let folder) = collection.location {
                url = folder
                title = folder.lastPathComponent.isEmpty ? "/" : folder.lastPathComponent
            } else {
                url = nil
                title = browser.webPhotosInfo?.title ?? surface.capitalized
            }
            let moved = lastGrid != collection.location
            // The first reply can be an empty loading snapshot or a names-only
            // prefix. Wait for the requested ID before falling back to its old index.
            let status = tab.listingStatus
            let anchor: BrowserAnchor?
            if let pending = restore, status.phase != .failed,
               (collection.entries.isEmpty && (status.isWaiting || collection.listing?.entries.isEmpty == false)
                || (status.isWaiting && collection.index(of: pending.id) == nil)) {
                anchor = nil
            } else {
                anchor = restore
                restore = nil
            }
            let retain = !moved && gridBridge.advanceIfUnchanged()
            retainedGridRevision = retain
            if !retain { clearWindow(samePlace: !moved) }
            let phase = status.phase.rawValue
            if phases.last != phase { phases = Array((phases + [phase]).suffix(16)) }
            if moved {
                placeToken += 1
                spaceTask?.cancel()
                space = ""
                if let url { readSpace(url) }
            }
            var message = gridBridge.snapshot(title: title, place: placeToken, moved: moved,
                                              retaining: retain, anchor: anchor, phase: phase, surface: surface)
            message["selection"] = browser.webSelection.flatMap(collection.index(of:)) ?? -1
            message["keyboardAvailability"] = true
            message["multiple"] = browser.webMultiple
            message["sourceNoun"] = ["places": "place", "sessions": "session", "recent": "item", "favorites": "favorite"][surface] ?? "collection"
            message["waiting"] = status.isWaiting
            message["failureReason"] = status.failureReason
            message["volume"] = space
            message["sizes"] = gridSizes(browser)
            message["options"] = gridAppearance?(collection.location).message
            message["sortKeys"] = surface == "favorites" ? [] : browser.webSortKeys.map(\.rawValue)
            message["sections"] = surface == "recent" ? (collection.dateSections ?? []).map {
                ["title": $0.title, "count": $0.count] as [String: Any]
            } : []
            message["emptyHint"] = status.emptyMessage ?? (surface == "recent" ? "Recently opened items will appear here." :
                (surface == "favorites" ? "Control-click a folder and choose Add to Favorites." : "No files"))
            if let photos = browser.webPhotosInfo {
                message["sourceNoun"] = photos.noun
                message["emptyHint"] = status.emptyMessage ?? photos.emptyHint
            }
            lastURL = url
            lastGrid = collection.location
            if moved { nativePlaceChanged = true; liveTargets = nil; nativeAnchor = nil }
            if nativeGrid {
                if let anchor { nativeAnchor = anchor }
                if total55 == 0 && !status.isWaiting { labOwner?.scene55.detach(self) }
            }
            send("reset", message)
            updateAppearance()
        }
    }

    func updateAppearance() {
        guard running, let browser = home, currentSurface != nil else { return }
        presentFolderGrid()
        let favorite = browser.webFavorite
        var state: [String: Any] = ["favorite": favorite, "sizes": gridSizes(browser),
            "inspector": browser.webInspector, "sort": collection.sortChoice.current.key.rawValue,
            "ascending": collection.sortChoice.current.ascending]
        state["options"] = gridAppearance?(collection.location).message
        send("appearance", state)
    }

    private func menu(_ msg: [String: Any], inSidebar: Bool) {
        guard let i = msg["i"] as? Int, let x = msg["x"] as? Double, let y = msg["y"] as? Double,
              (0...web.bounds.width).contains(x), (0...web.bounds.height).contains(y) else { return }
        let revision = sidebarRevision, token = generation
        let target = inSidebar ? nil : ids[i]
        let keyboard = msg["keyboard"] as? Bool == true
        if keyboard && (!hasGridFocus || msg["place"] as? Int != placeToken) { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, running, token == generation else { return }
            let menu: NSMenu?
            if inSidebar {
                guard revision == sidebarRevision, !searching else { return }
                menu = home?.pilotSidebarMenu(i)
            } else {
                guard !resetQueued, let target, ids[i] == target,
                      collection.index(of: target) == i, i >= collection.visibleStart,
                      !keyboard || (hasGridFocus && home?.webSelection == target) else { return }
                menu = home?.webMenu(id: target)
            }
            menu?.popUp(positioning: nil, at: NSPoint(x: x, y: web.isFlipped ? y : web.bounds.height - y), in: web)
        }
    }

    private func send(_ method: String, _ value: Any) {
        if nativeGrid, let shell {
            switch method {
            case "reset":
                guard let snapshot = value as? [String: Any] else { return }
                shell.apply(snapshot)
                if total55 == 0 { finishReveal() }
                return
            case "volume":
                shell.chrome?.status(["volume": value])
                return
            case "appearance", "sceneStatus", "patch":
                if let state = value as? [String: Any] {
                    if method == "appearance" { shell.chrome?.appearance(state) }
                    else { shell.chrome?.status(state) }
                }
                return
            default: break
            }
        }
        guard ready, !stopped else { return }
        let token = generation
        document.send(method, value) { [weak self] ok in
            guard let self, running, ready, token == generation else { return }
            if !ok { rejected += 1 }
            else if method == "start" || (method == "reset" && native55 == nil) { finishReveal() }
        }
    }

    private func item(_ i: Int) -> [String: Any]? {
        gridBridge.card(at: i, isCollection: lastURL == nil, noun: "photo")
    }

    var metrics: [String: Any] {
        ["selectedCount": collection.visibleSelectionCount, "cached": images.count, "window": ids.count, "peakWindow": peakWindow, "jpegKB": images.bytes / 1024, "peakKB": images.peakBytes / 1024,
         "raw": images.raw, "encoded": images.encoded, "queuePeak": images.peakQueue, "served": images.served,
         "miss": images.misses, "dropped": images.dropped, "patches": patches, "ranges": ranges, "stale": rejected,
         "peakDOM": peakDOM, "maxRangeMs": (worstRange * 100).rounded() / 100]
    }

    private func typeName(_ msg: [String: Any]) {
        guard let key = msg["key"] as? String else { return }
        let epoch = focusEpoch
        gridBridge.typeName(key, overviewKey: msg["overview"] as? Bool == true,
                            at: ProcessInfo.processInfo.systemUptime, overview: { self.overview?() }) { [weak self] id, index in
            guard let self, self.hasGridFocus, self.focusEpoch == epoch else { return }
            self.home?.performWebCommand(.card(BrowserCardCommand(multiple: false, middle: false, command: false, shift: false, double: false), id))
            if let grid = self.native55 { grid.reveal(index); return }
            self.send("typedSelection", ["gen": self.generation, "i": index])
        }
    }

    private struct RenameRequest {
        let token = UUID().uuidString
        let id: String
        let revision: Int
        let generation: Int
    }
    private var renameRequest: RenameRequest?

    private func beginRename(_ entry: BrowserEntry, index: Int, length: Int) {
        guard running, gridReady, !resetQueued, case .folder = collection.location,
              lastGrid == collection.location, contentWindow?.isKeyWindow == true else { return }
        let request = RenameRequest(id: entry.id, revision: collection.selection.revision, generation: generation)
        renameRequest = request
        if let grid = native55, let frame = grid.editorFrame(index) {
            editor.begin(in: grid, frame: frame, name: entry.name, selectionLength: length) { [weak self, weak grid] name in
                guard let self, let browser = home, renameRequest?.token == request.token else { return }
                guard let name else { renameRequest = nil; return }
                grid?.focus()
                finishRename(["token": request.token, "name": name], in: browser)
            }
            return
        }
        guard let web = existingWeb else { renameRequest = nil; return }
        web.window?.makeFirstResponder(web)
        send("beginRename", ["token": request.token, "gen": generation, "i": index,
                             "name": entry.name, "length": length])
    }

    private func finishRename(_ msg: [String: Any], in browser: any WebFileWindowHost) {
        guard let request = renameRequest, msg["token"] as? String == request.token else { return }
        renameRequest = nil
        guard let name = msg["name"] as? String else { return }
        guard request.generation == generation, ownsInput, contentWindow?.isKeyWindow == true,
              contentWindow?.attachedSheet == nil, !name.contains("\0") else {
            send("endRename", ["token": request.token])
            return
        }
        let epoch = focusEpoch
        Task { @MainActor [weak self, weak browser] in
            guard let self, let browser, running, ownsInput, epoch == focusEpoch,
                  contentWindow?.isKeyWindow == true, contentWindow?.attachedSheet == nil,
                  request.generation == generation, !resetQueued, lastGrid == collection.location else {
                self?.send("endRename", ["token": request.token])
                return
            }
            do {
                try await browser.renameWebEntry(id: request.id, revision: request.revision, name: name)
            } catch {
                if !(error is CancellationError), running, epoch == focusEpoch, request.generation == generation,
                   collection.selection.revision == request.revision {
                    if native55 != nil {
                        NSSound.beep()
                        browser.performWebCommand(.rename)
                        return
                    }
                    renameRequest = request
                    send("endRename", ["token": request.token, "error": error.localizedDescription])
                    return
                }
            }
            send("endRename", ["token": request.token])
        }
    }

    fileprivate func receive(_ msg: [String: Any]) -> Any? {
        guard running, gridReady, let browser = home, let op = msg["op"] as? String else { return nil }
        if op == "zoomWindow" {
            guard !showsStart, msg["gen"] as? Int == generation, (nativeGrid || !web.isHiddenOrHasHiddenAncestor),
                  let window = contentWindow, window.isKeyWindow else { return nil }
            MissionTitleAction.zoom(window)
            return nil
        }
        if op == "toolbarStyle", let x = msg["x"] as? Double, let y = msg["y"] as? Double,
           (0...web.bounds.width).contains(x), (0...web.bounds.height).contains(y) {
            MissionToolbarMenu.shared.popUp(NSPoint(x: x, y: web.isFlipped ? y : web.bounds.height - y), in: web)
            return nil
        }
        if op == "neighbor56" {
            if msg["gen"] as? Int==generation,let step=msg["step"] as? Int,step == -1 || step == 1 {neighbor(step)}
            return nil
        }
        if op == "sceneJump" {
            if msg["gen"] as? Int == generation {native55?.jump()}
            return nil
        }
        if op == "nativeSeek" {
            if let f=msg["f"] as? Double,f.isFinite { native55?.seek(min(1,max(0,f))) }
            return nil
        }
        if op == "side" { return side(msg) }
        if op == "size" { commitSize(msg, browser: browser); return nil }
        if showsStart {
            if op == "start" { handleStart(msg) }
            return nil
        }
        guard currentSurface != nil, lastGrid == collection.location else { return nil }
        if op == "overview" { overview?(); return nil }
        if op == "gridOption" {
            if let change = BrowserGridAppearance.change(msg, place: placeToken) {
                onGridChange?(change, collection.location)
            }
            return nil
        }
        // Listing refreshes invalidate indices, but a keyboard command on the
        // same folder still applies to its native selection.
        if op == "up" || op == "down" {
            guard msg["place"] as? Int == placeToken else { return nil }
            browser.performWebCommand(op == "up" ? .up : .openSelected)
            return nil
        }
        guard msg["gen"] as? Int == generation, !resetQueued else {
            if let id = gridBridge.refreshedSelection(msg, place: placeToken) {
                gridBridge.cancelTyping()
                browser.performWebCommand(.card(BrowserCardCommand(multiple: browser.webMultiple,
                    middle: false, command: false, shift: false, double: false), id))
            } else { rejected += 1 }
            return nil
        }
        switch op {
        case "zoomOpen":
            guard case .folder = collection.location, let index = msg["i"] as? Int, let key = ids[index], collection.index(of:key) == index, let entry = tab.cards.entry(key, in: collection),
                  entry.kind == .file, let owner = labOwner, let coords = msg["rect"] as? [Double],
                  [4, 8].contains(coords.count), coords.allSatisfy({ $0.isFinite }) else { return nil }
            let source = coords
            let url = entry.url
            openTicket &+= 1
            let ticket = openTicket, gen = generation
            let deliver: @MainActor (NSImage?) -> Void = { [weak self, weak owner] snapshot in
                guard let self, let owner, running, openTicket == ticket, generation == gen, ids[index] == key else { return }
                openTicket &+= 1
                var launch = msg
                launch["op"] = "open"
                guard let browser = home, !resetQueued, lastGrid == collection.location,
                      let action = gridBridge.action(launch, place: placeToken, keyboardFocused: hasGridFocus,
                                                     selectedID: browser.webSelection) else { return }
                gridBridge.cancelTyping()
                if PDFFile.matches(url) {
                    browser.performWebCommand(.card(action.command(multiple: browser.webMultiple), action.id))
                    return
                }
                let live = owner.directFolder?.container
                owner.zoomTransit.nativeCrop = msg["nativeCrop"] as? Bool
                owner.zoomTransit.wantsLift = (msg["lift"] as? Bool == true)
                let focus = self.native55.flatMap { grid in
                    grid.selectedRect(key).flatMap { self.cell55(index,$0,showName:false,meta:false,cover:msg["nativeCrop"] as? Bool == true) }
                }
                owner.zoomTransit.begin(grid:self.native55,cell:focus,view: owner.viewerView, web: web, shot: snapshot, live: live, source: source, url: url)
                browser.performWebCommand(.card(action.command(multiple: browser.webMultiple), action.id))
            }
            // The direct host can keep the existing composited surface in place.
            // Only the compatibility host needs a bitmap before navigation.
            if PDFFile.matches(url) || owner.directFolder != nil || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                deliver(nil)
                return nil
            }
            let cfg = WKSnapshotConfiguration()
            cfg.snapshotWidth = NSNumber(value: min(1550,Int(web.bounds.width)))
            web.takeSnapshot(with:cfg) { image, _ in deliver(image) }
            DispatchQueue.main.asyncAfter(deadline:.now()+0.075) { deliver(nil) }
        case "keyboardDestination":
            return gridBridge.keyboardDestination(msg, place: placeToken, keyboardFocused: hasGridFocus,
                firstVisibleIndex: collection.visibleStart, isUnavailable: { self.tab.cards.isUnavailable($0) })
        case "folderSection":
            guard msg["place"] as? Int == placeToken, let folded = msg["folded"] as? Bool else { return nil }
            if collection.setFoldersFolded(folded) {
                shell?.chrome?.status(["folded": folded])
                presentFolderGrid()
                patchQueue.mark(contentsOf: ids.keys)
            }
        case "typeName", "history", "sortShortcut":
            guard hasGridFocus, msg["place"] as? Int == placeToken else { return nil }
            if op == "typeName" { typeName(msg) }
            else if op == "history" {
                browser.performWebCommand(.history(back: msg["back"] as? Bool == true))
            } else if let i = msg["index"] as? Int, browser.webSortKeys.indices.contains(i) {
                browser.performWebCommand(.sort(browser.webSortKeys[i]))
                updateAppearance()
            }
        case "rename":
            if hasGridFocus, msg["place"] as? Int == placeToken { browser.performWebCommand(.rename) }
        case "finishRename": finishRename(msg, in: browser)
        case "gridFocus":
            guard msg["place"] as? Int == placeToken else { return nil }
            let focused = msg["focused"] as? Bool == true
            if gridFocus != focused {
                focusEpoch &+= 1
                gridFocus = focused
                if !focused { gridBridge.cancelTyping() }
            }
        case "range":
            if case .folder = collection.location { webFolderRanges += 1 }
            let t = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            defer { worstRange = max(worstRange, Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - t) / 1e6) }
            guard native55 == nil else {return nil}
            seq55+=1
            var adjusted=msg
            adjusted["seq"]=seq55
            guard var result = gridBridge.range(adjusted,
                requestImages: browser.webRequestsImages,
                stats: { metrics }, card: item) else { rejected += 1; return nil }
            patchQueue.trimToResident()
            result["seq"]=msg["seq"]
            return result
        case "scroll": if native55 == nil { gridBridge.scroll(msg) }
        case "stats": peakDOM = max(peakDOM, msg["dom"] as? Int ?? 0)
        case "open", "select", "newTab":
            openTicket &+= 1
            guard let action = gridBridge.action(msg, place: placeToken, keyboardFocused: hasGridFocus,
                                                 selectedID: browser.webSelection) else { return nil }
            gridBridge.cancelTyping()
            browser.performWebCommand(.card(action.command(multiple: browser.webMultiple), action.id))
        case "filter": filter?()
        case "sort":
            if let key = msg["key"] as? String, let field = BrowserSort.Key(rawValue: key),
               browser.webSortKeys.contains(field) {
                browser.performWebCommand(.sort(field))
                updateAppearance()
            }
        case "favorite":
            browser.performWebCommand(.favorite)
        case "inspector": browser.performWebCommand(.inspector)
        case "context": menu(msg, inSidebar: false)
        default: break
        }
        return nil
    }

    private var gridFocus = false
    private var focusEpoch = 0

    func cancelPendingEdits() { focusEpoch &+= 1 }

    func invalidateEditFocus() {
        editor.cancel()
        gridBridge.cancelTyping()
        renameRequest = nil
        focusEpoch &+= 1
        gridFocus = false
    }

    var hasGridFocus: Bool {
        guard running, gridReady, (native55?.focused == true || (gridFocus && document.ownsInput)), !resetQueued, !showsStart,
              let window = contentWindow, window.isKeyWindow, window.attachedSheet == nil,
              (window.tabGroup?.selectedWindow ?? window) === window,
              lastGrid == collection.location else { return false }
        return true
    }

    // Only the local page can distinguish a focused grid from its text inputs.
    // Recheck after the IPC round trip before committing an operation.
    func withGridFocus(_ action: @escaping @MainActor () -> Void) {
        guard hasGridFocus else { return }
        if native55?.focused == true { action(); return }
        let epoch = focusEpoch, listing = generation, selection = collection.selection.revision
        web.evaluateJavaScript("document.activeElement === document.getElementById('viewport') && !document.getElementById('fileView').hidden") { [weak self] value, _ in
            guard let self, value as? Bool == true, self.hasGridFocus,
                  epoch == self.focusEpoch, listing == self.generation,
                  selection == collection.selection.revision else { return }
            action()
        }
    }

    func routeNavigation(_ event: NSEvent) -> Bool {
        if sidebarFocused { return false }
        guard running, gridReady, !showsStart, !resetQueued, currentSurface != nil,
              tab.phase == .visible, lastGrid == collection.location else { return false }
        if let native55 {
            guard event.type == .keyDown else { return false }
            if !native55.focused {
                guard (123...126).contains(event.keyCode), !document.ownsInput,
                      let window = contentWindow, window.isKeyWindow, window.attachedSheet == nil,
                      !(window.firstResponder is NSTextInputClient),
                      !(window.firstResponder is NSControl) else { return false }
                native55.focus()
            }
            return native55.focused && native55.key(event)
        }
        return document.routeNavigation(event, place: placeToken) { [weak self] command in
            self?.home?.performWebCommand(command == .parent ? .up : .openSelected)
        }
    }

    private var sidebarFocused: Bool {
        guard let panel = shell?.panel else { return false }
        if panel.hasSearchFocus { return true }
        guard let view = panel.window?.firstResponder as? NSView else { return false }
        return view === panel || view.isDescendant(of: panel)
    }
    var ownsInput: Bool {
        if let page = nativeStart, let view = page.window?.firstResponder as? NSView,
           view === page || view.isDescendant(of: page) { return true }
        return sidebarFocused || native55?.focused == true || document.ownsInput
    }
    func focusSearch(_ global: Bool) {
        focusOnMount = false
        if let shell, let panel = shell.panel {
            shell.layoutSubtreeIfNeeded()
            shell.revealSidebar()
            _ = panel.focusSearch(global: global)
            return
        }
        sidebarVisible = true
        scheduleSide()
        web.window?.makeFirstResponder(web)
        send("focusSearch", global)
    }
    func toggleSide() {
        sidebarVisible.toggle()
        scheduleSide()
    }

    private var searching: Bool { sidebarSearch.isSearching }
    private var searchIssue: String? { sidebarSearch.hasIssue ? "Search unavailable" : nil }

    private func scheduleSide() {
        guard running, !sideQueued else { return }
        sidebarRevision += 1
        sideQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            sideQueued = false
            guard running, let home else { return }
            if showsStart && gridReady { refreshStart() }
            if let panel = shell?.panel {
                panel.currentLocation = collection.location
                panel.install(navigation.presentation)
                return
            }
            guard ready else { return }
            let count = searching ? sidebarSearch.matches.count + (searchIssue == nil ? 0 : 1) : navigation.presentation.count
            let payload: [String: Any] = [
                "rev": sidebarRevision, "total": count, "current": searching ? -1 : (navigation.presentation.currentLine ?? -1),
                "visible": sidebarVisible, "query": sidebarSearch.query, "global": sidebarSearch.scope == .indexed,
                "searchID": sidebarSearch.requestID, "resultCount": sidebarSearch.matches.count, "busy": sidebarSearch.isBusy,
                "width": home.sidebarWidth
            ]
            send("sidebar", payload)
        }
    }

    private func side(_ msg: [String: Any]) -> Any? {
        guard let action = msg["action"] as? String, let home else { return nil }
        switch action {
        case "context":
            if msg["rev"] as? Int == sidebarRevision { menu(msg, inSidebar: true) }
        case "focusNative": focusSearch(msg["global"] as? Bool == true)
        case "endResize":
            if let window = contentWindow, window.isKeyWindow,
               web.bounds.contains(web.convert(window.mouseLocationOutsideOfEventStream, from: nil)) {
                NSCursor.arrow.set()
            }
        case "hide": toggleSide()
        case "pick": home.performWebCommand(.pickFolder)
        case "sources":
            let x = msg["x"] as? Double ?? 12
            let y = msg["y"] as? Double ?? 42
            guard (0...web.bounds.width).contains(x), (0...web.bounds.height).contains(y) else { return nil }
            DispatchQueue.main.async { [weak self] in
                guard let self, running else { return }
                self.home?.showPilotSources(in: web, at: CGPoint(x: x, y: web.isFlipped ? y : web.bounds.height - y))
            }
        case "search":
            sidebarSearch.submit(msg["query"] as? String ?? "",
                                 scope: msg["global"] as? Bool == true ? .indexed : .local,
                                 requestID: msg["searchID"] as? Int ?? 0,
                                 order: msg["sort"] as? String,
                                 ascending: msg["ascending"] as? Bool ?? true)
        case "moveFavorite":
            if !searching, let move = gridBridge.sidebarFavoriteMove(msg, revision: sidebarRevision) {
                home.movePilotFavorite(move.folder, before: move.before)
            }
        case "reveal":
            sidebarSearch.clear()
            home.performWebCommand(.revealFolder)
            scheduleSide()
        case "range":
            return gridBridge.sidebarRange(msg, revision: sidebarRevision,
                                           searchResults: searching ? sidebarSearch.matches : nil, searchIssue: searchIssue)
        case "open", "newTab", "toggle", "fold":
            let destination = gridBridge.sidebarAction(msg, revision: sidebarRevision,
                                                       searchResults: searching ? sidebarSearch.matches : nil)
            home.routeSidebar(destination)
        default: break
        }
        return nil
    }

    @objc private func syncToolbarStyle() {
        guard ready, !stopped else { return }
        web.evaluateJavaScript("window.pilot.toolbarStyle?.('\(MissionToolbarStyle.current.rawValue)')", completionHandler: nil)
    }

    private func pageReady() {
        guard !stopped else { return }
        guard Bundle.main.object(forInfoDictionaryKey: "LoupeZoomLab") as? Bool == true else { finishPageSetup(); return }
        // Install the native mount before the first listing can schedule DOM demand.
        documentEpoch &+= 1
        let epoch = documentEpoch
        Task { [weak self] in
            let script = await Self.labScript.value
            guard let self, !stopped, epoch == documentEpoch else { return }
            if let script {
                do { _ = try await web.evaluateJavaScript(script + "\n;void 0") }
                catch { DebugLog.log("Grid shell unavailable, keeping web layout: \(error)") }
            }
            guard !stopped, epoch == documentEpoch else { return }
            finishPageSetup()
        }
    }

    private func finishPageSetup() {
        ready = true
        if nativeGrid { restarting = false }
        syncToolbarStyle()
        onDocumentReady?()
        if nativeGrid {
            document.send("folderSidebar", ["gen": generation, "place": placeToken])
        } else if showsStart { refreshStart(force: true) } else { invalidate() }
        scheduleSide()
    }

    private func processTerminated() {
        if nativeGrid || nativeStart != nil {
            documentEpoch &+= 1
            requestedDocument = false
            ready = false
            return
        }
        labOwner?.zoomTransit.end()
        cancelZoomWork()
        guard !stopped else { return }
        guard !restarting else { native?(); return }
        restarting = true
        restore = home?.webAnchor
        clearWindow()
        home?.webPaused = true
        load()
        home?.webPaused = !running
    }
}

extension WebFilePilot {
    func currentCard(_ index: Int, _ id: String) -> Bool {
        index >= first55 && collection.index(of: id) == index
    }
    var total55: Int {collection.entries.count}
    var count55: Int { lastURL == nil ? 0 : collection.containerCount }
    var dateGroups55: [(title: String, count: Int)] {
        collection.location == .source(HomeCollections.recent) ? collection.dateSections ?? [] : []
    }
    var heading55: String? { lastURL == nil ? labOwner?.directFolder?.locationTitle : nil }
    var first55: Int {collection.visibleStart}
    var primary55: Int? {collection.selection.primaryID.flatMap(collection.index(of:))}
    func id55(_ i:Int)->String? {ids[i]}
    static func photoBadges(_ facts: FileFacts?, format: String, inline: Bool) -> [String] {
        var badges = FileFactsText.badges(facts, format: format).map { $0.text }
        if inline, let w = facts?.width, let h = facts?.height, w > 0, h > 0 {
            badges.append("\(w) × \(h)")
        }
        return badges
    }
    func cell55(_ i:Int,_ box:CGRect,showName:Bool,meta:Bool,cover:Bool,overlayName:Bool = false)->Cell55? {
        guard let id=ids[i],collection.index(of:id)==i else {return nil}
        guard let entry=tab.cards.entry(id,in:collection) else {return nil}
        let marks=tab.cards.marks(id,in:collection)
        let resident=images.residentJPEG(at:i)
        let mosaic = nativeCovers[id]
        let textureKey=mosaic?.key ?? resident.map { "jpeg-\($0.revision)" } ?? id
        let collectionCard = lastURL == nil
        let folder = i < count55 || (collectionCard && entry.isContainer)
        let caption=CGRect(x:box.minX,y:box.maxY+6,width:box.width,height:18)
        let detail=CGRect(x:box.minX,y:caption.minY+(showName ? 18 : 0),width:box.width,height:16)
        let info = meta || folder ? BrowserGridCard.item(index:i,entry:entry,marks:marks,isCollection:collectionCard,imageSource:nil) : [:]
        var cell = Cell55(key:textureKey,jpeg:resident?.data,rect:box,caption:showName ? caption:.zero,
                      title:showName ? entry.name:"",selected:marks.selected,folder:folder,cover:cover || folder,
                      detail:meta ? info["detail"] as? String ?? "":"",
                      detailRect:meta || (folder && showName) ? detail:.zero,
                      unseen:marks.unseen,last:marks.lastOpened,paired:marks.paired,
                      state:info["state"] as? String ?? entry.badge ?? "",dimmed:entry.isDimmed || marks.unavailable,
                      progress:entry.summary?.viewed ?? entry.progress ?? 0,
                      active:marks.selected && collection.selection.primaryID==id,
                      folderCount:folder ? entry.summary?.photos ?? entry.count:nil)
        if !folder && meta {
            let inline = !collectionCard && cover && (!showName || overlayName)
            cell.mediaBadges = Self.photoBadges(entry.facts, format: entry.url.pathExtension, inline: inline)
            if inline { cell.detail = ""; cell.detailRect = .zero }
        }
        if collectionCard, let image = mosaic?.image, let url = tab.cards.entry(id, in: collection)?.url,
           FolderArtwork.shared.image(url) === image {
            cell.rect = FolderArtwork.fitted(image, in: box)
        }
        cell.mosaic = mosaic?.image
        return cell
    }
    func sceneStatus(_ atPhotos:Bool) {
        send("sceneStatus",["gen":generation,"atPhotos":atPhotos,"cached":images.count,
                            "jpegKB":images.bytes/1024,"selectedCount":collection.visibleSelectionCount])
    }
    func up55() { home?.performWebCommand(.up) }
    func anchor55(_ i:Int,_ top:Double,_ delta:Double) {
        gridBridge.scroll(["gen":generation,"anchor":i,"top":top,"offset":delta])
    }
    func demand55(_ indices:[Int],_ visible:Int,_ width:Double,_ cover:Double,_ aspect:CGFloat) {
        guard running,!resetQueued,let home else {return}
        folders?.setPilotCoverAspect(aspect)
        seq55+=1
        let extended = indices.count > BrowserImageStore.maxItems
        let entries = collection.entries
        guard indices.allSatisfy({ entries.indices.contains($0) }) else { return }
        if extended {
            expandedIDs = Dictionary(uniqueKeysWithValues: indices.map { ($0, entries[$0].id) })
            expandedRanks = Dictionary(indices.map { (entries[$0].id, $0) }, uniquingKeysWith: { a, _ in a })
        } else {
            expandedIDs = nil; expandedRanks = nil
        }
        let folderCount = count55
        let slots = extended ? Array(indices.filter { $0 >= folderCount }.prefix(BrowserImageStore.maxItems)) : indices
        let visibleSlots = extended ? indices.prefix(visible).filter { $0 >= folderCount }.count : visible
        guard gridBridge.demand(generation:generation,sequence:seq55,indices:slots,visible:min(visibleSlots,slots.count),
                               width:ceil(width),coverWidth:ceil(cover),requestImages:!extended && home.webRequestsImages) else { return }
        if extended && home.webRequestsImages {
            tab.requestImages(indices.map { entries[$0].id }, visible: visible, width: ceil(width), coverWidth: ceil(cover))
        }
        if !nativeCovers.isEmpty {
            nativeCovers = nativeCovers.filter { byID[$0.key] != nil }
        }
        patchQueue.trimToResident()
    }
    func isAvailable(_ index: Int) -> Bool {
        collection.entries.indices.contains(index) && !tab.cards.isUnavailable(collection.entries[index])
    }

    func nativeShortcut(_ event: NSEvent) -> Bool {
        guard let home, hasGridFocus else { return false }
        let flags = event.modifierFlags.intersection([.option, .command, .control, .shift])
        if flags == .command && [33,30].contains(event.keyCode) {
            home.performWebCommand(.history(back: event.keyCode == 33))
            return true
        }
        if flags == .option {
            let i = Int(event.keyCode) - 18
            if (0...2).contains(i), home.webSortKeys.indices.contains(i) {
                home.performWebCommand(.sort(home.webSortKeys[i]))
                updateAppearance()
                return true
            }
            if let style = gridAppearance?(collection.location) {
                if event.keyCode == 17 {
                    onGridChange?(.style(style.style == .square ? .aspect : .square), collection.location)
                    return true
                }
                if event.keyCode == 45 {
                    onGridChange?(.names(style.names.next), collection.location)
                    return true
                }
            }
        }
        guard flags.isSubset(of: .shift), let key = event.characters, key.count == 1,
              let scalar = key.unicodeScalars.first, scalar.value >= 33, scalar.value < 0xf700 else { return false }
        if key == "/" || key == "?" { focusSearch(flags.contains(.shift)); return true }
        if !event.isARepeat { typeName(["key": key, "overview": flags.isEmpty && event.keyCode == 17]) }
        return true
    }

    func select55(_ i:Int, extending: Bool = false) {
        guard let home,collection.entries.indices.contains(i),!resetQueued else{return}
        home.performWebCommand(.card(BrowserCardCommand(multiple:home.webMultiple,middle:false,command:false,shift:extending,double:false),collection.entries[i].id))
    }

    func pick55(_ i:Int,_ frame:CGRect,cover:Bool,double:Bool,flags:NSEvent.ModifierFlags,menu:Bool,middle:Bool) {
        guard let grid = native55, let home, running, !resetQueued, lastGrid == collection.location,
              i >= first55, let id = ids[i], collection.index(of:id) == i else { return }
        if menu {
            home.webMenu(id: id)?.popUp(positioning: nil, at: NSPoint(x: frame.midX, y: frame.midY), in: grid)
            return
        }
        guard isAvailable(i) else { return }
        let action = BrowserCardCommand(multiple: home.webMultiple, middle: middle,
            command: flags.contains(.command), shift: flags.contains(.shift), double: double)
        gridBridge.cancelTyping()
        openTicket &+= 1
        if case .folder = collection.location, action.open == .open, let owner = labOwner, let live = owner.directFolder?.container,
           let entry = tab.cards.entry(id, in: collection), entry.kind == .file, !PDFFile.matches(entry.url) {
            let transit = owner.zoomTransit
            transit.input59 = CACurrentMediaTime()
            transit.nativeCrop = cover
            transit.wantsLift = true
            let cell = cell55(i, frame, showName: false, meta: false, cover: cover)
            transit.begin(grid: grid, cell: cell, view: owner.viewerView, web: live, shot: nil,
                          live: live, source: [], url: entry.url.quicklyStandardized, nativeRect: frame, cardID: id)
            transit.input59 = nil
        }
        home.performWebCommand(.card(action,id))
        grid.invalidateFrame()
    }
}
