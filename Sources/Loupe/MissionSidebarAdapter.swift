import Foundation
import HomeScreenModel

/// Connects the retained Mission Control tab's folder tree to Loupe's folder source.
@MainActor final class MissionSidebarAdapter {
    private let tab: BrowserTab
    private let folders: FolderBrowserSource
    private var rootsTask: Task<Void, Never>?
    private var completedListing: (location: BrowserLocation, recursive: Bool)?

    init(tab: BrowserTab, folders: FolderBrowserSource) {
        self.tab = tab
        self.folders = folders
        tab.sidebar.folders = { [weak folders] folder in
            guard let folders else { throw CancellationError() }
            return try await folders.folders(in: folder)
        }
    }

    deinit { rootsTask?.cancel() }

    func refresh() {
        rootsTask?.cancel()
        rootsTask = Task { [weak self, folders] in
            let (favorites, places) = await folders.sidebarPlaces()
            guard !Task.isCancelled, let self, tab.phase != .closed else { return }
            rootsTask = nil
            let sections = [HomeSidebarSection.favorites(favorites),
                            HomeSidebarSection(id: "places", title: "Places", rows: places)]
                .filter { $0.id != HomeSidebarSection.favoritesID || !$0.rows.isEmpty }
            let location = tab.collection.location
            tab.sidebar.setSections(sections, at: location)
            if let completedListing, completedListing.location == location,
               let listing = tab.collection.listing, listing.complete {
                tab.sidebar.listingComplete(location, entries: listing.entries, recursive: completedListing.recursive)
            }
        }
    }

    func follow(_ location: BrowserLocation, root: SidebarTree.Root? = nil) {
        completedListing = nil
        tab.sidebar.follow(location, root: root)
    }

    func listingComplete(_ location: BrowserLocation, entries: [BrowserEntry], recursive: Bool) {
        guard tab.collection.location == location else { return }
        completedListing = (location, recursive)
        tab.sidebar.listingComplete(location, entries: entries, recursive: recursive)
    }

    func foldersChanged(_ entries: [BrowserEntry], in folder: URL) {
        tab.sidebar.refresh(entries, in: folder)
    }

    func menu(at index: Int) -> [HomeMenuItem] {
        guard case .row(let row, _, _, _) = tab.sidebar.presentation.line(at: index) else { return [] }
        return folders.sidebarMenu(for: row)
    }

    func performMenu(_ item: String, at index: Int) {
        guard case .row(let row, _, _, _) = tab.sidebar.presentation.line(at: index) else { return }
        folders.performSidebar(item, on: row)
    }

    func moveFavorite(_ folder: URL, before other: URL?) {
        folders.moveFavoriteFolder(folder, before: other)
    }
}
