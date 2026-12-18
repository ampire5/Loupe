import AppKit
import LoupeCore
import LoupeRender
import WebKit
import ImageIO

/// An opt-in check on an active display. Never touch the user's library.
@MainActor enum NativeFolderWindowBench {
    private enum Failure: Error { case check(Int, String) }

    static func run() async throws {
        func require<T>(_ value: T?, line: Int = #line) throws -> T {
            guard let value else { throw Failure.check(line, "Missing value") }
            return value
        }
        func check(_ value: Bool, _ label: String = "", line: Int = #line) throws {
            if !value { throw Failure.check(line, label) }
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await Task.detached {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let data = NSMutableData()
            guard let context = CGContext(data: nil, width: 1600, height: 1067, bitsPerComponent: 8,
                    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
                  let output = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)
            else { throw Failure.check(#line, "JPEG context") }
            for row in 0..<32 {
                context.setFillColor(red: CGFloat(row)/32, green: 0.25, blue: 0.6, alpha: 1)
                context.fill(CGRect(x: 0, y: row*34, width: 1600, height: 34))
            }
            guard let image = context.makeImage() else { throw Failure.check(#line, "Fixture") }
            CGImageDestinationAddImage(output, image, nil)
            guard CGImageDestinationFinalize(output) else { throw Failure.check(#line, "JPEG") }
            for index in 0..<260 { try (data as Data).write(to: folder.appendingPathComponent("photo\(index).jpg")) }
        }.value
        let reader = FileReader(threads: 1)
        let thumbnails = ThumbnailStore(directory: nil, reader: reader, thumbSize: 320, limitBytes: 0)
        // Match the application notification path, including images generated after demand.
        await thumbnails.setOnThumbnail { url in
            Task { @MainActor in NotificationCenter.default.post(name: .thumbnailChanged, object: url) }
        }
        let viewer = ViewerWindowController(cache: ImageCache(loader: MetalPyramidLoader(), reader: reader),
            thumbnails: thumbnails, thumbnailsReady: nil, positions: FolderPositions(database: nil),
            folderSettings: FolderSettings(database: nil), recent: nil)
        let registry = WindowRegistry()
        registry.add(viewer)
        registry.onTabOverviewVisibilityChange = { $0.setTabOverviewVisible($1) }
        let window = try require(viewer.window)
        defer { registry.isQuitting = true; window.close() }
        viewer.missionSessions = MissionTabSessions(folder: folder)
        viewer.webFilePilotEnabled = true
        viewer.useDirectFolders = true
        window.setContentSize(NSSize(width: 1040, height: 720))
        window.center()
        window.level = .floating
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        NSApp.activate()
        viewer.startBrowsing(folder)
        viewer.browserVisibilityChanged(true)
        let host = try require(viewer.directFolder)
        let page = try require(host.page)
        func wait(_ label: String, _ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(8)
            while !condition(), .now < deadline { try await Task.sleep(for: .milliseconds(25)) }
            if !condition() { print("Surface", page.native55?.report as Any, page.metrics) }
            try check(condition(), "Timeout at \(label), count \(page.total55), frames \(page.native55?.frames ?? 0), ready \(page.native55?.ready ?? 0), visible \(window.occlusionState.contains(.visible))")
        }
        print("Starting listing"); fflush(nil)
        try await wait("listing") { page.total55 == 260 }
        try await wait("Metal") { page.native55?.confirmed62 != nil && (page.native55?.ready ?? 0) > 0 }
        let grid = try require(page.native55)
        try check(!page.requestedDocument, "Unexpected web document load")
        try await wait("key window") { window.isKeyWindow }
        grid.focus()
        try check(page.hasGridFocus)
        let panel = try require(host.gridMount.panel)
        try check(panel.window === window && page.web.isHidden, "Native sidebar")
        page.focusSearch(false)
        try check(panel.hasSearchFocus, "Native search")
        _ = panel.endSearch(restoreFocus: true)
        grid.focus()
        try check(grid.superview === host.gridMount.viewport && page.web.layer?.mask == nil)
        let sidebarWasVisible = page.sidebarVisible
        let originalWidth = grid.bounds.width
        page.toggleSide()
        try await wait("sidebar toggle") { abs(grid.bounds.width - originalWidth) > 100 }
        page.toggleSide()
        try await wait("sidebar return") { grid.bounds.width == originalWidth && page.sidebarVisible == sidebarWasVisible }
        for _ in 0..<3 {
            let before = grid.frames
            viewer.browserVisibilityChanged(false)
            try check(grid.frozen63 && grid.confirmed62 != nil && !grid.isHidden, "Lost parked surface")
            viewer.browserVisibilityChanged(true)
            try await wait("window activation") { grid.frames > before && grid.confirmed62 != nil && !grid.frozen63 }
        }
        print("Window activation PASS")
        let secondViewer = ViewerWindowController(cache: ImageCache(loader: MetalPyramidLoader(), reader: reader),
            thumbnails: thumbnails, thumbnailsReady: nil, positions: FolderPositions(database: nil),
            folderSettings: FolderSettings(database: nil), recent: nil)
        registry.add(secondViewer)
        let secondWindow = try require(secondViewer.window)
        secondViewer.missionSessions = MissionTabSessions(folder: folder)
        secondViewer.webFilePilotEnabled = true
        secondViewer.useDirectFolders = true
        secondWindow.level = .floating
        secondWindow.setFrame(window.frame.offsetBy(dx: 45, dy: -25), display: true)
        secondWindow.makeKeyAndOrderFront(nil)
        secondViewer.startBrowsing(folder)
        secondViewer.browserVisibilityChanged(true)
        try await wait("second grid") {
            secondViewer.directFolder?.page.native55?.confirmed62 != nil &&
            (secondViewer.directFolder?.page.native55?.ready ?? 0) > 0
        }
        let otherGrid = try require(secondViewer.directFolder?.page.native55)
        for step in 0..<4 {
            let toFirst = step.isMultiple(of: 2)
            let outgoing = toFirst ? secondViewer : viewer
            let incoming = toFirst ? viewer : secondViewer
            let target = toFirst ? grid : otherGrid
            outgoing.browserVisibilityChanged(false)
            incoming.window?.makeKeyAndOrderFront(nil)
            incoming.browserVisibilityChanged(true)
            try check(target.confirmed62 != nil && !target.isHidden, "Cleared incoming frame")
            try await wait("active grid") { incoming.window?.isKeyWindow == true && !target.frozen63 }
            try await Task.sleep(for: .milliseconds(120))
        }
        secondWindow.close()
        window.makeKeyAndOrderFront(nil)
        viewer.browserVisibilityChanged(true)
        try await wait("first grid active") { window.isKeyWindow && !grid.frozen63 && grid.confirmed62 != nil }
        print("Two windows PASS")
        let beforeResize = grid.bounds.width
        window.setContentSize(NSSize(width: 1140, height: 720))
        try await wait("native resize") { grid.bounds.width > beforeResize + 70 }
        try check(host.gridMount.chrome?.header.window === window && host.gridMount.chrome?.footer.window === window)
        for fraction in [0.8, 0.2, 0.95, 0.0] {
            let previous = grid.frames
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            grid.seek(fraction)
            print("Native seek CPU µs", Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1000)
            fflush(nil)
            try await wait("scroll") { grid.frames > previous && grid.ready > 0 && (grid.report["lag"] as? Double ?? 1) < 1 }
        }
        let before = grid.frames
        host.webSize = host.webSize > 180 ? 120 : 250
        try await wait("scale") { grid.frames > before && grid.ready > 0 && (grid.report["lag"] as? Double ?? 1) < 1 }
        try await Task.sleep(for: .milliseconds(100))
        grid.activate(0, double: false)
        try await wait("selection") { page.primary55 != nil }
        try check(page.peakWindow <= 240)
        try check(!page.requestedDocument && page.webFolderRanges == 0, "Unexpected web demand")
        for index in 1...3 {
            try await wait("ready for opening") { grid.confirmed62 != nil && grid.ready > 0 }
            let transit = viewer.zoomTransit
            let start = CACurrentMediaTime()
            grid.testPick()
            try await wait("viewer") { !viewer.isShowingHome && transit.result != "awaiting" }
            try await Task.sleep(for: .milliseconds(180))
            print("Flight", index, transit.result, transit.geometry, transit.frames58, transit.first58, transit.receiptMS)
            try check(viewer.commandPanel == nil, "Unexpected web toolbar")
            try check(transit.result == "presented" && transit.frames58 > 1, "Missing animated opening")
            let frames = grid.frames
            viewer.browseFolder(nil)
            try await wait("return") { viewer.isShowingHome && !transit.returning61 && grid.frames > frames }
            try check(viewer.filmstripHidden, "Viewer filmstrip over grid")
            try check(transit.back == "metal", "Missing Metal return")
            print("Return", index, transit.back, "round trip ms", Int((CACurrentMediaTime()-start)*1000))
            try await Task.sleep(for: .milliseconds(160))
        }
        try await checkZoom(viewer, folder: folder)
        let sessions = try require(viewer.missionSessions)
        let first = sessions.selected
        grid.seek(0.65)
        try await wait("anchor") { (host.webAnchor?.index ?? 0) > 50 && (grid.report["lag"] as? Double ?? 1) < 1 }
        let anchor = try require(host.webAnchor)
        let selected = host.webSelection
        let second = viewer.missionAdd(folder, start: true)
        try await wait("start page") { page.showsStart && !host.gridMount.local }
        try check(sessions.selected == second && page.native55 == nil)
        try await checkStart(viewer, registry: registry, folder: folder)
        try check(!page.requestedDocument, "Start required WebKit")
        viewer.missionSelect(first)
        try await wait("restored tab") {
            host.gridMount.local && page.native55?.confirmed62 != nil && page.native55?.ready ?? 0 > 0
        }
        try await wait("restored anchor") { host.webAnchor?.id == anchor.id && host.webSelection == selected }
        print("Tab restore PASS", anchor.index, page.native55?.topOffset ?? -1)
        try check(host.gridMount.panel === panel, "Sidebar rebuilt")
        let other = folder.deletingLastPathComponent().appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: other) }
        try await Task.detached(priority: .utility) {
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
            for i in 0..<16 {
                let name = "photo\(i).jpg"
                try FileManager.default.copyItem(at: folder.appendingPathComponent(name), to: other.appendingPathComponent(name))
            }
        }.value
        let liveGrid = try require(page.native55)
        let controls = try require(host.gridMount.chrome)
        var otherID: Int?
        for i in 0..<6 {
            let frames = liveGrid.frames
            let started = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            if let otherID { viewer.missionSelect(i.isMultiple(of: 2) ? otherID : first) }
            else { otherID = viewer.missionAdd(other) }
            window.contentView?.layoutSubtreeIfNeeded()
            let cost = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - started) / 1e6
            try check(host.gridMount.panel === panel && host.gridMount.chrome === controls
                      && !controls.header.isHiddenOrHasHiddenAncestor && !liveGrid.isHiddenOrHasHiddenAncestor
                      && liveGrid.confirmed62 != nil, "Lost panel or drawable during tab switch")
            try await wait("destination frame") {
                page.total55 == (i.isMultiple(of: 2) ? 16 : 260) && liveGrid.frames > frames &&
                liveGrid.ready > 0 && host.webAnchor != nil && liveGrid.confirmed62 != nil
            }
            print("Folder switch CPU ms", i, cost)
            try await Task.sleep(for: .milliseconds(120))
        }
        try await checkPDF(viewer, folder: folder)
        try check(!page.requestedDocument, "Folder or Start loaded the collection document")
        viewer.showHome(tab: .folders)
        host.load(.places)
        try await wait("collection document") { page.requestedDocument && page.ready && !page.web.isHidden }
        let sidebarHidden = try await page.web.evaluateJavaScript("['#sidebar', '#fileView > header'].every(s => getComputedStyle(document.querySelector(s)).display === 'none')") as? Bool
        try check(sidebarHidden == true && host.gridMount.chrome?.header.isHidden == false, "Missing or duplicate collection controls")
        host.load(MissionStartPage.location)
        try await wait("native after web") { page.showsStart && page.web.isHidden && host.gridMount.startPage?.isHidden == false }
        print("Web collection round trip PASS")
        print("Native grid PASS", "peak", page.peakWindow, "frames", grid.frames, "web loaded", page.requestedDocument, "web ranges", page.webFolderRanges)
    }
}
