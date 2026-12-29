import Foundation
import Testing
@testable import LoupeCore

struct PDFPageCoverageTests {
    @Test func smbReadCanChangeMetadataWithoutReplacingDocument() {
        var file = stat()
        file.st_size = 42
        let local = PDFPageCoverage.Revision(file)
        let remote = PDFPageCoverage.Revision(file, smb: true)
        file.st_ctimespec.tv_nsec += 1
        #expect(local != PDFPageCoverage.Revision(file))
        #expect(remote == PDFPageCoverage.Revision(file, smb: true))
        var replacement = file
        replacement.st_ino += 1
        #expect(remote != PDFPageCoverage.Revision(replacement, smb: true))
        file.st_mtimespec.tv_nsec += 1
        #expect(remote != PDFPageCoverage.Revision(file, smb: true))
        file.st_mtimespec.tv_nsec -= 1
        file.st_size += 1
        #expect(remote != PDFPageCoverage.Revision(file, smb: true))
    }

    @Test func countDistinct() {
        #expect(PDFPageCoverage.merging([0, 5], visible: [5, 9, 10], count: 10) == IndexSet([0, 5, 9]))
        #expect(PDFPageCoverage.merging([0, 12], visible: [9], count: 10) == IndexSet([0, 9]))
        #expect(PDFPageCoverage.merging([0], visible: [1], count: 0).isEmpty)
    }

    @Test func legacyPositionSurvivesMigrationAndCoverageRoundTrips() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("document.pdf")
        let revision = PDFPageCoverage.Revision(storageKey: "revision")
        let legacy = try StateDatabase(directory: directory)
        try legacy.perform { db in
            try db.execute("DROP TABLE pdf_page_coverage")
            try db.run("INSERT INTO pdf_views(path, view, touched) VALUES(?, 'pdf:53', 1)", [.text(url.path)])
        }
        let database = try StateDatabase(directory: directory)
        let positions = FolderPositions(database: database, debounce: .seconds(60))
        #expect(positions.pdfView(for: url) == "pdf:53")
        let started = positions.beginPDFPageCoverage(for: url, revision: revision, count: 216)
        #expect(started.saved == nil)
        var pages = IndexSet(integersIn: 15..<19)
        pages.insert(215)
        #expect(positions.recordPDFPages(pages, for: started.owner)?.pages == pages)
        positions.flush()
        let reopened = FolderPositions(database: database)
        #expect(reopened.pdfPageCoverage(for: url, revision: revision)?.pages == pages)
        #expect(reopened.pdfPageCoverage(for: url, revision: revision)?.count == 216)
        #expect(reopened.beginPDFPageCoverage(for: url, revision: revision, count: 216).saved?.pages == pages)
        #expect(reopened.pdfView(for: url) == "pdf:53")
        try database.perform { db in
            try db.query("PRAGMA user_version", []) { #expect($0.int(0) == Int64(StateDatabase.schemaVersion)) }
            try db.query("SELECT CAST(pages AS TEXT) FROM pdf_page_coverage", []) {
                #expect($0.text(0) == "[[15,19],[215,216]]")
            }
        }
    }

    @Test func twoPanesShareRevisionAndClosingOneRetiresOnlyItsOwner() {
        let positions = FolderPositions(database: nil)
        let url = URL(fileURLWithPath: "/example/document.pdf")
        let revision = PDFPageCoverage.Revision(storageKey: "revision")
        let left = positions.beginPDFPageCoverage(for: url, revision: revision, count: 10).owner
        let right = positions.beginPDFPageCoverage(for: url, revision: revision, count: 10).owner
        #expect(positions.recordPDFPages([0, 1], for: left)?.pages == IndexSet([0, 1]))
        #expect(positions.recordPDFPages([7, 8], for: right)?.pages == IndexSet([0, 1, 7, 8]))
        #expect(positions.pdfPageCoverage(for: left)?.pages == IndexSet([0, 1, 7, 8]))
        positions.endPDFPageCoverage(left)
        #expect(positions.recordPDFPages([2], for: left) == nil)
        #expect(positions.pdfPageCoverage(for: left) == nil)
        #expect(positions.recordPDFPages([9], for: right)?.pages == IndexSet([0, 1, 7, 8, 9]))
    }

