import AppKit
import LoupeCore
import LoupeRender
import HomeScreenKit
import HomeScreenModel
import ImageIO
import os

/// An opt-in check on an active display. Never touch the user's library.
@MainActor enum NativeFolderWindowBench {
    // A benchmark can coexist with another full-screen app without taking
    // keyboard focus. Ordinary focus-sensitive window checks keep their policy.
    static var auxiliaryWindow: Bool {
        CommandLine.arguments.contains("--navigation-probe") || CommandLine.arguments.contains("--navigation-window") ||
            CommandLine.arguments.contains("--navigation-return-probe")
    }

    private final class TestCollection: HomeScreenModel.BrowserListingSource {
        func folders(in folder: URL) async throws -> [BrowserEntry] { [] }
        func list(_ location: BrowserLocation) -> AsyncThrowingStream<BrowserListing, Error> {
            let entries = (0..<12).map { i in
                BrowserEntry(url: URL(fileURLWithPath: "/fixture/\(i)"), name: "Card \(i)",
                             kind: .collection, date: Date(timeIntervalSince1970: Double(i) * 86400),
                             key: "item-\(i)", subtitle: "Album")
            }
            return AsyncThrowingStream { stream in
                stream.yield(BrowserListing(entries: entries, complete: true))
                stream.finish()
            }
        }
    }

    private enum Failure: Error { case check(Int, String) }

