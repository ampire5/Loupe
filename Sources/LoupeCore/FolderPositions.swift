import Foundation

/// The photo last viewed in each folder, so jumping back to a folder lands where the user left it, and how it was
/// being looked at then (`SavedView`, set when the viewer leaves it), so it reopens at that zoom and spot.
/// Keyed by standardized folder path, least recently recorded dropped beyond `capacity`, kept in `Loupe.db`
/// (`folder_positions`) across launches. Recording is cheap and synchronous; the database is written on a
/// background queue, one transaction per batch, at most once per `debounce` and by `flush()` (the app calls it
/// on quit).
public final class FolderPositions: @unchecked Sendable {
    public static let defaultCapacity = 1000

    private struct Entry { var file: String; var view: SavedView?; var tick: Int; var visit: FolderVisit? = nil }
    fileprivate typealias PDFCoverageEntry = (coverage: PDFPageCoverage, tick: Int)
    fileprivate struct PDFCoverageOwner: Equatable, Sendable {
        let path: String
        let revision: PDFPageCoverage.Revision
        let count: Int
    }

    package struct PDFCoverageMove: Sendable {
        fileprivate let source: String
        fileprivate let expected: [String: PDFMoveIdentity]
        fileprivate let sources: [String: PDFMoveSource]
        fileprivate let sourceCoverage: [String: PDFCoverageEntry]
        fileprivate let rows: [String: PDFMoveRow]
        fileprivate let owners: [PDFPageCoverage.Owner: PDFCoverageOwner]
    }

    fileprivate struct PDFMoveIdentity: Equatable, Sendable {
        let revision: PDFPageCoverage.Revision
        let count: Int
    }

    fileprivate struct PDFMoveSource: Sendable {
        let revision: PDFPageCoverage.Revision
        let sample: Data
    }

    fileprivate struct PDFMoveRow: Equatable, Sendable {
        let identity: PDFMoveIdentity
        let tick: Int
    }

    public let fileViews: FileViewHistory
    package let pdfBookmarks: PDFBookmarkStore
    private let database: StateDatabase?
    private let capacity: Int
    private let debounce: Duration
    private let queue = DispatchQueue(label: "loupe.folder-positions", qos: .utility)
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var pdfs: [String: (view: String, tick: Int)] = [:]
    private var dirtyPDFs: Set<String> = []
    private var pdfCoverage: [String: PDFCoverageEntry] = [:]
    private var dirtyPDFCoverage: Set<String> = []
    private var rewritePDFCoverage = false
    private var pdfCoverageOwners: [PDFPageCoverage.Owner: PDFCoverageOwner] = [:]
    private var tick = 0
    /// Folders changed since the last write (their entry, or none when dropped, is what gets written).
    private var dirty: Set<String> = []
    private var writeScheduled = false
    /// How many times the database was written (for tests: debouncing coalesces).
    private var writeCount = 0
    private let failureLog = WriteFailureLog()

    /// Loads the newest `capacity` positions from `database` (none when it is unreadable); nil keeps everything
    /// in memory.
    public init(database: StateDatabase?, capacity: Int = defaultCapacity, debounce: Duration = .seconds(2)) {
        self.database = database
        self.fileViews = FileViewHistory(database: database)
        self.pdfBookmarks = PDFBookmarkStore(database: database)
        self.capacity = max(1, capacity)
        self.debounce = debounce
        try? database?.perform { db in
            try db.query("SELECT path, view, touched FROM pdf_views ORDER BY touched DESC LIMIT ?",
                         [.int(Int64(self.capacity))]) { r in
                pdfs[r.text(0)] = (r.text(1), Int(r.int(2)))
                tick = max(tick, Int(r.int(2)))
            }
            try db.query("SELECT path, revision, count, pages, touched FROM pdf_page_coverage ORDER BY touched DESC LIMIT ?",
                         [.int(Int64(self.capacity))]) { r in
                let revision = PDFPageCoverage.Revision(storageKey: r.text(1))
                if let coverage = PDFPageCoverage(revision: revision, count: Int(r.int(2)), encodedPages: r.blob(3)) {
                    pdfCoverage[r.text(0)] = (coverage, Int(r.int(4)))
                    tick = max(tick, Int(r.int(4)))
                }
            }
            try db.query("SELECT path, file, view, touched, idx, count, visited FROM folder_positions ORDER BY touched DESC LIMIT ?",
                         [.int(Int64(self.capacity))]) { r in
                let view = r.isNull(2) ? nil : SavedView(text: r.text(2))
                let visit = r.isNull(4) || r.isNull(5) || r.isNull(6) ? nil
                    : FolderVisit(index: Int(r.int(4)), count: Int(r.int(5)),
                                  visited: Date(timeIntervalSinceReferenceDate: r.double(6)))
                entries[r.text(0)] = Entry(file: r.text(1), view: view, tick: Int(r.int(3)), visit: visit)
                tick = max(tick, Int(r.int(3)))
            }
        }
    }