    @Test func sameSizeReplacementWithPreservedMTimeRejectsThePriorOwner() throws {
        let directory = temporaryDirectory()
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }
        let url = directory.appendingPathComponent("document.pdf")
        let replacement = directory.appendingPathComponent("replacement.pdf")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        for (file, data) in [(url, "first"), (replacement, "other")] {
            try Data(data.utf8).write(to: file)
            try manager.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        }
        let before = try #require(PDFPageCoverage.Revision(url))
        let positions = FolderPositions(database: nil)
        let prior = positions.beginPDFPageCoverage(for: url, revision: before, count: 5).owner
        positions.recordPDFPages([0, 2], for: prior)
        _ = try manager.replaceItemAt(url, withItemAt: replacement, options: .usingNewMetadataOnly)
        let after = try #require(PDFPageCoverage.Revision(url))
        #expect(before != after)
        #expect(positions.pdfPageCoverage(for: url, revision: after) == nil)
        let current = positions.beginPDFPageCoverage(for: url, revision: after, count: 5)
        #expect(current.saved == nil)
        #expect(positions.recordPDFPages([1], for: current.owner)?.pages == IndexSet([1]))
        #expect(positions.recordPDFPages([3], for: prior) == nil)
        #expect(positions.pdfPageCoverage(for: prior) == nil)
        #expect(positions.pdfPageCoverage(for: url, revision: before) == nil)
        #expect(positions.pdfPageCoverage(for: url, revision: after)?.pages == IndexSet([1]))
    }

    @Test func sameInodeOverwriteWithRestoredMTimeResetsCoverage() throws {
        let directory = temporaryDirectory()
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }
        let url = directory.appendingPathComponent("document.pdf")
        try Data("first".utf8).write(to: url)
        try manager.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: url.path)
        let oldAttributes = try manager.attributesOfItem(atPath: url.path)
        let before = try #require(PDFPageCoverage.Revision(url))
        let positions = FolderPositions(database: nil)
        let prior = positions.beginPDFPageCoverage(for: url, revision: before, count: 5).owner
        positions.recordPDFPages([0, 2], for: prior)
        try overwriteInPlace(url, with: Data("other".utf8))
        let newAttributes = try manager.attributesOfItem(atPath: url.path)
        #expect(oldAttributes[.systemFileNumber] as? NSNumber == newAttributes[.systemFileNumber] as? NSNumber)
        #expect(oldAttributes[.size] as? NSNumber == newAttributes[.size] as? NSNumber)
        #expect(oldAttributes[.modificationDate] as? Date == newAttributes[.modificationDate] as? Date)
        let after = try #require(PDFPageCoverage.Revision(url))
        #expect(after != before)
        let current = positions.beginPDFPageCoverage(for: url, revision: after, count: 5)
        #expect(current.saved == nil)
        #expect(positions.recordPDFPages([3], for: prior) == nil)
        #expect(positions.recordPDFPages([3], for: current.owner)?.pages == IndexSet([3]))
    }

    @Test func coverageAndOpenPaneFollowFolderMove() throws {
        let directory = temporaryDirectory()
        let manager = FileManager.default
        defer { try? manager.removeItem(at: directory) }
        let database = try StateDatabase(directory: directory)
        let positions = FolderPositions(database: database, debounce: .seconds(60))
        let parent = directory.appendingPathComponent("before")
        let newParent = directory.appendingPathComponent("after")
        let before = parent.appendingPathComponent("document.pdf")
        let after = newParent.appendingPathComponent("document.pdf")
        try manager.createDirectory(at: parent, withIntermediateDirectories: false)
        try Data("sample".utf8).write(to: before)
        let revision = try #require(PDFPageCoverage.Revision(before))
        let owner = positions.beginPDFPageCoverage(for: before, revision: revision, count: 10).owner
        positions.recordPDFPages([0], for: owner)
        positions.flush()
        let move = positions.preparePDFCoverageMove(from: parent)
        try manager.moveItem(at: parent, to: newParent)
        positions.movePaths(from: parent, to: newParent, pdfCoverageMove: move)
        let newRevision = try #require(PDFPageCoverage.Revision(after))
        positions.recordPDFPages([1], for: owner)
        #expect(positions.pdfPageCoverage(for: owner)?.pages == IndexSet([0, 1]))
        positions.flush()
        let reopened = FolderPositions(database: database)
        #expect(reopened.pdfPageCoverage(for: before, revision: revision) == nil)
        #expect(reopened.pdfPageCoverage(for: after, revision: newRevision)?.pages == IndexSet([0, 1]))
    }

    @Test func trustedRenameRebindsTheChangedCTime() throws {
        let directory = temporaryDirectory()
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }
        let before = directory.appendingPathComponent("before.pdf")
        let after = directory.appendingPathComponent("after.pdf")
        try Data("sample".utf8).write(to: before)
        try manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: before.path)
        let revision = try #require(PDFPageCoverage.Revision(before))
        let positions = FolderPositions(database: nil)
        let owner = positions.beginPDFPageCoverage(for: before, revision: revision, count: 5).owner
        positions.recordPDFPages([0, 2], for: owner)
        let move = positions.preparePDFCoverageMove(from: before)
        try manager.moveItem(at: before, to: after)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: after.path)
        let renamed = try #require(PDFPageCoverage.Revision(after))
        #expect(renamed != revision)
        positions.movePaths(from: before, to: after, pdfCoverageMove: move)
        #expect(positions.pdfPageCoverage(for: before, revision: revision) == nil)
        #expect(positions.beginPDFPageCoverage(for: after, revision: renamed, count: 5).saved?.pages == IndexSet([0, 2]))
        #expect(positions.recordPDFPages([3], for: owner)?.pages == IndexSet([0, 2, 3]))
    }

    @Test func preflightExcludesOverwrittenSourceAndRetiresItsOwner() throws {
        let directory = temporaryDirectory()
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }
        let before = directory.appendingPathComponent("before.pdf")
        let after = directory.appendingPathComponent("after.pdf")
        try Data("first".utf8).write(to: before)
        let revision = try #require(PDFPageCoverage.Revision(before))
        let positions = FolderPositions(database: nil)
        let owner = positions.beginPDFPageCoverage(for: before, revision: revision, count: 5).owner
        positions.recordPDFPages([0, 2], for: owner)
        try overwriteInPlace(before, with: Data("other".utf8))
        let move = positions.preparePDFCoverageMove(from: before)
        try manager.moveItem(at: before, to: after)
        let moved = try #require(PDFPageCoverage.Revision(after))
        positions.movePaths(from: before, to: after, pdfCoverageMove: move)
        #expect(positions.pdfPageCoverage(for: before, revision: revision) == nil)
        #expect(positions.pdfPageCoverage(for: after, revision: moved) == nil)
        #expect(positions.recordPDFPages([3], for: owner) == nil)
    }

    @Test func trustedMoveLeavesReplacementOpenedAtTheSourceIntact() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (source, target) = try stageMove(in: directory)
        let positions = FolderPositions(database: nil)
        let oldRevision = try #require(PDFPageCoverage.Revision(source))
        let oldOwner = positions.beginPDFPageCoverage(for: source, revision: oldRevision, count: 10).owner
        positions.recordPDFPages([1], for: oldOwner)
        let move = positions.preparePDFCoverageMove(from: source)
        try FileManager.default.moveItem(at: source, to: target)
        let moved = try #require(PDFPageCoverage.Revision(target))
        try Data("other".utf8).write(to: source)
        let current = try #require(PDFPageCoverage.Revision(source))
        let currentOwner = positions.beginPDFPageCoverage(for: source, revision: current, count: 10).owner
        positions.recordPDFPages([2], for: currentOwner)
        positions.movePaths(from: source, to: target, pdfCoverageMove: move)
        #expect(positions.pdfPageCoverage(for: target, revision: moved)?.pages == IndexSet([1]))
        #expect(positions.pdfPageCoverage(for: source, revision: current)?.pages == IndexSet([2]))
        #expect(positions.recordPDFPages([3], for: currentOwner)?.pages == IndexSet([2, 3]))
        #expect(positions.recordPDFPages([4], for: oldOwner) == nil)
    }

    @Test(arguments: [false, true])
    func trustedMovePreservesNewerDestinationRowOrOwner(rowOnly: Bool) throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (source, target) = try stageMove(in: directory)
        let positions = FolderPositions(database: nil)
        let oldRevision = try #require(PDFPageCoverage.Revision(source))
        let oldOwner = positions.beginPDFPageCoverage(for: source, revision: oldRevision, count: 10).owner
        positions.recordPDFPages([1], for: oldOwner)
        let move = positions.preparePDFCoverageMove(from: source)
        try FileManager.default.moveItem(at: source, to: target)
        let incoming = try #require(PDFPageCoverage.Revision(target))
        // Model a different revision opened at the target while filesystem results are being handed back.
        let newer = PDFPageCoverage.Revision(storageKey: "later target")
        let newerOwner = positions.beginPDFPageCoverage(for: target, revision: newer, count: 10).owner
        if rowOnly {
            positions.recordPDFPages([2], for: newerOwner)
            positions.endPDFPageCoverage(newerOwner)
        }
        positions.movePaths(from: source, to: target, pdfCoverageMove: move)
        #expect(positions.pdfPageCoverage(for: target, revision: incoming) == nil)
        #expect(positions.recordPDFPages([4], for: oldOwner) == nil)
        if rowOnly {
            #expect(positions.pdfPageCoverage(for: target, revision: newer)?.pages == IndexSet([2]))
        } else {
            #expect(positions.recordPDFPages([3], for: newerOwner)?.pages == IndexSet([3]))
        }
    }

    @Test func trustedMoveMergesMatchingNewDestinationCoverage() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (source, target) = try stageMove(in: directory)
        let positions = FolderPositions(database: nil)
        let oldRevision = try #require(PDFPageCoverage.Revision(source))
        let oldOwner = positions.beginPDFPageCoverage(for: source, revision: oldRevision, count: 10).owner
        positions.recordPDFPages([1], for: oldOwner)
        let move = positions.preparePDFCoverageMove(from: source)
        try FileManager.default.moveItem(at: source, to: target)
        let targetRevision = try #require(PDFPageCoverage.Revision(target))
        let targetOwner = positions.beginPDFPageCoverage(for: target, revision: targetRevision, count: 10).owner
        positions.recordPDFPages([2], for: targetOwner)
        positions.movePaths(from: source, to: target, pdfCoverageMove: move)
        #expect(positions.pdfPageCoverage(for: targetOwner)?.pages == IndexSet([1, 2]))
        #expect(positions.recordPDFPages([3], for: oldOwner)?.pages == IndexSet([1, 2, 3]))
    }

    @Test func trustedMoveRejectsSameLengthRewriteBetweenPreflightAndMove() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (source, target) = try stageMove(in: directory)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)],
                                              ofItemAtPath: source.path)
        let positions = FolderPositions(database: nil)
        let oldRevision = try #require(PDFPageCoverage.Revision(source))
        let oldOwner = positions.beginPDFPageCoverage(for: source, revision: oldRevision, count: 10).owner
        positions.recordPDFPages([1], for: oldOwner)
        let move = positions.preparePDFCoverageMove(from: source)
        try overwriteInPlace(source, with: Data("other".utf8))
        try FileManager.default.moveItem(at: source, to: target)
        let current = try #require(PDFPageCoverage.Revision(target))
        #expect(oldRevision.matchesMoveDestination(current))
        positions.movePaths(from: source, to: target, pdfCoverageMove: move)
        #expect(positions.pdfPageCoverage(for: target, revision: current) == nil)
        #expect(positions.recordPDFPages([2], for: oldOwner) == nil)
    }

    @Test func crossVolumeMoveCanChangeTheFilesystemIdentity() {
        var source = stat()
        source.st_dev = 1
        source.st_ino = 2
        source.st_size = 100
        source.st_mtimespec.tv_sec = 10
        source.st_ctimespec.tv_sec = 10
        let old = PDFPageCoverage.Revision(source)
        var destination = source
        destination.st_dev = 3
        destination.st_ino = 4
        destination.st_ctimespec.tv_sec = 11
        #expect(old.matchesMoveDestination(PDFPageCoverage.Revision(destination)))
        #expect(old != PDFPageCoverage.Revision(destination))
        destination = source
        destination.st_mtimespec.tv_nsec = 7
        #expect(!old.matchesMoveDestination(PDFPageCoverage.Revision(destination)))
        destination = source
        destination.st_ino = 4
        #expect(!old.matchesMoveDestination(PDFPageCoverage.Revision(destination)))
        destination.st_dev = 3
        destination.st_size = 99
        #expect(!old.matchesMoveDestination(PDFPageCoverage.Revision(destination)))
    }

    @Test func crossVolumeMoveAcceptsCoarseTimestampRounding() {
        var source = stat()
        source.st_dev = 1
        source.st_ino = 2
        source.st_size = 100
        source.st_mtimespec = timespec(tv_sec: 11, tv_nsec: 990_000_000)
        let earlier = PDFPageCoverage.Revision(source)
        var destination = source
        destination.st_dev = 3
        destination.st_ino = 4
        destination.st_mtimespec = timespec(tv_sec: 10, tv_nsec: 0)
        #expect(earlier.matchesMoveDestination(PDFPageCoverage.Revision(destination)))
        destination.st_mtimespec.tv_sec = 12
        #expect(earlier.matchesMoveDestination(PDFPageCoverage.Revision(destination)))
        destination.st_mtimespec.tv_sec = 14
        #expect(!earlier.matchesMoveDestination(PDFPageCoverage.Revision(destination)))
    }

    @Test func failedWriteRollsBackAndQuitFlushRetriesLatestBatch() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try StateDatabase(directory: directory)
        let positions = FolderPositions(database: database, debounce: .seconds(60))
        let url = directory.appendingPathComponent("document.pdf")
        let revision = PDFPageCoverage.Revision(storageKey: "revision")
        let owner = positions.beginPDFPageCoverage(for: url, revision: revision, count: 10).owner
        try database.perform { db in
            try db.execute("""
                CREATE TRIGGER reject_coverage BEFORE INSERT ON pdf_page_coverage
                BEGIN SELECT RAISE(ABORT, 'coverage test failure'); END
                """)
        }
        positions.recordPDF("pdf:1", for: url)
        positions.recordPDFPages([1], for: owner)
        positions.flush()
        let rolledBack = FolderPositions(database: database)
        #expect(rolledBack.pdfView(for: url) == nil)
        #expect(rolledBack.pdfPageCoverage(for: url, revision: revision) == nil)
        #expect(positions.writes == 0)
        try database.perform { try $0.execute("DROP TRIGGER reject_coverage") }
        positions.recordPDF("pdf:7", for: url)
        positions.recordPDFPages([7], for: owner)
        positions.flush()
        let saved = FolderPositions(database: database)
        #expect(saved.pdfView(for: url) == "pdf:7")
        #expect(saved.pdfPageCoverage(for: url, revision: revision)?.pages == IndexSet([1, 7]))
        #expect(positions.writes == 1)
        positions.recordPDFPages([7], for: owner)
        positions.flush()
        #expect(positions.writes == 1)
    }

    @Test func coverageAndPositionHaveSeparateCapacity() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try StateDatabase(directory: directory)
        let positions = FolderPositions(database: database, capacity: 1, debounce: .seconds(60))
        let first = directory.appendingPathComponent("first.pdf")
        let second = directory.appendingPathComponent("second.pdf")
        let revision = PDFPageCoverage.Revision(storageKey: "revision")
        positions.recordPDF("pdf:1", for: first)
        for url in [first, second] {
            let owner = positions.beginPDFPageCoverage(for: url, revision: revision, count: 10).owner
            positions.recordPDFPages([0], for: owner)
            positions.endPDFPageCoverage(owner)
        }
        positions.flush()
        let saved = FolderPositions(database: database)
        #expect(saved.pdfView(for: first) == "pdf:1")
        #expect(saved.pdfPageCoverage(for: first, revision: revision) == nil)
        #expect(saved.pdfPageCoverage(for: second, revision: revision)?.pages == IndexSet([0]))
    }

    @Test func repeatedFailureUsesBoundedReconciliationAndKeepsLatestCoverage() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try StateDatabase(directory: directory)
        let positions = FolderPositions(database: database, capacity: 2, debounce: .seconds(60))
        let inMemory = FolderPositions(database: nil, capacity: 2)
        let revision = PDFPageCoverage.Revision(storageKey: "revision")
        let paths = (0..<20).map { directory.appendingPathComponent("document-\($0).pdf") }
        func record(_ url: URL, in store: FolderPositions, page: Int) {
            let owner = store.beginPDFPageCoverage(for: url, revision: revision, count: 20).owner
            store.recordPDFPages(IndexSet([page]), for: owner)
            store.endPDFPageCoverage(owner)
        }
        record(paths[0], in: positions, page: 0)
        positions.flush()
        try database.perform { db in
            try db.execute("""
                CREATE TRIGGER reject_many BEFORE INSERT ON pdf_page_coverage
                BEGIN SELECT RAISE(ABORT, 'coverage test failure'); END
                """)
        }
        for (page, url) in paths.enumerated().dropFirst() {
            record(url, in: positions, page: page)
            record(url, in: inMemory, page: page)
            positions.flush()
            #expect(positions.pendingPDFCoverageWrites <= 2)
            #expect(inMemory.pendingPDFCoverageWrites == 0)
        }
        #expect(FolderPositions(database: database).pdfPageCoverage(for: paths[0], revision: revision)?.pages == IndexSet([0]))
        try database.perform { try $0.execute("DROP TRIGGER reject_many") }
        record(paths[19], in: positions, page: 0)
        positions.flush()
        #expect(positions.pendingPDFCoverageWrites == 0)
        let reopened = FolderPositions(database: database)
        #expect(reopened.pdfPageCoverage(for: paths[0], revision: revision) == nil)
        #expect(reopened.pdfPageCoverage(for: paths[18], revision: revision)?.pages == IndexSet([18]))
        #expect(reopened.pdfPageCoverage(for: paths[19], revision: revision)?.pages == IndexSet([0, 19]))
        try database.perform { db in
            try db.query("SELECT COUNT(*) FROM pdf_page_coverage", []) { #expect($0.int(0) == 2) }
        }
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("loupe-pdf-coverage-\(UUID().uuidString)")
    }

    private func stageMove(in directory: URL) throws -> (source: URL, destination: URL) {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let source = directory.appendingPathComponent("source.pdf")
        try Data("first".utf8).write(to: source)
        return (source, directory.appendingPathComponent("target.pdf"))
    }

    private func overwriteInPlace(_ url: URL, with bytes: Data) throws {
        let manager = FileManager.default
        let attributes = try manager.attributesOfItem(atPath: url.path)
        let modified = try #require(attributes[.modificationDate] as? Date)
        let file = try FileHandle(forWritingTo: url)
        try file.write(contentsOf: bytes)
        try file.close()
        try manager.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    }
}
