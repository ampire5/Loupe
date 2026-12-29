import AppKit

/// A native Start page button. The parent controls selection and card geometry.
@MainActor
final class StartCard69: NSButton {
    private var heading = ""
    private var detail = ""
    private var glyph: NSImage?
    private var tint = NSColor.white
    private var recent = false
    private var pictures: [CGImage] = []
    private var hovering = false
    private var tracking: NSTrackingArea?

    var selected69 = false {
        didSet {
            guard oldValue != selected69 else { return }
            setAccessibilitySelected(selected69)
            needsDisplay = true
        }
    }
    var invoke: ((String) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        focusRingType = .none
        target = self
        action = #selector(open69)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) {
        fatalError("StartCard69 uses programmatic layout")
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private var folderArtwork = false
    func configure(title: String, detail: String, symbol: String, tint: NSColor, recent: Bool) {
        folderArtwork = symbol == "folder"
        self.heading = title
        self.detail = detail
        self.tint = tint
        self.recent = recent
        glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        pictures.removeAll()
        self.title = title
        toolTip = [title, detail].filter { !$0.isEmpty }.joined(separator: " · ")
        setAccessibilityLabel(title)
        setAccessibilityHelp(detail)
        needsDisplay = true
    }

    func setPictures(_ images: [CGImage]) {
        pictures = Array(images.prefix(3))
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    @objc private func open69() { invoke?("open") }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        window?.makeFirstResponder(self)
        guard recent else { super.mouseDown(with: event); return }
        let action: String
        if event.clickCount >= 2 {
            action = event.modifierFlags.contains(.command) ? "newTab" : "open"
        } else {
            action = "select"
        }
        invoke?(action)
    }

    override func otherMouseDown(with event: NSEvent) {
        if recent && isEnabled && event.buttonNumber == 2 { invoke?("newTab") }
        else { super.otherMouseDown(with: event) }
    }

    override func rightMouseDown(with event: NSEvent) {
        if recent && isEnabled { invoke?("menu") }
        else { super.rightMouseDown(with: event) }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 49, 76:
            if isEnabled { open69() }
        case 123...126:
            nextResponder?.keyDown(with: event)
        default:
            super.keyDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        open69()
        return true
    }

    override func becomeFirstResponder() -> Bool {
        needsDisplay = true
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        needsDisplay = true
        return super.resignFirstResponder()
    }

    override func draw(_ dirtyRect: NSRect) {
        let foreground = NSColor(white: 0.93, alpha: 1)
        let muted = NSColor(red: 0.65, green: 0.67, blue: 0.71, alpha: 1)
        let blue = NSColor(red: 0.58, green: 0.79, blue: 1, alpha: 1)
        let focused = window?.firstResponder === self && window?.isKeyWindow == true
        if recent {
            let cover = NSRect(x: 3, y: 3, width: max(0, bounds.width - 6), height: max(0, bounds.height - (Settings.shared.config.zenMode ? 6 : 40)))
            drawCover(cover)
            if selected69 || focused {
                let path = NSBezierPath(roundedRect: cover.insetBy(dx: -2, dy: -2), xRadius: 8, yRadius: 8)
                (selected69 ? blue : muted).setStroke()
                path.lineWidth = 2
                path.stroke()
            }
            guard !Settings.shared.config.zenMode else { return }
            drawText(heading, in: NSRect(x: 4, y: cover.maxY + 5, width: cover.width - 2, height: 16),
                     size: 12, weight: .semibold, color: selected69 || hovering ? blue : foreground)
            drawText(detail, in: NSRect(x: 4, y: cover.maxY + 21, width: cover.width - 2, height: 14),
                     size: 11, weight: .regular, color: muted)
        } else {
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7)
            NSColor(red: 0.133, green: 0.141, blue: 0.169, alpha: 1).setFill()
            path.fill()
            if hovering || isHighlighted {
                NSColor.white.withAlphaComponent(0.075).setFill()
                path.fill()
            }
            if focused {
                blue.setStroke()
                path.lineWidth = 2
                path.stroke()
            }
            drawGlyph(in: NSRect(x: 9, y: bounds.midY - 8.5, width: 17, height: 17))
            let top = bounds.midY - (detail.isEmpty ? 8 : 15)
            let width = max(0, bounds.width - 43)
            drawText(heading, in: NSRect(x: 35, y: top, width: width, height: 16),
                     size: 12, weight: .semibold, color: foreground)
            if !detail.isEmpty {
                drawText(detail, in: NSRect(x: 35, y: top + 16, width: width, height: 13),
                         size: 11, weight: .regular, color: muted)
            }
        }
    }

    private func drawCover(_ rect: NSRect) {
        guard rect.width > 0, rect.height > 0 else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7).addClip()
        NSColor(red: 0.149, green: 0.2, blue: 0.271, alpha: 1).setFill()
        rect.fill()
        guard !pictures.isEmpty else {
            drawGlyph(in: NSRect(x: rect.midX - 12.5, y: rect.midY - 12.5, width: 25, height: 25))
            return
        }
        if pictures.count == 1 {
            drawPicture(pictures[0], in: rect)
            return
        }
        let largeWidth = (rect.width - 2) * 2 / 3
        let smallX = rect.minX + largeWidth + 2
        let smallWidth = rect.maxX - smallX
        drawPicture(pictures[0], in: NSRect(x: rect.minX, y: rect.minY, width: largeWidth, height: rect.height))
        let smallHeight = pictures.count == 2 ? rect.height : (rect.height - 2) / 2
        drawPicture(pictures[1], in: NSRect(x: smallX, y: rect.minY, width: smallWidth, height: smallHeight))
        if pictures.count == 3 {
            drawPicture(pictures[2], in: NSRect(x: smallX, y: rect.minY + smallHeight + 2,
                                               width: smallWidth, height: smallHeight))
        }
    }

    private func drawPicture(_ picture: CGImage, in rect: NSRect) {
        guard rect.width > 0, rect.height > 0 else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect: rect).addClip()
        let scale = pictures.count == 1 && folderArtwork
            ? min(rect.width / CGFloat(picture.width), rect.height / CGFloat(picture.height))
            : max(rect.width / CGFloat(picture.width), rect.height / CGFloat(picture.height))
        let width = CGFloat(picture.width) * scale
        let height = CGFloat(picture.height) * scale
        let image = NSImage(cgImage: picture, size: NSSize(width: picture.width, height: picture.height))
        image.draw(in: NSRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private func drawGlyph(in rect: NSRect) {
        guard let glyph else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let size = glyph.size
        let scale = min(rect.width / max(size.width, 1), rect.height / max(size.height, 1))
        let target = NSRect(x: rect.midX - size.width * scale / 2, y: rect.midY - size.height * scale / 2,
                            width: size.width * scale, height: size.height * scale)
        if let colored = glyph.withSymbolConfiguration(.init(hierarchicalColor: tint)) {
            colored.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    private func drawText(_ value: String, in rect: NSRect, size: CGFloat, weight: NSFont.Weight, color: NSColor) {
        guard rect.width > 0 else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        (value as NSString).draw(in: rect, withAttributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color,
            .paragraphStyle: style
        ])
    }
}
