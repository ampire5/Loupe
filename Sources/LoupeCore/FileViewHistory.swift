import Foundation

fileprivate final class FileViewAddress: @unchecked Sendable {
    let id = UUID()
    var url: URL // protected by FileViewHistory.lock
    init(_ url: URL) { self.url = url }
}

/// Persistent viewing history, deliberately separate from disposable thumbnail/metadata databases. New visits reserve
/// one of a bounded number of receipts before the renderer accepts them; a full writer asks the view to retry, never
/// blocks main or silently drops a successfully presented photo. No history rows are loaded at startup.
public final class FileViewHistory: @unchecked Sendable, PathMoving {
    /// Successful chunks and confirmed in-memory dates are still available after a read or write failure.
    /// A missing key in a partial result gives no evidence that the file is unviewed.
    public enum ReadResult: Sendable, Equatable {
        case complete([URL: Date])
        case partial([URL: Date])

        public var dates: [URL: Date] {
            switch self {
            case .complete(let dates), .partial(let dates): dates
            }
        }

        public var completeDates: [URL: Date]? {
            if case .complete(let dates) = self { return dates }
            return nil
        }
    }

    /// A process-local token ties partial dates to this history instance and its last repair loss.
    package struct Snapshot: Sendable {
        package let result: ReadResult
        package let epoch: UUID
    }

    private let initialEpoch = UUID()
    private var replacementEpoch: UUID?
    package var currentEpoch: UUID { lock.withLock { replacementEpoch ?? initialEpoch } }

    public static let didChange = Notification.Name("LoupeFileViewHistoryDidChange")
    private let failureLog = WriteFailureLog()
    private let database: StateDatabase?
    private let queue = DispatchQueue(label: "loupe.file-views", qos: .utility)
    private let lock = NSLock()
    private let capacity: Int
    private final class PathMoveNotice: @unchecked Sendable {
        let first: PathMove
        // Accessed only under FileViewHistory.lock.
        var containsMultipleMoves = false

        init(_ first: PathMove) { self.first = first }
    }
    private var pendingPathMoveNotice: PathMoveNotice?
    private var reserved = 0
    private var waiters: [UUID: @Sendable () -> Void] = [:]
    private var addresses: [UUID: FileViewAddress] = [:]
    private typealias Presentation = (id: UUID, url: URL, date: Date, sequence: UInt64)
    private var pending: [Presentation] = []
    private var scheduledWrite: UInt64?
    private var nextWrite: UInt64 = 0

    // A view can be confirmed before its worker write or main-queue notice. Keep the last 64 accepted
    // paths for late unseen-route decisions. If a reader is older than the ring, the owner can try again.
    private var routePresentations = [String?](repeating: nil, count: 64)
    private var routeSequence: UInt64 = 0
    private var recordedRouteSequence: UInt64 = 0
    private var routeMoves: UInt64 = 0
    private var recordedRouteMoves: UInt64 = 0

    package struct RouteCheckpoint: Sendable {
        fileprivate let sequence: UInt64
        fileprivate let moves: UInt64
        fileprivate let epoch: UUID
    }

    package var routeCheckpoint: RouteCheckpoint {
        lock.withLock {
            RouteCheckpoint(sequence: recordedRouteSequence, moves: recordedRouteMoves, epoch: replacementEpoch ?? initialEpoch)
        }
    }

    package func mayUseUnseenResult(for target: URL? = nil, since checkpoint: RouteCheckpoint) -> Bool {
        let key = target.map(Self.key)
        return lock.withLock {
            let count = UInt64(routePresentations.count)
            let accepted = routeSequence &- checkpoint.sequence
            guard checkpoint.moves == routeMoves, checkpoint.epoch == (replacementEpoch ?? initialEpoch),
                  accepted <= count else { return false }
            guard let key else { return true }
            for offset in 0..<accepted {
                let index = Int((checkpoint.sequence &+ offset) % count)
                if routePresentations[index] == key { return false }
            }
            return true
        }
    }

    private final class ReadRequest: Sendable {
        let owner: UUID
        init(owner: UUID) { self.owner = owner }
    }

    private struct ReadChunk: Sendable {
        let request: ReadRequest
        let urls: [URL]
        let retryRepairs: Bool
        let continuation: CheckedContinuation<Snapshot?, Never>
    }