    var writes: Int { lock.withLock { writeCount } }
    var pendingPDFCoverageWrites: Int { lock.withLock { rewritePDFCoverage ? pdfCoverage.count : dirtyPDFCoverage.count } }

    public var count: Int { lock.withLock { entries.count } }

    /// `file` (a file name) is now the current photo of `folder`. The view saved for it stays if it was the
    /// folder's photo already; another file starts with none, or with the folder's view when `keepingView`
    /// (`folder-view-memory=folder`: the view survives photos that never get shown; `record(…view:)` overwrites it
    /// with the real one).
    public func record(folder: URL, file: String, keepingView: Bool = false) {
        record(folder: folder, file: file, view: keepingView ? view(in: folder) : view(in: folder, file: file))
    }

    /// PDF reading positions share the write batch but have their own eviction budget.
    public func pdfView(for url: URL) -> String? {
        lock.withLock { pdfs[url.standardizedFileURL.path]?.view }
    }

    public func recordPDF(_ view: String, for url: URL) {
        let path = url.standardizedFileURL.path
        let schedule = lock.withLock { () -> Bool in
            tick += 1
            pdfs[path] = (view, tick)
            dirtyPDFs.insert(path)
            if pdfs.count > capacity, let oldest = pdfs.min(by: { $0.value.tick < $1.value.tick }) {
                pdfs[oldest.key] = nil
                dirtyPDFs.insert(oldest.key)
            }
            return requestWrite()
        }
        scheduleWrite(if: schedule)
    }

    /// The caller supplies the revision of the actual file to keep statistics scoped across replacements.
    package func pdfPageCoverage(for url: URL, revision: PDFPageCoverage.Revision) -> PDFPageCoverage? {
        lock.withLock {
            let coverage = pdfCoverage[url.standardizedFileURL.path]?.coverage
            return coverage?.revision == revision ? coverage : nil
        }
    }

    package func pdfPageCoverage(for owner: PDFPageCoverage.Owner) -> PDFPageCoverage? {
        lock.withLock {
            guard let owner = pdfCoverageOwners[owner], let coverage = pdfCoverage[owner.path]?.coverage,
                  coverage.revision == owner.revision, coverage.count == owner.count else { return nil }
            return coverage
        }
    }

    /// Register the actual opened document. A later revision retires the earlier panes' right to write.
    package func beginPDFPageCoverage(for url: URL, revision: PDFPageCoverage.Revision,
                                      count: Int) -> (owner: PDFPageCoverage.Owner, saved: PDFPageCoverage?) {
        let path = url.standardizedFileURL.path
        let owner = PDFPageCoverage.Owner()
        let (saved, schedule, changedRevision) = lock.withLock { () -> (PDFPageCoverage?, Bool, Bool) in
            var superseded = false
            for (key, entry) in pdfCoverageOwners where entry.path == path
                && (entry.revision != revision || entry.count != count) {
                pdfCoverageOwners[key] = nil
                superseded = true
            }
            pdfCoverageOwners[owner] = PDFCoverageOwner(path: path, revision: revision, count: count)
            guard let saved = pdfCoverage[path]?.coverage else { return (nil, false, superseded) }
            if saved.revision == revision && saved.count == count { return (saved, false, superseded) }
            pdfCoverage[path] = nil
            markPDFCoverageDirty(path)
            return (nil, requestWrite(), true)
        }
        scheduleWrite(if: schedule)
        if changedRevision { publishPDFCoverageChange(path: path, revision: revision) }
        return (owner, saved)
    }

    package func endPDFPageCoverage(_ owner: PDFPageCoverage.Owner) {
        lock.withLock { pdfCoverageOwners[owner] = nil }
    }

