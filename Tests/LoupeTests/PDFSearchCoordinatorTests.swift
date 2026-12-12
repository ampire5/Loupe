import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Testing
@testable import Loupe

@Suite(.serialized) @MainActor struct PDFSearchCoordinatorTests {
    @Test func rejectOldQuery() {
        #expect(!PDFSearchCoordinator.accepts(document: 3, query: 1, currentDocument: 3, currentQuery: 2))
        #expect(!PDFSearchCoordinator.accepts(document: 2, query: 1, currentDocument: 3, currentQuery: 1))
        #expect(PDFSearchCoordinator.accepts(document: 3, query: 1, currentDocument: 3, currentQuery: 1))
    }

    @Test func wrapsBothWaysAndFindsBeforeListing() async throws {
        let url = try makePDF([["First needle, then NEEDLE."], ["Another needle."]])
        defer { try? FileManager.default.removeItem(at: url) }
        let coordinator = PDFSearchCoordinator()
        defer { coordinator.close() }
        let updates = Updates()
        start(coordinator, url: url, pageCount: 2, updates: updates)
        let first = try await updates.hit(at: 0)
        #expect(first.page == 0)
        #expect(updates.firstEventWasMatch == true)

        coordinator.next(source: source(url), from: 0, after: first, backwards: false)
        let second = try await updates.hit(at: 1)
        #expect(second.page == 0)
        #expect(second.range.location > first.range.location)

        coordinator.next(source: source(url), from: 0, after: second, backwards: false)
        let third = try await updates.hit(at: 2)
        #expect(third.page == 1)

        coordinator.next(source: source(url), from: 1, after: third, backwards: false)
        let wrappedForward = try await updates.hit(at: 3)
        #expect(wrappedForward == first)

        coordinator.next(source: source(url), from: 0, after: first, backwards: true)
        let wrappedBackward = try await updates.hit(at: 4)
        #expect(wrappedBackward == third)

        try await wait { !updates.batches.isEmpty }
        #expect(updates.rows.map(\.page) == [0, 0, 1])
        #expect(updates.rows.allSatisfy { $0.label.lowercased().contains("needle") })
    }

    @Test func aLongLookupLetsAnotherReaderFindAndListMatches() async throws {
        let long = try makePDF(Array(repeating: ["A neutral sample."], count: 40))
        let short = try makePDF([["A needle."]])
        defer {
            try? FileManager.default.removeItem(at: long)
            try? FileManager.default.removeItem(at: short)
        }
        let scanning = PDFSearchCoordinator()
        let interactive = PDFSearchCoordinator()
        defer {
            scanning.close()
            interactive.close()
        }
        var events: [String] = []
        scanning.start(source: source(long), revision: PDFSearchFileRevision(long), pageCount: 40, term: "needle",
                       from: 0, backwards: false, onMatch: { _ in events.append("long miss") }, onList: { _ in })
        interactive.start(source: source(short), revision: PDFSearchFileRevision(short), pageCount: 1, term: "needle",
                          from: 0, backwards: false, onMatch: { _ in events.append("short match") }, onList: { update in
            if case .rows = update { events.append("short list") }
        })
        try await wait { events.count == 3 }
        #expect(events == ["short match", "short list", "long miss"])
    }

    @Test func repeatedFreshLookupsLeaveATurnForTheOldestReader() async throws {
        let long = try makePDF(Array(repeating: ["A neutral sample."], count: 12))
        let short = try makePDF([[String(repeating: "needle ", count: 12)]])
        defer {
            try? FileManager.default.removeItem(at: long)
            try? FileManager.default.removeItem(at: short)
        }
        let trace = SliceTrace()
        let scanning = PDFSearchCoordinator(afterRead: { await trace.append("ordinary") })
        let interactive = PDFSearchCoordinator(afterRead: { await trace.append("fresh") })
        defer {
            scanning.close()
            interactive.close()
        }
        let scanningUpdates = Updates()
        start(scanning, url: long, pageCount: 12, updates: scanningUpdates)
        let shortSource = source(short)
        var hits = 0
        interactive.start(source: shortSource, revision: PDFSearchFileRevision(short), pageCount: 1, term: "needle",
                          from: 0, backwards: false, onMatch: { response in
            guard case let .match(hit) = response else { return }
            hits += 1
            if hits < 6 { interactive.next(source: shortSource, from: 0, after: hit, backwards: false) }
        }, onList: { _ in })
        try await wait { trace.slices.count >= 6 }
        #expect(Array(trace.slices.prefix(6)) == ["ordinary", "fresh", "ordinary", "fresh", "ordinary", "fresh"])
        try await wait { hits == 6 && !scanningUpdates.matches.isEmpty }
        #expect(scanningUpdates.matches == [.finished(.noMatches)])
    }

