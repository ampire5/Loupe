#if DEBUG
import AppKit
import SwiftUI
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
                SELECT id,size,mtime,(SELECT value FROM meta WHERE key='catalog_id'),name FROM files WHERE name!='3.jpg'
                """, []) { r in
                let quantity = r.text(4) == "4.jpg" ? "count:cat:2" : "count:cat:1"
                let score: [String: Any] = ["file": r.int(0), "size": r.int(1), "modified": r.double(2),
                    "catalog": r.text(3), "provider": "example", "scores": ["play": 0.8, "person:Alex": 0.9, "event:sample": 0.7, quantity: 0.9]]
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
                if (host.browserTab.phase == .parked || !viewer.isShowingHome) && !window.occlusionState.contains(.visible) {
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
        func sampleLayout(_ page: NSView, _ name: String) throws {
            guard let out = ProcessInfo.processInfo.environment["LOUPE_COLLECTION_PREVIEW"],
                  let rep = page.bitmapImageRepForCachingDisplay(in: page.bounds) else { return }
            page.cacheDisplay(in: page.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out).appendingPathComponent(name + ".png"))
        }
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
        func checkDrag(_ host: NSHostingView<LibraryMatches>, dx: CGFloat) throws {
            let initial = host.frame
            func handle(_ view: NSView) -> LabelDragView? {
                if let drag = view as? LabelDragView { return drag }
                for child in view.subviews {
                    if let drag = handle(child) { return drag }
                }
                return nil
            }
            guard let grip = handle(host), !grip.bounds.isEmpty else { throw Failure.form }
            let mouse = grip.convert(CGPoint(x: grip.bounds.midX, y: grip.bounds.midY), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
                let point = type == .leftMouseDown ? mouse : CGPoint(x: mouse.x + dx, y: mouse.y - 18)
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { throw Failure.form }
                window.sendEvent(event)
            }
            guard abs(host.frame.minX - initial.minX - dx) < 1, host.frame.minY < initial.minY else {
                print("Drag failed", initial, host.frame, mouse, grip.bounds, window.contentView?.safeAreaRect as Any,
                      window.contentView?.hitTest(mouse) as Any)
                throw Failure.form
            }
        }
        var labelsVisible = false
        var blankFrames = 0
        viewer.observePinnedLabels = { visible in
            if labelsVisible && !visible { blankFrames += 1 }
            labelsVisible = visible
        }
        let pinStart = ThreadCPU.milliseconds()
        viewer.pinLabels(true)
        print("Pin CPU ms", ThreadCPU.milliseconds() - pinStart)
        try await waitFor("pin on second photo") { viewer.labelsPhoto?.lastPathComponent == "2.jpg" && labelsVisible }
        guard let pinned = viewer.labelsHost else { throw Failure.form }
        try checkDrag(pinned, dx: 35)
        let moved = pinned.frame
        guard viewer.session.go(by: -1) else { throw Failure.opening }
        try await waitFor("first tagged photo") { viewer.labelsPhoto?.lastPathComponent == "1.jpg" }
        try await Task.sleep(for: .milliseconds(250))
        guard viewer.labelsHost === pinned, pinned.frame == moved, labelsVisible, blankFrames == 0 else { print("Labels disappeared between tagged frames", blankFrames); throw Failure.grid }
        guard viewer.session.go(by: 1) else { throw Failure.opening }
        try await waitFor("second tagged photo") { viewer.labelsPhoto?.lastPathComponent == "2.jpg" }
        guard viewer.session.go(by: 1) else { throw Failure.opening }
        try await waitFor("follow third photo") { viewer.labelsPhoto?.lastPathComponent == "3.jpg" }
        try await waitFor("untagged photo clears labels") { !labelsVisible }
        viewer.showHome(tab: .folders)
        try await waitFor("hide pinned labels") { viewer.labelsPhoto == nil }
        viewer.pinLabels(false)
        try await waitFor("return to map") { host.location == LibraryPage.location && page.state.route == .set(item) }
        print(historyOnly ? "History and direct frame passed (mouse skipped)" : "Side buttons and direct frame passed")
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
        func waitWeb(_ expression: String) async throws {
            let deadline = ContinuousClock.now + .seconds(8)
            while (try? await web.evaluateJavaScript(expression)) as? Bool != true {
                guard ContinuousClock.now < deadline else { print("Web timeout", expression); throw Failure.form }
                try await Task.sleep(for: .milliseconds(80))
            }
        }
        page.state.push(.people)
        try await waitWeb("document.querySelector('.catalog.people .sample img')?.naturalWidth > 0")
        _ = try await web.evaluateJavaScript("document.querySelector('.catalog.people .sample').click()")
        try await waitWeb("!!document.querySelector('.profile.people') && document.querySelectorAll('.poster').length===1")
        page.state.push(.genres)
        try await waitWeb("!!document.querySelector('.catalog:not(.people) .sample')")
        _ = try await web.evaluateJavaScript("document.querySelector('.catalog .sample:not(:has(em))').click()")
        try await waitWeb("!!document.querySelector('.profile') && document.querySelectorAll('.poster').length===1")
        _ = try await web.evaluateJavaScript("document.querySelector('.toggle button:last-child').click()")
        try await waitWeb("document.querySelectorAll('.photos .poster').length===3")
        _ = try await web.evaluateJavaScript("document.querySelectorAll('.photos .poster')[2].click()")
        try await waitFor("matching frame after gap") { !viewer.isShowingHome && viewer.session.playlist?.current.lastPathComponent == "4.jpg" }
        viewer.showHome(tab: .folders)
        try await waitFor("return to genre") { page.active && page.state.route == .topic("play") }
        try await waitWeb("document.querySelectorAll('.photos .poster').length===3")
        print("Pinned labels, genre sets, photos and return passed")
        page.state.push(.home)
        try await waitWeb("!!document.querySelector('.rail .sample')")
        let filtered = map.photos(map.hits["play"] ?? [])
        viewer.showLibrary(filtered, view: .photos, title: "Match")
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
        viewer.showLibrary(filtered, view: .photos, title: "Match")
        try await waitFor("filtered grid again") { host.browserTab.collection.entries.count == 3 }
        host.collections.open(host.browserTab.collection.entries[1], how: .open)
        guard let current = viewer.libraryFileOnDisk else { throw Failure.opening }
        viewer.goToSetOnDisk(current)
        try await Task.sleep(for: .milliseconds(400))
        try await waitFor("disk from viewer") {
            host.browserTab.collection.entries.count == 4 && host.target.selectedEntry?.url.lastPathComponent == current.lastPathComponent
        }
        try await verifySelection(current)
        func embeddedCard(_ view: NSView) -> NSHostingView<LibraryMatches?>? {
            if let card = view as? NSHostingView<LibraryMatches?> { return card }
            for child in view.subviews {
                if let card = embeddedCard(child) { return card }
            }
            return nil
        }
        for round in 0..<3 {
            let start = ThreadCPU.milliseconds()
            host.toggleInspector()
            window.contentView?.layoutSubtreeIfNeeded()
            print("Grid Info CPU ms", round, ThreadCPU.milliseconds() - start)
            try await waitFor("grid labels") {
                guard let card = embeddedCard(host.inspector.view) else { return false }
                return card.frame.height > 0 && card.rootView?.photo == host.target.selectedEntry?.url
            }
            guard let card = embeddedCard(host.inspector.view) else { throw Failure.form }
            if round == 0 { try sampleLayout(card, "labels-info") }
            let untagged = host.browserTab.collection.entries.first { $0.url.lastPathComponent == "3.jpg" }
            guard let untagged else { throw Failure.grid }
            host.inspector.loader.select(untagged)
            try await waitFor("no grid labels") { card.rootView?.photo == untagged.url && card.frame.height == 0 }
            host.toggleInspector()
            guard card.rootView == nil else { throw Failure.form }
        }
        guard let context = viewer.matchContext, context.photo?.lastPathComponent == current.lastPathComponent else { throw Failure.grid }
        for round in 0..<3 {
            let t = ThreadCPU.milliseconds()
            viewer.showLibraryMatches()
            print("Photo labels", round, ThreadCPU.milliseconds() - t)
            try await waitFor("labels shown") { viewer.labelsHost?.superview != nil }
            try await Task.sleep(for: .milliseconds(250))
            guard let host = viewer.labelsHost else { throw Failure.form }
            if round == 0 { try sampleLayout(host, "labels-floating") }
            try checkDrag(host, dx: host.frame.minX > 60 ? -35 : 35)
            viewer.pinLabels(false)
            try await waitFor("labels closed") { viewer.labelsHost == nil }
        }
        viewer.showCategories(map: context)
        try await waitFor("map from disk") { page.active && page.state.route == .set(item) }
        let end = ContinuousClock.now + .seconds(6)
        while (try? await web.evaluateJavaScript("document.querySelector('.matches strong')?.textContent")) as? String != "#2" {
            guard ContinuousClock.now < end else { throw Failure.form }
            try await Task.sleep(for: .milliseconds(80))
        }
        print("Disk selection to map passed")
        host.header.onCommand?(.back)
        try await waitFor("catalog after disk") { page.active && page.state.route == .home }
        print("Disk from result grid and viewer passed")
        let homeDeadline = ContinuousClock.now + .seconds(6)
        while (try? await web.evaluateJavaScript("!!document.querySelector('.tag .add')")) as? Bool != true {
            guard ContinuousClock.now < homeDeadline else { throw Failure.form }
            try await Task.sleep(for: .milliseconds(80))
        }
        _ = try await web.evaluateJavaScript("document.querySelector('.tag .add').click()")
        try await waitFor("combine") { page.state.route == .search && host.location == LibraryPage.location }
        try await waitWeb("document.querySelectorAll('.hits button').length===3 && document.querySelector('.hits img')?.naturalWidth>0")
        for round in 0..<3 {
            for (mode, count) in [(1,1), (2,2), (0,3)] {
                let start = ThreadCPU.milliseconds()
                _ = try await web.evaluateJavaScript("document.querySelectorAll('.modes button')[\(mode)].click()")
                try await waitWeb("document.querySelectorAll('.hits button').length===\(count)")
                print("Filter mode CPU ms", round, mode, ThreadCPU.milliseconds() - start)
            }
        }
        page.state.push(.genres)
        try await waitWeb("!!document.querySelector('.catalog .sample em')")
        try await waitWeb("!!document.querySelector('.objects .sample img[data-image*=\"object%3Acat\"]')")
        _ = try await web.evaluateJavaScript("document.querySelector('.objects .sample img[data-image*=\"object%3Acat\"]').click()")
        try await waitWeb("document.querySelectorAll('.quantity button').length===3")
        _ = try await web.evaluateJavaScript("document.querySelector('.quantity button:last-child').click()")
        try await waitFor("two objects") { page.state.route == .topic("count:cat:2") }
        try await waitWeb("document.querySelector('.quantity button:last-child')?.ariaPressed==='true'")
        _ = try await web.evaluateJavaScript("document.querySelector('.profile .switch').click()")
        try await waitWeb("document.querySelectorAll('.hits button').length===1 && document.querySelectorAll('.condition').length===2")
        _ = try await web.evaluateJavaScript("const el=document.querySelector('.condition select');el.selectedIndex=0;el.dispatchEvent(new Event('change',{bubbles:true}));void 0")
        try await waitFor("any object count with genre") { page.state.filters.labels == ["object:cat", "play"] }
        try await waitWeb("document.querySelectorAll('.hits button').length===3 && document.querySelectorAll('.condition').length===2")
        print("Filtered results and adding a condition passed")
        try await checkStudios(web)
        try await checkWebResults(window)
        // A collection playlist can cross folders that no viewer has listed.
        let mixed = try await Task.detached(priority: .utility) {
            var files = [URL]()
            for i in 1...3 {
                let dir = root.appendingPathComponent("Studio-\(i)", isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
                let file = dir.appendingPathComponent("example.jpg")
                try FileManager.default.copyItem(at: folder.appendingPathComponent("1.jpg"), to: file)
                if i != 3 { _ = try await store.indexLibraryFile(file, setup: DetectorSetup()) }
                files.append(file)
            }
            return files
        }.value
        page.state.openFrame?(mixed, mixed[1])
        viewer.photosVisibilityChanged(true)
        viewer.session.setActivity(active: true, visible: true, lastActive: 1)
        viewer.configureBenchStrip(mode: .over, coverage: false)
        viewer.showBenchStrip()
        try await waitFor("collection strip across folders") {
            let strip = viewer.benchStripThumbnails
            return strip.visible == mixed.count && strip.ready == strip.visible
        }
        print("Collection filmstrip", viewer.benchStripThumbnails)
        guard viewer.session.go(by: 1), viewer.session.playlist?.current == mixed[2],
              viewer.benchStripThumbnails.ready == mixed.count else { throw Failure.opening }
        print("Library bench passed")
    }
    private static func checkStudios(_ web: WKWebView) async throws {
        let ok = try await web.callAsyncJavaScript("""
            const cards=['North','South','West'].map((studio,i)=>({
                id:i+1,name:'Set '+i,year:2025-i,month:1,day:2,count:256,studio
            }))
            window.catalog({cards,labels:[]})
            const topic={name:'topic',title:'Garden',value:'garden',group:'stories',size:640,
                albums:cards.map(s=>({id:s.id,count:s.id===1?230:60,offline:false}))}
            const get=s=>document.querySelector(s)
            const studios=()=>Array.from(document.querySelectorAll('.results .origin'),n=>n.textContent)
            const change=(s,value)=>{
                const el=get(s)
                el.value=value
                el.dispatchEvent(new Event('change',{bubbles:true}))
            }
            await window.route(topic)
            get('.controls .toggle button:last-child').click()
            await Promise.resolve()
            if(studios().slice(0,3).join()!=='North,South,West'||get('.results .art').offsetWidth<600)return false
            change('.order','oldest')
            await Promise.resolve()
            if(studios()[0]!=='West')return false
            change('.studio-picker select','1')
            await Promise.resolve()
            if(!studios().every(s=>s==='South'))return false
            get('.studio-picker button:last-child').click()
            await Promise.resolve()
            change('.page-index input','2')
            await Promise.resolve()
            await window.route({name:'genres',size:640})
            await window.route(topic)
            return studios().length===12&&studios().every(s=>s==='West')&&get('.order').value==='oldest'
                &&get('.studio-picker select').value==='2'&&get('.page-index input').value==='2'
            """, arguments: [:], in: nil, contentWorld: .page)
        guard ok as? Bool == true else { print("Studio controls failed"); throw Failure.form }
        print("Mixed studios, direct page and return passed")
    }

    private final class Fixture: GalleryDriver {
        override var images: Bool { true }
        override var active: Bool { true }
        var opened: Int?
        override func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if let body = message.body as? [String:Any], body["action"] as? String == "open" { opened = body["value"] as? Int }
        }
    }

    private static func checkWebResults(_ window: NSWindow) async throws {
        let driver = Fixture()
        let web = driver.makeView()
        web.frame = NSRect(x: 0, y: 0, width: 820, height: 520)
        window.contentView?.addSubview(web)
        defer {
            driver.stop()
            web.configuration.userContentController.removeScriptMessageHandler(forName: "collection")
            web.removeFromSuperview()
        }
        let deadline = ContinuousClock.now + .seconds(8)
        while !driver.ready {
            guard ContinuousClock.now < deadline else { throw Failure.form }
            try await Task.sleep(for: .milliseconds(50))
        }
        for round in 0..<3 {
            let start = ThreadCPU.milliseconds()
            let ok = try await web.callAsyncJavaScript("""
                const row={host:'sample.test',title:'<b>Example</b>',engines:['Example'],preview:false,w:480,h:320}
                const data={query:'Test',captions:true,crop:false,size:155,warnings:[],more:false}
                window.results({...data,rows:[row],start:0})
                await Promise.resolve()
                window.results({...data,rows:[{...row,w:240}],start:1})
                await Promise.resolve()
                const cards=()=>document.querySelectorAll('.card')
                if(cards().length!==2||cards()[0].querySelector('b').textContent!==row.title)return false
                document.querySelectorAll('header button')[2].click()
                await Promise.resolve()
                if(cards().length!==1)return false
                cards()[0].click()
                document.querySelector('header button').click()
                return true
                """, arguments: [:], in: nil, contentWorld: .page)
            guard ok as? Bool == true else { throw Failure.form }
            print("Web results CPU ms", round, ThreadCPU.milliseconds() - start)
        }
        guard driver.opened == 1 else { throw Failure.opening }
    }
}
#endif
