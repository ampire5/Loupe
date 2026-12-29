import AppKit
import LoupeCore

@MainActor final class CatalogMaintenanceWindow {
    private var job: Task<Void, Never>?
    var running: Bool { job != nil }

    func run(store: ThumbnailStore, window: NSWindow) {
        guard !running, window.attachedSheet == nil else { return }
        job = Task {
            defer { job = nil }
            do {
                let review = try await stage("Checking catalog…", window: window) { progress in
                    try await store.reviewCatalog(progress: progress)
                }
                let confirm = NSAlert()
                confirm.messageText = "Catalog check complete"
                confirm.informativeText = """
                    Folders checked or skipped   \(review.folders.formatted())
                    Files checked   \(review.checked.formatted())
                    Missing   \(review.missing.formatted())
                    Unverified and kept   \(review.skipped.formatted())
                    Offline   \(review.offline.formatted())
                    Timed out or busy   \(review.timedOut.formatted())
                    Unreadable or uncertain   \(review.unreadable.formatted())

                    Optimization keeps all records. Removing missing items also clears their cached previews and labels after a second check. Original files are never changed.
                    """
                confirm.addButton(withTitle: "Optimize Only")
                confirm.addButton(withTitle: "Cancel")
                if review.missing > 0 {
                    confirm.addButton(withTitle: "Remove Missing & Optimize").hasDestructiveAction = true
                }
                let choice = await confirm.beginSheetModal(for: window)
                let remove = choice == .alertThirdButtonReturn && review.missing > 0
                guard remove || choice == .alertFirstButtonReturn else { return }
                let removed = try await stage(remove ? "Rechecking and removing missing records…" : "Optimizing catalog…",
                                              window: window) { progress in
                    try await store.applyCatalogReview(review, remove: remove, progress: progress)
                }
                let done = NSAlert()
                done.messageText = "Catalog optimized"
                done.informativeText = remove
                    ? "Removed \(removed.formatted()) records. Kept \((review.missing - removed).formatted()) candidates after rechecking."
                    : "All records were kept."
                await done.beginSheetModal(for: window)
            } catch is CancellationError {
                if !Task.isCancelled && window.isVisible {
                    let alert = NSAlert()
                    alert.messageText = "The catalog changed. Run the check again."
                    await alert.beginSheetModal(for: window)
                }
            } catch {
                if !Task.isCancelled && window.isVisible { await NSAlert(error: error).beginSheetModal(for: window) }
            }
        }
    }

    private func stage<T: Sendable>(_ title: String, window: NSWindow,
        perform: (@escaping MaintenanceProgress) async throws -> T) async throws -> T {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "Stopping leaves completed batches in place."
        let bar = NSProgressIndicator(frame: NSRect(x: 0, y: 0, width: 320, height: 16))
        bar.isIndeterminate = false
        alert.accessoryView = bar
        alert.addButton(withTitle: "Stop")
        alert.beginSheetModal(for: window) { [weak self] result in
            if result == .alertFirstButtonReturn { self?.job?.cancel() }
        }
        defer {
            if alert.window.sheetParent === window { window.endSheet(alert.window, returnCode: .stop) }
        }
        let result = try await perform { @MainActor current, total in
            bar.maxValue = Double(total)
            bar.doubleValue = Double(current)
        }
        try Task.checkCancellation()
        return result
    }
}
