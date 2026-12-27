import AppKit
import MouseContract
import LoupeCore

/// Count every physical report, including the first after a pause or reversal.
/// Forget incomplete travel after a full second of inactivity.
struct TrackballRingSteps {
    private var last: TimeInterval?
    private var steps = RelativeStepAccumulator()

    mutating func accepts(_ sign: Int, reportsPerStep: Int, at time: TimeInterval) -> Bool {
        guard sign != 0, time.isFinite else { return false }
        // A replay of the same native event must not advance a partial step.
        // Distinct reports can be much closer together than a display frame.
        if time > 0 {
            if let last {
                guard time > last else { return false }
                if time - last >= 1 { steps.reset() }
            }
            last = time
        }
        return steps.accepts(delta: Double(sign), reportsPerStep: reportsPerStep)
    }
}

/// Resolve stops on the original reports. Only the displayed scale is interpolated.
struct TrackballZoom {
    /// Read the sign only. AppKit can round a slow 0.1-line report to zero.
    static func ringDirection(_ event: NSEvent) -> Int? {
        guard let cg = event.cgEvent, NativeWheel.isTimed(cg) else { return nil }
        let fixed = cg.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
        let dy = fixed == 0 ? event.scrollingDeltaY : fixed
        guard dy != 0 else { return nil }
        let sign = dy > 0 ? 1 : -1
        return event.isDirectionInvertedFromDevice ? sign : -sign
    }

    private static let easeDuration = 0.075
    private var heldDirection: FloatingPointSign?
    private var zoom: ThumbZoom
    private let fixedMarks: [ZoomStopScale]?
    private let limits: ClosedRange<Double>
    private(set) var shown: Double
    private(set) var target: Double
    private(set) var stop: ZoomStop?
    private(set) var lastReport: TimeInterval
    private var lastFrame: TimeInterval
    var moving: Bool { shown != target }

    init(view: ViewTransform, cell: MontageZoomGesture? = nil, stops: [ZoomStop], fixed: Bool,
         breakaway: Double, time: TimeInterval, mode: ThumbZoomStops = .halt) {
        let marks = cell?.marks ?? ZoomStops.scales(of: stops, for: view)
        fixedMarks = fixed ? marks : nil
        limits = cell?.limits ?? view.scaleLimits
        shown = cell?.shown ?? view.scale
        zoom = ThumbZoom(startScale: shown, stops: marks, limits: limits,
                         mode: mode, fixed: fixed, breakaway: breakaway)
        target = shown
        lastReport = time
        lastFrame = time
    }

    mutating func turn(_ doublings: Double, at time: TimeInterval) -> ZoomStepBump? {
        // Give Fixed one easing interval to arrive and one to rest. Absorbed reports
        // must never move the deadline or the animation endpoint. Reversals leave now.
        if heldDirection == doublings.sign, time - lastReport < 2 * Self.easeDuration { return nil }
        heldDirection = nil
        if !moving { lastFrame = time }
        let result = zoom.turn(doublings:doublings, at:time)
        lastReport = time
        target = result.scale
        stop = result.stop
        if let fixedMarks, stop != nil {
            heldDirection = doublings.sign
            zoom = ThumbZoom(startScale: target, stops: fixedMarks, limits: limits, mode: .halt, fixed: true)
        }
        return result.bump
    }

    mutating func advance(to time: TimeInterval, immediate: Bool) {
        guard moving else { return }
        // A short ease with a finite endpoint. No queued notches or residual drift.
        let remaining = lastReport + Self.easeDuration - lastFrame
        let t = immediate || remaining <= 0 ? 1 : min(1, max(0, (time-lastFrame)/remaining))
        shown = t == 1 ? target : shown * pow(target/shown, 1-(1-t)*(1-t))
        lastFrame = time
    }
}
