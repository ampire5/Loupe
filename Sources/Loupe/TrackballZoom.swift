import AppKit
import MouseContract
import LoupeCore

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

    private var zoom: ThumbZoom
    private(set) var shown: Double
    private(set) var target: Double
    private(set) var stop: ZoomStop?
    private(set) var lastReport: TimeInterval
    private var lastFrame: TimeInterval
    var moving: Bool { shown != target }

    init(view: ViewTransform, cell: MontageZoomGesture? = nil, stops: [ZoomStop], fixed: Bool,
         breakaway: Double, time: TimeInterval) {
        if let cell {
            zoom = ThumbZoom(startScale: cell.shown, stops: cell.marks, limits: cell.limits,
                             mode: .halt, fixed: fixed, breakaway: breakaway)
        } else {
            zoom = ThumbZoom(transform: view, stops: stops, mode: .halt, fixed: fixed, breakaway: breakaway)
        }
        shown = cell?.shown ?? view.scale
        target = shown
        lastReport = time
        lastFrame = time
    }

    mutating func turn(_ doublings: Double, at time: TimeInterval) -> ZoomStepBump? {
        if !moving { lastFrame = time }
        let result = zoom.turn(doublings:doublings, at:time)
        lastReport = time
        target = result.scale
        stop = result.stop
        return result.bump
    }

    mutating func advance(to time: TimeInterval, immediate: Bool) {
        guard moving else { return }
        // A short ease with a finite endpoint. No queued notches or residual drift.
        let remaining = lastReport + 0.075 - lastFrame
        let t = immediate || remaining <= 0 ? 1 : min(1, max(0, (time-lastFrame)/remaining))
        shown = t == 1 ? target : shown * pow(target/shown, 1-(1-t)*(1-t))
        lastFrame = time
    }
}