    @discardableResult
    package func recordPDFPages(_ visible: IndexSet, for owner: PDFPageCoverage.Owner) -> PDFPageCoverage? {
        let (coverage, schedule, changedPath, evicted) = lock.withLock {
            () -> (PDFPageCoverage?, Bool, String?, (path: String, revision: PDFPageCoverage.Revision)?) in
            guard let owner = pdfCoverageOwners[owner], !visible.isEmpty else { return (nil, false, nil, nil) }
            let path = owner.path
            let saved = pdfCoverage[path]?.coverage
            let matching = saved?.revision == owner.revision && saved?.count == owner.count ? saved : nil
            let previous = matching?.pages ?? IndexSet()
            let pages = PDFPageCoverage.merging(previous, visible: visible, count: owner.count)
            guard pages != previous else { return (matching, false, nil, nil) }
            let coverage = PDFPageCoverage(revision: owner.revision, count: owner.count, pages: pages)
            tick += 1
            pdfCoverage[path] = (coverage, tick)
            markPDFCoverageDirty(path)
            if pdfCoverage.count > capacity, let oldest = pdfCoverage.min(by: { $0.value.tick < $1.value.tick }) {
                pdfCoverage[oldest.key] = nil
                markPDFCoverageDirty(oldest.key)
                return (coverage, requestWrite(), path, (oldest.key, oldest.value.coverage.revision))
            }
            return (coverage, requestWrite(), path, nil)
        }
        scheduleWrite(if: schedule)
        if let changedPath, let coverage { publishPDFCoverageChange(path: changedPath, revision: coverage.revision) }
        if let evicted { publishPDFCoverageChange(path: evicted.path, revision: evicted.revision) }
        return coverage
    }

    private func publishPDFCoverageChange(path: String, revision: PDFPageCoverage.Revision) {
        NotificationCenter.default.post(name: Self.pdfPageCoverageDidChange, object: self,
                                        userInfo: ["path": path, "revision": revision])
    }

    /// `file` is the current photo of `folder`, looked at as `view` (nil: no saved view).
    public func record(folder: URL, file: String, view: SavedView?) {
        let key = folder.standardizedFileURL.path
        let schedule = lock.withLock { () -> Bool in
            // Already the latest.
            if let e = entries[key], e.file == file, e.view == view, e.tick == tick { return false }
            tick += 1
            entries[key] = Entry(file: file, view: view, tick: tick, visit: entries[key]?.visit)
            dirty.insert(key)
            if entries.count > capacity, let oldest = entries.min(by: { $0.value.tick < $1.value.tick }) {
                entries[oldest.key] = nil
                dirty.insert(oldest.key)
            }
            return requestWrite()
        }
        scheduleWrite(if: schedule)
    }

    /// The folder was on screen at photo `index` of `count` at `date`. Kept with the folder's position (one row, one
    /// debounced write with it), so calling it on every photo change costs memory only; a folder with no position
    /// yet (`record` not called) remembers nothing.
    public func recordVisit(folder: URL, index: Int, count: Int, at date: Date = Date()) {
        let key = folder.standardizedFileURL.path
        let schedule = lock.withLock { () -> Bool in
            guard entries[key] != nil else { return false }
            entries[key]?.visit = FolderVisit(index: index, count: count, visited: date)
            dirty.insert(key)
            return requestWrite()
        }
        scheduleWrite(if: schedule)
    }

    /// The last visit to `folder`; nil when none was recorded.
    public func visit(in folder: URL) -> FolderVisit? {
        lock.withLock { entries[folder.standardizedFileURL.path]?.visit }
    }

    /// The file name remembered for `folder`.
    public func fileName(in folder: URL) -> String? {
        lock.withLock { entries[folder.standardizedFileURL.path]?.file }
    }

    /// The view saved for `file` in `folder`; nil when the folder remembers another file or no view.
    public func view(in folder: URL, file: String) -> SavedView? {
        lock.withLock { entries[folder.standardizedFileURL.path].flatMap { $0.file == file ? $0.view : nil } }
    }

    /// The view saved in `folder`, whichever file it was saved with (`folder-view-memory=folder`); nil without one.
    public func view(in folder: URL) -> SavedView? {
        lock.withLock { entries[folder.standardizedFileURL.path]?.view }
    }

