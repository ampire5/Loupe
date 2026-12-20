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
        await store.enablePassiveLibrary { batch in
            batch.map { LibraryScores(catalog: $0.catalog, file: $0.file, size: $0.size, modified: $0.modified,
                                      provider: "test", scores: ["garden": 1]) }
        }
        let request = ThumbnailRequest(files: files, current: -1, visible: [], isKey: true, isHome: true, visibleOnly: true)
        await store.setRequest(window: 1, request, stamps: reader.stamps)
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
        #expect(try await store.libraryLabels(minimum: 0.5)["garden"] == 5)
        #expect(reader.peakConcurrent == 1)
        let db = try ThumbnailDatabase(directory: dir, thumbSize: 320)
        let set = try #require(try await store.collectionSets().first)
        let map = try await store.collectionMap(set)
        #expect(try db.hasThumbnail(map.ids).count == 5)
    }
}
