/// Window registrations are complete snapshots. While a slow folder is being
/// registered, only the newest pending snapshot (including close) is relevant.
@MainActor final class ViewerThumbnailQueue {
    typealias Work = @MainActor () async -> Void
    private var ready: Task<Void,Never>?
    private var latest: Work?
    private(set) var registration:Task<Void,Never>?
    private(set) var busy = false
    var onDrain: (@MainActor () -> Void)?

    init(ready: Task<Void,Never>?) { self.ready = ready }

    func submit(_ work: @escaping Work) {
        latest = work
        guard !busy else { return }
        busy = true
        // The queue outlives its window just long enough to unregister it.
        registration = Task {
            await ready?.value
            ready = nil
            while let next = latest {
                latest = nil
                await next()
            }
            registration = nil
            busy = false
            onDrain?()
        }
    }
}
