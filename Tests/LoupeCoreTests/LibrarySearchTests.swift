import Foundation
import Testing
@testable import LoupeCore

@Suite struct LibrarySearchTests {
    @Test func splitsAtUnknownPhotosAndKeepsSingletons() {
        let folder = URL(fileURLWithPath: "/Album", isDirectory: true)
        func groups(_ view: LibraryView) -> [LibraryGroup] {
            LibraryGroup.groups(folder: folder, names: ["10.jpg", "3.jpg", "1.jpg", "2.jpg"],
                                matches: ["10.jpg", "1.jpg", "2.jpg"], view: view)
        }
        #expect(groups(.episodes).map { $0.files.map(\.lastPathComponent) } == [["1.jpg", "2.jpg"], ["10.jpg"]])
        #expect(groups(.sets).map(\.total) == [4])
        #expect(groups(.photos).count == 3)
    }

    @Test func separateClassifierCanJoinDetectionsButNeverReviveStaleResults() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try ThumbnailDatabase(directory: dir, thumbSize: 512)
        let loc = ThumbnailLocation(volume: "test", folder: "/Album", name: "1.jpg")
        let stamp = FileStamp(modified: Date(timeIntervalSinceReferenceDate: 101), size: 1000)
        let id = try db.addFile(loc, stamp: stamp)
        let index = db.subjectIndex
        var catalog = ""
        try index.db.query("SELECT value FROM meta WHERE key='catalog_id'", []) { catalog = $0.text(0) }
        func annotation(_ version: String, _ score: Double) -> LibraryScores {
            .init(catalog: version, file: id, size: 1000, modified: 101, provider: "test", scores: ["play": score])
        }
        func search(_ kinds: [SubjectKind]) throws -> [Int64] {
            try index.page(kinds: kinds, label: "play", minimum: 0.5, after: 0, limit: 5).map(\.id)
        }
        #expect(try index.importScores([annotation("wrong", 1), annotation(catalog, 1.1)]) == 0)
        #expect(try index.importScores([annotation(catalog, 0.6)]) == 1)
        #expect(try index.importScores([annotation(catalog, 0.1)], passive: true) == 0)
        #expect(try search([]) == [id])
        #expect(try search([.face]).isEmpty)
        let boxes = SubjectBoxes(faces: [CGRect(x: 0, y: 0, width: 1, height: 1)], people: [], objects: [], saliency: [])
        try db.putSubjects([(id, boxes)])
        #expect(try search([.face]) == [id])
        #expect(try index.importScores([annotation(catalog, 0.2)]) == 1)
        #expect(try index.labels(minimum: 0.1) == ["play": 1])
        #expect(try search([]).isEmpty)
        _ = try db.addFile(loc, stamp: .init(modified: stamp.modified, size: 1001))
        #expect(try index.labels(minimum: 0).isEmpty)
        #expect(try index.importScores([annotation(catalog, 1)]) == 0)
    }

    @Test func realLocalFolderIndexesAndResolvesWithoutExternalLabels() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let url = dir.appendingPathComponent("sample.jpg")
        try TestJPEGs.gradient(width: 640, height: 480).write(to: url)
        let store = ThumbnailStore(directory: dir, reader: FileReader(threads: 1), thumbSize: 512, limitBytes: 8_000_000)
        #expect(try await store.indexLibraryFile(url, setup: DetectorSetup()))
        #expect(try await !store.indexLibraryFile(url, setup: DetectorSetup()))
        #expect(await store.catalogThumbnail(url, maxPixel: 80) != nil)
        let location = try #require(ThumbnailLocation.resolve(url))
        let db = try ThumbnailDatabase(directory: dir, thumbSize: 512)
        let record = try #require(try db.file(at: location))
        var boxes = try #require(try db.subjects([record.id])[record.id])
        boxes.faces = [.init(x: 0, y: 0, width: 0.4, height: 0.4)]
        try db.putSubjects([(record.id, boxes)])
        let matches = try await store.librarySearch(kinds: [.face], label: nil, minimum: 0.5, view: .photos)
        #expect(matches.offline == 0)
        let result = try #require(matches.groups.first?.files.first)
        #expect(result.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path)
    }
}

