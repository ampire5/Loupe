import AppKit
import HomeScreenKit

/// AppKit owns hit testing, drag, tab selection, close controls and the accessible tab title.
/// Keep one tiny raster per tab. Sources are already displayed grid or strip pictures.
@MainActor final class CompactTabPreview: NSView {
    private static let size = NSSize(width: 32, height: 18)
    private var symbol = "folder"
    private var identity: String?
    private weak var original: CGImage?
    private var pending: CGImage?
    private var conversion: Task<Void, Never>?
    var onPictureChanged: (() -> Void)?
    private(set) var picture: CGImage? {
        didSet { if oldValue !== picture { onPictureChanged?() } }
    }
    var pinned = false {
        didSet { if pinned != oldValue { needsDisplay = true } }
    }

    override var intrinsicContentSize: NSSize { Self.size }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ image: CGImage?, id: String?, symbol: String) {
        if id != identity || self.symbol != symbol {
            identity = id
            self.symbol = symbol
            picture = nil
            original = nil
            pending = nil
            needsDisplay = true
        }
        guard let image, image !== original else { return }
        original = image
        if symbol == "folder", FolderShell67.enabled {
            pending = nil
            picture = image
            needsDisplay = true
            return
        }
        pending = image
        guard conversion == nil else { return }
        // Replace the pending source while scrolling. Never queue intermediate selections.
        conversion = Task(priority: .utility) { [weak self] in
            while let self, let input = self.pending, !Task.isCancelled {
                self.pending = nil
                let size = FolderShell67.enabled
                    ? MissionTabStrip.cardSize(stripHeight: MissionTabStrip.height)
                    : CGSize(width: 101, height: 72)
                let result = await TabRasterizer.shared.make(input, size: size, preserveAspect: FolderShell67.enabled)
                if self.original === input, !Task.isCancelled {
                    self.picture = result
                    self.needsDisplay = true
                }
            }
            self?.conversion = nil
        }
    }

    func stop() {
        conversion?.cancel()
        pending = nil
        original = nil
        picture = nil
    }

    override func draw(_ dirtyRect: NSRect) {
        if let picture {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).addClip()
            let rect: CGRect
            if FolderShell67.enabled {
                let size = CGSize(width: picture.width, height: picture.height)
                let factor = min(bounds.width / size.width, bounds.height / size.height)
                let drawn = CGSize(width: size.width * factor, height: size.height * factor)
                rect = CGRect(x: bounds.midX - drawn.width / 2, y: bounds.midY - drawn.height / 2,
                              width: drawn.width, height: drawn.height)
            } else {
                rect = bounds
            }
            NSGraphicsContext.current?.cgContext.draw(picture, in: rect)
            NSGraphicsContext.restoreGraphicsState()
        }
        if picture == nil || pinned {
            let frame = NSRect(x: bounds.midX - 7, y: bounds.midY - 7, width: 14, height: 14)
            if pinned, picture != nil {
                NSColor.black.withAlphaComponent(0.65).setFill()
                NSBezierPath(ovalIn: frame.insetBy(dx: -2, dy: -2)).fill()
            }
            let icon = NSImage(systemSymbolName: pinned ? "pin.fill" : symbol, accessibilityDescription: nil)
            let color: NSColor = pinned ? .systemOrange : .secondaryLabelColor
            icon?.withSymbolConfiguration(.init(hierarchicalColor: color))?.draw(in: frame)
        }
    }
}

/// Serial downsampling of existing display images. No access to files, stores or window state.
private actor TabRasterizer {
    static let shared = TabRasterizer()

    func make(_ image: CGImage, size: CGSize, preserveAspect: Bool) -> CGImage? {
        let maxWidth = size.width * 2, maxHeight = size.height * 2
        let factor = min(maxWidth / CGFloat(image.width), maxHeight / CGFloat(image.height), 1)
        let w = preserveAspect ? max(1, Int((CGFloat(image.width) * factor).rounded())) : Int(maxWidth)
        let h = preserveAspect ? max(1, Int((CGFloat(image.height) * factor).rounded())) : Int(maxHeight)
        guard !Task.isCancelled, let context = CGContext(data: nil, width: w, height: h,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let scale = max(CGFloat(w) / CGFloat(image.width), CGFloat(h) / CGFloat(image.height))
        let width = CGFloat(image.width) * scale, height = CGFloat(image.height) * scale
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: (CGFloat(w) - width) / 2, y: (CGFloat(h) - height) / 2,
                                       width: width, height: height))
        return context.makeImage()
    }
}
