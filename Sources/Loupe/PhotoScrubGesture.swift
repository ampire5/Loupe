import Foundation
import LoupeCore

/// Decide once at the press. A vertical start can become a layout gesture, never navigation.
struct PhotoScrubGesture {
    enum Action: Equatable {
        case pending, zoom, layout(Int), scrub(Int, Double)
    }

    let start: CGPoint
    let span: CGFloat
    private var axis = GestureAxisLock()
    // AppKit points, independent of display backing scale. Only the travel
    // beyond the threshold controls the preview, including on reversal.
    static let activation: CGFloat = 20
    private var direction = 0
    var horizontal: Bool { axis.axis == .horizontal }
    private var downX: CGFloat?
    private var layoutStep = 0

    init(start: CGPoint, width: CGFloat) {
        self.start = start
        span = max(160, min(480, width * 0.35))
    }

    func fraction(at point: CGPoint) -> Double {
        min(1, max(0, (CGFloat(direction) * (point.x-start.x) - Self.activation) / span))
    }

    mutating func move(to point: CGPoint, layout: Bool) -> Action {
        let x = point.x - start.x, y = point.y - start.y
        if axis.axis == nil, abs(x) >= abs(y) {
            guard abs(x) > Self.activation, abs(x) > abs(y) * 1.35 else { return .pending }
        }
        _ = axis.project(x: x, y: y)
        switch axis.axis {
        case nil: return .pending
        case .horizontal:
            if direction == 0 { direction = x > 0 ? 1 : -1 }
            return .scrub(direction, fraction(at: point))
        case .vertical:
            if layout, y >= 28, downX == nil { downX = x }
            if let downX {
                let next = Int(((x - downX) / 84).rounded())
                if next != layoutStep {
                    let delta = next - layoutStep
                    layoutStep = next
                    return .layout(delta)
                }
                if layoutStep != 0 { return .layout(0) }
            }
            return .zoom
        }
    }
}
