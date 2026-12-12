import CoreGraphics
import Testing
@testable import LoupeCore

struct PanDetentTests {
    private static let tuning = PanDetent.Tuning(captureRadius: 4, breakaway: 10, hysteresis: 2,
                                                 bypassSpeed: 300, untimedTravel: 9)

    private func axis(_ positions: Double...) -> PanDetent {
        PanDetent(landmarks: positions.enumerated().map { .init(position: $0.element, subject: $0.offset) },
                  tuning: Self.tuning)
    }

    @Test func signedRelease() {
        #expect(PanDetent.excess(travel: -11, threshold: 10) == -1)
        #expect(PanDetent.excess(travel: 9, threshold: 10) == 0)
        #expect(PanDetent.excess(travel: 10, threshold: 10) == 0)
        #expect(PanDetent.excess(travel: 11, threshold: 10) == 1)
    }

    @Test(arguments: [-1.0, 1.0]) func approachesFromBothSides(direction: Double) {
        var detent = axis(0)
        let approach = detent.move(from: -8 * direction, by: 5 * direction, interval: 0.05)
        #expect(approach.delta == 8 * direction)
        #expect(approach.captured?.position == 0)
        let stationary = detent.move(from: 0, by: 0, interval: 5)
        #expect(stationary.delta == 0)
        #expect(stationary.captured == nil)
        let jitter = detent.move(from: 0, by: -0.5 * direction, interval: 0.06)
        #expect(jitter.delta == 0)
        #expect(jitter.captured == nil)
        #expect(detent.heldLandmark?.position == 0)
    }

    @Test func reversingUnwindsSignedTravelAndReleaseMovesOnlyExcess() {
        var detent = axis(0)
        #expect(detent.move(from: -8, by: 5, interval: 0.04).captured?.position == 0)
        #expect(detent.move(from: 0, by: 8, interval: 0.01).delta == 0)
        #expect(detent.move(from: 0, by: -3, interval: 4).delta == 0)
        #expect(detent.move(from: 0, by: -15, interval: 0.03).delta == 0)
        let release = detent.move(from: 0, by: -1, interval: 0.01)
        #expect(release.delta == -1)
        #expect(release.captured == nil)
        #expect(detent.heldLandmark == nil)
        let immediateReversal = detent.move(from: -1, by: 1.5, interval: 0.01)
        #expect(immediateReversal.delta == 1.5)
        #expect(immediateReversal.captured == nil)
    }

    @Test func recapturesAfterClearingHysteresis() {
        var detent = axis(0)
        #expect(detent.move(from: -8, by: 5, interval: 0.05).captured?.position == 0)
        #expect(detent.move(from: 0, by: 11, interval: 0.05).delta == 1)
        #expect(detent.move(from: 1, by: 4.9, interval: 0.05).captured == nil)
        #expect(detent.move(from: 5.9, by: -2, interval: 0.05).captured == nil)
        #expect(detent.move(from: 3.9, by: 3.1, interval: 0.05).captured == nil)
        #expect(detent.move(from: 7, by: -3, interval: 0.05).captured?.position == 0)
    }

    @Test func aClampedProposalDoesNotClearHysteresis() {
        let landmark = -402.0
        var detent = axis(landmark)
        var transform = ViewTransform(imageSize: CGSize(width: 1600, height: 1600),
                                      viewSize: CGSize(width: 800, height: 800), mode: .actual(1),
                                      center: CGPoint(x: 410.0 / 1600, y: 0.5))
        let projection = PanDetentProjection(transform: transform, backing: 1)
        var rubber = PanRubber(enabled: false)
        func move(_ raw: Double) -> PanDetent.Movement {
            let movement = detent.move(from: projection.position(of: transform).x, by: raw, interval: 0.05)
            transform = rubber.pan(by: CGVector(dx: movement.delta, dy: 0), on: transform)
            return movement
        }

        #expect(move(5).captured?.position == landmark)
        #expect(move(11).delta == 1)
        #expect(move(8).delta == 8)
        #expect(abs(projection.position(of: transform).x - (landmark + 2)) < 1e-8)
        let reverse = move(-3)
        #expect(reverse.delta == -3)
        #expect(reverse.captured == nil)

        #expect(move(-6).captured == nil)
        #expect(move(4).captured?.position == landmark)
    }

