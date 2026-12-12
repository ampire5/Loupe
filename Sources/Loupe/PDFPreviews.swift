import AppKit
import PDFKit
import LoupeCore

private struct Preview: Sendable {
    let image: CGImage
    let content: CGRect
}

/// A single draw in flight, independent of PDFKit's live document and the search worker.
private actor Rasterizer {
    func draw(_ url: URL, password: String, index: Int, side: Int, display: CGColorSpace?) -> Preview? {
        guard !Task.isCancelled, let doc = CGPDFDocument(url as CFURL),
              doc.isUnlocked || password.withCString({ doc.unlockWithPassword($0) }),
              let page = doc.page(at: index + 1), !Task.isCancelled,
              let image = try? PDFFile.raster(page, maxSide: side, display: display), !Task.isCancelled else { return nil }
        return Preview(image: image, content: PDFFile.contentBounds(image))
    }
}

/// Whole-page backing for the active window. Keep native tiles, links and selection above it.
@MainActor final class PDFPreviews {
    private static let rasterizer = Rasterizer()
    private static weak var active: PDFPreviews?
    private var pages: [Int: Preview] = [:]
    private var layers: [Int: CALayer] = [:]
    private var order: [Int] = []
    private var work: Task<Void, Never>?
    private static var suspended = false
    var onReady: (() -> Void)?

    static func pressure(_ level: MemoryPressure) {
        suspended = level != .normal
        if suspended { active?.clear() }
    }

    func clear() {
        work?.cancel()
        work = nil
        for layer in layers.values { layer.removeFromSuperlayer() }
        layers.removeAll()
        pages.removeAll()
        order.removeAll()
    }

    func bounds(_ index: Int) -> CGRect? { pages[index]?.content }

    func prepare(_ indices: [Int], count: Int, url: URL, password: String, display: CGColorSpace?) {
        guard let first = indices.first, let last = indices.last, !Self.suspended else { return }
        if Self.active !== self {
            Self.active?.clear()
            Self.active = self
        }
        let next = indices + (1...indices.count).map { last + $0 } + (1...indices.count).map { first - $0 }
        let wanted = next.filter { (0..<count).contains($0) }
        guard order != wanted else { return }
        order = wanted
        work?.cancel()
        for index in pages.keys where !wanted.contains(index) {
            layers.removeValue(forKey: index)?.removeFromSuperlayer()
            pages[index] = nil
        }
        // Six RGBA pages plus one in flight. See docs/bench/2026-12-12-pdf.md.
        let side = min(2048, Int(sqrt(Double(max(0, Settings.shared.config.cacheMemory) / 8 / 7 / 4))))
        guard side > 0 else { return }
        work = Task(priority: .utility) { [weak self] in
            for index in wanted {
                guard !Task.isCancelled else { return }
                if self?.pages[index] != nil { continue }
                let preview = await Self.rasterizer.draw(url, password: password, index: index, side: side, display: display)
                guard !Task.isCancelled, let self else { return }
                if let preview {
                    pages[index] = preview
                    onReady?()
                }
            }
        }
    }

    func attach(to canvas: PDFView) {
        guard !pages.isEmpty, let view = canvas.documentView, let root = view.layer, let doc = canvas.document else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for page in canvas.visiblePages {
            let index = doc.index(for: page)
            guard let preview = pages[index] else { continue }
            let frame = view.convert(canvas.convert(page.bounds(for: .cropBox), from: page), from: canvas)
            // Match page geometry only. If PDFKit changes its layer layout, leave native rendering alone.
            guard let host = root.sublayers?.first(where: {
                abs($0.frame.minX - frame.minX) < 1 && abs($0.frame.minY - frame.minY) < 1 &&
                abs($0.frame.width - frame.width) < 1 && abs($0.frame.height - frame.height) < 1
            }), let backing = host.sublayers?.first(where: {
                $0.backgroundColor?.alpha == 1 && $0.frame == host.bounds
            }) else { continue }
            let layer = layers[index] ?? CALayer()
            if layer.superlayer === backing { continue }
            layer.name = "Loupe page preview"
            layer.contents = preview.image
            layer.frame = host.bounds
            backing.addSublayer(layer)
            layers[index] = layer
        }
    }
}
