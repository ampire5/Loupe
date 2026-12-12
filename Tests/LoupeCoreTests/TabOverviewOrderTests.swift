import Testing
@testable import LoupeCore

struct TabOverviewOrderTests {
    @Test func pinnedTabsKeepTheirRelativeNativeOrder() {
        #expect(TabOverviewOrder.grouped([7, 3, 2, 9], pinned: [2, 3, 8]) == [3, 2, 7, 9])
    }

    @Test func movesInBothDirectionsUsingOriginalGaps() {
        let tabs = [3, 2, 7, 9]
        #expect(TabOverviewOrder.moving(7, toGap: 4, in: tabs, pinned: [2, 3]) == [3, 2, 9, 7])
        #expect(TabOverviewOrder.moving(2, toGap: 0, in: tabs, pinned: [2, 3]) == [2, 3, 7, 9])
    }

    @Test func rejectsCrossingPinsAndStaleOrUnchangedDestinations() {
        let tabs = [3, 2, 7, 9]
        #expect(TabOverviewOrder.moving(3, toGap: 3, in: tabs, pinned: [2, 3]) == nil)
        #expect(TabOverviewOrder.moving(9, toGap: 1, in: tabs, pinned: [2, 3]) == nil)
        #expect(TabOverviewOrder.moving(8, toGap: 0, in: tabs, pinned: [2, 3]) == nil)
        #expect(TabOverviewOrder.moving(7, toGap: 3, in: tabs, pinned: [2, 3]) == nil)
        #expect(TabOverviewOrder.moving(7, toGap: 5, in: tabs, pinned: [2, 3]) == nil)
    }
}
