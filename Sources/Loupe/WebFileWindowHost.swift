import AppKit
import HomeScreenKit

/// AppKit boundary for the Loupe window. Listing, selection, card projection
/// and image demand live on BrowserTab, independently of this attachment.
@MainActor protocol WebFileWindowHost: AnyObject {
    var webPhotosInfo: HomeSourceInfo? { get }
    var webTab: BrowserTab { get }
    var webAnchor: BrowserAnchor? { get }
    var webSelection: String? { get }
    var webMultiple: Bool { get }
    var webSortKeys: [BrowserSort.Key] { get }
    var webSize: CGFloat { get set }
    var webInspector: Bool { get }
    var webFavorite: Bool { get }
    var webRequestsImages: Bool { get }
    var webPaused: Bool { get set }
    var webGrid: Bool { get set }
    var pilotSidebarActive: Bool { get set }
    var isSidebarVisible: Bool { get }
    var sidebarWidth: CGFloat { get }
    func attachWebGrid(_ view: NSView, sources: Set<String>, event: @escaping (WebFileWindowEvent) -> Void)
    func detachWebGrid()
    func webMenu(id: String) -> NSMenu?
    func pilotSidebarMenu(_ index: Int) -> NSMenu?
    func showPilotSources(in view: NSView, at point: CGPoint)
    func movePilotFavorite(_ folder: URL, before other: URL?)
    func routeSidebar(_ destination: SidebarNavigation.Destination?)
    func performWebCommand(_ command: WebFileWindowCommand)
    func renameWebEntry(id: String, revision: Int, name: String) async throws
}

enum WebFileWindowEvent {
    case rename(BrowserEntry, Int, Int), appearance, listing, restore(BrowserAnchor?)
    case reveal(String), patch(String), image(String, CGImage?), sidebar
}

enum WebFileWindowCommand {
    case navigate(BrowserLocation), up, openSelected, history(back: Bool)
    case card(BrowserCardCommand, String), sort(BrowserSort.Key), rename
    case favorite, inspector, pickFolder, revealFolder
}

extension HomeView: WebFileWindowHost {
    var webTab: BrowserTab { browser.tab }
    var webAnchor: BrowserAnchor? { browser.anchor }
    var webSelection: String? { browser.selection }
    var webMultiple: Bool { browser.allowsMultipleSelection }
    var webSortKeys: [BrowserSort.Key] { browser.pilotSortKeys }
    var webSize: CGFloat {
        get { browser.cardSize }
        set { browser.cardSize = newValue }
    }
    var webInspector: Bool { browser.isFileViewInspectorVisible }
    var webFavorite: Bool {
        guard case .folder(let url) = webTab.collection.location else { return false }
        return browser.isFolderFavorite?(url) ?? false
    }
    var webRequestsImages: Bool { !webPaused && !browser.isHiddenOrHasHiddenAncestor }
    var webPaused: Bool {
        get { browser.pilotPaused }
        set { browser.pilotPaused = newValue }
    }
    var webGrid: Bool {
        get { browser.pilotActive }
        set { browser.pilotActive = newValue }
    }

    func attachWebGrid(_ view: NSView, sources: Set<String>, event: @escaping (WebFileWindowEvent) -> Void) {
        browser.pilotSourceIDs = sources
        browser.pilotPlaces = true
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.topAnchor.constraint(equalTo: browser.topAnchor),
            view.trailingAnchor.constraint(equalTo: browser.trailingAnchor),
            view.bottomAnchor.constraint(equalTo: browser.bottomAnchor)
        ])
        browser.onPilotRename = { event(.rename($0, $1, $2)) }
        browser.onPilotAppearance = { event(.appearance) }
        browser.onPilotListing = { event(.listing) }
        browser.onPilotRestore = { anchor, _ in event(.restore(anchor)) }
        browser.onPilotReveal = { event(.reveal($0)) }
        browser.onPilotPatch = { event(.patch($0)) }
        browser.onPilotImage = { event(.image($0, $1)) }
        onPilotSidebarChange = { event(.sidebar) }
    }

    func detachWebGrid() {
        onPilotSidebarChange = nil
        pilotSidebarActive = false
        browser.onPilotRename = nil
        browser.onPilotAppearance = nil
        browser.onPilotPatch = nil
        browser.onPilotImage = nil
        browser.onPilotListing = nil
        browser.onPilotRestore = nil
        browser.onPilotReveal = nil
        if webTab.phase != .closed {
            webGrid = false
            browser.pilotSourceIDs = []
            browser.pilotPlaces = false
            webPaused = false
        }
    }

    func webMenu(id: String) -> NSMenu? { browser.pilotContextMenu(id) }

    func performWebCommand(_ command: WebFileWindowCommand) {
        switch command {
        case .navigate(let place): browser.show(place, selecting: nil)
        case .up: browser.goUp()
        case .openSelected: browser.openSelectedEntry()
        case .history(let back): if back { browser.goBack() } else { browser.goForward() }
        case .card(let action, let id): browser.applyPilotCommand(action, id: id)
        case .sort(let key): if webSortKeys.contains(key) { browser.pilotChooseSort(key) }
        case .rename: browser.beginRename()
        case .favorite:
            if case .folder(let url) = webTab.collection.location { browser.onToggleFolderFavorite?(url) }
        case .inspector: browser.onToggleFileViewInspector?()
        case .pickFolder: onOpenFolderFromSidebar?()
        case .revealFolder: pilotSidebarAction("reveal", index: -1)
        }
    }

    func renameWebEntry(id: String, revision: Int, name: String) async throws {
        try await browser.commitPilotRename(id: id, revision: revision, name: name)
    }
}

extension WebFileWindowHost {
    var webPhotosInfo: HomeSourceInfo? { nil }
}
