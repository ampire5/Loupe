import Foundation
import Testing
@testable import LoupeCore

@Suite struct FileViewHistoryTests {
    @Test func unseenRouteRejectsAConfirmedReceiptBeforeTheHistoryWorkerCanWrite() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try StateDatabase(directory: directory)
        let history = FileViewHistory(database: database, capacity: 128)
        let target = URL(fileURLWithPath: "/Examples/cat.jpg")
        let other = URL(fileURLWithPath: "/Examples/dog.jpg")
        let workerEntered = DispatchSemaphore(value: 0)
        let releaseWorker = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            database.perform { _ in
                workerEntered.signal()
                releaseWorker.wait()
            }
        }
        defer {
            releaseWorker.signal()
            history.flush()
        }
        try #require(workerEntered.wait(timeout: .now() + 5) == .success)
        let checkpoint = history.routeCheckpoint
        let reservedCandidate = history.presentation(for: target, client: UUID(), retry: {})
        let reserved = try #require(reservedCandidate)
        #expect(history.mayUseUnseenResult(for: target, since: checkpoint))
        let unrelatedCandidate = history.presentation(for: other, client: UUID(), retry: {})
        let unrelated = try #require(unrelatedCandidate)
        unrelated.presented(at: Date())
        #expect(history.mayUseUnseenResult(for: target, since: checkpoint))
        reserved.presented(at: Date())
        #expect(!history.mayUseUnseenResult(for: target, since: checkpoint))

        let afterAcceptance = history.routeCheckpoint
        #expect(!history.mayUseUnseenResult(for: target, since: afterAcceptance))

        let beforeOverflow = history.routeCheckpoint
        for index in 0..<65 {
            let url = URL(fileURLWithPath: "/Examples/bird-\(index).jpg")
            let receiptCandidate = history.presentation(for: url, client: UUID(), retry: {})
            let receipt = try #require(receiptCandidate)
            receipt.presented(at: Date())
        }
        #expect(!history.mayUseUnseenResult(for: target, since: beforeOverflow))
        #expect(!history.mayUseUnseenResult(since: beforeOverflow))
    }

    @Test func pendingMovesInvalidateUnseenResultsBeforeAndAfterTheCheckpoint() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try StateDatabase(directory: directory)
        let history = FileViewHistory(database: database)
        let from = URL(fileURLWithPath: "/Examples/cat.jpg"), to = URL(fileURLWithPath: "/Examples/dog.jpg")
        let workerEntered = DispatchSemaphore(value: 0), releaseWorker = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            database.perform { _ in
                workerEntered.signal()
                releaseWorker.wait()
            }
        }
        defer {
            releaseWorker.signal()
            history.flush()
        }
        try #require(workerEntered.wait(timeout: .now() + 5) == .success)
        let before = history.routeCheckpoint
        #expect(history.mayUseUnseenResult(since: before))
        history.movePaths(from: from, to: to)
        #expect(!history.mayUseUnseenResult(since: before))
        #expect(!history.mayUseUnseenResult(for: from, since: history.routeCheckpoint))
    }

    @Test func onlySuccessfulPresentationPersistsAndSurvivesCacheRemoval() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let database = try StateDatabase(directory: dir)
        let history = FileViewHistory(database: database)
        let url = URL(fileURLWithPath: "/Examples/cat.jpg")
        let receiptCandidate = history.presentation(for: url, client: UUID(), retry: {})
        let receipt = try #require(receiptCandidate)
        #expect(await history.lastViewed([url]).isEmpty)
        receipt.presented(at: nil)
        #expect(await history.lastViewed([url]).isEmpty)
        let date = Date(timeIntervalSince1970: 1234)
        receipt.presented(at: date)
        receipt.presented(at: date.addingTimeInterval(5)) // colour/refinement must not bump the same visit
        history.flush()
        let cacheDirectory = dir.appendingPathComponent("cache")
        let cache = try ThumbnailDatabase(directory: cacheDirectory, thumbSize: 512)
        cache.close()
        ThumbnailDatabase.removeFiles(in: cacheDirectory)
        let reopened = FileViewHistory(database: try StateDatabase(directory: dir))
        #expect(await reopened.lastViewed([url])[url] == date)
        let newerCandidate = reopened.presentation(for: url, client: UUID(), retry: {})
        let newer = try #require(newerCandidate)
        newer.presented(at: date.addingTimeInterval(10))
        reopened.flush()
        #expect(await reopened.lastViewed([url])[url] == date.addingTimeInterval(10))
        let lateOldCandidate = reopened.presentation(for: url, client: UUID(), retry: {})
        let lateOld = try #require(lateOldCandidate)
        lateOld.presented(at: date)
        reopened.flush()
        #expect(await reopened.lastViewed([url])[url] == date.addingTimeInterval(10))
    }
    @Test func boundedAdmissionRetriesAndUnshownReceiptsReleaseTheirSlot() throws {
        let history = FileViewHistory(database: nil, capacity: 1)
        let url = URL(fileURLWithPath: "/Examples/cat.jpg")
        var first = history.presentation(for: url, client: UUID(), retry: {})
        #expect(first != nil)
        #expect(history.presentation(for: url, client: UUID(), retry: {}) == nil)
        first = nil
        #expect(history.presentation(for: url, client: UUID(), retry: {}) != nil)
    }
    @Test func localRenameMovesHistoryButLeavesSourceURLsAlone() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let history = FileViewHistory(database: try StateDatabase(directory: dir))
        let old = URL(fileURLWithPath: "/Examples/cat.jpg"), new = URL(fileURLWithPath: "/Examples/dog.jpg")
        let source = URL(string: "photos://asset/example")!
        let date = Date(timeIntervalSince1970: 1234)
        for url in [old, source] {
            let receiptCandidate = history.presentation(for: url, client: UUID(), retry: {})
            let receipt = try #require(receiptCandidate)
            receipt.presented(at: date)
        }
        history.flush()
        let delayedCandidate = history.presentation(for: old, client: UUID(), retry: {})
        let delayed = try #require(delayedCandidate)
        history.movePaths(from: old, to: new)
        history.flush()
        delayed.presented(at: date.addingTimeInterval(1))
        history.flush()
        let values = await history.lastViewed([old, new, source])
        #expect(values[old] == nil)
        #expect(values[new] == date.addingTimeInterval(1))
        #expect(values[source] == date)
    }
}

