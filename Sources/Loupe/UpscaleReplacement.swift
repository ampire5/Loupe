import AppKit
import LoupeCore

@MainActor final class UpscaleReplacement {
    static let shared = UpscaleReplacement()

    private weak var confirmationWindow: NSWindow?
    private var active: ReplacementPanel?
    private var panels: [ReplacementPanel] = []

    private func available(in window: NSWindow) -> Bool {
        if let active {
            active.window.makeKeyAndOrderFront(nil)
            return false
        }
        if let confirmationWindow {
            confirmationWindow.makeKeyAndOrderFront(nil)
            return false
        }
        return window.attachedSheet == nil
    }

    func confirmFolder(_ folder: URL, in window: NSWindow) {
        guard available(in: window) else { return }
        confirmationWindow = window
        Task { [weak window] in
            let found = await Task.detached(priority: .utility) {
                Result {
                    let entries = try BrowserListingSource.full(folder, archives: false)
                    return entries.compactMap { entry -> SavedUpscale? in
                        guard entry.isFile, entry.badge == SavedUpscale.badge, let date = entry.date, let size = entry.size
                        else { return nil }
                        let copy = SavedUpscale(source: entry.url, stamp: .init(modified: date, size: Int(size)))
                        return copy.replacementType == nil ? nil : copy
                    }
                }
            }.value
            guard let window else { return }
            confirmationWindow = nil
            guard window.isVisible, window.attachedSheet == nil else { return }
            switch found {
            case .failure(let error):
                report("Couldn’t Read the Folder", details: error.localizedDescription, in: window)
            case .success(let copies) where copies.isEmpty:
                report("No Originals to Replace", details: "This folder has no JPEG or PNG photos with a saved upscale.", in: window)
            case .success(let copies):
                confirm(copies, in: window, folder: folder)
            }
        }
    }

    func confirm(_ copies: [SavedUpscale], in window: NSWindow, folder: URL? = nil) {
        guard let first = copies.first, available(in: window) else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        if let folder {
            alert.messageText = "Replace \(copies.count) Originals?"
            alert.informativeText = "Loupe will replace the JPEG and PNG photos with saved upscales in “\(folder.lastPathComponent)”. Subfolders are excluded. A backup of every original will be kept in the hidden .loupe-upscales/Originals folder."
        } else {
            alert.messageText = "Replace Original?"
            alert.informativeText = "“\(first.source.lastPathComponent)” will be replaced by its saved upscale. A backup of the original will be kept in the hidden .loupe-upscales/Originals folder."
        }
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
        alert.addButton(withTitle: "Replace").hasDestructiveAction = true
        confirmationWindow = window
        alert.beginSheetModal(for: window) { [self, weak window] response in
            self.confirmationWindow = nil
            guard response == .alertSecondButtonReturn, let window else { return }
            let panel = ReplacementPanel(folder: first.source.deletingLastPathComponent(), beside: window)
            self.panels.append(panel)
            panel.onClose = { [weak self, weak panel] in self?.panels.removeAll { $0 === panel } }
            panel.onContinue = { [weak self, weak panel] remaining in
                guard let self, let panel, self.available(in: panel.window) else { return }
                self.run(remaining, panel: panel)
            }
            panel.onRetry = { [weak self, weak panel] failed in
                guard let self, let panel, self.available(in: panel.window) else { return }
                self.run(failed, panel: panel, retry: true)
            }
            panel.onRestore = { [weak self, weak panel] replacements in
                guard let self, let panel else { return }
                self.confirmRestore(replacements, in: panel)
            }
            self.run(copies, panel: panel)
        }
    }

    private func run(_ copies: [SavedUpscale], panel: ReplacementPanel, retry: Bool = false) {
        if !retry { panel.pending = copies[...] }
        process(copies, verb: "Replacing", panel: panel, operation: { try $0.replaceOriginal() }) {
            copy, result in panel.recordReplacement(result, for: copy, retry: retry)
        }
    }

