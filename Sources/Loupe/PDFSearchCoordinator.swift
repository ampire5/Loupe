import Foundation
import PDFKit

struct PDFHit: Sendable, Equatable {
    let page: Int
    let range: NSRange
}

/// Read off the main actor. The search copy must come from the same file the canvas opened.
struct PDFSearchFileRevision: Equatable, Sendable {
    private let device: dev_t
    private let inode: ino_t
    private let size: off_t
    private let seconds: Int
    private let nanoseconds: Int

    init?(_ url: URL) {
        var info = stat()
        guard url.withUnsafeFileSystemRepresentation({ path in
            path.map { stat($0, &info) == 0 } ?? false
        }) else { return nil }
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        seconds = info.st_mtimespec.tv_sec
        nanoseconds = info.st_mtimespec.tv_nsec
    }

    /// The canvas can adopt a replacement after one retry. A search must open the canvas's exact revision.
    static func readStable<Value>(_ url: URL, matching expected: Self? = nil,
                                  read: () throws -> Value) throws -> (value: Value, revision: Self) {
        let attempts = expected == nil ? 2 : 1
        for _ in 0..<attempts {
            try Task.checkCancellation()
            guard let before = Self(url) else { throw CocoaError(.fileReadNoSuchFile) }
            if let expected, before != expected { throw CocoaError(.fileReadCorruptFile) }
            try Task.checkCancellation()
            let value = try read()
            try Task.checkCancellation()
            let after = Self(url)
            try Task.checkCancellation()
            if before == after { return (value, before) }
        }
        throw CocoaError(.fileReadCorruptFile)
    }
}

enum PDFSearchStatus: Sendable, Equatable {
    case noMatches
    case noText
    case unavailable
}

enum PDFSearchResponse: Sendable, Equatable {
    case match(PDFHit)
    case finished(PDFSearchStatus)
}

enum PDFSearchListUpdate: Sendable {
    case rows([PDFRow])
    case paused
    case resumed(reset: Bool)
    case finished(more: Bool)
}

@MainActor final class PDFSearchCoordinator {
    private struct Lookup {
        var page: Int
        var pagesLeft: Int
        var after: NSRange?
        let backwards: Bool
        var hasText = false
        var isFresh = true
    }

    private struct Query {
        let term: String
        let revision: PDFSearchFileRevision?
        let pageCount: Int
    }

    private struct Listing {
        static let limit = 10_000

        enum Phase {
            case running, paused, nextBatch, finished
        }

        var phase: Phase = .finished
        var page = 0
        var offset = 0
        var remaining = Self.limit
    }

    private let afterRead: (@Sendable () async -> Void)?
    private var document: UInt64 = 0
    private var query: UInt64 = 0
    private var lookupRevision: UInt64 = 0
    private var closed = false
    private var worker: PDFSearchDocument?
    private var input: Query?
    private var lookup: Lookup?
    private var listing = Listing()
    private var reportMatch: ((PDFSearchResponse) -> Void)?
    private var reportList: ((PDFSearchListUpdate) -> Void)?

    init(afterRead: (@Sendable () async -> Void)? = nil) {
        self.afterRead = afterRead
    }

    static func accepts(document: UInt64, query: UInt64, currentDocument: UInt64, currentQuery: UInt64) -> Bool {
        document == currentDocument && query == currentQuery
    }

    func replaceDocument() {
        document &+= 1
        cancel()
    }

    func start(source: PDFSource, revision: PDFSearchFileRevision?, pageCount: Int, term: String, from page: Int, backwards: Bool,
               onMatch: @escaping (PDFSearchResponse) -> Void, onList: @escaping (PDFSearchListUpdate) -> Void) {
        cancel()
        guard !closed, pageCount > 0, !term.isEmpty else { return }
        input = Query(term: term, revision: revision, pageCount: pageCount)
        reportMatch = onMatch
        reportList = onList
        listing = Listing(phase: .running)
        next(source: source, from: page, after: nil, backwards: backwards)
    }

    func next(source: PDFSource, from page: Int, after: PDFHit?, backwards: Bool) {
        guard let input else { return }
        prepareWorker(source, input: input)
        lookupRevision &+= 1
        let first = min(max(0, after?.page ?? page), input.pageCount - 1)
        lookup = Lookup(page: first, pagesLeft: input.pageCount + (after == nil ? 0 : 1),
                        after: after?.range, backwards: backwards)
        PDFSearchLane.shared.cancelLookup(for: self)
        if listing.phase == .paused {
            listing.phase = .running
            reportList?(.resumed(reset: false))
        }
        PDFSearchLane.shared.schedule(self)
    }

    func continueList(source: PDFSource) {
        guard let input, listing.phase == .nextBatch || listing.phase == .paused else { return }
        prepareWorker(source, input: input)
        let reset = listing.phase == .nextBatch
        if reset { listing.remaining = Listing.limit }
        listing.phase = .running
        reportList?(.resumed(reset: reset))
        PDFSearchLane.shared.schedule(self)
    }

