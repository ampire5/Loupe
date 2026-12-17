#if DEBUG
/// Maps logical tabs to stable WebKit slots, oldest selection first.
struct LabTabPool {
    private var residents: [(id: Int, slot: Int)] = []
    private var freeSlots: [Int]

    init(capacity: Int) {
        precondition(capacity > 0)
        freeSlots = Array((0..<capacity).reversed())
    }

    var count: Int { residents.count }

    @discardableResult
    mutating func select(_ id: Int) -> (slot: Int, evicted: Int?, hit: Bool) {
        if let index = residents.firstIndex(where: { $0.id == id }) {
            let resident = residents.remove(at: index)
            residents.append(resident)
            return (resident.slot, nil, true)
        }
        if let slot = freeSlots.popLast() {
            residents.append((id, slot))
            return (slot, nil, false)
        }
        let oldest = residents.removeFirst()
        residents.append((id, oldest.slot))
        return (oldest.slot, oldest.id, false)
    }

    @discardableResult
    mutating func close(_ id: Int) -> Int? {
        guard let index = residents.firstIndex(where: { $0.id == id }) else { return nil }
        let slot = residents.remove(at: index).slot
        freeSlots.append(slot)
        return slot
    }
}
#endif
