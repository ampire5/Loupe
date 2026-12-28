import Foundation
import CoreGraphics
import HomeScreenKit
import LoupeCore

/// Inactive tabs retain values only. The window supplies the live browser and viewer.
@MainActor final class MissionTabSessions {
    struct Tab {
        var id: Int
        var folder: URL
        var history: BrowserHistory
        var saved: SessionSnapshot.Browser?
        var grid: GridTabAppearance?
        var pinned = false
        var viewer: URL?
        var view: String?
        var gallery: SessionSnapshot.Tab?
        var zoomMemory: AspectZoomMemory?
        var start = false
        var startState = NativeStart69.State()
        var surface: BrowserLocation?
        var preview: CGImage?
        var surfaceTitle: String?

        var title: String {
            viewer?.lastPathComponent ?? gallery.map { WindowTitle.text(of: $0) } ?? (start ? "Start" : surfaceTitle ?? (folder.lastPathComponent.isEmpty ? "/" : folder.lastPathComponent))
        }

        var stripPhoto: URL? {
            guard let viewer, !PDFFile.matches(viewer), PlaybackMedia.candidate(viewer) != .video else { return nil }
            return viewer
        }

        /// The strip identifies the collection. Overview and window titles
        /// still identify the exact document.
        var stripTitle: String {
            guard let viewer = stripPhoto else { return title }
            if viewer.isFileURL {
                let parent = viewer.deletingLastPathComponent().lastPathComponent
                return parent.isEmpty ? "/" : parent
            }
            if let surfaceTitle, !surfaceTitle.isEmpty { return surfaceTitle }
            if gallery != nil { return "Gallery" }
            return PhotosLocation.asset(in: viewer) != nil ? "Photos" : folder.lastPathComponent
        }

        var sessionTab: SessionSnapshot.Tab {
            if let gallery { return gallery }
            if let viewer { return .file(path: viewer.isFileURL ? viewer.path : viewer.absoluteString, view: view) }
            let home = surface.map(HomeCollections.tab(of:)) ?? (start ? .recent : .folders)
            return .homeKeeping(home, folder: !start && surface == nil ? folder.path : nil, under: nil, browser: saved)
        }

        init(id: Int, folder: URL) {
            self.id = id
            self.folder = folder
            history = BrowserHistory(start: .folder(folder))
        }
    }

    struct ToolbarPin: Codable, Equatable, Sendable {
        var pinned: Bool
        var tabsMode: String
    }

    struct Snapshot: Codable, Equatable, Sendable {
        struct Entry: Codable, Equatable, Sendable {
            var id: Int
            var folder: URL
            var saved: SessionSnapshot.Browser?
            var scroll: CGFloat?
            var pinned: Bool
            var viewer: URL?
            var view: String?
            var gallery: SessionSnapshot.Tab? = nil
            var zoomMemory: AspectZoomMemory? = nil
            var start: Bool
            var source: String?
            var places: Bool?
            var surfaceTitle: String?
            var grid: GridTabAppearance? = nil
        }

        var version = 1
        var tabs: [Entry]
        var selected: Int
        var nextID: Int
        var viewerToolbarPin: ToolbarPin?
        var fullScreen: Bool? = nil
    }

    private static func isPhotosAsset(_ url: URL) -> Bool {
        PhotosLocation.album(in: url)?.isEmpty == false && PhotosLocation.asset(in: url)?.isEmpty == false
    }

    private static func isGallery(_ value: SessionSnapshot.Tab?) -> Bool {
        if let value { if case .gallery = value { return true }; return false }
        return true
    }

    private(set) var tabs: [Tab]
    private(set) var selected: Int
    var viewerToolbarPin: ToolbarPin?
    private var nextID = 2
    private var recentlyClosed: [(index: Int, tab: Tab)] = []
    var canReopen: Bool { !recentlyClosed.isEmpty }

