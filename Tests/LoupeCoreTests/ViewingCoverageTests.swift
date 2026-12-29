import Foundation
import HomeScreenModel
import Testing
@testable import LoupeCore

@Suite struct ViewingCoverageTests {
    private static let viewed = Date(timeIntervalSince1970: 1234)

    @Test func jumpDoesNotFillGapOrDependOnSort() {
        let files = (1...100).map { URL(fileURLWithPath: "/fixture/\($0).jpg") }
        let dates = [files[0]: Self.viewed, files[99]: Self.viewed]
        let coverage = ViewingCoverage.snapshot(order: files, dates: dates)
        #expect(coverage?.seen == IndexSet([0, 99]))
        #expect(coverage?.count == 100)
        #expect(coverage?.seen.contains(49) == false)
        var reordered = Array(files.reversed())
        reordered.swapAt(0, 47)
        #expect(ViewingCoverage.snapshot(order: reordered, dates: dates)?.seen == IndexSet([47, 99]))
        #expect(PhotoMarks.unseen(order: files, history: .complete(dates), modified: { _ in nil }) == Set(files[1..<99]))
        #expect(PhotoMarks.unseen(order: reordered, history: .complete(dates), modified: { _ in nil }) == Set(files[1..<99]))
    }

    @Test func modificationMarksTheCardIndependentlyOfCoverage() {
        let files = (1...3).map { URL(fileURLWithPath: "/fixture/\($0).jpg") }
        let dates = [files[0]: Self.viewed, files[2]: Self.viewed]
        let newer = Self.viewed.addingTimeInterval(1)
        #expect(PhotoMarks.unseen(order: files, history: .complete(dates), modified: { $0 == files[2] ? newer : Self.viewed })
            == Set(files[1...]))
        #expect(ViewingCoverage.snapshot(order: files, dates: dates)?.seen == IndexSet([0, 2]))
    }

    @Test func removedPathsLeaveTheDenominatorAndCanReappear() {
        let earlier = URL(fileURLWithPath: "/fixture/cat.jpg")
        let later = URL(fileURLWithPath: "/fixture/dog.jpg")
        let dates = [earlier: Self.viewed]
        let reduced = ViewingCoverage.snapshot(order: [later], dates: dates)
        #expect(reduced?.seen.isEmpty == true)
        #expect(reduced?.count == 1)
        let reappeared = ViewingCoverage.snapshot(order: [later, earlier], dates: dates)
        #expect(reappeared?.seen == IndexSet(integer: 1))
        #expect(reappeared?.count == 2)
    }

    @Test func unavailableHistoryDoesNotMarkEveryPhotoUnviewed() async throws {
        let files = [URL(fileURLWithPath: "/fixture/cat.jpg"), URL(fileURLWithPath: "/fixture/dog.jpg")]
        let history = FileViewHistory(database: nil)
        let candidate = history.presentation(for: files[0], client: UUID(), retry: {})
        let receipt = try #require(candidate)
        receipt.presented(at: Self.viewed)
        history.flush()
        let result = await history.read(files)
        #expect(result == .partial([files[0]: Self.viewed]))
        #expect(await history.lastViewed(files) == [files[0]: Self.viewed])
        #expect(ViewingCoverage.snapshot(order: files, dates: result.completeDates) == nil)
        #expect(PhotoMarks.unseen(order: files, history: result, modified: { _ in nil }).isEmpty)
        #expect(PhotoMarks.unseen(order: files, history: nil, modified: { _ in nil }).isEmpty)
        #expect(PhotoMarks.unseen(order: files, history: .complete([:]), modified: { _ in nil }) == Set(files))
    }

    @Test func sqliteFailureReturnsCachedDatesAndRecoversAfterTheReadFails() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try StateDatabase(directory: directory)
        let history = FileViewHistory(database: database)
        let old = URL(fileURLWithPath: "/fixture/cat.jpg"), unseen = URL(fileURLWithPath: "/fixture/dog.jpg")
        let candidate = history.presentation(for: old, client: UUID(), retry: {})
        let receipt = try #require(candidate)
        receipt.presented(at: Self.viewed)
        history.flush()
        #expect(await history.read([old, unseen]) == .complete([old: Self.viewed]))
        try database.perform { try $0.execute("ALTER TABLE file_views RENAME TO backup_file_views") }
        #expect(await history.read([old, unseen]) == .partial([old: Self.viewed]))
        try database.perform { try $0.execute("ALTER TABLE backup_file_views RENAME TO file_views") }
        #expect(await history.read([old, unseen]) == .complete([old: Self.viewed]))
    }

    @Test(arguments: [false, true]) func partialLookupRetriesOnReturnOrRealSortChange(returning: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try StateDatabase(directory: directory)
        let history = FileViewHistory(database: database)
        let files = [URL(fileURLWithPath: "/fixture/cat.jpg"), URL(fileURLWithPath: "/fixture/dog.jpg")]
        try present(files[0], in: history)
        history.flush()
        try database.perform { try $0.execute("ALTER TABLE file_views RENAME TO backup_file_views") }
        var lookup = ViewingHistoryLookup()
        let first = BrowserSort.standard
        let started = lookup.begin(sort: first)
        try #require(started)
        lookup.finish(await history.readSnapshot(files), for: lookup.generation, currentEpoch: history.currentEpoch)
        #expect(lookup.result == .partial([files[0]: Self.viewed]))
        let ordinaryUpdateStarted = lookup.begin(sort: first)
        #expect(!ordinaryUpdateStarted)

        try database.perform { try $0.execute("ALTER TABLE backup_file_views RENAME TO file_views") }
        let next = returning ? first : BrowserSort(key: .name, ascending: false)
        let retryStarted = lookup.begin(sort: next, returning: returning)
        try #require(retryStarted)
        #expect(lookup.result?.dates == [files[0]: Self.viewed])
        let duplicateStarted = lookup.begin(sort: next)
        #expect(!duplicateStarted)
        let retry = await history.readSnapshot(files, preserving: lookup.snapshot)
        lookup.finish(retry, for: lookup.generation, currentEpoch: history.currentEpoch)
        #expect(ViewingCoverage.snapshot(order: files, dates: lookup.result?.completeDates)?.seen == IndexSet(integer: 0))
        let completeLookupStarted = lookup.begin(sort: next)
        #expect(!completeLookupStarted)
    }

    @Test func anInlineListingMutationRejectsThePriorHistoryReply() {
        let old = URL(fileURLWithPath: "/fixture/a.jpg"), new = URL(fileURLWithPath: "/fixture/b.jpg")
        var lookup = ViewingHistoryLookup()
        let beforeRename = lookup.generation
        _ = lookup.begin(sort: .standard)
        lookup.invalidate()
        let afterRename = lookup.generation
        let restarted = lookup.begin(sort: .standard)
        #expect(restarted)
        let epoch = UUID()
        let publishedOld = lookup.finish(.init(result: .complete([old: Self.viewed]), epoch: epoch),
                                         for: beforeRename, currentEpoch: epoch)
        #expect(!publishedOld)
        #expect(lookup.result == nil)
        let publishedNew = lookup.finish(.init(result: .complete([new: Self.viewed]), epoch: epoch),
                                         for: afterRename, currentEpoch: epoch)
        #expect(publishedNew)
        #expect(lookup.result?.dates == [new: Self.viewed])
    }

    @Test func inlineRenameStillBelongsToTheListingAfterItsFinalDelivery() async throws {
        let old = URL(fileURLWithPath: "/fixture/a.jpg"), renamed = URL(fileURLWithPath: "/fixture/b.jpg")
        var gate = BrowserListingGate()
        let owner = gate.begin("/fixture")
        let acceptedStored = gate.admitsStored(token: owner)
        try #require(acceptedStored)
        var lookup = ViewingHistoryLookup()
        let provisional = lookup.generation
        let (fileAction, completion) = AsyncStream<URL>.makeStream()
        let result = Task { await fileAction.first(where: { _ in true }) }

        let acceptedFinal = gate.admits(complete: true, token: owner)
        try #require(acceptedFinal)
        lookup.invalidate()
        let final = lookup.generation
        #expect(final != provisional)
        completion.yield(renamed)
        completion.finish()
        let replacement = try #require(await result.value)
        #expect(replacement == renamed)
        let finalEntry = BrowserEntry(url: old, name: "a.jpg", kind: .file, date: Self.viewed, size: 100)
        let current = gate.entryForInlineChange(owner: owner, old: old, shown: finalEntry)
        #expect(current?.date == Self.viewed)
        #expect(current?.size == 100)
        let differentEntry = BrowserEntry(url: renamed, name: "b.jpg", kind: .file)
        #expect(gate.entryForInlineChange(owner: owner, old: old, shown: differentEntry) == nil)
        let newer = gate.begin("/fixture")
        #expect(newer != owner)
        #expect(gate.entryForInlineChange(owner: owner, old: old, shown: finalEntry) == nil)
    }

    @Test func failedRenameRepairsBeforePersistingTheNextVisit() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try StateDatabase(directory: directory)
        let history = FileViewHistory(database: database)
        let a = URL(fileURLWithPath: "/fixture/a.jpg"), b = URL(fileURLWithPath: "/fixture/b.jpg")
        let c = URL(fileURLWithPath: "/fixture/c.jpg")
        try present(a, in: history)
        history.flush()
        try blockHistoryDeletes(in: database)
        history.movePaths(from: a, to: b)
        history.flush()
        #expect(try storedPaths(in: database) == [a.path])
        #expect(await history.read([a, b]) == .partial([b: Self.viewed]))

        try database.perform { try $0.execute("DROP TRIGGER block_view_delete") }
        let later = Self.viewed.addingTimeInterval(30)
        try present(c, at: later, in: history)
        history.flush()
        #expect(try storedPaths(in: database) == [b.path, c.path])
        let reopened = FileViewHistory(database: try StateDatabase(directory: directory))
        #expect(await reopened.read([a, b, c]) == .complete([b: Self.viewed, c: later]))
    }

    @Test func queuedRenamesStayInOrderWithAVisitToAReusedPath() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try StateDatabase(directory: directory)
        let history = FileViewHistory(database: database)
        let a = URL(fileURLWithPath: "/fixture/a.jpg"), b = URL(fileURLWithPath: "/fixture/b.jpg")
        let d = URL(fileURLWithPath: "/fixture/d.jpg")
        try present(a, in: history)
        history.flush()
        try blockHistoryDeletes(in: database)
        history.movePaths(from: a, to: b)
        let later = Self.viewed.addingTimeInterval(30)
        try present(a, at: later, in: history)
        history.movePaths(from: b, to: d)
        history.flush()
        #expect(try storedPaths(in: database) == [a.path])
        try database.perform { try $0.execute("DROP TRIGGER block_view_delete") }
        let reopened = FileViewHistory(database: try StateDatabase(directory: directory))
        #expect(await reopened.read([a, b, d]) == .complete([a: later, d: Self.viewed]))
        #expect(try storedPaths(in: database) == [a.path, d.path])
    }

    @Test func blockedRenameDoesNotQueueAThousandIndependentVisitBatches() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try StateDatabase(directory: directory)
        let history = FileViewHistory(database: database)
        let a = URL(fileURLWithPath: "/fixture/a.jpg"), b = URL(fileURLWithPath: "/fixture/b.jpg")
        let others = (1...1_000).map { URL(fileURLWithPath: "/fixture/photo-\($0).jpg") }
        try present(a, in: history)
        history.flush()
        try blockHistoryDeletes(in: database)
        history.movePaths(from: a, to: b)
        for url in others {
            try present(url, in: history)
            history.flush()
        }
        try database.perform { db in
            var queued = 0
            try db.query("SELECT count(*) FROM file_view_repairs", []) { queued = Int($0.int(0)) }
            #expect(queued == 1)
            try db.execute("DROP TRIGGER block_view_delete")
        }
        let result = await history.read([a, b] + others)
        #expect(result.completeDates?.count == 1_001)
        #expect(result.dates[a] == nil)
        #expect(result.dates[b] == Self.viewed)
    }

    @Test func successfulRepairContinuesInBatchesWithoutAnotherHistoryRequest() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try StateDatabase(directory: directory)
        let history = FileViewHistory(database: database)
        let original = (1...24).map { URL(fileURLWithPath: "/fixture/original-\($0).jpg") }
        let relocated = (1...24).map { URL(fileURLWithPath: "/fixture/moved-\($0).jpg") }
        for url in original { try present(url, in: history) }
        history.flush()
        try blockHistoryDeletes(in: database)
        for (old, new) in zip(original, relocated) { history.movePaths(from: old, to: new) }
        history.flush()
        try database.perform { try $0.execute("DROP TRIGGER block_view_delete") }
        _ = await history.read([original[0], relocated[0]])

        let expected = Set(relocated.map(\.path))
        let deadline = ContinuousClock.now + .seconds(2)
        var paths = try storedPaths(in: database)
        while paths != expected, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
            paths = try storedPaths(in: database)
        }
        #expect(paths == expected)
        #expect(await history.read(original + relocated).completeDates?.count == relocated.count)
    }

    @Test func lostMoveKeepsHistoryIncompleteAfterStorageRecoversAndReopens() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try StateDatabase(directory: directory)
        let history = FileViewHistory(database: database)
        let a = URL(fileURLWithPath: "/fixture/a.jpg"), b = URL(fileURLWithPath: "/fixture/b.jpg")
        let stale = URL(fileURLWithPath: "/fixture/stale.jpg"), moved = URL(fileURLWithPath: "/fixture/moved.jpg")
        let next = URL(fileURLWithPath: "/fixture/next.jpg")
        try present(a, in: history)
        try present(stale, in: history)
        history.flush()
        try blockHistoryDeletes(in: database)
        try database.perform { db in
            try db.execute("""
                CREATE TABLE file_view_repairs (id INTEGER PRIMARY KEY, mutation BLOB NOT NULL);
                CREATE TRIGGER block_repair_insert BEFORE INSERT ON file_view_repairs
                BEGIN SELECT RAISE(ABORT, 'temporarily blocked'); END;
                CREATE TRIGGER block_incomplete_marker BEFORE INSERT ON browser_state
                WHEN new.key = 'file-view-history-incomplete'
                BEGIN SELECT RAISE(ABORT, 'temporarily blocked'); END
                """)
        }
        history.movePaths(from: a, to: b)
        for index in 1...64 {
            let from = URL(fileURLWithPath: "/fixture/queued-\(index).jpg")
            let to = URL(fileURLWithPath: "/fixture/moved-\(index).jpg")
            history.movePaths(from: from, to: to)
        }
        history.movePaths(from: stale, to: moved)
        history.flush()
        try database.perform {
            try $0.execute("DROP TRIGGER block_repair_insert; DROP TRIGGER block_view_delete; DROP TRIGGER block_incomplete_marker")
        }
        try present(next, in: history)
        history.flush()
        #expect(try storedPaths(in: database).contains(stale.path)) // That move could not be retained.
        #expect(try storedPaths(in: database).contains(next.path))
        let reopened = FileViewHistory(database: try StateDatabase(directory: directory))
        #expect(await reopened.lastViewed([next]) == [next: Self.viewed])
        #expect(await reopened.read([stale, moved, next]) == .partial([next: Self.viewed]))

        let movedNext = URL(fileURLWithPath: "/fixture/moved-next.jpg")
        reopened.movePaths(from: next, to: movedNext)
        reopened.flush()
        let reopenedAfterMove = FileViewHistory(database: try StateDatabase(directory: directory))
        #expect(await reopenedAfterMove.read([stale, next, movedNext]) == .partial([movedNext: Self.viewed]))
    }

    @Test func aNewUnrecoverableMoveRetiresThePreviousVerifiedEpoch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try StateDatabase(directory: directory)
        try database.perform { db in
            try db.run("INSERT INTO browser_state(key, value) VALUES('file-view-history-incomplete', '1')", [])
        }
        let history = FileViewHistory(database: database)
        let a = URL(fileURLWithPath: "/fixture/a.jpg"), b = URL(fileURLWithPath: "/fixture/b.jpg")
        let fresh = URL(fileURLWithPath: "/fixture/new-epoch.jpg")
        try present(a, in: history)
        history.flush()
        #expect(await history.read([a]) == .partial([a: Self.viewed]))
        try blockHistoryDeletes(in: database)
        history.movePaths(from: a, to: b)
        for index in 1...64 {
            let old = URL(fileURLWithPath: "/fixture/old-\(index).jpg")
            let new = URL(fileURLWithPath: "/fixture/new-\(index).jpg")
            history.movePaths(from: old, to: new)
        }
        history.flush()
        try database.perform { db in
            var queued = 0
            try db.query("SELECT count(*) FROM file_view_repairs", []) { queued = Int($0.int(0)) }
            #expect(queued == 64)
        }
        try present(fresh, in: history)
        history.flush()
        do {
            let reopenedWhileBlocked = FileViewHistory(database: try StateDatabase(directory: directory))
            #expect(await reopenedWhileBlocked.read([a, b, fresh]) == .partial([fresh: Self.viewed]))
        }
        try database.perform { try $0.execute("DROP TRIGGER block_view_delete") }
        history.flush()
        let deadline = ContinuousClock.now + .seconds(2)
        while try hasDurableRepairs(in: database), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        let reopened = FileViewHistory(database: try StateDatabase(directory: directory))
        #expect(await reopened.read([a, b, fresh]) == .partial([fresh: Self.viewed]))
        #expect(try storedPaths(in: database).contains(b.path))
    }

    @Test func lostMoveRetiresLiveDatesAcrossRetriesAndReadChunks() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try StateDatabase(directory: directory)
        _ = try database.perform { db in
            try db.run("INSERT INTO browser_state(key, value) VALUES('file-view-history-incomplete', '1')", [])
        }
        let history = FileViewHistory(database: database)
        let a = URL(fileURLWithPath: "/fixture/a.jpg"), b = URL(fileURLWithPath: "/fixture/b.jpg")
        let anchor = URL(fileURLWithPath: "/fixture/anchor.jpg")
        let fresh = URL(fileURLWithPath: "/fixture/fresh.jpg")
        try present(a, in: history)
        try present(anchor, in: history)
        history.flush()
        let snapshot = await history.readSnapshot([a])
        let known = snapshot.result
        try #require(known == .partial([a: Self.viewed]))
        try blockHistoryDeletes(in: database)
        history.movePaths(from: anchor, to: b)
        for index in 1..<64 {
            history.movePaths(from: URL(fileURLWithPath: "/fixture/old-\(index).jpg"), to: b)
        }
        history.flush()
        try #require(await history.read([a]) == known)

        // Hold the worker behind a write. Queue chunk one, then the lost move and a fresh visit.
        // Chunk two can only enter the worker after both mutations.
        let unblock = DispatchSemaphore(value: 0)
        await withCheckedContinuation { (entered: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .utility).async {
                database.perform { _ in
                    entered.resume()
                    _ = unblock.wait(timeout: .now() + 5)
                }
            }
        }
        defer { unblock.signal() }
        try present(URL(fileURLWithPath: "/fixture/barrier.jpg"), in: history)
        let large = Task { await history.read(Array(repeating: a, count: 256) + [fresh]) }
        try await requireQueuedRead(in: history)
        history.movePaths(from: a, to: b)
        try present(fresh, in: history)
        unblock.signal()
        #expect(await large.value == .partial([fresh: Self.viewed]))
        var lookup = ViewingHistoryLookup()
        let late = lookup.finish(snapshot, for: lookup.generation, currentEpoch: history.currentEpoch)
        #expect(!late)
        let retry = await history.readSnapshot([a, fresh], preserving: snapshot)
        #expect(retry.result == .partial([fresh: Self.viewed]))
        #expect(retry.epoch == history.currentEpoch)
        #expect(await history.read([a, fresh], preserving: known.dates) == .partial([fresh: Self.viewed]))
    }

    private func hasDurableRepairs(in database: StateDatabase) throws -> Bool {
        try database.perform { db in
            var pending = false
            try db.query("SELECT 1 FROM file_view_repairs LIMIT 1", []) { _ in pending = true }
            return pending
        }
    }

    @Test func newerReadReplacesAQueuedChunkAndCancellationRemovesTheReplacement() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try StateDatabase(directory: directory)
        let history = FileViewHistory(database: database)
        let unblock = DispatchSemaphore(value: 0)
        await withCheckedContinuation { (entered: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .utility).async {
                database.perform { _ in
                    entered.resume()
                    _ = unblock.wait(timeout: .now() + 3)
                }
            }
        }
        defer { unblock.signal() }
        try present(URL(fileURLWithPath: "/fixture/anchor.jpg"), in: history)

        let files = (1...10_000).map { URL(fileURLWithPath: "/fixture/photo-\($0).jpg") }
        let reader = UUID()
        let old = Task { await history.read(files, preserving: [:], reader: reader) }
        try await requireQueuedRead(in: history)
        let replacement = Task { await history.read(files, preserving: [:], reader: reader) }
        #expect(await old.value == .partial([:]))
        try await requireQueuedRead(in: history)
        replacement.cancel()
        #expect(await replacement.value == .partial([:]))
        #expect(history.pendingReadCount == 0)
        unblock.signal()
        history.flush()
    }

    private func requireQueuedRead(in history: FileViewHistory) async throws {
        let deadline = ContinuousClock.now + .milliseconds(500)
        while history.pendingReadCount == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        try #require(history.pendingReadCount == 1)
    }

    private func present(_ url: URL, at date: Date = Self.viewed, in history: FileViewHistory) throws {
        let candidate = history.presentation(for: url, client: UUID(), retry: {})
        let receipt = try #require(candidate)
        receipt.presented(at: date)
    }

    private func blockHistoryDeletes(in database: StateDatabase) throws {
        try database.perform { db in
            try db.execute("""
                CREATE TRIGGER block_view_delete BEFORE DELETE ON file_views
                BEGIN SELECT RAISE(ABORT, 'temporarily blocked'); END
                """)
        }
    }

    private func storedPaths(in database: StateDatabase) throws -> Set<String> {
        try database.perform { db in
            var paths: Set<String> = []
            try db.query("SELECT path FROM file_views", []) { paths.insert($0.text(0)) }
            return paths
        }
    }

    @Test func delayedOlderWriteCannotRegressTheStoredDate() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try StateDatabase(directory: directory)
        let url = URL(fileURLWithPath: "/fixture/cat.jpg")
        let initial = FileViewHistory(database: database)
        let later = Self.viewed.addingTimeInterval(30)
        let candidate = initial.presentation(for: url, client: UUID(), retry: {})
        let receipt = try #require(candidate)
        receipt.presented(at: later)
        initial.flush()
        let otherWindow = FileViewHistory(database: database)
        let older = otherWindow.presentation(for: url, client: UUID(), retry: {})
        let lateReceipt = try #require(older)
        lateReceipt.presented(at: Self.viewed)
        otherWindow.flush()
        #expect(await otherWindow.read([url]) == .complete([url: later]))
    }

    @Test func volatileHistoryFollowsRenameEvenIfTheDatabaseCannotMoveItsRows() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try StateDatabase(directory: directory)
        let history = FileViewHistory(database: database)
        let old = URL(fileURLWithPath: "/fixture/cat.jpg"), new = URL(fileURLWithPath: "/fixture/dog.jpg")
        let candidate = history.presentation(for: old, client: UUID(), retry: {})
        let receipt = try #require(candidate)
        receipt.presented(at: Self.viewed)
        history.flush()
        try database.perform { try $0.execute("DROP TABLE file_views") }
        history.movePaths(from: old, to: new)
        history.flush()
        #expect(await history.read([old, new]) == .partial([new: Self.viewed]))
    }

    @Test func listingURLAliasesShareAHistoryRowAndKeepTheirLookupKeys() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = FileViewHistory(database: try StateDatabase(directory: directory))
        let canonical = URL(fileURLWithPath: "/fixture/cat.jpg")
        let alias = URL(string: "file:///fixture/./cat.jpg")!
        let candidate = history.presentation(for: canonical, client: UUID(), retry: {})
        let receipt = try #require(candidate)
        receipt.presented(at: Self.viewed)
        history.flush()
        #expect(alias != canonical)
        #expect(await history.read([canonical, alias]) == .complete([canonical: Self.viewed, alias: Self.viewed]))
    }

    @Test func webImagesDoNotReserveSpaceOrAppearInHistory() async throws {
        let history = FileViewHistory(database: nil, capacity: 1)
        let web = WebImageLocation.url(for: URL(string: "https://example.com/cat.jpg")!, in: UUID())
        let local = URL(fileURLWithPath: "/fixture/cat.jpg")
        let candidate = history.presentations(for: [web, local], client: UUID(), retry: {})
        let receipts = try #require(candidate)
        #expect(receipts.count == 2)
        #expect(!receipts[0].isPending)
        #expect(!receipts[0].requestPresentationRetry())
        receipts[0].presented(at: Self.viewed)
        receipts[1].presented(at: Self.viewed)
        history.flush()
        #expect(await history.read([web]) == .complete([:]))
        #expect(await history.read([web, local]) == .partial([local: Self.viewed]))
    }

    @Test func comparisonConfirmsItsTwoPanesIndependentlyAcrossVisibilityIntervals() async throws {
        let history = FileViewHistory(database: nil)
        let left = URL(fileURLWithPath: "/fixture/cat.jpg"), right = URL(fileURLWithPath: "/fixture/dog.jpg")
        let visible = FileViewVisibility(), leftVisit = FileViewVisit(), rightVisit = FileViewVisit()
        let start = Self.viewed
        visible.setVisible(true, at: start)
        let first = history.presentation(for: left, client: UUID(), visibility: visible, visit: leftVisit, retry: {})
        let second = history.presentation(for: right, client: UUID(), visibility: visible, visit: rightVisit, retry: {})
        let leftReceipt = try #require(first), rightReceipt = try #require(second)
        visible.setVisible(false, at: start.addingTimeInterval(1))
        leftReceipt.presented(at: start.addingTimeInterval(0.5)) // Drawable callback delivered after hiding.
        rightReceipt.presented(at: start.addingTimeInterval(2)) // An old frame completed while hidden.
        history.flush()
        #expect(leftVisit.isConfirmed)
        #expect(!rightVisit.isConfirmed)
        #expect(await history.lastViewed([left, right]) == [left: start.addingTimeInterval(0.5)])

        let reopenedAt = start.addingTimeInterval(3)
        visible.setVisible(true, at: reopenedAt)
        let third = history.presentation(for: right, client: UUID(), visibility: visible, visit: rightVisit, retry: {})
        let reattached = try #require(third)
        let fourth = history.presentation(for: left, client: UUID(), visibility: visible, visit: leftVisit, retry: {})
        let alreadyViewed = try #require(fourth)
        #expect(!alreadyViewed.isPending)
        reattached.presented(at: reopenedAt)
        alreadyViewed.presented(at: reopenedAt)
        history.flush()
        #expect(await history.lastViewed([left, right]) == [left: start.addingTimeInterval(0.5), right: reopenedAt])
    }
}
