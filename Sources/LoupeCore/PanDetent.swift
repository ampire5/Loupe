import CoreGraphics
import Foundation

/// One axis of a subject pan. Positions and signed raw input use window points, positive in the direction the image moves.
public struct PanDetent: Sendable {
    public struct Tuning: Sendable {
        let captureRadius: Double
        let breakaway: Double
        let hysteresis: Double
        let bypassSpeed: Double
        let untimedTravel: Double

        public init(captureRadius: Double, breakaway: Double, hysteresis: Double, bypassSpeed: Double, untimedTravel: Double) {
            self.captureRadius = captureRadius
            self.breakaway = breakaway
            self.hysteresis = hysteresis
            self.bypassSpeed = bypassSpeed
            self.untimedTravel = untimedTravel
        }
    }

    public struct Landmark: Sendable {
        public let position: Double
        public fileprivate(set) var subjects: [Int]

        public init(position: Double, subject: Int) {
            self.position = position
            self.subjects = [subject]
        }
    }

    public struct Movement: Sendable {
        public let delta: Double
        public let captured: Landmark?
    }

    /// The axes that stay in place when a gesture releases. The same mask applies to any terminal delta and inertia.
    public struct HeldAxes: OptionSet, Sendable {
        public let rawValue: Int
        public static let horizontal = Self(rawValue: 1)
        public static let vertical = Self(rawValue: 2)

        public init(rawValue: Int) { self.rawValue = rawValue }

        public init(horizontal: PanDetent, vertical: PanDetent) {
            self = []
            if horizontal.heldLandmark != nil { insert(.horizontal) }
            if vertical.heldLandmark != nil { insert(.vertical) }
        }

        public func removing(from delta: CGVector) -> CGVector {
            CGVector(dx: contains(.horizontal) ? 0 : delta.dx, dy: contains(.vertical) ? 0 : delta.dy)
        }
    }

    public let landmarks: [Landmark]
    private let tuning: Tuning
    private var held: (index: Int, travel: Double)?
    private var suppressed: Int?

    public init(landmarks: [Landmark], tuning: Tuning) {
        var merged: [Landmark] = []
        for landmark in landmarks.sorted(by: { $0.position < $1.position }) {
            // Sub-half-point alignment differences are indistinguishable as a pan target.
            if let last = merged.indices.last, landmark.position - merged[last].position <= 0.5 {
                merged[last].subjects.append(contentsOf: landmark.subjects)
            } else {
                merged.append(landmark)
            }
        }
        self.landmarks = merged
        self.tuning = tuning
    }

    public var heldLandmark: Landmark? { held.map { landmarks[$0.index] } }

    public static func excess(travel: Double, threshold: Double) -> Double {
        if travel > threshold { return travel - threshold }
        if travel < -threshold { return travel + threshold }
        return 0
    }

    /// A valid interval excludes pauses, duplicate timestamps, and a clock moving backwards. The spatial fallback
    /// applies to the first untimed event too. An elastic offset on this axis has to unwind under the ordinary pan.
    public mutating func move(from position: Double?, by raw: Double, interval: TimeInterval?) -> Movement {
        guard let position else {
            held = nil
            return Movement(delta: raw, captured: nil)
        }
        // The current position includes the previous event's clamp. A proposed move can overshoot an edge.
        if let index = suppressed, isClear(of: index, at: position) { suppressed = nil }
        guard raw != 0, !landmarks.isEmpty else { return Movement(delta: raw, captured: nil) }
        var delta = raw
        let released = held != nil
        if var hold = held {
            hold.travel += raw
            delta = Self.excess(travel: hold.travel, threshold: tuning.breakaway)
            guard delta != 0 else {
                held = hold
                return Movement(delta: 0, captured: nil)
            }
            held = nil
            suppressed = hold.index
        }

        let validInterval = interval.flatMap { $0 > 0 && $0 <= GestureAxisLock.restGap ? $0 : nil }
        let fast = validInterval.map { abs(raw) / $0 >= tuning.bypassSpeed } ?? (abs(raw) > tuning.untimedTravel)
        // The breakaway sample applies only its excess, even when it passes another target.
        if !fast, !released {
            let forward = delta > 0
            let approachSide = forward ? -1 : 1
            for i in landmarks.indices {
                let index = forward ? i : landmarks.count - 1 - i
                guard index != suppressed else { continue }
                let distance = (landmarks[index].position - position) * (forward ? 1 : -1)
                guard distance > 1e-8 else { continue }
                let radius = captureRadius(at: index, on: approachSide)
                // Inside the approach zone, fine adjustment remains free until the movement reaches the target.
                guard abs(delta) >= distance || (distance > radius && abs(delta) >= distance - radius) else { continue }
                let landmark = landmarks[index]
                held = (index, 0)
                return Movement(delta: landmark.position - position, captured: landmark)
            }
        }
        return Movement(delta: delta, captured: nil)
    }

    private func neighborDistance(at index: Int, on side: Int) -> Double {
        let neighbor = index + side
        guard landmarks.indices.contains(neighbor) else { return .infinity }
        return abs(landmarks[neighbor].position - landmarks[index].position)
    }

    private func captureRadius(at index: Int, on side: Int) -> Double {
        min(tuning.captureRadius, neighborDistance(at: index, on: side) / 2)
    }

    private func isClear(of index: Int, at position: Double) -> Bool {
        let distance = position - landmarks[index].position
        let side = distance < 0 ? -1 : 1
        let clearance = min(captureRadius(at: index, on: side) + tuning.hysteresis, neighborDistance(at: index, on: side))
        return abs(distance) >= clearance
    }
}

/// Maps a subject's coordinate in the oriented image to a pan target in window points.
/// The photo surface already has the drawable size after pinned panels (including the reading layout).
public struct PanDetentProjection: Sendable {
    private let scaledSize: CGSize
    private let viewSize: CGSize
    private let pannableX: Bool
    private let pannableY: Bool

    public init(transform: ViewTransform, backing: Double) {
        scaledSize = CGSize(width: transform.imageSize.width * transform.scale / backing,
                            height: transform.imageSize.height * transform.scale / backing)
        viewSize = CGSize(width: transform.viewSize.width / backing, height: transform.viewSize.height / backing)
        (pannableX, pannableY) = transform.pannableAxes
    }

    public func position(of transform: ViewTransform) -> CGPoint {
        let center = transform.clamped.center
        return CGPoint(x: -center.x * scaledSize.width, y: -center.y * scaledSize.height)
    }

    public func reachablePosition(for center: CGPoint) -> (x: Double?, y: Double?) {
        func axis(_ value: Double, _ image: Double, _ view: Double, _ pannable: Bool) -> Double? {
            let position = -value * image
            guard pannable, position >= -image + view / 2 - 1e-8, position <= -view / 2 + 1e-8 else { return nil }
            return position
        }
        return (axis(center.x, scaledSize.width, viewSize.width, pannableX),
                axis(center.y, scaledSize.height, viewSize.height, pannableY))
    }
}
