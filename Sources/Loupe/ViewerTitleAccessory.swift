import AppKit

/// AppKit owns the entire header, including its fullscreen reveal animation.
@MainActor final class ViewerTitleAccessory: NSTitlebarAccessoryViewController {
    private final class Mount: NSView {
        var height: CGFloat = 0
        override var intrinsicContentSize: NSSize { .init(width: NSView.noIntrinsicMetric, height: height) }
    }
    private let mount = Mount()
    private weak var panel: ViewerCommandPanel?

    override func loadView() {
        mount.autoresizingMask = [.width]
        view = mount
    }

    func install(_ row: ViewerCommandPanel, in window: NSWindow) {
        guard panel !== row else { return }
        panel = row
        layoutAttribute = .bottom
        view.frame = NSRect(x: 0, y: 0, width: window.frame.width, height: row.totalHeight)
        mount.height = row.totalHeight
        mount.addSubview(row)
        NSLayoutConstraint.activate([row.topAnchor.constraint(equalTo: mount.topAnchor),
                                     row.leadingAnchor.constraint(equalTo: mount.leadingAnchor),
                                     row.trailingAnchor.constraint(equalTo: mount.trailingAnchor)])
        window.addTitlebarAccessoryViewController(self)
    }

    func sync(pinned: Bool) {
        guard let panel else { return }
        let height = panel.totalHeight
        if mount.height != height || mount.frame.height != height {
            mount.height = height
            mount.invalidateIntrinsicContentSize()
            mount.setFrameSize(NSSize(width: mount.frame.width, height: height))
        }
        let minimum = pinned && panel.shown ? height : 0
        if fullScreenMinHeight != minimum { fullScreenMinHeight = minimum }
        if isHidden == panel.shown { isHidden = !panel.shown }
    }

    func uninstall() {
        panel?.removeFromSuperview()
        panel = nil
        removeFromParent()
    }
}
