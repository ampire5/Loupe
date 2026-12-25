import AppKit
import Testing
@testable import Loupe

@MainActor struct PhotoWheelInputTests {
    private func event(_ delta: Int32, tagged: Bool, precise: Bool = false) throws -> NSEvent {
        let cg = try #require(CGEvent(scrollWheelEvent2Source: nil, units: precise ? .pixel : .line,
                                      wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0))
        if tagged { cg.setIntegerValueField(.eventSourceUserData, value: PhotoWheelInput.ringTag) }
        return try #require(NSEvent(cgEvent: cg))
    }

    @Test func nativeRingStepsEveryTwoReportsAndRestartsOnReversal() throws {
        var input = PhotoWheelInput()
        let forward = try event(-8, tagged: true)
        let backward = try event(1, tagged: true)
        let delta = forward.scrollingDeltaY
        let accepted = [forward, forward, forward, backward, backward].map { input.acceptsStep($0) }
        #expect(accepted == [false, true, false, false, true])
        #expect(forward.scrollingDeltaY == delta)
    }

    @Test func ordinaryMouseAndPreciseScrollingKeepTheirOriginalCadence() throws {
        var input = PhotoWheelInput()
        let ring = try event(-1, tagged: true)
        let mouse = try event(-1, tagged: false)
        let precise = try event(-8, tagged: true, precise: true)
        let accepted = [ring, mouse, mouse, ring, precise, ring].map { input.acceptsStep($0) }
        #expect(accepted == [false, true, true, false, true, false])
        input.reset()
        let afterReset = input.acceptsStep(ring)
        #expect(!afterReset)
    }
}
