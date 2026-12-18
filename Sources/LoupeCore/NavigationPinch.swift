import Foundation

/// A pinch moves between navigation levels once, on release. Inputs are incremental magnifications.
public struct NavigationPinch: Sendable {
    public enum Direction: Equatable, Sendable {
        case inward, outward
    }

    // The same commit distance in scale doublings as NeighborZoom's overview transition.
    private static let commitDistance = 0.29
    private static let tolerance = 1e-12

    public private(set) var isActive = false
    private var travel = 0.0

    public init() {}

    /// Requires an explicit beginning so late change or end events cannot start a second navigation.
    /// Invalid magnifications contribute no travel; their lifecycle flags still apply.
    public mutating func update(_ magnification: Double, began: Bool, ended: Bool, cancelled: Bool) -> Direction? {
        if cancelled {
            cancel()
            return nil
        }
        if began, !isActive {
            isActive = true
            travel = 0
        }
        guard isActive else { return nil }
        if magnification.isFinite, magnification > -1 {
            travel += log1p(magnification) / log(2.0)
        }
        guard ended else { return nil }
        let distance = travel
        cancel()
        guard abs(distance) >= Self.commitDistance - Self.tolerance else { return nil }
        return distance < 0 ? .inward : .outward
    }

    public mutating func cancel() {
        isActive = false
        travel = 0
    }
}
