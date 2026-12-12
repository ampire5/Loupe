/// The photo changes immediately when any condition makes a decorative transition unsuitable.
package enum PhotoTransitionPolicy {
    package static func allows(durationMS: Int, repeated: Bool, scrubbing: Bool, reduceMotion: Bool, rapid: Bool) -> Bool {
        durationMS > 0 && !repeated && !scrubbing && !reduceMotion && !rapid
    }

    /// Observes requests at the input boundary, including those a step gate drops. A pause is
    /// evaluated only when the next input arrives, using the existing wheel push separator.
    package struct Cadence {
        private var lastInput: Double?

        package init() {}

        package mutating func record(at time: Double) -> Bool {
            guard time.isFinite, time >= 0, lastInput.map({ time >= $0 }) ?? true else { return true }
            defer { lastInput = time }
            return !EndBump.isFreshNotch(at: time, previous: lastInput)
        }
    }
}