    /// The remembered file of `folder` if it is among `files` (so a deleted one gives nil).
    public func recall(in folder: URL, among files: [URL]) -> URL? {
        guard let name = fileName(in: folder) else { return nil }
        return files.first { $0.lastPathComponent == name }
    }

    /// Writes pending changes now and waits for the write; for quitting.
    public func flush() {
        queue.sync { write() }
        fileViews.flush()
        pdfBookmarks.flush()
    }

    /// Called under the store lock. After enough evictions or failed writes, a snapshot of the
    /// bounded store costs less than retaining every obsolete path until the database recovers.
    private func markPDFCoverageDirty(_ path: String) {
        guard database != nil, !rewritePDFCoverage else { return }
        dirtyPDFCoverage.insert(path)
        if dirtyPDFCoverage.count > capacity { replacePDFCoverageOnNextWrite() }
    }

    private func replacePDFCoverageOnNextWrite() {
        dirtyPDFCoverage.removeAll()
        rewritePDFCoverage = true
    }

    /// Called under the store lock after marking an entry dirty.
    private func requestWrite() -> Bool {
        guard database != nil, !writeScheduled else { return false }
        writeScheduled = true
        return true
    }

    private func scheduleWrite(if needed: Bool) {
        guard needed else { return }
        queue.asyncAfter(deadline: .now() + debounce.seconds) { [self] in
            lock.withLock { writeScheduled = false }
            write()
        }
    }

    /// One transaction for everything changed since the last write: each changed folder's row is replaced or
    /// deleted, then the least recently touched beyond `capacity` go too. A failure keeps the changes pending
    /// for the next change or flush.
    private func write() {
        guard let database else { return }
        let (batch, documents, coverageBatch, rewrite) = lock.withLock {
            defer {
                dirty.removeAll()
                dirtyPDFs.removeAll()
                dirtyPDFCoverage.removeAll()
                rewritePDFCoverage = false
            }
            let coverage = rewritePDFCoverage
                ? pdfCoverage.map { ($0.key, Optional($0.value)) }
                : dirtyPDFCoverage.map { ($0, pdfCoverage[$0]) }
            return (dirty.map { ($0, entries[$0]) }, dirtyPDFs.map { ($0, pdfs[$0]) },
                    coverage, rewritePDFCoverage)
        }
        guard !batch.isEmpty || !documents.isEmpty || !coverageBatch.isEmpty || rewrite else { return }
        do {
            try database.perform { db in
                try db.transaction {
                    for (path, entry) in documents {
                        if let entry {
                            try db.run("INSERT OR REPLACE INTO pdf_views(path, view, touched) VALUES(?, ?, ?)",
                                       [.text(path), .text(entry.view), .int(Int64(entry.tick))])
                        } else {
                            try db.run("DELETE FROM pdf_views WHERE path = ?", [.text(path)])
                        }
                    }
                    if rewrite { try db.run("DELETE FROM pdf_page_coverage", []) }
                    for (path, entry) in coverageBatch {
                        if let entry {
                            try db.run("""
                                INSERT OR REPLACE INTO pdf_page_coverage(path, revision, count, pages, touched)
                                VALUES (?, ?, ?, ?, ?)
                                """, [.text(path), .text(entry.coverage.revision.storageKey), .int(Int64(entry.coverage.count)),
                                      .blob(try entry.coverage.encodePages()), .int(Int64(entry.tick))])
                        } else {
                            try db.run("DELETE FROM pdf_page_coverage WHERE path = ?", [.text(path)])
                        }
                    }
                    if !rewrite && !coverageBatch.isEmpty {
                        try db.run("""
                            DELETE FROM pdf_page_coverage WHERE path IN
                            (SELECT path FROM pdf_page_coverage ORDER BY touched DESC LIMIT -1 OFFSET ?)
                            """, [.int(Int64(capacity))])
                    }
                    for (path, entry) in batch {
                        if let entry {
                            try db.run("""
                                INSERT INTO folder_positions(path, file, view, touched, idx, count, visited)
                                VALUES(?, ?, ?, ?, ?, ?, ?)
                                ON CONFLICT(path) DO UPDATE SET
                                    file = excluded.file, view = excluded.view, touched = excluded.touched,
                                    idx = excluded.idx, count = excluded.count, visited = excluded.visited
                                """, [.text(path), .text(entry.file), entry.view.map { .text($0.text) } ?? .null,
                                      .int(Int64(entry.tick)),
                                      entry.visit.map { .int(Int64($0.index)) } ?? .null,
                                      entry.visit.map { .int(Int64($0.count)) } ?? .null,
                                      entry.visit.map { .double($0.visited.timeIntervalSinceReferenceDate) } ?? .null])
                        } else {
                            try db.run("DELETE FROM folder_positions WHERE path = ?", [.text(path)])
                        }
                    }
                    try db.run("""
                        DELETE FROM folder_positions WHERE path IN
                        (SELECT path FROM folder_positions ORDER BY touched DESC LIMIT -1 OFFSET ?)
                        """, [.int(Int64(capacity))])
                }
            }
            lock.withLock { writeCount += 1 }
            failureLog.succeeded()
        } catch {
            failureLog.failed(error)
            lock.withLock {
                dirty.formUnion(batch.map { $0.0 })
                dirtyPDFs.formUnion(documents.map { $0.0 })
                if rewrite { replacePDFCoverageOnNextWrite() }
                else { for (path, _) in coverageBatch { markPDFCoverageDirty(path) } }
            }
        }
    }
}

