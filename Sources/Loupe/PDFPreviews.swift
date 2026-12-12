import AppKit
import PDFKit
import LoupeCore

private struct Preview: Sendable {
    let image: CGImage
    let content: CGRect
}

/// A single draw in flight, independent of PDFKit's live document and the search worker.
private actor Rasterizer {
    func draw(_ source: PDFSource, index: Int, side: Int, display: CGColorSpace?) -> Preview? {
        guard !Task.isCancelled, let doc = CGPDFDocument(source.url as CFURL),
              doc.isUnlocked || source.password.withCString({ doc.unlockWithPassword($0) }),
              let page = doc.page(at: index + 1), !Task.isCancelled,
              let image = try? PDFFile.raster(page, maxSide: side, display: display, rotation: source.rotations[index]), !Task.isCancelled else { return nil }
        return Preview(image: image, content: PDFFile.contentBounds(image))
    }
}

/// Whole-page backing for the active window. Keep native tiles, links and selection above it.
@MainActor final class PDFPreviews {
    private static let rasterizer = Rasterizer()
    private static weak var active: PDFPreviews?
    private var pages: [Int: Preview] = [:]
    private var layers: [Int: CALayer] = [:]
    private var lastStep: (Int, ContinuousClock.Instant)?
    private var direction = 1
    private var rapid = false
    private var order: [Int] = []
    private var refined: [Int: CGImage] = [:]
    private var refinement: Task<Void, Never>?
    private var work: Task<Void, Never>?
    private static var suspended = false
    var onReady: (() -> Void)?
    var onClear: (() -> Void)?

    func tabOverviewImage(at index: Int) -> CGImage? { pages[index]?.image }

    static func pressure(_ level: MemoryPressure) {
        suspended = level != .normal
        if suspended { active?.clear() }
    }

    func clear() {
        work?.cancel()
        refinement?.cancel()
        refined.removeAll()
        lastStep = nil
        rapid = false
        work = nil
        for layer in layers.values { layer.removeFromSuperlayer() }
        layers.removeAll()
        let hadPages = !pages.isEmpty
        pages.removeAll()
        order.removeAll()
        if hadPages { onClear?() }
    }

    func bounds(_ index: Int) -> CGRect? {
        guard var box = pages[index]?.content else { return nil }
        // Keep the outermost ink across similar neighboring pages. Ignore covers and full bleeds.
        for neighbor in [index - 1, index + 1] {
            guard let other = pages[neighbor]?.content,
                  abs(other.width - box.width) < 0.06, abs(other.height - box.height) < 0.06 else { continue }
            box = box.union(other)
        }
        return box
    }

    func prepare(_ indices: [Int], count: Int, source: PDFSource, display: CGColorSpace?) {
        guard let first = indices.first, let last = indices.last, !Self.suspended else { return }
        if Self.active !== self {
            Self.active?.clear()
            Self.active = self
        }
        if lastStep?.0 != first {
            let now = ContinuousClock.now
            if let (prior, time) = lastStep {
                direction = first > prior ? 1 : -1
                rapid = abs(first - prior) <= 2 && now - time < .milliseconds(500)
            }
            lastStep = (first, now)
        }
        let ahead = (1...(indices.count * (rapid ? 2 : 1))).map { direction > 0 ? last + $0 : first - $0 }
        let behind = (1...indices.count).map { direction > 0 ? first - $0 : last + $0 }
        let next = indices + ahead + behind
        let wanted = next.filter { (0..<count).contains($0) }
        guard order != wanted else { return }
        order = wanted
        work?.cancel()
        refinement?.cancel()
        for index in refined.keys where !indices.contains(index) {
            refined[index] = nil
            layers[index]?.contents = pages[index]?.image
        }
        for index in pages.keys where !wanted.contains(index) {
            layers.removeValue(forKey: index)?.removeFromSuperlayer()
            pages[index] = nil
        }
        let side = baseSide
        guard side > 0 else { return }
        work = Task(priority: .utility) { [weak self] in
            for index in wanted {
                guard !Task.isCancelled else { return }
                if self?.pages[index] != nil { continue }
                let preview = await Self.rasterizer.draw(source, index: index, side: side, display: display)
                guard !Task.isCancelled, let self else { return }
                if let preview {
                    pages[index] = preview
                    onReady?()
                }
            }
        }
    }

    // Eight base pages plus two enlarged pages and one in flight, at 1.5² times the area.
    private var baseSide: Int {
        min(2048, Int(sqrt(Double(max(0, Settings.shared.config.cacheMemory) / 8 / 15 / 4))))
    }

    /// Keep the previous whole frame through zoom changes. Refine once when the gesture settles.
    func refine(_ indices: [Int], source: PDFSource, scale: CGFloat, screen: NSScreen?) {
        refinement?.cancel()
        guard Self.active === self, !Self.suspended, scale >= 1.5, baseSide > 0 else { return }
        let side = baseSide * 3 / 2
        let color = screen?.colorSpace?.cgColorSpace
        refinement = Task(priority: .utility) { [weak self] in
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            for index in indices {
                guard !Task.isCancelled, let self else { return }
                if refined[index] != nil || pages[index] == nil { continue }
                if let preview = await Self.rasterizer.draw(source, index: index, side: side, display: color),
                   !Task.isCancelled {
                    refined[index] = preview.image
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    layers[index]?.contents = preview.image
                    CATransaction.commit()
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
            layer.contents = refined[index] ?? preview.image
            layer.frame = host.bounds
            backing.addSublayer(layer)
            layers[index] = layer
        }
    }
}
