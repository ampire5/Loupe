import AppKit
import EverythingSearchUI
import HomeScreenKit
import LoupeCore

/// Home's source for the browser and the sidebar (Photos style spec §6): the places and folders from
/// `FolderBrowserSource`, Recent, Sessions and Stash from `CollectionSource`, each request sent by its location or by
/// its card's kind.
@MainActor final class LoupeHomeSource: HomeSource {
    var onEverythingOpen: ((URL) -> Void)?
    var fileViewPluginActions: (() -> [HomeMenuItem])?
    var onFileViewPluginAction: ((String) -> Void)?
    var canCompareFileViewSelection: ((URL) -> Bool)?
    var onLibraryMatches: ((BrowserEntry) -> Void)?
    var onCompareFileViewSelection: (() -> Void)?
    private lazy var everythingPage = EverythingSearchPage(loadConnection: SavedEverythingConnection.load) { [weak self] url, isFolder in
        if isFolder { self?.sourceTarget?.navigate(.folder(url), selecting: nil) }
        else { self?.onEverythingOpen?(url) }
    }

    var onWebImageOpen: ((WebImageResult, WebImageSearch) -> Void)?
    var onWebImagesSettings: (() -> Void)?
    var onFileListingComplete: (() -> Void)?
    private(set) var completedFileListing: BrowserLocation?
    var makeLibraryPage: (() -> LibraryPage?)?
    private var mountedCategories: LibraryPage?
    var categories: LibraryPage? {
        if mountedCategories == nil {
            mountedCategories = makeLibraryPage?()
            mountedCategories?.state.providers = [
                CollectionProvider(id: HomeCollections.webImages, name: "Web Images", search: { [weak self] topic in
                    guard let self else { return }
                    if let topic { webPage().suggest(topic) }
                    sourceTarget?.navigate(.source(HomeCollections.webImages), selecting: nil)
                }, browseSaved: { [weak self] in
                    guard let folder = WebImagesPreferences.saveFolder else {
                        self?.onWebImagesSettings?()
                        return
                    }
                    self?.sourceTarget?.navigate(.folder(folder), selecting: nil)
                })
            ]
            mountedCategories?.tabVisible = webImagesTabVisible
        }
        return mountedCategories
    }
    private var webImagesPage: WebImagesPage?
    var webImagesTabVisible = true {
        didSet {
            webImagesPage?.tabVisible = webImagesTabVisible
            mountedCategories?.tabVisible = webImagesTabVisible
        }
    }
    func webImagesPreferencesChanged() { webImagesPage?.preferencesChanged() }

    private func webPage() -> WebImagesPage {
        if let webImagesPage { return webImagesPage }
        let page = WebImagesPage(openSettings: { [weak self] in self?.onWebImagesSettings?() }) {
            [weak self] result, search in self?.onWebImageOpen?(result, search)
        }
        page.configureFolderNavigation { [weak self] folder in
            self?.sourceTarget?.navigate(.folder(folder), selecting: nil)
        }
        page.tabVisible = webImagesTabVisible
        webImagesPage = page
        return page
    }

    let folders: FolderBrowserSource
    let collections: CollectionSource
    let photos: PhotosBrowserSource
    private var historyObserver: NSObjectProtocol?
    private var historyListing = 0
    private func isPhotos(_ location: BrowserLocation?) -> Bool {
        if case .source(let id) = location { return PhotosLocation.owns(id) }
        return false
    }
    /// Whether Stash has an address (its sidebar section).
    private let hasStash: () -> Bool