extension FolderPositions: PathMoving {
    /// A rename in the file browser: the folders at or under `from` move, and a folder's photo that was renamed keeps
    /// its place under the new name.
    public func movePaths(from: URL, to: URL) {
        movePaths(from: from, to: to, snapshot: nil, destinations: [:])
    }

    /// Call on the filesystem worker before a trusted move. Check only paths already known to the bounded
    /// coverage store or its live panes. Take the snapshot under the lock, then perform stat calls outside it.
    package func preparePDFCoverageMove(from: URL) -> PDFCoverageMove {
        let move = PathMove(from: from, to: from)
        let (expected, sourceCoverage, rows, owners) = lock.withLock {
            let rows = pdfCoverage.mapValues {
                PDFMoveRow(identity: PDFMoveIdentity(revision: $0.coverage.revision, count: $0.coverage.count), tick: $0.tick)
            }
            let sourceCoverage = pdfCoverage.filter { move.moved($0.key) != nil }
            var expected: [String: PDFMoveIdentity] = [:]
            for path in sourceCoverage.keys { expected[path] = rows[path]?.identity }
            for owner in pdfCoverageOwners.values where move.moved(owner.path) != nil {
                expected[owner.path] = PDFMoveIdentity(revision: owner.revision, count: owner.count)
            }
            return (expected, sourceCoverage, rows, pdfCoverageOwners)
        }
        var sources: [String: PDFMoveSource] = [:]
        for (path, identity) in expected {
            let url = URL(fileURLWithPath: path)
            guard let revision = PDFPageCoverage.Revision(url), revision == identity.revision,
                  let sample = revision.moveContentSample(at: url) else { continue }
            sources[path] = PDFMoveSource(revision: revision, sample: sample)
        }
        return PDFCoverageMove(source: move.from, expected: expected, sources: sources, sourceCoverage: sourceCoverage,
                               rows: rows, owners: owners)
    }

    /// Call on the same worker after the move succeeds. Use the actual destination revision so the new
    /// document can reopen with its coverage after rename metadata changes or a cross-volume copy.
    package func movePaths(from: URL, to: URL, pdfCoverageMove: PDFCoverageMove) {
        let move = PathMove(from: from, to: to)
        guard move.from == pdfCoverageMove.source else { movePaths(from: from, to: to); return }
        var destinations: [String: PDFMoveIdentity] = [:]
        for (path, source) in pdfCoverageMove.sources {
            guard let target = move.moved(path), let expected = pdfCoverageMove.expected[path] else { continue }
            let url = URL(fileURLWithPath: target)
            guard let destination = PDFPageCoverage.Revision(url), source.revision.matchesMoveDestination(destination),
                  destination.moveContentSample(at: url) == source.sample else { continue }
            destinations[path] = PDFMoveIdentity(revision: destination, count: expected.count)
        }
        movePaths(from: from, to: to, snapshot: pdfCoverageMove, destinations: destinations)
    }