    private func confirmRestore(_ copies: [SavedUpscale.Replacement], in panel: ReplacementPanel) {
        guard !copies.isEmpty, available(in: panel.window) else { return }
        let alert = NSAlert()
        alert.messageText = copies.count == 1 ? "Restore Original?" : "Restore \(copies.count) Originals?"
        alert.informativeText = "The backups will be restored to their original paths. Loupe keeps the backups and skips files that have changed since replacement."
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
        alert.addButton(withTitle: "Restore")
        confirmationWindow = panel.window
        alert.beginSheetModal(for: panel.window) { [weak self, weak panel] response in
            guard let self else { return }
            self.confirmationWindow = nil
            guard response == .alertSecondButtonReturn, let panel else { return }
            self.process(copies, verb: "Restoring", panel: panel, operation: { try $0.restore() }) {
                copy, result in panel.recordRestore(result, for: copy)
            }
        }
    }

    private func process<Item: Sendable, Output: Sendable>(
        _ files: [Item], verb: String, panel: ReplacementPanel,
        operation: @escaping @Sendable (Item) throws -> Output,
        record: @escaping (Item, Result<Output, Error>) -> Void
    ) {
        active = panel
        panel.begin(verb: verb, total: files.count)
        Task {
            for (index, file) in files.enumerated() {
                guard !panel.stopRequested else { break }
                let result = await Task.detached(priority: .utility) {
                    Result { try autoreleasepool { try operation(file) } }
                }.value
                record(file, result)
                panel.showProgress(processed: index + 1, total: files.count)
            }
            active = nil
            panel.finish()
        }
    }

    private func report(_ title: String, details: String, in window: NSWindow) {
        guard window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = details
        alert.beginSheetModal(for: window)
    }
}

/// The operation and its results stay reachable even if the originating viewer closes.
@MainActor final class ReplacementPanel: NSObject {
    let window = NSPanel(contentRect: .init(x: 0, y: 0, width: 560, height: 150),
                         styleMask: [.titled], backing: .buffered, defer: false)
    private(set) var stopRequested = false
    var onClose: (() -> Void)?
    var onContinue: (([SavedUpscale]) -> Void)?
    var onRetry: (([SavedUpscale]) -> Void)?
    var onRestore: (([SavedUpscale.Replacement]) -> Void)?
    var pending: ArraySlice<SavedUpscale> = []
    private let status = NSTextField(labelWithString: "")
    private let progress = NSProgressIndicator()
    private let actions = NSStackView()
    private let details = NSScrollView()
    private let detailText = NSTextView()
    private var failures: [SavedUpscale: String] = [:]
    private var restorables: [URL: SavedUpscale.Replacement] = [:]
    private var restoreFailures: [URL: String] = [:]
    private var firstBackup: URL?
    private var replaced = 0
    private var restored = 0
    private var verb = ""

