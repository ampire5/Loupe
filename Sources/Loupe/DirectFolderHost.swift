import AppKit
import HomeEverything
import HomeScreenKit
import LoupeCore
import LoupeInspector

@MainActor final class FolderPresentationView: NSView {
    var onDrop: ((URL) -> Void)? {
        didSet {
            if onDrop == nil { unregisterDraggedTypes() }
            else { registerForDraggedTypes([.fileURL]) }
        }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        onDrop != nil && fileURL(sender) != nil ? .copy : []
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let onDrop, let url = fileURL(sender) else { return false }
        onDrop(url)
        return true
    }

    private func fileURL(_ sender: any NSDraggingInfo) -> URL? {
        FileViewCommands.clipboardFiles(from: sender.draggingPasteboard).first
    }
    private(set) var coveringViewer = false

    func beginCover() {
        coveringViewer = true
    }

    func finishCover() {
        guard coveringViewer else { return }
        isHidden = true
        coveringViewer = false
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        coveringViewer ? nil : super.hitTest(point)
    }

    override func accessibilityChildren() -> [Any]? {
        coveringViewer ? [] : super.accessibilityChildren()
    }
}

/// Folder presentation inside an ordinary viewer window. The host retains the
/// tab and its source target.
@MainActor final class DirectFolderHost: NSObject {
    let browserTab: BrowserTab
    let source: LoupeHomeSource
    let collections: CollectionSource
    let details = RecentResumeDetails()
    let folders: FolderBrowserSource
    let target: BrowserTabSourceTarget
    let commands: NativeFileBrowserCommands
    let sidebar: MissionSidebarAdapter
    private let dropContainer = FolderPresentationView()
    var container: FolderPresentationView { dropContainer }
    var onDrop: ((URL) -> Void)? {
        get { dropContainer.onDrop }
        set {
            dropContainer.onDrop = newValue
        }
    }
    let header = MissionNavigationBar()
    let gridTools = HomeGridTools()
    func syncGridTools() {
        let folders: Bool
        if case .folder = location { folders = true } else { folders = false }
        let shape: GridStyle = page.gridAppearance?(location).style.rawValue == "square" ? .square : .aspect
        gridTools.show(active: gridMount.local || gridMount.collectionHeader, folders: folders,
                       kind: collection.filter.kind, order: collection.sortChoice.current, keys: sortKeys,
                       style: shape, mode: folderMode, size: cardSize, inspector: inspectorVisible)
    }
    private(set) var fileToolbar: NSToolbar?
    let tabMount = MissionTabMount()
    var focusLibrary: (() -> Void)?
    private(set) lazy var tools = DirectToolPage(source: source) { [weak self] in self?.focusLibrary?() }
    var showsTool: Bool { DirectToolPage.supports(location) }
    var photosInfo: HomeSourceInfo? {
        guard case .source(let id) = location, PhotosLocation.owns(id) else { return nil }
        return source.photos.info(id)
    }
    var locationTitle: String {
        switch location {
        case .source(CollectionSource.libraryID): collections.libraryTitle
        case .source(LibraryPage.sourceID): "Collections"
        case .source(HomeCollections.webImages): "Web Images"
        case .source(HomeCollections.everything): "Everything"
        case .source(HomeCollections.stash): "Library"
        case MissionStartPage.location: "Start"
        default: photosInfo?.title ?? NativeFolderPresentation.gridSurface(location)?.capitalized ?? "Places"
        }
    }
    let inspector: BrowserInspectorController
    private let places: BrowserPlaces
    private var event: ((FolderPresentationEvent) -> Void)?
    private(set) var page: NativeFolderPresentation!
    private var inspectorWidth: NSLayoutConstraint?
    private var collection: BrowserCollection { browserTab.collection }
    var location: BrowserLocation { collection.location }
    var browserAnchor: BrowserAnchor? { pendingAnchor ?? browserTab.anchor }
    var browserSelection: String? { pendingSelection ?? collection.selection.primaryID }
    var allowsMultipleSelection: Bool { LoupeHomeSource.isLocalFileView(location) }
    var sortKeys: [BrowserSort.Key] {
        switch location {
        case .folder: BrowserSort.Key.allCases
        case .source(CollectionSource.libraryID): [.name]
        case .source(HomeCollections.sessions), .source(HomeCollections.recent): [.date, .name]
        default: photosInfo?.sortKeys ?? []
        }
    }
    private var options: BrowserCollection.Options {
        .init(groupsByDate: location == .source(HomeCollections.recent) && collection.sortChoice.current.key == .date,
              preservesOrder: location == .source(HomeFavorites.sourceID))
    }
    private var previousPlace: BrowserLocation?
    var density = GridDensity(rawValue: UserDefaults.standard.string(forKey: "folderGridDensity") ?? "") ?? .regular
    var folderMode = MediaPresentation(rawValue: UserDefaults.standard.string(forKey: "folderGridMode") ?? "") ?? .cover
    var minimalGrid = UserDefaults.standard.bool(forKey: "folderMinimalGrid") {
        didSet { UserDefaults.standard.set(minimalGrid, forKey: "folderMinimalGrid") }
    }
    var gridAppearance: GridTabAppearance {
        GridTabAppearance(size: cardSize, density: density, mode: folderMode, order: tabSort ?? collection.sortChoice.current)
    }