    // At most one waiting chunk per reader. Stale chunks stay out of the dispatch queue entirely.
    private static let readSlotLimit = 64
    private var readers: [UUID: ReadRequest] = [:]
    private var readChunks: [ReadChunk] = []
    private var readScheduled = false

    private enum Mutation: Codable {
        case dates([String: Date], verifiedIn: String? = nil)
        case move(from: String, to: String)

        func verifying(in epoch: String?) -> Self {
            if case .dates(let dates, _) = self { return .dates(dates, verifiedIn: epoch) }
            return self
        }
    }

    // Worker-only. An ordered repair journal prevents a later visit to a reused path from moving with its old file.
    // Keep at most eight journal entries per retry, a small batch like the normal receipt writer. The in-memory FIFO
    // is only needed when the database itself cannot append to the journal. Keep the existing bounded date fallback.
    private static let repairBatchLimit = 8
    private static let repairLimit = 64
    private static let incompleteKey = "file-view-history-incomplete"
    private var journalCount: Int?
    private var journalMoveSources: [String]?
    private var repairScheduled = false
    private var volatileRepairs: [Mutation] = []
    private var lossEpoch: String?
    private var persistedLossEpoch: String?
    private var verifiedTableReady = false
    private var memory: [String: Date] = [:]
    private var memoryOrder: [String] = []

    public init(database: StateDatabase?, capacity: Int = 64) {
        self.database = database
        self.capacity = max(1, capacity)
    }
    public func presentation(for url: URL, client: UUID, visibility: FileViewVisibility? = nil,
                             visit: FileViewVisit? = nil,
                             retry: @escaping @Sendable () -> Void) -> FileViewReceipt? {
        presentations(for: [url], client: client, visibility: visibility,
                      visits: visit.map { [url: $0] } ?? [:], retry: retry)?.first
    }

    /// All-or-nothing admission for a spread, so a partial pair cannot retain a slot it can never present.
    public func presentations(for urls: [URL], client: UUID, visibility: FileViewVisibility? = nil,
                              visits: [URL: FileViewVisit] = [:],
                              retry: @escaping @Sendable () -> Void) -> [FileViewReceipt]? {
        let count = urls.count { !WebImageLocation.owns($0) }
        return lock.withLock {
            guard reserved + count <= capacity else { waiters[client] = retry; return nil }
            waiters[client] = nil
            reserved += count
            return urls.map { url in
                // Keep receipts aligned with the pages without reserving or redrawing for a Web Image.
                guard !WebImageLocation.owns(url) else { return .excluded }
                let address = FileViewAddress(url)
                addresses[address.id] = address
                return FileViewReceipt(history: self, address: address, visibility: visibility, visit: visits[url])
            }
        }
    }

    public func cancelWait(for client: UUID) { lock.withLock { waiters[client] = nil } }

    fileprivate func submit(_ address: FileViewAddress, at date: Date) {
        lock.withLock {
            let index = Int(routeSequence % UInt64(routePresentations.count))
            routePresentations[index] = Self.key(address.url)
            routeSequence &+= 1
            pending.append((address.id, address.url, date, routeSequence))
            guard scheduledWrite == nil else { return }
            nextWrite &+= 1
            let token = nextWrite
            scheduledWrite = token
            queue.async { [self] in
                let batch: [Presentation] = lock.withLock {
                    guard scheduledWrite == token else { return [] }
                    return takePending()
                }
                record(batch)
            }
        }
    }

    /// Called under the admission lock. A move separates the visits before it from later visits to either path.
    private func takePending() -> [Presentation] {
        scheduledWrite = nil
        let batch = pending
        pending = []
        return batch
    }

