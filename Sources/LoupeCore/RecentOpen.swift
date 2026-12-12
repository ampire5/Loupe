import Foundation
import Synchronization

/// What a click on a Recent card opens (Home spec §2.3).
public enum RecentOpen {
    public enum Plan: Equatable, Sendable {
        /// Through Stash: it maps the path and mounts the share, and folder steps follow `list`.
        case gallery(id: String, list: RecentGalleryList?)
        /// The PDF itself or the photo last viewed in its folder.
        case file(URL)
        /// The folder, at the photo it remembers or its first: the remembered one is gone.
        case folder(URL)
        /// Neither can be reached; the toast names it.
        case notAvailable(name: String)
    }

    /// A Stash gallery always goes through Stash; else the remembered photo when it is there, the folder when only it
    /// is, and "not available" when the folder is gone (a share not mounted, a folder deleted).
    public static func plan(_ e: RecentEntry, folderExists: Bool, fileExists: Bool) -> Plan {
        if let gallery = e.gallery { return .gallery(id: gallery.id, list: gallery.list) }
        guard folderExists else { return .notAvailable(name: e.displayTitle) }
        if e.kind == .pdf { return .file(e.url) }
        if let file = e.file, fileExists { return .file(e.url.appendingPathComponent(file)) }
        return .folder(e.url)
    }

    package enum FirstUnseen: Equatable, Sendable {
        case file(URL)
        case allViewed
        case unavailable
    }

    /// Resolve against the explicit open's complete listing in current viewer order, before opening a frame.
    @concurrent package static func firstUnseen(_ entry: RecentEntry, ordered: [URL], history: FileViewHistory,
                                               reader: UUID = UUID()) async -> FirstUnseen {
        guard entry.kind != .pdf, entry.gallery == nil, !entry.hidden,
              let scope = UnseenRoute.Scope(order: ordered), !Task.isCancelled else { return .unavailable }
        let checkpoint = history.routeCheckpoint
        let snapshot = await history.readSnapshot(scope.candidates, reader: reader)
        let decision = UnseenRoute.Read(scope: scope, after: -1, backwards: false, snapshot: snapshot)
            .current(at: history.currentEpoch, cancelled: Task.isCancelled)
        switch decision {
        case .move(let index):
            let file = ordered[index]
            return history.mayUseUnseenResult(for: file, since: checkpoint) ? .file(file) : .unavailable
        case .boundary: return history.mayUseUnseenResult(since: checkpoint) ? .allViewed : .unavailable
        case .unavailable, nil: return .unavailable
        }
    }
}

/// A visible Recent pass shares each in-flight check with other passes. The existing HomeGrid pool still owns
/// blocking work and timeouts. Departing waiters return promptly while replacements can join the original check.
package actor RecentAvailability {
    package struct Request: Hashable, Sendable {
        package let path: String
        package let needsPDFRevision: Bool

        package init(path: String, needsPDFRevision: Bool) {
            self.path = path
            self.needsPDFRevision = needsPDFRevision
        }
    }

    package enum Outcome: Equatable, Sendable {
        case available(PDFPageCoverage.Revision?)
        case missing
        case inconclusive

        package var isAvailable: Bool {
            if case .available = self { return true }
            return false
        }
    }

    private struct Check {
        let id: UUID
        var waiters: [UUID: CheckedContinuation<Outcome, Never>]
    }

    package static let shared = RecentAvailability(probe: probe)
    private let probe: @Sendable (Request, Duration) async -> Outcome
    private var inFlight: [Request: Check] = [:]

    var pendingWaiters: Int { inFlight.values.reduce(0) { $0 + $1.waiters.count } }

    package init(probe: @escaping @Sendable (Request, Duration) async -> Outcome) {
        self.probe = probe
    }

    package func check(_ requests: [Request], timeout: Duration) async -> [String: Outcome] {
        var seen = Set<Request>()
        let requests = requests.filter { seen.insert($0).inserted }
        let deadline = ContinuousClock.now + timeout
        return await withTaskGroup(of: (String, Outcome).self) { group in
            var answers: [String: Outcome] = [:]
            var next = 0
            func enqueue() {
                guard next < requests.count, !Task.isCancelled, ContinuousClock.now < deadline else { return }
                let request = requests[next]
                next += 1
                group.addTask { (request.path, await self.join(request, deadline: deadline)) }
            }
            for _ in 0..<min(HomeGrid.workerLimit, requests.count) { enqueue() }
            for await (path, outcome) in group {
                answers[path] = outcome
                enqueue()
            }
            return answers
        }
    }

    private func join(_ request: Request, deadline: ContinuousClock.Instant) async -> Outcome {
        let waiter = UUID()
        let timeout = Task(priority: .utility) {
            guard (try? await Task.sleep(until: deadline, clock: .continuous)) != nil else { return }
            leave(request, waiter: waiter)
        }
        defer { timeout.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { reply in
                let remaining = ContinuousClock.now.duration(to: deadline)
                guard !Task.isCancelled, remaining > .zero else { reply.resume(returning: .inconclusive); return }
                if inFlight[request] != nil {
                    inFlight[request]?.waiters[waiter] = reply
                } else {
                    guard inFlight.count < RecentStore.storedLimit else { reply.resume(returning: .inconclusive); return }
                    let id = UUID()
                    inFlight[request] = Check(id: id, waiters: [waiter: reply])
                    Task(priority: .utility) {
                        let outcome = await probe(request, remaining)
                        finish(request, id: id, outcome: outcome)
                    }
                }
            }
        } onCancel: {
            Task { await self.leave(request, waiter: waiter) }
        }
    }

    private func leave(_ request: Request, waiter: UUID) {
        guard let reply = inFlight[request]?.waiters.removeValue(forKey: waiter) else { return }
        reply.resume(returning: .inconclusive)
    }

    private func finish(_ request: Request, id: UUID, outcome: Outcome) {
        guard inFlight[request]?.id == id, let done = inFlight.removeValue(forKey: request) else { return }
        for reply in done.waiters.values { reply.resume(returning: outcome) }
    }

    private static func probe(_ request: Request, _ timeout: Duration) async -> Outcome {
        let revision = Mutex<PDFPageCoverage.Revision?>(nil)
        let answers = await HomeGrid.availability(of: [request.path], timeout: timeout) { path in
            guard request.needsPDFRevision else { return FileManager.default.fileExists(atPath: path) }
            guard let found = PDFPageCoverage.Revision(URL(fileURLWithPath: path, isDirectory: false)) else { return false }
            revision.withLock { $0 = found }
            return true
        }
        switch answers[request.path] ?? nil {
        case true: return .available(revision.withLock { $0 })
        case false: return .missing
        case nil: return .inconclusive
        }
    }
}
