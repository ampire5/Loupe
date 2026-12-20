import Foundation
import Testing
@testable import LoupeCore

@Suite struct CatalogMaintenanceTests {
    @Test func rechecksFilesAndCatalogRevisionsBeforeRemoval() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: dir) }
        let folder = dir.appendingPathComponent("Album", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let cache = dir.appendingPathComponent("cache", isDirectory: true)
        let store = ThumbnailStore(directory: cache, reader: FileReader(threads: 1), thumbSize: 320, limitBytes: 8_000_000)
        let db = try ThumbnailDatabase(directory: cache, thumbSize: 320)
        let stamp = FileStamp(modified: Date(timeIntervalSinceReferenceDate: 10), size: 100)
        func location(_ name: String) throws -> ThumbnailLocation {
            try #require(ThumbnailLocation.resolve(folder.appendingPathComponent(name)))
        }
        for name in ["kept.jpg", "gone.jpg", "changed.jpg", "returned.jpg"] {
            _ = try db.addFile(location(name), stamp: stamp)
        }
        let offline = ThumbnailLocation(volume: "net:unmounted", folder: "/photos", name: "offline.jpg")
        _ = try db.addFile(offline, stamp: stamp)
        try Data().write(to: folder.appendingPathComponent("kept.jpg"))
        let review = try await store.reviewCatalog()
        #expect(review.missing == 3)
        #expect(review.skipped == 1)
        #expect(try await store.applyCatalogReview(review, remove: false) == 0)
        #expect(try db.catalogedFiles().count == 5)
        try Data().write(to: folder.appendingPathComponent("returned.jpg"))
        _ = try db.addFile(location("changed.jpg"), stamp: .init(modified: stamp.modified, size: 200))
        #expect(try await store.applyCatalogReview(review, remove: true) == 1)
        #expect(try db.file(at: location("gone.jpg")) == nil)
        #expect(try db.catalogedFiles().count == 4)
        #expect(try db.file(at: offline) != nil)
    }

    @Test func missingParentCannotConfirmAndBadArchiveIsRetained() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = try #require(ThumbnailLocation.resolve(dir.appendingPathComponent("a")))
        let mounted = MountedFiles()
        #expect(mounted.missing(volume: root.volume, path: root.folder + "/absent/sub", names: ["a"]) == nil)
        try Data("bad".utf8).write(to: dir.appendingPathComponent("bad.zip"))
        #expect(mounted.missing(volume: root.volume, path: root.folder + "/bad.zip", names: ["a"]) == nil)
        #expect(mounted.missing(volume: root.volume, path: root.folder + "/../escape", names: ["a"]) == nil)
    }

    @Test func readOnlyAudit() async throws {
        guard let path = ProcessInfo.processInfo.environment["LOUPE_AUDIT_CATALOG"] else { return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ThumbnailStore(directory: dir, reader: FileReader(threads: 1), thumbSize: 320, limitBytes: 8_000_000)
        _ = try await store.reviewCatalog()
        let start = ContinuousClock.now
        let report = try await store.scanCatalog(path, epoch: 0) { n, total in
            if n == 1 { print("Audit folders", total) }
        }
        print("Audit protected", report.offline, report.timedOut, report.unreadable)
        print("Audit result", report.folders, report.checked, report.skipped, report.missing, ContinuousClock.now-start)
    }
}
