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
        private var fast = false
        private var interval: Double?

        /// Leave a settling interval for the next outgoing capture. With
        /// 500 ms effects and 340 ms steps the unbounded effect lost every
        /// second source on M4 Max (see --cadence-check).
        package func durationMS(limit: Int) -> Int {
            guard let interval, interval < Double(limit) / 600 else { return limit }
            return min(limit, Int((interval * 600).rounded()))
        }

        package init() {}

        package private(set) var cameraRapid = false

        package mutating func record(at time: Double, debounceMS: Int = 160, resumeMS: Int = 240) -> Bool {
            guard time.isFinite, time >= 0, lastStep.map({ time >= $0 }) ?? true else { cameraRapid = true; return true }
            defer { lastStep = time }
            guard let lastStep else { return false }
            interval = time - lastStep
            let elapsed = time - lastStep
            cameraRapid = elapsed < (cameraRapid ? Self.settlingInterval : 0.16)
            let threshold = fast ? max(debounceMS, resumeMS) : debounceMS
            fast = debounceMS > 0 && elapsed < Double(threshold) / 1000
            return fast
        }
    }
}
