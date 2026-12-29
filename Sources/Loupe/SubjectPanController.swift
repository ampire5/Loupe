import CoreGraphics
import Foundation
import LoupeCore

/// Freezes cached subject positions for one physical pan and carries only the held-axis mask into its inertia.
struct SubjectPanController {
    enum Input { case mouse, scroll }

    struct Owner: Equatable {
        var url: URL
        var stamp: FileStamp?
        var image: ObjectIdentifier
        var orientation: ImageOrientation
        var imageSize: CGSize
        var viewSize: CGSize
        var mode: ZoomMode
        var scale: Double
        var backing: Double

        init(url: URL, stamp: FileStamp?, image: ObjectIdentifier, orientation: ImageOrientation,
             transform: ViewTransform, backing: Double) {
            self.url = url
            self.stamp = stamp
            self.image = image
            self.orientation = orientation
            imageSize = transform.imageSize
            viewSize = transform.viewSize
            mode = transform.mode
            scale = transform.scale
            self.backing = backing
        }
    }

    typealias Axes = PanDetent.HeldAxes

    struct Movement {
        var delta: CGVector
        var heldX: CGFloat? = nil
        var heldY: CGFloat? = nil
        var captured = false

        func placingHeldAxes(on transform: ViewTransform) -> ViewTransform {
            var result = transform
            if let heldX { result.center.x = heldX }
            if let heldY { result.center.y = heldY }
            return result
        }
    }

    // Both input paths use the ordinary 1:1 content motion mapping in window points.
    // These values are provisional until checked with physical devices.
    private static let tuning = PanDetent.Tuning(captureRadius: 4, breakaway: 10, hysteresis: 2,
                                                bypassSpeed: 240, untimedTravel: 8)

    private struct Targets {
        let projection: PanDetentProjection
        let centers: [CGPoint]
        var x: PanDetent
        var y: PanDetent

        init?(boxes: SubjectBoxes, transform: ViewTransform, backing: Double) {
            let projection = PanDetentProjection(transform: transform, backing: backing)
            let score = SubjectFraming.detector.score
            let subjects = boxes.faces + boxes.people + boxes.objects + boxes.detections.filter { $0.score >= score }.map(\.rect)
            func reachable(_ rects: [CGRect]) -> [CGPoint] {
                rects.compactMap { rect in
                    guard let rect = SubjectFraming.validRect(rect) else { return nil }
                    let center = CGPoint(x: rect.midX, y: rect.midY)
                    let position = projection.reachablePosition(for: center)
                    return position.x != nil || position.y != nil ? center : nil
                }
            }
            let known = reachable(subjects)
            let usable = known.isEmpty ? reachable(boxes.saliency) : known
            guard !usable.isEmpty else { return nil }
            self.projection = projection
            centers = usable.sorted { $0.y == $1.y ? $0.x < $1.x : $0.y < $1.y }
            var horizontal: [PanDetent.Landmark] = [], vertical: [PanDetent.Landmark] = []
            for (id, center) in centers.enumerated() {
                let position = projection.reachablePosition(for: center)
                if let p = position.x { horizontal.append(.init(position: p, subject: id)) }
                if let p = position.y { vertical.append(.init(position: p, subject: id)) }
            }
            x = PanDetent(landmarks: horizontal, tuning: SubjectPanController.tuning)
            y = PanDetent(landmarks: vertical, tuning: SubjectPanController.tuning)
        }

        func center(forward: Bool, from transform: ViewTransform) -> CGPoint? {
            func canonicalPositions(_ axis: PanDetent, coord: KeyPath<CGPoint, CGFloat>) -> [Int: CGFloat] {
                var positions: [Int: CGFloat] = [:]
                for landmark in axis.landmarks {
                    guard let first = landmark.subjects.first else { continue }
                    for subject in landmark.subjects { positions[subject] = centers[first][keyPath: coord] }
                }
                return positions
            }
            let xs = canonicalPositions(x, coord: \.x), ys = canonicalPositions(y, coord: \.y)
            let before = transform.clamped.center
            var seen: Set<SIMD2<Double>> = []
            let candidates = centers.indices.compactMap { i -> CGPoint? in
                let center = CGPoint(x: xs[i] ?? before.x, y: ys[i] ?? before.y)
                return seen.insert(SIMD2(Double(center.x), Double(center.y))).inserted ? center : nil
            }
            if let index = candidates.firstIndex(where: { abs($0.x - before.x) < 1e-10 && abs($0.y - before.y) < 1e-10 }) {
                guard candidates.count > 1 else { return nil }
                return candidates[(index + (forward ? 1 : candidates.count - 1)) % candidates.count]
            }
            let here = projection.position(of: transform)
            func distance(_ center: CGPoint) -> Double {
                var target = transform
                target.center = center
                let there = projection.position(of: target)
                return hypot(there.x - here.x, there.y - here.y)
            }
            return candidates.min { distance($0) < distance($1) }
        }
    }

    private struct Gesture {
        let input: Input
        let owner: Owner
        var targets: Targets
        var lastSample: TimeInterval?

        var heldAxes: Axes { Axes(horizontal: targets.x, vertical: targets.y) }

