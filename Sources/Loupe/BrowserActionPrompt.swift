import AppKit

/// An actionable empty state, or a compact notice above a filtered grid.
@MainActor final class BrowserActionPrompt: NSView {
    private let action: () -> Void
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")

    init(title: String, detail: String = "", button: String, compact: Bool = false, action: @escaping () -> Void) {
        self.action = action
        super.init(frame: .zero)
        self.title.stringValue = title
        self.title.font = .systemFont(ofSize: compact ? 12 : 17, weight: .semibold)
        self.detail.stringValue = detail
        self.detail.textColor = .secondaryLabelColor
        self.detail.alignment = .center
        self.detail.isHidden = detail.isEmpty
        let button = NSButton(title: button, target: self, action: #selector(activate))
        button.bezelStyle = .rounded
        let stack = NSStackView(views: [self.title, self.detail, button])
        stack.orientation = compact ? .horizontal : .vertical
        stack.alignment = compact ? .centerY : .centerX
        stack.spacing = compact ? 10 : 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            stack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 7),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -7),
        ])
        if compact {
            wantsLayer = true
            layer?.cornerRadius = 8
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
                stack.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            ])
        }
    }

    required init?(coder: NSCoder) { nil }
    override var wantsUpdateLayer: Bool { layer != nil }
    override func updateLayer() { layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor }
    override func hitTest(_ point: NSPoint) -> NSView? {
        var candidate = super.hitTest(point)
        while let view = candidate, view !== self {
            if view is NSButton { return view }
            candidate = view.superview
        }
        return nil
    }

    @objc private func activate() { action() }
}
