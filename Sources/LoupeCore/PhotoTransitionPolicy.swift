/// The photo changes immediately when any condition makes a decorative transition unsuitable.
package enum PhotoTransitionPolicy {
    package static func allows(durationMS: Int, repeated: Bool, scrubbing: Bool, reduceMotion: Bool, rapid: Bool) -> Bool {
        durationMS > 0 && !repeated && !scrubbing && !reduceMotion && !rapid
    }

    /// Observes requests at the input boundary, including those a step gate drops. A wheel burst
    /// uses the existing wheel push separator. Distinct presses and gestures have their own boundaries.
    package struct Cadence {
        private var lastInput: Double?
        private var lastWheelInput: Double?

        package init() {}

        package mutating func record(at time: Double, wheel: Bool) -> Bool {
            guard time.isFinite, time >= 0, lastInput.map({ time >= $0 }) ?? true else { return true }
            defer {
                lastInput = time
                lastWheelInput = wheel ? time : nil
            }
            return wheel && !EndBump.isFreshNotch(at: time, previous: lastWheelInput)
        }
    }
}