        mutating func move(_ raw: CGVector, on transform: ViewTransform, at time: TimeInterval) -> Movement {
            let interval = lastSample.map { time - $0 }
            lastSample = time.isFinite ? time : nil
            let backing = owner.backing
            let position = targets.projection.position(of: transform)
            let beforeX = targets.x.heldLandmark, beforeY = targets.y.heldLandmark
            let x = targets.x.move(from: transform.offset.dx == 0 ? position.x : nil, by: raw.dx / backing, interval: interval)
            let y = targets.y.move(from: transform.offset.dy == 0 ? position.y : nil, by: raw.dy / backing, interval: interval)
            func isNew(_ hit: PanDetent.Landmark?) -> Bool {
                hit?.subjects.allSatisfy { beforeX?.subjects.contains($0) != true && beforeY?.subjects.contains($0) != true } == true
            }
            let xCenter = targets.x.heldLandmark?.subjects.first.map { targets.centers[$0].x }
            let yCenter = targets.y.heldLandmark?.subjects.first.map { targets.centers[$0].y }
            return Movement(delta: CGVector(dx: x.delta * backing, dy: y.delta * backing),
                            heldX: xCenter, heldY: yCenter, captured: isNew(x.captured) || isNew(y.captured))
        }
    }

    private var gesture: Gesture?
    private var scrollInProgress = false
    private var lastScroll: TimeInterval?
    private var ignoresScrollSequence = false
    private var momentumAxes: Axes = []
    private var momentumOwner: Owner?

    var owner: Owner? { gesture?.owner ?? momentumOwner }
    var ownsMouse: Bool { gesture?.input == .mouse }

    mutating func begin(_ input: Input, owner: Owner, boxes: SubjectBoxes, transform: ViewTransform, at time: TimeInterval?) {
        guard let targets = Targets(boxes: boxes, transform: transform, backing: owner.backing) else { return }
        gesture = Gesture(input: input, owner: owner, targets: targets, lastSample: time)
    }

    mutating func move(_ input: Input, delta: CGVector, transform: ViewTransform, at time: TimeInterval) -> Movement? {
        guard gesture?.input == input else { return nil }
        return gesture?.move(delta, on: transform, at: time)
    }

    mutating func endMouse() -> Axes {
        guard ownsMouse else { return [] }
        defer { gesture = nil }
        return gesture?.heldAxes ?? []
    }

    /// Carries rejection of competing input through its phased samples and momentum. Fresh input can take over.
    mutating func ignoresScroll(phase: ScrollPhase, momentum: ScrollPhase, otherGesture: Bool) -> Bool {
        if momentum.isEmpty {
            if phase.isEmpty || phase.contains(.began) { ignoresScrollSequence = false }
            if otherGesture, !phase.isEmpty { ignoresScrollSequence = true }
            return otherGesture || ignoresScrollSequence
        }
        let ignored = otherGesture || ignoresScrollSequence
        ignoresScrollSequence = ignored && momentum.isDisjoint(with: [.ended, .cancelled])
        return ignored
    }

    /// Devices without phases start a fresh sequence after the same idle interval used by the wheel input router.
    mutating func beginsScroll(phase: ScrollPhase, at time: TimeInterval) -> Bool {
        guard phase.isDisjoint(with: [.ended, .cancelled]) else { return false }
        let new = phase.contains(.began) || !scrollInProgress
            || (phase.isEmpty && lastScroll.map { time - $0 >= GestureAxisLock.restGap } == true)
        scrollInProgress = true
        lastScroll = time.isFinite ? time : nil
        if new {
            if gesture?.input == .scroll { gesture = nil }
            momentumAxes = []
            momentumOwner = nil
        }
        return new
    }

    /// Lifting keeps the held value even when AppKit includes motion in its terminal event.
    mutating func endPhysicalScroll(_ raw: CGVector) -> CGVector {
        endScroll()
        return momentumAxes.removing(from: raw)
    }

    private mutating func endScroll() {
        if let gesture, gesture.input == .scroll {
            momentumAxes = gesture.heldAxes
            momentumOwner = momentumAxes.isEmpty ? nil : gesture.owner
            self.gesture = nil
        }
        scrollInProgress = false
    }

    mutating func cancelScroll(momentum: Bool) {
        if gesture?.input == .scroll { gesture = nil }
        scrollInProgress = false
        momentumAxes = momentum ? [] : [.horizontal, .vertical]
        momentumOwner = nil
    }

    mutating func momentum(_ raw: CGVector, phase: ScrollPhase) -> CGVector {
        if scrollInProgress { endScroll() }
        let delta = momentumAxes.removing(from: raw)
        if !phase.isDisjoint(with: [.ended, .cancelled]) {
            momentumAxes = []
            momentumOwner = nil
        }
        return delta
    }

    mutating func cancel() {
        if gesture?.input == .scroll || !momentumAxes.isEmpty { momentumAxes = [.horizontal, .vertical] }
        gesture = nil
        momentumOwner = nil
    }

    static func discreteCenter(forward: Bool, boxes: SubjectBoxes, transform: ViewTransform, backing: Double) -> CGPoint? {
        Targets(boxes: boxes, transform: transform, backing: backing)?.center(forward: forward, from: transform)
    }
}
