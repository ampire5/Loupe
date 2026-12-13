import AppKit

/// The selected Recent item's full progress, kept separate from the card's compact subtitle.
@MainActor final class RecentResumeDetails: NSBox {
    private let label = NSTextField(labelWithString: "")
    private lazy var height = heightAnchor.constraint(equalToConstant: 0)

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        boxType = .custom
        borderType = .noBorder
        fillColor = .windowBackgroundColor
        contentViewMargins = .zero
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .preferredFont(forTextStyle: .caption1)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        identifier = NSUserInterfaceItemIdentifier("RecentResumeDetails")
        guard let contentView else { return }
        contentView.addSubview(label)
        NSLayoutConstraint.activate([
            height, label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12),
            label.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    #if DEBUG
    var benchLine: String? { isHidden ? nil : label.stringValue }
    #endif

    func show(_ line: String?) {
        let text = line ?? ""
        guard label.stringValue != text else { return }
        label.stringValue = text
        label.toolTip = text.isEmpty ? nil : text
        isHidden = text.isEmpty
        height.constant = text.isEmpty ? 0 : 25
    }
}
