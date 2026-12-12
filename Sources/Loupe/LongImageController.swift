import Foundation
import LoupeCore

/// Per-viewer reading state. The pending edge belongs to a single playlist arrival.
struct LongImageController {
    enum Edge { case start, end }

    struct FileStep {
        let edge: Edge
        let canRetry: @MainActor () -> Bool
    }

    struct Boundary {
        let owner: URL
        fileprivate let revision: UInt64
    }

    var enabled = false
    var overlap = 0.1
    var arrival: (url: URL, edge: Edge)?
    /// The zoom the photo would have had without reading mode. Automatic page framing must not become
    /// the zoom carried to ordinary photos or written as the folder's preferred zoom.
    var ordinaryView: ViewTransform?
    /// Once a photo qualifies, keep the pinned floating strip clear through zoom and resize.
    var activePhoto: URL?
    private var revision: UInt64 = 0

    func boundary(from owner: URL) -> Boundary? {
        enabled ? Boundary(owner: owner, revision: revision) : nil
    }

    func owns(_ boundary: Boundary, current: URL) -> Bool {
        enabled && current == boundary.owner && revision == boundary.revision
    }

    mutating func supersedeBoundary() {
        if enabled { revision &+= 1 }
    }

    mutating func beginArrival(of url: URL, at edge: Edge?) {
        supersedeBoundary()
        arrival = edge.map { (url, $0) }
    }

    mutating func cancelArrival() {
        supersedeBoundary()
        arrival = nil
    }

    mutating func cancelScreenStep() {
        supersedeBoundary()
        if let arrival, arrival.edge == .end {
            self.arrival = (arrival.url, .start)
        }
    }
}

#if DEBUG
import AppKit
import LoupeRender
import QuartzCore
import Synchronization