    /// Discard in-flight work and its document. Keep the published list's cursor for an explicit resume.
    func pause() {
        stopWork()
        if listing.phase == .running {
            listing.phase = .paused
            reportList?(.paused)
        }
    }

    func cancel() {
        stopWork()
        input = nil
        listing = Listing()
        reportMatch = nil
        reportList = nil
    }

    private func stopWork() {
        query &+= 1
        PDFSearchLane.shared.cancel(self)
        worker = nil
        lookup = nil
    }

    private func prepareWorker(_ source: PDFSource, input: Query) {
        guard worker == nil else { return }
        worker = PDFSearchDocument(source: source, revision: input.revision, term: input.term,
                                   pageCount: input.pageCount, afterRead: afterRead)
    }

    func close() {
        closed = true
        replaceDocument()
    }

    fileprivate var hasFreshLookup: Bool { lookup?.isFresh == true }
    fileprivate var hasWork: Bool { lookup != nil || listing.phase == .running }

    fileprivate struct Work: Sendable {
        let document: UInt64
        let query: UInt64
        let lookupRevision: UInt64?
        let worker: PDFSearchDocument
        let slice: PDFSearchSlice
        var isLookup: Bool { lookupRevision != nil }
    }

    fileprivate func work() -> Work? {
        guard let worker else { return nil }
        if let lookup {
            return Work(document: document, query: query, lookupRevision: lookupRevision, worker: worker,
                        slice: .lookup(page: lookup.page, after: lookup.after, backwards: lookup.backwards))
        }
        guard listing.phase == .running else { return nil }
        return Work(document: document, query: query, lookupRevision: nil, worker: worker,
                    slice: .list(page: listing.page, offset: listing.offset, limit: listing.remaining + 1))
    }

    private func accepts(_ work: Work) -> Bool {
        Self.accepts(document: work.document, query: work.query, currentDocument: document, currentQuery: query)
            && (work.lookupRevision == nil || work.lookupRevision == lookupRevision)
    }

    fileprivate func finish(_ work: Work, _ result: PDFSearchSliceResult?) {
        guard accepts(work), let input else { return }
        defer {
            if hasWork { PDFSearchLane.shared.schedule(self) }
            else { worker = nil }
        }
        guard let result else {
            let retryQuery = query &+ 1
            pause()
            if query == retryQuery { reportMatch?(.finished(.unavailable)) }
            return
        }
        switch result {
        case let .lookup(hit, hasText):
            guard var cursor = lookup else { return }
            if let hit {
                lookup = nil
                reportMatch?(.match(hit))
            } else {
                cursor.hasText = cursor.hasText || hasText
                cursor.pagesLeft -= 1
                if cursor.pagesLeft == 0 {
                    lookup = nil
                    let status: PDFSearchStatus = cursor.hasText ? .noMatches : .noText
                    // A complete miss also proves the same query's result list is empty.
                    if listing.phase == .running {
                        listing.phase = .finished
                        reportList?(.finished(more: false))
                    }
                    if accepts(work) { reportMatch?(.finished(status)) }
                } else {
                    cursor.isFresh = false
                    cursor.page = (cursor.page + (cursor.backwards ? -1 : 1) + input.pageCount) % input.pageCount
                    cursor.after = nil
                    lookup = cursor
                }
            }
        case let .list(rows, offset):
            if rows.count > listing.remaining, let next = rows[listing.remaining].range {
                listing.phase = .nextBatch
                listing.offset = next.location
                let visible = Array(rows.prefix(listing.remaining))
                if !visible.isEmpty { reportList?(.rows(visible)) }
                if accepts(work) { reportList?(.finished(more: true)) }
            } else {
                listing.remaining -= rows.count
                if let offset {
                    listing.offset = offset
                } else {
                    listing.page += 1
                    listing.offset = 0
                }
                let finished = listing.page == input.pageCount
                if finished { listing.phase = .finished }
                if !rows.isEmpty { reportList?(.rows(rows)) }
                if finished, accepts(work) { reportList?(.finished(more: false)) }
            }
        }
    }
}

/// One search slice runs at a time across readers. A new lookup gets priority.
/// If another reader is waiting, the following slice serves the oldest request.
@MainActor private final class PDFSearchLane {
    static let shared = PDFSearchLane()

    private var pending: [PDFSearchCoordinator] = []
    private weak var activeOwner: PDFSearchCoordinator?
    private var active: Task<Void, Never>?
    private var headTurnDue = false
    private var activeLookup = false

    func schedule(_ owner: PDFSearchCoordinator) {
        if owner.hasWork, !pending.contains(where: { $0 === owner }) { pending.append(owner) }
        runNext()
    }

    func cancel(_ owner: PDFSearchCoordinator) {
        pending.removeAll { $0 === owner }
        if activeOwner === owner { active?.cancel() }
    }

    func cancelLookup(for owner: PDFSearchCoordinator) {
        if activeOwner === owner, activeLookup { active?.cancel() }
    }

