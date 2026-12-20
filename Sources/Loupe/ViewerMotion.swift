import Foundation
import LoupeCore
import QuartzCore
import os

/// An autonomous motion is sampled against the drawable's presentation time.
/// User input and the lifetime of the motion still belong to ViewerView.
protocol ViewerMotion: AnyObject, Sendable {
    var owner: URL { get }
    var from: ViewTransform { get }
    var presentation: ViewerMotionPresentation { get }
    func sample(at time: CFTimeInterval) -> ViewerMotionSample
    func isFinished(at time: CFTimeInterval) -> Bool
}

/// Metal may deliver a presented handler after its flight has been replaced.
/// Keep the receipt with that flight, and retain only its newest valid sample.
final class ViewerMotionPresentation: Sendable {
    private let receipt = OSAllocatedUnfairLock<(sample: ViewerMotionSample, time: CFTimeInterval)?>(initialState: nil)

    var latest: (sample: ViewerMotionSample, time: CFTimeInterval)? { receipt.withLock { $0 } }

    func record(_ sample: ViewerMotionSample, at time: CFTimeInterval) {
        guard time.isFinite, time > 0 else { return }
        receipt.withLock { latest in
            if time > (latest?.time ?? 0) { latest = (sample, time) }
        }
    }
}

struct ViewerMotionSample: Sendable {
    enum Inertia: Sendable {
        case pan(InertiaCoast?, PanRubber)
        case zoom(RMBZoomCoast, landedOnStop: Bool)
    }

    let transform: ViewTransform
    let finished: Bool
    var inertia: Inertia? = nil

    /// The same physical solver serves a render-owned release and the brief
    /// event-driven fallback while a photo or grid transition is still active.
    func advancingInertia(dt: TimeInterval) -> ViewerMotionSample {
        guard !finished, let inertia, dt > 0 else { return self }
        var transform = self.transform
        switch inertia {
        case .pan(var coast, var rubber):
            if var glide = coast {
                let displacement = glide.step(dt: dt)
                let leftover = transform.panLeftover(displacement)
                let hitX = abs(leftover.dx) > 0.01, hitY = abs(leftover.dy) > 0.01
                if hitX || hitY {
                    transform = rubber.bounce(x: hitX ? glide.velocity.dx : nil,
                                              y: hitY ? glide.velocity.dy : nil, on: transform)
                    glide.stopAxis(x: hitX, y: hitY)
                }
                transform = transform.panned(by: displacement).withOffset(transform.offset)
                coast = glide.isFinished ? nil : glide
            }
            if rubber.isAnimating, let sprung = rubber.step(dt: dt, on: transform) { transform = sprung }
            return .init(transform: transform, finished: coast == nil && !rubber.isAnimating,
                         inertia: .pan(coast, rubber))
        case .zoom(var coast, let landed):
            let frame = coast.advance(dt: dt)
            return .init(transform: frame.transform, finished: coast.isFinished,
                         inertia: .zoom(coast, landedOnStop: landed || frame.landedOnStop))
        }
    }
}

final class ZoomFlight: ViewerMotion {
    let owner: URL
    let presentation = ViewerMotionPresentation()
    let animation: ZoomAnimation
    var from: ViewTransform { animation.from }

    init(owner: URL, animation: ZoomAnimation) {
        self.owner = owner
        self.animation = animation
    }

    func sample(at time: CFTimeInterval) -> ViewerMotionSample {
        .init(transform: animation.transform(at: time), finished: animation.isFinished(at: time))
    }

    func isFinished(at time: CFTimeInterval) -> Bool { animation.isFinished(at: time) }
}

/// The render thread advances the existing inertia and spring solvers. One
/// immutable sample accompanies each presentation, so a new gesture can take
/// over the exact transform and rubber-band state that was shown.
final class InertialFlight: ViewerMotion {
    private struct State {
        var time: CFTimeInterval
        var sample: ViewerMotionSample
    }

    let owner: URL
    let presentation = ViewerMotionPresentation()
    let from: ViewTransform
    private let state: OSAllocatedUnfairLock<State>

    init(owner: URL, from: ViewTransform, inertia: ViewerMotionSample.Inertia, started: CFTimeInterval) {
        self.owner = owner
        self.from = from
        state = OSAllocatedUnfairLock(initialState: State(time: started,
            sample: ViewerMotionSample(transform: from, finished: false, inertia: inertia)))
    }

    var latest: ViewerMotionSample { state.withLock { $0.sample } }

    func isFinished(at time: CFTimeInterval) -> Bool { latest.finished }

    func sample(at time: CFTimeInterval) -> ViewerMotionSample {
        state.withLock { state in
            guard !state.sample.finished, time > state.time else { return state.sample }
            // Match the former viewer driver: a blocked display never replays
            // more than 50 ms of previously unshown physical travel at once.
            let dt = min(time - state.time, 0.05)
            state.time = time
            state.sample = state.sample.advancingInertia(dt: dt)
            return state.sample
        }
    }
}
