#if DEBUG
import AppKit
import LoupeCore
import LoupeRender

/// Real viewer input with known oriented subject boxes and a repeatable motion trace.
@MainActor enum SubjectPanBench {
    static func run(_ photo: URL) async -> Never {
        do {
            try await checks(photo)
            print("subject pan bench passed")
            exit(0)
        } catch {
            fputs("subject pan bench failed: \(error)\n", stderr)
            exit(1)
        }
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    private static func check(_ condition: Bool, _ description: String) throws {
        if !condition { throw Failure(description: description) }
    }

    private static func checks(_ photo: URL) async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        Settings.shared.reloadInBackground()
        await Settings.shared.waitForFileWork()
        let config = Settings.shared.config
        print("haptics mouse=\(config.mouseHaptics) trackpad=\(config.trackpadNavigationHaptics)")
        let reader = FileReader(threads: 1)
        let cache = ImageCache(loader: MetalPyramidLoader(), reader: reader)
        let thumbnails = ThumbnailStore(directory: nil, reader: reader, thumbSize: 320, limitBytes: 0)
        let controller = ViewerWindowController(cache: cache, thumbnails: thumbnails, thumbnailsReady: nil,
                                                positions: FolderPositions(database: nil),
                                                folderSettings: FolderSettings(database: nil), recent: nil)
        guard let window = controller.window else { throw Failure(description: "missing viewer window") }
        defer { window.close() }
        window.setContentSize(NSSize(width: 940, height: 660))
        window.level = .floating
        window.collectionBehavior.insert(.canJoinAllSpaces)
        window.center()
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        controller.session.setActivity(active: true, visible: true, lastActive: 1)
        let view = controller.viewerView, session = controller.session
        _ = window.makeFirstResponder(view)
        session.openSource([photo], current: photo)
        let deadline = ContinuousClock.now + .seconds(15)
        while session.entry?.url != photo || session.image == nil || !window.isKeyWindow
            || !window.occlusionState.contains(.visible) || NSEvent.pressedMouseButtons != 0 {
            try check(ContinuousClock.now < deadline, "viewer or neutral input was not ready")
            try await Task.sleep(for: .milliseconds(10))
        }

        let target = CGPoint(x: 0.5, y: 0.5)
        let box = CGRect(x: 0.45, y: 0.45, width: 0.10, height: 0.10)
        let image = session.image
        view.subjectPanBoxes = { [weak image] url, displayed in
            url == photo && displayed === image ? SubjectBoxes(faces: [box], people: [], objects: [], saliency: []) : nil
        }
        let backing = window.backingScaleFactor
        var start = session.transform.withMode(.actual(8)).withOffset(.zero)
        start.center = CGPoint(x: target.x - 16 * backing / (start.imageSize.width * start.scale),
                               y: target.y - 30 * backing / (start.imageSize.height * start.scale))
        let origin = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        func mouse(_ type: NSEvent.EventType, dx: CGFloat, dy: CGFloat, at time: TimeInterval) throws -> NSEvent {
            guard let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: origin.x + dx, y: origin.y + dy),
                                                 modifierFlags: [], timestamp: time, windowNumber: window.windowNumber,
                                                 context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else {
                throw Failure(description: "could not construct pointer event")
            }
            return event
        }
        for round in 1...5 {
            for enabled in [false, true] {
                view.subjectPanEnabled = enabled
                session.transform = start
                let time = ProcessInfo.processInfo.systemUptime
                let cpu = cpuTime()
                view.mouseDown(with: try mouse(.leftMouseDown, dx: 0, dy: 0, at: time))
                for step in 1...4 {
                    view.mouseDragged(with: try mouse(.leftMouseDragged, dx: CGFloat(-4 * step), dy: 0,
                                                       at: time + Double(step) * 0.04))
                }
                let approach = session.transform.center
                view.mouseDragged(with: try mouse(.leftMouseDragged, dx: -18, dy: 4, at: time + 0.22))
                let hold = session.transform.center
                if enabled, round == 1 {
                    let timestamp = DispatchTime.now().uptimeNanoseconds
                    for (n, phase) in [CGScrollPhase.began, .changed, .ended].enumerated() {
                        let delta: Int32 = phase == .changed ? 28 : 0
                        view.scrollWheel(with: try scrollEvent(delta, delta, timestamp + UInt64(n) * 40_000_000, phase: phase))
                    }
                    try check(session.transform.center == hold, "precise scroll took the transform from an active mouse drag")
                }
                view.mouseDragged(with: try mouse(.leftMouseDragged, dx: -32, dy: 4, at: time + 0.32))
                let release = session.transform.center
                view.mouseUp(with: try mouse(.leftMouseUp, dx: -32, dy: 4, at: time + 0.39))
                print("\(enabled ? "enabled" : "off")\t\(round)\t\((cpuTime() - cpu) * 1_000) ms main CPU")
                if enabled {
                    try check(near(approach.x, target.x) && near(hold.x, target.x), "horizontal subject did not hold")
                    try check(hold.y != approach.y, "subject hold seized the perpendicular axis")
                    try check(release.x > target.x, "continued travel did not release the subject stop")
                } else {
                    try check(hold.x > target.x, "disabled detent absorbed manual motion")
                }
            }
        }

