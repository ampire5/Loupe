import AppKit
import PDFKit

/// The same interpretation of a link feeds both PDFKit navigation and the transient preview.
@MainActor enum PDFLinkTarget {
    case destination(PDFDestination)
    case address(URL, action: PDFAction)
    case action(PDFAction)

    init?(_ annotation: PDFAnnotation) {
        // PDFKit returns "Link" for type and "/Link" for the subtype constant.
        guard annotation.type == "Link" || annotation.type == PDFAnnotationSubtype.link.rawValue else { return nil }
        if let destination = (annotation.action as? PDFActionGoTo)?.destination ?? annotation.destination {
            self = .destination(destination)
        } else if let action = annotation.action {
            if let url = (action as? PDFActionURL)?.url ?? (action as? PDFActionRemoteGoTo)?.url {
                self = .address(url, action: action)
            } else { self = .action(action) }
        } else if let url = annotation.url {
            self = .address(url, action: PDFActionURL(url: url))
        } else { return nil }
    }

    var canPreview: Bool {
        switch self {
        case .destination, .address: true
        case .action: false
        }
    }
}

/// A delayed callback can resume before cancellation and reach its owner after a replacement.
struct PDFLinkPreviewDelay {
    private var pending: (id: UUID, task: Task<Void, Never>)? = nil
    var isPending: Bool { pending != nil }

    mutating func replace(id: UUID, task: Task<Void, Never>) {
        cancel()
        pending = (id, task)
    }

    mutating func cancel() {
        pending?.task.cancel()
        pending = nil
    }

    mutating func claim(_ id: UUID) -> Bool {
        guard !Task.isCancelled, pending?.id == id else { return false }
        pending = nil
        return true
    }
}

@MainActor final class PDFLinkPreview {
    enum Mode: Sendable {
        case hover, hold, keyboard

        var size: CGSize {
            switch self {
            case .hover: CGSize(width: 320, height: 144)
            case .hold, .keyboard: CGSize(width: 600, height: 270)
            }
        }
    }

    static let holdDelay: Duration = .milliseconds(400)
    private static let hoverDelay: Duration = .milliseconds(350)
    private static let queue = PDFLinkPreviewQueue()
    private static weak var owner: PDFLinkPreview?

    private struct Entry {
        let id = UUID()
        let annotation: PDFAnnotation
        let mode: Mode
        let document: ObjectIdentifier
        let canvasFrame: CGRect
    }

    private var entry: Entry?
    private var dwell = PDFLinkPreviewDelay()
    private var card: PDFLinkPreviewCard?
    var isActive: Bool { entry != nil }

    static func shouldFollow(sameLink: Bool, dragged: Bool, held: Bool) -> Bool {
        sameLink && !dragged && !held
    }

    func dismiss() {
        if let entry { Self.queue.cancel(entry.id) }
        entry = nil
        dwell.cancel()
        card?.removeFromSuperview()
        card = nil
        if Self.owner === self { Self.owner = nil }
    }

    func dismissIfLayoutChanged(in reader: PDFReaderView) {
        if let entry, reader.canvas.frame != entry.canvasFrame { dismiss() }
    }

    func hover(_ annotation: PDFAnnotation?, in reader: PDFReaderView) {
        guard entry == nil || entry?.mode == .hover else { return }
        if let annotation, annotation === entry?.annotation { return }
        guard let annotation else { dismiss(); return }
        show(annotation, mode: .hover, in: reader)
    }

    @discardableResult
    func show(_ annotation: PDFAnnotation, mode: Mode, in reader: PDFReaderView) -> Bool {
        dismiss()
        guard reader.canPreviewLinks, let document = reader.canvas.document,
              let target = PDFLinkTarget(annotation), target.canPreview else { return false }
        Self.owner?.dismiss()
        Self.owner = self
        let entry = Entry(annotation: annotation, mode: mode, document: ObjectIdentifier(document),
                          canvasFrame: reader.canvas.frame)
        self.entry = entry
        if mode == .hover {
            let task = Task { [weak self, weak reader] in
                do { try await Task.sleep(for: Self.hoverDelay) } catch { return }
                guard let self, let reader, self.entry?.id == entry.id, dwell.claim(entry.id) else { return }
                present(entry, target: target, in: reader)
            }
            dwell.replace(id: entry.id, task: task)
        } else { present(entry, target: target, in: reader) }
        return true
    }

    private func isCurrent(_ id: UUID, in reader: PDFReaderView) -> Bool {
        guard let entry, entry.id == id else { return false }
        return reader.canPreviewLinks && reader.canvas.frame == entry.canvasFrame
            && reader.canvas.document.map(ObjectIdentifier.init) == entry.document
    }

