#if DEBUG
import AppKit
import HomeScreenKit
import HomeScreenWeb
import LoupeCore
import WebKit

/// Exercise Loupe's actual folder provider and renderer without constructing a
/// viewer, native browser or native card grid. No file mutations or menus.
@MainActor final class WebFolderProbe: WebFileWindowHost {
    let webTab = BrowserTab()
    let folders: FolderBrowserSource
    let target: BrowserTabSourceTarget
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
                          styleMask: [.titled], backing: .buffered, defer: false)
    private var event: ((WebFileWindowEvent) -> Void)?
    private var page: WebFilePilot!
    private var collection: BrowserCollection { webTab.collection }
    var webAnchor: BrowserAnchor? { webTab.anchor }
    var webSelection: String? { collection.selection.primaryID }
    let webMultiple = true
    let webSortKeys = BrowserSort.Key.allCases
    var webSize: CGFloat = 180 { didSet { event?(.appearance) } }
    let webInspector = false
    let webFavorite = false
    var webRequestsImages: Bool { webTab.phase == .visible && !webPaused }
    var webPaused = false
    var webGrid = false
    var pilotSidebarActive = false
    let isSidebarVisible = true
    let sidebarWidth: CGFloat = 240

    init(store: ThumbnailStore, root: URL) {
        target = BrowserTabSourceTarget(tab: webTab)
        folders = FolderBrowserSource(thumbnails: store, places: BrowserPlaces(database: nil), settings: nil,
                                      positions: FolderPositions(database: nil), recent: nil, stores: [])
        folders.sourceTarget = target
        window.isReleasedWhenClosed = false
        target.window = window
        target.onImage = { [weak self] in self?.event?(.image($0, $1)) }
        target.onCardChange = { [weak self] in self?.event?(.patch($0 ?? "")) }
        target.onNavigate = { [weak self] in self?.load($0, selecting: $1) }
        target.onReload = { [weak self] in
            guard let self else { return }
            self.load(self.collection.location, selecting: self.webSelection)
        }
        webTab.images.deliver = { [weak folders] request in
            folders?.wantImages(request.ids, visible: request.visibleCount, width: request.width)
        }
        let row = HomeSidebarRow(id: "media", title: "Media", symbol: "folder", location: .folder(root), expandable: true)
        webTab.sidebar.setSections([HomeSidebarSection(id: "places", title: nil, rows: [row])], at: .folder(root))
        webTab.sidebar.folders = { [weak folders] in try await folders?.folders(in: $0) ?? [] }
        webTab.sidebar.onChange = { [weak self] in self?.event?(.sidebar) }
        page = WebFilePilot(home: self, folders: folders)
    }

    private func load(_ location: BrowserLocation, selecting: String? = nil) {
        webTab.open(location, from: folders, sort: folders.sort(for: location), selecting: selecting) { [weak self] in
            guard let self else { return }
            self.page.sync()
            self.event?(.listing)
        }
        page.sync()
    }

    func attachWebGrid(_ view: NSView, sources: Set<String>, event: @escaping (WebFileWindowEvent) -> Void) {
        self.event = event
        window.contentView = view
    }
    func detachWebGrid() { event = nil }
    func webMenu(id: String) -> NSMenu? { nil }
    func pilotSidebarMenu(_ index: Int) -> NSMenu? { nil }
    func showPilotSources(in view: NSView, at point: CGPoint) {}
    func movePilotFavorite(_ folder: URL, before other: URL?) {}
    func renameWebEntry(id: String, revision: Int, name: String) async throws { throw CancellationError() }
    func routeSidebar(_ destination: SidebarNavigation.Destination?) {
        if case .here(let location, _) = destination { load(location) }
    }
    func performWebCommand(_ command: WebFileWindowCommand) {
        switch command {
        case .navigate(let place): load(place)
        case .card(let action, let id):
            webTab.perform(action, id: id, selectionChanged: { self.event?(.patch("")) }) { entry, click in
                if click == .open && entry.isContainer { self.load(.folder(entry.url)) }
            }
        case .sort(let key): webTab.rearrange(sort: key) { [weak self] in self?.event?(.listing) }
        case .history(let back): move(back ? .back : .forward)
        case .up:
            if case .folder(let url) = collection.location { move(.up(parent: folders.parent(of: url))) }
        default: break
        }
    }

    private func move(_ step: BrowserTab.Move) {
        guard let arrival = webTab.navigate(step, offset: CGFloat(webTab.scrollOffset)) else { return }
        webTab.cards.resetPlace()
        load(arrival.location, selecting: arrival.selection)
    }

    private func wait(_ label: String, until condition: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(10)
        while !condition() && ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(30)) }
        print("INDEPENDENT", label, collection.entries.count, page.metrics)
        if !condition() { print("INDEPENDENT failed", webAnchor?.index as Any, webSelection as Any, webTab.images.visibleIDs.count) }
        try WebFileBench.check(condition())
    }

    func run(root: URL) async throws {
        defer { webTab.transition(to: .closed); page.stop(); folders.stop(); window.close() }
        window.orderFrontRegardless()
        let large = root.appendingPathComponent("Long", isDirectory: true)
        load(.folder(large))
        try await wait("images") { self.collection.entries.count >= 10000 && self.page.images.served > 0 }
        let second = collection.entries[1].id
        _ = try await page.web.evaluateJavaScript("document.querySelector('.card[data-i=\"1\"]').click()")
        try await wait("selection") { self.webSelection == second }
        let end = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < end {
            if try await page.web.evaluateJavaScript("pilot.report().dom > 0 && pilot.report().loaded === pilot.report().dom") as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(40))
        }
        let loaded = try await page.web.evaluateJavaScript("pilot.report().loaded") as? Int ?? 0
        let visible = try await page.web.evaluateJavaScript("pilot.report().dom") as? Int
        try WebFileBench.check(loaded > 0 && loaded == visible)
        let shot = try await page.web.takeSnapshot(configuration: nil)
        let data = try WebFileBench.require(shot.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?.representation(using: .png, properties: [:]))
        let output = root.deletingLastPathComponent().appendingPathComponent("pilot-independent.png")
        try await Task.detached { try data.write(to: output) }.value
        _ = try await page.web.evaluateJavaScript("pilot.scrollTo(.45)")
        try await wait("middle") { (self.webAnchor?.index ?? 0) > 3500 }
        let anchor = try WebFileBench.require(webAnchor)
        print("INDEPENDENT saved", anchor.index, anchor.offset)
        performWebCommand(.up)
        try await wait("up") { self.collection.location == .folder(root) && self.webSelection == large.path }
        performWebCommand(.history(back: true))
        try await wait("back") { self.collection.location == .folder(large) && self.webSelection == second && self.webAnchor?.id == anchor.id && !self.webTab.images.visibleIDs.isEmpty }
        webTab.transition(to: .parked)
        page.sync()
        try WebFileBench.check(webTab.images.request.ids.isEmpty)
        webTab.transition(to: .visible)
        page.sync()
        try await wait("resume") { !self.webTab.images.visibleIDs.isEmpty }
        try WebFileBench.check(webSelection == second && webAnchor?.id == anchor.id)
        print("INDEPENDENT PASS", loaded)
    }
}
#endif
