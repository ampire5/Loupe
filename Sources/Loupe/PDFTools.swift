import AppKit
import PDFKit
import Vision
import UniformTypeIdentifiers
import ImageIO

actor PDFTools {
    static let shared = PDFTools()

    private nonisolated func render(_ page: PDFPage, region: CGRect? = nil) throws -> CGImage {
        let box = page.bounds(for: .cropBox)
        let crop = region?.intersection(box) ?? box
        let rotated = page.rotation % 180 != 0
        let size = rotated ? CGSize(width: crop.height, height: crop.width) : crop.size
        guard !crop.isEmpty, size.width.isFinite, size.height.isFinite else { throw CocoaError(.fileReadCorruptFile) }
        let scale = min(3, 4096 / max(size.width, size.height))
        let w = Int(ceil(size.width * scale)), h = Int(ceil(size.height * scale))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw CocoaError(.fileReadCorruptFile) }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        let frame = crop.applying(page.transform(for: .cropBox))
        ctx.translateBy(x: -frame.minX, y: -frame.minY)
        page.draw(with: .cropBox, to: ctx)
        guard let image = ctx.makeImage() else { throw CocoaError(.fileReadCorruptFile) }
        return image
    }

    func image(_ source: PDFSource, page: Int, region: CGRect) throws -> CGImage {
        let doc = try source.open()
        defer { withExtendedLifetime(doc) {} }
        guard doc.allowsCopying else { throw CocoaError(.fileReadNoPermission) }
        return try render(source.page(page, in: doc), region: region)
    }

    func recognize(_ source: PDFSource, page: Int) throws -> String {
        try Task.checkCancellation()
        let doc = try source.open()
        defer { withExtendedLifetime(doc) {} }
        guard doc.allowsCopying else { throw CocoaError(.fileReadNoPermission) }
        let image = try render(source.page(page, in: doc))
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        request.recognitionLanguages = ["ru-RU", "en-US"]
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    func export(_ source: PDFSource, pages: IndexSet, to target: URL, png: Bool) throws {
        try write(source, pages: pages, to: target, png: png)
    }

    private nonisolated func write(_ source: PDFSource, pages: IndexSet, to target: URL, png: Bool) throws {
        let input = try source.open()
        guard input.allowsCopying, !pages.isEmpty else { throw CocoaError(.fileReadNoPermission) }
        let output = PDFDocument()
        for index in pages {
            try Task.checkCancellation()
            try autoreleasepool {
                let page = try source.page(index, in: input)
                if png {
                    let image = try render(page)
                    let data = NSMutableData()
                    guard let encoder = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
                    else { throw CocoaError(.fileWriteUnknown) }
                    CGImageDestinationAddImage(encoder, image, nil)
                    guard CGImageDestinationFinalize(encoder) else { throw CocoaError(.fileWriteUnknown) }
                    if pages.count == 1 { try (data as Data).write(to: target, options: .atomic) }
                    else {
                        let name = source.url.deletingPathExtension().lastPathComponent
                        let file = target.appendingPathComponent("\(name)-\(index + 1).png")
                        try (data as Data).write(to: file, options: .withoutOverwriting)
                    }
                } else {
                    guard let copy = page.copy() as? PDFPage else { throw CocoaError(.fileReadCorruptFile) }
                    output.insert(copy, at: output.pageCount)
                }
            }
        }
        if !png {
            guard target.standardizedFileURL != source.url.standardizedFileURL,
                  output.write(to: target) else { throw CocoaError(.fileWriteUnknown) }
        }
    }
}

/// A separate document owns search text. Each call processes one page and returns small snippets.
actor PDFResultIndex {
    private var doc: PDFDocument?
    func matches(_ source: PDFSource, page: Int, term: String, offset: Int, limit: Int) throws -> [PDFRow] {
        try Task.checkCancellation()
        if doc == nil { doc = try source.open() }
        guard let text = doc?.page(at: page)?.string as NSString? else { return [] }
        var start = offset, results: [PDFRow] = []
        while start < text.length, results.count < limit, !Task.isCancelled {
            let range = text.range(of: term, options: .caseInsensitive, range: NSRange(location: start, length: text.length - start))
            guard range.location != NSNotFound, range.length > 0 else { break }
            let left = max(0, range.location - 30)
            let snippet = text.substring(with: NSRange(location: left, length: min(105, text.length - left)))
            results.append(PDFRow(page: page, label: snippet.replacingOccurrences(of: "\n", with: " "), range: range))
            start = NSMaxRange(range)
        }
        return results
    }
}

final class PDFRegion: NSView {
    var capture: ((CGRect) -> Void)?
    private var origin = CGPoint.zero
    private var box = CGRect.zero
    override var acceptsFirstResponder: Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func mouseDown(with event: NSEvent) { origin = convert(event.locationInWindow, from: nil) }
    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        box = CGRect(x: origin.x, y: origin.y, width: p.x - origin.x, height: p.y - origin.y).standardized
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        removeFromSuperview()
        if box.width > 2 && box.height > 2 { capture?(box) }
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.35).setFill()
        let path = NSBezierPath(rect: bounds)
        path.append(NSBezierPath(rect: box))
        path.windingRule = .evenOdd
        path.fill()
        NSColor.controlAccentColor.setStroke()
        NSBezierPath(rect: box).stroke()
    }
}
