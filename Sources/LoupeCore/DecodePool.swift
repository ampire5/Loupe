import Foundation
import Synchronization

/// Decode slots with a reserved share for the current photo (design §4.3).
///
/// Decodes are blocking calls of up to ~0.5 s. Neighbour (prefetch) decodes may take at most
/// `slots - reserved` slots at once, so a stale neighbour decode can never keep the current photo
/// waiting: at least `reserved` slots stay free for `forCurrent` jobs, which may take any slot.
/// Waiting jobs start current before neighbour, then best rank first (lower `rank`), then in
/// arrival order: a freed slot never goes to a neighbour while a current job is waiting. Neighbour decodes run at
/// `.utility` at most, below the current photo's (`qos`), so the system schedules the current one first when the
/// cores are busy.
public final class DecodePool: @unchecked Sendable {
    private let slots: Int
    private let sharedSlots: Int
    private let qos: DispatchQoS.QoSClass

    private struct Waiter {
        let id: UInt64
        var forCurrent: Bool
        let promotion: Promotion?
        let rank: Int
        let continuation: CheckedContinuation<Bool, Error>
    }

    /// Per-`run` cancellation state, shared between the waiting code and the cancellation handler.
    private final class Ticket: @unchecked Sendable {
        var cancelled = false
    }

    // Everything below is guarded by `lock`.
    private let lock = NSLock()
    /// In arrival order; `id` grows monotonically, so the array position is the FIFO tie-break.
    private var waiting: [Waiter] = []
    private var running = 0
    private var runningShared = 0
    private var nextID: UInt64 = 0

    /// `reserved` slots only ever serve current jobs; at least one slot is always shared so
    /// neighbours still make progress when there is no current job. `run` works at `qos` for current jobs, at the
    /// lower of `qos` and `.utility` for the others.
    public init(slots: Int = 3, reserved: Int = 1, qos: DispatchQoS.QoSClass = .userInitiated) {
        self.slots = max(1, slots)
        self.sharedSlots = max(1, self.slots - max(0, reserved))
        self.qos = qos
    }

    /// One handle per speculative request. A promotion before enqueue is remembered.
    /// Once granted, a job keeps its original slot and dispatch class until release.
    public final class Promotion: @unchecked Sendable {
        fileprivate let pool: DecodePool
        fileprivate var visible = false // guarded by pool.lock
        public init(pool: DecodePool) { self.pool = pool }

        public func setVisible(_ isVisible: Bool) {
            let granted = pool.lock.withLock {
                visible = isVisible
                for i in pool.waiting.indices where pool.waiting[i].promotion === self {
                    pool.waiting[i].forCurrent = isVisible
                }
                return pool.grantWaiters()
            }
            pool.resume(granted)
        }
    }

    /// Dispatch workers have no Swift task context. Check between blocking stages.
    public final class Cancellation: Sendable {
        fileprivate let flag = Mutex(false)
        public var isCancelled: Bool { flag.withLock { $0 } }
        public func check() throws {
            if isCancelled { throw CancellationError() }
        }
    }

    public func runCancellable<T: Sendable>(forCurrent: Bool, rank: Int, promotion: Promotion? = nil,
                                            _ work: @escaping @Sendable (Cancellation) throws -> T) async throws -> T {
        let cancellation = Cancellation()
        return try await withTaskCancellationHandler {
            try await run(forCurrent: forCurrent, rank: rank, promotion: promotion) {
                try cancellation.check()
                return try work(cancellation)
            }
        } onCancel: {
            cancellation.flag.withLock { $0 = true }
        }
    }

