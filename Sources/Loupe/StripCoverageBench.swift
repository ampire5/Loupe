#if DEBUG
import AppKit
import HomeScreenModel
import LoupeCore
import LoupeRender

/// Real window and strip, with a large ordered source containing two local fixture photos.
@MainActor enum StripCoverageBench {
    static func run(first: URL, last: URL) async -> Never {
        do {
            try await checks(first: first, last: last)
            print("strip coverage bench passed")
            exit(0)
        } catch {
            fputs("strip coverage bench failed: \(error)\n", stderr)
            exit(1)
        }
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(description: message) }
    }

    private static func checks(first: URL, last: URL) async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let defaults = UserDefaults.standard
        let savedStripPreferences = [StripController.pinnedKey, StripController.barHiddenKey].map {
            ($0, defaults.object(forKey: $0))
        }
        defer {
            for (key, value) in savedStripPreferences {
                if let value { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
        }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let exercisesUnseen = CommandLine.arguments.contains("--unseen-only")
        let (positions, recent) = try await Task.detached(priority: .utility) {
            let database = try StateDatabase(directory: scratch)
            return (FolderPositions(database: database), exercisesUnseen ? RecentStore(database: database) : nil)
        }.value
        defer { try? FileManager.default.removeItem(at: scratch) }

        let reader = FileReader(threads: 1)
        let cache = ImageCache(loader: MetalPyramidLoader(), reader: reader)
        let thumbs = ThumbnailStore(directory: nil, reader: reader, thumbSize: 320, limitBytes: 0)
        let controller = ViewerWindowController(cache: cache, thumbnails: thumbs, thumbnailsReady: nil,
            positions: positions, folderSettings: FolderSettings(database: nil), recent: recent)
        let session = controller.session
        let registry = WindowRegistry()
        registry.onTabOverviewVisibilityChange = { $0.setTabOverviewVisible($1) }
        registry.tabOverviewSources = { $0.tabOverviewSources(rank: $1) }
        registry.add(controller)
        guard let window = controller.window else { throw Failure(description: "missing viewer window") }
        defer { window.close() }
        window.setContentSize(NSSize(width: 1050, height: 720))
        window.level = .floating
        window.collectionBehavior.insert(.canJoinAllSpaces)
        window.center()
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        window.contentView?.layoutSubtreeIfNeeded()
        session.setActivity(active: true, visible: true, lastActive: 1)
        controller.configureBenchStrip(mode: .over, coverage: true)
        controller.showBenchStrip()
        try check(controller.benchStripCoverage == nil, "empty list shows coverage")

        if exercisesUnseen {
            registry.positions = positions
            try await checkUnseen(first: first, last: last, directory: scratch.appendingPathComponent("unseen", isDirectory: true),
                                  controller: controller, positions: positions, thumbnails: thumbs)
            return
        }

        let denied = scratch.appendingPathComponent("unlistable", isDirectory: true)
        let readable = denied.appendingPathComponent("photo.png").standardizedFileURL
        try await Task.detached(priority: .utility) {
            let files = FileManager.default
            try files.createDirectory(at: denied, withIntermediateDirectories: false)
            try files.copyItem(at: first, to: readable)
            try files.setAttributes([.posixPermissions: 0o300], ofItemAtPath: denied.path)
        }.value
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: denied.path) }
        session.open(readable)
        try await wait("photo in an unlistable folder and finished listing") {
            session.entry?.url == readable && session.image != nil && session.folderCounted
        }
        try check(!session.coverageOrderIsKnown && controller.benchStripCoverage == nil,
                  "failed folder listing yielded complete single-file coverage")
        controller.hideBenchStrip()

        func ensureVisible() async throws {
            if !window.occlusionState.contains(.visible) {
                app.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
            }
            try await wait("strip fixture window is visible") { window.occlusionState.contains(.visible) }
        }

        print("files\tround\taction\tmain-thread-ms\tready-wall-ms\tbins")
        for count in [1, 100, 12_000, 100_000] {
            let files = await Task.detached(priority: .utility) {
                guard count > 1 else { return [first] }
                let placeholders = scratch.appendingPathComponent("source")
                return [first] + (1..<(count - 1)).map {
                    placeholders.appendingPathComponent("\($0).png")
                } + [last]
            }.value
            try await ensureVisible()
            session.openSource(files, current: first)
            try await ensureVisible()
            try await wait("first photo was presented") {
                await positions.fileViews.lastViewed([first])[first] != nil &&
                    session.entry?.url == first && session.image != nil
            }

            for round in 1...5 {
                try await ensureVisible()
                let mode: StripWindowMode = round < 4 ? .over : .beside
                controller.configureBenchStrip(mode: mode, coverage: true)
                controller.hideBenchStrip()
                try await wait("hidden strip retained visible coverage") { controller.benchStripCoverage == nil }
                let wallStart = ContinuousClock.now
                let cpuStart = cpuTime()
                controller.showBenchStrip()
                window.contentView?.layoutSubtreeIfNeeded()
                let cpu = cpuTime() - cpuStart
                try check(cpu < 0.1, "strip reveal exceeded the main-thread budget")
                do {
                    try await wait("coverage ready at \(count) files") {
                        guard let map = controller.benchStripCoverage else { return false }
                        return map.complete && map.seen >= 1 && map.bins > 0 && map.current == 0
                    }
                } catch {
                    print("coverage diagnostic", String(describing: controller.benchStripCoverage),
                          "playlist", session.playlist?.files.count ?? 0, "position", session.playlist?.index ?? -1,
                          "known order", session.coverageOrderIsKnown, "occlusion", window.occlusionState.rawValue)
                    throw error
                }
                let elapsed = wallStart.duration(to: .now).components
                let wallMS = Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
                let action = round == 1 ? "show-first" : "show-return"
                print("\(count)\t\(round)\t\(action)\t\(cpu * 1_000)\t\(wallMS)\t\(controller.benchStripCoverage?.bins ?? 0)")
            }

            if count > 1 {
                let before = await positions.fileViews.lastViewed([last])[last]
                try check(controller.scrubBenchStripCoverage(fractions: [0.25, 0.75, 1], commit: false),
                          "coverage refused scrub")
                try check(session.playlist?.current == first, "cancelled scrub moved the playlist")
                try check(await positions.fileViews.lastViewed([last])[last] == before, "cancelled scrub wrote a visit")
                if count == 100 {
                    try await verifyEscapeCancelsDrag(in: window, controller: controller, current: first)
                    try await verifyOverviewCancelsDrag(in: window, registry: registry,
                                                        controller: controller, current: first)
                    try dragToEnd(in: window)
                } else {
                    try check(controller.scrubBenchStripCoverage(fractions: [0.25, 0.75, 1], commit: true),
                              "coverage refused the final bin")
                }
                try await wait("scrub presents the last photo") {
                    guard session.playlist?.current == last,
                          let shown = await positions.fileViews.lastViewed([last])[last] else { return false }
                    return before.map { shown > $0 } ?? true
                }
                try await wait("coverage records both endpoints") {
                    controller.benchStripCoverage?.seen == 2 && controller.benchStripCoverage?.current == count - 1
                }
            }

            if count == 100_000 {
                let reverse = await Task.detached(priority: .utility) { Array(files.reversed()) }.value
                session.openSource(reverse, current: last)
                try await wait("reversed list puts its current file first") {
                    controller.benchStripCoverage?.seen == 2 && controller.benchStripCoverage?.current == 0
                }
                controller.hideBenchStrip()
                let dense = 80_000
                try await seedCoverage(files[1...dense], in: scratch)
                session.openSource(files, current: last)
                let start = ContinuousClock.now
                let cpuStart = cpuTime()
                controller.showBenchStrip()
                window.contentView?.layoutSubtreeIfNeeded()
                let cpu = cpuTime() - cpuStart
                try check(cpu < 0.1, "dense strip reveal exceeded the main-thread budget")
                try await wait("dense history is ready after reveal") {
                    controller.benchStripCoverage?.complete == true && controller.benchStripCoverage?.seen == dense + 2
                }
                print("dense coverage \(dense + 2)/\(count), \(cpu * 1_000) ms main CPU, \(start.duration(to: .now)) ready")
                session.openSource(reverse, current: last)
                await Task.yield()
                session.openSource([last], current: last)
                func matchesReplacement() -> Bool {
                    guard let map = controller.benchStripCoverage else { return false }
                    return map.bins == 1 && map.seen == 1 && map.complete && map.current == 0
                }
                try await wait("replaced list rejects previous coverage", ready: matchesReplacement)
                try await Task.sleep(for: .milliseconds(100))
                try check(matchesReplacement(), "late history replaced the active list")
            }
        }

        for mode in [StripWindowMode.over, .beside] {
            controller.configureBenchStrip(mode: mode, coverage: true)
            controller.showBenchStrip()
            try await wait("enabled coverage is visible in both strip modes") { controller.benchStripCoverage?.complete == true }
            controller.configureBenchStrip(mode: mode, coverage: false)
            try check(controller.benchStripCoverage == nil, "coverage remains visible after disabling")
            try check(!controller.scrubBenchStripCoverage(fractions: [0], commit: true), "disabled coverage accepted input")
        }
        try await verifyPathReuse(first: first, last: last, in: scratch,
                                  controller: controller, history: positions.fileViews)
    }

    private static func checkUnseen(first: URL, last: URL, directory: URL, controller: ViewerWindowController,
                                    positions: FolderPositions, thumbnails: ThumbnailStore) async throws {
        let session = controller.session
        let history = positions.fileViews
        let files = try await Task.detached(priority: .utility) {
            let manager = FileManager.default
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            return try (1...5).map { index in
                let url = directory.appendingPathComponent("photo-\(index).png").standardizedFileURL
                try manager.copyItem(at: index.isMultiple(of: 2) ? last : first, to: url)
                return url
            }
        }.value
        func presented(_ url: URL) async throws {
            try await wait("\(url.lastPathComponent) was not presented") {
                guard session.entry?.url == url, session.image != nil else { return false }
                return await history.lastViewed([url])[url] != nil
            }
        }
        func route(_ action: KeyAction, to url: URL) async throws {
            let item = NSMenuItem.viewerKey(action.rawValue, action)
            let start = ContinuousClock.now
            let cpu = cpuTime()
            controller.performPhotoNavigation(item)
            let mainMS = (cpuTime() - cpu) * 1_000
            try await presented(url)
            print("\(action.rawValue)\t\(mainMS) ms main CPU\t\(start.duration(to: .now)) to presentation")
            try check(mainMS < 50, "unseen route exceeded the action CPU budget")
        }
        controller.open(files[0])
        try await presented(files[0])
        try await wait("complete playlist for local folder") {
            session.coverageOrderIsKnown && session.playlist?.files == files
        }
        session.goLast()
        try await presented(files[4])
        guard let listed = await thumbnails.folderCard(directory, archive: false, in: nil, network: false,
                                                        maxPixel: 120, requirePhotoNames: true),
              let names = listed.photoNames else { throw Failure(description: "cover did not share its full photo listing") }
        let initial = await PhotoProgress.forFolder(directory, photoNames: names, history: history)?.current
        try check(initial?.viewed == 2 && initial?.total == 5 && initial?.done == false,
                  "first to last must leave exactly three gaps in directory coverage")
        try await wait("filmstrip did not report two confirmed presentations") {
            guard let counts = controller.benchStripCoverage else { return false }
            return counts.complete && counts.seen == 2
        }
        let extra = directory.appendingPathComponent("photo-6.png").standardizedFileURL
        do {
            let cpu = cpuTime()
            controller.showBenchFolderStrip(true)
            controller.window?.contentView?.layoutSubtreeIfNeeded()
            print("FolderStrip first show \((cpuTime() - cpu) * 1_000) ms main CPU")
            defer { controller.showBenchFolderStrip(false) }
            try await wait("FolderStrip did not show 2 of 5") { controller.benchFolderStripProgress(directory)?.viewed == 2 }
            try await route(.firstUnseen, to: files[1])
            try await wait("open FolderStrip did not update to 3 of 5") {
                controller.benchFolderStripProgress(directory)?.viewed == 3
            }
            try await Task.detached(priority: .utility) { try FileManager.default.copyItem(at: first, to: extra) }.value
            try await wait("viewer watcher did not add the sixth photo") { session.playlist?.files.contains(extra) == true }
            try await wait("live FolderStrip did not show 3 of 6 after the watcher update") {
                let progress = controller.benchFolderStripProgress(directory)
                return progress?.viewed == 3 && progress?.total == 6
            }
            try await Task.detached(priority: .utility) { try FileManager.default.removeItem(at: extra) }.value
            try await wait("viewer watcher did not remove the sixth photo") { session.playlist?.files.count == 5 }
            try await wait("live FolderStrip did not restore 3 of 5 after the watcher update") {
                let progress = controller.benchFolderStripProgress(directory)
                return progress?.viewed == 3 && progress?.total == 5
            }
        }
        try await route(.nextUnseen, to: files[2])
        session.goLast()
        try await presented(files[4])
        try await route(.previousUnseen, to: files[3])
        let complete = await PhotoProgress.forFolder(directory, photoNames: names, history: history)?.current
        try check(complete?.done == true, "all five presentations did not complete coverage")

        try await Task.detached(priority: .utility) {
            try FileManager.default.copyItem(at: first, to: extra)
            try FileManager.default.removeItem(at: files[0])
        }.value
        let changedNames = names.filter { $0 != files[0].lastPathComponent } + [extra.lastPathComponent]
        let changed = await PhotoProgress.forFolder(directory, photoNames: changedNames, history: history)?.current
        try check(changed?.viewed == 4 && changed?.total == 5 && changed?.done == false,
                  "removed and new photos did not update exact progress")

        let filteredDirectory = directory.appendingPathComponent("filtered", isDirectory: true)
        let filtered = try await Task.detached(priority: .utility) {
            let manager = FileManager.default
            try manager.createDirectory(at: filteredDirectory, withIntermediateDirectories: false)
            return try ["1-keep.png", "2-other.png", "3-keep.png"].map { name in
                let url = filteredDirectory.appendingPathComponent(name).standardizedFileURL
                try manager.copyItem(at: first, to: url)
                return url
            }
        }.value
        controller.showHome(tab: .folders)
        guard let browser = controller.browserView, let window = controller.window else {
            throw Failure(description: "missing File View or viewer window for the name filter")
        }
        let cardID = filtered[0].quicklyStandardized.path
        browser.show(.folder(filteredDirectory), selecting: cardID)
        try await wait("File View did not lay out the starting file") { browser.liveIDs.contains(cardID) }
        browser.filterText = "keep"
        try await wait("File View did not apply the name filter") {
            browser.liveIDs.contains(cardID) && !browser.liveIDs.contains(filtered[1].quicklyStandardized.path)
        }
        browser.show(.folder(filteredDirectory), selecting: cardID)
        try await wait("filtered File View did not select the starting file") {
            browser.selectedEntry?.url.quicklyStandardized.path == cardID
        }
        window.makeKeyAndOrderFront(nil)
        try check(window.makeFirstResponder(browser), "File View could not receive Return")
        func fileViewKey(_ code: UInt16, _ characters: String) throws {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                               context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                               isARepeat: false, keyCode: code) else {
                throw Failure(description: "could not construct File View key event")
            }
            window.sendEvent(event)
        }
        try fileViewKey(36, "\r")
        try await presented(filtered[0])
        try await wait("ordinary playlist for a scoped File View open") {
            session.coverageOrderIsKnown && session.playlist?.files.count == 3
        }
        try await route(.nextUnseen, to: filtered[2])
        let otherDate = await history.lastViewed([filtered[1]])[filtered[1]]
        try check(otherDate == nil, "unseen navigation outside the File View filter presented a hidden photo")

        try check(positions.visit(in: directory) != nil, "the native viewer did not record a folder visit")
        controller.showHome(tab: .folders)
        let parent = BrowserLocation.folder(directory.deletingLastPathComponent())
        controller.browserView?.show(parent, selecting: nil)
        do {
            try await wait("File View did not lay out the folder card") {
                guard let id = controller.benchFolderCardID(for: directory) else { return false }
                return controller.browserView?.liveIDs.contains(id) == true
            }
            try await wait("File View folder card did not show 4 of 5") {
                let progress = controller.benchFolderCoverage(for: directory)
                return progress?.viewed == 4 && progress?.total == 5 && progress?.done == false
            }
        } catch {
            print("File View folder coverage", String(describing: controller.benchFolderCoverage(for: directory)),
                  "card ID", String(describing: controller.benchFolderCardID(for: directory)), "fixture path", directory.path,
                  "location", String(describing: controller.browserView?.location), "filter", controller.browserView?.filterText ?? "",
                  "live IDs", controller.browserView?.liveIDs ?? [])
            throw error
        }
        let receipt = history.presentation(for: extra, client: UUID(), retry: {})
        receipt?.presented(at: Date())
        try await wait("open File View folder card did not update to 5 of 5") {
            controller.benchFolderCoverage(for: directory)?.done == true
        }
        print("confirmed progress updated in the open FolderStrip and File View folder card")
    }

    private static func seedCoverage(_ files: ArraySlice<URL>, in scratch: URL) async throws {
        try await Task.detached(priority: .utility) {
            let path = scratch.appendingPathComponent(StateDatabase.fileName).path
            let database = try SQLiteConnection(path: path, pragmas: ["busy_timeout=2000"])
            let keys = files.map { $0.standardizedFileURL.path }
            let json = String(decoding: try JSONEncoder().encode(keys), as: UTF8.self)
            try database.run("INSERT OR REPLACE INTO file_views SELECT value, ? FROM json_each(?)",
                             [.double(Date().timeIntervalSinceReferenceDate), .text(json)])
        }.value
    }

    private static func verifyPathReuse(first: URL, last: URL, in scratch: URL,
                                        controller: ViewerWindowController, history: FileViewHistory) async throws {
        let directory = scratch.appendingPathComponent("path-reuse", isDirectory: true)
        let reused = directory.appendingPathComponent("a.png")
        let current = directory.appendingPathComponent("c.png")
        let moved = directory.appendingPathComponent("moved.png")
        try await Task.detached(priority: .utility) {
            let files = FileManager.default
            try files.createDirectory(at: directory, withIntermediateDirectories: false)
            try files.copyItem(at: first, to: reused)
            try files.copyItem(at: last, to: current)
        }.value
        controller.configureBenchStrip(mode: .beside, coverage: true)
        controller.showBenchStrip()
        controller.session.openSource([reused, current], current: reused)
        try await wait("first file has coverage before the move") { controller.benchStripCoverage?.seen == 1 }
        try check(controller.session.go(by: 1), "could not advance past the file to move")
        try await wait("both files have coverage before the move") { controller.benchStripCoverage?.seen == 2 }
        controller.hideBenchStrip()
        try await Task.detached(priority: .utility) {
            let files = FileManager.default
            try files.moveItem(at: reused, to: moved)
            try files.copyItem(at: last, to: reused)
        }.value
        history.movePaths(from: reused, to: moved)
        try await wait("history followed the moved file") {
            let dates = await history.lastViewed([reused, moved])
            return dates[reused] == nil && dates[moved] != nil
        }
        controller.showBenchStrip()
        try await wait("reused path is unviewed in the same list") {
            guard let map = controller.benchStripCoverage else { return false }
            return map.complete && map.current == 1 && map.seen == 1
        }
    }

    private static func verifyEscapeCancelsDrag(in window: NSWindow, controller: ViewerWindowController,
                                                current: URL) async throws {
        let (start, end) = try dragPoints(in: window)
        window.makeKey()
        try await wait("key viewer for native Escape") { NSApp.keyWindow === window }
        try sendMouse(.leftMouseDown, at: start, in: window)
        try check(controller.isBenchStripPressed, "mouse press did not begin dragging the coverage map")
        let modifiedEscape = try escapeEvent(in: window, modifiers: .option)
        try check(controller.benchViewerReceivesKey(modifiedEscape) && controller.isBenchStripPressed,
                  "coverage consumed modified Escape")
        window.sendEvent(try escapeEvent(in: window))
        try check(!controller.isBenchStripPressed, "bare Escape did not cancel the coverage drag")
        let repeatEscape = try escapeEvent(in: window, isRepeat: true)
        try check(!controller.benchViewerReceivesKey(repeatEscape), "held Escape reached the underlying key bindings")
        window.sendEvent(try escapeEvent(in: window, type: .keyUp))
        let freshEscape = try escapeEvent(in: window)
        try check(controller.benchViewerReceivesKey(freshEscape), "Escape after key-up did not reach the viewer")
        try sendMouse(.leftMouseUp, at: end, in: window)
        try check(controller.session.playlist?.current == current, "release after Escape committed an old scrub")
    }

    private static func verifyOverviewCancelsDrag(in window: NSWindow, registry: WindowRegistry,
                                                  controller: ViewerWindowController, current: URL) async throws {
        let (start, end) = try dragPoints(in: window)
        window.makeKey()
        try await wait("key viewer for native Escape") { NSApp.keyWindow === window }
        try sendMouse(.leftMouseDown, at: start, in: window)
        try check(controller.isBenchStripPressed, "mouse press did not begin dragging the coverage map")
        guard let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                  wheel1: 0, wheel2: 160, wheel3: 0),
              let scroll = NSEvent(cgEvent: wheel) else {
            throw Failure(description: "could not create competing strip scroll")
        }
        try check(scroll.hasPreciseScrollingDeltas && controller.benchStripIgnoresScroll(scroll),
                  "filmstrip route did not ignore precise scroll during the coverage drag")
        window.sendEvent(scroll)
        try check(controller.isBenchStripPressed && controller.session.playlist?.current == current,
                  "precise scroll displaced the coverage drag")
        registry.showTabOverview(in: window)
        try check(registry.tabOverview(in: window) != nil && controller.benchStripCoverage == nil &&
                  !controller.isBenchStripPressed, "tab overview failed to cancel and cover the strip map")
        try postEscape(in: window)
        try await wait("one Escape dismisses the tab overview") { registry.tabOverview(in: window) == nil }
        try sendMouse(.leftMouseUp, at: end, in: window)
        try check(controller.session.playlist?.current == current, "release after the overview committed an old scrub")
        try await wait("coverage returns when the overview closes") { controller.benchStripCoverage?.complete == true }
    }

    private static func dragToEnd(in window: NSWindow) throws {
        let (start, end) = try dragPoints(in: window)
        try sendMouse(.leftMouseDown, at: start, in: window)
        try sendMouse(.leftMouseDragged, at: end, in: window)
        try sendMouse(.leftMouseUp, at: end, in: window)
    }

    private static func dragPoints(in window: NSWindow) throws -> (start: NSPoint, end: NSPoint) {
        func coverage(in view: NSView) -> StripCoverageView? {
            if let coverage = view as? StripCoverageView { return coverage }
            for child in view.subviews {
                if let result = coverage(in: child) { return result }
            }
            return nil
        }
        guard let content = window.contentView, let bar = coverage(in: content) else {
            throw Failure(description: "coverage view missing from the window")
        }
        // The bottom of the native window includes a resize edge. Aim at the visible upper part of the map.
        let y = bar.bounds.maxY - 0.5
        let start = bar.convert(NSPoint(x: bar.bounds.width * 0.25, y: y), to: nil)
        let end = bar.convert(NSPoint(x: bar.bounds.maxX, y: y), to: nil)
        let hitPoint = content.superview?.convert(start, from: nil) ?? start
        try check(content.hitTest(hitPoint) === bar, "coverage does not receive mouse hits")
        return (start, end)
    }

    private static func postEscape(in window: NSWindow, modifiers: NSEvent.ModifierFlags = []) throws {
        NSApp.postEvent(try escapeEvent(in: window, modifiers: modifiers), atStart: true)
    }

    private static func escapeEvent(in window: NSWindow, modifiers: NSEvent.ModifierFlags = [],
                                    type: NSEvent.EventType = .keyDown, isRepeat: Bool = false) throws -> NSEvent {
        guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                                          timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                          characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                          isARepeat: isRepeat, keyCode: 53) else {
            throw Failure(description: "could not create Escape")
        }
        return event
    }

    private static func sendMouse(_ type: NSEvent.EventType, at location: NSPoint, in window: NSWindow) throws {
        guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                            timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil,
                                            eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) else {
            throw Failure(description: "could not create coverage mouse event")
        }
        window.sendEvent(event)
    }

    private static func wait(_ reason: String, ready: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !(await ready()) {
            try check(ContinuousClock.now < deadline, reason)
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private static func cpuTime() -> Double {
        var time = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
        return Double(time.tv_sec) + Double(time.tv_nsec) / 1e9
    }
}
#endif
