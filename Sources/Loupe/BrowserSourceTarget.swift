import AppKit
import HomeScreenKit
import HomeScreenModel

/// The browser state, card delivery and presentation actions needed by Loupe's sources.
@MainActor protocol BrowserSourceTarget: AnyObject {
    var location: BrowserLocation { get }
    var includesSubfolders: Bool { get }
    var filterText: String { get }
    var selectedEntry: BrowserEntry? { get }
    var selectedEntries: [BrowserEntry] { get }
    var lastOpenedID: String? { get set }
    var isSourceHidden: Bool { get }
    var window: NSWindow? { get }
    var liveIDs: [String] { get }
    var visibleIDs: [String] { get }
    var slotWidth: CGFloat { get }
    var coverWidth: CGFloat { get }
    var folderCoverAspect: CGFloat { get }
    var shownStyle: CardStyle { get }

    func setImage(_ image: CGImage?, for id: String)
    func setFacts(_ facts: [String: FileFacts])
    func setSummary(_ summary: CardSummary?, for id: String)
    func setPhotoMarks(unseen: Set<String>, paired: Set<String>)
    func setLastViewed(_ dates: [URL: Date])
    func stopWaiting(for ids: [String])
    func resumeWaiting(for ids: [String])

    func navigate(_ location: BrowserLocation, selecting: String?)
    func reload()
    func beginRename()
    func showToast(_ message: String, for seconds: TimeInterval)
}

extension BrowserSourceTarget {
    func showToast(_ message: String) { showToast(message, for: 3) }
}

extension HomeBrowserView: BrowserSourceTarget {
    var isSourceHidden: Bool { isHiddenOrHasHiddenAncestor }

    func navigate(_ location: BrowserLocation, selecting: String?) { show(location, selecting: selecting) }
}

/// A source attachment for a tab whose listing and viewport are managed by its host.
@MainActor final class BrowserTabSourceTarget: BrowserSourceTarget {
    let tab: BrowserTab
    weak var window: NSWindow?
    var includesSubfolders = false
    var folderCoverAspect: CGFloat = 1
    var shownStyle: CardStyle = .posters
    var onImage: ((String, CGImage?) -> Void)?
    /// A nil ID asks the renderer to refresh its resident cards.
    var onCardChange: ((String?) -> Void)?
    var onNavigate: ((BrowserLocation, String?) -> Void)?
    var onReload: (() -> Void)?
    var onRename: (() -> Void)?
    var onToast: ((String, TimeInterval) -> Void)?

    init(tab: BrowserTab) { self.tab = tab }

    var location: BrowserLocation { tab.collection.location }
    var filterText: String { tab.collection.filter.text }
    var selectedEntry: BrowserEntry? {
        guard let id = tab.collection.selection.primaryID,
              let index = tab.collection.index(of: id), index >= tab.collection.visibleStart else { return nil }
        return tab.cards.entry(id, in: tab.collection)
    }
    var selectedEntries: [BrowserEntry] { tab.collection.visibleSelection }
    var lastOpenedID: String? {
        get { tab.cards.lastOpenedID }
        set {
            let previous = tab.cards.lastOpenedID
            guard newValue != previous else { return }
            tab.cards.lastOpenedID = newValue
            if let previous { patch(previous) }
            if let newValue { patch(newValue) }
        }
    }
    var isSourceHidden: Bool { tab.phase != .visible }
    var liveIDs: [String] { tab.images.request.ids }
    var visibleIDs: [String] { tab.images.visibleIDs }
    var slotWidth: CGFloat { tab.images.request.width }
    var coverWidth: CGFloat { tab.images.request.coverWidth }

    func setImage(_ image: CGImage?, for id: String) {
        guard !isSourceHidden, tab.images.contains(id) else { return }
        onImage?(id, image)
    }

    func setFacts(_ facts: [String: FileFacts]) {
        guard !facts.isEmpty, tab.phase != .closed else { return }
        tab.cards.setFacts(facts)
        for id in liveIDs where facts[id] != nil { patch(id) }
    }

    func setSummary(_ summary: CardSummary?, for id: String) {
        guard tab.phase != .closed, tab.collection.index(of: id) != nil else { return }
        tab.cards.setSummary(summary, for: id, in: tab.collection)
        patch(id)
    }

    func setPhotoMarks(unseen: Set<String>, paired: Set<String>) {
        guard tab.phase != .closed else { return }
        tab.cards.setPhotoMarks(unseen: unseen, paired: paired)
        if !isSourceHidden { onCardChange?(nil) }
    }

    func setLastViewed(_ dates: [URL: Date]) {
        guard tab.phase != .closed else { return }
        for (url, date) in dates {
            for id in tab.collection.updateLastViewed(date, for: url) { patch(id) }
        }
    }

    // Waiting animation is a native card effect.
    func stopWaiting(for ids: [String]) {}
    func resumeWaiting(for ids: [String]) {}

    private func patch(_ id: String) {
        guard !isSourceHidden, tab.images.contains(id) else { return }
        onCardChange?(id)
    }

    func navigate(_ location: BrowserLocation, selecting: String?) { onNavigate?(location, selecting) }
    func reload() { onReload?() }
    func beginRename() { onRename?() }
    func showToast(_ message: String, for seconds: TimeInterval) { onToast?(message, seconds) }
}
