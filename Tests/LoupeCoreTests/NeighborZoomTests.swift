import Testing
import LoupeCore

struct NeighborZoomTests {
    @Test func fitCapturesFromBothSides() {
        var above = NeighborZoom(zoom: 0.2)
        let capturedAbove = above.updateGesture(by: -0.17)
        #expect(capturedAbove)
        #expect(above.zoom == 0)
        let repeatedCue = above.updateGesture(by: 0)
        #expect(!repeatedCue)
        above.endGesture()
        #expect(above.zoom == 0)

        var below = NeighborZoom()
        below.toggleNeighbors()
        let capturedBelow = below.updateGesture(by: 0.68)
        #expect(capturedBelow)
        #expect(below.progress == 0)
        below.endGesture()
        #expect(below.mode == .photo)
        #expect(below.zoom == 0)
    }

    @Test func signedTravelAndContinuousBreakaway() {
        var state = NeighborZoom()
        state.updateGesture(by: -0.10)
        state.updateGesture(by: 0.09, at: 10)
        state.updateGesture(by: -0.10, at: 20)
        #expect(state.progress == 0)
        state.updateGesture(by: -0.006)
        #expect(abs(state.progress * 0.7 - 0.001) < 1e-9)
        let recapturedDuringReversal = state.updateGesture(by: 0.002)
        #expect(!recapturedDuringReversal)
        #expect(abs(state.zoom - 0.001) < 1e-9)

        state.updateGesture(by: 0.08)
        let recapturedAfterClearance = state.updateGesture(by: -0.05)
        #expect(recapturedAfterClearance)
        #expect(state.zoom == 0)
    }

    @Test func timestampedSweepBypassesFitAndUntimedSweepUsesSpatialHold() {
        var timed = NeighborZoom(zoom: 0.2)
        timed.beginGesture(at: 1)
        let capturedDuringSweep = timed.updateGesture(by: -0.28, at: 1.01)
        #expect(!capturedDuringSweep)
        #expect(abs(timed.progress * 0.7 - 0.08) < 1e-9)

        var untimed = NeighborZoom(zoom: 0.2)
        let capturedWithoutTime = untimed.updateGesture(by: -0.28)
        #expect(capturedWithoutTime)
        #expect(abs(untimed.progress * 0.7 - 0.01) < 1e-9)

        var interrupted = NeighborZoom(zoom: 0.2)
        interrupted.beginGesture(at: 1)
        let capturedAfterPause = interrupted.updateGesture(by: -0.28, at: 2)
        #expect(capturedAfterPause)
        #expect(interrupted.progress == untimed.progress)
    }

    @Test func eventPartitionPreservesTravel() {
        var combined = NeighborZoom(zoom: 0.2)
        combined.updateGesture(by: -0.36)
        var divided = NeighborZoom(zoom: 0.2)
        for _ in 0..<12 { divided.updateGesture(by: -0.03) }
        #expect(abs(combined.progress - divided.progress) < 1e-9)
    }

    @Test func gestureCommitCancelAndFreshStart() {
        var state = NeighborZoom()
        state.updateGesture(by: -0.45)
        state.endGesture(commit: false)
        #expect(state.mode == .photo)
        #expect(state.progress == 0)
        state.updateGesture(by: -0.1)
        #expect(state.progress == 0)
        state.updateGesture(by: -0.35)
        state.endGesture()
        #expect(state.mode == .neighbors)
        #expect(!state.isGesturing)
        #expect(state.progress == 1)

        state.updateGesture(by: 0.45)
        state.endGesture(commit: false)
        #expect(state.mode == .neighbors)
        state.updateGesture(by: 0.45)
        state.endGesture()
        #expect(state.mode == .photo)
        #expect(state.zoom == 0)
    }

    @Test func optionPreviewAndPersistentNeighbors() {
        var state = NeighborZoom(zoom: 0.6)
        state.setOptionHeld(true)
        #expect(state.mode == .preview)
        #expect(state.progress == 1)
        state.updateGesture(by: -0.9)
        #expect(!state.isGesturing)
        state.setOptionHeld(false)
        #expect(state.mode == .photo)
        #expect(state.zoom == 0.6)

        state.setOptionHeld(true)
        state.toggleNeighbors()
        state.setOptionHeld(false)
        #expect(state.mode == .neighbors)
        state.openPhoto()
        #expect(state.zoom == 0.6)

        state.setOptionHeld(true)
        state.openPhoto(samePhoto: false)
        state.setOptionHeld(false)
        #expect(state.mode == .photo)
        #expect(state.zoom == 0)
    }

    @Test func limitsAndDiscreteFitRoute() {
        var state = NeighborZoom(zoom: 1, maximumZoom: 0.4)
        #expect(state.zoom == 0.4)
        state.updateGesture(by: 10)
        #expect(state.zoom == 0.4)
        state.updateGesture(by: -0.01)
        #expect(abs(state.zoom - 0.39) < 1e-9)
        state.fit()
        #expect(state.zoom == 0)
        state.step(increasing: false)
        #expect(state.mode == .neighbors)
        state.step(increasing: true)
        #expect(state.mode == .photo)
        #expect(state.zoom == 0)
    }
}
