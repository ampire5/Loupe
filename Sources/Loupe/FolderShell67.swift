import AppKit

/// The mount belongs to the window. Only the left column is a web document in folder mode.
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
    private var peeking = false
    private var preferredWidth: CGFloat = 264
    private var previousBounds = CGRect.null
    var changed: (() -> Void)?

    func attach(_ view: NSView, width: CGFloat) {
        document = view
        preferredWidth = min(440, max(188, width))
        view.translatesAutoresizingMaskIntoConstraints = true
        view.autoresizingMask = []
        view.frame = bounds
        addSubview(view)
    }

    func configure(local: Bool, pinned: Bool) {
        guard local != self.local || pinned != self.pinned else { return }
        if local && chrome == nil {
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
        peeking = false
        chrome?.header.isHidden = !local
        chrome?.footer.isHidden = !local
        viewport.isHidden = !local
        previousBounds = .null
        needsLayout = true
    }

    func sidebar(width: CGFloat, peek: Bool) {
        guard width.isFinite else { return }
        preferredWidth = min(440, max(188, width))
        peeking = !pinned && peek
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
        guard Self.enabled, let document else { return }
        guard local, let chrome else {
            if document.frame != bounds { document.frame = bounds }
            return
        }
        let width = min(preferredWidth, floor(bounds.width * 0.65))
        let inset = pinned ? width : 0
        let panelWidth = pinned ? width : peeking ? min(bounds.width, width + 10) : min(3, bounds.width)
        let side = CGRect(x: 0, y: 0, width: panelWidth, height: bounds.height)
        if document.frame != side { document.frame = side }
        let available = max(0, bounds.width - inset)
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
