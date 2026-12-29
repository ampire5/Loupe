/// The photo changes immediately when any condition makes a decorative transition unsuitable.
package enum PhotoTransitionPolicy {
    package static func allows(durationMS: Int, repeated: Bool, scrubbing: Bool, reduceMotion: Bool, rapid: Bool) -> Bool {
        durationMS > 0 && !repeated && !scrubbing && !reduceMotion && !rapid
    }

    /// Classify accepted manual steps, independent of their device. Input never
    /// waits for a timer. Separate entry/release thresholds avoid flapping.
    package struct Cadence {
        package static let settlingInterval = 0.24
        private var lastStep: Double?
        private var lastDirection: Int?
        private var fast = false
        private var interval: Double?
        private var reversalFloorMS = 0
        private var previousRingGap: Double?
        private var ringCorrectionMS = 0.0

        /// Leave a settling interval for the next outgoing capture. With
        /// 500 ms effects and 340 ms steps the unbounded effect lost every
        /// second source on M4 Max (see --cadence-check).
        package func durationMS(limit: Int, reusableFlow: Bool = false) -> Int {
            // A frozen optical-flow destination can supply the next source even
            // before the final still. Keep a small margin for delivery jitter.
            guard let interval, interval < Double(limit) / 600 else { return limit }
            // At 340 ms per notch on M4 Max a 34 ms margin lost two of
            // six transitions. Reserve five 60 Hz ticks for the final still.
            let budget = reusableFlow ? max(interval * 600, interval * 1000 - 85) : interval * 600
            return min(limit, max(1, reversalFloorMS, Int((budget + ringCorrectionMS).rounded())))
        }

        package init() {}

        package private(set) var cameraRapid = false

        package mutating func record(at time: Double, direction: Int? = nil,
                                     debounceMS: Int = 160, resumeMS: Int = 240, ring: Bool = false) -> Bool {
            guard time.isFinite, time >= 0, lastStep.map({ time >= $0 }) ?? true else { cameraRapid = true; return true }
            defer { lastStep = time; lastDirection = direction }
            guard let lastStep else { return false }
            let elapsed = time - lastStep
            // A slightly early notch shortens one gap and lengthens the next.
            // Average that pair for animation only. Let an early step blend a
            // little longer and a late one catch up, without delaying input.
            interval = elapsed
            ringCorrectionMS = 0
            if ring, let previousRingGap, elapsed > 0,
               max(elapsed, previousRingGap) <= 1.5 * min(elapsed, previousRingGap) {
                let mean = (elapsed + previousRingGap) / 2
                interval = mean
                ringCorrectionMS = (mean - elapsed) * 500
            }
            previousRingGap = ring ? elapsed : nil
            cameraRapid = elapsed < (cameraRapid ? Self.settlingInterval : 0.16)
            // Turning back is a deliberate comparison, even within a fast burst.
            // Keep pacing the effect to the input interval, but do not suppress it.
            if let direction, let lastDirection, direction != lastDirection {
                // A very short opposite step must leave enough time for the
                // effect's first drawable instead of shrinking to one frame.
                reversalFloorMS = elapsed < Double(debounceMS) / 1000 ? debounceMS : 0
                fast = false
                return false
            }
            reversalFloorMS = 0
            let threshold = fast ? max(debounceMS, resumeMS) : debounceMS
            fast = debounceMS > 0 && elapsed < Double(threshold) / 1000
            return fast
        }
    }
}
