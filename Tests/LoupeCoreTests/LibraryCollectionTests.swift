import Foundation
import Testing
@testable import LoupeCore

@Suite struct LibraryCollectionTests {
    @Test func directoryAttentionUsesFamilyAndSupportsOlderTerms() throws {
        let json = #"{"garden":{"en":"Garden","ru":"Сад","group":"stories","aliases":[]},"count:cat:1":{"en":"Cat","ru":"Кот","group":"counts","aliases":[],"attention":80}}"#
        let terms = try JSONDecoder().decode([String: LibraryTerm].self, from: Data(json.utf8))
        #expect(LibraryObjects.attention("object:cat", terms: terms) == 80)
        #expect(LibraryObjects.attention("count:cat:3", terms: terms) == 80)
        #expect(LibraryObjects.attention("garden", terms: terms) == nil)
    }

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
        let topic = try await LibraryCollection.readTopic(path, label: "garden", sets: sets)
        let album = try #require(topic.albums[item.id])
        #expect(album.offline)
        #expect(album.ids == [map.ids[0], map.ids[2]])
        #expect(map.names == ["1.jpg", "2.jpg", "10.jpg"])
        #expect(map.hits["garden"] == [0, 2])
        #expect(map.scores["garden"] == [0.65, 0.9])
    }

    @Test func findsCachedPortraitBeyondFirstTwelveOnDisconnectedVolume() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try ThumbnailDatabase(directory: dir, thumbSize: 512)
        let index = db.subjectIndex
        var catalog = ""
        try index.db.query("SELECT value FROM meta WHERE key='catalog_id'", []) { catalog = $0.text(0) }
        let stamp = FileStamp(modified: Date(timeIntervalSinceReferenceDate: 1), size: 10)
        let label = "person:Example"
        var last: Int64 = 0
        for n in 1...13 {
            last = try db.addFile(.init(volume: "missing", folder: "/Set", name: "\(n).jpg"), stamp: stamp)
            _ = try index.importScores([.init(catalog: catalog, file: last, size: 10, modified: 1,
                provider: "example", scores: [label: 1 - Double(n) / 100])])
        }
        let info = ImageInfo(pixelSize: PixelSize(width: 20, height: 10), typeIdentifier: "public.jpeg",
                             isProgressive: false, fileSize: 10, colorSpaceName: nil)
        try db.put([(last, stamp, Data([1,2,3]), info)])
        let facets = try await LibraryCollection.readFacets(index.db.path, LibraryFilter(), nil)
        #expect(facets.first?.offline == 13)
        let options = try await LibraryCollection.alternatives(index.db.path, label: label)
        #expect(options.cached == [last])
        #expect(options.mounted.isEmpty)
    }
}

extension LibraryCollectionTests {
    @Test func objectFamiliesIntersectGenresAndCountEachPhotoOnce() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try ThumbnailDatabase(directory: dir, thumbSize: 512)
        let index = db.subjectIndex
        var ids = [Int64]()
        let rect = CGRect(x: 0, y: 0, width: 1, height: 1)
        for n in 1...4 {
            let loc = ThumbnailLocation(volume: "missing", folder: n == 4 ? "/Other" : "/Album", name: "\(n).jpg")
            let id = try db.addFile(loc, stamp: .init(modified: Date(), size: 10))
            ids.append(id)
            if n == 1 || n == 4 {
                try db.putSubjects([(id, SubjectBoxes(faces: [rect,rect], people: [], objects: [], saliency: [rect]))])
            }
            for key in [["garden", "count:face:2", "object:face"], ["count:face:1"], ["garden"], []][n-1] {
                try index.db.run("INSERT INTO library_scores VALUES(?,'demo',?,0.8)", [.int(id), .text(key)])
            }
        }
        let path = index.db.path
        let sets = try await LibraryCollection.readSets(path)
        #expect(sets.count == 2)
        let tags = try await LibraryCollection.readFacets(path, LibraryFilter(), nil)
        #expect(!tags.contains { $0.id == "object:saliency" })
        let face = try #require(tags.first { $0.id == "object:face" })
        #expect(face.count == 3 && face.offline == 3)
        let topic = try await LibraryCollection.readTopic(path, label: face.id, sets: sets)
        let set = try #require(sets.first { $0.path == "/Album" })
        #expect(topic.albums[set.id]?.ids == Array(ids.prefix(2)))
        let map = try await LibraryCollection.readMap(path, set: set)
        #expect(map.hits[face.id] == [0,1])
        #expect(map.scores[face.id] == [1,0.8])
        var f = LibraryFilter()
        f.labels = ["garden"]
        #expect(try index.facets(f, location: nil).first { $0.id == face.id }?.count == 1)
        f.labels.insert(face.id)
        let hits = try await LibraryCollection.readHits(path, f, nil)
        #expect(hits.values.flatMap { $0 } == ["1.jpg"])
        f.labels = ["garden", "count:face:1"]
        #expect(try await LibraryCollection.readHits(path, f, nil).isEmpty)
    }
}

extension LibraryCollectionTests {
    @Test func coverQuotaDeduplicatesProvidersBeforeStopping() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try ThumbnailDatabase(directory: dir, thumbSize: 320)
        let sql = db.subjectIndex.db
        let stamp = FileStamp(modified: Date(timeIntervalSinceReferenceDate: 1), size: 10)
        let info = ImageInfo(pixelSize: PixelSize(width: 20, height: 10), typeIdentifier: "public.jpeg",
                             isProgressive: false, fileSize: 10, colorSpaceName: nil)
        var ids = [Int64]()
        for n in 0..<30 {
            let id = try db.addFile(.init(volume: "missing", folder: "/Set", name: "\(n).jpg"), stamp: stamp)
            for provider in ["a", "b"] {
                try sql.run("INSERT INTO library_scores VALUES(?,?,'garden',?)",
                            [.int(id), .text(provider), .double(1 - Double(n) / 100)])
            }
            if n.isMultiple(of: 2) { ids.append(id) }
        }
        try db.put(ids.map { ($0, stamp, Data([1,2,3]), info) })
        let options = try await LibraryCollection.alternatives(sql.path, label: "garden")
        #expect(options.cached == Array(ids.prefix(12)))
        #expect(options.mounted.isEmpty)
    }

    @Test func earlyQueryResetAllowsStatementReuse() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let db = try SQLiteConnection(path: url.path, pragmas: [])
        let sql = "WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<100) SELECT i FROM n"
        for limit in [3,12,100] {
            var rows = [Int64]()
            try db.queryWhile(sql, []) {
                rows.append($0.int(0))
                return rows.count < limit
            }
            #expect(rows == (1...limit).map(Int64.init))
        }
    }
}
