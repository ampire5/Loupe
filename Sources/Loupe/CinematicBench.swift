#if DEBUG
import AppKit
import Filmstrip
import LoupeCore
import LoupeRender
import os
import QuartzCore

@MainActor enum CinematicBench {
    private static let flag = "--cinematic-bench"
    static var wantsRun: Bool { CommandLine.arguments.contains(flag) }

    static func run() async -> Never {
        do {
            let arguments = CommandLine.arguments.drop(while: { $0 != flag }).dropFirst()
            let files = arguments.filter { !$0.hasPrefix("--") }.map { URL(fileURLWithPath: $0).standardizedFileURL }
            try require(files.count == 2, "pass two still photos")
            try await exercise(files, useRendererReceipt: arguments.contains("--use-renderer-receipt"))
            print("cinematic bench passed")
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

    private static func wait(_ message: String, until: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while !until() {
            try require(ContinuousClock.now < deadline, message)
            try await Task.sleep(for: .milliseconds(5))
        }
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
        window.setContentSize(NSSize(width: 940, height: 660))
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

        func preview() throws -> Double {
            resolution = nil
            asked = nil
            let started = ThreadCPU.milliseconds()
            try require(view.previewCinematicRoute(), "one-route preview was unavailable")
            return ThreadCPU.milliseconds() - started
        }

        let ordinary = session.currentViewText
        let previewCPU = try preview()
        try await wait("two-stop preview did not settle") { resolution?.1 == .settled }
        let finished = session.transform
        guard let fitAt = proof.firstFitTime else { throw Failure(description: "no positive centred Fit frame") }
        let afterFit = transforms.withLock { $0.filter { $0.time > fitAt } }
        try require(afterFit.contains { $0.transform.scale > $0.transform.fitScale }, "no positive zoom frames")
        try require(finished.center.x > 0.5, "distinct second group did not become the endpoint")
        try require(session.currentViewText == ordinary, "camera overwrote the ordinary saved view")
        try await wait("display driver stayed awake after finishing") { view.isCinematicDisplayDriverIdle }

        cached = nil
        _ = try preview()
        try await wait("urgent request or full frame missing") { asked?.1 == true && proof.firstFitTime != nil }
        guard let late = asked?.0 else { throw Failure(description: "missing tagged late request") }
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
        _ = try preview()
        try await wait("no-subject preview did not stay static") { resolution?.1 == .staticFrame }
        try require(proof.firstFitTime != nil && session.transform.mode == .fit && view.isCinematicDisplayDriverIdle,
                    "no-subject full frame was absent or moved")
        cached = boxes
        view.photoTransitionReduceMotionForBench = true
        _ = try preview()
        try await wait("Reduce Motion did not resolve statically") { resolution?.1 == .staticFrame }
        try require(session.transform.scale > session.transform.fitScale && view.isCinematicDisplayDriverIdle,
                    "static framing did not honor the selected group")
        view.photoTransitionReduceMotionForBench = false

        view.photoTransitionConfiguration = .init(style: .dissolve, durationMS: 90)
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
        _ = try preview()
        try await wait("missing next-photo subject request") { asked?.0.url == files[1] && proof.firstFitTime != nil }
        view.cinematicSubjectsArrived(for: late, boxes: boxes)
        try require(view.isCinematicRouteInProgress && session.transform.mode == .fit && view.isCinematicDisplayDriverIdle,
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
        print(String(format: "camera preview %.3f ms CPU, camera photo step %.3f ms CPU", previewCPU, stepCPU))
        print("positive Fit, cached/late endpoint, static and Reduce Motion, saved view, press, filmstrip and profile cancellation, X2, stale visit, idle")
    }
}
#endif