/// Exercises the photo input route and its Metal presentation in a real window.
@MainActor enum LongImageBench {
    static func run(scan: URL, normal: URL, panorama: URL) async -> Never {
        do {
            try await checks(scan: scan, normal: normal, panorama: panorama)
            print("long image bench passed")
            exit(0)
        } catch {
            fputs("long image bench failed: \(error)\n", stderr)
            exit(1)
        }
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(description: message) }
    }

    private static func checks(scan: URL, normal: URL, panorama: URL) async throws {
        try checkBoundaryOwnership(scan: scan, adjacent: normal)
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let positions = try await Task.detached(priority: .utility) {
            FolderPositions(database: try StateDatabase(directory: scratch))
        }.value
        defer { try? FileManager.default.removeItem(at: scratch) }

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
        let reader = FileReader(threads: 1)
        let cache = ImageCache(loader: MetalPyramidLoader(), reader: reader)
        let thumbs = ThumbnailStore(directory: nil, reader: reader, thumbSize: 320, limitBytes: 0)
        let controller = ViewerWindowController(cache: cache, thumbnails: thumbs, thumbnailsReady: nil,
            positions: positions, folderSettings: FolderSettings(database: nil), recent: nil)
        let session = controller.session, view = controller.viewerView
        guard let window = controller.window else { throw Failure(description: "missing viewer window") }
        defer { window.close() }

        window.setContentSize(NSSize(width: 940, height: 660))
        window.level = .floating
        window.collectionBehavior.insert(.canJoinAllSpaces)
        window.center()
        window.makeKeyAndOrderFront(nil)
        app.activate()
        window.contentView?.layoutSubtreeIfNeeded()
        session.setActivity(active: true, visible: true, lastActive: 1)
        controller.configureBenchStrip(mode: .over, coverage: false)
        controller.showBenchStrip()
        window.contentView?.layoutSubtreeIfNeeded()
        _ = window.makeFirstResponder(view)
        var nextFocusAttempt = ContinuousClock.now
        try await wait("viewer window is not visible") {
            if window.occlusionState.contains(.visible), window.isKeyWindow { return true }
            if ContinuousClock.now >= nextFocusAttempt {
                app.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
                nextFocusAttempt = ContinuousClock.now + .seconds(1)
            }
            return false
        }

        let files = [scan, normal, panorama]
        func shown(_ url: URL) async throws {
            try await wait("photo was not shown: \(url.lastPathComponent)") {
                session.playlist?.current == url && session.entry?.url == url && session.image != nil
            }
        }
        func key(_ code: UInt16, _ characters: String, flags: NSEvent.ModifierFlags = [], repeating: Bool = false) throws {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: repeating, keyCode: code)
            else { throw Failure(description: "could not construct viewer key event") }
            window.sendEvent(event)
        }
        func space(repeating: Bool = false) throws { try key(49, " ", repeating: repeating) }

        view.setLongImageReading(enabled: false, overlap: 0.1)
        session.openSource(files, current: scan)
        try await shown(scan)
        try check(!view.canStepLongImage && !view.longImageReadingUsesStripClearance(additionalBottomInset: 0), "reading was enabled before opt-in")
        let legacyPinned = session.transform.viewSize
        controller.hideBenchStrip()
        window.contentView?.layoutSubtreeIfNeeded()
        try check(session.transform.viewSize == legacyPinned, "floating strip resized the drawable while reading was off")
        try space()
        try await shown(normal)
        try await wait("ordinary photo was not presented") {
            await positions.fileViews.lastViewed([normal])[normal] != nil
        }

        view.setLongImageReading(enabled: true, overlap: 0.1)
        session.openSource(files, current: scan)
        try await shown(scan)
        try check(session.transform.mode == .fitWidth && near(session.transform.visibleRect.minY, 0), "scan did not open at its top")
        let unpinned = session.transform.viewSize
        try check(view.longImageReadingUsesStripClearance(additionalBottomInset: 0), "opened scan did not request pinned-strip clearance")
        controller.showBenchStrip()
        window.contentView?.layoutSubtreeIfNeeded()
        try await wait("pinned floating strip did not reduce the drawable") { session.transform.viewSize.height < unpinned.height }
        try check(near(session.transform.visibleRect.minY, 0), "pinning the floating strip moved the first reading edge")
        controller.configureBenchStrip(mode: .beside, coverage: false)
        controller.showBenchStrip()
        window.contentView?.layoutSubtreeIfNeeded()
        try await wait("beside filmstrip did not reduce the drawable") { session.transform.viewSize.height < unpinned.height }
        let pinned = session.transform.viewSize
        try check(near(session.transform.visibleRect.minY, 0), "pinning the strip moved the first reading edge")
        _ = view.stepLongImage(forward: false)
        try check(session.playlist?.current == scan && near(session.transform.visibleRect.minY, 0),
                  "reverse screen reading wrapped from the first photo")
        print("long image drawable backing=\(window.backingScaleFactor) unpinned=\(unpinned) pinned=\(pinned)")

        try await wait("physical mouse buttons must be released before the trackpad probe") {
            NSEvent.pressedMouseButtons == 0
        }
        try checkPrecisePanTakeover(on: view)
        session.openSource(files, current: normal)
        try await shown(normal)
        session.openSource(files, current: scan)
        try await shown(scan)

        _ = view.skipLongImage(forward: true)
        try await shown(normal)
        for round in 1...3 {
            _ = view.stepLongImage(forward: false)
            try await shown(scan)
            try check(near(session.transform.visibleRect.maxY, session.transform.imageSize.height), "reverse entry missed the bottom")
            let before = session.transform.visibleRect
            try await measure("reverse-page", round: round, view: view) {
                try check(view.stepLongImage(forward: false), "reverse step was not handled")
            }
            try check(near(session.transform.visibleRect.minY, before.minY - before.height * 0.9),
                      "reverse step did not use the pinned drawable and overlap")
            try await measure("forward-page", round: round, view: view) { try space() }
            try check(near(session.transform.visibleRect.maxY, session.transform.imageSize.height), "forward step missed the exact bottom")
            for _ in 0..<4 { try space(repeating: true) }
            try check(session.playlist?.current == scan, "repeat crossed the scan boundary")
            try space()
            try await shown(normal)
            try check(session.transform.mode == .fit, "reading zoom carried into the ordinary photo")
        }

        _ = view.stepLongImage(forward: false)
        try await shown(scan)
        _ = view.stepLongImage(forward: false)
        let beforeResize = session.transform.center
        window.setContentSize(NSSize(width: 800, height: 600))
        window.contentView?.layoutSubtreeIfNeeded()
        try check(session.transform.viewSize != pinned && session.transform.center == beforeResize,
                  "resizing lost the reading centre")
        let beforePan = session.transform.visibleRect
        try key(126, "\u{F700}", flags: [.shift])
        let manuallyPanned = session.transform.visibleRect
        try check(manuallyPanned.minY < beforePan.minY, "keyboard pan did not take control of the image")
        let expected = min(manuallyPanned.minY + manuallyPanned.height * 0.9,
                           session.transform.imageSize.height - manuallyPanned.height)
        _ = view.stepLongImage(forward: true)
        try check(near(session.transform.visibleRect.minY, expected), "manual pan did not become the next step's origin")

        let zoomTarget = session.transform.withMode(.actual(session.transform.scale * 1.2))
        view.animateZoom(to: zoomTarget)
        try check(session.zoomTarget != nil, "zoom motion did not start")
        _ = view.stepLongImage(forward: false)
        let interrupted = session.transform
        try check(session.zoomTarget == nil && interrupted != zoomTarget, "screen step did not interrupt the older zoom")
        try await Task.sleep(for: .milliseconds(200))
        try check(session.transform == interrupted, "interrupted zoom changed the reading page")

        let text = NSTextField(frame: NSRect(x: 24, y: 200, width: 120, height: 28))
        window.contentView?.addSubview(text)
        try check(window.makeFirstResponder(text), "could not focus native field editor")
        try check(!view.stepLongImage(forward: true), "reading consumed a text editor command")
        text.removeFromSuperview()
        _ = window.makeFirstResponder(view)

        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 250, height: 100),
                             styleMask: [.titled], backing: .buffered, defer: false)
        window.beginSheet(sheet, completionHandler: nil)
        try await wait("sheet was not attached") { window.attachedSheet === sheet }
        try check(!view.canStepLongImage && !view.skipLongImage(forward: true), "reading consumed a sheet command")
        window.endSheet(sheet)
        try await wait("sheet did not detach") { window.attachedSheet == nil && window.isKeyWindow }

        let usesDefault = view.usesDefaultLongImageSpace
        view.usesDefaultLongImageSpace = { false }
        try space()
        try await shown(normal)
        view.usesDefaultLongImageSpace = usesDefault
        try check(view.skipLongImage(forward: true), "explicit skip did not run")
        try await shown(panorama)
        let horizontal = session.transform
        try check(horizontal.imageSize.width > horizontal.imageSize.height && horizontal.mode == .fitHeight
                  && near(horizontal.visibleRect.minX, 0), "EXIF panorama did not fit height from the left")
        try await measure("rotated-panorama", round: 1, view: view) {
            try check(view.stepLongImage(forward: true), "panorama step did not run")
        }
        try check(near(session.transform.visibleRect.minX, horizontal.visibleRect.width * 0.9), "panorama did not page horizontally")
        for _ in 0..<12 { try space(repeating: true) }
        try check(near(session.transform.visibleRect.maxX, horizontal.imageSize.width), "last panorama did not stop at its right edge")
        try space()
        try check(session.playlist?.current == panorama, "screen reading wrapped at the last photo")

        try await wait("panorama was not confirmed in file history") {
            await positions.fileViews.lastViewed(files)[panorama] != nil
        }
        let viewed = await positions.fileViews.lastViewed(files)
        try check(files.allSatisfy { viewed[$0] != nil }, "displayed photos were missing from history")

        controller.configureBenchStrip(mode: .over, coverage: false)
        controller.hideBenchStrip()
        window.contentView?.layoutSubtreeIfNeeded()
        try check(session.isLongImageFramingActive && session.transform.mode == .fitHeight,
                  "explicit restore did not start from an active reading panorama")
        let restoredCentre = CGPoint(x: 0.5, y: 0.4)
        let saved = SavedView(ViewTransform(imageSize: CGSize(width: 720, height: 3_600),
                                            viewSize: session.transform.viewSize,
                                            mode: .fitWidth, center: restoredCentre))
        session.open(scan, view: saved)
        try await shown(scan)
        try check(session.transform.mode == .fitWidth && near(session.transform.center.y, restoredCentre.y),
                  "restored scan did not keep its saved reading position")
        let unpinnedRestored = session.transform.viewSize
        controller.showBenchStrip()
        window.contentView?.layoutSubtreeIfNeeded()
        try await wait("pinned floating strip did not clear the restored scan") {
            session.transform.viewSize.height < unpinnedRestored.height
        }
        try check(near(session.transform.center.y, restoredCentre.y), "clearing the pinned strip changed the restored centre")

        session.openSource(files, current: panorama)
        try await shown(panorama)
        try await wait("spread probe did not settle on automatic reading framing") {
            session.isLongImageFramingActive && session.transform.mode == .fitHeight
        }
        let rules = session.spreadRules
        session.spreadRules = { url in
            var configured = rules(url)
            configured.on = true
            return configured
        }
        session.updateSpreadRules()
        try check(!view.canStepLongImage && !view.stepLongImage(forward: false), "spread accepted a long-image action")
        try check(!session.isLongImageFramingActive, "spread retained automatic reading framing")
        session.spreadRules = rules
        session.updateSpreadRules()
        session.showComparison([scan, panorama]) { _, _ in }
        try check(!view.canStepLongImage, "comparison accepted a long-image action")
    }

    private static func checkPrecisePanTakeover(on view: ViewerView) throws {
        func scroll(_ delta: Int32, phase: CGScrollPhase? = nil, momentum: Int64 = 0) throws {
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                   wheelCount: 2, wheel1: delta, wheel2: 0, wheel3: 0)
            else { throw Failure(description: "could not construct precise scroll") }
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase?.rawValue ?? 0))
            cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
            guard let event = NSEvent(cgEvent: cg), event.hasPreciseScrollingDeltas,
                  event.momentumPhase.isEmpty == (momentum == 0) else {
                throw Failure(description: "AppKit did not interpret the probe as a precise scroll")
            }
            view.scrollWheel(with: event)
        }

        let session = view.session
        let photo = session.playlist?.current
        let original = session.transform
        try scroll(0, phase: .began)
        try scroll(-30, phase: .changed)
        let fingerPosition = session.transform
        try check(fingerPosition != original, "physical pan did not move the long image")
        try check(view.stepLongImage(forward: true) && view.skipLongImage(forward: true),
                  "precise pan did not consume both reading commands")
        try check(session.transform == fingerPosition && session.playlist?.current == photo,
                  "a reading command took the transform from active fingers")

        try scroll(0, phase: .ended)
        try check(view.stepLongImage(forward: true), "reading did not take over after finger-up")
        let page = session.transform
        try check(page != fingerPosition, "the accepted screen command did not move the image")
        try scroll(-90, momentum: 1)  // CGMomentumScrollPhase.begin
        try scroll(-90, momentum: 2)
        try check(session.transform == page, "old system momentum moved the reading page")

        try scroll(0, phase: .began)
        try scroll(-30, phase: .changed)
        let resumed = session.transform
        try check(resumed != page, "a new precise physical gesture did not take over")
        try scroll(0, phase: .ended)
        try scroll(-30, momentum: 1)
        try check(session.transform != resumed, "the new precise gesture lost its own momentum")
        try scroll(0, momentum: 3)
    }

    private static func checkBoundaryOwnership(scan: URL, adjacent: URL) throws {
        var controller = LongImageController()
        controller.enabled = true
        controller.beginArrival(of: scan, at: .end)
        guard let old = controller.boundary(from: scan) else { throw Failure(description: "missing initial boundary") }
        try check(controller.owns(old, current: scan), "initial boundary lost its owner")
        try check(!controller.owns(old, current: adjacent), "a different photo inherited the boundary")

        controller.supersedeBoundary()
        guard let replacement = controller.boundary(from: scan) else { throw Failure(description: "missing replacement boundary") }
        try check(!controller.owns(old, current: scan) && controller.owns(replacement, current: scan),
                  "a new screen step did not replace the waiting boundary")
        try check(controller.arrival?.edge == .end, "superseding a listing also cancelled an accepted arrival")
        controller.cancelArrival()
        try check(!controller.owns(replacement, current: scan) && controller.arrival == nil,
                  "leaving the reading surface retained a boundary or arrival")
    }

    private static func measure(_ action: String, round: Int, view: ViewerView, perform: () throws -> Void) async throws {
        typealias Frame = (transform: ViewTransform, input: Double, presented: Double)
        let frames = Mutex<[Frame]>([])
        view.setBenchPresentation { transform, input, presented in
            frames.withLock { results in
                if results.count < 16 { results.append((transform, input, presented)) }
            }
        }
        defer { view.setBenchPresentation(nil) }
        let start = CACurrentMediaTime(), cpuStart = cpuTime()
        try perform()
        let mainMS = (cpuTime() - cpuStart) * 1000
        let target = view.session.transform
        do {
            try await wait("no positive presentation for \(action)") {
                frames.withLock { results in
                    results.contains { $0.transform == target && $0.input >= start && $0.presented > 0 }
                }
            }
        } catch {
            let zero = frames.withLock { $0.count { $0.transform == target && $0.input >= start && $0.presented == 0 } }
            print("long image \(action) round=\(round) matched_zero_present_time=\(zero) main_ms=\(mainMS)")
            throw error
        }
        let presented = frames.withLock { results in
            results.first { $0.transform == target && $0.input >= start && $0.presented > 0 }?.presented
        }
        print("long image \(action) round=\(round) main_ms=\(mainMS) input_to_present_ms=\(((presented ?? start) - start) * 1000)")
        try check(mainMS < 50, "\(action) exceeded the main-thread action budget")
    }

    private static func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.0001 }

    private static func wait(_ reason: String, ready: () async -> Bool) async throws {
        let end = ContinuousClock.now.advanced(by: .seconds(5))
        repeat {
            if await ready() { return }
            try await Task.sleep(for: .milliseconds(16))
        } while ContinuousClock.now < end
        throw Failure(description: reason)
    }

    private static func cpuTime() -> Double {
        var time = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
        return Double(time.tv_sec) + Double(time.tv_nsec) / 1e9
    }
}
#endif
