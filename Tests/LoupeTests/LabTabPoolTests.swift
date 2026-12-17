#if DEBUG
import Testing
@testable import Loupe

struct LabTabPoolTests {
    @Test func twentyTabsCycleThroughThreeSlots() {
        var pool = LabTabPool(capacity: 3)
        #expect(pool.count == 0)
        for id in 0..<20 {
            let result = pool.select(id)
            #expect(result.slot == id % 3)
            #expect(result.evicted == (id < 3 ? nil : id - 3))
            #expect(!result.hit)
            #expect(pool.count == min(id + 1, 3))
        }
    }

    @Test func hitsKeepTheirSlotAndPromoteToMostRecentlyUsed() {
        var pool = LabTabPool(capacity: 3)
        for id in [10, 20, 30] { pool.select(id) }
        for _ in 0..<2 {
            let hit = pool.select(10)
            #expect(hit.hit)
            #expect(hit.slot == 0)
            #expect(hit.evicted == nil)
            #expect(pool.count == 3)
        }
        let replacement = pool.select(40)
        #expect(replacement.slot == 1)
        #expect(replacement.evicted == 20)
        let revisit = pool.select(20)
        #expect(!revisit.hit)
        #expect(revisit.evicted == 30)
        #expect(revisit.slot == 2)
    }

    @Test func closeFreesOnlyItsSlotAndPreservesRecency() {
        var pool = LabTabPool(capacity: 3)
        for id in [10, 20, 30, 10] { pool.select(id) }
        let freed = pool.close(30)
        #expect(freed == 2)
        let repeated = pool.close(30)
        #expect(repeated == nil)
        #expect(pool.count == 2)
        let next = pool.select(40)
        #expect(next.slot == freed)
        #expect(next.evicted == nil)
        #expect(!next.hit)
        let replacement = pool.select(50)
        #expect(replacement.evicted == 20)
        #expect(pool.count == 3)
    }
}
#endif