    fileprivate func release(_ ids: [UUID]) {
        let callbacks = lock.withLock { () -> [@Sendable () -> Void] in
            reserved -= ids.count
            for id in ids { addresses[id] = nil }
            let callbacks = Array(waiters.values)
            waiters.removeAll(keepingCapacity: true)
            return callbacks
        }
        callbacks.forEach { $0() }
    }
    private static func key(_ url: URL) -> String { url.isFileURL ? url.standardizedFileURL.path : url.absoluteString }
    private func record(_ batch: [Presentation]) {
        guard let last = batch.last else { return }
        let requested = Dictionary(batch.map { (Self.key($0.url), $0.date) }, uniquingKeysWith: max)
        let confirmed = persist(.dates(requested))
        for (key, date) in requested {
            memory[key] = max(memory[key] ?? date, confirmed[key] ?? date)
            memoryOrder.removeAll { $0 == key }
            memoryOrder.append(key)
            if memoryOrder.count > 256 { memory[memoryOrder.removeFirst()] = nil }
        }
        let dates = Dictionary(batch.map { ($0.url, memory[Self.key($0.url)] ?? $0.date) }, uniquingKeysWith: max)
        let epoch = currentEpoch
        // A date notification separates move batches so the main queue sees the original mutation order.
        lock.withLock {
            recordedRouteSequence = last.sequence
            pendingPathMoveNotice = nil
        }
        release(batch.map(\.id))
        DispatchQueue.main.async { [self] in
            guard epoch == currentEpoch else { return }
            NotificationCenter.default.post(name: Self.didChange, object: self, userInfo: ["dates": dates])
        }
    }

    private func persist(_ mutation: Mutation) -> [String: Date] {
        guard let database else { return [:] }
        var pendingMutation = mutation.verifying(in: lossEpoch)
        do {
            return try database.perform { db in
                let repaired = try repair(db)
                pendingMutation = mutation.verifying(in: lossEpoch)
                if try repaired || canWriteWhileRepairing(pendingMutation, in: db) {
                    do {
                        var result: [String: Date] = [:]
                        try db.transaction { result = try apply(pendingMutation, to: db) }
                        if repaired { failureLog.succeeded() }
                        return result
                    } catch { failureLog.failed(error) }
                }
                try rememberForRepair(pendingMutation, in: db)
                return [:]
            }
        } catch {
            failureLog.failed(error)
            if let last = volatileRepairs.last, let combined = Self.coalesced(last, pendingMutation) {
                volatileRepairs[volatileRepairs.count - 1] = combined
            } else if volatileRepairs.count < Self.repairLimit {
                volatileRepairs.append(pendingMutation)
            } else {
                database.perform { loseRepair(in: $0) }
            }
            return [:]
        }
    }

    private func loadRepairState(_ db: SQLiteConnection) throws {
        guard journalCount == nil else { return }
        var exists = false
        try db.query("SELECT 1 FROM sqlite_schema WHERE name = 'file_view_repairs'", []) { _ in exists = true }
        var count = 0
        if exists { try db.query("SELECT count(*) FROM file_view_repairs", []) { count = Int($0.int(0)) } }
        try db.query("SELECT value FROM browser_state WHERE key = ?", [.text(Self.incompleteKey)]) { persistedLossEpoch = $0.text(0) }
        if lossEpoch == nil { lossEpoch = persistedLossEpoch }
        journalCount = count
    }

    private func loseRepair(in db: SQLiteConnection) {
        // Dates from an earlier epoch may refer to a different file under a reused path.
        let epoch = UUID()
        lock.withLock { replacementEpoch = epoch }
        lossEpoch = epoch.uuidString
        DispatchQueue.main.async { [self] in
            guard epoch == currentEpoch else { return }
            NotificationCenter.default.post(name: Self.didChange, object: self,
                                            userInfo: ["dates": [URL: Date](), "invalidated": true])
        }
        memory.removeAll(keepingCapacity: true)
        memoryOrder.removeAll(keepingCapacity: true)
        saveIncompleteState(db)
    }

    private func saveIncompleteState(_ db: SQLiteConnection) {
        guard let lossEpoch, lossEpoch != persistedLossEpoch else { return }
        do {
            try db.run("INSERT OR REPLACE INTO browser_state(key, value) VALUES(?, ?)",
                       [.text(Self.incompleteKey), .text(lossEpoch)])
            persistedLossEpoch = lossEpoch
        } catch { failureLog.failed(error) }
    }

    private var verifiedEpoch: String? {
        guard lossEpoch == persistedLossEpoch else { return nil }
        return persistedLossEpoch
    }

