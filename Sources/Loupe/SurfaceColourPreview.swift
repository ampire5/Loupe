import Foundation

/// A control surface can hold the photo's uncorrected colour only while it
/// renews the token of the same visible photo. No folder setting is changed.
@MainActor final class SurfaceColourPreview {
    private let render: (Bool) -> Void
    private let lifetime: Duration
    private var expiry: Task<Void, Never>?
    private var deadline: ContinuousClock.Instant?
    private var photo: URL?
    private(set) var token = ""
    var active: Bool { expiry != nil }

    init(lifetime: Duration = .milliseconds(1200), render: @escaping (Bool) -> Void) {
        self.lifetime = lifetime
        self.render = render
    }

    func invalidateIfChanged(_ current: URL?) {
        if photo != nil, photo != current { cancel() }
    }

    func cancel() {
        deadline = nil
        photo = nil
        token = ""
        if let expiry {
            expiry.cancel()
            self.expiry = nil
            render(false)
        }
    }

    func receive(_ request: String, current: URL?) {
        // Input can reach the main actor before a delayed expiry task.
        if let deadline, ContinuousClock.now >= deadline { cancel() }
        invalidateIfChanged(current)
        guard let current else { return }
        if request == "colourAfter:" + token, !token.isEmpty { cancel() }
        if photo == nil {
            photo = current
            token = UUID().uuidString
        }
        guard request == "colourBefore:" + token else { return }
        let starting = !active
        expiry?.cancel()
        let end = ContinuousClock.now + lifetime
        deadline = end
        expiry = Task { [weak self] in
            do { try await Task.sleep(until: end, clock: .continuous) } catch { return }
            guard !Task.isCancelled, self?.deadline == end else { return }
            self?.cancel()
        }
        if starting { render(true) }
    }
}
