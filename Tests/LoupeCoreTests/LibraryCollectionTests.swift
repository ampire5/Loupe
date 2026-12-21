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

extension LibraryCollectionTests {
    @Test func mapScoresFollowNaturalOrderAndUseHighestProviderScore() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = try ThumbnailDatabase(directory: directory, thumbSize: 512)
        let index = db.subjectIndex
        var catalog = ""
        try index.db.query("SELECT value FROM meta WHERE key='catalog_id'", []) { catalog = $0.text(0) }
        for (name, score) in [("10.jpg", 0.9), ("2.jpg", 0.2), ("1.jpg", 0.5)] {
            let loc = ThumbnailLocation(volume: "test", folder: "/Album", name: name)
            let id = try db.addFile(loc, stamp: .init(modified: Date(timeIntervalSinceReferenceDate: 1), size: 10))
            for (provider, value) in [("first", score), ("second", score == 0.5 ? 0.65 : 0.1)] {
                _ = try index.importScores([.init(catalog: catalog, file: id, size: 10, modified: 1,
                                                 provider: provider, scores: ["garden": value])])
            }
        }
        let path = index.db.path
        let sets = try await LibraryCollection.readSets(path)
        let item = try #require(sets.first)
        let map = try await LibraryCollection.readMap(path, set: item)
        #expect(map.names == ["1.jpg", "2.jpg", "10.jpg"])
        #expect(map.hits["garden"] == [0, 2])
        #expect(map.scores["garden"] == [0.65, 0.9])
    }
}