@Suite struct LibraryFacetTests {
    @Test func bilingualLookupAndAliases() {
        let term = LibraryTerm(en: "Winter trees", ru: "Зимние ёлки", group: "subjects", aliases: ["firs", "хвоя"])
        for s in ["ёлк", "ЕЛКИ", "TREE", "Хво", "firs", "winter ёлки"] { #expect(term.matches(s)) }
        #expect(!term.matches("summer"))
        #expect(Config.parse("category-language=ru").0.categoryLanguage == "ru")
    }

    @Test func peopleAndSubjectsRespectPhotoAndFolderScope() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try ThumbnailDatabase(directory: dir, thumbSize: 512)
        let index = db.subjectIndex
        var catalog = ""
        try index.db.query("SELECT value FROM meta WHERE key='catalog_id'", []) { catalog = $0.text(0) }
        let loc = ThumbnailLocation(volume: "v", folder: "/A", name: "1.jpg")
        for (i, scores) in [["person:Robin": 0.9, "walk": 0.7], ["person:Alex": 0.9, "play": 0.8],
                            ["person:Robin": 0.9, "play": 0.9]].enumerated() {
            let path = ThumbnailLocation(volume: "v", folder: i == 2 ? "/B" : "/A", name: "\(i+1).jpg")
            let id = try db.addFile(path, stamp: .init(modified: Date(timeIntervalSinceReferenceDate: 1), size: 1))
            _ = try index.importScores([.init(catalog: catalog, file: id, size: 1, modified: 1,
                                             provider: "demo", scores: scores)])
        }
        var query = LibraryFilter()
        query.labels = ["person:Robin", "play"]
        func files() throws -> [String] {
            var names: [String] = []
            try index.forEachMatch(query, location: loc) { names.append($0.name) }
            return names
        }
        #expect(try files() == ["3.jpg"])
        query.wholeSet = true
        #expect(try files() == ["2.jpg","3.jpg"])
        query.labels = ["play"]
        #expect(try index.facets(query, location: nil).first { $0.id == "person:Robin" }?.count == 2)
        query.labels.insert("person:Robin")
        query.labels.insert("person:Alex")
        #expect(try files() == ["2.jpg"])
        query.labels = ["play", "walk"]
        #expect(try files().isEmpty)
        query.labels = []
        query.folder = dir
        #expect(try index.facets(query, location: loc).first { $0.id == "play" }?.count == 1)
        query.photo = dir.appendingPathComponent(loc.name)
        #expect(try index.facets(query, location: loc).map(\.id).sorted() == ["person:Robin", "walk"])
        #expect(try index.facets(query, location: nil).isEmpty)
    }
}

extension LibrarySearchTests {
    @Test func archiveClassifierUsesRealPreviewsAndPreservesMemberKeys() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = root.appendingPathComponent("photos.ZIP", isDirectory: false)
        let jpeg = try TestJPEGs.gradient(width: 640, height: 480)
        try ZipFixture.make([.init(name: "A/1.jpg", data: jpeg), .init(name: "B/1.jpg", data: jpeg, method: 0),
                             .init(name: "note.txt", data: Data([7]))]).write(to: archive)
        #expect(try ArchivePath.libraryArchiveStamp(archive) != nil)
        let folder = root.appendingPathComponent("folder.zip", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        #expect(try ArchivePath.libraryArchiveStamp(folder) == nil)
        let store = ThumbnailStore(directory: root, reader: FileReader(threads: 1), thumbSize: 320, limitBytes: 8_000_000)
        let entries = try ArchiveReader.shared.entries(of: archive)
        #expect(entries.count == 2)
        var paths = Set<String>()
        for entry in entries {
            _ = try await store.indexLibraryFile(entry.url, setup: DetectorSetup())
            let input = try #require(try await store.classifierInput(entry.url, archiveWork: root))
            let row = try #require(try JSONSerialization.jsonObject(with: input) as? [String: Any])
            let path = try #require(row["path"] as? String)
            paths.insert(path)
            #expect(row["preview"] as? Bool == true)
            #expect(row["size"] as? Int == jpeg.count)
            #expect(try ThumbnailMaker.decodeImage(Data(contentsOf: URL(fileURLWithPath: path))) != nil)
        }
        #expect(paths.count == 2)
        let photos = try await store.reviewPhotos(archive, provider: "test")
        #expect(photos.map(\.url.lastPathComponent) == ["A∕1.jpg", "B∕1.jpg"])
    }
}