    private func prepareVerifiedDates(_ db: SQLiteConnection) throws {
        guard !verifiedTableReady, verifiedEpoch != nil else { return }
        try db.execute("""
            CREATE TABLE IF NOT EXISTS file_view_verified (
                path TEXT PRIMARY KEY, epoch TEXT NOT NULL, viewed REAL NOT NULL
            )
            """)
        verifiedTableReady = true
    }

    /// MAX writes commute with earlier visits and with moves that do not consume their path.
    private func canWriteWhileRepairing(_ mutation: Mutation, in db: SQLiteConnection) throws -> Bool {
        guard case .dates(let dates, _) = mutation, let sources = try repairSources(in: db) else { return false }
        return !dates.keys.contains { Self.isMoved($0, from: sources) }
    }

    private func repairSources(in db: SQLiteConnection) throws -> [String]? {
        if journalMoveSources == nil {
            var sources: [String] = []
            if let count = journalCount, count > 0 {
                guard count <= Self.repairLimit else { return nil }
                let decoder = JSONDecoder()
                try db.query("SELECT mutation FROM file_view_repairs", []) { row in
                    if case .move(let path, _) = try decoder.decode(Mutation.self, from: row.blob(0)) { sources.append(path) }
                }
            }
            journalMoveSources = sources
        }
        return (journalMoveSources ?? []) + volatileRepairs.compactMap { mutation -> String? in
            if case .move(let path, _) = mutation { return path }
            return nil
        }
    }

    private static func isMoved(_ key: String, from sources: [String]) -> Bool {
        sources.contains { key == $0 || key.hasPrefix($0 + "/") }
    }

    private static func coalesced(_ earlier: Mutation, _ later: Mutation) -> Mutation? {
        guard case .dates(let previous, let epoch) = earlier, case .dates(let next, let nextEpoch) = later,
              epoch == nextEpoch, next.keys.allSatisfy({ previous[$0] != nil }) else { return nil }
        return .dates(previous.merging(next, uniquingKeysWith: max), verifiedIn: epoch)
    }

    private func rememberForRepair(_ mutation: Mutation, in db: SQLiteConnection) throws {
        guard let count = journalCount else { return }
        let encoder = JSONEncoder()
        if volatileRepairs.isEmpty, count > 0, case .dates = mutation {
            var row: (Int64, Mutation)?
            try db.query("SELECT id, mutation FROM file_view_repairs ORDER BY id DESC LIMIT 1", []) {
                row = ($0.int(0), try JSONDecoder().decode(Mutation.self, from: $0.blob(1)))
            }
            if let (id, previous) = row, let combined = Self.coalesced(previous, mutation) {
                try db.run("UPDATE file_view_repairs SET mutation = ? WHERE id = ?", [.blob(try encoder.encode(combined)), .int(id)])
                return
            }
        }
        let room = max(0, Self.repairLimit - count)
        guard room > 0 else {
            loseRepair(in: db)
            return
        }
        let pending = volatileRepairs + [mutation]
        let batch = pending.prefix(min(room, Self.repairBatchLimit))
        let next = pending.dropFirst(batch.count)
        try db.execute("""
            CREATE TABLE IF NOT EXISTS file_view_repairs (id INTEGER PRIMARY KEY, mutation BLOB NOT NULL)
            """)
        try db.transaction {
            for previous in batch {
                try db.run("INSERT INTO file_view_repairs(mutation) VALUES(?)", [.blob(try encoder.encode(previous))])
            }
        }
        volatileRepairs = Array(next.prefix(Self.repairLimit))
        journalCount = count + batch.count
        journalMoveSources = nil
    }

