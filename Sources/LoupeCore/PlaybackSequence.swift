import Foundation

package enum PlaybackSequence {
    package static func mayAdvance(visible: Bool, playing: Bool, ready: Bool,
                                   motionDone: Bool, intervalElapsed: Bool) -> Bool {
        visible && playing && ready && motionDone && intervalElapsed
    }

    package enum Decision: Equatable {
        case waiting
        case waitUntil(TimeInterval)
        case advance
    }

    /// Timing for one photo visit. The caller supplies the same monotonic clock as its presentation receipts.
    package struct Timing {
        package private(set) var firstPresentedAt: TimeInterval?
        private var motion: Motion

        private enum Motion: Equatable { case waiting, needsFinalFrame, complete }

        package init(waitsForCamera: Bool) {
            motion = waitsForCamera ? .waiting : .complete
        }

        package mutating func confirmFirstFrame(at time: TimeInterval) -> Bool {
            guard firstPresentedAt == nil, time.isFinite, time > 0 else { return false }
            firstPresentedAt = time
            return true
        }

        package mutating func useOrdinaryFrame() {
            if motion == .waiting { motion = .complete }
        }

        package mutating func cameraSettled() -> Bool {
            guard motion == .waiting else { return false }
            motion = .needsFinalFrame
            return true
        }

        package mutating func confirmFinalFrame(at time: TimeInterval) -> Bool {
            guard motion == .needsFinalFrame, let firstPresentedAt,
                  time.isFinite, time >= firstPresentedAt else { return false }
            motion = .complete
            return true
        }

        package func decision(visible: Bool, playing: Bool, now: TimeInterval, dwell: TimeInterval) -> Decision {
            guard visible, playing, motion == .complete, let firstPresentedAt,
                  now.isFinite, dwell.isFinite, dwell > 0 else { return .waiting }
            let deadline = firstPresentedAt + dwell
            if PlaybackSequence.mayAdvance(visible: visible, playing: playing, ready: true,
                                           motionDone: true, intervalElapsed: now >= deadline) { return .advance }
            return .waitUntil(deadline)
        }
    }
}
