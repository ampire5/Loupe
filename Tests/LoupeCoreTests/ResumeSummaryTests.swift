import Foundation
import Testing
@testable import LoupeCore

struct ResumeSummaryTests {
    private let folder = URL(fileURLWithPath: "/Examples/Resume", isDirectory: true)

    @Test func unknownIsNotZero() {
        #expect(ResumeSummary.remaining(total: 100, viewed: 2, complete: true) == 98)
        #expect(ResumeSummary.remaining(total: 100, viewed: 2, complete: false) == nil)
        #expect(ResumeSummary.remaining(total: 2, viewed: 3, complete: true) == nil)
        #expect(ResumeSummary.remaining(total: 0, viewed: 0, complete: true) == 0)
    }

    @Test func authoritativePositionPersistsOnlyForItsVisitAndPhoto() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try StateDatabase(directory: directory)
        let store = RecentStore(database: database)
        enter(store)
        let visit = try #require(store.visitToken(for: folder))
        store.viewed(folder, file: "002.jpg", index: 0, count: 1)
        let initial = try #require(store.entry(for: folder))
        store.refreshPosition(folder, file: "002.jpg", index: 100, count: 100, for: visit)
        #expect(store.entry(for: folder) == initial)

        store.refreshPosition(folder, file: "002.jpg", index: 1, count: 100, for: visit)
        store.flush()
        let restored = RecentStore(database: database)
        let saved = try #require(restored.entry(for: folder))
        #expect(saved.file == initial.file)
        #expect(saved.opened == initial.opened)
        let stale = ResumeSummary(saved, stale: true)
        #expect(stale.current == 2)
        #expect(stale.positionTotal == 100)
        let unchanged = try #require(store.resumeState(for: saved))
        store.refreshPosition(folder, file: "002.jpg", index: 1, count: 100, for: visit)
        #expect(store.isCurrent(unchanged))

