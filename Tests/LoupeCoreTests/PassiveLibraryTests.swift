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
