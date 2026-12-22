import Foundation
import Testing
@testable import LoupeCore

@Suite struct PassiveLibraryTests {
    @Test func registrationDoesNotNeedAnAnalyzerOrReadTheOriginal() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let photo = dir.appendingPathComponent("Album/test.jpg")
        let store = ThumbnailStore(directory: dir, reader: FileReader(threads: 1), thumbSize: 512,
            limitBytes: 8_000_000, locate: { _ in ThumbnailLocation(volume: "test", folder: "/Album", name: "test.jpg") })
        await store.enablePassiveLibrary(nil)
        await store.setViewerActivity(.current)
        let request = ThumbnailRequest(files: [photo], current: -1, visible: [], isKey: true, isHome: true, visibleOnly: true)
        let stamp = FileStamp(modified: Date(timeIntervalSinceReferenceDate: 101), size: 100)
        await store.setRequest(window: 1, request, stamps: [photo: stamp])
        let sets = try await store.collectionSets()
        #expect(sets.map(\.count) == [1])
        let boxes = SubjectBoxes(faces: [CGRect(x: 0, y: 0, width: 1, height: 1)], people: [], objects: [], saliency: [])
        await store.keepSubjects([photo: boxes])
        #expect(try await store.libraryLabels(minimum: 0.5).isEmpty)
        await store.setViewerActivity(.idle)
        let deadline = ContinuousClock.now + .seconds(8)
        while try await store.libraryLabels(minimum: 0.5).isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(try await store.libraryLabels(minimum: 0.5) == ["object:face": 1])
        await store.setRequest(window: 1, request, stamps: [photo: FileStamp(modified: stamp.modified, size: 101)])
        #expect(try await store.libraryLabels(minimum: 0.5).isEmpty)
        await store.pausePassiveLibrary(true)
    }

    @Test func noDiskCacheMeansNoPassiveJobs() async throws {
        let photo = URL(fileURLWithPath: "/example/test.jpg")
        let store = ThumbnailStore(directory: nil, reader: FileReader(threads: 1), thumbSize: 512, limitBytes: 0)
        await store.enablePassiveLibrary { _ in Issue.record("Unexpected analysis"); return [] }
        await store.setRequest(window: 1, ThumbnailRequest(files: [photo], current: 0, visible: [], isKey: true,
            visibleOnly: true), stamps: [photo: FileStamp(modified: Date(), size: 100)])
        #expect(await store.libraryRevision == 0)
        #expect(await store.passive.worker == nil)
    }
}

extension PassiveLibraryTests {
    @Test func coldSetYieldsToViewerThenCompletesAfterLeaving() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = (1...5).map { dir.appendingPathComponent("Set/\($0).jpg") }
        let reader = ThumbReader()
        let data = try TestJPEGs.gradient(width: 640, height: 480)
        for file in files { reader.add(file, data) }
        let gate = reader.hold(files[0])
        defer { gate.open() }
        let store = ThumbnailStore(directory: dir, reader: reader, thumbSize: 320, limitBytes: 8_000_000,
            locate: { ThumbnailLocation(volume: "test", folder: "/Set", name: $0.lastPathComponent) })
        await store.enablePassiveLibrary({ batch in
            batch.flatMap { row in
                ["test", "legacy"].map { provider in
                    LibraryScores(catalog: row.catalog, file: row.file, size: row.size, modified: row.modified,
                                  provider: provider, scores: [provider == "test" ? "garden" : "old": 1])
                }
            }
        }, providers: ["test"])
        let request = ThumbnailRequest(files: files, current: -1, visible: [], isKey: true, isHome: true, visibleOnly: true)
        await store.setRequest(window: 1, request, stamps: reader.stamps)
        let boxes = SubjectBoxes(faces: [CGRect(x: 0, y: 0, width: 1, height: 1)], people: [], objects: [], saliency: [])
        await store.keepSubjects([files[0]: boxes])
        await store.setRequest(window: 1, nil, stamps: [:])
        let deadline = ContinuousClock.now + .seconds(14)
        while reader.reads.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(30)) }
        #expect(reader.reads == [files[0]])
        await store.setViewerActivity(.current)
        while reader.cancelled.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(30)) }
        #expect(reader.cancelled == [files[0]])
        gate.open()
        await store.setViewerActivity(.idle)
        while try await store.libraryLabels(minimum: 0.5)["garden"] != 5, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(try await store.libraryLabels(minimum: 0.5) == ["garden": 5])
        #expect(reader.peakConcurrent == 1)
        let db = try ThumbnailDatabase(directory: dir, thumbSize: 320)
        let set = try #require(try await store.collectionSets().first)
        let map = try await store.collectionMap(set)
        #expect(try db.hasThumbnail(map.ids).count == 5)
    }
}

