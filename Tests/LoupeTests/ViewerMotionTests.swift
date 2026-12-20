import Foundation
import LoupeCore
import Testing
@testable import Loupe

struct ViewerMotionTests {
    private let owner = URL(fileURLWithPath: "/fixture.jpg", isDirectory: false)
    private var start: ViewTransform {
        ViewTransform(imageSize: CGSize(width: 4000, height: 3000), viewSize: CGSize(width: 1200, height: 800),
                      mode: .actual(1))
    }

    @Test func zoomFlightUsesTheExistingAnchoredAnimation() {
        let target = start.zoomed(toScale: 1.5, anchor: CGPoint(x: 100, y: 250))
        let animation = ZoomAnimation(from: start, to: target, start: 10, duration: 0.6)
        let flight = ZoomFlight(owner: owner, animation: animation)
        for time in [10.0, 10.1, 10.3, 10.6, 11.0] {
            let sample = flight.sample(at: time)
            #expect(sample.transform == animation.transform(at: time))
            #expect(sample.finished == animation.isFinished(at: time))
        }
    }

    @Test func latePresentationFromAnOldFlightCannotReplaceTheCurrentReceipt() {
        let target = start.withMode(.actual(1.5))
        let animation = ZoomAnimation(from: start, to: target, start: 10, duration: 1)
        let old = ZoomFlight(owner: owner, animation: animation)
        let current = ZoomFlight(owner: owner, animation: animation)
        let shown = current.sample(at: 10.5)
        current.presentation.record(shown, at: 10.5)
        old.presentation.record(old.sample(at: 10.8), at: 10.8)
        current.presentation.record(current.sample(at: 10.2), at: 10.2)
        current.presentation.record(current.sample(at: 11), at: 0)
        #expect(current.presentation.latest?.time == 10.5)
        #expect(current.presentation.latest?.sample.transform == shown.transform)
        #expect(old.presentation.latest?.time == 10.8)
    }

    @Test func panFlightIntegratesEachRenderIntervalAndSettlesAtTheEdge() {
        var edge = start
        edge.center = CGPoint(x: 0, y: 0.5)
        edge = edge.clamped
        let flight = InertialFlight(owner: owner, from: edge,
            inertia: .pan(InertiaCoast(velocity: CGVector(dx: 1000, dy: 500)), PanRubber(enabled: true)), started: 1)
        let first = flight.sample(at: 1 + 1.0 / 60)
        #expect(first.transform.offset.dx > 0)
        #expect(first.transform.center.y < edge.center.y)
        #expect(!first.finished)
        // A read at the same timestamp does not advance the solver twice.
        #expect(flight.sample(at: 1 + 1.0 / 60).transform == first.transform)
        for frame in 2...600 where !flight.latest.finished { _ = flight.sample(at: 1 + Double(frame) / 60) }
        #expect(flight.latest.finished)
        #expect(flight.latest.transform.offset == .zero)
        #expect(flight.latest.transform == flight.latest.transform.clamped)
    }

    @Test func zoomCoastRetainsItsDetentUntilTheMainActorObservesTheEndpoint() {
        let from = start.withMode(.actual(0.75))
        let zoom = RMBZoom(anchor: CGPoint(x: 300, y: 400), transform: from, pointsPerDoubling: RMBZoom.pointsPerDoubling)
        let coast = RMBZoomCoast(zoom: zoom, stops: ZoomStopGesture(transform: from, stops: [.percent(100)]),
                                 doublings: 0, velocity: 1)
        let flight = InertialFlight(owner: owner, from: from, inertia: .zoom(coast, landedOnStop: false), started: 1)
        for frame in 1...600 where !flight.latest.finished { _ = flight.sample(at: 1 + Double(frame) / 120) }
        let final = flight.latest
        #expect(final.finished)
        #expect(abs(final.transform.scale - 1) < 1e-8)
        if case .zoom(_, let landed) = final.inertia { #expect(landed) }
        else { Issue.record("The release lost its zoom state") }
        #expect(flight.sample(at: 10).transform == final.transform)
    }
}