    init(folder: URL, beside parent: NSWindow) {
        super.init()
        window.title = "Replace Originals — \(folder.lastPathComponent)"
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        progress.isIndeterminate = false
        progress.setAccessibilityLabel("Files processed")
        details.hasVerticalScroller = true
        details.borderType = .bezelBorder
        detailText.isVerticallyResizable = true
        detailText.isEditable = false
        detailText.autoresizingMask = [.width]
        detailText.textContainer?.widthTracksTextView = true
        details.documentView = detailText
        details.isHidden = true
        actions.orientation = .horizontal
        let stack = NSStackView(views: [status, progress, details, actions])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = window.contentView!
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            progress.widthAnchor.constraint(equalTo: stack.widthAnchor),
            details.widthAnchor.constraint(equalTo: stack.widthAnchor),
            details.heightAnchor.constraint(equalToConstant: 140)
        ])
        window.setFrameTopLeftPoint(NSPoint(x: parent.frame.midX - window.frame.width / 2, y: parent.frame.midY + 85))
    }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        actions.addArrangedSubview(button)
        return button
    }

    private func clearButtons() {
        for view in actions.arrangedSubviews { view.removeFromSuperview() }
    }

    func begin(verb: String, total: Int) {
        self.verb = verb
        detailText.string = ""
        details.isHidden = true
        window.setContentSize(.init(width: 560, height: 140))
        stopRequested = false
        progress.maxValue = Double(total)
        progress.isHidden = false
        showProgress(processed: 0, total: total)
        clearButtons()
        _ = button("Stop After Current File", #selector(stop(_:)))
        window.makeKeyAndOrderFront(nil)
    }

    func showProgress(processed: Int, total: Int) {
        progress.doubleValue = Double(processed)
        status.stringValue = "\(verb) · \(processed) of \(total)"
    }

    func recordReplacement(_ result: Result<SavedUpscale.Replacement, Error>, for copy: SavedUpscale, retry: Bool) {
        if !retry { pending = pending.dropFirst() }
        switch result {
        case .success(let replacement):
            if firstBackup == nil { firstBackup = replacement.backup }
            restorables[replacement.source] = replacement
            failures[copy] = nil
            replaced += 1
        case .failure(let error):
            failures[copy] = error.localizedDescription
        }
    }

    func recordRestore(_ result: Result<Void, Error>, for replacement: SavedUpscale.Replacement) {
        switch result {
        case .success:
            restorables[replacement.source] = nil
            restoreFailures[replacement.source] = nil
            restored += 1
        case .failure(let error):
            restoreFailures[replacement.source] = error.localizedDescription
        }
    }

    func finish() {
        progress.isHidden = true
        var summary = [replaced == 1 ? "Replaced 1 original" : "Replaced \(replaced) originals"]
        if restored > 0 { summary.append("\(restored) restored") }
        if !failures.isEmpty { summary.append("\(failures.count) failed") }
        if !restoreFailures.isEmpty { summary.append("\(restoreFailures.count) could not be restored") }
        if !pending.isEmpty { summary.append("\(pending.count) remaining") }
        status.stringValue = summary.joined(separator: " · ")
        clearButtons()
        if !pending.isEmpty { _ = button("Continue Remaining", #selector(resume)) }
        if !failures.isEmpty { _ = button("Retry Failed", #selector(retry)) }
        if !failures.isEmpty || !restoreFailures.isEmpty {
            _ = button("Show Errors", #selector(toggleDetails(_:)))
        }
        if firstBackup != nil {
            let backups = NSPopUpButton(frame: .zero, pullsDown: true)
            backups.addItem(withTitle: "Backups")
            if !restorables.isEmpty {
                let title = restorables.count == 1 ? "Restore Original…" : "Restore Originals…"
                let item = NSMenuItem(title: title, action: #selector(restore), keyEquivalent: "")
                item.target = self
                backups.menu?.addItem(item)
            }
            let reveal = NSMenuItem(title: "Show Backups in Finder", action: #selector(reveal), keyEquivalent: "")
            reveal.target = self
            backups.menu?.addItem(reveal)
            actions.addArrangedSubview(backups)
        }
        button("Done", #selector(done)).keyEquivalent = "\r"
    }

    @objc private func stop(_ sender: NSButton) {
        stopRequested = true
        sender.title = "Stopping…"
        sender.isEnabled = false
    }

    @objc private func toggleDetails(_ sender: NSButton) {
        let expand = details.isHidden
        if expand && detailText.string.isEmpty {
            let replacementErrors = failures.map { "\($0.key.source.lastPathComponent) — \($0.value)" }
            let restorationErrors = restoreFailures.map { "Restore \($0.key.lastPathComponent) — \($0.value)" }
            detailText.string = (replacementErrors + restorationErrors).sorted().joined(separator: "\n")
        }
        details.isHidden = !expand
        window.setContentSize(.init(width: 560, height: expand ? 270 : 140))
        sender.title = expand ? "Hide Errors" : "Show Errors"
    }

    @objc private func reveal() {
        guard let firstBackup else { return }
        if replaced == 1 {
            NSWorkspace.shared.activateFileViewerSelecting([firstBackup])
        } else {
            NSWorkspace.shared.open(firstBackup.deletingLastPathComponent())
        }
    }

    @objc private func resume() { onContinue?(Array(pending)) }
    @objc private func retry() { onRetry?(failures.keys.sorted { $0.source.path < $1.source.path }) }
    @objc private func restore() { onRestore?(restorables.values.sorted { $0.source.path < $1.source.path }) }

    @objc private func done() {
        window.close()
        onClose?()
    }
}