    private func repair(_ db: SQLiteConnection) throws -> Bool {
        try loadRepairState(db)
        saveIncompleteState(db)
        try prepareVerifiedDates(db)
        let count = journalCount ?? 0
        let hadRepairs = count > 0 || !volatileRepairs.isEmpty
        var budget = Self.repairBatchLimit
        if count > 0 {
            var rows: [(Int64, Data)] = []
            try db.query("SELECT id, mutation FROM file_view_repairs ORDER BY id LIMIT ?", [.int(Int64(budget))]) {
                rows.append(($0.int(0), $0.blob(1)))
            }
            let decoder = JSONDecoder()
            for (id, value) in rows {
                do {
                    try db.transaction {
                        _ = try apply(decoder.decode(Mutation.self, from: value), to: db)
                        try db.run("DELETE FROM file_view_repairs WHERE id = ?", [.int(id)])
                    }
                } catch {
                    failureLog.failed(error)
                    return false
                }
                journalCount = (journalCount ?? 0) - 1
                journalMoveSources = nil
                budget -= 1
            }
        }
        if journalCount == 0 {
            for _ in 0..<min(budget, volatileRepairs.count) {
                do { try db.transaction { _ = try apply(volatileRepairs[0], to: db) } }
                catch {
                    failureLog.failed(error)
                    return false
                }
                volatileRepairs.removeFirst()
                budget -= 1
            }
        }
        let clear = journalCount == 0 && volatileRepairs.isEmpty
        if !clear, budget < Self.repairBatchLimit { continueRepair() }
        if clear, hadRepairs {
            DispatchQueue.main.async { [self] in
                NotificationCenter.default.post(name: Self.didChange, object: self, userInfo: ["dates": [URL: Date](), "repaired": true])
            }
        }
        return clear
    }

    private func continueRepair() {
        guard !repairScheduled, let database else { return }
        repairScheduled = true
        queue.async { [self] in
            repairScheduled = false
            do { try database.perform { _ = try repair($0) } }
            catch { failureLog.failed(error) }
        }
    }

    private func apply(_ mutation: Mutation, to db: SQLiteConnection) throws -> [String: Date] {
        switch mutation {
        case .dates(let dates, let epoch):
            var confirmed: [String: Date] = [:]
            for (key, date) in dates {
                try db.query("""
                    INSERT INTO file_views(path, viewed) VALUES(?, ?)
                    ON CONFLICT(path) DO UPDATE SET viewed = MAX(file_views.viewed, excluded.viewed)
                    RETURNING viewed
                    """, [.text(key), .double(date.timeIntervalSinceReferenceDate)]) { row in
                        confirmed[key] = Date(timeIntervalSinceReferenceDate: row.double(0))
                    }
            }
            if lossEpoch == nil { return confirmed }
            guard let epoch, epoch == verifiedEpoch else { return [:] }
            return try recordVerified(dates, epoch: epoch, in: db)
        case .move(let old, let new):
            let prefix = old + "/"
            try db.run("""
                INSERT INTO file_views(path, viewed)
                SELECT ? || substr(path, ?), viewed FROM file_views
                WHERE path = ? OR substr(path, 1, ?) = ?
                ON CONFLICT(path) DO UPDATE SET viewed = MAX(file_views.viewed, excluded.viewed)
                """, [.text(new), .int(Int64(old.unicodeScalars.count + 1)), .text(old), .int(Int64(prefix.unicodeScalars.count)), .text(prefix)])
            try db.run("DELETE FROM file_views WHERE path = ? OR substr(path, 1, ?) = ?",
                       [.text(old), .int(Int64(prefix.unicodeScalars.count)), .text(prefix)])
            if let epoch = verifiedEpoch { try moveVerified(from: old, to: new, epoch: epoch, in: db) }
            return [:]
        }
    }

    private func recordVerified(_ dates: [String: Date], epoch: String, in db: SQLiteConnection) throws -> [String: Date] {
        var confirmed: [String: Date] = [:]
        for (path, date) in dates {
            try db.query("""
                INSERT INTO file_view_verified(path, epoch, viewed) VALUES(?, ?, ?)
                ON CONFLICT(path) DO UPDATE SET epoch = excluded.epoch,
                    viewed = CASE WHEN file_view_verified.epoch = excluded.epoch
                        THEN MAX(file_view_verified.viewed, excluded.viewed) ELSE excluded.viewed END
                RETURNING viewed
                """, [.text(path), .text(epoch), .double(date.timeIntervalSinceReferenceDate)]) { row in
                    confirmed[path] = Date(timeIntervalSinceReferenceDate: row.double(0))
                }
        }
        return confirmed
    }

