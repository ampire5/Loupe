import Foundation

/// A registration belongs to a listing, independently of how often visible
/// indices change during the store call. Each consumer can leave immediately.
@MainActor final class ViewerThumbnailQueue {
    @MainActor final class Registration {
        let listingID:UUID
        private var result:Bool?
        private var waiters = [UUID:CheckedContinuation<Bool,Never>]()
        var waiting:Int { waiters.count }

        init(_ listingID:UUID) { self.listingID = listingID }

        func wait() async -> Bool {
            guard !Task.isCancelled else { return false }
            if let result { return result }
            let id = UUID()
            return await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if Task.isCancelled { continuation.resume(returning:false) }
                    else if let result { continuation.resume(returning:result) }
                    else { waiters[id] = continuation }
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.waiters.removeValue(forKey:id)?.resume(returning:false)
                }
            }
        }

        fileprivate func finish(_ ready:Bool) {
            guard result == nil else { return }
            result = ready
            for waiter in waiters.values { waiter.resume(returning:ready) }
            waiters.removeAll()
        }
    }

    typealias Work = @MainActor () async -> Void
    private var ready: Task<Void,Never>?
    private var latest: Work?
    private(set) var registration:Registration?
    private(set) var busy = false
    var onDrain: (@MainActor () -> Void)?

    init(ready: Task<Void,Never>?) { self.ready = ready }

    func submit(listingID:UUID? = nil,_ work: @escaping Work) {
        if registration?.listingID != listingID {
            registration?.finish(false)
            registration = listingID.map(Registration.init)
        }
        latest = work
        guard !busy else { return }
        busy = true
        // The queue outlives its window just long enough to unregister it.
        Task {
            await ready?.value
            ready = nil
            while let next = latest {
                latest = nil
                let pending = registration
                await next()
                pending?.finish(true)
            }
            busy = false
            onDrain?()
        }
    }
}
