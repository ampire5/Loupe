import AppKit
import MouseClient
import MouseContract
import Testing
@testable import Loupe

@MainActor struct PhotoWheelInputTests {
    private func event(_ delta: Int32, tagged: Bool, precise: Bool = false) throws -> NSEvent {
        let cg = try #require(CGEvent(scrollWheelEvent2Source: nil, units: precise ? .pixel : .line,
                                      wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0))
        if tagged { cg.setIntegerValueField(.eventSourceUserData, value: DiscreteWheelInput.legacyMarker) }
        return try #require(NSEvent(cgEvent: cg))
    }

    @Test func trackballZoomUsesOnlyTaggedReportsAndIgnoresAcceleration() throws {
        let mouse = try event(-1, tagged: false)
        let ring = try event(-12, tagged: true)
        let slow = try event(-1, tagged: true)
        let reverse = try event(1, tagged: true)
        #expect(TrackballZoom.ringDirection(mouse) == nil)
        #expect(TrackballZoom.ringDirection(ring) == 1)
        #expect(TrackballZoom.ringDirection(slow) == 1)
        #expect(TrackballZoom.ringDirection(reverse) == -1)
    }

    @Test func nativeRingStepsEveryTwoReportsAndRestartsOnReversal() throws {
        var input = DiscreteWheelInput()
        let forward = try event(-8, tagged: true)
        let backward = try event(1, tagged: true)
        let delta = forward.scrollingDeltaY
        let accepted = [forward, forward, forward, backward, backward].map { input.acceptsStep($0) }
        #expect(accepted == [false, true, false, false, true])
        #expect(forward.scrollingDeltaY == delta)
    }

    @Test func ordinaryMouseAndPreciseScrollingKeepTheirOriginalCadence() throws {
        var input = DiscreteWheelInput()
        let ring = try event(-1, tagged: true)
        let mouse = try event(-1, tagged: false)
        let precise = try event(-8, tagged: true, precise: true)
        let accepted = [ring, mouse, mouse, ring, precise, ring].map { input.acceptsStep($0) }
        #expect(accepted == [false, true, true, false, true, false])
        input.reset()
        let afterReset = input.acceptsStep(ring)
        #expect(!afterReset)
    }

    @Test func serviceProfileSelectsTheStepSizeWithoutChangingScrollTravel() throws {
        var input = DiscreteWheelInput()
        for count in [1, 3, 2] {
            let cg = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                          wheel1: -12, wheel2: 0, wheel3: 0))
            cg.setIntegerValueField(.eventSourceUserData, value: NativeWheel.marker(reportsPerStep: count))
            let sample = try #require(NSEvent(cgEvent: cg))
            let delta = sample.scrollingDeltaY
            let accepted = (0..<count).map { _ in input.acceptsStep(sample) }
            #expect(accepted == Array(repeating: false, count: count - 1) + [true])
            #expect(sample.scrollingDeltaY == delta)
        }
    }
}