        enter(store)
        let next = try #require(store.visitToken(for: folder))
        let entered = try #require(store.entry(for: folder))
        store.refreshPosition(folder, file: "002.jpg", index: 4, count: 100, for: visit)
        #expect(store.entry(for: folder) == entered)
        store.viewed(folder, file: "003.jpg", index: 2, count: 100)
        let moved = try #require(store.entry(for: folder))
        store.refreshPosition(folder, file: "002.jpg", index: 3, count: 100, for: next)
        #expect(store.entry(for: folder) == moved)
        store.hide(moved.path)
        let hidden = try #require(store.entry(for: folder))
        store.refreshPosition(folder, file: "003.jpg", index: 5, count: 100, for: next)
        #expect(store.entry(for: folder) == hidden)
        store.flush()
    }

    @Test func currentCoverageAndUnseenUseDifferentFacts() async throws {
        let store = RecentStore(database: nil)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = FileViewHistory(database: try StateDatabase(directory: directory))
        let folder = directory.appendingPathComponent("media", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let photos = (1...100).map { folder.appendingPathComponent(String(format: "%03d.jpg", $0)) }
        let removed = photos[49]
        for photo in photos { try Data().write(to: photo) }
        enter(store, in: folder)
        let first = try #require(store.visitToken(for: folder))
        store.recordMembership(photos, in: folder, for: first, visited: true)
        store.viewed(folder, file: "100.jpg", index: 99, count: 100)
        for file in [photos[0], photos[99]] {
            let candidate = history.presentation(for: file, client: UUID(), retry: {})
            let receipt = try #require(candidate)
            receipt.presented(at: Date(timeIntervalSince1970: 1234))
        }
        history.flush()
        let initialEntry = try #require(store.entry(for: folder))
        let initialState = try #require(store.resumeState(for: initialEntry))
        let initialResult = await ResumeSummary.photos(initialState, history: history, reader: UUID())
        let initial = try #require(initialResult?.summary)
        #expect(initial.current == 100)
        #expect(initial.positionTotal == 100)
        #expect(initial.viewed == 2)
        #expect(initial.coverageTotal == 100)
        #expect(initial.remaining == 98)
        #expect(initial.fraction == 0.02)
        #expect(initial.newPhotos == nil)
        let video = folder.appendingPathComponent("000.mov")
        #expect(await RecentOpen.firstUnseen(initialEntry, ordered: [video] + photos, history: history) == .file(photos[1]))
        #expect(await RecentOpen.firstUnseen(initialEntry, ordered: Array(photos.reversed()), history: history) == .file(photos[98]))
        #expect(await RecentOpen.firstUnseen(initialEntry, ordered: [photos[0], photos[99]], history: history) == .allViewed)

        let newPhoto = folder.appendingPathComponent("101.jpg")
        try Data().write(to: newPhoto)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)],
                                              ofItemAtPath: newPhoto.path)
        let document = folder.appendingPathComponent("report.pdf")
        try Data().write(to: document)
        let listed = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).map {
            URL(fileURLWithPath: $0.lastPathComponent, isDirectory: false, relativeTo: folder)
        }
        let relative = try #require(listed.first { $0.lastPathComponent == photos[0].lastPathComponent })
        #expect(relative.baseURL != nil)
        #expect(relative != photos[0])
        #expect(relative.standardizedFileURL.path == photos[0].standardizedFileURL.path)
        store.recordMembership(listed, in: folder, for: first, visited: false)
        let relisted = try #require(store.resumeState(for: initialEntry))
        let afterRelist = await ResumeSummary.photos(relisted, history: history, reader: UUID())
        #expect(afterRelist?.summary.current == 100)
        #expect(afterRelist?.summary.positionTotal == 100)
        #expect(afterRelist?.summary.coverageTotal == 101)
        #expect(afterRelist?.summary.newPhotos == 1)
        #expect(afterRelist?.summary.remaining == 99)

        try FileManager.default.removeItem(at: removed)
        let remainingPhotos = photos.filter { $0 != removed }
        store.recordMembership(listed.filter { $0.lastPathComponent != removed.lastPathComponent }, in: folder, for: first, visited: false)
        let replaced = try #require(store.resumeState(for: initialEntry))
        let afterReplacement = await ResumeSummary.photos(replaced, history: history, reader: UUID())
        #expect(afterReplacement?.summary.current == 100)
        #expect(afterReplacement?.summary.positionTotal == 100)
        #expect(afterReplacement?.summary.viewed == 2)
        #expect(afterReplacement?.summary.coverageTotal == 100)
        #expect(afterReplacement?.summary.newPhotos == 1)
        #expect(afterReplacement?.summary.remaining == 98)

        enter(store, in: folder)
        enter(store, in: folder) // The intermediate visit ended before an authoritative viewer listing arrived.
        let second = try #require(store.visitToken(for: folder))
        let changedOrder = [video, newPhoto] + Array(remainingPhotos.reversed())
        store.recordMembership(changedOrder, in: folder, for: second, visited: true)
        let changedEntry = try #require(store.entry(for: folder))
        let changedState = try #require(store.resumeState(for: changedEntry))
        let changedResult = await ResumeSummary.photos(changedState, history: history, reader: UUID())
        let changed = try #require(changedResult?.summary)
        #expect(changed.current == 3)
        #expect(changed.positionTotal == 101)
        #expect(changed.viewed == 2)
        #expect(changed.coverageTotal == 100)
        #expect(changed.newPhotos == 1)
        #expect(changed.remaining == 98)
        #expect(!store.isCurrent(initialState))
    }

    @Test func passiveListingCannotInvalidateADirectlyOpenedHiddenPhoto() async throws {
        let store = RecentStore(database: nil)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = FileViewHistory(database: try StateDatabase(directory: directory))
        let hidden = folder.appendingPathComponent(".hidden.jpg")
        let first = folder.appendingPathComponent("001.jpg")
        let second = folder.appendingPathComponent("002.jpg")
        enter(store)
        let token = try #require(store.visitToken(for: folder))
        store.recordMembership([first, hidden], in: folder, for: token, visited: true)
        store.viewed(folder, file: hidden.lastPathComponent, index: 1, count: 2)
        let entry = try #require(store.entry(for: folder))
        let authoredState = try #require(store.resumeState(for: entry))
        let authored = await ResumeSummary.photos(authoredState, history: history, reader: UUID())
        #expect(authored?.summary.coverageTotal == 2)
        store.recordMembership([second, first], in: folder, for: token, visited: false)
        let state = try #require(store.resumeState(for: entry))
        let result = await ResumeSummary.photos(state, history: history, reader: UUID())
        let summary = try #require(result?.summary)
        #expect(summary.current == 2)
        #expect(summary.positionTotal == 2)
        #expect(!summary.isStale)
        #expect(summary.coverageTotal == nil)
        #expect(summary.newPhotos == nil)
    }

    @MainActor @Test func positionAndConfirmedCoverageWakeAnExistingCard() async throws {
        let store = RecentStore(database: nil)
        enter(store)
        let entry = try #require(store.entry(for: folder))
        let initial = try #require(store.resumeState(for: entry))
        let positionChanges = store.resumeChanges()
        store.viewed(folder, file: "cat.jpg", index: 2, count: 4)
        #expect(await receivesEvent(positionChanges))
        let positioned = try #require(store.resumeState(path: entry.path, onCard: initial.cardToken))
        #expect(positioned.entry.index == 2)
        #expect(!store.isCurrent(initial))

        let coverageChanges = store.resumeChanges()
        store.invalidateResumeCoverage(paths: [entry.path])
        #expect(await receivesEvent(coverageChanges))
        let confirmed = try #require(store.resumeState(path: entry.path, onCard: initial.cardToken))
        #expect(confirmed.entry == positioned.entry)
        #expect(!store.isCurrent(positioned))
    }

    @Test func overlappingRecentChecksSharePDFRevision() async {
        let gate = RecentProbeGate()
        let checks = RecentAvailability { _, _ in await gate.probe() }
        let request = RecentAvailability.Request(path: folder.appendingPathComponent("report.pdf").path,
                                                 needsPDFRevision: true)
        let first = Task { await checks.check([request], timeout: .seconds(2)) }
        let second = Task { await checks.check([request], timeout: .seconds(2)) }
        let deadline = ContinuousClock.now + .seconds(1)
        while await checks.pendingWaiters < 2, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(await checks.pendingWaiters == 2)
        let revision = PDFPageCoverage.Revision(storageKey: "report")
        await gate.finish(.available(revision))
        #expect(await first.value[request.path] == .available(revision))
        #expect(await second.value[request.path] == .available(revision))
        #expect(await gate.calls == 1)
    }

    @Test func replacingTheOnlyRecentWaiterRejoinsTheOriginalProbe() async {
        let gate = RecentProbeGate()
        let checks = RecentAvailability { _, _ in await gate.probe() }
        let request = RecentAvailability.Request(path: folder.path, needsPDFRevision: false)
        let first = Task { await checks.check([request], timeout: .seconds(2)) }
        let deadline = ContinuousClock.now + .seconds(1)
        while await gate.calls == 0, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(await gate.calls == 1)
        first.cancel()
        #expect(await first.value[request.path] == .inconclusive)

        let replacement = Task { await checks.check([request], timeout: .seconds(2)) }
        let replacementDeadline = ContinuousClock.now + .seconds(1)
        while await checks.pendingWaiters == 0, ContinuousClock.now < replacementDeadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(await checks.pendingWaiters == 1)
        await gate.finish(.available(nil))
        #expect(await replacement.value[request.path] == .available(nil))
        #expect(await gate.calls == 1)
    }

    @MainActor @Test func activeCardUsesLatestMembershipAndDoesNotSurviveRemove() async throws {
        let store = RecentStore(database: nil)
        enter(store)
        let entry = try #require(store.entry(for: folder))
        let initial = try #require(store.resumeState(for: entry))
        let token = try #require(store.visitToken(for: folder))
        let changes = store.resumeChanges()
        let first = folder.appendingPathComponent("001.jpg")
        let second = folder.appendingPathComponent("002.jpg")
        store.recordMembership([first], in: folder, for: token, visited: true)
        store.recordMembership([first, second], in: folder, for: token, visited: false)
        #expect(await receivesEvent(changes))
        let refreshed = try #require(store.resumeState(path: entry.path, onCard: initial.cardToken))
        #expect(refreshed.files == [first, second])
        #expect(!store.isCurrent(initial))

        enter(store)
        #expect(store.resumeState(path: entry.path, onCard: initial.cardToken) != nil)
        store.hide(entry.path)
        enter(store)
        #expect(store.resumeState(path: entry.path, onCard: initial.cardToken) == nil)
    }

    @Test func removedCardCannotAcceptAnOldListingOrCoverage() throws {
        let store = RecentStore(database: nil, now: { Date(timeIntervalSince1970: 10) })
        enter(store)
        let token = try #require(store.visitToken(for: folder))
        let file = folder.appendingPathComponent("cat.jpg")
        store.recordMembership([file], in: folder, for: token, visited: true)
        let entry = try #require(store.entry(for: folder))
        let state = try #require(store.resumeState(for: entry))
        store.hideAll()
        store.recordMembership([file], in: folder, for: token, visited: true)
        #expect(store.shown(limit: 100).isEmpty)
        #expect(!store.isCurrent(state))
        #expect(store.visitToken(for: folder) == nil)
        enter(store)
        #expect(store.entry(for: folder) == entry)
        #expect(!store.isCurrent(state))
        let reopened = try #require(store.resumeState(for: entry))
        store.recordMembership([], in: folder, for: token, visited: true)
        #expect(store.isCurrent(reopened))
    }

    @Test func coverageCannotPublishAcrossAPositionChangeAndBack() throws {
        let store = RecentStore(database: nil)
        enter(store)
        store.viewed(folder, file: "cat.jpg", index: 0, count: 2)
        let entry = try #require(store.entry(for: folder))
        let state = try #require(store.resumeState(for: entry))
        store.viewed(folder, file: "dog.jpg", index: 1, count: 2)
        store.viewed(folder, file: "cat.jpg", index: 0, count: 2)
        #expect(store.entry(for: folder) == entry)
        #expect(!store.isCurrent(state))
    }

    @Test func staleKeepsSavedPositionAndPDFCoverageIsIndependent() throws {
        let store = RecentStore(database: nil)
        let document = folder.appendingPathComponent("example.pdf")
        store.readPDF(document, page: 53, count: 160, opening: true)
        let entry = try #require(store.entry(for: document))
        let prior = ResumeSummary(entry, stale: true)
        #expect(prior.current == 54)
        #expect(prior.positionTotal == 160)
        #expect(prior.viewed == nil)
        #expect(prior.isStale)
        let coverage = PDFPageCoverage(revision: .init(storageKey: "example"), count: 160, pages: [0, 53, 139])
        let read = ResumeSummary.pdf(entry, coverage: coverage)
        #expect(read.current == 54)
        #expect(read.viewed == 3)
        #expect(read.remaining == 157)
        #expect(read.cardLine?.hasPrefix("Page 54/160") == true)
        store.readPDF(document, page: 53, count: 159, opening: false)
        let changed = try #require(store.entry(for: document))
        #expect(ResumeSummary.pdf(changed, coverage: coverage).viewed == nil)
    }

    private func enter(_ store: RecentStore, in url: URL? = nil) {
        store.entered(url ?? folder, kind: .folder, gallery: nil, title: nil, clearsGallery: true)
    }

    private func receivesEvent(_ changes: AsyncStream<Void>) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                var events = changes.makeAsyncIterator()
                return await events.next() != nil
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(1))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }
}

private actor RecentProbeGate {
    private(set) var calls = 0
    private var result: RecentAvailability.Outcome?
    private var pending: [CheckedContinuation<RecentAvailability.Outcome, Never>] = []

    func probe() async -> RecentAvailability.Outcome {
        calls += 1
        if let result { return result }
        return await withCheckedContinuation { pending.append($0) }
    }

    func finish(_ result: RecentAvailability.Outcome) {
        self.result = result
        for reply in pending { reply.resume(returning: result) }
        pending = []
    }
}
