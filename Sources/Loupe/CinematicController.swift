import Foundation
import LoupeCore
import QuartzCore

/// One immutable camera leg, shared by the main-thread route and the render clock.
/// Sampling on the presentation clock keeps the camera independent of UI delivery latency.
final class CinematicFlight: ViewerMotion {
    let owner: URL
    let presentation = ViewerMotionPresentation()
    let from: ViewTransform
    let to: ViewTransform
    let started: CFTimeInterval
    let move: CinematicMove

    init(owner: URL, from: ViewTransform, to: ViewTransform, started: CFTimeInterval, move: CinematicMove) {
        self.owner = owner
        self.from = from
        self.to = to
        self.started = started
        self.move = move
    }

    func isFinished(at time: CFTimeInterval) -> Bool { time - started >= move.duration }

    func frame(at time: CFTimeInterval) -> ViewTransform {
        move.frame(from: from, to: to, fraction: (time - started) / move.duration)
    }

    func sample(at time: CFTimeInterval) -> ViewerMotionSample {
        .init(transform: frame(at: time), finished: isFinished(at: time))
    }
}

/// One route owns the transform until a gesture takes over, the visit changes, or the route finishes.
@MainActor final class CinematicController {
    struct Configuration: Equatable, Sendable {
        var emphasis: CompositionOptions.Emphasis = .narrative
        var enabled = false
        var closeUps = false
        var attention = false
        var panOnly = false
        var preview = false
        var afterBurst = false
        var style = CinematicStyle.cinematic
        var ending = CinematicEnding.automatic
        var movementMS = 1_400
        var pauseMS = 300
        var maximumFitScale = 2.0
        var finalCrop = 0
        var intensity = 0.8
        var maximumStops = 4
        var transitionMS = 0
        var presentationTimeout: TimeInterval { StepGate.waitLimit + Double(transitionMS) / 1000 }
        // Allow a cold detector to finish while the same untouched visit is visible.
        var detectionTimeout: TimeInterval { maximumStops == 2 ? SubjectGlide.window : 2.0 }
    }

    struct Visit: Equatable, Sendable {
        let navigation: UInt64
        let url: URL
        let source: FileStamp?
        let image: ObjectIdentifier
        let revision: UInt64
        let appliesOrientation: Bool
    }

    enum Outcome: Equatable, Sendable {
        case settled
        case staticFrame
        case cancelled

        /// Route completion describes the applied transform. A slideshow still needs its display receipt.
        var needsTerminalPresentation: Bool { self != .cancelled }
    }

    final class AppearanceRequest: Sendable {
        let visit: Visit
        let fit: ViewTransform
        let requestedAt = CACurrentMediaTime()
        let presented: @MainActor @Sendable (CFTimeInterval?) -> Void

        init(visit: Visit, fit: ViewTransform, presented: @escaping @MainActor @Sendable (CFTimeInterval?) -> Void) {
            self.visit = visit
            self.fit = fit
            self.presented = presented
        }
    }

    private struct Route {
        let id: UInt64
        let visit: Visit
        let fit: ViewTransform
        var configuration: Configuration
        var transition: UInt64?
        var request: AppearanceRequest?
        var retriedAppearance = false
        var firstPresentation: CFTimeInterval?
        var targets: [ViewTransform]?
        var leg: CinematicFlight?
        var targetIndex = 0
        var timing: [CinematicPlan.Timing] = []
        var beat: CinematicPlan.Timing {
            timing.indices.contains(targetIndex) ? timing[targetIndex] : .init()
        }
    }

    private var sequence: UInt64 = 0
    var onTransportChange: (() -> Void)?
    private var route: Route? {
        didSet {
            if route?.id != oldValue?.id || route?.leg !== oldValue?.leg {
                pauseClock = nil
                onTransportChange?()
            }
        }
    }
    private var pauseClock: (start: Double, span: Double)?
    func readout(at now: Double) -> MontageReadout {
        if let flight {
            return .init(playing: true, panels: 1, elapsed: now - flight.started, span: flight.move.duration, advancing: true)
        }
        if let pauseClock, route != nil {
            return .init(playing: true, panels: 1, elapsed: now - pauseClock.start, span: pauseClock.span, advancing: true)
        }
        return .init(playing: route != nil, panels: 1)
    }
    // At most one one-shot wait for an appearance, late subjects, or the pause at the first composition.
    private var wait: Task<Void, Never>?
    var onTransform: ((ViewTransform) -> Void)?
    var onFrames: ((CinematicFlight, Bool) -> Void)?
    var onRetryAppearance: (() -> Void)?
    var onDetectionTimeout: ((Visit) -> Void)?
    var onResolved: ((Visit, Outcome) -> Void)?
    var fit: ViewTransform? { route?.fit }
    // Per viewer, retain no images. Repeated previews and revisits share a turn.
    private var recentDirectors: [(url: URL, turn: Int)] = []
    private(set) var restingCrop: (visit: Visit, crop: FinalCrop)?
    private var directorSequence = 0
    var visit: Visit? { route?.visit }
    var needsAppearance: Bool { route.map { $0.request == nil && $0.firstPresentation == nil } ?? false }
    var isMoving: Bool { route?.leg != nil }
    var flight: CinematicFlight? { route?.leg }