    private func moveVerified(from old: String, to new: String, epoch: String, in db: SQLiteConnection) throws {
        let prefix = old + "/"
        let source: [SQLiteValue] = [.text(epoch), .text(old), .int(Int64(prefix.unicodeScalars.count)), .text(prefix)]
        try db.run("""
            INSERT INTO file_view_verified(path, epoch, viewed)
            SELECT ? || substr(path, ?), epoch, viewed FROM file_view_verified
            WHERE epoch = ? AND (path = ? OR substr(path, 1, ?) = ?)
            ON CONFLICT(path) DO UPDATE SET epoch = excluded.epoch,
                viewed = CASE WHEN file_view_verified.epoch = excluded.epoch
                    THEN MAX(file_view_verified.viewed, excluded.viewed) ELSE excluded.viewed END
            """, [.text(new), .int(Int64(old.unicodeScalars.count + 1))] + source)
        try db.run("DELETE FROM file_view_verified WHERE epoch = ? AND (path = ? OR substr(path, 1, ?) = ?)", source)
    }

    /// Addressed reads on the existing utility worker. Yield between chunks to writers and newer requests.
    public func read(_ urls: [URL]) async -> ReadResult {
        await read(urls, preserving: [:])
    }

    package func read(_ urls: [URL], preserving knownDates: [URL: Date], reader: UUID = UUID()) async -> ReadResult {
        // Unversioned callers cannot prove their dates survived a loss.
        let known = Snapshot(result: .partial(knownDates), epoch: initialEpoch)
        let snapshot = await readSnapshot(urls, preserving: known, reader: reader)
        return snapshot.epoch == currentEpoch ? snapshot.result : .partial([:])
    }

    package func readSnapshot(_ urls: [URL], preserving known: Snapshot? = nil, reader: UUID = UUID()) async -> Snapshot {
        let initial = currentEpoch
        let seed = known?.epoch == initial ? known?.result.dates ?? [:] : [:]
        guard !urls.isEmpty else { return Snapshot(result: .complete(seed), epoch: initial) }
        let request = ReadRequest(owner: reader)
        guard !Task.isCancelled, beginRead(request) else { return Snapshot(result: .partial(seed), epoch: initial) }
        defer { endRead(request) }
        return await withTaskCancellationHandler {
            var epoch = initial
            var result = seed
            var complete = true
            for start in stride(from: 0, to: urls.count, by: 256) {
                guard wantsRead(request) else { complete = false; break }
                let batch = Array(urls[start..<min(start + 256, urls.count)])
                let reply: Snapshot? = await withCheckedContinuation { continuation in
                    enqueueRead(ReadChunk(request: request, urls: batch, retryRepairs: start == 0, continuation: continuation))
                }
                guard let reply, wantsRead(request) else { complete = false; break }
                if reply.epoch != epoch {
                    epoch = reply.epoch
                    result = [:]
                    complete = false
                }
                result.merge(reply.result.dates, uniquingKeysWith: max)
                complete = complete && reply.result.completeDates != nil
            }
            return Snapshot(result: complete ? .complete(result) : .partial(result), epoch: epoch)
        } onCancel: { [self] in
            endRead(request)
        }
    }

    var pendingReadCount: Int { lock.withLock { readChunks.count } }

    private func beginRead(_ request: ReadRequest) -> Bool {
        let (admitted, stale) = lock.withLock { () -> (Bool, ReadChunk?) in
            let owner = request.owner
            guard readers[owner] != nil || readers.count < Self.readSlotLimit else { return (false, nil) }
            readers[owner] = request
            let stale = readChunks.firstIndex { $0.request.owner == owner }.map { readChunks.remove(at: $0) }
            return (true, stale)
        }
        stale?.continuation.resume(returning: nil)
        return admitted
    }

    private func endRead(_ request: ReadRequest) {
        let stale = lock.withLock { () -> ReadChunk? in
            guard readers[request.owner] === request else { return nil }
            readers[request.owner] = nil
            guard let index = readChunks.firstIndex(where: { $0.request === request }) else { return nil }
            return readChunks.remove(at: index)
        }
        stale?.continuation.resume(returning: nil)
    }

    private func wantsRead(_ request: ReadRequest) -> Bool {
        lock.withLock { readers[request.owner] === request }
    }

    private func enqueueRead(_ chunk: ReadChunk) {
        let accepted = lock.withLock { () -> Bool in
            guard readers[chunk.request.owner] === chunk.request else { return false }
            readChunks.append(chunk)
            if !readScheduled {
                readScheduled = true
                queue.async { [self] in runReadChunk() }
            }
            return true
        }
        if !accepted { chunk.continuation.resume(returning: nil) }
    }