@Suite struct FileViewHistoryAdmissionTests {
    @Test func spreadAdmissionIsAtomicAndHiddenPresentationsDoNotRecord() async throws {
        let history = FileViewHistory(database: nil, capacity: 2)
        let a = URL(fileURLWithPath: "/Examples/cat.jpg"), b = URL(fileURLWithPath: "/Examples/dog.jpg")
        var held = history.presentation(for: a, client: UUID(), retry: {})
        #expect(held != nil)
        #expect(history.presentations(for: [a, b], client: UUID(), retry: {}) == nil)
        held = nil
        let gate = FileViewVisibility()
        let date = Date(timeIntervalSince1970: 1234)
        gate.setVisible(true, at: date.addingTimeInterval(-1))
        let pairCandidate = history.presentations(for: [a, b], client: UUID(), visibility: gate, retry: {})
        let pair = try #require(pairCandidate)
        gate.setVisible(false, at: date.addingTimeInterval(1))
        pair[0].presented(at: date.addingTimeInterval(2))
        #expect(await history.lastViewed([a]).isEmpty)
        // A late callback for a frame that was actually visible still counts after the view is hidden.
        pair[0].presented(at: date)
        pair[1].presented(at: date)
        history.flush()
        #expect(await history.lastViewed([a, b]).count == 2)
    }
}

private final class HistoryNotifications<Event: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [Event] = []
    func append(_ event: Event) { lock.withLock { events.append(event) } }
    var values: [Event] { lock.withLock { events } }
}
@MainActor @Suite struct FileViewHistoryNotificationTests {
    @Test func delayedOlderFrameCannotRegressLiveTimestamp() async throws {
        let history = FileViewHistory(database: nil)
        let url = URL(fileURLWithPath: "/Examples/cat.jpg")
        let probe = HistoryNotifications<Date>()
        let observer = NotificationCenter.default.addObserver(forName: FileViewHistory.didChange, object: history, queue: .main) { note in
            if let dates = note.userInfo?["dates"] as? [URL: Date], let date = dates[url] { probe.append(date) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let first = Date(timeIntervalSince1970: 1234), later = first.addingTimeInterval(10)
        for date in [first, later, first] {
            let receiptCandidate = history.presentation(for: url, client: UUID(), retry: {})
            let receipt = try #require(receiptCandidate)
            receipt.presented(at: date)
            history.flush()
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while probe.values.count < 3, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(1)) }
        #expect(probe.values == [first, later, later])
    }

    @Test func moveNoticesCoalesceWithoutCrossingPresentationDates() async throws {
        let history = FileViewHistory(database: nil)
        let a = URL(fileURLWithPath: "/Examples/a.jpg"), b = URL(fileURLWithPath: "/Examples/b.jpg")
        let c = URL(fileURLWithPath: "/Examples/c.jpg"), d = URL(fileURLWithPath: "/Examples/d.jpg")
        let e = URL(fileURLWithPath: "/Examples/e.jpg")
        let probe = HistoryNotifications<String>()
        let observer = NotificationCenter.default.addObserver(forName: FileViewHistory.didChange,
                                                              object: history, queue: .main) { note in
            if let move = note.userInfo?["pathMove"] as? PathMove { probe.append(move.from) }
            if note.userInfo?["pathMovesCoalesced"] as? Bool == true { probe.append("several moves") }
            if let dates = note.userInfo?["dates"] as? [URL: Date], dates[c] != nil { probe.append("shown") }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        history.movePaths(from: a, to: b)
        let candidate = history.presentation(for: c, client: UUID(), retry: {})
        let receipt = try #require(candidate)
        let date = Date(timeIntervalSince1970: 1234)
        receipt.presented(at: date)
        history.movePaths(from: c, to: d)
        history.flush()
        // Clear this batch before starting the independent pair of consecutive moves.
        let first = ContinuousClock.now + .seconds(2)
        while probe.values.count < 3, ContinuousClock.now < first { try await Task.sleep(for: .milliseconds(1)) }
        #expect(probe.values == [a.path, "shown", c.path])
        history.movePaths(from: d, to: e)
        history.movePaths(from: b, to: a)
        history.flush()
        let deadline = ContinuousClock.now + .seconds(2)
        while probe.values.count < 4, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        #expect(probe.values == [a.path, "shown", c.path, "several moves"])
        #expect(await history.lastViewed([c, d, e]) == [e: date])
    }
}

@Suite struct FileViewRetryBudgetTests {
    @Test func presentationRetriesStopAtTheBudgetOrFirstConfirmedFrame() throws {
        let history = FileViewHistory(database: nil)
        let receiptCandidate = history.presentation(for: URL(fileURLWithPath: "/Examples/cat.jpg"), client: UUID(), retry: {})
        let receipt = try #require(receiptCandidate)
        for _ in 0..<16 { #expect(receipt.requestPresentationRetry()) }
        #expect(!receipt.requestPresentationRetry())
        receipt.presented(at: Date())
        #expect(!receipt.requestPresentationRetry())
        history.flush()
    }
}