extension PassiveLibraryTests {
    @Test func missingProviderAndReviewSurviveReanalysisButNotReplacement() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let folder = dir.appendingPathComponent("Set", isDirectory: true)
        let file = folder.appendingPathComponent("1.jpg")
        let store = ThumbnailStore(directory: dir, reader: FileReader(threads: 1), thumbSize: 320,
                                   limitBytes: 8_000_000, locate: {
            ThumbnailLocation(volume: "test", folder: "/Set", name: $0.lastPathComponent)
        })
        await store.setViewerActivity(.current)
        let request = ThumbnailRequest(files: [file], current: -1, visible: [], isKey: true, isHome: true, visibleOnly: true)
        let stamp = FileStamp(modified: Date(timeIntervalSinceReferenceDate: 100), size: 100)
        await store.setRequest(window: 1, request, stamps: [file: stamp])
        let db = try ThumbnailDatabase(directory: dir, thumbSize: 320)
        let data = try #require(try await store.classifierInput(file))
        let payload = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let catalog = try #require(payload["catalog"] as? String)
        let id = try #require(payload["file"] as? Int64)
        func record(_ provider: String, _ score: Double) -> LibraryScores {
            LibraryScores(catalog: catalog, file: id, size: 100, modified: 100, provider: provider, scores: ["cat": score])
        }
        let path = db.subjectIndex.db.path
        #expect(try await store.libraryScores([record("one", 0.9)]) == 1)
        #expect(try await ThumbnailStore.missingPreviews(path, seed: id, providers: ["one","two"]).count == 1)
        #expect(try await store.libraryScores([record("two", 0.1)]) == 1)
        #expect(try await ThumbnailStore.missingPreviews(path, seed: id, providers: ["one","two"]).isEmpty)
        let photo = try #require(try await store.reviewPhotos(folder, provider: "two").first)
        #expect(photo.scores["cat"] == 0.1)
        try await store.markReview(photo, provider: "two", label: "cat", present: true)
        #expect(try await store.libraryScores([record("two", 0.8)]) == 1)
        let updated = try #require(try await store.reviewPhotos(folder, provider: "two").first)
        #expect(updated.marks["cat"] == true)
        #expect(updated.scores["cat"] == 0.8)
        await store.setRequest(window: 1, request, stamps: [file: FileStamp(modified: stamp.modified, size: 101)])
        await #expect(throws: (any Error).self) {
            try await store.markReview(photo, provider: "two", label: "cat", present: false)
        }
        #expect(try await store.libraryScores([record("two", 0.9)]) == 0)
    }
}

extension PassiveLibraryTests {
    @Test func backfillUsesCachedPreviewsWithoutAVisitAndRequestsOnlyMissingProviders() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try ThumbnailDatabase(directory: dir, thumbSize: 320)
        let stamp = FileStamp(modified: Date(timeIntervalSinceReferenceDate: 100), size: 100)
        let id = try db.addFile(.init(volume: "test", folder: "/Set", name: "1.jpg"), stamp: stamp)
        let info = ImageInfo(pixelSize: PixelSize(width: 800, height: 600), typeIdentifier: "public.jpeg",
                             isProgressive: false, fileSize: 100, colorSpaceName: nil)
        try db.put([(id, stamp, Data([1]), info)])
        let path = db.subjectIndex.db.path
        let rows = try await ThumbnailStore.missingPreviews(path, seed: id, providers: ["one"])
        let file = try #require(rows.first)
        let first = LibraryScores(catalog: file.catalog, file: id, size: 100, modified: 100,
                                  provider: "one", scores: ["dog": 0.7])
        #expect(try db.subjectIndex.importScores([first]) == 1)
        let store = ThumbnailStore(directory: dir, reader: FileReader(threads: 1), thumbSize: 320, limitBytes: 8_000_000)
        await store.enablePassiveLibrary({ batch in
            let source = try #require(batch.first)
            #expect(source.missingProviders == ["two"])
            #expect(source.existingScores["one"] == ["dog": 0.7])
            return [LibraryScores(catalog: source.catalog, file: id, size: 100, modified: 100,
                                  provider: "two", scores: ["cat": 0.9])]
        }, providers: ["one", "two"])
        let end = ContinuousClock.now + .seconds(8)
        while try await store.libraryLabels(minimum: 0.5)["cat"] == nil, ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(try await store.libraryLabels(minimum: 0.5) == ["dog": 1, "cat": 1])
        await store.disablePassiveLibrary()
    }

    @Test func previewSupplementPreservesPrimaryAndRemembersEmptyScans() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try ThumbnailDatabase(directory: dir, thumbSize: 320)
        let stamp = FileStamp(modified: Date(timeIntervalSinceReferenceDate: 100), size: 100)
        let location = ThumbnailLocation(volume: "test", folder: "/Set", name: "1.jpg")
        let id = try db.addFile(location, stamp: stamp)
        var setup = DetectorSetup.parse("""
        model = /pets.mlmodelc
        supplemental-model = /extra.mlmodelc
        supplemental-labels = DOG
        [classes]
        CAT = cat
        DOG = dog
        """).0
        setup.installed = true
        let passes = setup.passes.map { PassiveDetection($0, combined: setup.analysisID) }
        let hit = SubjectBoxes.Detection(kind: setup.kinds[0], rect: .zero, score: 0.8)
        var boxes = SubjectBoxes(faces: [], people: [], objects: [], saliency: [], detections: [hit])
        boxes.analysisID = passes[0].full
        try db.putSubjects([(id, boxes)])
        let path = db.subjectIndex.db.path
        let rows = try await ThumbnailStore.missingPreviews(path, seed: id, providers: [], passes: passes, classify: false)
        let file = try #require(rows.first)
        #expect(file.passes.map(\.key) == [passes[1].key])
        try db.subjectIndex.savePreview(file, results: [(passes[1], [])])
        #expect(try db.subjectIndex.primaryHits(id, pass: passes[0]) == [hit])
        #expect(try db.subjectIndex.primaryHits(id, pass: passes[1]) == [])
        #expect(try db.subjects([id])[id] == boxes)
        #expect(try await ThumbnailStore.missingPreviews(path, seed: id, providers: [], passes: passes, classify: false).isEmpty)
        _ = try db.addFile(location, stamp: FileStamp(modified: stamp.modified, size: 101))
        try db.subjectIndex.savePreview(file, results: [(passes[1], [hit])])
        #expect(try db.subjectIndex.primaryHits(id, pass: passes[1]) == nil)
    }
}

