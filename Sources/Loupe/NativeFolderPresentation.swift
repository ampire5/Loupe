import AppKit
import LoupeCore
import HomeScreenKit
import HomeScreenModel

/// Coordinates native folder grid, Start, and sidebar presentation.
@MainActor final class NativeFolderPresentation: NSObject {
    private let tab: BrowserTab
    private let collection: BrowserCollection
    private let navigation: SidebarNavigation
    private weak var home: DirectFolderHost?
    private weak var folders: FolderBrowserSource?
    private let gridBridge: BrowserGridBridge
    let images: BrowserImageStore
    private var contentWindow: NSWindow? { shell?.window }
    var recents: () -> [RecentEntry] = { [] }
    var navigateStart: ((MissionStartPage.Route) -> Void)?
    var openRecent: ((RecentEntry, HomeCardAction) -> Void)?
    var startStore: ThumbnailStore?
    private var startEntries: [RecentEntry] = []
    private var startPlaces: [HomeSidebarRow] = []
    private var startFavorites: [HomeSidebarRow] = []
    private var startWork: Task<Void, Never>?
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
    weak var labOwner: ViewerWindowController?
    var native55: Native55? { labOwner?.scene55.grid(for:self) }
    private var seq55=0
    private var shell: FolderShell67? {
        return labOwner?.directFolder?.gridMount
    }
    private var nativeGrid: Bool { shell?.local == true }
    private var nativeStart: NativeStart69? { showsStart ? shell?.startPage : nil }
    private var gridReady: Bool { nativeGrid || nativeStart != nil }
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
        }
    }

    private func configureShell() {
        guard let shell else { return }
        let grid = currentSurface != nil
        shell.configure(local: grid, pinned: sidebarVisible)
        home?.syncGridTools()
        guard grid else { focusOnMount = false; return }
        shell.changed = { [weak self] in self?.presentFolderGrid() }
        shell.chrome?.gridHost = home
        home?.gridTools.details.delegate = shell.chrome
        shell.chrome?.gridChanged = { [weak self] in self?.presentFolderGrid() }
        shell.chrome?.showSiblings = { [weak self] sender in
            self?.labOwner?.directFolder?.header.showCurrentSiblings(from: sender)
        }
        shell.chrome?.send = { [weak self] message in self?.receive(message) }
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

    // The shell owns the viewport before the Start page is populated.
    @discardableResult private func presentFolderGrid() -> Bool {
        guard let shell, shell.local, running, !resetQueued, !showsStart,
              lastGrid == collection.location, currentSurface != nil,
              total55 > 0, let owner = labOwner, owner.directFolder != nil, let home else { return false }
        let style = gridAppearance?(collection.location)
        let collectionCards = currentSurface != "folder"
        let zen = Settings.shared.config.zenMode
        let saved = Self.preferences.integer(forKey: "FolderThumbnailWidth")
        var preferences = FolderGridLayout.Preferences(
            photoTarget: liveTargets?.photo ?? home.cardSize.rounded(),
            folderTarget: liveTargets?.folder ?? CGFloat((110...310).contains(saved) ? saved : 195),
            linked: true,
            folderStyle: .init(rawValue: style?.folderStyle.rawValue ?? "") ?? .posters,
            square: style?.style.rawValue == "square", independentFolderCoverAspect: false,
            captionPlacement: zen ? .off : collectionCards ? .below : (.init(rawValue: style?.names.rawValue ?? "") ?? .below),
            metadata: !zen && (style?.metadata ?? false), namesBelowFrom: GridMetrics().namesBelowFrom)
        preferences.density = home.density
        preferences.presentation = home.folderMode
        if home.minimalGrid { preferences.metadata = false; preferences.captionPlacement = .off }
        let metadataMode = GridMetadataMode.read()
        let input = FolderGridPresentation(bounds: shell.viewport.bounds, preferences: preferences, generation: generation,
            count: total55, folders: count55, folded: first55 > 0, referenceWidth: shell.bounds.width, hoverMetadata: !zen && metadataMode != .hidden && (home.minimalGrid || metadataMode == .hover),
            squareHover: SquareHoverMode.read(), zen: zen)
        guard owner.scene55.present(self, input, shell.viewport) else { return false }
        if focusOnMount, let window = shell.window {
            focusOnMount = false
            if window.firstResponder === window || window.firstResponder == nil { native55?.focus() }
        }
        nativePlaceChanged = false
        if let id = returnCardID {
            if let index = collection.index(of: id), currentCard(index, id) {
                if collection.selection.primaryID != id {
                    collection.select(.single, id: id, visibleFrom: 0)
                }
                tab.cards.lastOpenedID = id
                native55?.revealReturn(index)
            } else if returnListingSettled {
                cancelReturnCard()
            }
        } else if let end = chapterEnd, collection.location == .folder(end), total55 > 0 {
            native55?.seek(1)
            chapterEnd = nil
        } else if let anchor = nativeAnchor, let index = anchor.target(count: total55, index: collection.index(of:)) {
            native55?.reveal(index, offset: anchor.offset)
        }
        nativeAnchor = nil
        return true
    }

    func nativeFramePresented() {
        guard running, let grid = native55 else { return }
        if let id = returnCardID, !resetQueued, returnListingSettled,
           collection.selection.primaryID == id, grid.valid62(id),
           let rect = grid.selectedRect(id), grid.bounds.intersects(rect) {
            cancelReturnCard()
        }
        finishReveal()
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
            shell?.chrome?.status(["volume": space])
        }
    }

    var gridAppearance: ((BrowserLocation) -> BrowserGridAppearance)?
    var onGridChange: ((BrowserGridAppearance.Change, BrowserLocation) -> Void)?
    var filter: (() -> Void)?
    var onFolderPictureChange: (() -> Void)?
    var generation: Int { gridBridge.generation }
    private(set) var running = false
    var ranges: Int { gridBridge.ranges }
    var peakWindow: Int { gridBridge.peakWindow }
    private(set) var phases: [String] = []
    private var active = false
    private var resetQueued = false
    private var returnCardID: String?
    private var returnListingSettled: Bool {
        let status = tab.listingStatus
        return !status.isWaiting && (status.phase == .complete || status.phase == .failed)
    }

    func requestReturnCard(_ id: String) {
        returnCardID = id
        restore = nil
        nativeAnchor = nil
        pending56 = nil
        chapterEnd = nil
        invalidate()
    }

    func cancelReturnCard() { returnCardID = nil }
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
    var benchControlsDemand = false
    private var expandedIDs: [Int:String]?
    private var expandedRanks: [String:Int]?
    private var nativeCovers: [String: (image: CGImage, key: String, samples: [CGImage])] = [:]
    var folderScrub: (id: String, fraction: CGFloat)?
    private var coverRevision: UInt64 = 0
    private var coverBytes: Int {
        nativeCovers.values.reduce(0) { $0 + $1.image.bytesPerRow * $1.image.height }
    }
    private var byID: [String: Int] { expandedRanks ?? gridBridge.byID }
    private var ids: [Int: String] { expandedIDs ?? gridBridge.ids }
    private var location: BrowserLocation?
    private var lastURL: URL?
    private var lastGrid: BrowserLocation?
    static let gridSources: Set<String> = [CollectionSource.libraryID, HomeCollections.recent, HomeFavorites.sourceID, HomeCollections.sessions]
    private var currentSurface: String? {
        Self.gridSurface(collection.location) ?? (home?.photosInfo == nil ? nil : "photos")
    }

    static func gridSurface(_ location: BrowserLocation) -> String? {
        switch location {
        case .places: return "places"
        case .source(CollectionSource.libraryID): return "objects"
        case .source(HomeCollections.sessions): return "sessions"
        case .folder: return "folder"
        case .source(HomeCollections.recent): return "recent"
        case .source(HomeFavorites.sourceID): return "favorites"
        default: return nil
        }
    }

    private static let preferences = UserDefaults.standard
    private var startSize: Int {
        let n = Self.preferences.integer(forKey: "StartThumbnailWidth")
        return (110...280).contains(n) ? n : 150
    }
    private func gridSizes(_ browser: DirectFolderHost) -> [String: Any] {
        let defaults = Self.preferences
        let separate = shell == nil && defaults.bool(forKey: "SeparateFolderScale")
        let folder = defaults.integer(forKey: "FolderThumbnailWidth")
        return ["photo": Int(browser.cardSize.rounded()), "linked": !separate,
                "folder": (110...310).contains(folder) ? folder : 0]
    }

    private func commitSize(_ msg: [String: Any], browser: DirectFolderHost) {
        guard let value = msg["value"] as? Int else { return }
        if showsStart {
            if msg["surface"] as? String == "start", (110...280).contains(value) {
                Self.preferences.set(value, forKey: "StartThumbnailWidth")
            }
            return
        }
        guard msg["surface"] as? String == "grid", msg["place"] as? Int == placeToken, lastGrid == collection.location,
              (60...960).contains(value) else { return }
        if case .folder = collection.location, let linked = msg["linked"] as? Bool {
            Self.preferences.set(!linked, forKey: "SeparateFolderScale")
            if let folder = msg["folder"] as? Int, (110...310).contains(folder) {
                Self.preferences.set(folder, forKey: "FolderThumbnailWidth")
            }
        }
        liveTargets = nil
        defer { presentFolderGrid() }
        if Int(browser.cardSize.rounded()) != value { browser.cardSize = CGFloat(value) }
        if Settings.shared.config.browserCardSize != value {
            Settings.shared.saveAsDefault(["browser-card-size": String(value)])
        }
    }
    private var placeToken = 0
    private var sideQueued = false
    var onSidebarVisibility: ((Bool) -> Void)?
    private(set) var sidebarVisible = true {
        didSet { if oldValue != sidebarVisible { configureShell(); onSidebarVisibility?(sidebarVisible) } }
    }
    private var stopped = false

    init(home: DirectFolderHost, folders: FolderBrowserSource) {
        tab = home.browserTab
        collection = tab.collection
        navigation = tab.sidebar
        self.home = home
        self.folders = folders
        sidebarVisible = home.isSidebarVisible
        images = BrowserImageStore()
        gridBridge = BrowserGridBridge(tab: tab, images: images)
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(metadataChanged),
            name: GridMetadataMode.changed, object: nil)
        home.attachShell { [weak self] in self?.receiveWindowEvent($0) }
        images.changed = { [weak self] index in
            guard let self, running else { return }
            if case .folder = collection.location { onFolderPictureChange?() }
            if ids[index] != nil { native55?.invalidateFrame() }
        }
    }

    // All parked tabs together share one additional live window's limits.
    private final class Parked {
        weak var page: NativeFolderPresentation?
        init(_ page: NativeFolderPresentation) { self.page = page }
    }
    private static var parked: [Parked] = []

    private func leavePool() {
        Self.parked.removeAll { $0.page == nil || $0.page === self }
    }

    private func discardPage() {
        folders?.trimParkedImages()
        if native55?.frozen63 == true {
            native55?.pause(true)
        }
        if labOwner?.directFolder?.container.coveringViewer == true { labOwner?.zoomTransit.end() }
        clearWindow()
    }

    private func parkWindow() {
        images.pause()
        leavePool()
        // A single warm return target. Trim its predecessor once, without
        // disturbing selection, filter or scroll anchor.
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
            browser.showsGrid = grid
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
        shell?.setSidebarActive(running)
        startWork?.cancel()
        startWork = nil
        if moved {
            restore = browser.browserAnchor
            if start || startPublished { discardPage() }
        }
        if running {
            browser.presentationPaused = false
            folders.isPaused = false
            if !moved { restore = browser.browserAnchor }
            if start { refreshStart(force: true) } else { invalidate() }
            scheduleSide()
        } else {
            browser.presentationPaused = true
            if active { folders.isPaused = true } else if visible { folders.isPaused = false }
            if keepWindow && !moved && nativeGrid && (!images.ranks.isEmpty || startPublished || native55?.frozen63 == true) { parkWindow() }
            else { discardPage() }
        }
    }

    private func cancelZoomWork() {
        if labOwner?.directFolder?.page === self { labOwner?.zoomTransit.cancelReturn() }
        cancelReturnCard()
        neighborTask?.cancel(); neighborTask=nil; pending56=nil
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
        clearWindow()
        home?.detachPresentation()
        folders?.onPilotJPEG = nil
    }

    private func receiveWindowEvent(_ event: FolderPresentationEvent) {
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
        case .patch(let id):
            guard running else { return }
            if id.isEmpty || byID[id] != nil { native55?.invalidateFrame() }
        case let .image(id, image):
            guard running, let i = byID[id] else { return }
            if nativeGrid, !benchEncodeCovers, i < count55 || currentSurface != "folder" {
                if let image {
                    if nativeCovers[id]?.image === image { return }
                    coverRevision &+= 1
                    let folder = tab.cards.entry(id, in: collection)?.url
                    let shared = folder.flatMap { FolderArtwork.shared.textureKey(image, for: $0) }
                    let samples = folder.map { FolderArtwork.shared.samples($0, matching: image) } ?? []
                    nativeCovers[id] = (image, shared ?? "cover-\(coverRevision)", samples)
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

    private func clearWindow() {
        startWork?.cancel()
        startWork = nil
        startPublished = false
        startEntries.removeAll()
        startFavorites.removeAll()
        startPlaces.removeAll()
        expandedIDs = nil; expandedRanks = nil
        nativeCovers.removeAll()
        gridBridge.reset()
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
        }
        if changed || rootsChanged { startRevision += 1 }
        startFavorites = roots.favorites
        startPlaces = roots.places
        startPublished = true
        guard let page = nativeStart else { return }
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
        nativeStart?.hasPicture(slot) ?? false
    }

    private func putStartPicture(_ image: CGImage, at slot: Int) {
        nativeStart?.put(image, at: slot)
    }

    private func handleStart(_ message: [String: Any], sender: NSView? = nil) {
        guard startPublished, collection.location == MissionStartPage.location,
              message["gen"] as? Int == startRevision, let action = message["action"] as? String else { return }
        let i = message["i"] as? Int ?? -1
        switch action {
        case "menu":
            guard startEntries.indices.contains(i) else { return }
            guard let anchor = sender, let window = anchor.window else { return }
            let point = anchor.convert(window.mouseLocationOutsideOfEventStream, from: nil)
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
            home?.performFolderCommand(.navigate(list[i].location))
        case "overview": overview?()
        case "chooseFolder": navigateStart?(.chooseFolder)
        case "files": navigateStart?(.files)
        case "recent": navigateStart?(.recent)
        case "favorites": navigateStart?(.favorites)
        case "sessions": navigateStart?(.sessions)
        case "categories": navigateStart?(.categories)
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
                title = browser.locationTitle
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
            if !retain { clearWindow() }
            let phase = status.phase.rawValue
            if phases.last != phase { phases = Array((phases + [phase]).suffix(16)) }
            if moved {
                placeToken += 1
                spaceTask?.cancel()
                space = ""
                if let url { readSpace(url) }
            }
            var message: [String: Any] = [
                "gen": generation, "title": title, "place": placeToken, "surface": surface,
                "selectedCount": collection.visibleSelectionCount, "folded": collection.visibleStart > 0,
                "total": total55, "folders": surface == "folder" ? collection.containerCount : 0,
                "phase": phase, "retain": retain
            ]
            message["sourceNoun"] = ["places": "place", "sessions": "session", "recent": "item", "favorites": "favorite"][surface] ?? "collection"
            message["waiting"] = status.isWaiting
            message["failureReason"] = status.failureReason
            message["volume"] = space
            message["sizes"] = gridSizes(browser)
            message["options"] = gridAppearance?(collection.location).message
            message["sortKeys"] = surface == "favorites" ? [] : browser.sortKeys.map(\.rawValue)
            message["emptyHint"] = status.emptyMessage ?? (surface == "recent" ? "Recently opened items will appear here." :
                (surface == "favorites" ? "Control-click a folder and choose Add to Favorites." : "No files"))
            if let photos = browser.photosInfo {
                message["sourceNoun"] = photos.noun
                message["emptyHint"] = status.emptyMessage ?? photos.emptyHint
            }
            lastURL = url
            lastGrid = collection.location
            if moved { nativePlaceChanged = true; liveTargets = nil; nativeAnchor = nil }
            if nativeGrid {
                if let anchor { nativeAnchor = anchor }
                if total55 == 0 && !status.isWaiting { labOwner?.scene55.detach(self) }
                shell?.apply(message)
                if total55 == 0 {
                    if returnListingSettled { cancelReturnCard() }
                    finishReveal()
                }
            }
            updateAppearance()
        }
    }

    @objc private func metadataChanged() { updateAppearance() }

    func updateAppearance() {
        nativeStart?.refreshCaptions()
        guard running, let browser = home, currentSurface != nil else { return }
        guard nativeGrid else { return }
        presentFolderGrid()
        let favorite = browser.isFavorite
        var state: [String: Any] = ["favorite": favorite, "sizes": gridSizes(browser),
            "inspector": browser.inspectorVisible, "sort": collection.sortChoice.current.key.rawValue,
            "ascending": collection.sortChoice.current.ascending]
        state["options"] = gridAppearance?(collection.location).message
        shell?.chrome?.appearance(state)
        browser.syncGridTools()
    }

    var metrics: [String: Any] {
        ["selectedCount": collection.visibleSelectionCount, "cached": images.count, "window": ids.count, "peakWindow": peakWindow, "jpegKB": images.bytes / 1024, "peakKB": images.peakBytes / 1024,
         "raw": images.raw, "encoded": images.encoded, "queuePeak": images.peakQueue,
         "dropped": images.dropped, "ranges": ranges]
    }

    private func typeName(_ key: String, idleShortcut: (() -> Void)?) {
        let epoch = focusEpoch
        gridBridge.typeName(key, overviewKey: idleShortcut != nil,
                            at: ProcessInfo.processInfo.systemUptime, overview: { idleShortcut?() }) { [weak self] id, index in
            guard let self, self.hasGridFocus, self.focusEpoch == epoch else { return }
            self.home?.performFolderCommand(.card(BrowserCardCommand(multiple: false, middle: false, command: false, shift: false, double: false), id))
            if let grid = self.native55 { grid.reveal(index); return }
        }
    }

    private struct RenameRequest {
        let token = UUID()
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
                finishRename(request, name: name, in: browser)
            }
            return
        }
        renameRequest = nil
    }

    private func finishRename(_ request: RenameRequest, name: String, in browser: DirectFolderHost) {
        guard renameRequest?.token == request.token else { return }
        renameRequest = nil
        guard request.generation == generation, ownsInput, contentWindow?.isKeyWindow == true,
              contentWindow?.attachedSheet == nil, !name.contains("\0") else {
            return
        }
        let epoch = focusEpoch
        Task { @MainActor [weak self, weak browser] in
            guard let self, let browser, running, ownsInput, epoch == focusEpoch,
                  contentWindow?.isKeyWindow == true, contentWindow?.attachedSheet == nil,
                  request.generation == generation, !resetQueued, lastGrid == collection.location else {
                return
            }
            do {
                try await browser.renameFolderEntry(id: request.id, revision: request.revision, name: name)
            } catch {
                if !(error is CancellationError), running, epoch == focusEpoch, request.generation == generation,
                   collection.selection.revision == request.revision {
                    NSSound.beep()
                    browser.performFolderCommand(.rename)
                }
            }
        }
    }

    private func receive(_ msg: [String: Any]) {
        guard running, gridReady, let browser = home, currentSurface != nil,
              lastGrid == collection.location, !resetQueued,
              msg["gen"] as? Int == generation, msg["place"] as? Int == placeToken,
              let op = msg["op"] as? String else { return }
        switch op {
        case "zoomWindow":
            if let window = contentWindow, window.isKeyWindow { MissionTitleAction.zoom(window) }
        case "neighbor56":
            if let step = msg["step"] as? Int, step == -1 || step == 1 { neighbor(step) }
        case "sceneJump": native55?.jump()
        case "size": commitSize(msg, browser: browser)
        case "gridOption":
            if let change = BrowserGridAppearance.change(msg, place: placeToken) {
                onGridChange?(change, collection.location)
            }
        case "folderSection":
            if let folded = msg["folded"] as? Bool, collection.setFoldersFolded(folded) {
                shell?.chrome?.status(["folded": folded])
                presentFolderGrid()
                native55?.invalidateFrame()
            }
        case "sort":
            if let key = msg["key"] as? String, let field = BrowserSort.Key(rawValue: key),
               browser.sortKeys.contains(field) {
                browser.performFolderCommand(.sort(field))
                updateAppearance()
            }
        case "favorite": browser.performFolderCommand(.favorite)
        case "inspector": browser.performFolderCommand(.inspector)
        default: break
        }
    }

    private var focusEpoch = 0

    func cancelPendingEdits() { focusEpoch &+= 1 }

    func invalidateEditFocus() {
        editor.cancel()
        gridBridge.cancelTyping()
        renameRequest = nil
        focusEpoch &+= 1
    }

    var hasGridFocus: Bool {
        guard running, gridReady, native55?.focused == true, !resetQueued, !showsStart,
              let window = contentWindow, window.isKeyWindow, window.attachedSheet == nil,
              lastGrid == collection.location else { return false }
        return true
    }

    func withGridFocus(_ action: @escaping @MainActor () -> Void) {
        if hasGridFocus { action() }
    }

    func routeNavigation(_ event: NSEvent) -> Bool {
        if sidebarFocused { return false }
        guard event.type == .keyDown, running, gridReady, !showsStart, !resetQueued, currentSurface != nil,
              tab.phase == .visible, lastGrid == collection.location,
              let window = contentWindow, window.isKeyWindow, window.attachedSheet == nil else { return false }
        if let native55 {
            if !native55.focused {
                // AppKit may leave focus on the window or the covered viewer after
                // a grid transition. Restore it before dispatching any grid shortcut.
                guard !(window.firstResponder is NSTextInputClient),
                      !(window.firstResponder is NSControl) else { return false }
                native55.focus()
            }
            return native55.focused && native55.key(event)
        }
        return false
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
        return sidebarFocused || native55?.focused == true
    }
    func focusSearch(_ global: Bool) {
        focusOnMount = false
        if let shell, let panel = shell.panel {
            shell.layoutSubtreeIfNeeded()
            shell.revealSidebar()
            _ = panel.focusSearch(global: global)
            return
        }
    }
    func applySidebarPreference() {
        let pinned = Settings.shared.config.homeSidebar
        guard sidebarVisible != pinned else { return }
        sidebarVisible = pinned
        scheduleSide()
    }

    func toggleSide() {
        sidebarVisible.toggle()
        Settings.shared.saveAsDefault(["home-sidebar": sidebarVisible ? "yes" : "no"])
        scheduleSide()
    }

    private var searching: Bool { shell?.panel?.isSearching == true }
    private func scheduleSide() {
        guard running, !sideQueued else { return }
        sideQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            sideQueued = false
            guard running else { return }
            if showsStart && gridReady { refreshStart() }
            if let panel = shell?.panel {
                panel.currentLocation = collection.location
                panel.install(navigation.presentation)
                return
            }
        }
    }
}

