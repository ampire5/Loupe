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
        let configuration: Configuration
        var transition: UInt64?
        var request: AppearanceRequest?
        var firstPresentation: CFTimeInterval?
        var targets: [ViewTransform]?
        var leg: Leg?
        var onSecondLeg = false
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

    static func fullFrame(over transform: ViewTransform) -> ViewTransform {
        ViewTransform(imageSize: transform.imageSize, viewSize: transform.viewSize, fitUpscale: transform.fitUpscale)
    }

    func begin(_ visit: Visit, fit: ViewTransform, configuration: Configuration) {
        cancel()
        sequence &+= 1
        let id = sequence
        route = Route(id: id, visit: visit, fit: fit, configuration: configuration)
        schedule(after: StepGate.waitLimit, id: id) { $0.didPresent(nil, id: id) }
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
        if let shown = current.firstPresentation, time - shown > SubjectGlide.window {
            route?.targets = []
        } else {
            route?.targets = targets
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
        if current.onSecondLeg {
            finish(.settled)
            return
        }
        let pause = Double(current.configuration.pauseMS) / 1_000
        if pause == 0 { advance(after: leg.to) }
        else { schedule(after: pause, id: current.id) { $0.advance(after: leg.to) } }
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
            schedule(after: max(0, timestamp + SubjectGlide.window - CACurrentMediaTime()), id: id) {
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
            schedule(after: StepGate.waitLimit, id: current.id) { $0.finish(.staticFrame) }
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
        guard let second = route?.targets?.dropFirst().first else { finish(.settled); return }
        route?.onSecondLeg = true
        route?.leg = Leg(from: first, to: second, started: CACurrentMediaTime())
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