    private func runNext() {
        guard active == nil, !pending.isEmpty else { return }
        let prioritizeFresh = !headTurnDue
        let index = prioritizeFresh ? pending.firstIndex(where: { $0.hasFreshLookup }) ?? 0 : 0
        let owner = pending.remove(at: index)
        headTurnDue = prioritizeFresh && owner.hasFreshLookup && !pending.isEmpty
        guard let work = owner.work() else { return }
        activeOwner = owner
        activeLookup = work.isLookup
        active = Task(priority: work.isLookup ? .userInitiated : .utility) { [weak owner] in
            let result = try? await work.worker.run(work.slice)
            if !Task.isCancelled { owner?.finish(work, result) }
            active = nil
            activeOwner = nil
            runNext()
        }
    }
}

private enum PDFSearchSlice: Sendable {
    case lookup(page: Int, after: NSRange?, backwards: Bool)
    case list(page: Int, offset: Int, limit: Int)

    var page: Int {
        switch self {
        case let .lookup(page, _, _), let .list(page, _, _): page
        }
    }
}

private enum PDFSearchSliceResult: Sendable {
    case lookup(PDFHit?, hasText: Bool)
    case list([PDFRow], offset: Int?)
}

/// Search owns an independent PDFKit document. Reuse its last extracted page between
/// lookup and listing, and leave the document and page objects on this actor.
private actor PDFSearchDocument {
    private var source: PDFSource?
    private let revision: PDFSearchFileRevision?
    private let term: String
    private let pageCount: Int
    private let afterRead: (@Sendable () async -> Void)?
    private var document: PDFDocument?
    private var cachedPage: Int?
    private var cachedText: NSString?

    init(source: PDFSource, revision: PDFSearchFileRevision?, term: String, pageCount: Int,
         afterRead: (@Sendable () async -> Void)?) {
        self.source = source
        self.revision = revision
        self.term = term
        self.pageCount = pageCount
        self.afterRead = afterRead
    }

    // PDFKit may tear down every visited page when it releases a document.
    isolated deinit {}

    func run(_ slice: PDFSearchSlice) async throws -> PDFSearchSliceResult {
        try Task.checkCancellation()
        let result: PDFSearchSliceResult = try autoreleasepool {
            let text = try text(on: slice.page)
            try Task.checkCancellation()
            switch slice {
            case let .lookup(page, after, backwards):
                return lookup(page: page, text: text, after: after, backwards: backwards)
            case let .list(page, offset, limit):
                return list(page: page, text: text, offset: offset, limit: limit)
            }
        }
        await afterRead?()
        return result
    }

    private func text(on page: Int) throws -> NSString? {
        if cachedPage == page { return cachedText }
        if let source {
            guard let revision else { throw CocoaError(.fileReadCorruptFile) }
            let opened = try PDFSearchFileRevision.readStable(source.url, matching: revision) {
                let pdf = try source.open()
                try Task.checkCancellation()
                guard pdf.pageCount == pageCount else { throw CocoaError(.fileReadCorruptFile) }
                return pdf
            }
            document = opened.value
            self.source = nil
        }
        guard let pdfPage = document?.page(at: page) else { throw CocoaError(.fileReadCorruptFile) }
        cachedText = pdfPage.string as NSString?
        cachedPage = page
        return cachedText
    }

    private func lookup(page: Int, text: NSString?, after: NSRange?, backwards: Bool) -> PDFSearchSliceResult {
        guard let text, text.length > 0 else { return .lookup(nil, hasText: false) }
        let options: NSString.CompareOptions = backwards ? [.caseInsensitive, .backwards] : .caseInsensitive
        var span = NSRange(location: 0, length: text.length)
        if let after, NSMaxRange(after) <= text.length {
            let end = NSMaxRange(after)
            span = backwards ? NSRange(location: 0, length: after.location)
                             : NSRange(location: end, length: text.length - end)
        }
        let range = text.range(of: term, options: options, range: span)
        let hit = range.location == NSNotFound || range.length == 0 ? nil : PDFHit(page: page, range: range)
        return .lookup(hit, hasText: true)
    }

    private func list(page: Int, text: NSString?, offset: Int, limit: Int) -> PDFSearchSliceResult {
        guard let text else { return .list([], offset: nil) }
        // Keep a dense page from occupying the lane for an entire result batch.
        let sliceLimit = min(limit, 128)
        var start = offset
        var rows: [PDFRow] = []
        while start < text.length, rows.count < sliceLimit, !Task.isCancelled {
            let range = text.range(of: term, options: .caseInsensitive, range: NSRange(location: start, length: text.length - start))
            guard range.location != NSNotFound, range.length > 0 else { return .list(rows, offset: nil) }
            let left = max(0, range.location - 30)
            let snippet = text.substring(with: NSRange(location: left, length: min(105, text.length - left)))
            rows.append(PDFRow(page: page, label: snippet.replacingOccurrences(of: "\n", with: " "), range: range))
            start = NSMaxRange(range)
        }
        return .list(rows, offset: start < text.length ? start : nil)
    }
}