    private func movePaths(from: URL, to: URL, snapshot: PDFCoverageMove?, destinations: [String: PDFMoveIdentity]) {
        fileViews.movePaths(from: from, to: to)
        let move = PathMove(from: from, to: to)
        let reverse = PathMove(from: to, to: from)
        let schedule = pdfBookmarks.movePaths(move) {
            lock.withLock { () -> Bool in
                for (key, entry) in entries {
                    if let new = move.moved(key) {
                        entries[key] = nil
                        entries[new] = entry
                        dirty.formUnion([key, new])
                    } else if let name = move.renamedFile(entry.file, in: key) {
                        entries[key]?.file = name
                        dirty.insert(key)
                    }
                }
                for key in pdfs.keys where reverse.moved(key) != nil && move.moved(key) == nil {
                    pdfs[key] = nil
                    dirtyPDFs.insert(key)
                }
                for (key, entry) in pdfs {
                    if let new = move.moved(key) {
                        pdfs[key] = nil
                        pdfs[new] = entry
                        dirtyPDFs.formUnion([key, new])
                    }
                }
                if let snapshot { movePDFCoverage(move, reverse: reverse, snapshot: snapshot, destinations: destinations) }
                guard !dirty.isEmpty || !dirtyPDFs.isEmpty || !dirtyPDFCoverage.isEmpty || rewritePDFCoverage else { return false }
                return requestWrite()
            }
        }
        scheduleWrite(if: schedule)
    }

    /// Called under the store lock. A pane or row that changed revision after preflight cannot follow the old file.
    private func movePDFCoverage(_ move: PathMove, reverse: PathMove, snapshot: PDFCoverageMove,
                                 destinations: [String: PDFMoveIdentity]) {
        var eligible = destinations
        // A Ready pane can register a newer document before it has any pages to write.
        for (owner, entry) in pdfCoverageOwners {
            guard let source = reverse.moved(entry.path), let incoming = eligible[source],
                  snapshot.owners[owner] != entry else { continue }
            if incoming.revision != entry.revision || incoming.count != entry.count { eligible[source] = nil }
        }
        for (path, incoming) in eligible {
            guard let target = move.moved(path), let entry = pdfCoverage[target] else { continue }
            let identity = PDFMoveIdentity(revision: entry.coverage.revision, count: entry.coverage.count)
            if identity != incoming && snapshot.rows[target] != PDFMoveRow(identity: identity, tick: entry.tick) {
                eligible[path] = nil
            }
        }
        for (path, expected) in snapshot.expected {
            guard let moved = move.moved(path), moved != path else { continue }
            // Opening a replacement at the old path can retire the live row before the move returns.
            // Keep the captured pages for the verified destination and preserve that replacement's row.
            var source = snapshot.sourceCoverage[path]
            if let live = pdfCoverage[path], live.coverage.revision == expected.revision,
               live.coverage.count == expected.count {
                source = live
                pdfCoverage[path] = nil
                markPDFCoverageDirty(path)
            }
            guard let incoming = eligible[path], let entry = source, entry.coverage.revision == expected.revision,
                  entry.coverage.count == expected.count else { continue }
            var pages = entry.coverage.pages
            var touched = entry.tick
            if let existing = pdfCoverage[moved], existing.coverage.revision == incoming.revision,
               existing.coverage.count == incoming.count {
                pages.formUnion(existing.coverage.pages)
                touched = max(touched, existing.tick)
            }
            pdfCoverage[moved] = (PDFPageCoverage(revision: incoming.revision, count: incoming.count, pages: pages),
                                  touched)
            markPDFCoverageDirty(moved)
        }
        let overflow = pdfCoverage.count - capacity
        if overflow > 0 {
            for (path, _) in pdfCoverage.sorted(by: { $0.value.tick < $1.value.tick }).prefix(overflow) {
                pdfCoverage[path] = nil
                markPDFCoverageDirty(path)
            }
        }
        for (owner, entry) in pdfCoverageOwners {
            if let moved = move.moved(entry.path), moved != entry.path, let expected = snapshot.expected[entry.path],
               expected.revision == entry.revision, expected.count == entry.count {
                pdfCoverageOwners[owner] = eligible[entry.path].map {
                    PDFCoverageOwner(path: moved, revision: $0.revision, count: $0.count)
                }
            } else if let source = reverse.moved(entry.path), let incoming = eligible[source],
                      (entry.revision != incoming.revision || entry.count != incoming.count),
                      snapshot.owners[owner] == entry {
                pdfCoverageOwners[owner] = nil
            }
        }
    }
}