        view.subjectPanEnabled = true
        session.transform = start
        try preciseScroll(on: view, center: target)
        session.transform = start
        try check(view.centerSubjectPan(forward: true) && near(session.transform.center.x, target.x)
                  && near(session.transform.center.y, target.y), "discrete action did not reach the subject centre")
        let centered = session.transform
        try check(view.panSubjectFine(dx: 1, dy: 0), "one-point action failed to move")
        let distance = (session.transform.center.x - centered.center.x) * centered.imageSize.width * centered.scale / backing
        try check(near(distance, 1), "one-point action changed its distance at zoom")
    }

    private static func preciseScroll(on view: ViewerView, center: CGPoint) throws {
        let session = view.session
        let start = DispatchTime.now().uptimeNanoseconds
        func scroll(_ dx: Int32, _ dy: Int32, _ ms: UInt64, phase: CGScrollPhase? = nil, momentum: Int64 = 0) throws {
            view.scrollWheel(with: try scrollEvent(dx, dy, start + ms * 1_000_000, phase: phase, momentum: momentum))
        }
        let cpu = cpuTime()
        try scroll(0, 0, 0, phase: .began)
        for step in 1...4 { try scroll(-4, 0, UInt64(step) * 40, phase: .changed) }
        let approach = session.transform.center
        try scroll(-2, -4, 220, phase: .changed)
        let hold = session.transform.center
        try check(near(approach.x, center.x) && near(hold.x, center.x), "trackpad did not hold the subject centre")
        try check(hold.y != approach.y, "trackpad hold consumed perpendicular movement")
        try scroll(-14, -3, 240, phase: .ended)
        let released = session.transform.center
        try check(near(released.x, hold.x) && released.y != hold.y, "release moved the held axis or stopped the free axis")
        try scroll(-20, -14, 256, momentum: 1)
        try scroll(-18, -12, 272, momentum: 2)
        let coast = session.transform.center
        try scroll(0, 0, 290, momentum: 3)
        try check(near(coast.x, released.x) && coast.y != released.y, "momentum failed to preserve only the held axis")
        print("precise scroll and momentum\t\((cpuTime() - cpu) * 1_000) ms main CPU")

        let original = session.transform
        try scroll(0, 0, 310, phase: .began)
        try scroll(-1, -3, 350, phase: .changed)
        let beforeCancelledPan = session.transform
        try check(original != beforeCancelledPan, "fresh gesture did not move after momentum")
        try scroll(-30, -30, 390, phase: .cancelled)
        try check(session.transform.center == beforeCancelledPan.center, "cancelled finger delta moved the viewport")
    }

    private static func scrollEvent(_ dx: Int32, _ dy: Int32, _ timestamp: UInt64,
                                    phase: CGScrollPhase?, momentum: Int64 = 0) throws -> NSEvent {
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                               wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) else {
            throw Failure(description: "could not construct precise scroll")
        }
        cg.timestamp = timestamp
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase?.rawValue ?? 0))
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        guard let event = NSEvent(cgEvent: cg), event.hasPreciseScrollingDeltas,
              event.momentumPhase.isEmpty == (momentum == 0) else {
            throw Failure(description: "AppKit did not interpret the probe as a precise scroll")
        }
        return event
    }

    private static func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-6 }

    private static func cpuTime() -> Double {
        var time = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
        return Double(time.tv_sec) + Double(time.tv_nsec) / 1e9
    }
}
#endif
