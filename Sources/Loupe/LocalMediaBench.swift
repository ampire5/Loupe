import AppKit
import HomeScreenKit
import LoupeCore
import LoupeRender
import Metal

/// Opt-in AppKit replay. A new process resets Loupe's cache. A second pass reuses the same live viewer.
@MainActor enum LocalMediaBench {
    static func run(root: URL, scenario: String) async -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        Settings.shared.reload(applyingIcon: false)
        let config = Settings.shared.config
        let reader = FileReader(threads: 4)
        let cache = ImageCache(loader: MetalPyramidLoader(filter: PyramidFilterSetting(config.pyramidFilter)), reader: reader, pool: DecodePool(), limits: CacheLimits(config: config))
        if scenario == "first-pan", DebugLog.isEnabled {
            await cache.setTrace { event in
                switch event.kind {
                case .uploadStart, .uploadDone:
                    DebugLog.log("pan-trace \(event.kind.rawValue) current=\(event.url == root) level=\(event.level ?? -1)")
                default: break
                }
            }
        }
        let catalog = ProcessInfo.processInfo.environment["LOUPE_BENCH_CATALOG"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
        let thumbnails = ThumbnailStore(directory: catalog, reader: reader, thumbSize: config.thumbSize,
            limitBytes: config.thumbCacheBytes, cachedBytes: { await cache.cachedBytes($0, stamp: $1) })
        await thumbnails.setOnThumbnail { url in
            Task { @MainActor in NotificationCenter.default.post(name: .thumbnailChanged, object: url) }
        }
        let (activities, sink) = AsyncStream<CacheActivity>.makeStream(bufferingPolicy: .bufferingNewest(1))
        await cache.setOnActivity { sink.yield($0) }
        Task { for await activity in activities { await thumbnails.setViewerActivity(activity) } }
        let folderSettings = FolderSettings(database: nil)
        Settings.shared.folderSettings = folderSettings
        let controller = ViewerWindowController(cache: cache, thumbnails: thumbnails, thumbnailsReady: nil,
            positions: FolderPositions(database: nil), folderSettings: folderSettings, recent: nil)
        let session = controller.session
        guard let window = controller.window else { exit(2) }
        if ["pan-open", "first-pan"].contains(scenario), let screen = window.screen ?? NSScreen.main {
            window.setFrame(screen.visibleFrame, display: false)
        } else {
            window.setContentSize(CGSize(width: 1200, height: 800))
        }
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        session.setActivity(active: true, visible: true, lastActive: 1)
        controller.playbackVisibilityChanged(true, active: true)
        let large = root.appendingPathComponent("large", isDirectory: true)
        let a = root.appendingPathComponent("a", isDirectory: true)
        let b = root.appendingPathComponent("b", isDirectory: true)
        let clip = b.appendingPathComponent("clip.mp4")
        print("pass\tscenario\tok\twall_ms\tmain_cpu_ms\tread_bytes\twrite_bytes\tfootprint_bytes\tmetal_bytes\tprocess_peak_bytes")
        func showing(_ url: URL?) -> Bool { session.entry?.url == url && session.image != nil }
        for pass in ["first", "repeat"] {
            switch scenario {
            case "pan-open", "first-pan":
                await measure(pass, "open-photo", budget: .seconds(30), action: { controller.open(root) }) { showing(root) }
                guard showing(root) else { exit(3) }
                let zoom = ProcessInfo.processInfo.environment["LOUPE_BENCH_PAN_SCALE"]
                let mode: ZoomMode = zoom == "fit" ? .fit : .actual(zoom.flatMap(Double.init) ?? 1)
                session.transform = session.transform.withMode(mode)
                if scenario == "first-pan" {
                    let opened = await firstPan(controller.viewerView, session: session, phase: "opening", travel: 6)
                    try? await Task.sleep(for: .milliseconds(250))
                    _ = await firstPan(controller.viewerView, session: session, phase: "reverse", travel: -6)
                    session.close()
                    exit(opened ? 0 : 3)
                }
                for round in 1...5 {
                    await drag(controller.viewerView, session: session, round: round)
                }
                session.close()
                exit(0)
            case "folder":
                await measure(pass, "open-large", action: { controller.open(.folder(large)) }) {
                    showing(session.playlist?.current) && session.playlist?.current.deletingLastPathComponent() == large
                }
                await measure(pass, "change-folder", action: { controller.open(.folder(a)) }) {
                    showing(session.playlist?.current) && session.playlist?.current.deletingLastPathComponent() == a
                }
            case "sorted-open":
                folderSettings.set("browser-sort", "name-desc", for: large)
                let photo = large.appendingPathComponent("img3.jpg")
                await measure(pass, "open-sorted-photo", action: { controller.open(photo) }) { showing(photo) }
                await measure(pass, "sorted-list-and-stamps", action: {}) {
                    session.playlist?.files.first?.lastPathComponent == "img12000.jpg"
                        && session.playlist?.stamps.count == 12000
                }
                await measure(pass, "leave-sorted-folder", action: { controller.open(.folder(a)) }) {
                    showing(session.playlist?.current) && session.playlist?.current.deletingLastPathComponent() == a
                }
            case "navigate":
                await measure(pass, "open-navigation", action: { controller.open(.folder(a)) }) {
                    showing(session.playlist?.current) && session.playlist?.current.deletingLastPathComponent() == a
                }
                for delta in Array(repeating: 1, count: 14) + Array(repeating: -1, count: 14) {
                    var target: URL?
                    await measure(pass, delta > 0 ? "forward" : "reverse", budget: .milliseconds(60), action: {
                        if session.go(by: delta) { target = session.playlist?.current }
                    }) { target != nil && showing(target) }
                }
                controller.open(.folder(large))
                await measure(pass, "supersede-folder", action: { controller.open(.folder(b)) }) {
                    showing(session.playlist?.current) && session.playlist?.current.deletingLastPathComponent() == b
                }
                try? await Task.sleep(for: .milliseconds(400))
                guard session.playlist?.current.deletingLastPathComponent() == b else { exit(3) }
            case "zoom":
                let photo = a.appendingPathComponent("003.jpg")
                await measure(pass, "open-zoom", action: { controller.open(photo) }) { showing(photo) }
                for _ in 0..<12 {
                    await measure(pass, "zoom-in", action: { controller.viewerView.debugPerform(.actual200) }) {
                        session.zoomTarget == nil && session.transform.scale == 2 && session.image?.finestResidentLevel == 0
                    }
                    await measure(pass, "zoom-fit", action: { controller.viewerView.debugPerform(.fit) }) {
                        session.zoomTarget == nil && session.transform.mode == .fit
                    }
                }
            case "grid-picture", "grid-supersede":
                controller.showHome(tab: .folders)
                guard let browser = controller.browserView else { exit(4) }
                func pictures(record: (AnyObject) -> Void = { _ in }) -> (ready: Int, visible: Int) {
                    guard let document = gridScroll(in: browser)?.documentView else { return (0, 0) }
                    var ready = 0, visible = 0
                    for card in document.subviews where !card.isHidden && card.frame.intersects(document.visibleRect)
                        && NSStringFromClass(type(of: card)).hasSuffix(".PhotoCard") {
                        visible += 1
                        // PhotoCard assigns its CGImage to an aspect-fit/fill picture sublayer.
                        // Inspect the committed presentation tree, including the actual photo's visible area.
                        let shown = card.convert(document.visibleRect, from: document)
                        if card.layer?.sublayers?.contains(where: { layer in
                            guard let picture = layer.presentation(), !picture.isHidden, picture.opacity > 0,
                                  picture.frame.intersects(shown),
                                  picture.contentsGravity == .resizeAspect || picture.contentsGravity == .resizeAspectFill,
                                  let contents = picture.contents else { return false }
                            guard CFGetTypeID(contents as CFTypeRef) == CGImage.typeID else { return false }
                            record(contents as AnyObject)
                            return true
                        }) == true { ready += 1 }
                    }
                    return (ready, visible)
                }
                if scenario == "grid-supersede" {
                    // Leave as soon as the first large-folder viewport asks for its pictures.
                    await measure(pass, "file-view-start-large", action: { browser.show(.folder(large), selecting: nil) }) {
                        browser.visibleIDs.first?.hasPrefix(large.path + "/") == true
                    }
                    func atDestination() -> Bool {
                        let visible = browser.visibleIDs
                        return browser.location == .folder(a) && !visible.isEmpty
                            && visible.allSatisfy { $0.hasPrefix(a.path + "/") }
                    }
                    browser.show(.folder(b), selecting: nil)
                    await Task.yield()
                    let selected = a.appendingPathComponent("001.jpg")
                    var transitionalPictures: [ObjectIdentifier: AnyObject] = [:]
                    var foreignCards: Set<String> = []
                    let arrived = await gridTimeline(pass, prefix: "file-view-supersede", fillsViewport: false, action: {
                        browser.show(.folder(a), selecting: selected.path)
                    }, hasCard: atDestination, pictures: {
                        guard browser.location == .folder(a) else { return (0, 0) }
                        foreignCards.formUnion(browser.visibleIDs.filter { !$0.hasPrefix(a.path + "/") })
                        return pictures { transitionalPictures[ObjectIdentifier($0)] = $0 }
                    })
                    let offset = gridScroll(in: browser)?.contentView.bounds.origin
                    try? await Task.sleep(for: .milliseconds(400))
                    let pixels = Int((browser.slotWidth * window.backingScaleFactor).rounded())
                    var expected: Set<ObjectIdentifier> = []
                    for path in browser.visibleIDs {
                        if let image = await thumbnails.cell(URL(fileURLWithPath: path), maxPixel: pixels) {
                            expected.insert(ObjectIdentifier(image))
                        }
                    }
                    let counts = pictures { transitionalPictures[ObjectIdentifier($0)] = $0 }
                    let stale = Set(transitionalPictures.keys).subtracting(expected).count
                    let scrollStayed = offset == gridScroll(in: browser)?.contentView.bounds.origin
                    print("DESTINATION\tvisible_pictures=\(counts.ready)\tunexpected_images=\(stale)"
                          + "\tforeign_card_ids=\(foreignCards.count)\tscroll_stayed=\(scrollStayed)")
                    guard arrived, atDestination(), counts.ready > 0, stale == 0, foreignCards.isEmpty, scrollStayed,
                          browser.selectedEntry?.url == selected else { exit(3) }
                    session.close()
                    exit(0)
                }
                let arrived = await gridTimeline(pass, prefix: "file-view", action: {
                    browser.show(.folder(large), selecting: nil)
                }, hasCard: { browser.visibleIDs.first?.hasPrefix(large.path + "/") == true }, pictures: { pictures() })
                // One opening per fresh process. Let the normal delayed catalog commit finish for warm replays.
                try? await Task.sleep(for: .milliseconds(1500))
                session.close()
                exit(arrived ? 0 : 3)
            case "interactive":
                controller.showHome(tab: .folders)
                guard let browser = controller.browserView else { exit(4) }
                await measure(pass, "file-view-first", action: { browser.show(.folder(large), selecting: nil) }) {
                    controller.benchFileViewThumbnails.ready > 0
                }
                await measure(pass, "file-view-fill", action: {}) {
                    let counts = controller.benchFileViewThumbnails
                    return counts.visible > 0 && counts.visible == counts.ready
                }
                if let scroll = gridScroll(in: browser) {
                    let original = browser.visibleIDs
                    await measure(pass, "file-view-jump-fill", action: {
                        let clip = scroll.contentView
                        let height = scroll.documentView?.bounds.height ?? 0
                        let target = clip.bounds.minY < height / 3 ? 0.55 : 0.15
                        clip.scroll(to: CGPoint(x: 0, y: target * height))
                        scroll.reflectScrolledClipView(clip)
                    }) {
                        let counts = controller.benchFileViewThumbnails
                        return browser.visibleIDs != original && counts.visible > 0 && counts.visible == counts.ready
                    }
                }
                controller.hideHome()
                controller.showBenchStrip()
                await measure(pass, "viewer-photo", action: { controller.open(.folder(large)) }) {
                    showing(session.playlist?.current) && session.playlist?.files.count == 12000
                }
                let stripFill = Task { @MainActor in
                    await measure(pass, "strip-fill", action: {}) {
                        let counts = controller.benchStripThumbnails
                        return counts.visible > 0 && counts.visible == counts.ready
                    }
                }
                await measure(pass, "strip-first", action: {}) { controller.benchStripThumbnails.ready > 0 }
                await measure(pass, "viewer-zoom", action: { controller.viewerView.debugPerform(.actual200) }) {
                    session.zoomTarget == nil && session.transform.scale == 2 && session.image?.finestResidentLevel == 0
                }
                await pan(controller.viewerView, pass: pass)
                await stripFill.value
                for delta in [1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1, -1] {
                    var target: URL?
                    await measure(pass, "viewer-step", budget: .milliseconds(60), action: {
                        if session.go(by: delta) { target = session.playlist?.current }
                    }) { target != nil && showing(target) }
                }
                controller.open(.folder(b))
                try? await Task.sleep(for: .milliseconds(300))
            case "video":
                func playback() -> EmbeddedPlayback? {
                    window.contentViewController?.children.compactMap { $0 as? EmbeddedPlayback }.first
                }
                await measure(pass, "poster", action: { controller.open(clip) }) {
                    playback()?.view.subviews.compactMap { $0 as? NSImageView }.contains { $0.image?.representations.contains { $0.pixelsWide >= 100 } == true } == true
                }
                let space = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ",
                    isARepeat: false, keyCode: 49)!
                await measure(pass, "provider-picture", budget: .seconds(5), action: {
                    _ = playback()?.playbackKey(space)
                }) { playback()?.hasRemotePicture == true }
                if let player = playback(), player.hasRemotePicture {
                    await scrubAndResume(player, space: space, pass: pass)
                }
                controller.open(a.appendingPathComponent("001.jpg"))
                try? await Task.sleep(for: .milliseconds(300))
            default: exit(2)
            }
        }
        session.close()
        exit(0)
    }

    private static func gridScroll(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, (scroll.documentView?.bounds.height ?? 0) > scroll.bounds.height {
            return scroll
        }
        for child in view.subviews { if let scroll = gridScroll(in: child) { return scroll } }
        return nil
    }

    private static func firstPan(_ view: ViewerView, session: ViewerSession, phase: String, travel: Int) async -> Bool {
        guard let window = view.window else { return false }
        func mouse(_ type: NSEvent.EventType, _ x: Int) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 400), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        view.mouseDown(with: mouse(.leftMouseDown, 400))
        let initial = session.transform.center
        let drag = mouse(.leftMouseDragged, 400 + travel)
        let (frames, sink) = AsyncStream<(ViewTransform, Double, Double)>.makeStream(bufferingPolicy: .bufferingOldest(8))
        view.setBenchPresentation { transform, update, presented in
            sink.yield((transform, update, presented))
        }
        let began = CACurrentMediaTime()
        view.mouseDragged(with: drag)
        let handlerMs = (CACurrentMediaTime() - began) * 1000
        let target = session.transform
        DebugLog.log("pan-trace input phase=\(phase) began=\(began) handler_ms=\(handlerMs)")
        defer {
            sink.finish()
            view.setBenchPresentation(nil)
            view.mouseUp(with: mouse(.leftMouseUp, 400 + travel))
        }
        guard target.center != initial else {
            print("FIRST_PAN phase=\(phase) no movement scale=\(target.scale) handler_ms=\(handlerMs)")
            return target.mode == .fit
        }
        let timeout = Task {
            try? await Task.sleep(for: .seconds(3))
            sink.finish()
        }
        var discarded = 0
        var first: Double?
        for await (transform, update, presented) in frames {
            guard update >= began, transform.center == target.center, transform.scale == target.scale else { continue }
            if presented > 0 {
                first = presented
                break
            }
            discarded += 1
        }
        timeout.cancel()
        guard let first else {
            print("FIRST_PAN phase=\(phase) no matching presentation; matching_drawables_with_zero_presented_time=\(discarded)")
            print("FIRST_PAN window_visible=\(window.occlusionState.contains(.visible))")
            return false
        }
        print("FIRST_PAN input_to_present_ms=\((first - began) * 1000) view=\(target.viewSize) phase=\(phase)"
              + " handler_ms=\(handlerMs) zero_presented_time=\(discarded) footprint_bytes=\(ProcessMemory.footprint())")
        return true
    }

    private static func drag(_ view: ViewerView, session: ViewerSession, round: Int) async {
        guard let window = view.window else { exit(3) }
        func event(_ type: NSEvent.EventType, _ x: Int) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: CGPoint(x: 400 + x, y: 400), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        view.setFrameStatsEnabled(false)
        view.setFrameStatsEnabled(true)
        view.mouseDown(with: event(.leftMouseDown, 0))
        var last = CACurrentMediaTime()
        var gaps: [Double] = []
        var moved = 0
        var x = 0
        for i in 0..<120 {
            try? await Task.sleep(for: .milliseconds(8))
            let now = CACurrentMediaTime()
            gaps.append((now - last) * 1000)
            last = now
            x += (i / 20).isMultiple(of: 2) ? 3 : -3
            let center = session.transform.center
            view.mouseDragged(with: event(.leftMouseDragged, x))
            if center != session.transform.center { moved += 1 }
        }
        view.mouseUp(with: event(.leftMouseUp, x))
        try? await Task.sleep(for: .milliseconds(50))
        let stats = view.frameStats()
        gaps.sort()
        print("DRAG \(round) view=\(session.transform.viewSize) level=\(session.image?.finestResidentLevel ?? -1)"
              + " moved=\(moved) gap95=\(gaps[113]) max=\(gaps[119])"
              + " gpu90=\(stats.gpuP90 ?? -1) missed=\(stats.dropped)")
        view.setFrameStatsEnabled(false)
        guard moved > 0, stats.gpuP90 != nil else { exit(3) }
    }

    private static func pan(_ view: ViewerView, pass: String) async {
        view.setFrameStatsEnabled(false)
        view.setFrameStatsEnabled(true)
        func event(x: Int32, y: Int32, phase: CGScrollPhase) -> NSEvent? {
            let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0)
            cg?.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
            return cg.flatMap(NSEvent.init(cgEvent:))
        }
        guard let start = event(x: 1, y: 1, phase: .began), let end = event(x: 0, y: 0, phase: .ended),
              let forward = event(x: 3, y: 4, phase: .changed), let back = event(x: -3, y: -4, phase: .changed) else { return }
        view.scrollWheel(with: start)
        var cpu: [Double] = []
        var next = ContinuousClock.now
        for i in 0..<120 {
            next += .milliseconds(8)
            try? await Task.sleep(until: next, clock: .continuous)
            let before = cpuMs()
            view.scrollWheel(with: (i / 10).isMultiple(of: 2) ? forward : back)
            cpu.append(cpuMs() - before)
        }
        view.scrollWheel(with: end)
        try? await Task.sleep(for: .milliseconds(60))
        let frames = view.frameStats()
        cpu.sort()
        print("PAN\t\(pass)\tcpu50=\(cpu[59]) cpu95=\(cpu[113]) cpu99=\(cpu[118]) gpu50=\(frames.gpuP50 ?? -1) gpu90=\(frames.gpuP90 ?? -1) missed=\(frames.dropped)")
        view.setFrameStatsEnabled(false)
    }

    /// Frame steps are acknowledged by the provider after presentation. Query the actual picture
    /// timestamp both before and after the burst, then wait for an advancing post-resume picture.
    private static func scrubAndResume(_ player: EmbeddedPlayback, space: NSEvent, pass: String) async {
        _ = player.playbackKey(space)
        let anchor = PlaybackTimeProbe()
        await measure(pass, "scrub-anchor", action: {}) { anchor.poll(player); return anchor.time >= 0 }
        for delta in Array(repeating: 1, count: 24) + Array(repeating: -1, count: 11) {
            player.step(delta)
            try? await Task.sleep(for: .milliseconds(8))
        }
        let landed = PlaybackTimeProbe()
        let expected = anchor.time + 13.0 / 30
        await measure(pass, "scrub-drain", budget: .seconds(2), action: {}) {
            guard !player.hasPendingFrameSteps else { return false }
            landed.poll(player)
            return abs(landed.time - expected) < 0.5 / 30
        }
        print("VIDEO\t\(pass)\tanchor=\(anchor.time) landed=\(landed.time) expected=\(expected)")
        guard landed.time >= 0 else { return }
        let resumed = PlaybackTimeProbe()
        await measure(pass, "resume-picture", budget: .seconds(2), action: {
            _ = player.playbackKey(space)
        }) {
            resumed.poll(player)
            return resumed.time > landed.time
        }
    }

    @MainActor private final class PlaybackTimeProbe {
        private(set) var time = -1.0
        private var pending = false
        private var next = ContinuousClock.now

        func poll(_ player: EmbeddedPlayback) {
            guard !pending, ContinuousClock.now >= next else { return }
            pending = true
            next = .now + .milliseconds(5)
            player.readPresentedTime { [weak self] time in
                Task { @MainActor in
                    self?.time = time
                    self?.pending = false
                }
            }
        }
    }

    private static func measure(_ pass: String, _ name: String, budget: Duration = .seconds(3),
                                action: () -> Void, ready: () -> Bool) async {
        let probe = Measurement()
        action()
        while !ready(), ContinuousClock.now - probe.start < budget {
            try? await Task.sleep(for: .milliseconds(1))
        }
        probe.report(pass, name, ok: ready() && ContinuousClock.now - probe.start <= budget)
    }

    /// All milestones use the same zero point. The queued callback measures the first chance to service another
    /// main-queue action, and the poll gap can reveal a later stall after that callback has already run.
    private static func gridTimeline(_ pass: String, prefix: String, fillsViewport: Bool = true, action: () -> Void,
                                     hasCard: () -> Bool, pictures: () -> (ready: Int, visible: Int)) async -> Bool {
        let probe = Measurement()
        DispatchQueue.main.async { probe.report(pass, prefix + "-next-main-turn", ok: true) }
        action()
        let deadline = probe.start + .seconds(3)
        var cardShown = false, firstPicture = false
        var previousTurn = probe.start, longestGap = Duration.zero
        while ContinuousClock.now < deadline {
            let now = ContinuousClock.now
            longestGap = max(longestGap, now - previousTurn)
            previousTurn = now
            if !cardShown, hasCard() {
                probe.report(pass, prefix + "-first-card", ok: true)
                cardShown = true
            }
            let counts = pictures()
            if cardShown, !firstPicture, counts.ready > 0 {
                probe.report(pass, prefix + "-first-picture", ok: true)
                firstPicture = true
                if !fillsViewport { return true }
            }
            if firstPicture, counts.visible > 0, counts.ready == counts.visible {
                probe.report(pass, prefix + "-picture-fill", ok: true)
                print("GRID\t\(prefix)\tmax_main_poll_gap_ms=\(milliseconds(longestGap))")
                return true
            }
            try? await Task.sleep(for: .milliseconds(1))
        }
        probe.report(pass, prefix + "-picture-fill", ok: false)
        return false
    }

    @MainActor private struct Measurement {
        let start = ContinuousClock.now
        let before = usage()
        let cpu = cpuMs()

        func report(_ pass: String, _ name: String, ok: Bool) {
            let wall = milliseconds(ContinuousClock.now - start)
            let main = cpuMs() - cpu
            let after = usage()
            print("\(pass)\t\(name)\t\(ok)\t\(wall)\t\(main)\t\(after.ri_diskio_bytesread - before.ri_diskio_bytesread)\t\(after.ri_diskio_byteswritten - before.ri_diskio_byteswritten)\t\(ProcessMemory.footprint())\t\(MetalContext.shared.device.currentAllocatedSize)\t\(after.ri_lifetime_max_phys_footprint)")
            fflush(stdout)
        }
    }

    private static func milliseconds(_ elapsed: Duration) -> Double {
        let parts = elapsed.components
        return Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15
    }

    private static func usage() -> rusage_info_v4 {
        var info = rusage_info_v4()
        withUnsafeMutablePointer(to: &info) {
            _ = proc_pid_rusage(getpid(), RUSAGE_INFO_V4, UnsafeMutableRawPointer($0).assumingMemoryBound(to: rusage_info_t?.self))
        }
        return info
    }

    private static func cpuMs() -> Double {
        var time = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
        return Double(time.tv_sec) * 1000 + Double(time.tv_nsec) / 1e6
    }
}