    func restoreGrid(_ state: GridTabAppearance?) {
        tabSort = state.flatMap { BrowserSort(text: $0.order) }
        density = state?.density ?? GridDensity(rawValue: UserDefaults.standard.string(forKey: "folderGridDensity") ?? "") ?? .regular
        folderMode = state?.mode ?? MediaPresentation(rawValue: UserDefaults.standard.string(forKey: "folderGridMode") ?? "") ?? .cover
        let size = min(960, max(60, state?.size ?? CGFloat(Settings.shared.config.browserCardSize)))
        if cardSize != size { cardSize = size }
    }
    private var tabSort: BrowserSort?
    var cardSize: CGFloat { didSet { event?(.appearance) } }
    private(set) var inspectorVisible = false
    var isFavorite: Bool { if case .folder(let url) = location { return places.isPinned(url) }; return false }
    var requestsImages: Bool { browserTab.phase == .visible && !presentationPaused }
    var presentationPaused = false
    var showsGrid = false
    var isSidebarVisible: Bool { page?.sidebarVisible ?? Settings.shared.config.homeSidebar }
    var sidebarWidth: CGFloat { CGFloat(Settings.shared.config.homeSidebarWidth) }
    var onFallback: ((BrowserLocation) -> Void)?
    var onNewTab: ((URL) -> Void)?
    var onChoose: (() -> Void)?
    var onChange: (() -> Void)?
    private var pendingAnchor: BrowserAnchor?
    private var pendingSelection: String?
    private var pendingSetFile: String?
    private var observers: [NSObjectProtocol] = []

