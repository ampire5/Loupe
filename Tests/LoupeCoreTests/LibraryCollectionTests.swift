import Foundation
import Testing
@testable import LoupeCore

@Suite struct LibraryCollectionTests {
    private func item(_ id: Int64, _ path: String) -> LibrarySet {
        LibrarySet(id: id, volume: "sample", path: path, ids: [1,2,3,4,5,6],
                   modified: Date(timeIntervalSince1970: 1_740_000_000))
    }

    @Test func separatesSourceDatesFromFileTimes() {
        let leap = item(1, "/Pictures/A/2024/2024-02-29 Garden.zip")
        #expect(leap.year == 2024 && leap.month == 2 && leap.day == 29)
        #expect(leap.studio == "A")
        #expect(leap.covers == [1,2,4,6])
        let incomplete = item(2, "/Pictures/B/2025/2025-02-29 Lake.zip")
        #expect(incomplete.year == 2025 && incomplete.month == 0)
        let other = item(3, "/Pictures/B/Autumn")
        #expect(other.year == 0 && other.month == 0)
        #expect(other.studio == "B")
        #expect(LibraryCollection.months([other], byModification: true).first?.month == 2)
    }

    @Test func ordersMonthsStudiosAndDays() {
        let rows = [item(1, "/B/2024/2024-03-03 Spring"), item(2, "/A/2024/2024-03-04 Trees"),
                    item(3, "/A/2024/2024-03-20 Gardens"), item(4, "/C/2024/2024-06-01 Sky"),
                    item(5, "/C/2024/Lake")]
        let groups = LibraryCollection.months(rows, byModification: false)
        #expect(groups.map(\.month) == [6,3,0])
        #expect(groups[1].studios.map(\.name) == ["A","B"])
        #expect(groups[1].studios[0].sets.map(\.id) == [3,2])
    }

    @Test func mapRetainsOnlyMatchingPhotosInSourceOrder() {
        let map = LibraryMap(ids: [2,4,7], names: ["1.jpg","2.jpg","10.jpg"], hits: ["landscape":[0,2]],
                             folder: URL(fileURLWithPath: "/Images/Summer.zip", isDirectory: true))
        let selected = map.photos(map.hits["landscape"] ?? [])
        #expect(selected.map(\.title) == ["1.jpg","10.jpg"])
        #expect(selected.allSatisfy { $0.files.count == 1 && $0.total == 3 })
        #expect(map.photos([-1, 3]).isEmpty)
    }
}
