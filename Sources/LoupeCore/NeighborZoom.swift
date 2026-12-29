/// Semantic zoom between the photo and its neighbors. The caller owns photo identity,
/// geometry, focus, rendering and input delivery. Positions are scale doublings from Fit.
public struct NeighborZoom: Sendable {
    public enum Mode: Equatable, Sendable {
        case photo, preview, neighbors
    }

    // Interaction values from the flow64 prototype. Native device tuning is pending.
    private static let overview = -0.7
    private static let overviewCommit = -0.29
    private static let capture = 0.045
    private static let breakaway = 0.115
    private static let rearm = 0.075
    private static let bypassSpeed = 9.0
    private static let velocityWindow = 0.1
    private static let stepSize = 0.24
    private static let tolerance = 1e-12

    private struct Gesture: Sendable {
        enum FitState: Sendable {
            case tracking, holding(travel: Double), departing
        }

        var position: Double
        var fit: FitState
        var time: Double?
    }

    public private(set) var mode: Mode = .photo
    public var zoom: Double { max(0, gesture?.position ?? photoZoom) }
    public var progress: Double {
        if let gesture { return max(0, gesture.position / Self.overview) }
        return mode == .photo ? 0 : 1
    }
    public var isGesturing: Bool { gesture != nil }

    private let maximumZoom: Double
    private var photoZoom: Double
    private var gesture: Gesture?

    public init(zoom: Double = 0, maximumZoom: Double = 2.25) {
        let limit = maximumZoom.isFinite ? max(0, maximumZoom) : 2.25
        self.maximumZoom = limit
        photoZoom = zoom.isFinite ? min(limit, max(0, zoom)) : 0
    }

    public mutating func beginGesture(at timestamp: Double? = nil) {
        guard gesture == nil, mode != .preview else { return }
        let position = mode == .neighbors ? Self.overview : photoZoom
        gesture = Gesture(position: position,
                          fit: position == 0 ? .holding(travel: 0) : .tracking,
                          time: timestamp)
    }

    /// Signed incremental travel, with an optional monotonic timestamp in seconds.
    /// Returns true once for each newly captured Fit stop.
    @discardableResult
    public mutating func updateGesture(by delta: Double, at timestamp: Double? = nil) -> Bool {
        guard delta.isFinite else { return false }
        beginGesture()
        guard var gesture else { return false }
        defer { self.gesture = gesture }

        let fast: Bool
        if let timestamp, let previous = gesture.time {
            let elapsed = timestamp - previous
            fast = elapsed > 0 && elapsed < Self.velocityWindow && abs(delta) / elapsed > Self.bypassSpeed
        } else {
            fast = false
        }
        gesture.time = timestamp
        guard delta != 0 else { return false }

        let old = gesture.position
        let proposed = old + delta
        var travel: Double
        var captured = false
        switch gesture.fit {
        case .holding(let heldTravel):
            travel = heldTravel + delta
        case .departing:
            gesture.position = clamp(proposed)
            clearDeparture(&gesture)
            return false
        case .tracking:
            let movingTowardFit = (old > 0 && delta < 0) || (old < 0 && delta > 0)
            let radius = old > 0 ? min(Self.capture, maximumZoom / 2) : Self.capture
            let edge = old > 0 ? min(old, radius) : max(old, -radius)
            let reached = old > 0 ? proposed <= edge : proposed >= edge
            guard movingTowardFit, reached, !fast else {
                gesture.position = clamp(proposed)
                return false
            }
            // Capture at the approach edge so splitting a given motion into different event
            // sizes preserves its breakaway distance.
            travel = proposed - edge
            gesture.position = 0
            captured = true
        }

        let excess = abs(travel) - Self.breakaway
        if excess > Self.tolerance {
            gesture.position = clamp(travel > 0 ? excess : -excess)
            gesture.fit = .departing
            clearDeparture(&gesture)
        } else {
            gesture.fit = .holding(travel: travel)
        }
        return captured
    }

    /// A cancelled photo gesture keeps its last positive zoom and discards any
    /// partial neighbors transition. Cancelling in neighbors keeps that view.
    public mutating func endGesture(commit: Bool = true) {
        guard let gesture else { return }
        self.gesture = nil
        if commit, gesture.position <= Self.overviewCommit {
            if mode == .photo { photoZoom = 0 }
            mode = .neighbors
        } else if commit || mode == .photo {
            photoZoom = max(0, gesture.position)
            mode = .photo
        }
    }

    public mutating func setOptionHeld(_ held: Bool) {
        if held, mode == .photo {
            endGesture(commit: false)
            mode = .preview
        } else if !held, mode == .preview {
            openPhoto()
        }
    }

    public mutating func toggleNeighbors() {
        endGesture(commit: false)
        if mode == .neighbors {
            openPhoto()
        } else {
            mode = .neighbors
        }
    }

    /// Return to the previous zoom for the same photo. A newly selected photo starts at Fit.
    public mutating func openPhoto(samePhoto: Bool = true) {
        endGesture(commit: false)
        mode = .photo
        if !samePhoto { photoZoom = 0 }
    }

    public mutating func fit() {
        openPhoto(samePhoto: false)
    }

    public mutating func step(increasing: Bool) {
        endGesture(commit: false)
        if mode != .photo {
            if increasing { fit() }
        } else if photoZoom == 0, !increasing {
            mode = .neighbors
        } else {
            photoZoom = min(maximumZoom, max(0, photoZoom + (increasing ? Self.stepSize : -Self.stepSize)))
        }
    }

    private func clamp(_ position: Double) -> Double {
        min(maximumZoom, max(Self.overview, position))
    }

    private func clearDeparture(_ gesture: inout Gesture) {
        if abs(gesture.position) >= Self.rearm { gesture.fit = .tracking }
    }
}
