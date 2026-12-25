import AppKit

/// MouseService can mark native TB900 ring events without altering their scroll
/// distance. Two ring reports make a photo step; scrolling views keep the full
/// original events, including the system's acceleration.
struct PhotoWheelInput {
    static let ringTag: Int64 = 0x544239303052494E
    private var pendingDirection = 0

    mutating func acceptsStep(_ event: NSEvent) -> Bool {
        guard !event.hasPreciseScrollingDeltas, event.phase.isEmpty, event.momentumPhase.isEmpty,
              event.cgEvent?.getIntegerValueField(.eventSourceUserData) == Self.ringTag else {
            reset()
            return true
        }
        let delta = event.scrollingDeltaY
        guard delta != 0 else { return true }
        let direction = delta > 0 ? 1 : -1
        if pendingDirection == direction {
            reset()
            return true
        }
        pendingDirection = direction
        return false
    }

    mutating func reset() { pendingDirection = 0 }
}