    @Test(arguments: [9_999, 10_000, 10_001])
    func capsResultsAndContinuesAtFirstOmittedRange(count: Int) async throws {
        let counts = Array(repeating: 1_000, count: 9) + [count - 9_000]
        let pages = counts.map { number in
            stride(from: 0, to: number, by: 25).map { start in
                String(repeating: "needle ", count: min(25, number - start))
            }
        }
        let url = try makePDF(pages)
        defer { try? FileManager.default.removeItem(at: url) }
        let coordinator = PDFSearchCoordinator()
        defer { coordinator.close() }
        let updates = Updates()
        start(coordinator, url: url, pageCount: pages.count, updates: updates)
        try await wait { !updates.batches.isEmpty }
        #expect(updates.rows.count == min(count, 10_000))
        #expect(updates.batches == [count > 10_000])

        guard count > 10_000 else { return }
        let last = try #require(updates.rows.last?.range)
        coordinator.pause()
        #expect(updates.rows.count == 10_000 && updates.batches == [true])
        coordinator.next(source: source(url), from: 0, after: nil, backwards: false)
        _ = try await updates.hit(at: 1)
        coordinator.pause()
        #expect(updates.rows.count == 10_000 && updates.batches == [true])
        coordinator.continueList(source: source(url))
        try await wait { updates.batches.count == 2 }
        #expect(updates.batches == [true, false])
        let only = try #require(updates.rows.first)
        #expect(updates.rows.count == 1)
        #expect(only.page == 9)
        #expect((only.range?.location ?? 0) > last.location)
    }

    @Test func distinguishesBlankMissingAndUnavailableDocuments() async throws {
        let blank = try makePDF([[]])
        let text = try makePDF([["A neutral sample."]])
        defer {
            try? FileManager.default.removeItem(at: blank)
            try? FileManager.default.removeItem(at: text)
        }
        let coordinator = PDFSearchCoordinator()
        defer { coordinator.close() }
        for (url, status) in [(blank, PDFSearchStatus.noText), (text, .noMatches)] {
            let updates = Updates()
            start(coordinator, url: url, pageCount: 1, updates: updates)
            try await wait { !updates.matches.isEmpty && !updates.batches.isEmpty }
            #expect(updates.matches == [.finished(status)])
            #expect(updates.rows.isEmpty)
            #expect(updates.batches == [false])
        }

        let revision = try #require(PDFSearchFileRevision(text))
        try FileManager.default.removeItem(at: text)
        let updates = Updates()
        coordinator.start(source: source(text), revision: revision, pageCount: 1, term: "needle", from: 0,
                          backwards: false, onMatch: updates.match, onList: updates.list)
        try await wait { !updates.matches.isEmpty && updates.pauses == 1 }
        #expect(updates.matches == [.finished(.unavailable)])
        #expect(updates.batches.isEmpty)
    }

    @Test func verifiedOpenHandlesReplacementDuringTheNativeOperation() throws {
        let fixture = try replacementFixture()
        defer { try? FileManager.default.removeItem(at: fixture.url) }
        let original = try Data(contentsOf: fixture.url)
        #expect(original.count == fixture.replacement.count)
        let first = try #require(PDFSearchFileRevision(fixture.url))
        var canvasAttempts = 0

        // Swap A for same-sized B after the initial stat and before opening the native document.
        let canvas = try PDFSearchFileRevision.readStable(fixture.url) {
            canvasAttempts += 1
            if canvasAttempts == 1 { try fixture.replacement.write(to: fixture.url, options: .atomic) }
            return try firstPageText(fixture.url)
        }
        #expect(canvasAttempts == 2)
        #expect(canvas.value.contains("Replacement"))
        #expect(canvas.revision == PDFSearchFileRevision(fixture.url))
        #expect(canvas.revision != first)

        var searchAttempts = 0
        #expect(throws: CocoaError(.fileReadCorruptFile)) {
            _ = try PDFSearchFileRevision.readStable(fixture.url, matching: canvas.revision) {
                searchAttempts += 1
                try original.write(to: fixture.url, options: .atomic)
                return try firstPageText(fixture.url)
            }
        }
        #expect(searchAttempts == 1)

