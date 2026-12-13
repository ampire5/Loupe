import AppKit
import PDFKit
import LoupeCore

private struct PageMargins: Sendable {
    let sample: PDFMarginGuide.Sample
    let aspect: CGFloat
    let rotation: Int

    func isSimilar(to other: Self) -> Bool {
        rotation == other.rotation && max(aspect, other.aspect) <= min(aspect, other.aspect) * 1.05
            && sample.isSimilar(to: other.sample)
    }
}

private struct RasterizedPage: Sendable {
    let image: CGImage
    let margins: PageMargins?
}

/// A single draw in flight, independent of PDFKit's live document and the search worker.
private actor Rasterizer {
    func nightPage(url: URL, revision: PDFSearchFileRevision, index: Int) -> PDFNightPageKind {
        PDFNightPageScan.classify(url: url, revision: revision, index: index)
    }

    func draw(_ source: PDFSource, revision: PDFSearchFileRevision, index: Int, side: Int,
              display: CGColorSpace?, measureMargins: Bool) -> RasterizedPage? {
        let read = try? PDFSearchFileRevision.readStable(source.url, matching: revision) {
            guard let doc = CGPDFDocument(source.url as CFURL),
                  doc.isUnlocked || source.password.withCString({ doc.unlockWithPassword($0) }),
                  let page = doc.page(at: index + 1) else { throw CocoaError(.fileReadCorruptFile) }
            try Task.checkCancellation()
            let angle = source.rotations[index] ?? Int(page.rotationAngle)
            let image = try PDFFile.raster(page, maxSide: side, display: display, rotation: angle)
            try Task.checkCancellation()
            let margins: PageMargins?
            if measureMargins {
                let crop = page.getBoxRect(.cropBox)
                let box = crop.intersection(page.getBoxRect(.mediaBox))
                let rotation = (angle % 360 + 360) % 360
                let turned = rotation % 180 != 0
                let aspect = turned ? box.height / box.width : box.width / box.height
                let sample = PDFFile.marginSample(on: page, preview: image, rotation: rotation)
                margins = PageMargins(sample: sample, aspect: aspect, rotation: rotation)
            } else {
                margins = nil
            }
            return RasterizedPage(image: image, margins: margins)
        }
        return read?.value
    }
}

/// Whole-page backing for the active window. Keep native tiles, links and selection above it.
@MainActor final class PDFPreviews {
    private static let rasterizer = Rasterizer()
    private static weak var active: PDFPreviews?
    private struct MarginKey: Hashable {
        let page: Int
        /// A nil override uses the rotation embedded in this file revision.
        let rotation: Int?
    }

    private var pages: [Int: CGImage] = [:]
    private var marginRevision: PDFSearchFileRevision?
    private var margins: [MarginKey: PageMargins] = [:]
    private var marginOrder: [MarginKey] = []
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

    func tabOverviewImage(at index: Int) -> CGImage? { pages[index] }

    static var canInspectNightPages: Bool { !suspended }

    static func nightPage(url: URL, revision: PDFSearchFileRevision, index: Int) async -> PDFNightPageKind? {
        guard !suspended else { return nil }
        let kind = await rasterizer.nightPage(url: url, revision: revision, index: index)
        return suspended ? nil : kind
    }

    static func pressure(_ level: MemoryPressure) {
        suspended = level != .normal
        if suspended {
            PDFNightProtection.suspendForPressure()
            active?.clear()
        } else {
            PDFNightProtection.resumeAfterPressure()
        }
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

    func resetDocument() {
        clear()
        marginRevision = nil
        margins.removeAll()
        marginOrder.removeAll()
    }

    func bounds(_ index: Int, revision: PDFSearchFileRevision, rotations: [Int: Int]) -> CGRect? {
        guard marginRevision == revision else { return nil }
        func sample(_ page: Int) -> PageMargins? {
            margins[MarginKey(page: page, rotation: rotations[page])]
        }
        guard let current = sample(index) else { return nil }
        let similar = [index - 1, index + 1].compactMap(sample).filter { current.isSimilar(to: $0) }
        return PDFMarginGuide.enclosing(current: current.sample.bounds, similar: similar.map(\.sample.bounds))
    }

    private func storeMargins(_ sample: PageMargins, for key: MarginKey) {
        margins[key] = sample
        marginOrder.append(key)
        // Keep only small geometry records, even when the preview images are evicted.
        if marginOrder.count > 64 { margins.removeValue(forKey: marginOrder.removeFirst()) }
    }

    func prepare(_ indices: [Int], count: Int, source: PDFSource, revision: PDFSearchFileRevision,
                 display: CGColorSpace?) {
        guard let first = indices.first, let last = indices.last, !Self.suspended else { return }
        if marginRevision != revision {
            resetDocument()
            marginRevision = revision
        }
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
            layers[index]?.contents = pages[index]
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
                let key = MarginKey(page: index, rotation: source.rotations[index])
                let measure = self?.margins[key] == nil
                let preview = await Self.rasterizer.draw(source, revision: revision, index: index, side: side,
                                                         display: display, measureMargins: measure)
                guard !Task.isCancelled, let self else { return }
                if let preview {
                    pages[index] = preview.image
                    if let sample = preview.margins { storeMargins(sample, for: key) }
                    onReady?()
                }
            }
        }
    }

    // Eight base pages plus two enlarged pages and one in flight, at 1.5² times the area.
    private var baseSide: Int {
        min(PDFFile.maximumMarginSampleSide, Int(sqrt(Double(max(0, Settings.shared.config.cacheMemory) / 8 / 15 / 4))))
    }

    /// Keep the previous whole frame through zoom changes. Refine once when the gesture settles.
    func refine(_ indices: [Int], source: PDFSource, revision: PDFSearchFileRevision, scale: CGFloat, screen: NSScreen?) {
        refinement?.cancel()
        guard Self.active === self, !Self.suspended, scale >= 1.5, baseSide > 0 else { return }
        let side = baseSide * 3 / 2
        let color = screen?.colorSpace?.cgColorSpace
        refinement = Task(priority: .utility) { [weak self] in
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            for index in indices {
                guard !Task.isCancelled, let self else { return }
                if refined[index] != nil || pages[index] == nil { continue }
                if let preview = await Self.rasterizer.draw(source, revision: revision, index: index, side: side,
                                                            display: color, measureMargins: false),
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
            layer.contents = refined[index] ?? preview
            layer.frame = host.bounds
            backing.addSublayer(layer)
            layers[index] = layer
        }
    }
}