    init(folder: URL) {
        tabs = [Tab(id: 1, folder: folder)]
        selected = 1
    }

    func snapshot() -> Snapshot {
        Snapshot(tabs: tabs.map { tab in
            let location = BrowserLocation.folder(tab.folder)
            var saved = tab.saved
            let selection = tab.history.selection(for: location)
            let anchor = tab.history.anchor(for: location)
            if saved == nil, selection != nil || anchor != nil {
                saved = SessionSnapshot.Browser(selection: selection, anchor: anchor, style: nil)
            }
            let source: String?
            if case .source(let key) = tab.surface { source = key } else { source = nil }
            return Snapshot.Entry(id: tab.id, folder: tab.folder, saved: saved,
                                  scroll: tab.history.scroll(for: location), pinned: tab.pinned,
                                  viewer: tab.viewer, view: tab.view, gallery: tab.gallery, zoomMemory: tab.zoomMemory, start: tab.start, source: source, places: tab.surface == .places, surfaceTitle: tab.surfaceTitle, grid: tab.grid)
        }, selected: selected, nextID: nextID, viewerToolbarPin: viewerToolbarPin)
    }

    func namedWindow(frame: CGRect, screen: String?, fullScreen: Bool) -> SessionSnapshot.Window {
        let zoom = Dictionary(uniqueKeysWithValues: tabs.enumerated().compactMap { index, tab in
            tab.zoomMemory.map { (index, $0) }
        })
        return SessionSnapshot.Window(frame: frame, screen: screen, fullScreen: fullScreen,
            selected: tabs.firstIndex { $0.id == selected } ?? 0,
            tabs: tabs.map(\.sessionTab), zoomMemories: zoom.isEmpty ? nil : zoom,
            pinnedTabs: tabs.indices.filter { tabs[$0].pinned })
    }

    /// Migrates the legacy window's visible tab destinations without consulting the filesystem.
    static func importing(_ window: SessionSnapshot.Window) -> Snapshot? {
        guard !window.tabs.isEmpty else { return nil }
        let root = URL(fileURLWithPath: "/", isDirectory: true)
        let pins = Set(window.pinnedTabs ?? [])

        func fileURL(_ path: String?) -> URL? {
            guard let path, path.hasPrefix("/"), path != "/" else { return nil }
            return URL(fileURLWithPath: path, isDirectory: false)
        }

        func folderURL(_ path: String?) -> URL? {
            guard let path, path.hasPrefix("/") else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true)
        }

        func parkedFolder(_ under: SessionSnapshot.Tab?) -> URL? {
            switch under {
            case .file(let path, _): fileURL(path)?.deletingLastPathComponent()
            case .homeOver(_, let path, let previous, _): folderURL(path) ?? parkedFolder(previous)
            default: nil
            }
        }