    private func present(_ entry: Entry, target: PDFLinkTarget, in reader: PDFReaderView) {
        guard self.entry?.id == entry.id else { return }
        guard isCurrent(entry.id, in: reader) else { dismiss(); return }
        switch target {
        case .address(let url, _):
            // Show the address as local label text.
            let address = url.absoluteString
            let display = String(address.prefix(2048))
            showCard(in: reader, entry: entry, size: CGSize(width: 320, height: 46),
                     title: display == address ? display : display + "…", detail: nil)
        case .destination(let destination):
            guard let page = destination.page, let document = reader.canvas.document,
                  page.document === document, let revision = reader.linkPreviewRevision else { dismiss(); return }
            let index = document.index(for: page)
            guard (0..<document.pageCount).contains(index) else { dismiss(); return }
            let title = "Page \(page.label ?? String(index + 1))"
            let size = entry.mode.size
            guard showCard(in: reader, entry: entry, size: size, title: title, detail: "Loading preview…") else { return }
            let id = entry.id
            let mode = entry.mode
            let request = PDFLinkPreviewRequest(url: reader.url, revision: revision, page: index, point: destination.point,
                rotation: page.rotation, size: size, scale: min(2, reader.window?.backingScaleFactor ?? 1))
            Self.queue.submit(id: id, request: request, password: { [weak self, weak reader] in
                guard let self, let reader, isCurrent(id, in: reader), reader.linkPreviewRevision == revision else { return nil }
                return reader.linkPreviewPassword
            }, complete: { [weak self, weak reader] image in
                guard let self, let reader, isCurrent(id, in: reader), reader.linkPreviewRevision == revision else { return }
                card?.show(title: title, detail: image == nil ? "Preview unavailable" : nil, image: image)
                announce(mode, in: reader, title: image == nil ? "Link preview unavailable" : "Link preview: \(title)")
            })
        case .action: break
        }
    }

    @discardableResult
    private func showCard(in reader: PDFReaderView, entry: Entry, size: CGSize, title: String, detail: String?) -> Bool {
        let view = card ?? PDFLinkPreviewCard()
        card = view
        let canvas = reader.canvas.frame.insetBy(dx: 8, dy: 8)
        let width = min(size.width, canvas.width)
        let height = min(size.height, canvas.height)
        guard width >= 32, height >= 32 else { dismiss(); return false }
        var origin = CGPoint(x: canvas.midX - width / 2, y: canvas.midY - height / 2)
        if entry.mode == .hover, let page = entry.annotation.page {
            let anchor = reader.canvas.convert(entry.annotation.bounds, from: page)
            let link = reader.convert(anchor, from: reader.canvas)
            origin.x = min(max(link.midX - width / 2, canvas.minX), canvas.maxX - width)
            origin.y = link.minY - height - 7
            if origin.y < canvas.minY { origin.y = min(max(link.maxY + 7, canvas.minY), canvas.maxY - height) }
        }
        view.frame = CGRect(origin: origin, size: CGSize(width: width, height: height))
        view.show(title: title, detail: detail, image: nil)
        if view.superview == nil { reader.addSubview(view, positioned: .above, relativeTo: reader.canvas) }
        if detail == nil { announce(entry.mode, in: reader, title: title) }
        return true
    }

    private func announce(_ mode: Mode, in reader: PDFReaderView, title: String) {
        guard mode == .keyboard, let window = reader.window else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
            .announcement: title, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    #if DEBUG
    var shownText: String? { card?.superview == nil ? nil : card?.shownText }
    var renderedImage: CGImage? { card?.superview == nil ? nil : card?.renderedImage }
    #endif
}

/// One utility draw and one replaceable waiting request across readers, including during cancellation.
@MainActor private final class PDFLinkPreviewQueue {
    private struct Job: Sendable {
        let id: UUID
        let request: PDFLinkPreviewRequest
        let password: @MainActor @Sendable () -> String?
        let complete: @MainActor @Sendable (CGImage?) -> Void
    }

    private var running: (id: UUID, task: Task<Void, Never>)?
    private var pending: Job?

    func submit(id: UUID, request: PDFLinkPreviewRequest, password: @escaping @MainActor @Sendable () -> String?,
                complete: @escaping @MainActor @Sendable (CGImage?) -> Void) {
        pending = Job(id: id, request: request, password: password, complete: complete)
        if let running { running.task.cancel() }
        else { startNext() }
    }

    func cancel(_ id: UUID) {
        if pending?.id == id { pending = nil }
        if running?.id == id { running?.task.cancel() }
    }

    private func startNext() {
        guard let job = pending else { return }
        pending = nil
        let task = Task.detached(priority: .utility) { [weak self] in
            let image = await job.request.render(password: job.password)
            await self?.finished(job, image: image)
        }
        running = (job.id, task)
    }

    private func finished(_ job: Job, image: CGImage?) {
        let cancelled = running?.task.isCancelled == true
        running = nil
        if !cancelled { job.complete(image) }
        if running == nil { startNext() }
    }
}

private struct PDFLinkPreviewRequest: Sendable {
    let url: URL
    let revision: PDFSearchFileRevision
    let page: Int
    let point: CGPoint
    let rotation: Int
    let size: CGSize
    let scale: CGFloat