    @Test func halfDistanceKeepsCloseTargetsIndependentlyReachable() {
        var forward = axis(0, 2)
        let beforeMidpoint = forward.move(from: 0, by: 0.75, interval: 0.02)
        #expect(beforeMidpoint.delta == 0.75)
        #expect(beforeMidpoint.captured == nil)
        #expect(forward.move(from: 0.75, by: 0.25, interval: 0.02).captured?.position == 2)

        var backward = axis(0, 2)
        #expect(backward.move(from: 2, by: -0.75, interval: 0.02).captured == nil)
        #expect(backward.move(from: 1.25, by: -0.25, interval: 0.02).captured?.position == 0)
    }

    @Test func breakawayDoesNotJumpToItsNeighbor() {
        var detent = axis(0, 2)
        #expect(detent.move(from: -6, by: 2, interval: 0.03).captured?.position == 0)
        let release = detent.move(from: 0, by: 11, interval: 0.1)
        #expect(release.delta == 1)
        #expect(release.captured == nil)
        #expect(detent.move(from: 1, by: 1, interval: 0.03).captured?.position == 2)
        #expect(detent.move(from: 2, by: -11, interval: 0.1).delta == -1)
        #expect(detent.move(from: 1, by: -1, interval: 0.03).captured?.position == 0)
    }

    @Test func coincidentTargetsShareOneCapture() {
        var detent = axis(0, 0.25, 2)
        #expect(detent.landmarks.count == 2)
        let entry = detent.move(from: -8, by: 5, interval: 0.03)
        #expect(entry.captured?.subjects == [0, 1])
        #expect(detent.move(from: 0, by: 1, interval: 0.03).captured == nil)
    }

    @Test func fastTimedSweepBypassesSeveralLandmarks() {
        var detent = axis(0, 7, 14)
        let sweep = detent.move(from: -10, by: 30, interval: 0.02)
        #expect(sweep.delta == 30)
        #expect(sweep.captured == nil)
        let reverse = detent.move(from: 20, by: -30, interval: 0.02)
        #expect(reverse.delta == -30)
        #expect(reverse.captured == nil)
        #expect(detent.move(from: -10, by: 6, interval: 0.05).captured?.position == 0)
    }

    @Test(arguments: [nil, 0, -0.01, .infinity, .nan, 1] as [Double?])
    func invalidTimestampsUseSpatialFallback(interval: Double?) {
        var detent = axis(0, 7, 14)
        #expect(detent.move(from: -10, by: 30, interval: interval).captured == nil)
        #expect(detent.move(from: -10, by: 6, interval: interval).captured?.position == 0)
    }

    @Test func freshGestureAllowsFineMotionFromTheLandmark() {
        var detent = axis(0)
        #expect(detent.move(from: 0, by: 0.5, interval: 0.03).delta == 0.5)
        #expect(detent.move(from: 0.5, by: -0.25, interval: 0.03).delta == -0.25)
        #expect(detent.move(from: 0.25, by: -0.25, interval: 0.03).captured?.position == 0)
    }

    @Test func releaseRebasesAcrossDifferentEventSizes() {
        func replay(approach: [Double], holdAndRelease: [Double]) -> Double {
            var detent = axis(0)
            var position = -12.0
            for raw in approach { position += detent.move(from: position, by: raw, interval: 0.03).delta }
            #expect(position == 0)
            for raw in holdAndRelease { position += detent.move(from: position, by: raw, interval: 0.03).delta }
            return position
        }
        #expect(replay(approach: [4, 4], holdAndRelease: [3, 5, 3]) == 1)
        #expect(replay(approach: Array(repeating: 1, count: 8), holdAndRelease: [11]) == 1)
    }