    private func runReadChunk() {
        let chunk = lock.withLock { readChunks.isEmpty ? nil : readChunks.removeFirst() }
        if let chunk {
            let result = readChunk(chunk)
            chunk.continuation.resume(returning: Snapshot(result: result, epoch: currentEpoch))
        }
        lock.withLock {
            if readChunks.isEmpty { readScheduled = false }
            else { queue.async { [self] in runReadChunk() } }
        }
    }

    private func readChunk(_ chunk: ReadChunk) -> ReadResult {
        guard wantsRead(chunk.request) else { return .partial([:]) }
        let urls = chunk.urls
        let byKey = Dictionary(grouping: urls.filter { !WebImageLocation.owns($0) }, by: Self.key)
        guard !byKey.isEmpty else { return .complete([:]) }
        var result: [URL: Date] = [:]
        var complete = false
        if let database, let data = try? JSONEncoder().encode(Array(byKey.keys)),
           let json = String(data: data, encoding: .utf8) {
            do {
                try database.perform { db in
                    guard wantsRead(chunk.request) else { return }
                    if chunk.retryRepairs { _ = try repair(db) }
                    guard wantsRead(chunk.request) else { return }
                    func publish(_ row: SQLiteRow) {
                        let date = Date(timeIntervalSinceReferenceDate: row.double(1))
                        for url in byKey[row.text(0)] ?? [] { result[url] = date }
                    }
                    if let epoch = verifiedEpoch, let sources = try repairSources(in: db) {
                        try db.query("""
                            SELECT path, viewed FROM file_view_verified
                            WHERE epoch = ? AND path IN (SELECT value FROM json_each(?))
                            """, [.text(epoch), .text(json)]) { row in
                                if !Self.isMoved(row.text(0), from: sources) { publish(row) }
                            }
                    } else if lossEpoch == nil, journalCount == 0, volatileRepairs.isEmpty {
                        try db.query("SELECT path, viewed FROM file_views WHERE path IN (SELECT value FROM json_each(?))",
                                     [.text(json)], row: publish)
                        complete = true
                    }
                }
            } catch { failureLog.failed(error) }
        }
        for (key, urls) in byKey {
            guard let cached = memory[key] else { continue }
            for url in urls { result[url] = max(result[url] ?? cached, cached) }
        }
        return complete ? .complete(result) : .partial(result)
    }

    /// Best-effort dates for existing callers that do not need to tell unknown entries from unviewed ones.
    public func lastViewed(_ urls: [URL]) async -> [URL: Date] { await read(urls).dates }

    /// Explicit quit/test flush; normal presentation never waits for disk.
    public func flush() {
        queue.sync { [self] in
            guard let database else { return }
            do { try database.perform { _ = try repair($0) } }
            catch { failureLog.failed(error) }
        }
    }

    public func movePaths(from: URL, to: URL) {
        guard from.isFileURL, to.isFileURL else { return }
        let move = PathMove(from: from, to: to)
        guard move.from != move.to else { return }
        lock.withLock {
            routeMoves &+= 1
            let moveSequence = routeMoves
            let earlier = takePending()
            for address in addresses.values where address.url.isFileURL {
                if let path = move.moved(Self.key(address.url)) { address.url = URL(fileURLWithPath: path) }
            }
            queue.async { [self] in
                record(earlier)
                _ = persist(.move(from: move.from, to: move.to))
                moveMemory(move)
                lock.withLock { recordedRouteMoves = moveSequence }
                schedulePathMoveNotice(move)
            }
        }
    }

    private func schedulePathMoveNotice(_ move: PathMove) {
        let notice = lock.withLock { () -> PathMoveNotice? in
            if let pendingPathMoveNotice {
                pendingPathMoveNotice.containsMultipleMoves = true
                return nil
            }
            let notice = PathMoveNotice(move)
            pendingPathMoveNotice = notice
            return notice
        }
        guard let notice else { return }
        DispatchQueue.main.async { [self] in
            let coalesced = lock.withLock {
                if pendingPathMoveNotice === notice { pendingPathMoveNotice = nil }
                return notice.containsMultipleMoves
            }
            let change: [String: Any] = coalesced
                ? ["pathMovesCoalesced": true]
                : ["pathMove": notice.first]
            NotificationCenter.default.post(name: Self.didChange, object: self, userInfo: change)
        }
    }