extension NativeFolderPresentation {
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
    func id55(_ i:Int, allowUndemanded: Bool = false)->String? {
        ids[i] ?? (allowUndemanded && collection.entries.indices.contains(i) ? collection.entries[i].id : nil)
    }
    static func photoBadges(_ facts: FileFacts?, format: String, inline: Bool) -> [String] {
        var badges = FileFactsText.badges(facts, format: format).map { $0.text }
        if inline, let w = facts?.width, let h = facts?.height, w > 0, h > 0 {
            badges.append("\(w) × \(h)")
        }
        return badges
    }
    func cell55(_ i:Int,_ box:CGRect,showName:Bool,meta:Bool,cover:Bool,overlayName:Bool = false, allowUndemanded: Bool = false)->Cell55? {
        guard let id=id55(i, allowUndemanded: allowUndemanded),collection.index(of:id)==i else {return nil}
        guard let entry=tab.cards.entry(id,in:collection) else {return nil}
        let marks=tab.cards.marks(id,in:collection)
        let resident=ids[i] == id ? images.residentJPEG(at:i) : nil
        let mosaic = nativeCovers[id]
        let textureKey=mosaic?.key ?? resident.map { "jpeg-\($0.revision)" } ?? id
        let collectionCard = lastURL == nil
        let folder = i < count55 || (collectionCard && entry.isContainer)
        let caption=CGRect(x:box.minX,y:box.maxY+6,width:box.width,height:18)
        let detail=CGRect(x:box.minX,y:caption.minY+(showName ? 18 : 0),width:box.width,height:16)
        let inline = !collectionCard && cover && (!showName || overlayName)
        let info = meta || folder
            ? GridCardText.make(entry: entry, isCollection: collectionCard, includeDetail: meta && (folder || !inline))
            : (detail: "", state: entry.badge ?? "")
        var cell = Cell55(key:textureKey,jpeg:resident?.data,rect:box,caption:showName ? caption:.zero,
                      title:showName ? entry.name:"",selected:marks.selected,folder:folder,cover:cover,
                      detail:info.detail,
                      detailRect:meta || (folder && showName) ? detail:.zero,
                      unseen:marks.unseen,last:marks.lastOpened,paired:marks.paired,
                      state:info.state,dimmed:entry.isDimmed || marks.unavailable,
                      progress:entry.summary?.viewed ?? entry.progress ?? 0,
                      active:marks.selected && collection.selection.primaryID==id,
                      folderCount:folder && meta ? entry.summary?.photos ?? entry.count:nil)
        if !folder && meta {
            cell.mediaBadges = Self.photoBadges(entry.facts, format: entry.url.pathExtension, inline: inline)
            if inline { cell.detailRect = .zero }
        }
        if collectionCard, let image = mosaic?.image,
           FolderArtwork.shared.image(entry.url) === image {
            cell.rect = FolderArtwork.fitted(image, in: box)
        }
        cell.mosaic = mosaic?.image
        if folder { cell.fallbackID = id }
        if folder, let samples = mosaic?.samples, box.width >= 104, let home {
            let count = samples.count
            if count > 0 {
                let hover = folderScrub.flatMap { $0.id == id ? min(count - 1, Int($0.fraction * CGFloat(count))) : nil }
                let mode = home.folderMode
                let indexes: [Int]
                if let hover { indexes = [hover] }
                else if mode == .posters { indexes = [0] }
                else if mode == .strips { indexes = MediaPresentation.samples(count: MediaPresentation.stripCount(width: box.width), available: count) }
                else if mode == .sheets || (mode == .cover && !cover) { indexes = Array(samples.indices) }
                else { indexes = [] }
                if !indexes.isEmpty {
                    cell.key += "-\(mode.rawValue)-\(cover)-\(indexes)"
                }
                let adaptive = mode == .cover && indexes.count > 1
                    ? AdaptiveFolderCover.cells(aspects: samples.map { CGFloat($0.width) / CGFloat($0.height) },
                                                in: CGRect(origin: .zero, size: box.size)) : []
                // Fit the whole strip as one row. Equal widths would leave a staircase
                // of letterboxes when a portrait sits between two landscape photos.
                let stripWidths: [CGFloat] = mode == .strips && !cover && indexes.count > 1
                    ? indexes.map { CGFloat(samples[$0].width) / CGFloat(samples[$0].height) } : []
                let totalWidth = stripWidths.reduce(0, +)
                var left: CGFloat = 0
                for (slot, index) in indexes.enumerated() {
                    let cols = mode == .sheets && indexes.count > 2 ? 2 : indexes.count
                    let rows = (indexes.count + cols - 1) / cols
                    var rect = CGRect(x: CGFloat(slot % cols) / CGFloat(cols), y: CGFloat(slot / cols) / CGFloat(rows),
                                      width: CGFloat(slot == 2 && indexes.count == 3 && cols == 2 ? 2 : 1) / CGFloat(cols),
                                      height: 1 / CGFloat(rows))
                    if totalWidth > 0 {
                        let width = stripWidths[slot] / totalWidth
                        rect = CGRect(x: left, y: 0, width: width, height: 1)
                        left += width
                    } else if adaptive.indices.contains(slot) {
                        let part = adaptive[slot]
                        rect = CGRect(x: part.minX / box.width, y: part.minY / box.height,
                                      width: part.width / box.width, height: part.height / box.height)
                    }
                    cell.components.append(Cell55(key: textureKey + "-sample-" + String(index), jpeg: nil, rect: rect,
                        caption: .zero, title: "", selected: false, folder: false, cover: cover, plain: true, mosaic: samples[index]))
                }
            }
        }
        return cell
    }
    func sceneStatus(_ atPhotos:Bool) {
        shell?.chrome?.status(["gen":generation,"atPhotos":atPhotos,"cached":images.count,
                            "pendingCovers":count55 > 0 ? folders?.visibleCoversPending ?? 0 : 0,
                            "jpegKB":images.bytes/1024,"selectedCount":collection.visibleSelectionCount])
    }
    func up55() { home?.performFolderCommand(.up) }
    func anchor55(_ i:Int,_ top:Double,_ delta:Double) {
        // Dense grids can anchor on a mosaic outside the compressed photo slots.
        guard tab.phase == .visible, let id = id55(i, allowUndemanded: true), collection.index(of: id) == i,
              top.isFinite, delta.isFinite else { return }
        tab.rememberViewport(BrowserAnchor(id: id, offset: delta, index: i), offset: top)
    }
    @discardableResult func demand55(_ indices:[Int],_ visible:Int,_ width:Double,_ cover:Double,_ aspect:CGFloat) -> Bool {
        guard running,!resetQueued,let home else {return false}
        folders?.setPilotCoverAspect(aspect)
        seq55+=1
        let extended = indices.count > BrowserImageStore.maxItems
        let entries = collection.entries
        guard indices.allSatisfy({ entries.indices.contains($0) }) else { return false }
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
                               width:ceil(width),coverWidth:ceil(cover),requestImages:!extended && home.requestsImages) else { return false }
        if extended && home.requestsImages {
            tab.requestImages(indices.map { entries[$0].id }, visible: visible, width: ceil(width), coverWidth: ceil(cover))
        }
        if !nativeCovers.isEmpty {
            nativeCovers = nativeCovers.filter { byID[$0.key] != nil }
        }
        return true
    }
    func isAvailable(_ index: Int) -> Bool {
        collection.entries.indices.contains(index) && !tab.cards.isUnavailable(collection.entries[index])
    }

    func nativeShortcut(_ event: NSEvent) -> Bool {
        guard let home, hasGridFocus else { return false }
        let flags = event.modifierFlags.intersection([.option, .command, .control, .shift])
        if flags == .command && [33,30].contains(event.keyCode) {
            home.performFolderCommand(.history(back: event.keyCode == 33))
            return true
        }
        if flags == .option {
            let i = Int(event.keyCode) - 18
            if (0...2).contains(i), home.sortKeys.indices.contains(i) {
                home.performFolderCommand(.sort(home.sortKeys[i]))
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
        if !event.isARepeat {
            typeName(key, idleShortcut: labOwner?.windowShortcut(event, inGrid: true))
        }
        return true
    }

    func select55(_ i:Int, extending: Bool = false) {
        guard let home,collection.entries.indices.contains(i),!resetQueued else{return}
        home.performFolderCommand(.card(BrowserCardCommand(multiple:home.allowsMultipleSelection,middle:false,command:false,shift:extending,double:false),collection.entries[i].id))
    }

    func pick55(_ i:Int,_ frame:CGRect,cover:Bool,double:Bool,flags:NSEvent.ModifierFlags,menuPoint:CGPoint?,middle:Bool, expectedID: String? = nil) {
        guard let grid = native55, let home, running, !resetQueued, lastGrid == collection.location,
              i >= first55, let id = expectedID ?? ids[i], collection.index(of:id) == i else { return }
        if let menuPoint {
            home.folderMenu(id: id)?.popUp(positioning: nil, at: menuPoint, in: grid)
            return
        }
        guard isAvailable(i) else { return }
        let action = BrowserCardCommand(multiple: home.allowsMultipleSelection, middle: middle,
            command: flags.contains(.command), shift: flags.contains(.shift), double: double)
        gridBridge.cancelTyping()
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
        home.performFolderCommand(.card(action,id))
        grid.invalidateFrame()
    }
}
