import Testing
import Foundation
import SQLite3
import HomeScreenModel
@testable import LoupeCore

@Suite struct ThumbnailDatabaseTests {
    /// A clock that ticks one second per reading, so `last_access` order follows call order.
    final class Clock {
        private var seconds = 800_000_000.0
        func now() -> Date {
            seconds += 1
            return Date(timeIntervalSinceReferenceDate: seconds)
        }
    }

    private let fm = FileManager.default
    private let folderX = ThumbnailLocation(volume: "net://user@server/L$", folder: "/Album", name: "")
    private let folderY = ThumbnailLocation(volume: "uuid:ABCD-1234", folder: "/2024/05", name: "")
    private let folderZ = ThumbnailLocation(volume: "net://user@server/L$", folder: "/Other", name: "")

    @Test func openingWaitsForBriefCatalogHeaderLock() async throws {
        let directory = tempDir()
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: directory) }
        let path = directory.appendingPathComponent("Catalog.db").path
        let (ready, signal) = AsyncStream<Void>.makeStream()
        let lock = Task.detached {
            defer { signal.finish() }
            let db = try SQLiteConnection(path: path, pragmas: [])
            try db.execute("BEGIN EXCLUSIVE")
            signal.yield(())
            try await Task.sleep(for: .milliseconds(100))
            try db.execute("ROLLBACK")
        }
        for await _ in ready { break }
        let opened = Task.detached {
            let database = try ThumbnailDatabase(directory: directory, thumbSize: 512)
            return try database.storedBytes()
        }
        try await lock.value
        #expect(try await opened.value == 0)
    }

    private func tempDir() -> URL {
        fm.temporaryDirectory.appendingPathComponent("loupe-thumbdb-\(UUID().uuidString)")
    }

    private func open(_ dir: URL, thumbSize: Int = 512, clock: Clock = Clock()) throws -> ThumbnailDatabase {
        try ThumbnailDatabase(directory: dir, thumbSize: thumbSize, now: clock.now)
    }

    /// Mtimes with a fractional part, as listings give them, so the round trip has to be exact.
    private func stamp(_ n: Int, size: Int? = nil) -> FileStamp {
        FileStamp(modified: Date(timeIntervalSinceReferenceDate: 700_000_000.123_456_7 + Double(n)),
                  size: size ?? 1_000_000 + n)
    }

    /// The stamp `listing` gives a file: fixed by its name, so any listing of it agrees.
    private func stamp(of name: String) -> FileStamp {
        stamp(name.unicodeScalars.reduce(0) { $0 * 31 + Int($1.value) } % 1_000_000)
    }

    private func listing(_ names: [String]) -> [(name: String, stamp: FileStamp)] {
        names.map { (name: $0, stamp: stamp(of: $0)) }
    }

    private func info(_ n: Int, colorSpace: String? = "sRGB IEC61966-2.1") -> ImageInfo {
        ImageInfo(pixelSize: PixelSize(width: 6000 + n, height: 4000 + n), typeIdentifier: "public.jpeg",
                  isProgressive: n % 2 == 1, fileSize: 1_000_000 + n, colorSpaceName: colorSpace)
    }

    private func jpeg(_ n: Int, bytes: Int = 1000) -> Data { Data(repeating: UInt8(n & 0xFF), count: bytes) }

    /// Puts a 1000-byte thumbnail for every name → id, made from the file as `listing` stamps it.
    private func putAll(_ db: ThumbnailDatabase, _ ids: [String: Int64]) throws {
        try db.put(ids.sorted { $0.key < $1.key }.enumerated().map {
            (id: $0.element.value, stamp: stamp(of: $0.element.key), jpeg: jpeg($0.offset), info: info($0.offset))
        })
    }

    private func remove(_ dir: URL, _ names: String...) throws {
        for name in names where fm.fileExists(atPath: dir.appendingPathComponent(name).path) {
            try fm.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    @Test func videoPostersWithLegacyPhotoMetadataAreRefreshed() throws {
        let directory = tempDir()
        let db = try open(directory)
        defer { try? fm.removeItem(at: directory) }
        let names = ["legacy.mp4", "current.mp4", "photo.jpg"]
        let ids = try db.sync(folder: folderX, files: listing(names))
        let legacy = try #require(ids["legacy.mp4"])
        let current = try #require(ids["current.mp4"])
        let photo = try #require(ids["photo.jpg"])
        let posterInfo = ImageInfo(pixelSize: PixelSize(width: 160, height: 90), typeIdentifier: "public.movie",
                                   isProgressive: false, fileSize: stamp(of: names[0]).size, colorSpaceName: "sRGB")
        var streamInfo = ImageInfo(pixelSize: PixelSize(width: 1280, height: 720), typeIdentifier: "public.movie",
                                   isProgressive: false, fileSize: stamp(of: names[1]).size, colorSpaceName: nil)
        streamInfo.facts = FileFacts(width: 1280, height: 720, duration: 1, codec: "H.264", fps: 25)
        try db.put([(legacy, stamp(of: names[0]), jpeg(0), posterInfo),
                    (current, stamp(of: names[1]), jpeg(1), streamInfo),
                    (photo, stamp(of: names[2]), jpeg(2), info(2))])

        #expect(try db.thumbnail(legacy) == nil)
        #expect(try db.imageHeaders([legacy])[legacy]?.browserFacts == nil)
        #expect(try db.thumbnail(photo)?.jpeg == jpeg(2))
        let facts = try #require(db.facts([current], includingHeader: true)[current])
        #expect(FileFactsText.stream(facts) == "HD · 25p · H.264")
        #expect(facts.orientation == nil)
        #expect(facts.progressive == nil)
        #expect(try db.thumbnail(current)?.jpeg == jpeg(1))
    }

    @Test func syncReturnsIDsAndKeepsThem() throws {
        let dir = tempDir()
        let names = ["a.jpg", "b.jpg", "c.jpg"]
        let first: [String: Int64]
        do {
            let db = try open(dir)
            first = try db.sync(folder: folderX, files: listing(names))
            #expect(Set(first.keys) == Set(names))
            #expect(Set(first.values).count == 3)
            #expect(try db.sync(folder: folderX, files: listing(names)) == first)
            let other = try db.sync(folder: folderY, files: listing(names))
            #expect(Set(other.values).isDisjoint(with: first.values))
        }
        let reopened = try open(dir)
        #expect(try reopened.sync(folder: folderX, files: listing(names)) == first)
    }

    @Test func changedStampDropsThumb() throws {
        let db = try open(tempDir())
        let names = ["a.jpg", "b.jpg", "c.jpg"]
        let ids = try db.sync(folder: folderX, files: listing(names))
        try putAll(db, ids)
        var files = listing(names)
        files[0].stamp = stamp(0, size: 5)                                       // size changed
        files[1].stamp = FileStamp(modified: files[1].stamp.modified.addingTimeInterval(1e-6),
                                   size: files[1].stamp.size)                    // mtime changed
        let again = try db.sync(folder: folderX, files: files)
        #expect(again == ids)
        #expect(try db.hasThumbnail(Array(ids.values)) == [ids["c.jpg"]!])
        #expect(try db.thumbnail(ids["a.jpg"]!) == nil)
        #expect(try db.sync(folder: folderX, files: files) == ids)                // the new stamps were stored
        #expect(try db.hasThumbnail(Array(ids.values)) == [ids["c.jpg"]!])
    }

    @Test func orphansDeletedOnSync() throws {
        let db = try open(tempDir())
        let all = listing(["a.jpg", "b.jpg", "c.jpg"])
        let withoutB = all.filter { $0.name != "b.jpg" }                          // same stamps for a and c
        let ids = try db.sync(folder: folderX, files: all)
        try putAll(db, ids)
        let remaining = try db.sync(folder: folderX, files: withoutB)
        #expect(remaining == ids.filter { $0.key != "b.jpg" })
        #expect(try db.hasThumbnail(Array(ids.values)) == [ids["a.jpg"]!, ids["c.jpg"]!])
        let back = try db.sync(folder: folderX, files: all)
        #expect(back["b.jpg"] != ids["b.jpg"])                                    // a new row, ids never reused
        #expect(try db.hasThumbnail([back["b.jpg"]!]).isEmpty)
    }

    @Test func restoredTabsOnlyUseCachedImagesInsideTheirOwnFolder() throws {
        let db = try open(tempDir())
        let sibling = ThumbnailLocation(volume: folderX.volume, folder: "/AlbumOther", name: "")
        try putAll(db, db.sync(folder: sibling, files: listing(["other.jpg"])))
        #expect(try db.restoredCover(folderX, file: false) == nil)
        let child = folderX.subfolder("Child")
        try putAll(db, db.sync(folder: child, files: listing(["sample.jpg"])))
        #expect(try db.restoredCover(folderX, file: false) == jpeg(0))
        #expect(try db.restoredCover(child.sibling("sample.jpg"), file: true) == jpeg(0))
        #expect(try db.restoredCover(child.sibling("missing.jpg"), file: true) == nil)
    }

    @Test func putAndGetThumbnail() throws {
        let db = try open(tempDir())
        let ids = try db.sync(folder: folderX, files: listing(["a.jpg", "b.jpg"]))
        let a = ids["a.jpg"]!, b = ids["b.jpg"]!
        try db.put([(id: a, stamp: stamp(of: "a.jpg"), jpeg: jpeg(7, bytes: 50_000), info: info(1)),
                    (id: b, stamp: stamp(of: "b.jpg"), jpeg: jpeg(8), info: info(2, colorSpace: nil))])
        let gotA = try #require(try db.thumbnail(a))
        #expect(gotA.jpeg == jpeg(7, bytes: 50_000))
        #expect(gotA.info == info(1))
        let gotB = try #require(try db.thumbnail(b))
        #expect(gotB.info == info(2, colorSpace: nil))
        #expect(try db.thumbnail(a + b + 100) == nil)
        try db.put([(id: a, stamp: stamp(of: "a.jpg"), jpeg: jpeg(9), info: info(3))])                      // replaces
        #expect(try db.thumbnail(a)?.jpeg == jpeg(9))
        #expect(try db.thumbnail(a)?.info == info(3))
        #expect(try db.hasThumbnail([]) == [])
    }

    /// A photo's facts travel with its thumbnail, can come later on their own, and go when the file changes.
    @Test func factsBesideTheThumbnail() throws {
        let db = try open(tempDir())
        let ids = try db.sync(folder: folderX, files: listing(["a.jpg", "b.jpg"]))
        let a = ids["a.jpg"]!, b = ids["b.jpg"]!
        var withFacts = info(1)
        withFacts.facts = FileFacts(width: 6001, height: 4001, camera: "SONY ILCE-7M4", iso: 400)
        try db.put([(id: a, stamp: stamp(of: "a.jpg"), jpeg: jpeg(7), info: withFacts),
                    (id: b, stamp: stamp(of: "b.jpg"), jpeg: jpeg(8), info: info(2))])
        #expect(try db.thumbnail(a)?.info.facts == withFacts.facts)
        #expect(try db.thumbnail(b)?.info.facts == nil)
        try db.putFacts([(id: b, facts: FileFacts(iso: 100))])
        #expect(try db.facts([a, b]) == [a: withFacts.facts!, b: FileFacts(iso: 100)])
        // a.jpg changed: its facts go with its thumbnail
        _ = try db.sync(folder: folderX, files: [(name: "a.jpg", stamp: stamp(99)), (name: "b.jpg", stamp: stamp(of: "b.jpg"))])
        #expect(try db.facts([a]).isEmpty)
    }

    @Test func browserHeaderFactsDoNotRequireExif() {
        let image = info(1)
        #expect(image.facts == nil)
        #expect(image.browserFacts?.width == image.orientedSize.width)
        #expect(image.browserFacts?.colorSpace == image.colorSpaceName)
    }

    @Test func cachedHeaderCanBeReadWithoutExifOrThumbnailBytes() throws {
        let db = try open(tempDir())
        let id = try #require(db.sync(folder: folderX, files: listing(["a.jpg"]))["a.jpg"])
        let image = info(1)
        try db.put([(id: id, stamp: stamp(of: "a.jpg"), jpeg: jpeg(7), info: image)])
        #expect(try db.facts([id]).isEmpty)
        let header = try #require(db.imageHeaders([id])[id])
        #expect(header.browserFacts?.width == image.orientedSize.width)
        #expect(header.browserFacts?.colorSpace == image.colorSpaceName)
    }

    @Test func tableFactsIncludeTheCachedHeader() throws {
        let db = try open(tempDir())
        let id = try #require(db.sync(folder: folderX, files: listing(["a.jpg"]))["a.jpg"])
        var image = info(1)
        image.facts = FileFacts(width: 6001, height: 4001, camera: "Camera", iso: 400)
        try db.put([(id: id, stamp: stamp(of: "a.jpg"), jpeg: jpeg(7), info: image)])
        let facts = try #require(db.facts([id], includingHeader: true)[id])
        #expect(facts.colorSpace == image.colorSpaceName)
        #expect(facts.orientation == image.orientation.rawValue)
        #expect(facts.progressive == image.isProgressive)
        #expect(facts.typeIdentifier == image.typeIdentifier)
        #expect(facts.camera == "Camera" && facts.iso == 400)
    }

    /// A photo's subjects (smart zoom spec §5) are kept by file, read back as written, and go when the file changes.
    @Test func subjectsRoundTripAndGoWhenTheFileChanges() throws {
        let db = try open(tempDir())
        let ids = try db.sync(folder: folderX, files: listing(["a.jpg", "b.jpg"]))
        let a = ids["a.jpg"]!, b = ids["b.jpg"]!
        let boxes = SubjectBoxes(faces: [CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4)], people: [], objects: [],
                                 saliency: [])
        try db.putSubjects([(id: a, boxes: boxes), (id: b, boxes: boxes)])
        #expect(try db.subjects([a, b]) == [a: boxes, b: boxes])
        _ = try db.sync(folder: folderX, files: [(name: "a.jpg", stamp: stamp(99)), (name: "b.jpg", stamp: stamp(of: "b.jpg"))])
        #expect(try db.subjects([a, b]) == [b: boxes])
    }

    @Test func subjectIndexSeparatesAnalysesAndInvalidatesWithFiles() throws {
        let db = try open(tempDir())
        let ids = try db.sync(folder: folderX, files: listing(["a.jpg", "b.jpg"]))
        let a = try #require(ids["a.jpg"]), b = try #require(ids["b.jpg"])
        let cat = try #require(SubjectKind(rawValue: "cat"))
        let ball = try #require(SubjectKind(rawValue: "ball"))
        let rect = CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4)
        var boxes = SubjectBoxes(faces: [rect], people: [], objects: [], saliency: [],
                                 detections: [.init(kind: cat, rect: rect, score: 0.6)])
        boxes.analysisID = "first"
        try db.putSubjects([(a, boxes), (b, boxes)])
        boxes.analysisID = "second"
        boxes.detections = [.init(kind: ball, rect: rect, score: 0.9)]
        try db.putSubjects([(a, boxes)])
        let index = db.subjectIndex
        #expect(try index.counts(minimumScore: 0.5) == [cat: 2, ball: 1, .face: 2])
        #expect(try index.matches(all: [cat, ball], minimumScore: 0.5, after: 0, limit: 1).isEmpty)
        boxes.detections.append(.init(kind: cat, rect: rect, score: 0.7))
        try db.putSubjects([(a, boxes), (a, boxes)])
        #expect(try index.counts(minimumScore: 0.8) == [ball: 1, .face: 2])
        let matches = try index.matches(all: [cat, ball, cat], minimumScore: 0.5, after: 0, limit: 1)
        #expect(matches.map(\.location.name) == ["a.jpg"])
        let page = try index.matches(all: [.face], minimumScore: 0.5, after: 0, limit: 1)
        let first = try #require(page.first)
        #expect(try index.matches(all: [.face], minimumScore: 0.5, after: first.id, limit: 1).count == 1)
        try db.clearThumbnails()
        #expect(try index.counts(minimumScore: 0.5)[cat] == 2)
        _ = try db.sync(folder: folderX, files: [(name: "a.jpg", stamp: stamp(99))])
        #expect(try index.counts(minimumScore: 0).isEmpty)
    }

    @Test func subjectImportResumesAndSkipsInvalidAndOldRows() throws {
        let dir = tempDir()
        let db = try open(dir)
        let ids = try db.sync(folder: folderX, files: listing(["a.jpg", "b.jpg", "c.jpg", "d.jpg"]))
        let sql = try SQLiteConnection(path: dir.appendingPathComponent("Catalog.db").path, pragmas: [])
        try sql.execute("DROP TRIGGER subject_record")
        var boxes = SubjectBoxes(faces: [], people: [CGRect(x: 0, y: 0, width: 1, height: 1)], objects: [], saliency: [])
        try db.putSubjects([(ids["a.jpg"]!, boxes), (ids["b.jpg"]!, boxes)])
        boxes.version = 0
        try db.putSubjects([(ids["c.jpg"]!, boxes)])
        try sql.run("INSERT INTO file_subjects VALUES(?,?)", [.int(ids["d.jpg"]!), .blob(Data([0xff]))])
        let index = try SubjectIndex(existingCatalog: dir.appendingPathComponent("Catalog.db"))
        for _ in 0..<2 {
            var cursor: Int64 = 0, pages = 0
            while let next = try index.importBatch(after: cursor, limit: 2) {
                #expect(next > cursor)
                cursor = next
                pages += 1
            }
            #expect(pages == 2)
            #expect(try index.counts(minimumScore: 0) == [.person: 2])
        }
        var count: Int64 = 0
        try sql.query("SELECT count(*) FROM subject_hits", []) { count = $0.int(0) }
        #expect(count == 2)
    }

    /// Boxes found by another version of the detection are not served.
    @Test func subjectsOfAnotherVersionAreIgnored() throws {
        let db = try open(tempDir())
        let a = try db.sync(folder: folderX, files: listing(["a.jpg"]))["a.jpg"]!
        var old = SubjectBoxes(faces: [], people: [], objects: [], saliency: [CGRect(x: 0, y: 0, width: 1, height: 1)])
        old.version = 0
        try db.putSubjects([(id: a, boxes: old)])
        #expect(try db.subjects([a]).isEmpty)
    }

    /// The orientation travels with the header (a seed's transform and its pyramid layout come from it), and the
    /// strip's aspects are the photos' as shown.
    @Test func orientationIsStored() throws {
        let db = try open(tempDir())
        let ids = try db.sync(folder: folderX, files: listing(["a.jpg", "b.jpg"]))
        let a = ids["a.jpg"]!, b = ids["b.jpg"]!
        let turned = ImageInfo(pixelSize: PixelSize(width: 6000, height: 4000), typeIdentifier: "public.jpeg",
                               isProgressive: false, fileSize: 5, colorSpaceName: nil, orientation: .left)
        try db.put([(id: a, stamp: stamp(of: "a.jpg"), jpeg: jpeg(1), info: turned),
                    (id: b, stamp: stamp(of: "b.jpg"), jpeg: jpeg(2), info: info(2))])
        #expect(try db.thumbnail(a)?.info == turned)
        #expect(try db.thumbnail(b)?.info.orientation == .up)
        #expect(try db.displaySizes([a, b]) == [a: PixelSize(width: 4000, height: 6000), b: PixelSize(width: 6002, height: 4002)])
        // `exif-orientation=no`: the stored sizes, whatever the tag.
        #expect(try db.displaySizes([a, b], applyingOrientation: false)
                == [a: PixelSize(width: 6000, height: 4000), b: PixelSize(width: 6002, height: 4002)])
    }

    /// A database of another format (M2.5's, without orientations) is not migrated: both files start anew, so no
    /// header without its orientation and no thumbnail in stored layout survives.
    @Test func olderFormatStartsAnew() throws {
        let dir = tempDir()
        let ids: [String: Int64]
        do {
            let db = try open(dir)
            ids = try db.sync(folder: folderX, files: listing(["a.jpg", "b.jpg"]))
            try putAll(db, ids)
        }
        do {
            let catalog = try SQLiteConnection(path: dir.appendingPathComponent("Catalog.db").path, pragmas: [])
            try catalog.execute("UPDATE meta SET value = '1' WHERE key = 'format_version'; ALTER TABLE files DROP COLUMN orientation;")
            catalog.close()
        }
        let db = try open(dir)
        #expect(try db.hasThumbnail(Array(ids.values)).isEmpty)
        #expect(try db.displaySizes(Array(ids.values)).isEmpty)
        let again = try db.sync(folder: folderX, files: listing(["a.jpg"]))
        try putAll(db, again)
        #expect(try db.thumbnail(again["a.jpg"]!)?.info == info(0))
    }

    @Test func putForAFileNoLongerListedIsIgnored() throws {
        let db = try open(tempDir())
        let ids = try db.sync(folder: folderX, files: listing(["a.jpg", "b.jpg"]))
        _ = try db.sync(folder: folderX, files: listing(["b.jpg"]))
        try putAll(db, ids)
        #expect(try db.hasThumbnail(Array(ids.values)) == [ids["b.jpg"]!])
    }

    @Test func putMadeFromAnOlderVersionIsSkipped() throws {
        let db = try open(tempDir())
        let ids = try db.sync(folder: folderX, files: listing(["a.jpg", "b.jpg"]))
        try putAll(db, ids)
        var files = listing(["a.jpg", "b.jpg"])
        files[0].stamp = stamp(0, size: 5)                                       // a.jpg was rewritten
        #expect(try db.sync(folder: folderX, files: files) == ids)
        // A thumbnail made from the old a.jpg arrives late, along with a current one for b.jpg.
        try db.put([(id: ids["a.jpg"]!, stamp: stamp(of: "a.jpg"), jpeg: jpeg(1), info: info(1)),
                    (id: ids["b.jpg"]!, stamp: stamp(of: "b.jpg"), jpeg: jpeg(2), info: info(2))])
        #expect(try db.hasThumbnail(Array(ids.values)) == [ids["b.jpg"]!])
        #expect(try db.thumbnail(ids["a.jpg"]!) == nil)
        try db.put([(id: ids["a.jpg"]!, stamp: stamp(0, size: 5), jpeg: jpeg(3), info: info(3))])
        #expect(try db.thumbnail(ids["a.jpg"]!)?.jpeg == jpeg(3))
    }

    @Test func enforceLimitDeletesOldestFirst() throws {
        let clock = Clock()
        let db = try open(tempDir(), clock: clock)
        let names = ["0.jpg", "1.jpg", "2.jpg"]
        let byName = try db.sync(folder: folderX, files: listing(names))
        let ids = names.map { byName[$0]! }
        try putAll(db, byName)
        for i in [2, 0, 1] { try db.touch([ids[i]]) }                             // 2 is now the oldest
        #expect(try db.enforceLimit(3000) == 0)                                   // not over the limit
        #expect(try db.hasThumbnail(ids).count == 3)
        #expect(try db.enforceLimit(2500) == 1000)                                // down to 2250
        #expect(try db.hasThumbnail(ids) == [ids[0], ids[1]])
        try db.touch([ids[0], ids[1]])
        #expect(try db.enforceLimit(0) == 2000)
        #expect(try db.hasThumbnail(ids).isEmpty)
    }

    @Test func deletedAtRuntimeIsRecreated() throws {
        let dir = tempDir()
        let db = try open(dir)
        let names = ["a.jpg", "b.jpg"]
        let ids = try db.sync(folder: folderX, files: listing(names))
        try putAll(db, ids)
        var replacements = 0
        #expect(try db.reopenIfDeleted(beforeReplacing: { replacements += 1 }) == .nothing)
        #expect(replacements == 0)

        try remove(dir, "Thumbs.db", "Thumbs.db-wal", "Thumbs.db-shm")
        #expect(try db.reopenIfDeleted(beforeReplacing: { replacements += 1 }) == .thumbnails)
        #expect(try db.reopenIfDeleted(beforeReplacing: { replacements += 1 }) == .nothing)
        #expect(replacements == 1)
        #expect(try db.sync(folder: folderX, files: listing(names)) == ids)     // the catalog survived
        #expect(try db.hasThumbnail(Array(ids.values)).isEmpty)
        try putAll(db, ids)
        #expect(try db.hasThumbnail(Array(ids.values)).count == 2)

        try remove(dir, "Catalog.db", "Catalog.db-wal", "Catalog.db-shm")
        #expect(try db.reopenIfDeleted() == .catalog)
        let fresh = try db.sync(folder: folderX, files: listing(names))
        #expect(Set(fresh.keys) == Set(names))
        // A new catalog numbers its files from scratch, so the old thumbnails must not show up under them.
        #expect(try db.hasThumbnail(Array(fresh.values) + Array(ids.values)).isEmpty)
    }

    @Test func mainFileDeletedWithWALLeftIsRecreated() throws {
        let dir = tempDir()
        let ids: [String: Int64]
        do {
            let db = try open(dir)
            ids = try db.sync(folder: folderX, files: listing(["a.jpg"]))
            try putAll(db, ids)
            try remove(dir, "Thumbs.db")                                            // -wal and -shm stay
            #expect(try db.reopenIfDeleted() == .thumbnails)
            #expect(try db.hasThumbnail(Array(ids.values)).isEmpty)
            try db.put([(id: ids["a.jpg"]!, stamp: stamp(of: "a.jpg"), jpeg: jpeg(5), info: info(5))])
        }
        let reopened = try open(dir)
        #expect(try reopened.thumbnail(ids["a.jpg"]!)?.jpeg == jpeg(5))
    }

    @Test func wholeDirectoryDeletedIsRecreated() throws {
        let dir = tempDir()
        let db = try open(dir)
        let ids = try db.sync(folder: folderX, files: listing(["a.jpg"]))
        try putAll(db, ids)
        try fm.removeItem(at: dir)
        #expect(try db.reopenIfDeleted() == .catalog)
        #expect(fm.fileExists(atPath: dir.appendingPathComponent("Catalog.db").path))
        let fresh = try db.sync(folder: folderX, files: listing(["a.jpg"]))
        #expect(try db.hasThumbnail(Array(fresh.values)).isEmpty)
        try putAll(db, fresh)
        #expect(try db.hasThumbnail(Array(fresh.values)).count == 1)
    }

    @Test func reopenKeepsThumbs() throws {
        let dir = tempDir()
        let ids: [String: Int64]
        do {
            let db = try open(dir)
            ids = try db.sync(folder: folderX, files: listing(["a.jpg", "b.jpg"]))
            try putAll(db, ids)
        }
        let db = try open(dir)
        #expect(try db.hasThumbnail(Array(ids.values)).count == 2)
    }

    @Test func foreignCatalogIDClearsThumbs() throws {
        let dirA = tempDir(), dirB = tempDir()
        let names = ["a.jpg", "b.jpg"]
        let idsA: [String: Int64]
        do {
            let db = try open(dirA)
            idsA = try db.sync(folder: folderX, files: listing(names))
            try putAll(db, idsA)
        }
        // Control: the main files alone (no -wal) next to their own catalog still hold the thumbnails.
        let dirC = tempDir()
        try fm.createDirectory(at: dirC, withIntermediateDirectories: true)
        for name in ["Catalog.db", "Thumbs.db"] {
            try fm.copyItem(at: dirA.appendingPathComponent(name), to: dirC.appendingPathComponent(name))
        }
        #expect(try open(dirC).hasThumbnail(Array(idsA.values)).count == 2)

        try fm.createDirectory(at: dirB, withIntermediateDirectories: true)
        try fm.copyItem(at: dirA.appendingPathComponent("Thumbs.db"), to: dirB.appendingPathComponent("Thumbs.db"))
        let db = try open(dirB)
        let idsB = try db.sync(folder: folderX, files: listing(names))
        #expect(idsB == idsA)                                    // same numbers, different catalog
        #expect(try db.hasThumbnail(Array(idsB.values)).isEmpty)
    }

    @Test func thumbSizeChangeClearsThumbs() throws {
        let dir = tempDir()
        let ids: [String: Int64]
        do {
            let db = try open(dir, thumbSize: 512)
            ids = try db.sync(folder: folderX, files: listing(["a.jpg", "b.jpg"]))
            try putAll(db, ids)
        }
        let db = try open(dir, thumbSize: 256)
        #expect(try db.sync(folder: folderX, files: listing(["a.jpg", "b.jpg"])) == ids)
        #expect(try db.hasThumbnail(Array(ids.values)).isEmpty)
    }

    @Test func cleanUpKeepsUnmountedVolumes() throws {
        let db = try open(tempDir())
        let x = try db.sync(folder: folderX, files: listing(["a.jpg", "b.jpg"]))
        let y = try db.sync(folder: folderY, files: listing(["c.jpg"]))
        let z = try db.sync(folder: folderZ, files: listing(["d.jpg"]))
        let all = Array(x.values) + Array(y.values) + Array(z.values)
        try putAll(db, x.merging(y) { a, _ in a }.merging(z) { a, _ in a })
        var asked: Set<ThumbnailLocation> = []
        try db.cleanUpOrphans { location in
            asked.insert(location)
            if location.volume == folderY.volume { return nil }       // not mounted
            if location.folder == folderZ.folder { return false }     // gone
            return true
        }
        #expect(asked.contains(ThumbnailLocation(volume: folderX.volume, folder: folderX.folder, name: "a.jpg")))
        #expect(asked.count == 4)
        #expect(try db.hasThumbnail(all) == Set(Array(x.values) + Array(y.values)))
        #expect(try db.sync(folder: folderX, files: listing(["a.jpg", "b.jpg"])) == x)
        #expect(try db.sync(folder: folderY, files: listing(["c.jpg"])) == y)
        #expect(try db.sync(folder: folderZ, files: listing(["d.jpg"])) != z)    // its row went too
    }

    @Test func clearThumbnailsKeepsCatalog() throws {
        let db = try open(tempDir())
        let ids = try db.sync(folder: folderX, files: listing(["a.jpg", "b.jpg"]))
        try putAll(db, ids)
        try db.clearThumbnails()
        #expect(try db.hasThumbnail(Array(ids.values)).isEmpty)
        #expect(try db.thumbnail(ids["a.jpg"]!) == nil)
        #expect(try db.sync(folder: folderX, files: listing(["a.jpg", "b.jpg"])) == ids)
        try putAll(db, ids)
        #expect(try db.hasThumbnail(Array(ids.values)).count == 2)
    }

    @Test func touchOfUnknownOrNoIDsIsHarmless() throws {
        let db = try open(tempDir())
        try db.touch([])
        try db.touch([12345])
    }

    @Test(arguments: ["Thumbs.db", "Catalog.db"])
    func corruptFileIsSetAsideAndRecreated(name: String) throws {
        let dir = tempDir()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(repeating: 0x5A, count: 8192).write(to: dir.appendingPathComponent(name))
        try Data("old".utf8).write(to: dir.appendingPathComponent(name + ".broken-1000"))   // set aside before
        let db = try open(dir)
        let ids = try db.sync(folder: folderX, files: listing(["a.jpg"]))
        #expect(try db.hasThumbnail(Array(ids.values)).isEmpty)
        try putAll(db, ids)
        #expect(try db.hasThumbnail(Array(ids.values)).count == 1)
        let broken = try fm.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(name + ".broken-") }
        #expect(broken.count == 1)                                               // only the newest is kept
        #expect(broken.first != name + ".broken-1000")
        let setAside = try Data(contentsOf: dir.appendingPathComponent(try #require(broken.first)))
        #expect(setAside == Data(repeating: 0x5A, count: 8192))
    }

    /// "No traces" (`thumb-cache-size=0`) takes the damaged databases set aside too; other files stay.
    @Test func removeFilesTakesSetAsideDatabasesToo() throws {
        let dir = tempDir()
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(repeating: 0x5A, count: 8192).write(to: dir.appendingPathComponent("Thumbs.db"))
        let db = try open(dir)                                              // sets the damaged Thumbs.db aside
        try putAll(db, try db.sync(folder: folderX, files: listing(["a.jpg"])))
        db.close()
        try Data("old".utf8).write(to: dir.appendingPathComponent("Catalog.db.broken-1000"))
        try Data("mine".utf8).write(to: dir.appendingPathComponent("notes.txt"))
        #expect(try fm.contentsOfDirectory(atPath: dir.path).contains { $0.hasPrefix("Thumbs.db.broken-") })
        ThumbnailDatabase.removeFiles(in: dir)
        #expect(try fm.contentsOfDirectory(atPath: dir.path) == ["notes.txt"])
    }

    @Test func storedBytesSumsTheBlobs() throws {
        let db = try open(tempDir())
        #expect(try db.storedBytes() == 0)
        let ids = try db.sync(folder: folderX, files: listing(["a.jpg", "b.jpg", "c.jpg"]))
        try putAll(db, ids)                                                      // 1000 bytes each
        #expect(try db.storedBytes() == 3000)
        try db.clearThumbnails()
        #expect(try db.storedBytes() == 0)
    }

    @Test func replaceDamagedKeepsAHealthyCatalog() throws {
        let dir = tempDir()
        let db = try open(dir)
        let ids = try db.sync(folder: folderX, files: listing(["a.jpg"]))
        try putAll(db, ids)
        #expect(try db.replaceDamaged() == .thumbnails)
        #expect(try db.sync(folder: folderX, files: listing(["a.jpg"])) == ids)   // the ids stay valid
        #expect(try db.hasThumbnail(Array(ids.values)).isEmpty)
        let names = try fm.contentsOfDirectory(atPath: dir.path)
        #expect(names.filter { $0.hasPrefix("Thumbs.db.broken-") }.count == 1)
        #expect(!names.contains { $0.hasPrefix("Catalog.db.broken-") })
        try putAll(db, ids)
        #expect(try db.hasThumbnail(Array(ids.values)).count == 1)
    }

    @Test func damageIsOnlyCorruptOrNotADatabase() {
        #expect(ThumbnailDatabase.isDamage(SQLiteError(code: SQLITE_CORRUPT, message: "")))
        #expect(ThumbnailDatabase.isDamage(SQLiteError(code: SQLITE_NOTADB, message: "")))
        #expect(ThumbnailDatabase.isDamage(SQLiteError(code: SQLITE_CORRUPT | (1 << 8), message: "")))   // extended code
        #expect(!ThumbnailDatabase.isDamage(SQLiteError(code: SQLITE_FULL, message: "")))
        #expect(!ThumbnailDatabase.isDamage(CocoaError(.fileWriteOutOfSpace)))
    }

    // MARK: Stored listings

    /// A folder's listing is kept by volume and path, replaced by the next one, and the least recently written go once
    /// there are more than the capacity.
    @Test func recursiveListingSurvivesReopeningWithoutReplacingTheDirectListing() throws {
        let directory = tempDir()
        let db = try ThumbnailDatabase(directory: directory, thumbSize: 512, now: Clock().now)
        let time = Date()
        try db.putListing(Data([1]), at: folderX)
        try db.putListing(Data([2]), at: folderX, recursive: true, scannedAt: time)
        try db.putListing(Data([3]), at: folderX, recursive: true, scannedAt: time.addingTimeInterval(-1))

        let reopened = try ThumbnailDatabase(directory: directory, thumbSize: 512)
        #expect(try reopened.listing(at: folderX) == Data([1]))
        #expect(try reopened.listing(at: folderX, recursive: true) == Data([2]))
        #expect(try reopened.listing(at: folderY, recursive: true) == nil)
    }

    @Test func listingsAreKeptAndBounded() throws {
        let db = try ThumbnailDatabase(directory: tempDir(), thumbSize: 512, now: Clock().now, listingCapacity: 2)
        try db.putListing(Data([1]), at: folderX)
        try db.putListing(Data([2]), at: folderX)
        #expect(try db.listing(at: folderX) == Data([2]))
        #expect(try db.listing(at: folderY) == nil)
        try db.putListing(Data([3]), at: folderY)
        try db.putListing(Data([4]), at: folderZ)
        #expect(try db.listing(at: folderX) == nil)
        #expect(try db.listing(at: folderY) == Data([3]))
        #expect(try db.listing(at: folderZ) == Data([4]))
    }
}