private actor PreviewTrace {
    var batches = [[Int]]()
    var cancelled = 0
    func run(_ batch: [PassivePreview]) async throws -> [LibraryScores] {
        batches.append(batch.map(\.position))
        if batches.count == 1 {
            do { try await Task.sleep(for:.seconds(20)) }
            catch { cancelled += 1; throw error }
        }
        return batch.map {
            LibraryScores(catalog:$0.catalog,file:$0.file,size:$0.size,modified:$0.modified,
                          provider:"motion",scores:["running":0.92])
        }
    }
}

extension PassiveLibraryTests {
    @Test func focusPreemptsOldFolderButKeepsInFlightNeighbor() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let reader = ThumbReader()
        let data = TestJPEGs.gradient(width:640,height:480)
        let a = (0..<12).map { dir.appendingPathComponent("A/\($0).jpg") }
        let b = (0..<12).map { dir.appendingPathComponent("B/\($0).jpg") }
        for url in a+b { reader.add(url,data) }
        let trace = PreviewTrace()
        let store = ThumbnailStore(directory:dir,reader:reader,thumbSize:320,limitBytes:8_000_000,
            locate:{ ThumbnailLocation(volume:"test",folder:$0.deletingLastPathComponent().path,name:$0.lastPathComponent) })
        await store.enablePassiveLibrary({ _ in [] },providers:["motion"],
            priority:PriorityPreview(provider:"motion",classify:{ try await trace.run($0) }))
        func show(_ urls: [URL], _ index: Int) async {
            let request = ThumbnailRequest(files:urls,current:index,visible:[],isKey:true,visibleOnly:true)
            await store.setRequest(window:1,request,stamps:reader.stamps)
        }
        // The first batch may legitimately contain just the current photo.
        // Stage a neighbor before starting the worker to test reusing a running batch.
        await store.pausePassiveLibrary(true)
        let firstRequest = ThumbnailRequest(files:a,current:6,visible:[6,7],isKey:true,visibleOnly:true)
        await store.setRequest(window:1,firstRequest,stamps:reader.stamps)
        let ready = ContinuousClock.now + .seconds(8)
        for url in [a[6],a[7]] {
            while await store.status(url) == .pending, ContinuousClock.now < ready {
                try await Task.sleep(for:.milliseconds(20))
            }
            try #require(await store.status(url) == .ready)
        }
        await store.pausePassiveLibrary(false)
        let deadline = ContinuousClock.now + .seconds(8)
        while await trace.batches.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for:.milliseconds(20)) }
        let first = try #require(await trace.batches.first)
        #expect(first.first == 6)
        #expect(first.allSatisfy { abs($0-6) <= 2 })
        let neighbor = try #require(first.dropFirst().first)
        await show(a,neighbor)
        await store.passiveInput()
        #expect(await store.passive.worker?.isCancelled == false)
        await show(b,2)
        while try await store.libraryLabels(minimum:0.5)["running"] != 5, ContinuousClock.now < deadline {
            try await Task.sleep(for:.milliseconds(30))
        }
        await store.pausePassiveLibrary(true)
        await show(b,3)
        #expect(await store.passive.focus.map(\.position) == [5])
        #expect(await trace.cancelled == 1)
        #expect(await trace.batches.dropFirst().first?.first == 2)
        #expect(try await store.libraryLabels(minimum:0.5)["running"] == 5)
    }
}
