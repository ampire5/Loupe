#if DEBUG
import AppKit
import Filmstrip
import LoupeCore
import LoupeRender
import os
import QuartzCore

@MainActor struct PhotoShowBenchAdapter {
    let controller: PhotoShowController
    let play: () -> Void
    let pause: () -> Void
    let stop: () -> Void
}

@MainActor enum CinematicBench {
    private static let flag = "--cinematic-bench"
    private static let slideshow = "--slideshow-bench"
    private static let soak = "--slideshow-soak"
    private static let clock = "--slideshow-clock-bench"
    private static let flags = [flag, slideshow, soak, clock]
    static var wantsRun: Bool { CommandLine.arguments.contains(where: flags.contains) }
    static var makePhotoShowAdapter: ((ViewerWindowController) -> PhotoShowBenchAdapter)?

    static func run() async -> Never {
        do {
            let arguments = CommandLine.arguments.drop(while: { !flags.contains($0) })
            let command = arguments.first
            let files = arguments.filter { !$0.hasPrefix("--") }.map { URL(fileURLWithPath: $0).standardizedFileURL }
            switch command ?? flag {
            case slideshow:
                try require((3...4).contains(files.count), "pass three still photos and optionally one PDF")
                try await exerciseShow(files)
                print("slideshow bench passed")
            case soak:
                try require(files.count == 1, "pass one directory containing 61 still photos")
                try await exerciseSoak(files[0])
                print("slideshow soak passed")
            case clock:
                try await exerciseShowClock()
                print("slideshow clock bench passed")
            default:
                if arguments.contains("--clock-owner") {
                    let layer = CAMetalLayer()
                    layer.device = MetalContext.shared.device
                    layer.pixelFormat = .bgra8Unorm_srgb
                    let renderer = RenderLoop(layer: layer)
                    defer { renderer.stop() }
                    let result = OSAllocatedUnfairLock<Bool?>(initialState: nil)
                    try await wait("render thread did not start") {
                        renderer.probeDisplayClockOwner { ok in result.withLock { $0 = ok } }
                    }
                    try await wait("render thread did not answer") { result.withLock { $0 != nil } }
                    try require(result.withLock { $0 == true }, "wrong display clock owner")
                    print("display clock accepted the render thread and rejected the main thread")
                    break
                }
                try require(files.count == 2, "pass two still photos")
                try await exercise(files, useRendererReceipt: arguments.contains("--use-renderer-receipt"))
                print("cinematic bench passed")
            }
            exit(0)
        } catch {
            fputs("cinematic bench failed: \(error)\n", stderr)
            exit(1)
        }
    }