    init(folders: FolderBrowserSource, collections: CollectionSource, hasStash: @escaping () -> Bool,
         photos: PhotosBrowserSource? = nil) {
        self.folders = folders
        self.collections = collections
        self.hasStash = hasStash
        self.photos = photos ?? PhotosBrowserSource()
        historyObserver = NotificationCenter.default.addObserver(forName: FileViewHistory.didChange,
            object: folders.fileViewHistory, queue: .main) { [weak self] note in
                let dates = note.userInfo?["dates"] as? [URL: Date] ?? [:]
                let invalidated = note.userInfo?["invalidated"] as? Bool == true
                let repaired = note.userInfo?["repaired"] as? Bool == true
                let move = note.userInfo?["pathMove"] as? PathMove
                let coalescedMoves = note.userInfo?["pathMovesCoalesced"] as? Bool == true
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if invalidated {
                        self.folders.viewingHistoryInvalidated()
                        return
                    }
                    if repaired { self.folders.viewingHistoryRepaired() }
                    if move != nil || coalescedMoves { self.folders.viewingHistoryMoved(move, coalesced: coalescedMoves) }
                    guard !dates.isEmpty else { return }
                    self.folders.viewed(dates)
                    if case .folder = self.sourceTarget?.location { return } // FolderBrowserSource applies listing URL aliases.
                    guard self.sourceTarget?.isSourceHidden == false else { return }
                    self.sourceTarget?.setLastViewed(dates)
                }
            }
    }

    isolated deinit { if let historyObserver { NotificationCenter.default.removeObserver(historyObserver) } }

    /// Native attachment for windows using the compatibility browser.
    weak var view: HomeBrowserView? {
        didSet {
            sourceTarget = view
        }
    }

    weak var sourceTarget: (any BrowserSourceTarget)? {
        didSet {
            folders.sourceTarget = sourceTarget
            collections.sourceTarget = sourceTarget
            photos.sourceTarget = sourceTarget
        }
    }

    func places() async -> [BrowserEntry] { await folders.places() }

    func list(_ location: BrowserLocation) -> AsyncThrowingStream<BrowserListing, Error> {
        let stream: AsyncThrowingStream<BrowserListing, Error>
        switch location {
        case .source(HomeFavorites.sourceID): return folders.listFavorites()
        case .source(let id): stream = PhotosLocation.owns(id) ? photos.list(id) : collections.list(id)
        default: stream = folders.list(location)
        }
        return withViewingHistory(stream, at: location)
    }

    func supportsRecursiveListing(in folder: URL) -> Bool {
        folders.supportsRecursiveListing(in: folder)
    }

    func listRecursively(in folder: URL) -> AsyncThrowingStream<BrowserListing, Error> {
        withViewingHistory(folders.listRecursively(in: folder), at: .folder(folder))
    }

    private func withViewingHistory(_ stream: AsyncThrowingStream<BrowserListing, Error>,
                                    at location: BrowserLocation) -> AsyncThrowingStream<BrowserListing, Error> {
        historyListing += 1
        let listing = historyListing, history = folders.fileViewHistory
        return AsyncThrowingStream { continuation in
            let task = Task { [weak self] in
                do {
                    for try await original in stream {
                        try Task.checkCancellation()
                        guard let self, self.historyListing == listing else { break }
                        continuation.yield(original)
                        guard original.complete else { continue }
                        if Self.isLocalFileView(location) {
                            guard self.sourceTarget?.location == location else { continue }
                            self.completedFileListing = location
                            self.onFileListingComplete?()
                            continue // FolderBrowserSource uses the same lookup for the marks and the dates.
                        }
                        guard self.isPhotos(location) else { continue }
                        let snapshot = await history.readSnapshot(original.entries.filter(\.isFile).map(\.url))
                        try Task.checkCancellation()
                        // An optional date never holds back the listing or rebuilds its tree.
                        await Task.yield()
                        if self.historyListing == listing, self.sourceTarget?.location == location,
                           snapshot.epoch == history.currentEpoch,
                           self.sourceTarget?.isSourceHidden == false { self.sourceTarget?.setLastViewed(snapshot.result.dates) }
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func lastListing(for location: BrowserLocation) -> BrowserListing? { folders.lastListing(for: location) }

    func folders(in folder: URL) async throws -> [BrowserEntry] { try await folders.folders(in: folder) }
    func parent(of folder: URL) -> BrowserLocation { folders.parent(of: folder) }
    func symbol(for entry: BrowserEntry) -> String {
        if entry.id == "photos-collection:" + PhotosLocation.library { return "photo.on.rectangle" }
        if entry.id.hasPrefix("photos-collection:") { return "rectangle.stack" }
        return folders.symbol(for: entry)
    }

    func wantImages(_ ids: [String], width: CGFloat) { wantImages(ids, visible: ids.count, width: width) }

    /// The first `visible` of `ids` are in view: a folder's cards in view get their covers before the margin's.
    func wantImages(_ ids: [String], visible: Int, width: CGFloat) {
        if isPhotos(sourceTarget?.location) { photos.wantImages(ids, width: width) }
        else if case .source = sourceTarget?.location, sourceTarget?.location != .source(HomeFavorites.sourceID) {
            collections.wantImages(ids, width: width)
        } else {
            folders.wantImages(ids, visible: visible, width: width)
        }
    }

    static func isLocalFileView(_ location: BrowserLocation) -> Bool {
        switch location {
        case .folder(let folder): return folder.isFileURL
        case .places: return true
        case .source(let id): return id == HomeFavorites.sourceID
        }
    }

    func menu(for entry: BrowserEntry, in location: BrowserLocation) -> [HomeMenuItem] {
        if isPhotos(location) {
            return entry.kind == .file ? [HomeMenuItem(id: "photos-open", title: "Open"),
                HomeMenuItem(id: "photos-tab", title: "Open in New Tab"),
                HomeMenuItem(id: "photos-window", title: "Open in New Window")] : []
        }
        guard entry.kind == .collection else {
            var items = folders.menu(for: entry, in: location)
            if Self.isLocalFileView(location), entry.url.isFileURL {
                if onLibraryMatches != nil, entry.isContainer || Playlist.imageExtensions.contains(entry.url.pathExtension.lowercased()) {
                    items.append(HomeMenuItem(id: "library-labels", title: entry.isContainer ? "Set Labels…" : "Photo & Set Labels…"))
                }
                if canCompareFileViewSelection?(entry.url) == true {
                    items.append(HomeMenuItem(id: "compare-photos", title: "Compare Selected Photos"))
                }
                items += fileViewPluginActions?() ?? []
            }
            return items
        }
        var items = collections.menu(for: entry)
        if let folder = collections.recentFolder(for: entry) { items.append(folders.favoriteMenuItem(for: folder)) }
        return items
    }

    func perform(_ item: String, on entry: BrowserEntry, in location: BrowserLocation) {
        if item == "library-labels", Self.isLocalFileView(location), entry.url.isFileURL {
            onLibraryMatches?(entry)
            return
        }
        if item == "compare-photos", Self.isLocalFileView(location) {
            onCompareFileViewSelection?()
            return
        }
        if item.hasPrefix("plugin:"), Self.isLocalFileView(location), entry.url.isFileURL {
            onFileViewPluginAction?(item)
            return
        }
        if isPhotos(location) {
            photos.open(entry, how: item == "photos-tab" ? .openNewTab : item == "photos-window" ? .openNewWindow : .open)
            return
        }
        if entry.kind == .collection {
            if let folder = collections.recentFolder(for: entry), folders.performFavoriteCommand(item, for: folder) { return }
            collections.perform(item, on: entry)
        } else {
            folders.perform(item, on: entry, in: location)
        }
    }

    /// Sidebar menus share the folder and Places commands with the grid.
    func sidebarMenu(for row: HomeSidebarRow) -> [HomeMenuItem] {
        isPhotos(row.location) ? [] : folders.sidebarMenu(for: row)
    }
    func performSidebar(_ item: String, on row: HomeSidebarRow) { folders.performSidebar(item, on: row) }
    func moveFavoriteFolder(_ folder: URL, before other: URL?) { folders.moveFavoriteFolder(folder, before: other) }

    func open(_ entry: BrowserEntry, in location: BrowserLocation, sort: BrowserSort, how: HomeClick) {
        if isPhotos(location) { photos.open(entry, how: how, sort: sort) }
        else if entry.kind == .collection {
            collections.open(entry, how: how)
        } else {
            folders.open(entry, in: location, sort: sort, how: how)
        }
    }

    func rename(_ entry: BrowserEntry, to name: String) async throws -> BrowserEntry {
        guard entry.url.isFileURL else { throw PhotosLibraryError.permission }
        return try await folders.rename(entry, to: name)
    }
    func trash(_ entry: BrowserEntry) async throws {
        guard entry.url.isFileURL else { throw PhotosLibraryError.permission }
        try await folders.trash(entry)
    }

    func sort(for location: BrowserLocation) -> BrowserSort {
        if case .source(let id) = location, PhotosLocation.owns(id) { return photos.sort(for: id) }
        if case .source(let id) = location { return collections.sort(for: id) }
        return folders.sort(for: location)
    }

    func setSort(_ sort: BrowserSort, for location: BrowserLocation) {
        if case .source(let id) = location, PhotosLocation.owns(id) { photos.setSort(sort, for: id); return }
        if case .source(let id) = location { collections.setSort(sort, for: id) } else { folders.setSort(sort, for: location) }
    }

    /// Only a folder's own cards have a style (`folder-cards`); the collections are drawn as they are.
    func cardStyle(for location: BrowserLocation) -> CardStyle { folders.cardStyle(for: location) }

    func setCardStyle(_ style: CardStyle, for location: BrowserLocation) { folders.setCardStyle(style, for: location) }

    var startPage: MissionStartPage?

    func info(for source: String) -> HomeSourceInfo {
        if source == MissionStartPage.sourceID { return HomeSourceInfo(title: "New Tab", page: startPage) }
        if source == LibraryPage.sourceID { return HomeSourceInfo(title: "Collections", page: categories) }
        if source == HomeCollections.webImages { return HomeSourceInfo(title: "Web Images", page: webPage()) }
        if source == HomeCollections.everything { return HomeSourceInfo(title: "Everything", page: everythingPage) }
        if source == HomeFavorites.sourceID {
            return HomeSourceInfo(title: "Favorites", noun: "folder",
                                  emptyHint: "Control-click a folder and choose Add to Favorites.", preservesOrder: true)
        }
        return PhotosLocation.owns(source) ? photos.info(source) : collections.info(for: source)
    }

    /// Recent, Sessions, Photos, then Favorites and the system Places. Stash appears when it has an address.
    func sidebar() async -> [HomeSidebarSection] {
        let (favorites, places) = await folders.sidebarPlaces()
        var sections = [
            HomeSidebarSection(id: "library", title: nil, rows: [
                HomeSidebarRow(id: MissionStartPage.sourceID, title: "Start", symbol: "house",
                               location: MissionStartPage.location),
                HomeSidebarRow(id: HomeCollections.recent, title: "Recent", symbol: "clock",
                               location: .source(HomeCollections.recent)),
                HomeFavorites.sourceRow,
                HomeSidebarRow(id: HomeCollections.sessions, title: "Sessions", symbol: "rectangle.stack",
                               location: .source(HomeCollections.sessions)),
                HomeSidebarRow(id: PhotosLocation.root, title: "Photos", symbol: "photo.on.rectangle",
                               location: .source(PhotosLocation.root)),
            ]),
        ]
        sections[0].rows.append(HomeSidebarRow(id: LibraryPage.sourceID, title: "Collections",
                                              symbol: "person.2", location: LibraryPage.location))
        sections[0].rows.append(HomeSidebarRow(id: HomeCollections.webImages, title: "Web Images",
                                              symbol: "photo.badge.magnifyingglass", location: .source(HomeCollections.webImages)))
        if !favorites.isEmpty { sections.append(.favorites(favorites)) }
        sections.append(HomeSidebarSection(id: "places", title: "Places", rows: places))
        if hasStash() {
            sections.append(HomeSidebarSection(id: "stash", title: "Stash", rows: [
                HomeSidebarRow(id: HomeCollections.stash, title: "Library", symbol: "server.rack",
                               location: .source(HomeCollections.stash)),
            ]))
        }
        if await SavedEverythingConnection.isConfigured() {
            sections[0].rows.append(HomeSidebarRow(id: HomeCollections.everything, title: "Everything", symbol: "magnifyingglass",
                                                  location: .source(HomeCollections.everything)))
        }
        return sections
    }

    /// Into one of Home's own sources (Stash's page too, which lists nothing): the folder's listing, watch and
    /// thumbnails stop; out of Recent or Sessions: their covers and mosaics stop.
    func moved(from old: BrowserLocation?, to new: BrowserLocation) {
        if old != new { completedFileListing = nil }
        // HomeBrowserView subscribes to the destination before notifying us. On an internal Photos move,
        // stopping the source here would cancel the destination's newly registered listing task.
        if isPhotos(old), !isPhotos(new) { photos.stop() }
        else if isPhotos(old), old != new { photos.stopPictures() }
        let wasSource = if case .source? = old { true } else { false }
        let favorites = BrowserLocation.source(HomeFavorites.sourceID)
        if case .source = new, new != favorites, !wasSource || old == favorites { folders.leave() }
        if wasSource, old != new { collections.stopPictures() }
    }

    /// Folder and zip cards get their facts and covers from the cover queue: they wait for them, shimmering, until
    /// they come or the folders' source gives up on them (`FolderBrowserSource.noCover`).
    var sendsCardFacts: Bool { true }

    /// The progress popover's Pause / Resume: the user's pause of the work ahead, the session's (every window's).
    func pauseThumbs(_ on: Bool, in location: BrowserLocation) { folders.pauseAhead(on) }

    /// The progress popover's Prepare subfolders: the walk from the folder on screen.
    func prepareSubtree(of location: BrowserLocation) { folders.prepareShownSubtree(of: location) }

    /// The progress popover's Stop preparing (while the walk runs): the walk ends.
    func stopSubtree(in location: BrowserLocation) { folders.stopSubtree() }

    /// The room the folder's volume has (`1.2 TB free` under the folder's name): asked of the volume off the main thread,
    /// a second at most, so a share that does not answer leaves the line as it was.
    func freeSpace(for location: BrowserLocation) async -> Int64? {
        guard case .folder(let url) = location else { return nil }
        return await BrowserPlaces.freeSpace(of: [url], timeout: .seconds(1))[url]
    }

    func pageFilterChosen(_ index: Int, in source: String) {
        if source == HomeCollections.stash { collections.onStashFilter?(index) }
    }
}
