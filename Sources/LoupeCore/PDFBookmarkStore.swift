import Foundation

/// Durable user bookmarks outlive the bounded reading positions. Only open routes and unflushed edits live here.
package final class PDFBookmarkStore: @unchecked Sendable {
    package struct Route: Hashable, Sendable {
        fileprivate let id = UUID()
    }

    private struct Edit {
        let data: Data
        let id = UUID()
    }

    private let database: StateDatabase?
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "loupe.pdf-bookmarks", qos: .utility)
    private let failureLog = WriteFailureLog()
    private var owners: [Route: String] = [:]
    private var edits: [String: Edit] = [:]
    private var moves: [PathMove] = []
    private var scheduled = false
    private static let pendingLimit = 128

    init(database: StateDatabase?) { self.database = database }

    package func open(_ url: URL) -> Route {
        let route = Route()
        lock.withLock { owners[route] = url.standardizedFileURL.path }
        return route
    }

    package func close(_ route: Route) { lock.withLock { owners[route] = nil } }

    package func isCurrent(_ route: Route) -> Bool { lock.withLock { owners[route] != nil } }

    /// Keep a move from slipping between validation and a synchronous in-memory reading-position write.
    package func whileCurrent(_ route: Route, _ body: () -> Void) {
        lock.withLock {
            guard owners[route] != nil else { return }
            body()
        }
    }

    package func load(_ route: Route) async throws -> Data? {
        if database == nil { return lock.withLock { owners[route].flatMap { edits[$0]?.data } } }
        return try await withCheckedThrowingContinuation { reply in
            queue.async { [self] in reply.resume(with: Result { try read(route) }) }
        }
    }

    private func read(_ route: Route) throws -> Data? {
        guard let path = lock.withLock({ owners[route] }) else { return nil }
        if let latest = lock.withLock({ edits[path]?.data }) { return latest }
        // A load at the renamed path must see earlier successful filesystem moves even after a busy SQLite retry.
        try write()
        var result: Data?
        try database?.perform { db in
            try db.query("SELECT value FROM pdf_bookmarks WHERE path = ?", [.text(path)]) { result = $0.blob(0) }
        }
        return isCurrent(route) ? result : nil
    }

    package func replace(_ data: Data, on route: Route) -> Bool {
        let (accepted, needsWrite) = lock.withLock { () -> (Bool, Bool) in
            guard let path = owners[route], edits[path] != nil || edits.count < Self.pendingLimit else { return (false, false) }
            edits[path] = Edit(data: data)
            guard database != nil, !scheduled else { return (true, false) }
            scheduled = true
            return (true, true)
        }
        if needsWrite {
            queue.asyncAfter(deadline: .now() + .milliseconds(200)) { [self] in
                lock.withLock { scheduled = false }
                writeWithLogging()
            }
        }
        return accepted
    }

    /// Retire source and old destination routes together with the legacy position move.
    /// Call on the filesystem worker, after the move succeeds.
    func movePaths(_ move: PathMove, updatePositions: () -> Bool) -> Bool {
        guard move.from != move.to else { return updatePositions() }
        let destination = move.to + "/"
        let schedule = lock.withLock {
            func wasAtDestination(_ path: String) -> Bool { path == move.to || path.hasPrefix(destination) }
            owners = owners.filter { move.moved($0.value) == nil && !wasAtDestination($0.value) }
            for path in edits.keys where wasAtDestination(path) { edits[path] = nil }
            for (path, edit) in edits {
                guard let target = move.moved(path) else { continue }
                edits[path] = nil
                edits[target] = edit
            }
            if database != nil { moves.append(move) }
            return updatePositions()
        }
        flush()
        return schedule
    }

    func flush() { queue.sync { writeWithLogging() } }

    private func writeWithLogging() {
        do { try write(); failureLog.succeeded() }
        catch { failureLog.failed(error) }
    }

    private func write() throws {
        guard let database else { return }
        let (batch, movement) = lock.withLock { (edits, moves) }
        guard !batch.isEmpty || !movement.isEmpty else { return }
        try database.perform { db in
            try db.transaction {
                for move in movement {
                    // Binary path ranges include exactly the path's descendants and can use SQLite's key index.
                    try db.run("DELETE FROM pdf_bookmarks WHERE path = ? OR (path >= ? AND path < ?)",
                               [.text(move.to), .text(move.to + "/"), .text(move.to + "0")])
                    try db.run("""
                        UPDATE OR REPLACE pdf_bookmarks SET path = ? || substr(path, length(?) + 1)
                        WHERE path = ? OR (path >= ? AND path < ?)
                        """, [.text(move.to), .text(move.from), .text(move.from), .text(move.from + "/"), .text(move.from + "0")])
                }
                for (path, edit) in batch {
                    try db.run("INSERT OR REPLACE INTO pdf_bookmarks(path, value) VALUES (?, ?)", [.text(path), .blob(edit.data)])
                }
            }
        }
        lock.withLock {
            moves.removeFirst(movement.count)
            for (path, edit) in batch where edits[path]?.id == edit.id { edits[path] = nil }
        }
    }
}
