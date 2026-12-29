import Testing
@testable import LoupeCore

struct PlaybackSequenceTests {
    @Test func noAdvanceWhenHidden() {
        #expect(!PlaybackSequence.mayAdvance(visible: false, playing: true, ready: true,
                                             motionDone: true, intervalElapsed: true))
    }

    @Test func onlyAllFiveConditionsAllowAdvance() {
        for mask in 0..<32 {
            #expect(PlaybackSequence.mayAdvance(visible: mask & 1 != 0, playing: mask & 2 != 0,
                                                ready: mask & 4 != 0, motionDone: mask & 8 != 0,
                                                intervalElapsed: mask & 16 != 0) == (mask == 31))
        }
    }

    @Test func slowDecodeGetsACompleteIntervalFromActualPresentation() {
        var timing = PlaybackSequence.Timing(waitsForCamera: false)
        #expect(timing.decision(visible: true, playing: true, now: 16, dwell: 3) == .waiting)
        let acceptedZero = timing.confirmFirstFrame(at: 0)
        let acceptedInfinity = timing.confirmFirstFrame(at: .infinity)
        let acceptedRealTime = timing.confirmFirstFrame(at: 18)
        let acceptedDuplicate = timing.confirmFirstFrame(at: 20)
        #expect(!acceptedZero && !acceptedInfinity && acceptedRealTime && !acceptedDuplicate)
        #expect(timing.decision(visible: true, playing: true, now: 20.999, dwell: 3) == .waitUntil(21))
        #expect(timing.decision(visible: true, playing: true, now: 21, dwell: 3) == .advance)
    }

    @Test func longCameraNeedsAReallyDisplayedTerminalFrame() {
        var timing = PlaybackSequence.Timing(waitsForCamera: true)
        let confirmedFirst = timing.confirmFirstFrame(at: 10)
        #expect(confirmedFirst)
        #expect(timing.decision(visible: true, playing: true, now: 20, dwell: 3) == .waiting)
        let settled = timing.cameraSettled()
        let settledAgain = timing.cameraSettled()
        let acceptedStaleFrame = timing.confirmFinalFrame(at: 9)
        #expect(settled && !settledAgain && !acceptedStaleFrame)
        #expect(timing.decision(visible: true, playing: true, now: 20, dwell: 3) == .waiting)
        let acceptedEndpoint = timing.confirmFinalFrame(at: 21)
        #expect(acceptedEndpoint)
        #expect(timing.decision(visible: true, playing: true, now: 21, dwell: 3) == .advance)
    }

    @Test func earlyCompletionDoesNotShortenTheDwell() {
        var timing = PlaybackSequence.Timing(waitsForCamera: true)
        let settled = timing.cameraSettled()
        let acceptedOutOfOrder = timing.confirmFinalFrame(at: 12)
        let acceptedFirst = timing.confirmFirstFrame(at: 10)
        let acceptedFinal = timing.confirmFinalFrame(at: 12)
        #expect(settled && !acceptedOutOfOrder && acceptedFirst && acceptedFinal)
        #expect(timing.decision(visible: true, playing: true, now: 12, dwell: 3) == .waitUntil(13))
        #expect(timing.decision(visible: true, playing: false, now: 13, dwell: 3) == .waiting)
        #expect(timing.decision(visible: false, playing: true, now: 13, dwell: 3) == .waiting)
    }

    @Test func declinedCameraUsesTheOrdinaryPositiveReceipt() {
        var timing = PlaybackSequence.Timing(waitsForCamera: true)
        timing.useOrdinaryFrame()
        let acceptedFirst = timing.confirmFirstFrame(at: 98)
        let acceptedUnexpectedRoute = timing.cameraSettled()
        #expect(acceptedFirst && !acceptedUnexpectedRoute)
        #expect(timing.decision(visible: true, playing: true, now: 100, dwell: 3) == .waitUntil(101))
    }
}