    func render(password: @MainActor @Sendable () -> String?) async -> CGImage? {
        // Match the exact file opened by the canvas across both stat calls. This also covers a replacement at the same path.
        guard !Task.isCancelled, PDFSearchFileRevision(url) == revision, !Task.isCancelled,
              let document = CGPDFDocument(url as CFURL), !Task.isCancelled else { return nil }
        if !document.isUnlocked {
            guard let key = await password(), !Task.isCancelled,
                  key.withCString({ document.unlockWithPassword($0) }) else { return nil }
        }
        guard !Task.isCancelled, let page = document.page(at: page + 1), let image = draw(page),
              !Task.isCancelled, PDFSearchFileRevision(url) == revision, !Task.isCancelled else { return nil }
        return image
    }

    private func draw(_ page: CGPDFPage) -> CGImage? {
        let box = page.getBoxRect(.cropBox).intersection(page.getBoxRect(.mediaBox))
        guard !box.isEmpty, box.width.isFinite, box.height.isFinite else { return nil }
        let angle = Int32(rotation % 360)
        let turned = angle % 180 != 0
        let extent = turned ? CGSize(width: box.height, height: box.width) : box.size
        let transform = page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: extent),
            rotate: angle - (page.rotationAngle % 360), preserveAspectRatio: true)
        let crop = PDFLinkPreviewRegion.crop(box: box, to: extent, transform: transform, point: point)
        let width = max(1, Int((size.width * scale).rounded()))
        let height = max(1, Int((size.height * scale).rounded()))
        guard let color = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: color, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let magnification = min(CGFloat(width) / crop.width, CGFloat(height) / crop.height)
        context.translateBy(x: (CGFloat(width) - crop.width * magnification) / 2,
                            y: (CGFloat(height) - crop.height * magnification) / 2)
        context.scaleBy(x: magnification, y: magnification)
        context.clip(to: CGRect(origin: .zero, size: crop.size))
        context.translateBy(x: -crop.minX, y: -crop.minY)
        context.concatenate(transform)
        context.drawPDFPage(page)
        return context.makeImage()
    }
}

/// Work in displayed page coordinates so the same crop also covers rotated pages and crop-box offsets.
enum PDFLinkPreviewRegion {
    static func crop(box: CGRect, to extent: CGSize, transform: CGAffineTransform, point: CGPoint) -> CGRect {
        func valid(_ coordinate: CGFloat) -> Bool {
            coordinate.isFinite && coordinate != kPDFDestinationUnspecifiedValue
        }
        let target = CGPoint(x: valid(point.x) ? min(max(point.x, box.minX), box.maxX) : box.midX,
                             y: valid(point.y) ? min(max(point.y, box.minY), box.maxY) : box.maxY).applying(transform)
        let width = min(320, extent.width)
        let height = min(144, extent.height)
        let x = min(max(target.x - width / 2, 0), extent.width - width)
        let y = min(max(target.y - height / 2, 0), extent.height - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

@MainActor private final class PDFLinkPreviewCard: NSView {
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let image = NSImageView()
    #if DEBUG
    private(set) var renderedImage: CGImage?
    var shownText: String { detail.isHidden ? title.stringValue : detail.stringValue }
    #endif

    init() {
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("PDF Link Preview")
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.095, alpha: 0.97).cgColor
        layer?.cornerRadius = 9
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(white: 1, alpha: 0.18).cgColor
        title.font = .systemFont(ofSize: 12, weight: .medium)
        title.textColor = .white
        title.lineBreakMode = .byTruncatingMiddle
        title.maximumNumberOfLines = 2
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = .secondaryLabelColor
        detail.alignment = .center
        image.imageScaling = .scaleProportionallyUpOrDown
        addSubview(title)
        addSubview(detail)
        addSubview(image)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(title: String, detail: String?, image: CGImage?) {
        self.title.stringValue = title
        self.detail.stringValue = detail ?? ""
        self.detail.isHidden = detail == nil
        self.image.image = image.map { NSImage(cgImage: $0, size: .zero) }
        self.image.isHidden = image == nil
        #if DEBUG
        renderedImage = image
        #endif
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let inner = bounds.insetBy(dx: 9, dy: 7)
        let single = detail.isHidden && image.isHidden
        let titleHeight = min(inner.height, single ? 32 : 18)
        title.frame = CGRect(x: inner.minX, y: inner.maxY - titleHeight, width: inner.width, height: titleHeight)
        image.frame = CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: max(0, inner.height - titleHeight - 4))
        detail.frame = image.frame.offsetBy(dx: 0, dy: max(0, (image.frame.height - 18) / 2))
        detail.frame.size.height = min(image.frame.height, 18)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