    private func moveMemory(_ move: PathMove) {
        let previous = memory
        let order = memoryOrder
        memory.removeAll(keepingCapacity: true)
        memoryOrder.removeAll(keepingCapacity: true)
        for key in order {
            guard let date = previous[key] else { continue }
            let replacement = move.moved(key) ?? key
            memory[replacement] = max(memory[replacement] ?? date, date)
            memoryOrder.removeAll { $0 == replacement }
            memoryOrder.append(replacement)
        }
    }
}

/// A pane's single visit can survive reattachment without keeping a reservation while hidden.
public final class FileViewVisit: @unchecked Sendable {
    private let lock = NSLock()
    private var confirmed = false

    public init() {}
    public var isConfirmed: Bool { lock.withLock { confirmed } }

    fileprivate func confirm() -> Bool {
        lock.withLock {
            guard !confirmed else { return false }
            confirmed = true
            return true
        }
    }
}

/// One reserved presentation in a visibility interval. Refined/colour frames reuse it.
public final class FileViewReceipt: @unchecked Sendable {
    fileprivate static let excluded = FileViewReceipt()
    private let history: FileViewHistory?
    private let address: FileViewAddress?
    private let visit: FileViewVisit?
    private let visibilityInterval: FileViewInterval?
    private let requiresVisibility: Bool
    private let lock = NSLock()
    private var submitted = false
    // Real-window macOS 27.2 bench dropped the first three drawables before confirming the image. Keep at most
    // 16 attempts (and stop as soon as one presents), instead of an unbounded redraw or a permanently lost first frame.
    private var redrawBudget = 16
    fileprivate init(history: FileViewHistory, address: FileViewAddress, visibility: FileViewVisibility?, visit: FileViewVisit?) {
        self.history = history
        self.address = address
        self.visit = visit
        self.visibilityInterval = visibility?.snapshot()
        self.requiresVisibility = visibility != nil
    }

    private init() {
        history = nil
        address = nil
        visit = nil
        visibilityInterval = nil
        requiresVisibility = false
        submitted = true
    }

    public var isPending: Bool { lock.withLock { !submitted && visit?.isConfirmed != true } }
    public func requestPresentationRetry() -> Bool {
        lock.withLock {
            guard !submitted, visit?.isConfirmed != true, redrawBudget > 0 else { return false }
            redrawBudget -= 1
            return true
        }
    }
    public func presented(at date: Date?) {
        guard let history, let address, let date, date.timeIntervalSinceReferenceDate.isFinite,
              !requiresVisibility || visibilityInterval?.contains(date) == true else { return }
        let first = lock.withLock { () -> Bool in
            guard !submitted else { return false }
            submitted = true
            return true
        }
        guard first else { return }
        if visit?.confirm() != false { history.submit(address, at: date) }
        else { history.release([address.id]) }
    }
    deinit { if !submitted, let address { history?.release([address.id]) } }
}

fileprivate final class FileViewInterval: @unchecked Sendable {
    private let lock = NSLock()
    private let start: Date
    private var end: Date?
    init(start: Date) { self.start = start }
    func close(at date: Date) { lock.withLock { if end == nil { end = date } } }
    var isOpen: Bool { lock.withLock { end == nil } }
    func contains(_ date: Date) -> Bool { lock.withLock { date >= start && (end.map { date <= $0 } ?? true) } }
}

/// A receipt retains its visibility interval, so a delayed callback can still recognize a frame shown before hide.
/// Old intervals live only as long as their bounded in-flight receipts; there is no polling or growing time log.
public final class FileViewVisibility: @unchecked Sendable {
    private let lock = NSLock()
    private var interval: FileViewInterval?
    public init() {}
    public var isVisible: Bool { lock.withLock { interval?.isOpen == true } }
    fileprivate func snapshot() -> FileViewInterval? { lock.withLock { interval?.isOpen == true ? interval : nil } }
    public func setVisible(_ value: Bool, at date: Date = Date()) {
        lock.withLock {
            if value { if interval?.isOpen != true { interval = FileViewInterval(start: date) } }
            else { interval?.close(at: date) }
        }
    }
}