        var changingAttempts = 0
        #expect(throws: CocoaError(.fileReadCorruptFile)) {
            _ = try PDFSearchFileRevision.readStable(fixture.url) {
                changingAttempts += 1
                let other = changingAttempts == 1 ? fixture.replacement : original
                try other.write(to: fixture.url, options: .atomic)
                return try firstPageText(fixture.url)
            }
        }
        #expect(changingAttempts == 2)
    }

    @Test func refusesToSearchWithoutTheCanvasRevision() async throws {
        let url = try makePDF([["A needle."]])
        defer { try? FileManager.default.removeItem(at: url) }
        let coordinator = PDFSearchCoordinator()
        defer { coordinator.close() }
        let updates = Updates()
        coordinator.start(source: source(url), revision: nil, pageCount: 1, term: "needle", from: 0, backwards: false,
                          onMatch: updates.match, onList: updates.list)
        try await wait { !updates.matches.isEmpty }
        #expect(updates.matches == [.finished(.unavailable)])
        #expect(updates.rows.isEmpty)
    }

    @Test(arguments: [false, true])
    func nextReopensTheVerifiedFileAfterWorkGoesIdle(afterStandaloneLookup: Bool) async throws {
        let fixture = try replacementFixture()
        defer { try? FileManager.default.removeItem(at: fixture.url) }
        let coordinator = PDFSearchCoordinator()
        defer { coordinator.close() }
        let updates = Updates()
        start(coordinator, url: fixture.url, pageCount: 1, updates: updates)
        let first = try await updates.hit(at: 0)
        try await wait { updates.batches == [false] }
        let prefix = updates.rows.compactMap(\.range)
        var last = first

        if afterStandaloneLookup {
            coordinator.next(source: source(fixture.url), from: 0, after: last, backwards: false)
            last = try await updates.hit(at: 1)
            #expect(last.range.location > first.range.location)
        }

        let nextIndex = updates.matches.count
        try fixture.replacement.write(to: fixture.url, options: .atomic)
        coordinator.next(source: source(fixture.url), from: 0, after: last, backwards: false)
        try await wait { updates.matches.indices.contains(nextIndex) }
        #expect(updates.matches[nextIndex] == .finished(.unavailable))
        #expect(updates.rows.compactMap(\.range) == prefix)
    }

    @Test func rejectsSamePageCountReplacementAtSamePath() async throws {
        let url = try makePDF([["Original paper."]])
        let replacement = try makePDF([["Replaced with a needle."]])
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: replacement)
        }
        let revision = try #require(PDFSearchFileRevision(url))
        try FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: replacement, to: url)
        let coordinator = PDFSearchCoordinator()
        defer { coordinator.close() }
        let updates = Updates()
        coordinator.start(source: source(url), revision: revision, pageCount: 1, term: "needle", from: 0,
                          backwards: false, onMatch: updates.match, onList: updates.list)
        try await wait { !updates.matches.isEmpty }
        #expect(updates.matches == [.finished(.unavailable)])
    }

    @Test func newQuerySuppressesQueuedCallbacks() async throws {
        let url = try makePDF([["Previous and current needle."]])
        defer { try? FileManager.default.removeItem(at: url) }
        let coordinator = PDFSearchCoordinator()
        defer { coordinator.close() }
        let old = Updates()
        let current = Updates()
        start(coordinator, url: url, pageCount: 1, term: "previous", updates: old)
        start(coordinator, url: url, pageCount: 1, term: "current", updates: current)
        try await wait { !current.batches.isEmpty }
        #expect(old.matches.isEmpty && old.rows.isEmpty && old.batches.isEmpty)
        #expect(current.matches.count == 1)
        #expect(current.rows.count == 1)
    }

    @Test func closeDiscardsARealSliceThatReturnsAfterCancellation() async throws {
        let url = try makePDF([["A needle."]])
        defer { try? FileManager.default.removeItem(at: url) }
        let gate = SliceGate()
        let first = PDFSearchCoordinator(afterRead: { await gate.hold() })
        let second = PDFSearchCoordinator()
        defer {
            first.close()
            second.close()
            gate.release()
        }
        let late = Updates()
        start(first, url: url, pageCount: 1, updates: late)
        try await wait { gate.holding }
        first.close()

        let remaining = Updates()
        start(second, url: url, pageCount: 1, updates: remaining)
        gate.release()
        try await wait { gate.released && !remaining.batches.isEmpty }
        #expect(late.matches.isEmpty && late.rows.isEmpty && late.batches.isEmpty && late.pauses == 0)
        #expect(remaining.rows.count == 1)
        _ = try await remaining.hit(at: 0)
    }

    @Test func resumingAnInterruptedListKeepsItsPublishedPrefix() async throws {
        let url = try makePDF([["First needle."], ["Second needle."]])
        defer { try? FileManager.default.removeItem(at: url) }
        let coordinator = PDFSearchCoordinator()
        defer { coordinator.close() }
        let updates = Updates()
        coordinator.start(source: source(url), revision: PDFSearchFileRevision(url), pageCount: 2,
                          term: "needle", from: 0, backwards: false, onMatch: updates.match, onList: { event in
            updates.list(event)
            if case .rows = event, updates.rows.count == 1 { coordinator.pause() }
        })
        try await wait { updates.pauses == 1 }
        #expect(updates.rows.map(\.page) == [0])

        let other = PDFSearchCoordinator()
        defer { other.close() }
        let remaining = Updates()
        start(other, url: url, pageCount: 2, updates: remaining)
        try await wait { !remaining.batches.isEmpty }
        #expect(updates.rows.map(\.page) == [0])

        coordinator.continueList(source: source(url))
        try await wait { !updates.batches.isEmpty }
        #expect(updates.rows.map(\.page) == [0, 1])
        #expect(updates.resets == [false])
    }

    @Test func findsRestrictedTextWithoutAllowingCopy() async throws {
        let url = try makePDF([["A needle in a restricted document."]], restrictCopy: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let coordinator = PDFSearchCoordinator()
        defer { coordinator.close() }
        let updates = Updates()
        start(coordinator, url: url, pageCount: 1, updates: updates)
        _ = try await updates.hit(at: 0)
        await #expect(throws: CocoaError(.fileReadNoPermission)) {
            _ = try await PDFTools.shared.image(source(url), page: 0,
                                                region: CGRect(x: 0, y: 0, width: 100, height: 100))
        }
    }

    private func start(_ coordinator: PDFSearchCoordinator, url: URL, pageCount: Int, term: String = "needle",
                       updates: Updates) {
        coordinator.start(source: source(url), revision: PDFSearchFileRevision(url), pageCount: pageCount,
                          term: term, from: 0, backwards: false, onMatch: updates.match, onList: updates.list)
    }
}