    func begin(_ visit: Visit, fit: ViewTransform, configuration: Configuration) {
        cancel()
        restingCrop = nil
        sequence &+= 1
        let id = sequence
        route = Route(id: id, visit: visit, fit: fit, configuration: configuration)
        schedule(after: configuration.presentationTimeout, id: id) { $0.didPresent(nil, id: id) }
    }

    func appearanceForSnapshot(transition: UInt64?) -> AppearanceRequest? {
        guard let current = route, current.firstPresentation == nil else { return nil }
        if let request = current.request { return request }
        let id = current.id
        let retry = current.retriedAppearance
        let request = AppearanceRequest(visit: current.visit, fit: current.fit) { [weak self] timestamp in
            guard self?.route?.retriedAppearance == retry else { return }
            self?.didPresent(timestamp, id: id)
        }
        route?.request = request
        if let transition { route?.transition = transition }
        return request
    }

    func transitionResolved(_ generation: UInt64) {
        guard route?.transition == generation else { return }
        route?.transition = nil
        startWhenReady()
    }

    func setTargets(_ plan: CinematicPlan, for visit: Visit, at time: CFTimeInterval) {
        guard let current = route, current.visit == visit, current.targets == nil else { return }
        if let shown = current.firstPresentation, time - shown > current.configuration.detectionTimeout {
            expireDetection()
            return
        } else {
            var config = current.configuration
            if let cue = plan.action {
                config.movementMS = Int((Double(config.movementMS)/cue.speed).rounded())
                config.pauseMS = Int((Double(config.pauseMS)*cue.dwell).rounded())
                route?.configuration = config
            }
            let turn = recentDirectors.first { $0.url == visit.url }?.turn ?? directorSequence
            var stops = plan.stops(from: current.fit, style: config.style, ending: config.ending,
                                        maximumStops: config.maximumStops, variation: config.movementMS > 0 ? turn : 0)
            // A deliberate replay at the endpoint can reveal context before returning.
            if stops.isEmpty, config.preview, !config.panOnly, config.movementMS > 0,
               !plan.views.isEmpty, current.fit.scale > current.fit.fitScale * 1.15 {
                var wide = current.fit.withMode(.fit)
                wide.center = CGPoint(x: 0.5, y: 0.5)
                stops = [wide, current.fit]
            }
            if config.maximumStops != 2, config.movementMS > 0 {
                route?.timing = plan.timing(for: stops, from: current.fit, style: config.style)
            }
            if !config.panOnly, config.ending != .overview, config.ending != .original,
               let crop = plan.finalCrop(for: stops.last ?? current.fit) {
                restingCrop = (visit, crop)
                let target = crop.applying(config.finalCrop)
                if !stops.isEmpty { stops[stops.count - 1] = target }
                else if target != current.fit { stops = [target] }
            }
            route?.targets = stops
        }
        startWhenReady()
    }

    func tick(at time: CFTimeInterval) {
        guard let current = route, let leg = current.leg else { return }
        if !leg.isFinished(at: time) {
            onTransform?(leg.frame(at: time))
            return
        }
        route?.leg = nil
        onTransform?(leg.to)
        // The transform observer can synchronously cancel or start another route.
        // Retire this exact leg even if its route no longer owns the view.
        onFrames?(leg, false)
        guard route?.id == current.id else { return }
        if current.targetIndex + 1 >= (current.targets?.count ?? 0) {
            finish(.settled)
            return
        }
        let pause = Double(current.configuration.pauseMS) / 1_000 * current.beat.hold
        if pause == 0 { advance(after: leg.to) }
        else {
            pauseClock = (CACurrentMediaTime(), pause)
            onTransportChange?()
            schedule(after: pause, id: current.id) { $0.advance(after: leg.to) }
        }
    }

    /// A running camera can be adopted by the slideshow. Let its current leg finish,
    /// then keep the remaining itinerary within the slideshow's existing watchdog.
    func limitToSlideshow() {
        guard let current = route else { return }
        route?.configuration.maximumStops = 2
        route?.timing = []
        if let targets = current.targets, targets.count > 2 {
            // Preserve an in-flight leg. Use the remaining slot for the planned ending.
            if current.targetIndex == 0 {
                route?.targets = [targets[0], targets[targets.count - 1]]
            } else {
                route?.targets = Array(targets.prefix(current.targetIndex + 1))
            }
        }
    }

    func cancel() { finish(.cancelled) }