    /// Runs blocking `work` on a pool thread once a slot is free. `forCurrent` jobs may take any slot,
    /// others only the `slots - reserved` shared ones. Waiting jobs start current first, then by rank (lower first),
    /// then in arrival order.
    /// Cancelled while waiting → CancellationError without running; once started, work runs to completion.
    public func run<T: Sendable>(forCurrent: Bool, rank: Int, promotion: Promotion? = nil, _ work: @escaping @Sendable () throws -> T) async throws -> T {
        let forCurrent = try await acquire(forCurrent: forCurrent, rank: rank, promotion: forCurrent ? nil : promotion)
        // Cancelled between the grant and the start: hand the slot back, don't begin the work.
        if Task.isCancelled {
            release(forCurrent: forCurrent)
            throw CancellationError()
        }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            DispatchQueue.global(qos: forCurrent ? qos : Self.neighbourQoS(qos)).async {
                let result = Result { try work() }
                // Free the slot before the caller resumes, so a follow-up job sees it free.
                self.release(forCurrent: forCurrent)
                continuation.resume(with: result)
            }
        }
    }

    /// Takes a slot without running anything on it, for a pool used as an async limiter around work that runs
    /// elsewhere (the cache's one-progressive-full-decode-at-a-time gate). Same order and cancellation as `run`;
    /// every successful call must be paired with `releaseSlot(forCurrent:)` with the same `forCurrent`.
    func acquireSlot(forCurrent: Bool, rank: Int) async throws {
        _ = try await acquire(forCurrent: forCurrent, rank: rank, promotion: nil)
        if Task.isCancelled {
            release(forCurrent: forCurrent)
            throw CancellationError()
        }
    }

    func releaseSlot(forCurrent: Bool) { release(forCurrent: forCurrent) }

    /// The QoS a neighbour's work runs at: `.utility`, or `qos` if that is lower already.
    static func neighbourQoS(_ qos: DispatchQoS.QoSClass) -> DispatchQoS.QoSClass {
        qos.rawValue.rawValue < DispatchQoS.QoSClass.utility.rawValue.rawValue ? qos : .utility
    }

    /// Jobs it runs at once at most.
    var slotCount: Int { slots }

    // MARK: Test hooks

    var waitingCount: Int { lock.lock(); defer { lock.unlock() }; return waiting.count }
    var runningCount: Int { lock.lock(); defer { lock.unlock() }; return running }

    // MARK: Slots

    /// Returns once the caller holds a slot (counted in `running`), or throws CancellationError without one.
    private func acquire(forCurrent: Bool, rank: Int, promotion: Promotion?) async throws -> Bool {
        precondition(promotion == nil || promotion?.pool === self)
        let ticket = Ticket()
        let id: UInt64 = lock.withLock { defer { nextID += 1 }; return nextID }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Bool, Error>) in
                lock.lock()
                let forCurrent = forCurrent || promotion?.visible == true
                if ticket.cancelled {
                    // Cancelled before the entry existed: never enqueue.
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                } else if waiting.isEmpty && hasFreeSlot(forCurrent: forCurrent) {
                    take(forCurrent: forCurrent)
                    lock.unlock()
                    continuation.resume(returning: forCurrent)
                } else {
                    waiting.append(Waiter(id: id, forCurrent: forCurrent, promotion: promotion, rank: rank, continuation: continuation))
                    let granted = grantWaiters()
                    lock.unlock()
                    resume(granted)
                }
            }
        } onCancel: {
            lock.lock()
            ticket.cancelled = true
            let index = waiting.firstIndex { $0.id == id }
            let waiter = index.map { waiting.remove(at: $0) }
            lock.unlock()
            // Already granted (or running): not in the queue any more, nothing to undo.
            waiter?.continuation.resume(throwing: CancellationError())
        }
    }

    private func release(forCurrent: Bool) {
        lock.lock()
        running -= 1
        if !forCurrent { runningShared -= 1 }
        let granted = grantWaiters()
        lock.unlock()
        resume(granted)
    }

    private func resume(_ granted: [Waiter]) {
        for waiter in granted { waiter.continuation.resume(returning: waiter.forCurrent) }
    }

    // The helpers below require `lock` to be held.

    private func hasFreeSlot(forCurrent: Bool) -> Bool {
        running < slots && (forCurrent || runningShared < sharedSlots)
    }

    private func take(forCurrent: Bool) {
        running += 1
        if !forCurrent { runningShared += 1 }
    }

    /// Hands free slots to the best eligible waiters; the caller resumes the returned continuations
    /// after unlocking. A waiter blocked by the shared limit is skipped, not allowed to hold up
    /// a lower-priority waiter that is eligible (a current job behind a neighbour, say).
    private func grantWaiters() -> [Waiter] {
        var granted: [Waiter] = []
        while running < slots {
            var best: Int?
            for (i, w) in waiting.enumerated() where hasFreeSlot(forCurrent: w.forCurrent) {
                guard let b = best else { best = i; continue }
                let o = waiting[b]
                // Strictly better only: ties keep the earlier arrival (array order).
                if w.forCurrent != o.forCurrent ? w.forCurrent : w.rank < o.rank { best = i }
            }
            guard let i = best else { break }
            let w = waiting.remove(at: i)
            take(forCurrent: w.forCurrent)
            granted.append(w)
        }
        return granted
    }
}