    private static func checkFolderCovers(_ grid: Native55, page: NativeFolderPresentation, total: Int) async throws {
        let destinations: [(String, Double)] = [("top", 0), ("middle", 0.5), ("bottom", 1),
                                                ("reverse-middle", 0.45), ("reverse-top", 0)]
        for (label, fraction) in destinations {
            let before = grid.frames
            let travel = label == "top" ? 0.0 : 0.35
            grid.seek(fraction, seconds: travel)
            let start = ContinuousClock.now
            let stop = start + .seconds(travel)
            let deadline = stop + .seconds(25)
            var firstVisibleAt: Duration?
            var lastReady = -1
            var targetFirst = -1
            var targetLast = -1
            var complete = false
            while ContinuousClock.now < deadline {
                let report = grid.report
                let first = report["first"] as? Int ?? -1
                let count = report["n"] as? Int ?? 0
                let last = first + count - 1
                let visible = grid.confirmedVisibleFolderCovers
                // The display link can still be in flight past the requested wall time.
                // Capture the range only after the renderer delivers its final offset.
                let settled = !grid.autonomousScrollForBench && (report["lag"] as? Double ?? 1) < 1
                if .now >= stop && grid.frames > before && settled && first >= 0 && count > 0 && visible.visible > 0 {
                    if fraction == 0 && first != 0 || fraction == 1 && last != total - 1 {
                        try await Task.sleep(for: .milliseconds(25))
                        continue
                    }
                    if firstVisibleAt == nil {
                        firstVisibleAt = stop.duration(to: .now)
                        targetFirst = first
                        targetLast = last
                    }
                    if visible.ready != lastReady {
                        lastReady = visible.ready
                        print("Folder covers \(label) \(visible.ready)/\(visible.visible) after stop \(stop.duration(to: .now))")
                        fflush(nil)
                    }
                    let box = CGRect(x: 0, y: 0, width: 220, height: 150)
                    let cells = (first...last).compactMap { page.cell55($0, box, showName: false, meta: false, cover: true) }
                    let resident = cells.count == count && cells.allSatisfy { $0.hasImage }
                    if visible.ready == visible.visible && resident && first == targetFirst && last == targetLast {
                        let samples = cells.map { $0.components.count }
                        print("Folder samples", samples)
                        if CommandLine.arguments.contains("Strips") && !samples.allSatisfy({ $0 > 0 }) {
                            throw Failure.check(#line, "Missing strip components")
                        }
                        print("Folder covers PASS \(label) indices \(first)...\(last) first frame \(firstVisibleAt!) all visible after stop \(stop.duration(to: .now))")
                        fflush(nil)
                        complete = true
                        break
                    }
                }
                try await Task.sleep(for: .milliseconds(25))
            }
            guard complete else {
                throw Failure.check(#line, "Folder covers stopped at \(label) target \(targetFirst)...\(targetLast): \(grid.confirmedVisibleFolderCovers), report \(grid.report)")
            }
        }
    }

    // Exercise real directory demand and Metal texture readiness independently
    // of window occlusion. This does not assert drawable presentation.
    private static func checkCoverTextures(_ page: NativeFolderPresentation, total: Int, legacy: Bool) async throws {
        let atlas = Atlas55()
        // Prevent the actual viewport from replacing the synthetic 16-card demand.
        page.benchControlsDemand = true
        page.benchEncodeCovers = legacy
        let size = CGSize(width: 744, height: 467)
        let cols = 4, visible = 16
        for (name, start, step) in [("top",0,1), ("middle",40,1), ("bottom",total-visible,1),
                                     ("reverse",36,-1), ("start",0,-1)] {
            let now = Array(start..<(start+visible))
            let warm = (0..<visible).map { step == 1 ? start + visible + $0 : start - 1 - $0 }
                .filter { $0 >= 0 && $0 < total }
            let begin = ContinuousClock.now
            // Names may arrive one run-loop turn before the listing reset.
            // Once accepted, send no more demand until all 16 textures arrive.
            while !page.demand55(now + warm, legacy ? now.count + warm.count : now.count, 165, 165, 1.5) {
                guard ContinuousClock.now < begin + .seconds(2) else { throw Failure.check(#line, "Demand rejected") }
                try await Task.sleep(for: .milliseconds(16))
            }
            var ready = 0
            while ContinuousClock.now < begin + .seconds(12) {
                var cells: [Cell55] = []
                for (n, i) in now.enumerated() {
                    let box = CGRect(x: (n % cols) * 180, y: (n / cols) * 145, width: 165, height: 110)
                    if let cell = page.cell55(i, box, showName: false, meta: false, cover: true) { cells.append(cell) }
                }
                let frame = await atlas.prepare(size: size, scale: 2, cells: cells, text: false)
                ready = frame?.readyCount ?? 0
                if ready == visible {
                    if !legacy && (CommandLine.arguments.contains("Strips") || CommandLine.arguments.contains("Sheets")) {
                        guard cells.allSatisfy({ !$0.components.isEmpty && frame?.borrow($0.key) != nil }) else { throw Failure.check(#line, "Missing composed cover") }
                    }
                    break
                }
                try await Task.sleep(for: .milliseconds(16))
            }
            print("Cover textures", name, ready, "/", visible, begin.duration(to: .now), "encoded", page.images.encoded)
            fflush(nil)
            guard ready == visible else { throw Failure.check(#line, "Stopped cover demand at " + name) }
        }
        print("Cover textures PASS")
    }

    /// Replay the same vertical drag with eight real logical tabs and a populated File View.
    /// Main-thread CPU includes the drag event, titlebar layout and the deferred refresh turn.
    private static func checkTabResize(window: NSWindow, viewer: ViewerWindowController, folder: URL) async throws {
        func require<T>(_ value: T?, line: Int = #line) throws -> T {
            guard let value else { throw Failure.check(line, "Missing tab resize probe view") }
            return value
        }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func layoutChrome() {
            window.contentView?.superview?.layoutSubtreeIfNeeded()
            window.titlebarAccessoryViewControllers.forEach { $0.view.layoutSubtreeIfNeeded() }
        }
        let sessions = try require(viewer.missionSessions)
        for _ in 0..<7 { _ = sessions.add(folder) }
        viewer.refreshMissionTabs()
        let fullscreen = ProcessInfo.processInfo.environment["LOUPE_TAB_RESIZE_FULLSCREEN"] == "1"
        let toolbar = Settings.shared.config.fullScreenToolbar.rawValue
        let tabs = Settings.shared.config.fullScreenTabs.rawValue
        defer {
            if fullscreen { Settings.shared.saveAsDefault(["fullscreen-toolbar": toolbar, "fullscreen-tabs": tabs]) }
        }
        func wait(_ label: String, until ready: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(8)
            while !ready(), .now < deadline { try await Task.sleep(for: .milliseconds(25)) }
            guard ready() else { throw Failure.check(#line, "Tab resize: " + label) }
        }
        if fullscreen || ProcessInfo.processInfo.environment["LOUPE_TAB_RESIZE_VIEWER"] == "1" {
            viewer.open(folder.appendingPathComponent("photo0.jpg"))
            try await wait("viewer ready") { !viewer.isShowingHome && viewer.session.image != nil }
        }
        if fullscreen {
            Settings.shared.saveAsDefault(["fullscreen-toolbar": "shown", "fullscreen-tabs": "shown"])
            window.level = .normal
            window.toggleFullScreen(nil)
            try await wait("fullscreen") {
                window.styleMask.contains(.fullScreen) && (window.contentView?.safeAreaInsets.top ?? 0) > 0
            }
        }
        layoutChrome()
        let strip = try require(window.titlebarAccessoryViewControllers.flatMap { descendants($0.view) }
            .compactMap { $0 as? MissionTabStrip }.first)
        let edge = try require(descendants(strip).first { $0.accessibilityLabel() == "Tab Preview Size" })
        let scroller = try require(descendants(strip).compactMap { $0 as? NSScrollView }.first)
        let caption = try require(descendants(scroller).compactMap { $0 as? NSTextField }.first)
        let card = try require(caption.superview)
        let art = try require(card.subviews.first)
        let hostWindow = try require(edge.window)
        func screenFrame(_ view: NSView) -> CGRect {
            hostWindow.convertToScreen(view.convert(view.bounds, to: nil))
        }
        let originalFrame = window.frame
        guard !edge.mouseDownCanMoveWindow else {
            throw Failure.check(#line, "AppKit can drag the window from the resize grip")
        }
        let top = screenFrame(strip).maxY
        var topError: CGFloat = 0
        var captionError: CGFloat = 0
        var artError: CGFloat = 0
        var cpu: [Double] = []
        var wall: [Double] = []
        var origins: [CGFloat] = []
        var heightChanges = 0
        var lastHeight: CGFloat = 0
        var resizeEvents = 0
        var frameCPU: [Double] = []
        var cycleCPU: [Double] = []
        let resize = strip.onHeight
        strip.onHeight = { height in
            let started = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            resize?(height)
            frameCPU.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - started) / 1e6)
        }
        defer { strip.onHeight = resize }
        let observer = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification,
                                                               object: window, queue: .main) { _ in
            MainActor.assumeIsolated { resizeEvents += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        func event(_ type: NSEvent.EventType, at point: NSPoint, clicks: Int = 1) throws -> NSEvent {
            try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: edge.window?.windowNumber ?? window.windowNumber,
                context: nil, eventNumber: 1, clickCount: clicks, pressure: 1))
        }
        for _ in 0..<4 {
            layoutChrome()
            let anchor = edge.convert(NSPoint(x: edge.bounds.midX, y: edge.bounds.midY), to: nil)
            let screen = hostWindow.convertPoint(toScreen: anchor)
            let startHeight = strip.displayedHeight
            let down = try event(.leftMouseDown, at: anchor)
            guard !MissionTitleAction.canDrag(down, in: window) else {
                throw Failure.check(#line, "Resize grip routed to window drag")
            }
            hostWindow.sendEvent(down)
            var peakHeight = startHeight
            for offset in Array(1...48) + Array((0..<48).reversed()) {
                let point = hostWindow.convertPoint(fromScreen: NSPoint(x: screen.x, y: screen.y - CGFloat(offset)))
                let started = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                let wallStart = ProcessInfo.processInfo.systemUptime
                hostWindow.sendEvent(try event(.leftMouseDragged, at: point))
                layoutChrome()
                await Task.yield()
                layoutChrome()
                cpu.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - started) / 1e6)
                wall.append((ProcessInfo.processInfo.systemUptime - wallStart) * 1000)
                guard window.frame == originalFrame else { throw Failure.check(#line, "Resize moved the window") }
                peakHeight = max(peakHeight, strip.displayedHeight)
                origins.append(scroller.contentView.bounds.origin.x)
                let stripFrame = screenFrame(strip)
                let cardFrame = screenFrame(card)
                topError = max(topError, abs(stripFrame.maxY - top))
                captionError = max(captionError, abs(screenFrame(caption).minY - stripFrame.minY - 9 - caption.frame.minY))
                artError = max(artError, abs(screenFrame(art).maxY - top + 9), abs(cardFrame.minY - stripFrame.minY - 9))
                if strip.bounds.height != lastHeight {
                    heightChanges += 1
                    lastHeight = strip.bounds.height
                }
                try await Task.sleep(for: .milliseconds(8))
                cycleCPU.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - started) / 1e6)
            }
            hostWindow.sendEvent(try event(.leftMouseUp, at: hostWindow.convertPoint(fromScreen: screen)))
            guard peakHeight > startHeight, window.frame == originalFrame else {
                throw Failure.check(#line, "Expected only the tab strip to resize")
            }
            guard strip.displayedHeight == startHeight else {
                throw Failure.check(#line, "Screen-space drag failed to return to its original height")
            }
        }
        print("TAB_ANCHORS top=\(topError) caption=\(captionError) art=\(artError)")
        let jumps = zip(origins, origins.dropFirst()).map { abs($1 - $0) }
        func summary(_ values: [Double]) -> String {
            let sorted = values.sorted()
            guard !sorted.isEmpty else { return "none" }
            return "median=\(sorted[sorted.count / 2]) p95=\(sorted[Int(Double(sorted.count - 1) * 0.95)]) max=\(sorted.last ?? 0)"
        }
        print("TAB_RESIZE actions=\(cpu.count) cpu_ms \(summary(cpu)) wall_ms \(summary(wall)) height_changes=\(heightChanges) window_resize_events=\(resizeEvents) scroll_jump_max=\(jumps.max() ?? 0) scroll_span=\(origins.min() ?? 0)...\(origins.max() ?? 0)")
        print("TAB_RESIZE_FRAMES updates=\(frameCPU.count) mount_cpu_ms \(summary(frameCPU)) cycle_cpu_ms \(summary(cycleCPU))")
        guard (jumps.max() ?? 0) <= 1 else { throw Failure.check(#line, "Horizontal tab jump during height resize") }

        // Exercise double-click in the native titlebar, including an off-centre point.
        let expanded = strip.displayedHeight
        let scroll = scroller.contentView.bounds.minX
        func toggle() throws {
            layoutChrome()
            let point = edge.convert(NSPoint(x: edge.bounds.width * 0.25, y: edge.bounds.midY), to: nil)
            edge.mouseDown(with: try event(.leftMouseDown, at: point, clicks: 2))
            layoutChrome()
        }
        try toggle()
        try await wait("compact height") { abs(strip.bounds.height - MissionTabStrip.compactHeight) < 1 }
        guard abs(scroller.contentView.bounds.minX - scroll) <= 1 else { throw Failure.check(#line, "Compact tab scroll jumped") }
        try toggle()
        try await wait("expanded height") { abs(strip.bounds.height - expanded) < 1 }
        print("Compact and expanded titlebar PASS (\(MissionTabStrip.compactHeight), \(expanded))")
        guard window.toolbarStyle == .unified, strip.bounds.width >= window.contentLayoutRect.width - 1 else {
            throw Failure.check(#line, "Expected a full-width strip below the unified toolbar")
        }
        if !viewer.isShowingHome {
            let status = try require(window.toolbar?.visibleItems?.first(where: { $0.itemIdentifier.rawValue == "viewer.status" })?.view)
            guard status.bounds.height == 36, strip.convert(strip.bounds, to: nil).maxY <= status.convert(status.bounds, to: nil).minY else {
                throw Failure.check(#line, "Viewer status and tabs overlap")
            }
        }
        if ProcessInfo.processInfo.environment["LOUPE_TAB_RESIZE_CAPTURE"] == "1" {
            if !fullscreen, ProcessInfo.processInfo.environment["LOUPE_TAB_RESIZE_WIDE"] == "1" {
                window.setContentSize(NSSize(width: 1800, height: 720))
                window.center()
                layoutChrome()
                try await Task.sleep(for: .milliseconds(250))
            }
            print("TAB_RESIZE_CAPTURE_WINDOW \(window.windowNumber)")
            fflush(nil)
            try await Task.sleep(for: .seconds(5))
        }
        if fullscreen {
            window.toggleFullScreen(nil)
            try await wait("fullscreen exit") { !window.styleMask.contains(.fullScreen) }
        }
    }

    static func run() async throws {
        func require<T>(_ value: T?, line: Int = #line) throws -> T {
            guard let value else { throw Failure.check(line, "Missing value") }
            return value
        }
        func check(_ value: Bool, _ label: String = "", line: Int = #line) throws {
            if !value { throw Failure.check(line, label) }
        }
        let tabResizeProbe = CommandLine.arguments.contains("--tab-resize-probe")
        let heightKey = "mission-tab-preview-height"
        let expandedKey = "mission-tab-last-expanded-height"
        let defaults = UserDefaults.standard
        let savedHeight = defaults.object(forKey: heightKey)
        let savedExpanded = defaults.object(forKey: expandedKey)
        if tabResizeProbe { defaults.set(118, forKey: heightKey) }
        defer {
            if tabResizeProbe {
                defaults.set(savedHeight, forKey: heightKey)
                defaults.set(savedExpanded, forKey: expandedKey)
            }
        }
        let coldBench = ProcessInfo.processInfo.environment["LOUPE_COLD_OPENING_BENCH"] == "1"
        let chapterBench = ProcessInfo.processInfo.environment["LOUPE_CHAPTER_BENCH"] == "1"
        let coverBench = ProcessInfo.processInfo.environment["LOUPE_FOLDER_COVER_BENCH"] == "1"
        let folderCount = 96
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = coverBench ? fixture.appendingPathComponent("folders", isDirectory: true)
            : chapterBench ? fixture.appendingPathComponent("A", isDirectory: true) : fixture
        let archiveFixture = ProcessInfo.processInfo.environment["LOUPE_CHAPTER_TEST_ZIP"]
        let sibling = fixture.appendingPathComponent(archiveFixture == nil ? "B" : "B.zip",
                                                     isDirectory: archiveFixture == nil)
        defer { try? FileManager.default.removeItem(at: fixture) }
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
            if coverBench {
                var fixtures = [data as Data]
                if ProcessInfo.processInfo.environment["LOUPE_GRID_SHOT"] != nil {
                    for width in [600, 1067] {
                        let output = NSMutableData()
                        guard let cropped = image.cropping(to: CGRect(x: 0, y: 0, width: width, height: 1067)),
                              let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil)
                        else { throw Failure.check(#line, "Mixed aspect fixture") }
                        CGImageDestinationAddImage(destination, cropped, nil)
                        guard CGImageDestinationFinalize(destination) else { throw Failure.check(#line, "JPEG") }
                        fixtures.append(output as Data)
                    }
                }
                for index in 0..<folderCount {
                    let child = folder.appendingPathComponent(String(format: "Folder %03d", index), isDirectory: true)
                    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
                    for photo in 0..<3 {
                        try fixtures[photo % fixtures.count].write(to: child.appendingPathComponent("photo\(photo).jpg"))
                    }
                }
            } else {
                var alternate = data
                if CommandLine.arguments.contains("--grid-transition-probe") {
                    alternate = NSMutableData()
                    context.setFillColor(red: 0.1, green: 0.8, blue: 0.5, alpha: 1)
                    context.fillEllipse(in: CGRect(x: 200, y: 100, width: 960, height: 860))
                    guard let image = context.makeImage(),
                          let output = CGImageDestinationCreateWithData(alternate, "public.jpeg" as CFString, 1, nil)
                    else { throw Failure.check(#line, "Alternate JPEG") }
                    CGImageDestinationAddImage(output, image, nil)
                    guard CGImageDestinationFinalize(output) else { throw Failure.check(#line, "Alternate JPEG") }
                }
                for index in 0..<260 {
                    let photo = index.isMultiple(of: 2) ? data : alternate
                    try (photo as Data).write(to: folder.appendingPathComponent("photo\(index).jpg"))
                }
            }
            if chapterBench, let archiveFixture {
                try FileManager.default.copyItem(at: URL(fileURLWithPath: archiveFixture), to: sibling)
            } else if chapterBench {
                try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
                for index in 0..<3 {
                    try (data as Data).write(to: sibling.appendingPathComponent("photo\(index).jpg"))
                }
            }
        }.value
        let reader = FileReader(threads: 1)
        let thumbnails: ThumbnailStore
        if chapterBench || coverBench {
            thumbnails = ThumbnailStore(directory: fixture.appendingPathComponent(".catalog"), reader: reader,
                thumbSize: 320, limitBytes: 1 << 28, locate: { url in
                    ThumbnailLocation(volume: "test", folder: url.deletingLastPathComponent().path,
                                      name: url.lastPathComponent)
                })
            if chapterBench {
                for i in 0..<3 {
                    let url = sibling.appendingPathComponent("photo\(i).jpg")
                    _ = await thumbnails.cover(url, maxPixel: 160)
                }
            }
        } else {
            thumbnails = ThumbnailStore(directory: nil, reader: reader, thumbSize: 320, limitBytes: 0)
        }
        // Match the application notification path, including images generated after demand.
        await thumbnails.setOnThumbnail { url in
            Task { @MainActor in NotificationCenter.default.post(name: .thumbnailChanged, object: url) }
        }
        let cacheReader: any FileReading = coldBench ? ColdOpeningReader(base: reader) : reader
        if CommandLine.arguments.contains("--grid-transition-probe") {
            Settings.shared.reloadInBackground()
            await Settings.shared.waitForFileWork()
        }
        let viewer = ViewerWindowController(cache: ImageCache(loader: MetalPyramidLoader(), reader: cacheReader),
            thumbnails: thumbnails, thumbnailsReady: nil, positions: FolderPositions(database: nil),
            folderSettings: FolderSettings(database: nil), recent: nil)
        let registry = WindowRegistry()
        registry.add(viewer)
        registry.onTabOverviewVisibilityChange = { $0.setTabOverviewVisible($1) }
        let window = try require(viewer.window)
        defer { registry.isQuitting = true; window.close() }
        viewer.missionSessions = MissionTabSessions(folder: folder)

        viewer.useDirectFolders = true
        if CommandLine.arguments.contains("--six-k") {
            let scale = window.backingScaleFactor
            window.setContentSize(NSSize(width: 6144 / scale, height: 3456 / scale))
        } else {
            window.setContentSize(NSSize(width: 1040, height: 720))
        }
        window.center()
        if auxiliaryWindow {
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .canJoinAllApplications]
        }
        window.level = .floating
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        if !CommandLine.arguments.contains("--navigation-probe") { NSApp.activate() }
        viewer.startBrowsing(folder)
        viewer.browserVisibilityChanged(true)
        let host = try require(viewer.directFolder)
        let page = try require(host.page)
        func wait(_ label: String, _ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(8)
            while !condition(), .now < deadline { try await Task.sleep(for: .milliseconds(25)) }
            if !condition() {
                print("Window", window.frame, window.isVisible, window.isKeyWindow, window.isMiniaturized,
                                    window.occlusionState.rawValue, window.contentLayoutRect, "Toolbar", host.header.frame,
                                    "Home", viewer.isShowingHome, viewer.zoomTransit.back, page.running)
                print("Surface", page.native55?.report as Any, page.metrics)
            }
            try check(condition(), "Timeout at \(label), count \(page.total55), frames \(page.native55?.frames ?? 0), ready \(page.native55?.ready ?? 0), visible \(window.occlusionState.contains(.visible))")
        }
        print("Starting listing"); fflush(nil)
        if host.fileToolbar != nil {
            try await wait("toolbar layout") { host.header.window === window && host.header.bounds.width > 0 }
            window.contentView?.layoutSubtreeIfNeeded()
            let toolbar = try require(window.toolbar)
            try check(!toolbar.items.contains { $0.itemIdentifier.rawValue.hasPrefix("home.") ||
                $0.itemIdentifier.rawValue == "file.navigation.history" }, "Duplicate grid controls")
            try check(window.toolbar?.isVisible == true && host.header.window === window,
                      "File navigation must be mounted in the window toolbar")
            try check(window.toolbar?.items.contains(where: { $0 is NSToolbarItemGroup }) == true,
                      "Missing standard file toolbar items")
            try check(host.header.bounds.width >= 95, "Path missing from toolbar")
            let mount = window.titlebarAccessoryViewControllers.first { $0.layoutAttribute == .bottom && !$0.isHidden }?.view ?? host.tabMount
            let tabs = mount.convert(mount.bounds, to: nil)
            let path = host.header.convert(host.header.bounds, to: nil)
            try check(tabs.maxY <= path.minY + 1, "Tabs overlap the native toolbar")
            print("System toolbar PASS", host.header.frame, tabs)
        }
        try await wait("listing") { page.total55 == (coverBench ? folderCount : 260) }
        if coverBench {
            if let mode = ProcessInfo.processInfo.environment["LOUPE_COVER_TEXTURES"], !mode.isEmpty {
                try await checkCoverTextures(page, total: folderCount, legacy: mode == "legacy")
                return
            }
            try await wait("folder presentation") { page.native55?.confirmed62 != nil }
            let grid = try require(page.native55)
            try check(page.count55 == folderCount, "Native folder-only fixture")
            if let destination = ProcessInfo.processInfo.environment["LOUPE_GRID_SHOT"] {
                try await Task.sleep(for: .milliseconds(600))
                let originalSize = window.frame.size
                window.setContentSize(NSSize(width: 1520, height: 830))
                try await Task.sleep(for: .milliseconds(400))
                let groups = host.gridTools.groups
                for control in ["file.navigation.history", "home.filter", "home.sort", "home.aspect", "home.previews", "home.details", "home.zoom"] {
                    try check(groups.contains { $0.identifier?.rawValue == control && $0.window === window && !$0.isHiddenOrHasHiddenAncestor }, "Missing shared control " + control)
                }
                let previews = try require(groups.first { $0.identifier?.rawValue == "home.previews" } as? NSGlassEffectView)
                let buttons = try require(previews.contentView?.subviews.compactMap { $0 as? NSButton })
                let selected = try require(buttons.firstIndex { $0.isBordered })
                try check(buttons.count == 4, "Missing folder modes")
                let details = host.gridTools.details
                details.delegate?.menuNeedsUpdate?(details)
                try check(details.item(withTitle: "Text Size") != nil, "Missing card details")
                for i in [0, 1, 2, 3, selected] {
                    buttons[i].performClick(nil)
                    try check(host.folderMode == [MediaPresentation.posters, .cover, .sheets, .strips][i], "Preview mode")
                }
                let initial = try require(page.gridAppearance?(host.location)).style
                let shape = try require(groups.first { $0.identifier?.rawValue == "home.aspect" } as? NSButton)
                for index in [0, 1] {
                    if page.gridAppearance?(host.location).style != (index == 0 ? .aspect : .square) {
                        try check(NSApp.sendAction(try require(shape.action), to: shape.target, from: shape), "Shape action")
                    }
                    try await Task.sleep(for: .milliseconds(950))
                    try check(page.gridAppearance?(host.location).style == (index == 0 ? .aspect : .square), "Folder shape control")
                    let capture = Process()
                    capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                    capture.arguments = ["-x", "-o", "-l", String(window.windowNumber), destination + String(index) + ".png"]
                    try capture.run()
                    try await wait("capture") { !capture.isRunning }
                }
                page.onGridChange?(.style(initial), host.location)
                window.setFrame(NSRect(origin: window.frame.origin, size: originalSize), display: true)
                try await Task.sleep(for: .milliseconds(500))
                try check(shape.window === window && !shape.isHiddenOrHasHiddenAncestor, "Shape should be directly available")
            }
            try await checkFolderCovers(grid, page: page, total: folderCount)
            return
        }
        if CommandLine.arguments.contains("--grid-scroll-probe") {
            page.onGridChange?(.style(.square), host.browserTab.collection.location)
            try await wait("square grid") { page.native55?.confirmed62 != nil && (page.native55?.ready ?? 0) > 0 }
            let grid = try require(page.native55)
            try await Task.sleep(for: .milliseconds(400))
            for destination in [1.0, 0, 1, 0] {
                let start = CACurrentMediaTime()
                let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                let gpu = grid.report["gpu"] as? Double ?? 0
                grid.seek(destination, seconds: 1)
                try await Task.sleep(for: .milliseconds(1100))
                let ms = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpu) / 1e6
                let times = grid.presentationTimes().filter { $0 >= start && $0 <= start + 1 }
                let gaps = zip(times, times.dropFirst()).map { ($1 - $0) * 1000 }.sorted()
                try check(!gaps.isEmpty, "No presented scroll frames")
                let gpuMS = (grid.report["gpu"] as? Double ?? 0) - gpu
                print("Square scroll", destination, "presented", times.count, "gap ms p50", gaps[gaps.count / 2],
                      "p95", gaps[gaps.count * 95 / 100], "max", gaps.last!, "main CPU ms", ms, "GPU ms", gpuMS,
                      "atlas bytes", grid.memory)
            }
            try await wait("idle") { grid.report["link"] as? Bool == false }
            #if DEBUG
            if CommandLine.arguments.contains("--grid-motion-stall") {
                // Count new motion samples, not delayed callbacks for pre-stall drawables.
                typealias Receipt = (sampled: Double, presented: Double, top: Double)
                let records = OSAllocatedUnfairLock(initialState: [Receipt]())
                grid.motionBenchReceipt = { sample, shown, top in
                    records.withLock { if $0.count < 512 { $0.append((sample, shown, top)) } }
                }
                defer { grid.motionBenchReceipt = nil }
                for destination in [1.0, 0] {
                    records.withLock { $0.removeAll(keepingCapacity: true) }
                    grid.seek(destination, seconds: 1)
                    try await wait("motion started") { records.withLock { $0.count >= 3 } }
                    try await Task.sleep(for: .milliseconds(120))
                    let start = CACurrentMediaTime()
                    usleep(45_000)
                    let end = CACurrentMediaTime()
                    try await wait("motion settled") {
                        !grid.autonomousScrollForBench && grid.report["link"] as? Bool == false
                    }
                    try await Task.sleep(for: .milliseconds(100))
                    let frames = records.withLock { $0.sorted { $0.presented < $1.presented } }
                    let terminal = try require(frames.last)
                    try check(abs(terminal.top - grid.topOffset) <= 1, "Final clip and motion sample differ")
                    let prior = try require(frames.last { $0.presented <= start })
                    let direction = destination == 1 ? 1.0 : -1.0
                    let moving = frames.filter {
                        $0.sampled > start && $0.sampled < end && $0.presented > start &&
                        $0.presented < end && ($0.top - prior.top) * direction > 0
                    }
                    try check(!moving.isEmpty, "No new grid position presented during main-thread stall")
                    try check(zip(frames, frames.dropFirst()).allSatisfy { ($1.top - $0.top) * direction >= -0.5 },
                              "Grid reversed during autonomous scroll")
                    let count = records.withLock { $0.count }
                    try await Task.sleep(for: .milliseconds(100))
                    try check(records.withLock { $0.count } == count, "Grid kept presenting at rest")
                    print("Grid motion PASS", destination, "during stall", moving.count, "frames", frames.count)
                }
                grid.seek(1, seconds: 1)
                try await wait("scroll before interruption") { grid.topOffset > 1 }
                grid.seek(0)
                try await wait("immediate jump settled") { grid.report["link"] as? Bool == false }
                try await Task.sleep(for: .milliseconds(100))
                try check(!grid.autonomousScrollForBench && grid.topOffset == 0,
                          "Late motion sample undid the immediate jump")
            }
            #endif
            if CommandLine.arguments.contains("--grid-hover-probe") {
                let id = try require(page.id55(0))
                let box = try require(grid.selectedRect(id))
                let point = grid.convert(CGPoint(x: box.minX + box.width * 0.8, y: box.midY), to: nil)
                let event = try require(NSEvent.mouseEvent(with: .mouseMoved, location: point,
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 0, pressure: 0))
                try await Task.sleep(for: .milliseconds(200))
                let before = grid.frames
                grid.mouseMoved(with: event)
                try check(grid.hoveredCardForBench == id, "Hover did not target the presented photo")
                // The host link can idle during the initial dwell.
                try await Task.sleep(for: .milliseconds(300))
                try await wait("hover settled") { grid.frames > before && grid.report["link"] as? Bool == false }
                let after = grid.frames
                grid.mouseMoved(with: event)
                try await Task.sleep(for: .milliseconds(100))
                try check(grid.frames == after, "Stationary hover kept drawing")
                grid.mouseExited(with: event)
                try await wait("hover returned") {
                    grid.hoveredCardForBench == nil && grid.frames > after && grid.report["link"] as? Bool == false
                }
                let returned = grid.frames
                try await Task.sleep(for: .milliseconds(100))
                try check(grid.frames == returned, "Hover exit kept drawing")
                grid.mouseMoved(with: event)
                try check(grid.hoveredCardForBench == id, "Reentry lost the photo")
                grid.seek(0.5)
                try check(grid.hoveredCardForBench == nil, "Scroll kept stale hover")
                print("Hover PASS frames", after - before, "return", returned - after, "idle and scroll cancellation")
            }
            return
        }
        if CommandLine.arguments.contains("--grid-cell-probe") {
            try await Task.sleep(for: .milliseconds(350))
            let indices = Array(0..<96)
            let box = CGRect(x: 0, y: 0, width: 144, height: 144)
            var costs = [Double]()
            for _ in 0..<800 {
                if page.id55(95) == nil { page.demand55(indices, 48, 144, 144, 1) }
                let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                for i in indices {
                    let cell = page.cell55(i, box, showName: true, meta: true, cover: true, overlayName: true)
                    try check(cell?.title.isEmpty == false && cell?.detail == "")
                }
                costs.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e6)
                await Task.yield()
            }
            costs.sort()
            print("Grid cells", indices.count, "CPU ms median", costs[400], "p95", costs[760])
            // A wide viewport can include identities beyond the JPEG slot limit.
            page.demand55(Array(0..<260), 48, 144, 144, 1)
            page.anchor55(250, 400, -5)
            try check(host.browserTab.anchor?.index == 250 && host.browserTab.scrollOffset == 400)
            page.anchor55(251, .infinity, 0)
            try check(host.browserTab.anchor?.index == 250)
            return
        }
        try await wait("Metal") { page.native55?.confirmed62 != nil && (page.native55?.ready ?? 0) > 0 }
        let grid = try require(page.native55)
        if CommandLine.arguments.contains("--navigation-return-probe") {
            try await navigationReturnProbe(viewer, grid: grid, host: host, folder: folder)
            return
        }
        if CommandLine.arguments.contains("--navigation-probe") {
            try await navigationProbe(viewer, grid: grid, host: host)
            return
        }
        if CommandLine.arguments.contains("--tab-resize-probe") {
            try await checkTabResize(window: window, viewer: viewer, folder: folder)
            return
        }
        if CommandLine.arguments.contains("--native-toolbar-check") {
            let installed = window.toolbar
            viewer.hideHome()
            try check(window.toolbar === installed && window.toolbar?.items.contains(where: { $0.view === host.header }) == false,
                      "Viewer should retain the window toolbar without file commands")
            viewer.showHome(tab: .folders)
            try check(window.toolbar === installed, "Window toolbar was replaced")
            if host.fileToolbar != nil {
                try await wait("restored file toolbar") {
                    window.toolbar?.isVisible == true && host.header.window === window && !host.header.isHiddenOrHasHiddenAncestor
                }
                let original = window.frame
                let width = host.header.bounds.width
                window.setFrame(NSRect(x: original.minX, y: original.minY, width: original.width + 260,
                                       height: original.height), display: true)
                try await wait("path grew with window") { host.header.bounds.width > width + 200 }
                window.setFrame(original, display: true)
                try await wait("path restored") { abs(host.header.bounds.width - width) < 2 }
                print("Variable path and toolbar return PASS")
            }
            if ProcessInfo.processInfo.environment["LOUPE_CHECK_LOGICAL_FULLSCREEN"] == "1" {
                let sessions = try require(viewer.missionSessions)
                let original = sessions.selected
                _ = viewer.missionAdd(folder)
                viewer.missionSelect(original)
                try await wait("logical tab restored") { page.total55 == 260 && grid.confirmed62 != nil && grid.ready > 0 }
                grid.testPick()
                try await wait("logical viewer") { !viewer.isShowingHome && viewer.session.image != nil }
                let previousToolbar = Settings.shared.config.fullScreenToolbar.rawValue
                let previousTabs = Settings.shared.config.fullScreenTabs.rawValue
                Settings.shared.saveAsDefault(["fullscreen-toolbar": "shown", "fullscreen-tabs": "shown"])
                defer { Settings.shared.saveAsDefault(["fullscreen-toolbar": previousToolbar, "fullscreen-tabs": previousTabs]) }
                window.level = .normal
                window.toggleFullScreen(nil)
                try await wait("logical viewer fullscreen") {
                    window.styleMask.contains(.fullScreen) && (window.contentView?.safeAreaInsets.top ?? 0) > 0
                }
                try await wait("logical fullscreen tab placement") {
                    guard let tabs = window.titlebarAccessoryViewControllers.first(where: { $0.layoutAttribute == .bottom })?.view,
                          let status = window.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == "viewer.status" })?.view,
                          tabs.window === status.window, tabs.window != nil else { return false }
                    return tabs.bounds.height == MissionTabStrip.height
                        && tabs.convert(tabs.bounds, to: nil).maxY <= status.convert(status.bounds, to: nil).minY + 1
                }
                Settings.shared.saveAsDefault(["fullscreen-tabs": "auto"])
                try await wait("logical viewer auto-hides") { window.contentView?.safeAreaInsets.top == 0 }
                Settings.shared.saveAsDefault(["fullscreen-tabs": "shown"])
                try await wait("logical viewer pins again") { (window.contentView?.safeAreaInsets.top ?? 0) > 0 }
                viewer.browseFolder(nil)
                try await wait("logical fullscreen File View") {
                    guard viewer.isShowingHome, let tabs = window.titlebarAccessoryViewControllers.first(where: { $0.layoutAttribute == .bottom })?.view,
                          tabs.window === host.header.window, tabs.window != nil else { return false }
                    return tabs.bounds.height == MissionTabStrip.height
                        && tabs.convert(tabs.bounds, to: nil).maxY <= host.header.convert(host.header.bounds, to: nil).minY + 1
                }
                window.toggleFullScreen(nil)
                try await wait("logical fullscreen exit") { !window.styleMask.contains(.fullScreen) }
                print("Logical fullscreen viewer and File View toolbar order and reveal PASS")
            }
            return
        }
        try await wait("key window") { window.isKeyWindow }
        grid.focus()
        try check(page.hasGridFocus)
        if CommandLine.arguments.contains("--grid-focus-probe") {
            let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .option,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "†", charactersIgnoringModifiers: "t", isARepeat: false, keyCode: 17))
            let initial = try require(page.gridAppearance?(host.location)).style
            window.makeFirstResponder(nil)
            try check(!page.hasGridFocus, "Expected lost grid focus")
            window.sendEvent(event)
            try check(page.gridAppearance?(host.location).style != initial, "Grid shortcut lost after focus reset")
            try check(page.hasGridFocus, "Grid did not regain focus")
            window.makeFirstResponder(viewer.viewerView)
            try check(!page.hasGridFocus, "Expected viewer focus")
            try check(window.performKeyEquivalent(with: event), "Grid key equivalent lost after focus reset")
            try check(page.gridAppearance?(host.location).style == initial, "Grid key equivalent did not change style")
            try check(page.hasGridFocus, "Grid did not regain focus from viewer")
            let fullScreen = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))
            window.level = .normal
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            try await wait("window ready for F") { window.isKeyWindow }
            window.sendEvent(fullScreen)
            try await wait("F from focused grid enters fullscreen") { window.styleMask.contains(.fullScreen) }
            try await Task.sleep(for: .milliseconds(700))
            try await wait("fullscreen key window") { window.isKeyWindow }
            window.makeFirstResponder(nil)
            window.sendEvent(fullScreen)
            try await wait("F exits fullscreen") { !window.styleMask.contains(.fullScreen) }
            try await Task.sleep(for: .milliseconds(700))
            try await wait("restored key window") { window.isKeyWindow }
            let prefix = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "p", charactersIgnoringModifiers: "p", isARepeat: false, keyCode: 35))
            window.sendEvent(prefix)
            window.sendEvent(fullScreen)
            try await Task.sleep(for: .milliseconds(500))
            try check(!window.styleMask.contains(.fullScreen), "F interrupted an active name search")
            let panel = try require(host.gridMount.panel)
            page.focusSearch(false)
            try check(panel.hasSearchFocus, "Expected search focus")
            try check(!page.routeNavigation(event), "Grid intercepted search input")
            try check(panel.hasSearchFocus, "Grid stole search focus")
            window.sendEvent(fullScreen)
            try check(panel.hasSearchFocus && !window.styleMask.contains(.fullScreen), "F escaped the search field")
            print("Native grid focus PASS")
            return
        }
        if CommandLine.arguments.contains("--grid-transition-probe") {
            try await checkGridTransitions(viewer, grid: grid)
            return
        }
        let panel = try require(host.gridMount.panel)
        if CommandLine.arguments.contains("--native-document-lifetime") {
            let sessions = try require(viewer.missionSessions)
            let original = sessions.selected
            _ = viewer.missionAdd(folder, start: true)
            try await wait("native Start mounted") { host.gridMount.startPage?.window === window }
            try await checkStart(viewer, registry: registry, folder: folder)
            viewer.missionSelect(original)
            try await wait("native folder resumed") { page.native55?.confirmed62 != nil && page.total55 == 260 }
            print("Native Folder and Start PASS")
            let places: [BrowserLocation] = [.places, .source(HomeCollections.recent),
                .source(HomeFavorites.sourceID), .source(HomeCollections.sessions)]
            for place in places {
                host.load(place)
                try await wait("native collection") {
                    host.location == place && host.gridMount.local && !host.gridMount.viewport.isHidden &&
                        host.browserTab.collection.listing != nil && (page.total55 == 0 || page.native55?.confirmed62 != nil)
                }
                try check(host.gridMount.chrome?.header.isHidden == false, "Missing native controls")
                print("Collection PASS", host.locationTitle, page.total55)
            }
            // Exercise nonempty collections without touching the user's Photos library.
            let fixture = TestCollection()
            let tab = host.browserTab
            let deliver = tab.images.deliver
            let bitmap = try require(CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            let sample = try require(bitmap.makeImage())
            tab.images.deliver = { request in
                for id in request.ids { host.target.setImage(sample, for: id) }
            }
            for place in [BrowserLocation.source(HomeCollections.recent), .source(HomeFavorites.sourceID),
                          .source(HomeCollections.sessions), .source(PhotosLocation.root)] {
                let recent = place == .source(HomeCollections.recent)
                tab.open(place, from: fixture, info: .init(groupsByDate: recent)) { [weak host] in
                    host?.sync()
                    host?.page.invalidate()
                }
                host.sync()
                try await wait("populated native collection") {
                    host.location == place && page.total55 == 12 && page.native55?.confirmed62 != nil &&
                        (page.native55?.ready ?? 0) > 0 && page.id55(0) != nil
                }
                try check(!recent || !page.dateGroups55.isEmpty, "Missing Recent date groups")
                print("Metal collection fixture PASS", host.locationTitle, page.total55)
            }
            tab.images.deliver = deliver
            host.load(.folder(folder))
            try await wait("folder after collections") { page.total55 == 260 && page.native55?.confirmed62 != nil }
            print("Native collections round trip PASS")
            return
        }
        if coldBench {
            try await checkColdOpening(viewer, grid: grid, host: host)
            return
        }
        let windowProbe = CommandLine.arguments.contains("--native-window-switch")
        let rapid = ProcessInfo.processInfo.environment["LOUPE_RAPID_PAIRS"] == "1"
        // Focus-sensitive input probes must run independently of window switching.
        let zoomProbe = ProcessInfo.processInfo.environment["LOUPE_RMB_PROBE"] == "1"
        let returns = min(40, max(0, Int(ProcessInfo.processInfo.environment["LOUPE_RETURN_COUNT"] ?? "") ?? 0))
        if !chapterBench && !rapid && !zoomProbe && returns == 0 {
            try check(panel.window === window, "Native sidebar")
            page.focusSearch(false)
            try check(panel.hasSearchFocus, "Native search")
            _ = panel.endSearch(restoreFocus: true)
            grid.focus()
            try check(grid.superview === host.gridMount.viewport)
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
            for step in 0..<(windowProbe ? 20 : 4) {
                let toFirst = step.isMultiple(of: 2)
                let outgoing = toFirst ? secondViewer : viewer
                let incoming = toFirst ? viewer : secondViewer
                let target = toFirst ? grid : otherGrid
                outgoing.browserVisibilityChanged(false)
                if !NSApp.isActive { NSApp.activate() }
                incoming.window?.makeKeyAndOrderFront(nil)
                incoming.browserVisibilityChanged(true)
                try check(target.confirmed62 != nil && !target.isHidden,
                          "Cleared incoming frame at step \(step), hidden \(target.isHidden), parked \(target.frozen63)")
                try await wait("active grid") { incoming.window?.isKeyWindow == true && !target.frozen63 }
                try await Task.sleep(for: .milliseconds(120))
            }
            secondWindow.close()
            window.makeKeyAndOrderFront(nil)
            viewer.browserVisibilityChanged(true)
            try await wait("first grid active") { window.isKeyWindow && !grid.frozen63 && grid.confirmed62 != nil }
            print("Two windows PASS")
            if windowProbe { return }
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
            host.cardSize = host.cardSize > 180 ? 120 : 250
            try await wait("scale") { grid.frames > before && grid.ready > 0 && (grid.report["lag"] as? Double ?? 1) < 1 }
            try await Task.sleep(for: .milliseconds(100))
        }
        grid.activate(0, double: false)
        try await wait("selection") { page.primary55 != nil }
        try check(page.peakWindow <= 240)
        if chapterBench {
            let originalLocation = host.location
            let center = grid.convert(CGPoint(x: grid.bounds.midX, y: grid.bounds.midY), to: nil)
            func drag(_ delta: CGFloat, at point: CGPoint? = nil) throws {
                let center = point ?? center
                for type in [NSEvent.EventType.rightMouseDown, .rightMouseDragged, .rightMouseUp] {
                    let y = center.y - (type == .rightMouseDown ? 0 : delta)
                    let event = try require(NSEvent.mouseEvent(with: type, location: CGPoint(x: center.x, y: y),
                        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                    window.sendEvent(event)
                }
            }
            let selection = try require(page.primary55)
            let id = try require(page.id55(selection))
            try await wait("confirmed inward card") {
                guard grid.valid62(id), let cell = page.cell55(selection, .zero, showName: false, meta: false, cover: false) else { return false }
                return grid.borrow(cell.key) != nil && grid.canOverview
            }
            let rect = try require(grid.selectedRect(id))
            let card = grid.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
            try drag(-110, at: card)
            try await wait("inward opens pressed photo") { !viewer.isShowingHome && viewer.zoomTransit.result == "presented" }
            try check(viewer.session.playlist?.current.path == id, "Different card opened")
            viewer.browseFolder(nil)
            try await wait("inward return") { viewer.isShowingHome && !viewer.zoomTransit.returning61 && grid.ready > 0 }
            print("Inward PASS")
            try drag(archiveFixture == nil ? 110 : 420)
            try check(grid.overview, "Right drag missed overview")
            try await wait("overview neighbors") { grid.overviewNeighborCount >= 1 }
            grid.moveOverview(500, ended: false, drag: true)
            grid.moveOverview(0, ended: true, drag: true)
            try await wait("overview neighbor selection") { grid.overviewSelection?.lastPathComponent == sibling.lastPathComponent }
            try check(host.location == originalLocation && grid.overview, "Overview selection opened a folder")
            grid.moveOverview(-500, ended: false, drag: true)
            grid.moveOverview(0, ended: true, drag: true)
            try await wait("overview current selection") { grid.overviewSelection == nil }
            try drag(-110)
            try check(!grid.overview && host.location == originalLocation, "Overview failed to restore grid")
            print("Chapter overview PASS")
            let previous = grid.frames
            grid.seek(1)
            try await wait("chapter bottom") {
                grid.frames > previous && grid.topOffset > 0 && grid.ready > 0 &&
                (grid.report["lag"] as? Double ?? 1) < 1
            }
            let offset = grid.topOffset
            let started = CACurrentMediaTime()
            let reversalFrames = grid.frames
            for _ in 0..<30 { grid.chapterInput(80, ended: false) }
            try check(!grid.previewingChapter && host.location == originalLocation, "Wheel coast opened a preview")
            try check(grid.chapterInput(90, ended: false, phased: true, fresh: true), "Chapter preview rejected")
            try await wait("chapter divider") { grid.previewingChapter }
            try check(grid.chapterSamples == 0, "Divider requested thumbnails early")
            try check(grid.gatedChapterDelta(100, entering: false) == ChapterTravel.header - 90,
                      "First burst bypassed the gate")
            _ = grid.chapterInput(4, ended: false, phased: true)
            // Continue without waiting for metadata. The lookup may still be in flight.
            try check(grid.gatedChapterDelta(36, entering: false) == 0, "Momentum crossed the gate")
            try check(grid.gatedChapterDelta(36, entering: true) == 36, "Fresh gesture stayed stuck")
            _ = grid.chapterInput(36, ended: false, phased: true)
            try await wait("chapter cache") { grid.chapterSamples == 3 }
            print("Chapter catalog PASS", grid.chapterSamples)
            try await Task.sleep(for: .milliseconds(120))
            _ = grid.chapterInput(-130, ended: false, phased: true)
            try await wait("chapter reversal") {
                host.location == originalLocation && page.total55 == 260 &&
                abs(grid.topOffset - offset) < 1 && grid.ready > 0 && grid.confirmed62 != nil
            }
            try await Task.sleep(for: .milliseconds(300))
            try check(host.location == originalLocation, "Reversal switched folder")
            print("Chapter reversal PASS", "wall ms", (CACurrentMediaTime() - started) * 1000,
                  "frames", grid.frames - reversalFrames)

            for direction in [1.0, -1.0] {
                let fromFrames = grid.frames
                let began = CACurrentMediaTime()
                _ = grid.chapterInput(30 * direction, ended: false)
                for step in 1...5 {
                    let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                    _ = grid.chapterInput(70 * direction, ended: false, phased: true, fresh: step == 1)
                    print("Chapter input", direction, "step", step, "CPU ms",
                          Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpu) / 1e6,
                          "frames", grid.frames - fromFrames)
                    try await Task.sleep(for: .milliseconds(45))
                }
                _ = grid.chapterInput(0, ended: true)
                let beforeCommit = host.location
                try await wait("stable preview") { grid.chapterReady }
                for _ in 0..<12 { grid.chapterInput(80 * direction, ended: false) }
                try await Task.sleep(for: .milliseconds(450))
                try check(host.location == beforeCommit && grid.chapterReady, "Wheel coast changed folder")
                for step in 1...Int(ceil((grid.bounds.height + 94) / 70)) {
                    if host.location != beforeCommit { break }
                    _ = grid.chapterInput(70 * direction, ended: false, phased: true, fresh: step == 1)
                    try await Task.sleep(for: .milliseconds(45))
                }
                _ = grid.chapterInput(0, ended: true, phased: true)
                let expected = direction > 0 ? 3 : 260
                try await wait("chapter destination") {
                    page.total55 == expected && grid.frames > fromFrames && grid.ready > 0 &&
                    grid.confirmed62 != nil && (grid.report["lag"] as? Double ?? 1) < 1
                }
                try check(host.location != originalLocation || direction < 0, "Forward chapter did not leave A")
                try check(direction > 0 || host.location == originalLocation, "Backward chapter did not restore A")
                if direction < 0 { try check(grid.topOffset > 0, "Previous folder opened at start") }
                print("Chapter commit PASS", direction, "count", expected,
                      "wall ms", (CACurrentMediaTime() - began) * 1000, "frames", grid.frames - fromFrames)
                if direction > 0 {
                    grid.seek(0)
                    try await wait("chapter top") { grid.topOffset < 1 && (grid.report["lag"] as? Double ?? 1) < 1 }
                }
            }
            for side: CGFloat in [0.92, 0.08] {
                try await wait("interactive folder") {
                    page.total55 == (side > 0.5 ? 260 : 3) && grid.canOverview && grid.ready > 0 &&
                    (grid.report["moving"] as? Bool) == false && (grid.report["lag"] as? Double ?? 1) < 1
                }
                try drag(110)
                try await wait("side folder") { grid.overview && grid.overviewNeighborCount > 0 }
                try await Task.sleep(for: .milliseconds(240))
                let point = grid.convert(CGPoint(x: grid.bounds.width * side, y: grid.bounds.midY), to: nil)
                try drag(-110, at: point)
                try await wait("right-up on side card") {
                    page.total55 == (side > 0.5 ? 3 : 260) &&
                    host.location == (side > 0.5 ? .folder(sibling) : originalLocation) &&
                    grid.ready > 0 && !grid.overview
                }
                print("Carousel under cursor PASS", side)
            }
            let sessions = try require(viewer.missionSessions)
            let original = sessions.selected
            let next = viewer.missionAdd(sibling)
            try await wait("second tab") { page.total55 == 3 && grid.ready > 0 }
            viewer.missionSelect(original)
            try await wait("restored first tab") { page.total55 == 260 && grid.ready > 0 }
            viewer.missionOverview()
            try await wait("overview open") { registry.tabOverview(in: window) != nil }
            try await Task.sleep(for: .milliseconds(250))
            viewer.missionOverview()
            try await wait("overview cancel") { registry.tabOverview(in: window) == nil }
            try check(sessions.selected == original, "Cancel selected another tab")
            viewer.missionOverview()
            let overview = try require(registry.tabOverview(in: window))
            try await Task.sleep(for: .milliseconds(350))
            func key(_ code: UInt16) throws {
                let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
                try check(overview.handle(event), "Unhandled overview key")
            }
            try key(124)
            if overview.focusedID != next { try key(123) }
            try check(overview.focusedID == next, "Overview focus lost")
            try key(36)
            try await wait("overview select") {
                registry.tabOverview(in: window) == nil && sessions.selected == next && page.total55 == 3 && grid.ready > 0
            }
            if CommandLine.arguments.contains("-mission-tab-preview-height") {
                window.contentView?.layoutSubtreeIfNeeded()
                let mount = window.titlebarAccessoryViewControllers.first { $0.layoutAttribute == .bottom && !$0.isHidden }?.view ?? host.tabMount
                let strip = try require(mount.subviews.compactMap { $0 as? MissionTabStrip }.first)
                try check(strip.bounds.height == 186, "Maximum strip height in grid")
                try await wait("tab viewer source") {
                    guard let id = page.id55(0) else { return false }
                    return grid.valid62(id) && grid.canOverview && grid.ready > 0
                }
                grid.testPick()
                try await wait("tab viewer") { !viewer.isShowingHome && viewer.zoomTransit.result == "presented" }
                try await wait("maximum strip in viewer") {
                    window.contentView?.layoutSubtreeIfNeeded()
                    return strip.window === window && strip.superview !== host.tabMount && strip.bounds.height == 186
                }
                viewer.browseFolder(nil)
                try await wait("maximum strip restored") {
                    viewer.isShowingHome && strip.superview === (window.titlebarAccessoryViewControllers.first { $0.layoutAttribute == .bottom && !$0.isHidden }?.view ?? host.tabMount) && strip.bounds.height == 186
                }
                print("Maximum tab height PASS grid/viewer/grid", strip.bounds.height - 18)
            }
            print("Tab overview motion PASS")
            fflush(nil)
            return
        }
        if zoomProbe {
            grid.testPick()
            try await wait("stable viewer") { !viewer.isShowingHome && viewer.session.image != nil && viewer.zoomTransit.result == "presented" }
            let photo = viewer.viewerView
            let start = photo.convert(CGPoint(x: photo.bounds.midX,y: photo.bounds.midY), to: nil)
            let original = viewer.session.transform.scale
            var costs = [Double]()
            for i in 0...41 {
                let type: NSEvent.EventType = i == 0 ? .rightMouseDown : (i == 41 ? .rightMouseUp : .rightMouseDragged)
                let event = try require(NSEvent.mouseEvent(with: type, location: CGPoint(x: start.x, y: start.y + CGFloat(min(i,40))*3),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: i, clickCount: 1, pressure: 1))
                let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                window.sendEvent(event)
                costs.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpu)/1e6)
                try await Task.sleep(for: .milliseconds(9))
            }
            print("RMB scale",original,viewer.session.transform.scale,"CPU ms median",costs.sorted()[21],"p95",costs.sorted()[39],"max",costs.max() ?? 0)
            try check(viewer.session.transform.scale > original && !viewer.isShowingHome,"RMB scale unchanged")
            print("RMB PASS")
            return
        }
        if rapid {
            let transit = viewer.zoomTransit
            for spacing in [60, 100, 140] {
                try await wait("rapid grid ready") { grid.confirmed62 != nil && grid.ready > 0 }
                try await Task.sleep(for: .milliseconds(600))
                let selection = try require(page.primary55)
                let card = try require(page.id55(selection))
                let rect = try require(grid.selectedRect(card))
                let point = grid.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
                let initialOffset = grid.topOffset
                let frames = grid.frames
                for click in 1...4 {
                    let hit = window.contentView?.hitTest(point)
                    print("Rapid hit", click, String(describing: hit.map { type(of: $0) }), point)
                    let began = CACurrentMediaTime()
                    let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                    for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                        let event = try require(NSEvent.mouseEvent(with: type, location: CGPoint(x: point.x + (click == 4 && spacing == 100 ? 5 : 0), y: point.y),
                            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                            windowNumber: window.windowNumber, context: nil, eventNumber: click,
                            clickCount: click, pressure: type == .leftMouseDown ? 1 : 0))
                        window.sendEvent(event)
                    }
                    let cost = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpu) / 1e6
                    print("Rapid pairs", spacing, "click", click, "mode", viewer.isShowingHome ? "grid" : "viewer",
                          "CPU ms", cost, "wall ms", (CACurrentMediaTime() - began) * 1000,
                          "transition", transit.result, transit.back)
                    fflush(nil)
                    if click < 4 { try await Task.sleep(for: .milliseconds(spacing)) }
                }
                try await wait("rapid return") {
                    viewer.isShowingHome && !transit.returning61 && grid.frames > frames &&
                    page.native55 === grid && grid.confirmed62 != nil && grid.ready > 0 &&
                    page.primary55 == selection && abs(grid.topOffset - initialOffset) < 1
                }
                print("Rapid pairs PASS", spacing)
                fflush(nil)
            }
            return
        }
        for index in 1...max(returns, 3) {
            try await wait("ready for opening") { grid.confirmed62 != nil && grid.ready > 0 }
            let transit = viewer.zoomTransit
            let start = CACurrentMediaTime()
            grid.testPick()
            try await wait("viewer") { !viewer.isShowingHome && transit.result != "awaiting" }
            try await Task.sleep(for: .milliseconds(180))
            print("Flight", index, transit.result, transit.geometry, transit.frames58, transit.first58, transit.receiptMS)
            try check(transit.result == "presented" && transit.frames58 > 1, "Missing animated opening")
            let frames = grid.frames
            viewer.browseFolder(nil)
            try await wait("return") { viewer.isShowingHome && !transit.returning61 && grid.frames > frames }
            try check(viewer.filmstripHidden, "Viewer filmstrip over grid")
            try check(transit.back == "metal", "Missing Metal return")
            print("Return", index, transit.back, "round trip ms", Int((CACurrentMediaTime()-start)*1000))
            try await Task.sleep(for: .milliseconds(160))
        }
        if returns > 0 {
            try await Task.sleep(for: .milliseconds(220))
            print("Return series PASS", returns)
            return
        }
        try await checkZoom(viewer, folder: folder)
        let sessions = try require(viewer.missionSessions)
        let first = sessions.selected
        grid.seek(0.65)
        try await wait("anchor") { (host.browserAnchor?.index ?? 0) > 50 && (grid.report["lag"] as? Double ?? 1) < 1 }
        let anchor = try require(host.browserAnchor)
        let selected = host.browserSelection
        let second = viewer.missionAdd(folder, start: true)
        try await wait("start page") { page.showsStart && !host.gridMount.local }
        try check(sessions.selected == second && page.native55 == nil)
        try await checkStart(viewer, registry: registry, folder: folder)
        viewer.missionSelect(first)
        try await wait("restored tab") {
            host.gridMount.local && page.native55?.confirmed62 != nil && page.native55?.ready ?? 0 > 0
        }
        try await wait("restored anchor") { host.browserAnchor?.id == anchor.id && host.browserSelection == selected }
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
                liveGrid.ready > 0 && host.browserAnchor != nil && liveGrid.confirmed62 != nil
            }
            print("Folder switch CPU ms", i, cost)
            try await Task.sleep(for: .milliseconds(120))
        }
        try await checkPDF(viewer, folder: folder)
        viewer.showHome(tab: .folders)
        print("Native folder return PASS")
        host.load(.places)
        try await wait("native Places") { host.gridMount.local && host.location == .places && host.browserTab.collection.listing != nil }
        try check(host.gridMount.chrome?.header.isHidden == false, "Missing native controls")
        host.load(MissionStartPage.location)
        try await wait("native after Places") { page.showsStart && host.gridMount.startPage?.isHidden == false }
        print("Native collection round trip PASS")
        print("Native grid PASS", "peak", page.peakWindow, "frames", grid.frames)
    }
}