    init(tab: BrowserTab, folders: FolderBrowserSource, places: BrowserPlaces, source: LoupeHomeSource, collections: CollectionSource,
         store: ThumbnailStore, window: NSWindow) {
        browserTab = tab
        self.folders = folders
        self.source = source
        self.collections = collections
        self.places = places
        cardSize = CGFloat(Settings.shared.config.browserCardSize)
        target = BrowserTabSourceTarget(tab: tab)
        commands = NativeFileBrowserCommands(target: target, source: folders)
        sidebar = MissionSidebarAdapter(tab: tab, folders: folders)
        inspector = BrowserInspectorController(thumbnails: store)
        super.init()
        source.sourceTarget = target
        commands.home = source
        target.window = window
        tab.cards.unreadable = .app
        target.onImage = { [weak self] in self?.event?(.image($0, $1)) }
        target.onCardChange = { [weak self] in self?.event?(.patch($0 ?? "")) }
        target.onNavigate = { [weak self] in self?.load($0, selecting: $1) }
        target.onReload = { [weak self] in self?.reload() }
        target.onRename = { [weak self] in self?.performFolderCommand(.rename) }
        tab.images.deliver = { [weak source] request in
            source?.wantImages(request.ids, visible: request.visibleCount, width: request.width)
        }
        tab.sidebar.searchEnabled = true
        tab.sidebar.onChange = { [weak self] in self?.event?(.sidebar) }
        header.supportsThumbnailProgress = true
        folders.onProgress = { [weak self] progress in
            guard let self, case .folder = self.location else { return }
            self.header.progressDetail = progress.display
        }
        folders.onPlacesChanged = { [weak self] in self?.sidebar.refresh(); self?.event?(.appearance) }
        folders.onSidebarAvailabilityChanged = { [weak self] in self?.sidebar.refresh() }
        folders.onFoldersChecked = { [weak self] in self?.sidebar.foldersChanged($0, in: $1) }
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshMounts()
                    self?.folders.mountedVolumesChanged()
                    self?.sidebar.refresh()
                    if self?.location == .places { self?.reload() }
                }
            })
        }
        header.siblingFolders = { [weak folders] parent in
            guard let folders else { throw CancellationError() }
            switch parent {
            case .places: return await folders.places()
            case .source: return []
            case .folder(let url):
                let entries = try await folders.folders(in: url)
                try Task.checkCancellation()
                let sort = folders.sort(for: parent)
                return await Task.detached(priority: .userInitiated) { sort.order(entries) }.value
            }
        }
        header.onCommand = { [weak self] in self?.headerCommand($0) }
        header.onStart = { [weak self] in self?.load(MissionStartPage.location) }
        header.onNewTab = { [weak self] in self?.onNewTab?($0) }
        header.onSettings = { (NSApp.delegate as? AppDelegate)?.openSettings(page: nil) }
        header.filterReturnView = { [weak self] in self?.page?.native55?.inputView67 }
        inspector.onClose = { [weak self] in self?.toggleInspector() }
        container.isHidden = true
        container.translatesAutoresizingMaskIntoConstraints = false
        container.appearance = NSAppearance(named: .darkAqua)
        page = NativeFolderPresentation(home: self, folders: folders)
        installNativeSidebar()
        page.onSidebarVisibility = { [weak header] in header?.updateSidebar($0) }
        refreshMounts()
        page.startStore = store
        page.filter = { [weak self] in self?.header.showFilter() }
        sidebar.refresh()
    }

    let gridMount = FolderShell67()

    func attachShell(event: @escaping (FolderPresentationEvent) -> Void) {
        self.event = event
        gridMount.configureWidth(sidebarWidth)
        let view = gridMount
        header.gridTools = gridTools
        gridTools.sort = { [weak self] in self?.performFolderCommand(.sort($0)) }
        gridTools.filter = { [weak self] in self?.headerCommand(.kind($0)) }
        gridTools.inspect = { [weak self] in self?.toggleInspector() }
        gridTools.shape = { [weak self] style in
            guard let self else { return }
            page.onGridChange?(.style(style == .square ? .square : .aspect), location)
            syncGridTools()
        }
        gridTools.choose = { [weak self] mode in
            guard let self else { return }
            folderMode = mode
            UserDefaults.standard.set(mode.rawValue, forKey: "folderGridMode")
            page.updateAppearance()
        }
        fileToolbar = header.makeWindowToolbar()
        header.menu = MissionToolbarMenu.shared.make()
        for child in [tabMount as NSView, view] {
            child.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(child)
        }
        container.addSubview(details)
        let edge = view.trailingAnchor.constraint(equalTo: container.trailingAnchor)
        inspectorWidth = edge
        NSLayoutConstraint.activate([
            tabMount.topAnchor.constraint(equalTo: fileToolbar == nil ? header.bottomAnchor : container.topAnchor),
            tabMount.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            tabMount.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            view.topAnchor.constraint(equalTo: tabMount.bottomAnchor), edge,
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.bottomAnchor.constraint(equalTo: details.topAnchor),
            details.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            details.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            details.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
    }

    func detachPresentation() { event = nil }

    func stop() {
        mountTask?.cancel()
        onDrop = nil
        header.cancelSiblingMenu()
        folders.onProgress = nil
        header.closeProgressPopover()
        for token in observers { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        observers.removeAll()
        if tools.superview != nil { tools.park() }
        browserTab.transition(to: .closed)
        gridMount.setSidebarActive(false)
        page.stop()
        inspector.loader.isActive = false
        collections.stopRecent()
        collections.stopPictures()
        source.photos.stop()
        folders.stop()
        container.removeFromSuperview()
    }

    func sync() {
        if browserTab.phase != .visible { header.closeProgressPopover() }
        page.sync()
        if browserTab.phase != .visible { header.cancelSiblingMenu() }
        if showsTool, browserTab.phase == .visible {
            if tools.superview == nil {
                tools.translatesAutoresizingMaskIntoConstraints = false
                container.addSubview(tools)
                NSLayoutConstraint.activate([
                    tools.topAnchor.constraint(equalTo: gridMount.topAnchor),
                    tools.bottomAnchor.constraint(equalTo: gridMount.bottomAnchor),
                    tools.leadingAnchor.constraint(equalTo: gridMount.leadingAnchor),
                    tools.trailingAnchor.constraint(equalTo: gridMount.trailingAnchor)
                ])
            }
            if !tools.show(location) { onFallback?(location); return }
        } else if tools.superview != nil { tools.park() }
        inspector.loader.isActive = inspectorVisible && browserTab.phase == .visible && showsGrid
        if let edge = inspectorWidth {
            edge.constant = inspectorVisible && showsGrid ? -min(320, max(0, container.bounds.width - 360)) : 0
            if inspector.isViewLoaded { inspector.view.isHidden = !inspectorVisible || !showsGrid }
        }
    }

    func toggleInspector() {
        guard showsGrid else { return }
        if !inspector.isViewLoaded {
            let view = inspector.view
            view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: gridMount.trailingAnchor),
                view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                view.topAnchor.constraint(equalTo: gridMount.topAnchor),
                view.bottomAnchor.constraint(equalTo: container.bottomAnchor)
            ])
        }
        inspectorVisible.toggle()
        inspector.loader.select(target.selectedEntry)
        sync()
        event?(.appearance)
    }

    func load(_ place: BrowserLocation, selecting: String? = nil, anchor: BrowserAnchor? = nil,
              root: SidebarTree.Root? = nil, keepFilter: Bool = false,
              restoring saved: SessionSnapshot.Browser? = nil, rememberingViewport: Bool = true,
              revealSetFile: String? = nil) {
        pendingSetFile = revealSetFile
        header.cancelSiblingMenu()
        let photos: Bool
        if case .source(let id) = place { photos = PhotosLocation.owns(id) } else { photos = false }
        if !photos, place != MissionStartPage.location, !DirectToolPage.supports(place), NativeFolderPresentation.gridSurface(place) == nil {
            onFallback?(place)
            return
        }
        if place != previousPlace {
            target.includesSubfolders = false
            header.closeProgressPopover()
            header.progressDetail = nil
        }
        let old = previousPlace
        previousPlace = place
        if place != .source(HomeCollections.recent) { collections.stopRecent() }
        defer { source.moved(from: old, to: place) }
        if let saved, case .folder(let folder) = place {
            target.includesSubfolders = saved.recursive == true && folders.supportsRecursiveListing(in: folder)
        }
        let filter = keepFilter ? collection.filter : saved?.filter ?? BrowserFilter()
        let bookmark = keepFilter ? collection.selectionBookmark : saved?.selectedItems
        pendingAnchor = anchor ?? (rememberingViewport && place != old ? collection.history.anchor(for: place) : nil)
        pendingSelection = selecting
        sidebar.follow(place, root: root)
        if place == MissionStartPage.location || DirectToolPage.supports(place) {
            if collection.location != place { collection.history.remember(selection: collection.selection.primaryID, scroll: CGFloat(browserTab.scrollOffset), anchor: browserTab.anchor) }
            collection.history.go(to: place)
            browserTab.resetListing()
            browserTab.cards.resetPlace()
            browserTab.images.clear()
            sync()
            guard browserTab.phase != .closed else { return }
            if showsTool && browserTab.phase == .visible { tools.focusPage() }
            refreshHeader()
            onChange?()
            return
        }
        let sort: BrowserSort
        if case .folder = place, let tabSort { sort = tabSort } else { sort = source.sort(for: place) }
        let info = BrowserCollection.Options(groupsByDate: place == .source(HomeCollections.recent) && sort.key == .date,
                                             preservesOrder: place == .source(HomeFavorites.sourceID))
        browserTab.open(place, from: source, recursive: target.includesSubfolders,
                    sort: sort, info: info, selecting: selecting, filter: filter, selectionBookmark: bookmark) { [weak self] in
            guard let self, self.location == place else { return }
            self.sync()
            self.publish()
        }
        if !rememberingViewport {
            browserTab.rememberViewport(anchor, offset: 0)
            if selecting == nil { collection.select(.clear) }
        }
        sync()
        refreshHeader()
        onChange?()
    }

    func reload() { load(location, selecting: browserSelection, anchor: browserAnchor, keepFilter: true) }

    private func publish() {
        if case .folder = location, let listing = collection.listing, listing.complete {
            sidebar.listingComplete(location, entries: listing.entries, recursive: target.includesSubfolders)
        }
        // A result card has a virtual ID. The live folder can also use a different
        // spelling of the mount path. Resolve the immediate child's real grid ID once.
        if let name = pendingSetFile, case .folder = location, !collection.entries.isEmpty {
            if let index = collection.entries.firstIndex(where: { $0.url.lastPathComponent == name }) {
                let id = collection.entries[index].id
                collection.select(.single, id: id, visibleFrom: 0)
                pendingAnchor = BrowserAnchor(id: id, offset: 0, index: index)
                browserTab.cards.lastOpenedID = id
                pendingSetFile = nil
            } else if collection.hasComplete { pendingSetFile = nil }
        }
        if let anchor = pendingAnchor, !collection.entries.isEmpty {
            event?(.restore(anchor))
            if collection.index(of: anchor.id) != nil || collection.hasComplete { pendingAnchor = nil }
        }
        if collection.hasComplete || pendingSelection.flatMap(collection.index(of:)) != nil { pendingSelection = nil }
        event?(.listing)
        refreshHeader()
        selectionChanged()
    }

    private func selectionChanged() {
        event?(.patch(""))
        if inspectorVisible { inspector.loader.select(target.selectedEntry) }
        onChange?()
    }

    func selectAll() {
        guard allowsMultipleSelection, browserTab.phase == .visible else { return }
        collection.select(.all)
        selectionChanged()
    }

    private var volumeRoots = Set<String>()
    private var mountTask: Task<Void, Never>?
    private func refreshMounts() {
        mountTask?.cancel()
        mountTask = Task { [weak self] in
            let roots = await Task.detached(priority: .utility) {
                LoupeCore.BrowserListingSource.mountPoints()
            }.value
            guard !Task.isCancelled, let self, roots != volumeRoots else { return }
            volumeRoots = roots
            if browserTab.phase == .visible { refreshHeader() }
        }
    }

    private func refreshHeader() {
        var path: [(String, BrowserLocation)] = []
        var current = location
        while case .folder(let url) = current, path.count < 64 {
            path.append((url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent, current))
            let parent = LoupeCore.BrowserListingSource.parent(of: url, volumeRoots: volumeRoots)
            if parent == current { break }
            current = parent
        }
        header.showsGridControls = !showsTool
        header.allowsNameFilter = location != MissionStartPage.location && location != LibraryPage.location
        if case .folder(let url) = location { header.supportsRecursion = folders.supportsRecursiveListing(in: url) }
        else { header.supportsRecursion = false }
        let name = (showsTool || photosInfo != nil || current == .source(CollectionSource.libraryID)) ? locationTitle : current == MissionStartPage.location ? "Start" : NativeFolderPresentation.gridSurface(current)?.capitalized ?? "Places"
        path.append((name, current))
        header.kind = collection.filter.kind
        syncGridTools()
        header.recursive = target.includesSubfolders
        header.update(history: collection.history, sidebarVisible: isSidebarVisible,
                      crumbs: Array(path.reversed()), filter: collection.filter.text)
    }

    private func headerCommand(_ command: MissionNavigationBar.Command) {
        switch command {
        case .back: move(.back)
        case .forward: move(.forward)
        case .up: performFolderCommand(.up)
        case .navigate(let place): load(place)
        case .chooseFolder: onChoose?()
        case .sidebar: page.toggleSide()
        case .recursive:
            guard case .folder(let folder) = location, folders.supportsRecursiveListing(in: folder) else { return }
            target.includesSubfolders.toggle()
            reload()
        case .filter(let text): filter(BrowserFilter(kind: collection.filter.kind, text: text))
        case .kind(let kind): filter(BrowserFilter(kind: kind, text: collection.filter.text))
        case .progress: showProgressPopover()
        }
    }

    var canShowProgressPopover: Bool {
        browserTab.phase == .visible && header.canShowProgressPopover
    }

    func showProgressPopover() {
        guard canShowProgressPopover, case .folder = location else { return }
        let place = location
        header.showProgressPopover(onPause: { [weak self] paused in
            guard let self, self.canShowProgressPopover, self.location == place else { return }
            self.source.pauseThumbs(paused, in: place)
        }, onPrepare: { [weak self] in
            guard let self, self.canShowProgressPopover, self.location == place else { return }
            self.source.prepareSubtree(of: place)
        }, onStopSubtree: { [weak self] in
            guard let self, self.canShowProgressPopover, self.location == place else { return }
            self.source.stopSubtree(in: place)
        })
    }

    func filter(_ value: BrowserFilter) {
        page.labOwner?.zoomTransit.cancelReturn()
        pendingAnchor = nil
        pendingSelection = nil
        browserTab.rearrange(filter: value, info: options) { [weak self] in self?.publish() }
    }

    func performFolderCommand(_ command: FolderPresentationCommand) {
        switch command {
        case .navigate(let place): load(place)
        case .card(let action, let id):
            page.labOwner?.zoomTransit.cancelReturn()
            pendingSetFile = nil
            pendingSelection = nil
            browserTab.perform(action, id: id, selectionChanged: { self.selectionChanged() }, open: open)
        case .openSelected: if let entry = target.selectedEntry { open(entry, .open) }
        case .sort(let key):
            page.labOwner?.zoomTransit.cancelReturn()
            _ = collection.chooseSort(key)
            browserTab.rearrange(info: options) { [weak self] in self?.publish() }
            if case .folder = location { tabSort = collection.sortChoice.current }
            source.setSort(collection.sortChoice.current, for: location)
        case .history(let back): move(back ? .back : .forward)
        case .up:
            if case .folder(let url) = location { move(.up(parent: folders.parent(of: url))) }
        case .favorite:
            if case .folder(let url) = location {
                _ = folders.performFavoriteCommand(folders.favoriteMenuItem(for: url).id, for: url)
            }
        case .inspector: toggleInspector()
        case .pickFolder: onChoose?()
        case .revealFolder: sidebar.follow(location)
        case .rename:
            if let request = browserTab.pilotRenameTarget() {
                event?(.rename(request.entry, request.index, request.selectionLength))
            }
        }
    }

    private func open(_ entry: BrowserEntry, _ click: HomeClick) {
        if photosInfo == nil && click == .open && entry.isContainer { load(.folder(entry.url)) }
        else { source.open(entry, in: location, sort: collection.sortChoice.current, how: click) }
    }

    private func move(_ step: BrowserTab.Move) {
        if location == LibraryPage.location {
            if case .back = step, source.categories?.state.back() == true { return }
            if case .forward = step, source.categories?.state.forward() == true { return }
        }
        guard let arrival = browserTab.navigate(step, offset: CGFloat(browserTab.scrollOffset)) else { return }
        target.includesSubfolders = false
        browserTab.cards.resetPlace()
        load(arrival.location, selecting: arrival.selection, anchor: collection.history.anchor(for: arrival.location))
    }

    func renameFolderEntry(id: String, revision: Int, name: String) async throws {
        if let result = try await browserTab.commitPilotRename(id: id, revision: revision, name: name,
                                                           rename: { try await self.folders.rename($0, to: $1) }) {
            browserTab.presentPilotRename(result) { [weak self] in self?.publish() }
        }
    }

    func folderMenu(id: String) -> NSMenu? {
        guard let index = collection.index(of: id), index >= collection.visibleStart else { return nil }
        if !collection.selection.ids.contains(id) { collection.select(.single, id: id); selectionChanged() }
        return commands.menu(for: id)
    }

    var extraSources: [(String, BrowserLocation)] = []

    func showSources(in view: NSView, at point: CGPoint) {
        let menu = NSMenu()
        let rows: [(String, BrowserLocation)] = [("Files", .places), ("Start", MissionStartPage.location),
            ("Recent", .source(HomeCollections.recent)), ("Favorites", .source(HomeFavorites.sourceID)),
            ("Sessions", .source(HomeCollections.sessions)), ("Photos", .source(PhotosLocation.root)),
            ("Collections", LibraryPage.location), ("Web Images", .source(HomeCollections.webImages))] + extraSources
        for (name, place) in rows {
            let item = menu.addItem(withTitle: name, action: #selector(chooseSource(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = place
            if location == place || (place == .source(PhotosLocation.root) && photosInfo != nil) || (place == .places && allowsMultipleSelection && location != .source(HomeFavorites.sourceID)) { item.state = .on }
        }
        menu.popUp(positioning: nil, at: point, in: view)
    }
    @objc private func chooseSource(_ sender: NSMenuItem) {
        if let destination = sender.representedObject as? BrowserLocation { load(destination) }
    }
}

