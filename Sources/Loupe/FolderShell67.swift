import AppKit
import HomeScreenKit

/// The mount belongs to the window. The sidebar stays mounted across folder and document changes.
@MainActor final class FolderShell67: NSView {
    static let enabled = Bundle.main.object(forInfoDictionaryKey: "LoupeNativeFolderShell") as? Bool == true
    override var isFlipped: Bool { true }

    final class Viewport: NSView {
        override var isFlipped: Bool { true }
    }
    let viewport = Viewport()
    private let empty = NSTextField(wrappingLabelWithString: "")
    private weak var document: NSView?
    private(set) var chrome: FolderChrome67?
    private(set) var local = false
    private var pinned = true
    private(set) var panel: HomeSidebar?
    private var edge: SidebarEdge68?
    private var sidebarActive = false
    private var preferredWidth: CGFloat = 264
    private var previousBounds = CGRect.null
    var changed: (() -> Void)?

    func configureWidth(_ width: CGFloat) {
        preferredWidth = min(440, max(188, width))
        needsLayout = true
    }

    func attach(_ view: NSView, width: CGFloat) {
        document = view
        configureWidth(width)
        view.translatesAutoresizingMaskIntoConstraints = true
        view.autoresizingMask = []
        view.frame = bounds
        addSubview(view, positioned: .below, relativeTo: edge)
    }

    private(set) var collectionHeader = false
    func configure(local: Bool, pinned: Bool, collection: Bool = false) {
        guard local != self.local || pinned != self.pinned || collectionHeader != collection else { return }
        if (local || collection) && chrome == nil {
            let controls = FolderChrome67()
            chrome = controls
            controls.onHeightChange = { [weak self] in self?.needsLayout = true }
            for view in [controls.header, viewport, controls.footer] {
                view.translatesAutoresizingMaskIntoConstraints = true
                addSubview(view, positioned: .below, relativeTo: document)
            }
            empty.textColor = .secondaryLabelColor
            empty.alignment = .center
            empty.font = .systemFont(ofSize: 14)
            empty.isHidden = true
            viewport.addSubview(empty)
        }
        self.local = local
        self.pinned = pinned
        collectionHeader = collection
        chrome?.header.isHidden = !local && !collection
        chrome?.footer.isHidden = !local
        viewport.isHidden = !local
        previousBounds = .null
        needsLayout = true
    }

    private(set) var startPage: NativeStart69?
    func showStart(_ visible: Bool) {
        if visible && startPage == nil {
            let page = NativeStart69(frame: .zero)
            startPage = page
            addSubview(page, positioned: .below, relativeTo: edge)
        }
        startPage?.isHidden = !visible
        needsLayout = true
    }

    func installSidebar(_ panel: HomeSidebar) {
        self.panel = panel
        let edge = SidebarEdge68(panel: panel)
        self.edge = edge
        edge.keepOpen = { [weak panel] in panel?.hasSearchFocus == true }
        edge.onResize = { [weak self] width, commit in
            guard let self, width.isFinite else { return }
            preferredWidth = min(440, max(188, width))
            needsLayout = true
            if commit {
                Settings.shared.saveAsDefault(["home-sidebar-width": String(Int(preferredWidth.rounded()))])
            }
        }
        addSubview(edge, positioned: .above, relativeTo: nil)
        panel.suspendPresentation()
        needsLayout = true
    }

    func revealSidebar() { edge?.reveal() }

    func setSidebarActive(_ active: Bool) {
        guard sidebarActive != active else { return }
        sidebarActive = active
        if active { panel?.resumePresentation() }
        else {
            panel?.suspendPresentation()
            edge?.stop()
        }
        needsLayout = true
    }

    func apply(_ snapshot: [String: Any]) {
        chrome?.apply(snapshot: snapshot)
        empty.isHidden = (snapshot["total"] as? Int ?? 0) != 0
        if !empty.isHidden {
            empty.stringValue = snapshot["failureReason"] as? String ??
                (snapshot["waiting"] as? Bool == true ? "Loading…" : snapshot["emptyHint"] as? String ?? "No files")
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard Self.enabled else { return }
        let width = min(preferredWidth, floor(bounds.width * 0.65))
        let inset = pinned ? width : 0
        edge?.update(in: self, pinned: pinned, width: width, enabled: sidebarActive)
        guard local, let chrome else {
            let height = collectionHeader ? min(bounds.height, chrome?.headerHeight ?? 0) : 0
            if collectionHeader { chrome?.header.frame = CGRect(x: inset, y: 0, width: bounds.width - inset, height: height) }
            let content = CGRect(x: inset, y: height, width: bounds.width - inset, height: bounds.height - height)
            if let startPage, !startPage.isHidden {
                if startPage.frame != content { startPage.frame = content }
            } else if let document, document.frame != content { document.frame = content }
            return
        }
        let available = max(0, bounds.width - inset)
        if chrome.header.frame.width != available {
            chrome.header.setFrameSize(NSSize(width: available, height: chrome.headerHeight))
            chrome.header.layoutSubtreeIfNeeded()
        }
        let top = min(bounds.height, chrome.headerHeight)
        let bottom = min(bounds.height - top, chrome.footerHeight)
        chrome.header.frame = CGRect(x: inset, y: 0, width: available, height: top)
        chrome.footer.frame = CGRect(x: inset, y: bounds.height-bottom, width: available, height: bottom)
        viewport.frame = CGRect(x: inset, y: top, width: available, height: bounds.height-top-bottom)
        empty.frame = CGRect(x: 12, y: max(0, viewport.bounds.midY-25), width: max(0, available-24), height: 50)
        if viewport.frame != previousBounds {
            previousBounds = viewport.frame
            changed?()
        }
    }
}