@MainActor private final class Updates {
    var matches: [PDFSearchResponse] = []
    var rows: [PDFRow] = []
    var batches: [Bool] = []
    var pauses = 0
    var resets: [Bool] = []
    var firstEventWasMatch: Bool?

    func match(_ response: PDFSearchResponse) {
        if firstEventWasMatch == nil { firstEventWasMatch = true }
        matches.append(response)
    }

    func list(_ update: PDFSearchListUpdate) {
        if firstEventWasMatch == nil { firstEventWasMatch = false }
        switch update {
        case let .rows(found): rows.append(contentsOf: found)
        case .paused: pauses += 1
        case let .resumed(reset):
            resets.append(reset)
            if reset { rows.removeAll() }
        case let .finished(more): batches.append(more)
        }
    }

    func hit(at index: Int) async throws -> PDFHit {
        try await wait { matches.indices.contains(index) }
        guard case let .match(hit) = matches[index] else {
            Issue.record("Expected a PDF match but received \(matches[index]).")
            throw CocoaError(.fileReadUnknown)
        }
        return hit
    }
}

@MainActor private final class SliceTrace {
    private(set) var slices: [String] = []

    func append(_ name: String) { slices.append(name) }
}

@MainActor private final class SliceGate {
    private var resume: CheckedContinuation<Void, Never>?
    private var opened = false
    private(set) var released = false
    var holding: Bool { resume != nil }

    func hold() async {
        guard !opened else { return }
        await withCheckedContinuation { resume = $0 }
        released = true
    }

    func release() {
        opened = true
        resume?.resume()
        resume = nil
    }
}

@MainActor private func wait(until done: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(15)
    while !done(), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(done())
}

private func source(_ url: URL) -> PDFSource {
    PDFSource(url: url, password: "", rotations: [:])
}

private func replacementFixture() throws -> (url: URL, replacement: Data) {
    let a = try makePDF([["Original needle, another needle."]])
    let b = try makePDF([["Replacement needle, another needle."]])
    defer { try? FileManager.default.removeItem(at: b) }
    var original = try Data(contentsOf: a)
    var replacement = try Data(contentsOf: b)
    let size = max(original.count, replacement.count)
    original.append(contentsOf: repeatElement(UInt8(ascii: " "), count: size - original.count))
    replacement.append(contentsOf: repeatElement(UInt8(ascii: " "), count: size - replacement.count))
    try original.write(to: a, options: .atomic)
    return (a, replacement)
}

private func firstPageText(_ url: URL) throws -> String {
    try #require(PDFDocument(url: url)?.page(at: 0)?.string)
}

private func makePDF(_ pages: [[String]], restrictCopy: Bool = false) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).pdf")
    var box = CGRect(x: 0, y: 0, width: 1_000, height: 800)
    let options = restrictCopy ? [
        kCGPDFContextOwnerPassword: "fixture-owner",
        kCGPDFContextAllowsCopying: false
    ] as CFDictionary : nil
    let context = try #require(CGContext(url as CFURL, mediaBox: &box, options))
    let font = CTFontCreateWithName("Helvetica" as CFString, 11, nil)
    let key = NSAttributedString.Key(rawValue: kCTFontAttributeName as String)
    for lines in pages {
        context.beginPDFPage(nil)
        if lines.isEmpty { context.fill(box.insetBy(dx: 20, dy: 20)) }
        for (index, line) in lines.enumerated() {
            context.textPosition = CGPoint(x: 20, y: 770 - index * 16)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: [key: font])), context)
        }
        context.endPDFPage()
    }
    context.closePDF()
    return url
}