extension DirectFolderHost {
    private func installNativeSidebar() {
        let panel = HomeSidebar()
        panel.contentTopInset = 0
        panel.compactIndent = Settings.shared.config.homeSidebarCompact
        panel.sourceTitle = { [weak self] location in
            guard let self, location == self.location else { return nil }
            return locationTitle
        }
        panel.searchEnabled = true
        panel.searchSortEnabled = true
        panel.indexedFolders = IndexedFolderSearch.folders
        panel.onPresentSources = { [weak self] in self?.showSources(in: $0, at: $1) }
        var chosenRoot: SidebarTree.Root?
        panel.onChooseRoot = { chosenRoot = $0 }
        panel.onOpen = { [weak self] place in
            defer { chosenRoot = nil }
            self?.load(place, root: chosenRoot)
        }
        panel.onExpand = { [weak self] in self?.browserTab.sidebar.expand($0) }
        panel.onCollapse = { [weak self] in self?.browserTab.sidebar.collapse($0) }
        panel.onToggleSection = { [weak self] in self?.browserTab.sidebar.toggleSection($0) }
        panel.onFoldFolders = { [weak self] in self?.browserTab.sidebar.foldAll() }
        panel.onLocateFolder = { [weak self, weak panel] in
            guard let self else { return }
            sidebar.follow(location)
            panel?.revealCurrentFolder()
        }
        panel.onToggleVisibility = { [weak self] in self?.page.toggleSide() }
        panel.onOpenFolder = { [weak self] in self?.onChoose?() }
        panel.onMoveFavorite = { [weak self] in self?.sidebar.moveFavorite($0, before: $1) }
        panel.canOpenInNewTab = { [weak self] row in
            guard case .folder = row.location else { return false }
            return row.expandable && !row.isDimmed && self?.onNewTab != nil
        }
        panel.menuItems = { [weak self, weak panel] row in
            var items = self?.folders.sidebarMenu(for: row) ?? []
            if panel?.canOpenInNewTab?(row) == true { items.insert(HomeSidebar.openInNewTabItem, at: 0) }
            return items
        }
        panel.onMenu = { [weak self] id, row in
            if id == HomeSidebar.openInNewTabItem.id, case .folder(let folder) = row.location {
                self?.onNewTab?(folder)
            } else {
                self?.folders.performSidebar(id, on: row)
            }
        }
        panel.onEndKeys = { [weak self] in
            guard let self, let window = container.window else { return }
            page.focusContent(in: window)
        }
        panel.onClickKeys = panel.onEndKeys
        gridMount.installSidebar(panel)
    }
}
