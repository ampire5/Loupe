#if DEBUG
import AppKit
import WebKit
import LoupeCore
import LoupeRender
import HomeScreenKit
import HomeScreenModel

@MainActor enum LibraryBench {
    enum Failure: Error { case grid, opening, indexing, form }

    static func run() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("Sample", isDirectory: true)
        try await Task.detached(priority: .utility) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 480, pixelsHigh: 360,
                bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0)!
            memset(bitmap.bitmapData!, 120, bitmap.bytesPerRow * bitmap.pixelsHigh)
            let data = bitmap.representation(using: .jpeg, properties: [:])!
            for i in 1...4 { try data.write(to: folder.appendingPathComponent("\(i).jpg")) }
        }.value
        defer { try? FileManager.default.removeItem(at: root) }
        let reader = FileReader(threads: 1)
        let store = ThumbnailStore(directory: root, reader: reader, thumbSize: 512, limitBytes: 8_000_000)
        for _ in 0..<2 {
            let summary = try await LibraryCommands.run([folder], importing: false, store: store,
                                                       setup: DetectorSetup()) { _ in }
            print(summary)
            guard summary.contains("0 unavailable") else { throw Failure.indexing }
        }
        let labels = try await Task.detached(priority: .utility) {
            let db = try SQLiteConnection(path: root.appendingPathComponent("Catalog.db").path, pragmas: [])
            let url = root.appendingPathComponent("results.jsonl")
            var output = ""
            try db.query("""
                SELECT id,size,mtime,(SELECT value FROM meta WHERE key='catalog_id') FROM files WHERE name!='3.jpg'
                """, []) { r in
                let score: [String: Any] = ["file": r.int(0), "size": r.int(1), "modified": r.double(2),
                    "catalog": r.text(3), "provider": "example", "scores": ["play": 0.8]]
                output += String(decoding: try JSONSerialization.data(withJSONObject: score), as: UTF8.self) + "\n"
            }
            try output.write(to: url, atomically: true, encoding: .utf8)
            return url
        }.value
        print(try await LibraryCommands.run([labels], importing: true, store: store, setup: DetectorSetup()) { _ in })
        let viewer = ViewerWindowController(cache: ImageCache(loader: MetalPyramidLoader(), reader: reader),
            thumbnails: store, thumbnailsReady: nil, positions: FolderPositions(database: nil),
            folderSettings: FolderSettings(database: nil), recent: nil)
        let registry = WindowRegistry()
        registry.add(viewer)
        guard let window = viewer.window else { throw Failure.grid }
        defer { registry.isQuitting = true; window.close() }
        viewer.missionSessions = MissionTabSessions(folder: folder)
        viewer.useDirectFolders = true
        window.setContentSize(.init(width: 940, height: 640))
        window.orderFront(nil)
        viewer.startBrowsing(folder)
        viewer.browserVisibilityChanged(true)
        guard let host = viewer.directFolder else { throw Failure.grid }
        // Other windows can occlude an orderFront test window. Restore the simulated
        // foreground phase only in that case, and wait for asynchronous listings.
        func waitFor(_ name: String, _ ready: () -> Bool) async throws {
            let until = ContinuousClock.now + .seconds(4)
            repeat {
                if host.browserTab.phase == .parked && !window.occlusionState.contains(.visible) {
                    viewer.browserVisibilityChanged(true)
                }
                if ready() { return }
                try await Task.sleep(for: .milliseconds(30))
            } while .now < until
            print("Timeout", name, host.browserTab.phase, host.browserTab.collection.entries.count)
            throw Failure.grid
        }
        let commands = LibraryCommands()
        for _ in 0..<3 {
            let start = ThreadCPU.milliseconds()
            commands.searchSheet(counts: [.face: 3], labels: ["play": 3], store: store, viewer: viewer, window: window)
            print("Sheet CPU ms", ThreadCPU.milliseconds() - start)
            guard let sheet = window.attachedSheet else { throw Failure.form }
            window.endSheet(sheet, returnCode: .alertSecondButtonReturn)
            try await Task.sleep(for: .milliseconds(400))
        }
        viewer.browserVisibilityChanged(true)
        func sampleLayout(_ page: LibraryPage, _ name: String) throws {
            guard let out = ProcessInfo.processInfo.environment["LOUPE_COLLECTION_PREVIEW"],
                  let rep = page.bitmapImageRepForCachingDisplay(in: page.bounds) else { return }
            page.cacheDisplay(in: page.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out).appendingPathComponent(name + ".png"))
        }
        host.source.categories?.state.webEnabled = false
        var retained: LibraryPage?
        for _ in 0..<3 {
            viewer.browserVisibilityChanged(true)
            let start = ThreadCPU.milliseconds()
            commands.handle(4, viewer: viewer, store: store)
            window.contentView?.layoutSubtreeIfNeeded()
            print("Categories CPU ms", ThreadCPU.milliseconds() - start)
            try await Task.sleep(for: .milliseconds(500))
            viewer.browserVisibilityChanged(true)
            window.contentView?.layoutSubtreeIfNeeded()
            print("Page", host.browserTab.phase, host.container.isHidden, host.tools.isHidden, host.location == LibraryPage.location, host.tools.bounds, host.tools.isHiddenOrHasHiddenAncestor,
                  host.tools.subviews.flatMap { $0.subviews }.map { (String(describing: type(of: $0)), $0.bounds, ($0 as? LibraryPage)?.active) })
            guard window.attachedSheet == nil, host.location == LibraryPage.location,
                  let page = host.tools.subviews.flatMap({ $0.subviews }).compactMap({ $0 as? LibraryPage }).first,
                  page.active, page.window === window, page.bounds.size == host.tools.bounds.size,
                  page.bounds.width > 500, retained == nil || retained === page else { throw Failure.form }
            if retained == nil { try sampleLayout(page, "shelf") }
            retained = page
            host.header.onCommand?(.back)
            try await Task.sleep(for: .milliseconds(200))
            guard !page.active, host.location == .folder(folder) else { throw Failure.grid }
        }
        viewer.showCategories()
        for (mode, count) in [(LibraryView.sets, 1), (.episodes, 2), (.photos, 3)] {
            let rows = try await store.librarySearch(kinds: [], label: "play", minimum: 0.5, view: mode)
            guard rows.groups.count == count else { throw Failure.indexing }
            let start = ThreadCPU.milliseconds()
            viewer.showLibrary(rows.groups, view: mode, title: "Example")
            print("Grid CPU ms", ThreadCPU.milliseconds() - start)
            let until = ContinuousClock.now + .seconds(4)
            while host.browserTab.collection.entries.count != count, ContinuousClock.now < until {
                try await Task.sleep(for: .milliseconds(30))
            }
            guard host.location == .source(CollectionSource.libraryID),
                  host.browserTab.collection.entries.count == count else { throw Failure.grid }
        }
        let entries = host.browserTab.collection.entries
        host.collections.open(entries[1], how: .open)
        guard viewer.session.playlist?.files == entries.map(\.url),
              viewer.session.playlist?.current == entries[1].url else { throw Failure.opening }
        viewer.showHome(tab: .folders)
        guard host.location == .source(CollectionSource.libraryID) else { throw Failure.grid }
        host.header.onCommand?(.back)
        try await Task.sleep(for: .milliseconds(200))
        try await waitFor("return from grid") { host.location == LibraryPage.location && retained?.active == true }
        guard let page = retained, let item = try await store.collectionSets().first else { throw Failure.indexing }
        let map = try await store.collectionMap(item)
        guard map.ids.count == 4, map.hits["play"] == [0, 1, 3],
              let folderURL = map.folder, folderURL.standardizedFileURL.path == folder.standardizedFileURL.path,
              await store.collectionCover(item) != nil else { throw Failure.indexing }
        for round in 0..<3 {
            for route in [CollectionRoute.years, .year(item.year), .set(item)] {
                try await waitFor("collection visible") { page.active }
                let t = ThreadCPU.milliseconds()
                page.state.push(route)
                window.contentView?.layoutSubtreeIfNeeded()
                print("Collection route", round, ThreadCPU.milliseconds() - t)
                try await Task.sleep(for: .milliseconds(160))
            }
            if round == 0, ProcessInfo.processInfo.environment["LOUPE_COLLECTION_PREVIEW"] != nil {
                try sampleLayout(page, "detail")
                window.setContentSize(.init(width: 540, height: 600))
                try await Task.sleep(for: .milliseconds(250))
                try await waitFor("compact layout") { page.active }
                try await Task.sleep(for: .milliseconds(180))
                try sampleLayout(page, "compact")
                window.setContentSize(.init(width: 940, height: 640))
            }
            let subset = map.photos(map.hits["play"] ?? [])
            guard subset.map({ $0.files[0].lastPathComponent }) == ["1.jpg", "2.jpg", "4.jpg"] else { throw Failure.grid }
            viewer.showLibrary(subset, view: .photos, title: "Match")
            try await Task.sleep(for: .milliseconds(200))
            try await waitFor("subset") { host.browserTab.collection.entries.count == 3 }
            host.header.onCommand?(.back)
            try await Task.sleep(for: .milliseconds(180))
            try await waitFor("map") { page.active && page.state.route == .set(item) }
            page.state.openFolder?(folderURL)
            try await Task.sleep(for: .milliseconds(300))
            try await waitFor("folder") { host.location == .folder(folderURL) && host.browserTab.collection.entries.count == 4 }
            host.header.onCommand?(.back)
            try await Task.sleep(for: .milliseconds(150))
            try await waitFor("map after folder") { page.active && page.state.route == .set(item) }
            for _ in 0..<3 { host.header.onCommand?(.back) }
            guard page.active, page.state.route == .home else { throw Failure.grid }
        }
        window.makeKeyAndOrderFront(nil)
        let historyOnly = CommandLine.arguments.contains("--history-only")
        if !historyOnly { NSApp.activate(ignoringOtherApps: true) }
        try await waitFor("key") { (historyOnly || window.isKeyWindow) && page.active }
        page.state.push(.year(item.year))
        page.state.push(.set(item))
        func pressSide(_ number: Int) throws {
            for type in [CGEventType.otherMouseDown, .otherMouseUp] {
                guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: .zero,
                                          mouseButton: .center) else { throw Failure.form }
                event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(number))
                guard let input = NSEvent(cgEvent: event) else { throw Failure.form }
                window.sendEvent(input)
            }
        }
        if historyOnly { host.header.onCommand?(.back) } else { try pressSide(3) }
        try await waitFor("side back") { page.state.route == .year(item.year) }
        if historyOnly { host.header.onCommand?(.forward) } else { try pressSide(4) }
        try await waitFor("side forward") { page.state.route == .set(item) }
        page.state.viewFrame(map, index: 1)
        guard viewer.session.playlist?.current.lastPathComponent == "2.jpg",
              viewer.session.playlist?.files.count == 4 else { throw Failure.opening }
        viewer.showHome(tab: .folders)
        try await waitFor("return to map") { host.location == LibraryPage.location && page.state.route == .set(item) }
        print(historyOnly ? "History and direct frame passed (mouse skipped)" : "Side buttons and direct frame passed")
        page.state.webEnabled = true
        page.state.push(.home)
        func webView(_ root: NSView) -> WKWebView? {
            if let web = root as? WKWebView { return web }
            for child in root.subviews {
                if let web = webView(child) { return web }
            }
            return nil
        }
        try await waitFor("web view") { webView(page) != nil }
        guard let web = webView(page) else { throw Failure.form }
        let deadline = ContinuousClock.now + .seconds(8)
        while (try? await web.evaluateJavaScript("!!document.querySelector('.sample')")) as? Bool != true {
            guard ContinuousClock.now < deadline else { throw Failure.form }
            try await Task.sleep(for: .milliseconds(80))
        }
        _ = try await web.evaluateJavaScript("document.querySelector('.sample').click()")
        try await waitFor("one click") {
            host.location == .source(CollectionSource.libraryID) && host.browserTab.collection.entries.count == 3
        }
        let selected = host.browserTab.collection.entries[2]
        guard host.collections.menu(for: selected).contains(where: { $0.id == "set-on-disk" }) else { throw Failure.form }
        host.collections.perform("set-on-disk", on: selected)
        func verifySelection(_ expected: URL) async throws {
            guard let actual = host.target.selectedEntry?.url else { throw Failure.grid }
            // The playlist and the grid can address the same file via different APFS paths.
            try await Task.detached(priority: .userInitiated) {
                let keys: Set<URLResourceKey> = [.fileResourceIdentifierKey]
                guard let a = try actual.resourceValues(forKeys: keys).fileResourceIdentifier,
                      let b = try expected.resourceValues(forKeys: keys).fileResourceIdentifier,
                      a.isEqual(b) else { throw Failure.grid }
            }.value
        }
        try await waitFor("disk grid") {
            host.location == .folder(selected.url.deletingLastPathComponent()) &&
            host.browserTab.collection.entries.count == 4 && host.target.selectedEntry?.url.lastPathComponent == selected.url.lastPathComponent
        }
        try await verifySelection(selected.url)
        host.header.onCommand?(.back)
        try await waitFor("web return") { page.active && page.state.route == .home }
        _ = try await web.evaluateJavaScript("document.querySelector('.sample').click()")
        try await waitFor("filtered grid again") { host.browserTab.collection.entries.count == 3 }
        host.collections.open(host.browserTab.collection.entries[1], how: .open)
        guard let current = viewer.libraryFileOnDisk else { throw Failure.opening }
        viewer.goToSetOnDisk(current)
        try await Task.sleep(for: .milliseconds(400))
        try await waitFor("disk from viewer") {
            host.browserTab.collection.entries.count == 4 && host.target.selectedEntry?.url.lastPathComponent == current.lastPathComponent
        }
        try await verifySelection(current)
        host.header.onCommand?(.back)
        try await waitFor("catalog after disk") { page.active && page.state.route == .home }
        print("Disk from result grid and viewer passed")
        _ = try await web.evaluateJavaScript("document.querySelector('.tag .add').click()")
        try await waitFor("combine") { page.state.route == .search && host.location == LibraryPage.location }
        print("One-click results and adding a condition passed")
        print("Library bench passed")
    }
}
#endif