    private struct Failure: Error, CustomStringConvertible { let description: String }

    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(description: message) }
    }

    private static func wait(_ message: String, timeout: Duration = .seconds(8), until: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !until() {
            try require(ContinuousClock.now < deadline, message)
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private struct ShowWindow {
        let owner: ViewerWindowController
        let window: NSWindow
        let player: PhotoShowBenchAdapter
        var view: ViewerView { owner.viewerView }
        var session: ViewerSession { owner.session }
    }

    private static func makeShowWindow() async throws -> ShowWindow {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        Settings.shared.reloadInBackground()
        await Settings.shared.waitForFileWork()
        let reader = FileReader(threads: 1)
        let cache = ImageCache(loader: MetalPyramidLoader(), reader: reader)
        let thumbs = ThumbnailStore(directory: nil, reader: reader, thumbSize: 320, limitBytes: 0)
        let owner = ViewerWindowController(cache: cache, thumbnails: thumbs, thumbnailsReady: nil,
            positions: FolderPositions(database: nil), folderSettings: FolderSettings(database: nil), recent: nil)
        guard let window = owner.window, let player = makePhotoShowAdapter?(owner) else {
            throw Failure(description: "slideshow benchmark requires the integrated menu and render adapter")
        }
        window.setContentSize(NSSize(width: 940, height: 660))
        window.level = .floating
        window.collectionBehavior.insert(.canJoinAllSpaces)
        window.center()
        owner.session.setActivity(active: true, visible: true, lastActive: 1)
        try await bringShowWindowForward(window, view: owner.viewerView)
        return ShowWindow(owner: owner, window: window, player: player)
    }

    private static func bringShowWindowForward(_ window: NSWindow, view: ViewerView) async throws {
        NSApplication.shared.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        _ = window.makeFirstResponder(view)
        window.contentView?.layoutSubtreeIfNeeded()
        CATransaction.flush()
        try await wait("slideshow window did not become visible and key") {
            window.isKeyWindow && window.occlusionState.contains(.visible)
        }
    }

    private static func chooseSmartZoom(_ mode: SmartZoomMode, on owner: ViewerWindowController) {
        if owner.session.smartZoom.mode == mode { return }
        let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        item.identifier = .init("smart-zoom|smart-zoom|\(mode.rawValue)")
        owner.chooseSmartZoom(item)
    }

    private static func openShow(_ files: [URL], in run: ShowWindow) async throws {
        guard let first = files.first else { throw Failure(description: "show fixture is empty") }
        run.session.openSource(files, current: first)
        try await wait("first photo was not ready") { run.session.cinematicVisit?.url == first }
    }

    private static func waitForRestoredPhoto(_ run: ShowWindow) async throws {
        guard let owner = run.session.cinematicVisit?.url else { throw Failure(description: "restored photo unavailable") }
        let after = CACurrentMediaTime()
        let visible = OSAllocatedUnfairLock(initialState: false)
        run.view.setPhotoTransitionBenchPresentation { frame, outcome in
            guard frame.owner == owner, frame.encodedAt >= after, frame.visible, frame.fraction == nil,
                  case .presented(let time) = outcome, time >= after else { return }
            visible.withLock { $0 = true }
        }
        defer { run.view.setPhotoTransitionBenchPresentation(nil) }
        for _ in 0..<4 where !visible.withLock({ $0 }) {
            run.view.setTransparency(TransparencySettings(config: Settings.shared.config))
            let deadline = ContinuousClock.now + .milliseconds(200)
            while !visible.withLock({ $0 }), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        try require(visible.withLock({ $0 }) && run.window.isVisible && run.window.isKeyWindow
                    && run.window.occlusionState.contains(.visible), "the restored window did not actually present its photo")
    }

    private static func waitForShowIdle(_ run: ShowWindow) async throws {
        try await wait("slideshow did not become idle") {
            !run.player.controller.hasPendingWait && !run.view.isCinematicRouteInProgress
                && run.view.isCinematicDisplayDriverIdle && run.view.isPausedForPhotoTransitionBench
        }
    }

    private static func exerciseShow(_ fixtures: [URL]) async throws {
        try await exerciseShowClock()
        let files = Array(fixtures.prefix(3))
        let run = try await makeShowWindow()
        defer { run.player.stop(); run.window.close() }
        let player = run.player, view = run.view, session = run.session
        let originalRules = session.zoomRules
        session.zoomRules = { url in
            var rules = originalRules(url)
            rules.chain = [.face, .object]
            rules.subjectSize = 0.7
            rules.composition = CompositionOptions()
            rules.composition.maxZoom = 4
            rules.composition.protectionScope = .selected
            return rules
        }
        let boxes = SubjectBoxes(faces: [CGRect(x: 0.17, y: 0.36, width: 0.16, height: 0.24)], people: [],
                                objects: [CGRect(x: 0.68, y: 0.52, width: 0.18, height: 0.18)], saliency: [])
        session.subjectBoxes = { _ in boxes }
        view.onSubjectZoom = { _ in }
        var first: [(URL, CFTimeInterval)] = []
        var final: [URL: CFTimeInterval] = [:]
        var transitions = 0
        player.controller.onAcceptedPresentation = { receipt, time in
            if receipt.kind == .first { first.append((receipt.visit.url, time)) }
            else { final[receipt.visit.url] = time }
        }
        view.onPhotoTransitionResolved = { _, positive in if positive { transitions += 1 } }

        for (camera, effect, reduced, longCamera) in [(false, false, false, false), (false, true, false, false),
                                                     (true, false, false, false), (true, true, false, true),
                                                     (true, true, true, false)] {
            player.stop()
            chooseSmartZoom(camera ? .frame : .off, on: run.owner)
            view.cinematicConfiguration = .init(enabled: camera, movementMS: longCamera ? 750 : 185,
                                                pauseMS: 70, maximumFitScale: 2, intensity: 1)
            view.photoTransitionConfiguration = .init(style: effect ? .dissolve : .instant, durationMS: 90)
            view.photoTransitionReduceMotionForBench = reduced
            try await openShow(files, in: run)
            first.removeAll(keepingCapacity: true)
            final.removeAll(keepingCapacity: true)
            transitions = 0
            player.controller.minimumDwell = 1
            let began = ThreadCPU.milliseconds()
            player.play()
            let playCPU = ThreadCPU.milliseconds() - began
            try require(player.controller.state == .playing, "the menu Play command did not start")
            // Three photos with two distance-adjusted moves each can exceed eight seconds.
            try await wait("ordered slideshow did not stop at the last photo", timeout: .seconds(longCamera ? 15 : 8)) {
                player.controller.state != .playing
            }
            try require(player.controller.state == .stopped && session.playlist?.current == files[2],
                        "slideshow ended in \(player.controller.state) after \(first.count) photos, camera \(camera), "
                        + "key window \(run.window.isKeyWindow), active \(NSApp.isActive)")
            try require(first.map(\.0) == files &&
                        zip(first, first.dropFirst()).allSatisfy { $0.1.1 - $0.0.1 >= 1 },
                        "one photo was missing, repeated, or advanced before its own dwell")
            try require(final.count == (camera ? files.count : 0), "camera terminal receipts did not match the admitted visits")
            if longCamera {
                for (earlier, next) in zip(first, first.dropFirst()) {
                    guard let end = final[earlier.0] else { throw Failure(description: "terminal receipt missing") }
                    try require(end - earlier.1 > 1 && next.1 >= end, "long camera advanced before its final display")
                }
            }
            if effect && !reduced { try require(transitions == 2, "each enabled transition needs a positive completion") }
            else { try require(transitions == 0, "Off or Reduce Motion used decorative transitions") }
            try await waitForShowIdle(run)
            print(String(format: "camera \(camera), effect \(effect), reduced \(reduced), long \(longCamera), Play %.3f ms CPU",
                         playCPU))
        }

        view.photoTransitionReduceMotionForBench = false
        view.photoTransitionConfiguration = .init()
        view.cinematicConfiguration = .init(enabled: true, movementMS: 300, pauseMS: 50, maximumFitScale: 2, intensity: 1)
        try await openShow(files, in: run)
        first.removeAll(keepingCapacity: true)
        final.removeAll(keepingCapacity: true)
        try require(view.previewCinematicRoute(), "single-photo preview did not start")
        try await wait("preview was not in motion before Play") {
            view.isCinematicRouteInProgress && session.transform.scale > session.transform.fitScale * 1.05
        }
        let movingBeforePlay = session.transform
        player.play()
        try require(player.controller.state == .playing && view.isCinematicRouteInProgress
                    && session.transform == movingBeforePlay, "Play restarted or canceled the current camera preview")
        try await wait("Play did not receive the adopted route's positively displayed endpoint") { final[files[0]] != nil }
        try require(player.controller.state == .playing, "the adopted camera paused the new show attempt")
        player.stop()

        try await openShow(files, in: run)
        player.play()
        try await wait("the camera did not move before menu Pause") {
            view.isCinematicRouteInProgress && session.transform.scale > session.transform.fitScale * 1.05
        }
        let pausedVisit = session.cinematicVisit
        let pausedTransform = session.transform
        player.pause()
        try require(player.controller.state == .paused && !player.controller.hasPendingWait,
                    "menu Pause left the camera show active")
        try await waitForShowIdle(run)
        try require(session.cinematicVisit == pausedVisit && session.transform == pausedTransform,
                    "menu Pause moved the photo or changed visits")
        player.stop()

        chooseSmartZoom(.off, on: run.owner)
        view.cinematicConfiguration.enabled = false
        view.photoTransitionConfiguration = .init()
        view.photoTransitionReduceMotionForBench = false
        try await openShow(files, in: run)
        player.play()
        try await wait("manual interruption had no pending interval") { player.controller.hasScheduledAdvance }
        let glyph = "\u{F703}"
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: run.window.windowNumber, context: nil,
                    characters: glyph, charactersIgnoringModifiers: glyph, isARepeat: false, keyCode: 124) else {
            throw Failure(description: "cannot create next photo key")
        }
        let inputStart = ThreadCPU.milliseconds()
        run.window.sendEvent(event)
        let inputCPU = ThreadCPU.milliseconds() - inputStart
        try await wait("first manual key was swallowed") { session.cinematicVisit?.url == files[1] }
        try require(player.controller.state == .paused && !player.controller.hasScheduledAdvance,
                    "the manual key did not pause playback")
        try await Task.sleep(for: .milliseconds(1120))
        try require(session.playlist?.current == files[1], "the first manual key advanced twice")

        player.play()
        try await wait("explicit resume had no pending interval") { player.controller.hasScheduledAdvance }
        run.window.orderOut(nil)
        try await wait("hidden window did not pause or retained stale visibility") {
            player.controller.state == .paused && !run.window.isVisible
                && !run.window.occlusionState.contains(.visible)
        }
        try await bringShowWindowForward(run.window, view: view)
        try await waitForRestoredPhoto(run)
        try require(player.controller.state == .paused && !player.controller.hasScheduledAdvance,
                    "a visible window resumed without Play")
        player.play()
        try await wait("explicit Play after hiding had no scheduled advance") { player.controller.hasScheduledAdvance }

        let menu = NSMenu(title: "View")
        let imageStatus = menu.addItem(withTitle: "Image Status",
            action: #selector(ViewerWindowController.toggleStatsBar(_:)), keyEquivalent: "")
        imageStatus.target = run.owner
        menu.performActionForItem(at: 0)
        try require(player.controller.state == .paused && !player.controller.hasPendingWait,
                    "a direct native menu action did not pause the slideshow")
        print("native View menu paused before forwarding Image Status")

        player.play()
        try await wait("explicit Play after menu action had no scheduled advance") { player.controller.hasScheduledAdvance }
        player.pause()
        try require(player.controller.state == .paused && !player.controller.hasScheduledAdvance,
                    "menu Pause left a scheduled advance")
        player.stop()
        try require(player.controller.state == .stopped, "menu Stop did not clear playback")
        try await waitForShowIdle(run)

        if fixtures.count == 4 {
            try await openShow([files[0], fixtures[3], files[2]], in: run)
            player.play()
            try await wait("excluded file did not pause the show") { player.controller.state == .paused }
            try require(session.playlist?.current == files[0], "the slide show selected or skipped an excluded PDF")
            player.stop()
        }
        let invalid = FileManager.default.temporaryDirectory.appendingPathComponent("Loupe-\(UUID()).jpg")
        defer { try? FileManager.default.removeItem(at: invalid) }
        try await Task.detached(priority: .utility) { try Data([0, 1, 2]).write(to: invalid) }.value
        run.owner.hideBenchStrip()
        try await openShow([files[0], invalid, files[2]], in: run)
        player.play()
        try await wait("a newly failing photo did not pause the show") { player.controller.state == .paused }
        let pausedOnError = session.playlist?.current
        try require((pausedOnError == invalid || pausedOnError == files[0]) && !player.controller.hasPendingWait,
                    "the show skipped the failing adjacent photo")
        print(pausedOnError == invalid ? "adjacent error paused after decoding" : "known adjacent error paused before selection")
        player.stop()
        try await waitForShowIdle(run)
        print(String(format: "manual step + pause %.3f ms CPU, one step, explicit resume, hidden window, last photo, error and Stop", inputCPU))
    }

    private static func exerciseSoak(_ directory: URL) async throws {
        let files = try await Task.detached(priority: .utility) {
            try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]).filter { ["jpg", "jpeg", "png", "jxl"].contains($0.pathExtension.lowercased()) }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        }.value
        try require(files.count == 61 && Set(files).count == 61, "soak requires 61 distinct still photo paths")
        let run = try await makeShowWindow()
        defer { run.player.stop(); run.window.close() }
        let player = run.player
        chooseSmartZoom(.off, on: run.owner)
        run.view.cinematicConfiguration.enabled = false
        run.view.photoTransitionConfiguration = .init()
        player.controller.minimumDwell = 30
        try await openShow(files, in: run)
        var count = 0, invalidReceipt = false
        var first: CFTimeInterval?, last: CFTimeInterval?
        var shortest = CFTimeInterval.infinity
        player.controller.onAcceptedPresentation = { receipt, time in
            guard receipt.kind == .first, files.indices.contains(count), files[count] == receipt.visit.url else {
                invalidReceipt = true
                return
            }
            if first == nil { first = time }
            if let last { shortest = min(shortest, time - last) }
            last = time
            count += 1
            if count == 1 || count.isMultiple(of: 2) || count == files.count {
                print(String(format: "soak positive photo %d / %d at %.3f s", count, files.count, time - (first ?? time)))
                fflush(nil)
            }
        }
        let deadline = ContinuousClock.now + .seconds(1_950)
        player.play()
        try require(player.controller.state == .playing, "soak did not start")
        while player.controller.state == .playing && !invalidReceipt {
            try require(ContinuousClock.now < deadline, "soak did not naturally reach the end")
            try await Task.sleep(for: .seconds(1))
        }
        try require(player.controller.state == .stopped && !invalidReceipt && count == files.count &&
                    run.session.playlist?.current == files.last, "soak paused, skipped, or wrapped")
        guard let first, let last else { throw Failure(description: "soak has no actual presentation timestamps") }
        try require(last - first >= 1_800 && shortest >= 30, "soak shortened a real dwell or elapsed less than 30 minutes")
        try await waitForShowIdle(run)
        try await Task.sleep(for: .seconds(1))
        try require(count == files.count && player.controller.state == .stopped &&
                    run.view.isPausedForPhotoTransitionBench && !player.controller.hasPendingWait, "activity returned after Stop")
        print(String(format: "soak elapsed %.3f s, shortest actual photo interval %.3f s, natural stop idle", last - first, shortest))
    }

    @MainActor private final class ManualShowClock {
        var now: CFTimeInterval = 100
        private(set) var sleeps: [(CFTimeInterval, CheckedContinuation<Void, Never>)] = []

        var adapter: PhotoShowController.Clock {
            .init(now: { self.now }, sleep: { deadline in
                if self.now >= deadline { return }
                // Deliberately ignore task cancellation until the test advances time, like a queued wake.
                await withCheckedContinuation { self.sleeps.append((deadline, $0)) }
            })
        }

        func advance(to next: CFTimeInterval) {
            now = next
            let ready = sleeps.filter { $0.0 <= next }
            sleeps.removeAll { $0.0 <= next }
            for (_, wake) in ready { wake.resume() }
        }
    }

    private static func exerciseShowClock() async throws {
        let clock = ManualShowClock()
        let player = PhotoShowController(clock: clock.adapter)
        defer { player.stop(); clock.advance(to: .greatestFiniteMagnitude) }
        let image = NSObject()
        let a = CinematicController.Visit(navigation: 10, url: URL(fileURLWithPath: "/one.jpg"), source: nil,
                                         image: ObjectIdentifier(image), revision: 1, appliesOrientation: true)
        let b = CinematicController.Visit(navigation: 11, url: URL(fileURLWithPath: "/two.jpg"), source: nil,
                                         image: ObjectIdentifier(image), revision: 1, appliesOrientation: true)
        let view = ViewTransform(imageSize: CGSize(width: 40, height: 40), viewSize: CGSize(width: 20, height: 20))
        var camera = false
        var steps = 0
        var receipts: [PhotoShowController.Receipt] = []
        player.onRequestPresentation = { receipts.append($0) }
        player.onStartCurrentCamera = { _ in camera }
        player.onAdvance = {
            steps += 1
            if steps == 2 { return .end }
            player.update(.init(navigation: b.navigation, visit: nil, eligible: true, cameraExpected: false))
            return .advanced
        }
        player.update(.init(navigation: a.navigation, visit: nil, eligible: true, cameraExpected: false))
        player.play()
        clock.advance(to: 102)
        try require(player.state == .playing && receipts.isEmpty && !player.hasScheduledAdvance,
                    "the timer started during decode")
        player.update(.init(navigation: a.navigation, visit: a, eligible: true, cameraExpected: false))
        guard let old = receipts.last else { throw Failure(description: "missing initial receipt") }
        player.presented(102, for: old)
        try await wait("fake clock did not receive the first deadline") { clock.sleeps.contains { $0.0 == 105 } }
        clock.advance(to: 104.999)
        player.pause()
        clock.advance(to: 105)
        await Task.yield()
        try require(steps == 0 && player.state == .paused && !player.hasScheduledAdvance,
                    "a canceled same-tick wake advanced the photo")

        camera = true
        player.play()
        guard let restarted = receipts.last else { throw Failure(description: "missing renewed first receipt") }
        try require(old.attempt != restarted.attempt && old.visit == restarted.visit, "Play reused the earlier attempt")
        player.presented(102, for: old)
        try require(!player.hasScheduledAdvance, "an old attempt started a timer")
        player.presented(105, for: restarted)
        clock.advance(to: 110)
        try require(!player.hasScheduledAdvance && steps == 0, "a camera awaiting completion advanced")
        player.cameraResolved(a, outcome: .settled, transform: view)
        guard let final = receipts.last else { throw Failure(description: "missing terminal receipt") }
        try require(final.kind == .final && final.expectedTransform == view && steps == 0,
                    "camera completion substituted for actually displaying its endpoint")
        player.presented(110, for: final)
        try await wait("positive final drawable did not release an expired dwell") { steps == 1 }
        try require(!player.hasScheduledAdvance, "an automatic selection started the next dwell before decode")
        player.update(.init(navigation: b.navigation, visit: b, eligible: true, cameraExpected: false))
        guard let next = receipts.last else { throw Failure(description: "missing adjacent photo receipt") }
        player.presented(110, for: restarted)
        try require(!player.hasScheduledAdvance, "the previous visit started the next timer")
        clock.advance(to: 112)
        player.presented(112, for: next)
        try await wait("second deadline missing") { clock.sleeps.contains { $0.0 == 115 } }
        clock.advance(to: 115)
        try await wait("show did not stop at the end of the deterministic sequence") { player.state == .stopped }
        try require(steps == 2 && !player.hasPendingWait, "deterministic Stop left a wait")

        player.play()
        try await wait("first receipt watchdog did not arm") { clock.sleeps.contains { $0.0 == 135 } }
        clock.advance(to: 135)
        try await wait("missing actual presentation did not pause playback") { player.state == .paused }
        try require(!player.hasPendingWait && steps == 2, "receipt timeout advanced or left a wake")

        player.play()
        guard let lastStart = receipts.last else { throw Failure(description: "missing initial drawable after timeout") }
        player.presented(135, for: lastStart)
        player.cameraResolved(b, outcome: .settled, transform: view)
        try await wait("terminal receipt watchdog did not arm") { clock.sleeps.contains { $0.0 == 155 } }
        clock.advance(to: 155)
        try await wait("missing terminal drawable did not pause playback") { player.state == .paused }
        try require(!player.hasPendingWait && steps == 2, "terminal timeout advanced or left a wake")
    }

    private struct PresentedTransform: Sendable {
        var transform: ViewTransform
        var time: CFTimeInterval
    }

    @MainActor private final class Proof {
        let transforms = OSAllocatedUnfairLock(initialState: [PresentedTransform]())
        let useRendererReceipt: Bool
        weak var session: ViewerSession?
        var appearance: CinematicController.AppearanceRequest?
        var firstFitTime: CFTimeInterval?
        var redraw: (() -> Void)?
        private var retryBudget = 0

        init(session: ViewerSession, useRendererReceipt: Bool) {
            self.session = session
            self.useRendererReceipt = useRendererReceipt
        }

        func requested(_ request: CinematicController.AppearanceRequest) {
            appearance = request
            firstFitTime = nil
            retryBudget = 3
        }

        func observed(_ frame: RenderLoop.PhotoBenchFrame, _ outcome: PhotoTransitionPresentation.Outcome) {
            guard let request = appearance, request.visit.url == frame.owner, session?.cinematicVisit == request.visit,
                  frame.encodedAt >= request.requestedAt, frame.visible, frame.fraction == nil else { return }
            if case .skipped = outcome {
                if !useRendererReceipt, retryBudget > 0, session?.transform == request.fit {
                    retryBudget -= 1
                    redraw?()
                }
                return
            }
            guard case .presented(let time) = outcome,
                  transforms.withLock({ $0.contains { $0.time == time && $0.transform == request.fit } }) else { return }
            appearance = nil
            firstFitTime = time
            if !useRendererReceipt { request.presented(time) }
        }
    }

    private static func exercise(_ files: [URL], useRendererReceipt: Bool) async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        Settings.shared.reloadInBackground()
        await Settings.shared.waitForFileWork()
        let reader = FileReader(threads: 1)
        let cache = ImageCache(loader: MetalPyramidLoader(), reader: reader)
        let thumbs = ThumbnailStore(directory: nil, reader: reader, thumbSize: 320, limitBytes: 0)
        let controller = ViewerWindowController(cache: cache, thumbnails: thumbs, thumbnailsReady: nil,
            positions: FolderPositions(database: nil), folderSettings: FolderSettings(database: nil), recent: nil)
        guard let window = controller.window else { throw Failure(description: "viewer window unavailable") }
        let view = controller.viewerView, session = controller.session
        defer { window.close() }
        if (CommandLine.arguments.contains("--cadence-probe") || CommandLine.arguments.contains("--motion-probe")), let screen = NSScreen.main {
            window.setContentSize(NSSize(width: screen.visibleFrame.width * 0.8, height: screen.visibleFrame.height * 0.8))
        } else { window.setContentSize(NSSize(width: 940, height: 660)) }
        window.level = .floating
        window.collectionBehavior.insert(.canJoinAllSpaces)
        window.center()
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        window.contentView?.layoutSubtreeIfNeeded()
        CATransaction.flush()
        _ = window.makeFirstResponder(view)
        session.setActivity(active: true, visible: true, lastActive: 1)
        try await wait("viewer window is not foreground") {
            window.isKeyWindow && window.occlusionState.contains(.visible)
        }
        let originalRules = session.zoomRules
        var carriesOrdinaryPosition = false
        session.zoomRules = { url in
            var rules = originalRules(url)
            rules.chain = [.face, .object]
            rules.subjectSize = 0.7
            rules.composition = CompositionOptions()
            rules.composition.maxZoom = 4
            rules.composition.protectionScope = .selected
            if carriesOrdinaryPosition {
                rules.keep = false
                rules.pan = .keep
                rules.defaultMode = .actual(1.4)
            }
            return rules
        }
        let boxes = SubjectBoxes(faces: [CGRect(x: 0.18, y: 0.36, width: 0.16, height: 0.24)], people: [],
                                objects: [CGRect(x: 0.66, y: 0.52, width: 0.18, height: 0.18)], saliency: [])
        let noBoxes = SubjectBoxes(faces: [], people: [], objects: [], saliency: [])
        var cached: SubjectBoxes? = boxes
        session.subjectBoxes = { _ in cached }
        view.onSubjectZoom = { _ in }
        var asked: (CinematicController.Visit, Bool)?
        view.onCinematicSubjectsRequested = { asked = ($0, $1) }
        var resolution: (CinematicController.Visit, CinematicController.Outcome)?
        var resolutionCount = 0
        view.onCinematicRouteResolved = {
            resolution = ($0, $1)
            resolutionCount += 1
        }
        let proof = Proof(session: session, useRendererReceipt: useRendererReceipt)
        proof.redraw = { [weak view] in view?.setTransparency(TransparencySettings(config: Settings.shared.config)) }
        let transforms = proof.transforms
        view.setCinematicBenchTransformPresentation { transform, _, time in
            guard time > 0 else { return }
            transforms.withLock {
                if $0.count == 256 { $0.removeFirst() }
                $0.append(.init(transform: transform, time: time))
            }
        }
        view.onCinematicAppearanceRequested = { proof.requested($0) }
        view.setPhotoTransitionBenchPresentation { [weak proof] frame, outcome in
            guard frame.visible, frame.fraction == nil else { return }
            Task { @MainActor in proof?.observed(frame, outcome) }
        }
        view.photoTransitionConfiguration = .init()
        view.photoTransitionReduceMotionForBench = false
        view.cinematicConfiguration = .init(enabled: true, movementMS: 300, pauseMS: 100,
                                            maximumFitScale: 2, intensity: 1)
        let smartZoom = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        smartZoom.identifier = .init("smart-zoom|smart-zoom|frame")
        controller.chooseSmartZoom(smartZoom)
        try require(session.smartZoom.mode == .frame, "Auto SmartZoom did not activate")
        session.openSource(files, current: files[0])
        try await wait("initial photo did not load") { session.cinematicVisit?.url == files[0] }

        if CommandLine.arguments.contains("--cadence-probe") {
            try await exerciseCadence(view, session: session, window: window, reader: reader, thumbs: thumbs, file: files[0])
            return
        }
        if CommandLine.arguments.contains("--motion-probe") {
            try await exerciseViewerMotion(view, session: session, window: window)
            return
        }

        if CommandLine.arguments.contains("--space-loss") {
            window.level = .normal
            window.collectionBehavior.remove(.canJoinAllSpaces)
            window.collectionBehavior.insert(.fullScreenPrimary)
            window.toggleFullScreen(nil)
            try await Task.sleep(for: .seconds(1.3))
            try require(window.styleMask.contains(.fullScreen), "full screen unavailable")
            view.cinematicConfiguration = .init(enabled: true, movementMS: 2000, pauseMS: 100, maximumFitScale: 2, intensity: 1)
            for n in 0..<3 {
                view.photoTransitionConfiguration = .init(style: n == 0 ? .instant : .opticalFlowSmooth, durationMS: 400)
                view.cancelPhotoTransition()
                session.transform = session.transform.withMode(.fit)
                try await Task.sleep(for: .milliseconds(160))
                let start = session.transform
                try require(view.previewCinematicRoute(), "no preview")
                try await wait("motion") { session.transform != start && view.isCinematicRouteInProgress }
                try await Task.sleep(for: .milliseconds(150))
                try require(view.isCinematicRouteInProgress, "camera stopped before hide")
                NSApp.hide(nil)
                try await Task.sleep(for: .milliseconds(1100))
                try require(!window.occlusionState.contains(.visible), "viewer was never hidden")
                try require(!view.isCinematicRouteInProgress && view.isCinematicDisplayDriverIdle, "motion continued")
                NSApp.unhide(nil)
                app.activate(ignoringOtherApps: true)
                try await wait("return") { window.isKeyWindow && window.occlusionState.contains(.visible) }
                try await Task.sleep(for: .milliseconds(650))
            }
            window.toggleFullScreen(nil)
            try await Task.sleep(for: .seconds(1))
            return
        }
        if CommandLine.arguments.contains("--cached-input") {
            view.photoTransitionConfiguration = .init(style: .opticalFlowSmooth, durationMS: 600)
            view.cinematicConfiguration = .init(enabled: true, movementMS: 300, pauseMS: 0,
                                                maximumFitScale: 2, intensity: 1)
            func step(_ next: Bool, wheel: Bool) throws {
                if wheel {
                    guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .line,
                                           wheelCount: 1, wheel1: next ? -1 : 1, wheel2: 0, wheel3: 0)
                    else { throw Failure(description: "missing wheel") }
                    cg.flags = []
                    guard let event = NSEvent(cgEvent: cg) else { throw Failure(description: "missing event") }
                    view.scrollWheel(with: event)
                } else {
                    let glyph = next ? "\u{F703}" : "\u{F702}"
                    guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                        characters: glyph, charactersIgnoringModifiers: glyph, isARepeat: false, keyCode: next ? 124 : 123)
                    else { throw Failure(description: "missing arrow") }
                    window.sendEvent(event)
                }
            }
            // Simulate a lost drawable while switching. A new request must belong to the same visit.
            var successfulSteps = 0
            var missed = false
            view.onCinematicAppearanceRequested = { request in
                proof.requested(request)
                if !missed {
                    missed = true
                    Task { @MainActor in request.presented(nil) }
                }
            }
            try await Task.sleep(for: .milliseconds(350))
            for wheel in [false, true] {
                for next in [true, false] {
                    resolution = nil
                    try step(next, wheel: wheel)
                    let url = files[next ? 1 : 0]
                    try await wait("step missing") { session.cinematicVisit?.url == url }
                    if wheel {
                        // Horizontal noise on a notched wheel does not request another photo.
                        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .line,
                            wheelCount: 2, wheel1: 0, wheel2: 1, wheel3: 0),
                            let noise = NSEvent(cgEvent: cg) else { throw Failure(description: "missing wheel tail") }
                        view.scrollWheel(with: noise)
                    }
                    try await wait("no camera resolution") { resolution?.0.url == url || !view.isCinematicRouteInProgress }
                    print("wheel \(wheel) forward \(next) key \(window.isKeyWindow) result \(String(describing: resolution?.1)) zoom \(session.transform.scale/session.transform.fitScale)")
                    if resolution?.1 == .settled { successfulSteps += 1 }
                    try await Task.sleep(for: .milliseconds(300))
                }
            }
            try require(successfulSteps == 4, "cached input did not settle")
            return
        }
        if CommandLine.arguments.contains("--round-trip") {
            view.cinematicConfiguration = .init(enabled: true, movementMS: 240, pauseMS: 0, maximumFitScale: 2, intensity: 1)
            try await Task.sleep(for: .milliseconds(320))
            for (key, index) in [(KeyAction.next, 1), (.previous, 0), (.next, 1)] {
                resolution = nil
                view.debugPerform(key)
                try await wait("cached round trip skipped Cinema on step \(key)") { resolution?.0.url == files[index] }
                try require(resolution?.1 == .settled, "cached round trip ended with \(String(describing: resolution?.1))")
            }
            cached = nil
            resolution = nil
            asked = nil
            view.debugPerform(.previous)
            try await wait("cold return never requested detection") { asked?.0.url == files[0] }
            try await wait("cold return did not release its camera") { resolution?.1 == .staticFrame }
            cached = boxes
            guard let cold = asked?.0 else { throw Failure(description: "lost cold visit") }
            view.cinematicSubjectsArrived(for: cold, boxes: boxes)
            view.subjectsArrived(for: files[0], boxes: boxes)
            let lateFramed = (session.zoomTarget ?? session.transform).scale > session.transform.fitScale
            print("late SmartZoom after camera timeout \(lateFramed)")
            resolution = nil
            view.debugPerform(.next)
            try await wait("rapid pair first photo missing") { session.cinematicVisit?.url == files[1] }
            view.debugPerform(.previous)
            try await wait("rapid pair last photo missing") { session.cinematicVisit?.url == files[0] }
            try await wait("camera did not resume on the last photo") { resolution?.0.url == files[0] && resolution?.1 == .settled }
            try require(lateFramed, "late SmartZoom lost the final photo")
            view.cinematicConfiguration.enabled = false
            for (key, index) in [(KeyAction.next, 1), (.previous, 0)] {
                view.debugPerform(key)
                try await wait("SmartZoom did not frame cached return") {
                    session.cinematicVisit?.url == files[index] && session.transform.scale > session.transform.fitScale
                }
            }
            print("Cinema reversal and cached SmartZoom round trip passed")
            return
        }

        func preview() throws -> Double {
            resolution = nil
            asked = nil
            let started = ThreadCPU.milliseconds()
            try require(view.previewCinematicRoute(), "one-route preview was unavailable")
            return ThreadCPU.milliseconds() - started
        }

        let ordinary = session.currentViewText
        let startingView = session.transform
        let previewCPU = try preview()
        try await wait("two-stop preview did not settle") { resolution?.1 == .settled }
        let finished = session.transform
        guard let fitAt = proof.firstFitTime else { throw Failure(description: "no positive centred Fit frame") }
        let afterFit = transforms.withLock { $0.filter { $0.time > fitAt } }
        try require(afterFit.contains { $0.transform.scale > $0.transform.fitScale }, "no positive zoom frames")
        try require(afterFit.contains { $0.transform.center.x > 0.5 } && finished.center.x < 0.5,
                    "camera route: start \(startingView.center.x), max \(afterFit.map { $0.transform.center.x }.max() ?? -1), finish \(finished.center.x)")
        try require(session.currentViewText == ordinary, "camera overwrote the ordinary saved view")
        try await wait("display driver stayed awake after finishing") { view.isCinematicDisplayDriverIdle }

        cached = nil
        session.transform = startingView
        _ = try preview()
        try await wait("urgent request or full frame missing") { asked?.1 == true && proof.firstFitTime != nil }
        guard let late = asked?.0 else { throw Failure(description: "missing tagged late request") }
        try await Task.sleep(for: .milliseconds(600))
        view.cinematicSubjectsArrived(for: late, boxes: boxes)
        try await wait("late preview did not settle") { resolution?.1 == .settled }
        try require(finished == session.transform, "late boxes changed the route endpoint")

        cached = boxes
        _ = try preview()
        try await wait("preview did not start moving") { session.transform.scale > session.transform.fitScale * 1.05 }
        let grabbed = session.transform
        guard let press = NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 240, y: 240),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else {
            throw Failure(description: "cannot generate mouse press")
        }
        view.mouseDown(with: press)
        try require(resolution?.1 == .cancelled && session.transform == grabbed, "mouse press jumped to another transform")
        try await Task.sleep(for: .milliseconds(350))
        try require(session.transform == grabbed && view.isCinematicDisplayDriverIdle, "camera continued after the press")
        if let release = NSEvent.mouseEvent(with: .leftMouseUp, location: press.locationInWindow, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 2, clickCount: 1, pressure: 0) { view.mouseUp(with: release) }

        controller.configureBenchStrip(mode: .over, coverage: false)
        controller.showBenchStrip()
        func filmstrip(in pane: NSView) -> FilmstripView? {
            if let strip = pane as? FilmstripView { return strip }
            return pane.subviews.lazy.compactMap { filmstrip(in: $0) }.first
        }
        guard let strip = window.contentView.flatMap({ filmstrip(in: $0) }) else {
            throw Failure(description: "window filmstrip unavailable")
        }
        try await wait("window filmstrip did not show") { strip.acceptsMouse && !strip.isHidden }
        func stripScroll(_ phase: CGScrollPhase, horizontal: Int32) throws -> NSEvent {
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                   wheelCount: 2, wheel1: 0, wheel2: horizontal, wheel3: 0) else {
                throw Failure(description: "cannot generate precise filmstrip scroll")
            }
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
            guard let event = NSEvent(cgEvent: cg), event.hasPreciseScrollingDeltas else {
                throw Failure(description: "expected a precise AppKit scroll")
            }
            return event
        }
        _ = try preview()
        try await wait("camera did not move before filmstrip input") {
            session.transform.scale > session.transform.fitScale * 1.05
        }
        let beforeScroll = session.transform
        let scrollVisit = session.cinematicVisit
        let beforeScrollResolutions = resolutionCount
        strip.scrollWheel(with: try stripScroll(.began, horizontal: 1))
        strip.scrollWheel(with: try stripScroll(.ended, horizontal: 0))
        try require(resolution?.1 == .cancelled && resolutionCount == beforeScrollResolutions + 1,
                    "filmstrip input did not cancel exactly one camera route")
        try await Task.sleep(for: .milliseconds(350))
        try require(session.cinematicVisit == scrollVisit && session.transform == beforeScroll
                    && !view.isCinematicRouteInProgress && view.isCinematicDisplayDriverIdle,
                    "index-preserving filmstrip scroll changed the photo or left a camera route running")

        cached = noBoxes
        let beforeEmpty = session.transform
        _ = try preview()
        try await wait("no-subject preview did not stay static") { resolution?.1 == .staticFrame }
        try require(proof.firstFitTime != nil && session.transform == beforeEmpty && view.isCinematicDisplayDriverIdle,
                    "no-subject starting frame was absent or moved")
        cached = boxes
        view.photoTransitionReduceMotionForBench = true
        _ = try preview()
        try await wait("Reduce Motion did not resolve statically") { resolution?.1 == .staticFrame }
        try require(session.transform.scale > session.transform.fitScale && view.isCinematicDisplayDriverIdle,
                    "static framing did not honor the selected group")
        view.photoTransitionReduceMotionForBench = false

        view.photoTransitionConfiguration = .init(style: .dissolve, durationMS: 1500)
        view.setTransparency(TransparencySettings(config: Settings.shared.config))
        try await Task.sleep(for: .milliseconds(160))
        var transitionResolvedAt: CFTimeInterval?
        view.onPhotoTransitionResolved = { _, presented in
            if presented { transitionResolvedAt = CACurrentMediaTime() }
        }
        resolution = nil
        let stepStarted = ThreadCPU.milliseconds()
        view.debugPerform(.next)
        let stepCPU = ThreadCPU.milliseconds() - stepStarted
        try await wait("deliberate photo step did not run its camera") {
            resolution?.0.url == files[1] && resolution?.1 == .settled
        }
        guard let transitionResolvedAt, let nextFitAt = proof.firstFitTime else {
            throw Failure(description: "no positive transition or incoming still frame")
        }
        let firstZoom = transforms.withLock {
            $0.first { $0.time > nextFitAt && $0.transform.scale > $0.transform.fitScale }
        }
        try require(firstZoom.map { $0.time > transitionResolvedAt } == true, "camera began before X2 positively finished")
        try await wait("final driver stayed active") { view.isCinematicDisplayDriverIdle }

        cached = nil
        let beforeLate = session.transform
        _ = try preview()
        try await wait("missing next-photo subject request") { asked?.0.url == files[1] && proof.firstFitTime != nil }
        if files.count == 2 {
            view.debugPerform(.next)
            try require(view.isCinematicRouteInProgress, "folder edge cancelled the pending camera")
        }
        view.cinematicSubjectsArrived(for: late, boxes: boxes)
        try require(view.isCinematicRouteInProgress && session.transform == beforeLate && view.isCinematicDisplayDriverIdle,
                    "old photo's late analysis started the camera")
        view.invalidateSmartZoomRequest()
        try require(resolution?.1 == .cancelled && view.isCinematicDisplayDriverIdle, "profile revision did not cancel pending camera")

        cached = boxes
        let savedBeforeReframe = session.currentViewText
        view.applySmartZoom(cycleGroup: true)
        try await wait("explicit target did not settle") { session.zoomTarget == nil && view.isCinematicDisplayDriverIdle }
        let savedExplicitTarget = session.currentViewText == SavedView(session.transform).text
            && session.currentViewText != savedBeforeReframe

        carriesOrdinaryPosition = true
        smartZoom.identifier = .init("smart-zoom|smart-zoom|pan")
        controller.chooseSmartZoom(smartZoom)
        try require(session.smartZoom.mode == .pan, "Pan-only SmartZoom did not activate")
        session.noteManualZoom()
        var ordinaryCarry = session.transform.withMode(.actual(1.4))
        ordinaryCarry.center = CGPoint(x: 0.39, y: 0.44)
        ordinaryCarry = ordinaryCarry.clamped
        session.transform = ordinaryCarry
        _ = try preview()
        try require(session.transform == ordinaryCarry, "camera jumped away from its ordinary starting transform")
        try await wait("camera did not leave the ordinary framing before the cut") {
            session.transform.mode != .fit && session.transform.center != ordinaryCarry.center
        }
        let cameraCentre = session.transform.center
        view.cinematicConfiguration.enabled = false
        view.photoTransitionConfiguration = .init()
        smartZoom.identifier = .init("smart-zoom|smart-zoom|off")
        controller.chooseSmartZoom(smartZoom)
        try require(!view.previewCinematicRoute(), "Manual unexpectedly enabled cinematic preview")
        view.debugPerform(.previous)
        try await wait("ordinary cut did not open the neighbouring photo") { session.cinematicVisit?.url == files[0] }
        let followedOrdinary = session.transform.center == ordinaryCarry.center
            && session.transform.center != cameraCentre && session.transform.mode == .actual(1.4)
            && session.currentViewText == SavedView(session.transform).text
        print("explicit target became the saved view \(savedExplicitTarget), cut carried the ordinary centre \(followedOrdinary)")
        try require(savedExplicitTarget && followedOrdinary,
                    "explicit reframe did not save its accepted target or the next photo inherited the camera centre")
        guard let workflow = window.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == "viewer.zoomSet" }) as? NSToolbarItemGroup,
              let action = workflow.action else { throw Failure(description: "missing viewer zoom switch") }
        func select(_ choice: ZoomWorkflow) {
            workflow.selectedIndex = choice.rawValue
            NSApp.sendAction(action, to: workflow.target, from: workflow)
        }
        select(.smart)
        try require(session.smartZoom.mode != .off && !view.cinematicConfiguration.enabled,
                    "SmartZoom left automatic playback enabled")
        select(.cinema)
        try require(session.smartZoom.mode == .frame && view.cinematicConfiguration.enabled && view.isCinematicRouteInProgress,
                    "Cinema did not immediately start Auto framing")
        select(.manual)
        try require(session.smartZoom.mode == .off && !view.isCinematicRouteInProgress, "manual did not stop Cinema")
        view.debugPerform(.toggleSmartZoom)
        try require(session.smartZoom.mode == .frame && view.isCinematicRouteInProgress, "power did not resume Cinema")
        select(.smart)
        try require(!view.isCinematicRouteInProgress && !view.cinematicConfiguration.enabled, "SmartZoom did not stop Cinema")
        print("Manual, SmartZoom, Cinema, power resume and folder edge passed")
        print(String(format: "camera preview %.3f ms CPU, camera photo step %.3f ms CPU", previewCPU, stepCPU))
        print("positive Fit, cached/late endpoint, static and Reduce Motion, saved view, press, filmstrip and profile cancellation, X2, stale visit, idle")
    }

    private static func exerciseCadence(_ view: ViewerView, session: ViewerSession, window: NSWindow,
                                        reader: FileReader, thumbs: ThumbnailStore, file: URL) async throws {
        struct Presented: Sendable {
            let transform: ViewTransform
            let input: Double
            let time: Double
        }
        let shown = OSAllocatedUnfairLock(initialState: [Presented]())
        let made = OSAllocatedUnfairLock(initialState: 0)
        var ticks: [(target: Double, cpu: Double)] = []
        var outcome: CinematicController.Outcome?
        let refresh = Double(window.screen?.maximumFramesPerSecond ?? 60)
        let period = 1 / refresh
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let copies = try await Task.detached(priority: .utility) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return try (0..<96).map { index in
                let url = folder.appendingPathComponent("photo-\(index).jpg", isDirectory: false)
                try FileManager.default.linkItem(at: file, to: url)
                return url
            }
        }.value
        let stamp = try await reader.stamp(file, priority: 0)
        let stamps = Dictionary(uniqueKeysWithValues: copies.map { ($0, stamp) })
        await thumbs.setOnThumbnail { _ in made.withLock { $0 += 1 } }
        view.setCinematicBenchTransformPresentation { transform, input, time in
            guard time > 0 else { return }
            shown.withLock { if $0.count < 4096 { $0.append(.init(transform: transform, input: input, time: time)) } }
        }
        view.cinematicBenchTick = { target, cpu in
            if ticks.count < 4096 { ticks.append((target, cpu)) }
        }
        view.onCinematicRouteResolved = { _, result in outcome = result }
        defer { view.cinematicBenchTick = nil; view.setCinematicBenchTransformPresentation(nil) }
        view.cinematicConfiguration = .init(enabled: true, closeUps: true, attention: true, style: .director,
                                              movementMS: 1400, pauseMS: 0, maximumFitScale: 2,
                                              intensity: 1, maximumStops: 1)
        try await wait("initial camera did not settle") { !view.isCinematicRouteInProgress }
        func stats(_ values: [Double]) -> String {
            let sorted = values.sorted()
            guard !sorted.isEmpty else { return "none" }
            return String(format: "%.2f/%.2f/%.2f", sorted[sorted.count / 2], sorted[sorted.count * 95 / 100], sorted.last!)
        }
        let manual = CommandLine.arguments.contains("--cadence-manual")
        let rounds = CommandLine.arguments.contains("--cadence-short") ? 4 : 8
        let backgroundStart = rounds / 2
        if manual { view.photoTransitionConfiguration = .init(style: .opticalFlowRaw, durationMS: 600) }
        for round in 0..<rounds {
            let background = round >= backgroundStart
            if !window.isKeyWindow { try await bringShowWindowForward(window, view: view) }
            var fit = session.transform.withMode(.fit)
            fit.center = CGPoint(x: 0.5, y: 0.5)
            session.transform = fit
            try await Task.sleep(for: .milliseconds(200))
            shown.withLock { $0.removeAll(keepingCapacity: true) }
            ticks.removeAll(keepingCapacity: true)
            outcome = nil
            var stalls: [(Double, Double)] = []
            let before = made.withLock { $0 }
            if manual {
                let previous = session.playlist?.current
                view.perform(.action(round.isMultiple(of: 2) ? .next : .previous), at: CACurrentMediaTime(), fresh: true)
                try await wait("manual camera did not begin") {
                    session.cinematicVisit?.url != previous && view.isCinematicRouteInProgress
                }
            } else { try require(view.previewCinematicRoute(), "cadence preview rejected") }
            try await wait("camera did not start its moving leg") { !view.isCinematicDisplayDriverIdle }
            if background {
                let offset = (round - backgroundStart) * 24
                let batch = Array(copies[offset..<offset + 24])
                _ = await thumbs.setRequest(window: 98765,
                    ThumbnailRequest(files: batch, current: -1, visible: Array(batch.indices), isKey: false, isHome: true),
                    stamps: stamps.filter { batch.contains($0.key) })
            }
            if CommandLine.arguments.contains("--cadence-stall"), background {
                // Diagnostic-only main-queue stalls to check that the render clock
                // continues presenting the moving camera during unrelated UI work.
                for _ in 0..<2 {
                    try await Task.sleep(for: .milliseconds(260))
                    let start = CACurrentMediaTime()
                    usleep(45_000)
                    stalls.append((start, CACurrentMediaTime()))
                }
            }
            try await wait("cadence route did not settle") { !view.isCinematicRouteInProgress }
            try await Task.sleep(for: .milliseconds(100))
            let frames = shown.withLock { $0.sorted { $0.time < $1.time } }
            let end = session.transform
            try require(outcome == .settled, "camera finished with \(String(describing: outcome)), key \(window.isKeyWindow), visible \(window.occlusionState.contains(.visible))")
            try require(end != fit && ticks.count > 5, "no moving camera in cadence probe")
            let firstTick = ticks[0].target, lastTick = ticks[ticks.count - 1].target
            let moving = frames.filter { $0.time >= firstTick && $0.time <= lastTick && $0.transform != fit && $0.transform != end }
            guard moving.count > 5 else {
                throw Failure(description: "no presented camera movement")
            }
            let gaps = zip(moving, moving.dropFirst()).map { $1.time - $0.time }
            let inputGaps = zip(ticks, ticks.dropFirst()).map { $1.target - $0.target }
            let phase = zip(moving, moving.dropFirst()).map { abs(($1.input - $0.input) - ($1.time - $0.time)) * 1000 }
            if !CommandLine.arguments.contains("--cadence-main-clock") {
                for (start, end) in stalls {
                    try require(moving.contains { $0.input > start && $0.input < end && $0.time > start && $0.time < end },
                                "camera failed to sample and present during a main-queue stall")
                }
            }
            print("CADENCE", background ? "thumbs" : "quiet", "round", round,
                  "refresh", refresh, "ticks", ticks.count, "presented", moving.count,
                  "mainCPU", stats(ticks.map(\.cpu)), "tickGaps", stats(inputGaps.map { $0 * 1000 }),
                  "gaps", stats(gaps.map { $0 * 1000 }), "late", gaps.filter { $0 > period * 1.5 }.count,
                  "phase", stats(phase), "thumbs", made.withLock { $0 } - before)
            fflush(nil)
        }
        _ = await thumbs.setRequest(window: 98765, nil, stamps: [:])
    }

    private static func exerciseViewerMotion(_ view: ViewerView, session: ViewerSession, window: NSWindow) async throws {
        struct Presentation: Sendable { let transform: ViewTransform; let sampled: Double; let shown: Double }
        let frames = OSAllocatedUnfairLock(initialState: [Presentation]())
        view.cinematicConfiguration.enabled = false
        view.cancelPhotoTransition()
        view.setUpscaleVisibility(true, active: true)
        view.setCinematicBenchTransformPresentation { transform, sampled, shown in
            guard shown > 0 else { return }
            frames.withLock { if $0.count < 4096 { $0.append(.init(transform: transform, sampled: sampled, shown: shown)) } }
        }
        defer { view.setCinematicBenchTransformPresentation(nil) }
        try require(Settings.shared.config.zoomAnimationMilliseconds >= 400, "motion probe needs zoom-animation of at least 400 ms")

        func measure(_ name: String, start: () -> Void) async throws {
            if !window.isKeyWindow { try await bringShowWindowForward(window, view: view) }
            try await Task.sleep(for: .milliseconds(100))
            frames.withLock { $0.removeAll(keepingCapacity: true) }
            start()
            try await wait("\(name) did not animate") { !view.isCinematicDisplayDriverIdle }
            try await Task.sleep(for: .milliseconds(100))
            let stalledAt = CACurrentMediaTime()
            usleep(45_000)
            let resumedAt = CACurrentMediaTime()
            try await wait("\(name) remained active") { view.isCinematicDisplayDriverIdle }
            try await Task.sleep(for: .milliseconds(100))
            let records = frames.withLock { $0.sorted { $0.shown < $1.shown } }
            let during = records.filter { $0.sampled > stalledAt && $0.sampled < resumedAt && $0.shown < resumedAt }
            try require(window.isKeyWindow && !during.isEmpty, "\(name) failed to present during the main-queue delay")
            try require(session.transform.offset == .zero && session.transform.stretch == nil, "\(name) left a stretch")
            print("MOTION", name, "frames", records.count, "during main stall", during.count, "scale", session.transform.scale)
            fflush(nil)
        }

        session.transform = session.transform.withMode(.fit)
        try await measure("zoom") { view.setManualZoom(percent: 150) }
        try require(abs(session.transform.scale - 1.5) < 1e-8, "zoom endpoint changed")
        var centred = session.transform
        centred.center = CGPoint(x: 0.5, y: 0.5)
        session.transform = centred
        try await measure("pan-coast") { view.debugRelease(velocity: CGVector(dx: 900, dy: -250)) }
        try require(session.transform.center != centred.center, "pan coast did not move")
        var edge = session.transform
        edge.center = CGPoint(x: 0, y: 0.5)
        session.transform = edge.clamped
        view.debugDrag(by: CGVector(dx: 400, dy: 0))
        try await measure("edge-spring") { view.debugRelease(velocity: .zero) }
        session.transform = session.transform.withMode(.actual(0.75))
        try await measure("zoom-coast") { view.debugZoomRelease(velocity: 1, stops: [.percent(100)]) }
        try require(abs(session.transform.scale - 1) < 1e-8, "zoom coast missed its detent")

        view.debugRelease(velocity: CGVector(dx: -850, dy: 200))
        try await wait("handoff coast did not start") { !view.isCinematicDisplayDriverIdle }
        try await Task.sleep(for: .milliseconds(100))
        view.setManualZoom(percent: 125)
        try await wait("handoff zoom did not settle") { view.isCinematicDisplayDriverIdle }
        let settled = session.transform
        try await Task.sleep(for: .milliseconds(200))
        try require(abs(settled.scale - 1.25) < 1e-8 && session.transform == settled,
                    "an interrupted coast changed the replacement zoom")

        view.setManualZoom(percent: 150)
        try await wait("visibility test did not start") { !view.isCinematicDisplayDriverIdle }
        view.setUpscaleVisibility(false, active: false)
        try require(view.isCinematicDisplayDriverIdle && abs(session.transform.scale - 1.5) < 1e-8,
                    "hiding the window left a zoom flight alive")
        view.setUpscaleVisibility(true, active: true)
        view.setManualZoom(percent: 125)
        try await wait("grid zoom did not start") { !view.isCinematicDisplayDriverIdle }
        view.browser62(true)
        try require(view.isCinematicDisplayDriverIdle && abs(session.transform.scale - 1.25) < 1e-8,
                    "covering the viewer with the grid left a zoom flight alive")
        view.browser62(false)
        view.debugRelease(velocity: CGVector(dx: -850, dy: 200))
        try await wait("grid coast did not start") { !view.isCinematicDisplayDriverIdle }
        view.browser62(true)
        let covered = session.transform
        try await Task.sleep(for: .milliseconds(150))
        try require(view.isCinematicDisplayDriverIdle && session.transform == covered,
                    "covering the viewer with the grid left a coast alive")
        view.browser62(false)
        print("MOTION handoff, visibility and grid cover PASS")
    }
}
#endif