        var pinned: [Snapshot.Entry] = []
        var unpinned: [Snapshot.Entry] = []
        for (index, old) in window.tabs.enumerated() {
            var entry = Snapshot.Entry(id: index + 1, folder: root, saved: nil, scroll: nil,
                                       pinned: pins.contains(index), viewer: nil, view: nil,
                                       start: false, source: nil, places: nil, surfaceTitle: nil)

            func showHome(_ home: HomeTab, folder: URL?) {
                entry.folder = folder ?? root
                if case .source(let key) = HomeCollections.location(of: home) {
                    entry.source = key
                    entry.surfaceTitle = WindowTitle.title(of: home)
                } else if folder == nil {
                    entry.places = true
                    entry.surfaceTitle = WindowTitle.title(of: home)
                }
            }

            entry.zoomMemory = window.zoomMemories?[index]
            switch old {
            case .file(let path, let view):
                if let photos = URL(string: path), Self.isPhotosAsset(photos) {
                    entry.viewer = photos
                    entry.view = view
                    entry.source = PhotosLocation.album(in: photos).map(PhotosLocation.collection)
                } else if let file = fileURL(path) {
                    entry.viewer = file
                    entry.view = view
                    entry.folder = file.deletingLastPathComponent()
                } else {
                    entry.start = true
                }
            case .home(let home):
                showHome(home, folder: nil)
            case .homeOver(let home, let path, let under, let browser):
                showHome(home, folder: folderURL(path) ?? parkedFolder(under))
                entry.saved = browser
            case .gallery:
                entry.gallery = old
                entry.source = HomeCollections.stash
                entry.surfaceTitle = WindowTitle.title(of: .stash)
            }
            if entry.pinned { pinned.append(entry) } else { unpinned.append(entry) }
        }
        let tabs = pinned + unpinned
        let selected = window.tabs.indices.contains(window.selected) ? window.selected + 1 : tabs[0].id
        return Snapshot(tabs: tabs, selected: selected, nextID: window.tabs.count + 1, fullScreen: window.fullScreen)
    }

    @discardableResult
    func restore(_ snapshot: Snapshot) -> Bool {
        let ids = Set(snapshot.tabs.map(\.id))
        guard snapshot.version == 1, let largestID = ids.max(), ids.contains(snapshot.selected),
              ids.count == snapshot.tabs.count, snapshot.nextID > largestID, snapshot.nextID < Int.max,
              snapshot.tabs.allSatisfy({ $0.id > 0 && $0.folder.isFileURL && ($0.viewer.map { $0.isFileURL || Self.isPhotosAsset($0) } ?? true) && Self.isGallery($0.gallery) }),
              !zip(snapshot.tabs, snapshot.tabs.dropFirst()).contains(where: { !$0.0.pinned && $0.1.pinned })
        else { return false }

        tabs = snapshot.tabs.map { entry in
            var tab = Tab(id: entry.id, folder: entry.folder)
            tab.saved = entry.saved
            tab.grid = entry.grid
            tab.pinned = entry.pinned
            tab.viewer = entry.viewer
            tab.view = entry.view
            tab.gallery = entry.gallery
            tab.zoomMemory = entry.zoomMemory
            tab.start = entry.start
            tab.surface = entry.places == true ? .places : entry.source.map(BrowserLocation.source)
            tab.surfaceTitle = entry.surfaceTitle
            if let place = tab.surface { tab.history = BrowserHistory(start: place) }
            if entry.saved != nil || entry.scroll != nil {
                tab.history.remember(selection: entry.saved?.selection, scroll: entry.scroll ?? 0,
                                     anchor: entry.saved?.anchor)
            }
            return tab
        }
        recentlyClosed.removeAll()
        viewerToolbarPin = snapshot.viewerToolbarPin
        selected = snapshot.selected
        nextID = max(nextID, snapshot.nextID)
        return true
    }

    /// Keep the existing tabs and their live history, remapping saved tab IDs into this window.
    @discardableResult
    func append(_ snapshots: [Snapshot]) -> Bool {
        var firstSelection: Int?
        var pinned: [Tab] = []
        var unpinned: [Tab] = []
        for snapshot in snapshots {
            let source = MissionTabSessions(folder: URL(fileURLWithPath: "/", isDirectory: true))
            guard source.restore(snapshot), snapshot.tabs.count < Int.max - nextID else { continue }
            for var tab in source.tabs {
                let wasSelected = tab.id == snapshot.selected
                tab.id = nextID
                nextID += 1
                if firstSelection == nil, wasSelected { firstSelection = tab.id }
                if tab.pinned { pinned.append(tab) } else { unpinned.append(tab) }
            }
        }
        guard let firstSelection else { return false }
        let boundary = tabs.firstIndex { !$0.pinned } ?? tabs.count
        tabs.insert(contentsOf: pinned, at: boundary)
        tabs.append(contentsOf: unpinned)
        selected = firstSelection
        return true
    }

    var current: Tab {
        get { tabs.first { $0.id == selected }! }
        set {
            // A delayed snapshot cannot replace a different tab or undo a pin change.
            guard newValue.id == selected, let index = tabs.firstIndex(where: { $0.id == selected }) else { return }
            var tab = newValue
            tab.pinned = tabs[index].pinned
            tabs[index] = tab
        }
    }

    func acceptPreview(_ picture: CGImage, for id: Int, url: URL) -> Bool {
        guard let i = tabs.firstIndex(where: { $0.id == id }), selected != id,
              tabs[i].preview == nil, (tabs[i].viewer ?? tabs[i].folder) == url else { return false }
        tabs[i].preview = picture
        return true
    }

    @discardableResult
    func add(_ folder: URL) -> Int {
        tabs.append(Tab(id: nextID, folder: folder))
        selected = nextID
        nextID += 1
        return selected
    }

    @discardableResult
    func select(_ id: Int) -> Bool {
        guard selected != id, tabs.contains(where: { $0.id == id }) else { return false }
        selected = id
        return true
    }

    func close(_ id: Int) -> Bool {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0.id == id }),
              !tabs[index].pinned else { return false }
        recentlyClosed.append((index, tabs.remove(at: index)))
        if recentlyClosed.count > ClosedTabs.limit { recentlyClosed.removeFirst() }
        if selected == id { selected = tabs[min(index, tabs.count - 1)].id }
        return true
    }

    /// Reopen in the original position, respecting tabs pinned since the close.
    /// Assign a fresh ID so late callbacks cannot target the restored tab.
    @discardableResult
    func reopen() -> Bool {
        guard let closed = recentlyClosed.popLast() else { return false }
        var tab = closed.tab
        tab.id = nextID
        nextID += 1
        let boundary = tabs.firstIndex { !$0.pinned } ?? tabs.count
        tabs.insert(tab, at: min(tabs.count, max(boundary, closed.index)))
        selected = tab.id
        return true
    }

    /// Moves a logical tab, preserving its state and allocating an ID local to the receiving window.
    @discardableResult
    func transfer(_ id: Int, to destination: MissionTabSessions, replacingDestination: Bool = false,
                  replacingSoleSource: Bool = false, gap: Int? = nil) -> Int? {
        guard destination !== self, tabs.count > 1 || replacingSoleSource,
              let index = tabs.firstIndex(where: { $0.id == id }),
              !replacingDestination || destination.tabs.count == 1 else { return nil }
        var tab = tabs.remove(at: index)
        if tabs.isEmpty {
            add(tab.folder)
            current.start = true
        } else if selected == id {
            selected = tabs[min(index, tabs.count - 1)].id
        }
        tab.id = destination.nextID
        destination.nextID += 1
        if replacingDestination {
            destination.tabs = [tab]
        } else {
            let boundary = destination.tabs.firstIndex { !$0.pinned } ?? destination.tabs.endIndex
            let range = tab.pinned ? 0...boundary : boundary...destination.tabs.count
            let index = min(range.upperBound, max(range.lowerBound, gap ?? range.upperBound))
            destination.tabs.insert(tab, at: index)
        }
        destination.selected = tab.id
        return tab.id
    }

    func pin(_ id: Int) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        var tab = tabs.remove(at: index)
        tab.pinned.toggle()
        let boundary = tabs.firstIndex { !$0.pinned } ?? tabs.count
        tabs.insert(tab, at: boundary)
    }

    func move(_ id: Int, to gap: Int) -> Bool {
        let pins = Set(tabs.filter(\.pinned).map(\.id))
        guard let order = TabOverviewOrder.moving(id, toGap: gap, in: tabs.map(\.id), pinned: pins),
              let source = tabs.firstIndex(where: { $0.id == id }),
              let destination = order.firstIndex(of: id) else { return false }
        let tab = tabs.remove(at: source)
        tabs.insert(tab, at: destination)
        return true
    }
}