    @Test func lockedAxisLeavesTheOtherAxisAndRubberBandFree() {
        var x = axis(-500), y = axis(-900)
        let image = CGSize(width: 2000, height: 2400), view = CGSize(width: 800, height: 900)
        var transform = ViewTransform(imageSize: image, viewSize: view, mode: .actual(1),
                                      center: CGPoint(x: 0.254, y: 0.45))
        var rubber = PanRubber(enabled: true)
        let projection = PanDetentProjection(transform: transform, backing: 1)
        let position = projection.position(of: transform)
        let horizontal = x.move(from: position.x, by: 6, interval: 0.05).delta
        let vertical = y.move(from: position.y, by: 6, interval: 0.05).delta
        transform = rubber.pan(by: CGVector(dx: horizontal, dy: vertical), on: transform)
        #expect(transform.center.x == 0.25)
        #expect(x.heldLandmark != nil)
        #expect(y.heldLandmark == nil)
        let next = projection.position(of: transform)
        let held = x.move(from: next.x, by: 9, interval: 0.05).delta
        let edgeTravel = y.move(from: next.y, by: 900, interval: 0.02).delta
        transform = rubber.pan(by: CGVector(dx: held, dy: edgeTravel), on: transform)
        #expect(transform.center.x == 0.25)
        #expect(transform.offset.dx == 0)
        #expect(transform.offset.dy > 0)
        let elasticAxis = y.move(from: nil, by: -60, interval: 0.03)
        #expect(elasticAxis.delta == -60)
        #expect(elasticAxis.captured == nil)
    }

    @Test func heldAxesStayInPlaceThroughTerminalPanAndMomentum() {
        var horizontal = axis(-1000)
        let vertical = axis(-1200)
        var transform = ViewTransform(imageSize: CGSize(width: 2000, height: 2000),
                                      viewSize: CGSize(width: 800, height: 800), mode: .actual(1),
                                      center: CGPoint(x: 0.505, y: 0.58))
        let projection = PanDetentProjection(transform: transform, backing: 1)
        var rubber = PanRubber(enabled: true)
        let entry = horizontal.move(from: projection.position(of: transform).x, by: 7, interval: 0.05)
        #expect(entry.captured?.position == -1000)
        transform = rubber.pan(by: CGVector(dx: entry.delta, dy: 0), on: transform)
        let held = PanDetent.HeldAxes(horizontal: horizontal, vertical: vertical)
        #expect(held == .horizontal)

        let before = transform.center
        let terminal = held.removing(from: CGVector(dx: 30, dy: -9))
        transform = rubber.pan(by: terminal, on: transform)
        #expect(transform.center.x == before.x)
        #expect(transform.center.y > before.y)

        let beforeMomentum = transform.center
        let momentum = held.removing(from: CGVector(dx: -54, dy: 6))
        transform = rubber.momentum(momentum, interval: 0.02, on: transform)
        #expect(transform.center.x == beforeMomentum.x)
        #expect(transform.center.y < beforeMomentum.y)
    }

    @Test func projectsToWindowPointsAndLeavesTheFittedAxisAlone() {
        let image = CGSize(width: 1200, height: 4800), view = CGSize(width: 1200, height: 1000)
        let transform = ViewTransform(imageSize: image, viewSize: view, mode: .fitWidth)
        let retina = PanDetentProjection(transform: transform, backing: 2)
        let plain = PanDetentProjection(transform: transform, backing: 1)
        let center = CGPoint(x: 0.5, y: 0.25)
        #expect(retina.reachablePosition(for: center).x == nil)
        #expect(retina.reachablePosition(for: center).y == -600)
        #expect(plain.reachablePosition(for: center).y == -1200)
        #expect(retina.reachablePosition(for: CGPoint(x: 0.5, y: 0.04)).y == nil)
        #expect(retina.reachablePosition(for: CGPoint(x: 0.5, y: 0.97)).y == nil)
        let shift = -600 - retina.position(of: transform).y
        let aligned = transform.panned(by: CGVector(dx: 0, dy: shift * 2))
        #expect(aligned.center == center)
        #expect(aligned.viewPoint(forImage: CGPoint(x: 600, y: 1200)).y == view.height / 2)
    }
}