    private func didPresent(_ timestamp: CFTimeInterval?, id: UInt64) {
        guard let current = route, current.id == id, current.firstPresentation == nil else { return }
        guard let timestamp, timestamp > 0 else {
            // A skipped drawable must not strand an automatic visit at the preparatory Fit.
            // Keep the same targets and transition gate, but ask for a fresh unblended frame.
            if current.configuration.maximumStops != 2, !current.retriedAppearance, let onRetryAppearance {
                route?.retriedAppearance = true
                route?.request = nil
                schedule(after: StepGate.waitLimit, id: id) { $0.didPresent(nil, id: id) }
                onRetryAppearance()
            } else {
                settleWithoutMotion(current)
            }
            return
        }
        route?.firstPresentation = timestamp
        route?.request = nil
        wait?.cancel()
        wait = nil
        startWhenReady()
        if route?.id == id, route?.targets == nil {
            schedule(after: max(0, timestamp + current.configuration.detectionTimeout - CACurrentMediaTime()), id: id) {
                $0.expireDetection()
            }
        }
    }

    private func settleWithoutMotion(_ current: Route) {
        if !current.configuration.preview && current.configuration.maximumStops != 2 {
            if let last = current.targets?.last {
                onTransform?(last)
            } else if current.targets == nil {
                onDetectionTimeout?(current.visit)
            }
        }
        if route?.id == current.id { finish(.staticFrame) }
    }

    private func expireDetection() {
        guard let current = route, current.targets == nil else { return }
        settleWithoutMotion(current)
    }

    private func startWhenReady() {
        guard let current = route, current.firstPresentation != nil, current.leg == nil,
              let targets = current.targets else { return }
        guard let last = targets.last else { finish(.staticFrame); return }
        if current.transition != nil {
            schedule(after: current.configuration.presentationTimeout, id: current.id) { camera in
                if let pending = camera.route { camera.settleWithoutMotion(pending) }
            }
            return
        }
        if current.configuration.afterBurst, let shown = current.firstPresentation {
            let remaining = shown + PhotoTransitionPolicy.Cadence.settlingInterval - CACurrentMediaTime()
            if remaining > 0 {
                schedule(after: remaining, id: current.id) { $0.startWhenReady() }
                return
            }
        }
        if current.configuration.movementMS == 0 {
            onTransform?(last)
            if route?.id == current.id { finish(.staticFrame) }
            return
        }
        wait?.cancel()
        wait = nil
        if current.configuration.style == .director {
            let url = current.visit.url
            let turn = recentDirectors.first { $0.url == url }?.turn ?? directorSequence
            recentDirectors.removeAll { $0.url == url }
            recentDirectors.insert((url, turn &+ 1), at: 0)
            if recentDirectors.count > 64 { recentDirectors.removeLast() }
            directorSequence &+= 1
        }
        startLeg(from: current.fit, config: current.configuration)
    }

    private func advance(after first: ViewTransform) {
        guard let current = route, let targets = current.targets,
              targets.indices.contains(current.targetIndex + 1) else { finish(.settled); return }
        route?.targetIndex += 1
        startLeg(from: first, config: current.configuration)
    }

    private func startLeg(from: ViewTransform, config: Configuration) {
        guard let current = route, let targets = current.targets else { return }
        let owner = current.visit.url
        let (move, index) = config.flight(from: from, targets: targets, index: current.targetIndex, timing: current.timing)
        let destination = targets[index]
        route?.targetIndex = index
        let leg = CinematicFlight(owner: owner, from: from, to: destination, started: CACurrentMediaTime(), move: move)
        route?.leg = leg
        onFrames?(leg, true)
    }

    private func schedule(after seconds: CFTimeInterval, id: UInt64,
                          _ action: @escaping @MainActor (CinematicController) -> Void) {
        wait?.cancel()
        wait = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) }
            catch { return }
            guard !Task.isCancelled, let self, route?.id == id else { return }
            wait = nil
            action(self)
        }
    }

    private func finish(_ outcome: Outcome) {
        guard let current = route else { return }
        route = nil
        wait?.cancel()
        wait = nil
        if let leg = current.leg { onFrames?(leg, false) }
        onResolved?(current.visit, outcome)
    }
}

extension CinematicController.Configuration {
    /// Both playback and the sample histogram must skip a waypoint flown through without a pause.
    func flight(from: ViewTransform, targets: [ViewTransform], index: Int,
                timing: [CinematicPlan.Timing]) -> (CinematicMove, Int) {
        func leg(_ i: Int, _ start: ViewTransform) -> CinematicMove {
            CinematicMove(from: start, to: targets[i], style: style, baseMS: movementMS,
                          final: i == targets.count - 1, intensity: panOnly ? 0 : intensity,
                          maximumFitScale: maximumFitScale, travel: timing.indices.contains(i) ? timing[i].travel : 1)
        }
        let move = leg(index, from)
        let next = index + 1
        if style == .director, maximumStops != 2, targets.indices.contains(next), timing.indices.contains(next),
           let joined = move.continuing(from: from, through: targets[index], to: targets[next],
                                        next: leg(next, targets[index]), interest: timing[index].hold) {
            return (joined, next)
        }
        return (move, index)
    }
}
