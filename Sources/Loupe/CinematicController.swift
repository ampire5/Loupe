import Foundation
import LoupeCore
import QuartzCore

/// One route owns the transform until a gesture takes over, the visit changes, or the route finishes.
@MainActor final class CinematicController {
    struct Configuration: Equatable {
        var enabled = false
        var movementMS = 1_400
        var pauseMS = 300
        var maximumFitScale = 2.0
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

    private struct Leg {
        var from: ViewTransform
        var to: ViewTransform
        var started: CFTimeInterval
    }

    private struct Route {
        let id: UInt64
        let visit: Visit
        let fit: ViewTransform
        var configuration: Configuration
        var transition: UInt64?
        var request: AppearanceRequest?
        var firstPresentation: CFTimeInterval?
        var targets: [ViewTransform]?
        var leg: Leg?
        var targetIndex = 0
    }

    private var sequence: UInt64 = 0
    private var route: Route?
    // At most one one-shot wait for an appearance, late subjects, or the pause at the first composition.
    private var wait: Task<Void, Never>?
    var onTransform: ((ViewTransform) -> Void)?
    var onFrames: ((Bool) -> Void)?
    var onResolved: ((Visit, Outcome) -> Void)?
    var fit: ViewTransform? { route?.fit }
    var visit: Visit? { route?.visit }
    var needsAppearance: Bool { route.map { $0.request == nil && $0.firstPresentation == nil } ?? false }
    var isMoving: Bool { route?.leg != nil }

    func begin(_ visit: Visit, fit: ViewTransform, configuration: Configuration) {
        cancel()
        sequence &+= 1
        let id = sequence
        route = Route(id: id, visit: visit, fit: fit, configuration: configuration)
        schedule(after: configuration.presentationTimeout, id: id) { $0.didPresent(nil, id: id) }
    }

    func appearanceForSnapshot(transition: UInt64?) -> AppearanceRequest? {
        guard let current = route, current.firstPresentation == nil else { return nil }
        if let request = current.request { return request }
        let id = current.id
        let request = AppearanceRequest(visit: current.visit, fit: current.fit) { [weak self] timestamp in
            self?.didPresent(timestamp, id: id)
        }
        route?.request = request
        route?.transition = transition
        return request
    }

    func transitionResolved(_ generation: UInt64) {
        guard route?.transition == generation else { return }
        route?.transition = nil
        startWhenReady()
    }

    func setTargets(_ targets: [ViewTransform], for visit: Visit, at time: CFTimeInterval) {
        guard let current = route, current.visit == visit, current.targets == nil else { return }
        if let shown = current.firstPresentation, time - shown > current.configuration.detectionTimeout {
            route?.targets = []
        } else {
            var stops = Array(targets.prefix(current.configuration.maximumStops))
            // Close one circuit, then park. Slideshows retain their bounded dwell time.
            if current.configuration.maximumStops > 2, stops.count > 1 { stops.append(stops[0]) }
            if stops.first == current.fit { stops.removeFirst() }
            route?.targets = stops
        }
        startWhenReady()
    }

    func tick(at time: CFTimeInterval) {
        guard let current = route, let leg = current.leg else { return }
        let duration = Double(current.configuration.movementMS) / 1_000
        let fraction = (time - leg.started) / duration
        if fraction < 1 {
            onTransform?(CinematicPath.transform(from: leg.from, to: leg.to, fraction: fraction))
            return
        }
        route?.leg = nil
        onTransform?(leg.to)
        guard route?.id == current.id else { return }
        onFrames?(false)
        if current.targetIndex + 1 >= (current.targets?.count ?? 0) {
            finish(.settled)
            return
        }
        let pause = Double(current.configuration.pauseMS) / 1_000
        if pause == 0 { advance(after: leg.to) }
        else { schedule(after: pause, id: current.id) { $0.advance(after: leg.to) } }
    }

    /// A running camera can be adopted by the slideshow. Let its current leg finish,
    /// then keep the remaining itinerary within the slideshow's existing watchdog.
    func limitToSlideshow() {
        guard let current = route else { return }
        route?.configuration.maximumStops = 2
        if let targets = current.targets {
            let count = max(2, current.targetIndex + 1)
            route?.targets = Array(targets.prefix(count))
        }
    }

    func cancel() { finish(.cancelled) }

    private func didPresent(_ timestamp: CFTimeInterval?, id: UInt64) {
        guard let current = route, current.id == id, current.firstPresentation == nil else { return }
        guard let timestamp, timestamp > 0 else { finish(.staticFrame); return }
        route?.firstPresentation = timestamp
        route?.request = nil
        wait?.cancel()
        wait = nil
        startWhenReady()
        if route?.id == id, route?.targets == nil {
            schedule(after: max(0, timestamp + current.configuration.detectionTimeout - CACurrentMediaTime()), id: id) {
                $0.route?.targets = []
                $0.startWhenReady()
            }
        }
    }

    private func startWhenReady() {
        guard let current = route, current.firstPresentation != nil, current.leg == nil,
              let targets = current.targets else { return }
        guard let first = targets.first else { finish(.staticFrame); return }
        if current.transition != nil {
            schedule(after: current.configuration.presentationTimeout, id: current.id) { $0.finish(.staticFrame) }
            return
        }
        if current.configuration.movementMS == 0 {
            onTransform?(first)
            if route?.id == current.id { finish(.staticFrame) }
            return
        }
        wait?.cancel()
        wait = nil
        route?.leg = Leg(from: current.fit, to: first, started: CACurrentMediaTime())
        onFrames?(true)
    }

    private func advance(after first: ViewTransform) {
        guard let current = route, let targets = current.targets,
              targets.indices.contains(current.targetIndex + 1) else { finish(.settled); return }
        route?.targetIndex += 1
        route?.leg = Leg(from: first, to: targets[current.targetIndex + 1], started: CACurrentMediaTime())
        onFrames?(true)
    }

    private func schedule(after seconds: CFTimeInterval, id: UInt64,
                          _ action: @escaping @MainActor (CinematicController) -> Void) {
        wait?.cancel()
        wait = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) }
            catch { return }
            guard let self, route?.id == id else { return }
            wait = nil
            action(self)
        }
    }

    private func finish(_ outcome: Outcome) {
        guard let current = route else { return }
        route = nil
        wait?.cancel()
        wait = nil
        if current.leg != nil { onFrames?(false) }
        onResolved?(current.visit, outcome)
    }
}
