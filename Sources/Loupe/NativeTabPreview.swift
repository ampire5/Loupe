import AppKit
import LoupeCore

/// Coalesce confirmed native grid frames into one small, resident-only tab picture.
/// No thumbnail requests are made for an invisible tab.
@MainActor final class NativeTabPreview {
    private struct Snapshot: Sendable {
        var cells: [Cell55]
        let size: CGSize
    }
    private var pending: Snapshot?
    private var delivery: ((CGImage) -> Void)?
    private var task: Task<Void, Never>?
    private var lastSignature: String?
    private var generation = 0

    func reset() {
        generation &+= 1
        pending = nil
        delivery = nil
        lastSignature = nil
    }

    func submit(_ scene: VisibleGrid60, identity: String, tab: Int?, size: CGSize, deliver: @escaping (CGImage) -> Void) {
        let viewport = CGRect(origin: .zero, size: scene.size)
        let visible = scene.cells.filter {
            !$0.overlay && !$0.plain && $0.hasImage && $0.rect.intersects(viewport)
        }
        let photos = visible.filter { !$0.folder }
        let selected = photos.lazy.filter { $0.selected }
        let others = photos.lazy.filter { !$0.selected }
        let samples = Array(selected.prefix(3)) + Array(others.prefix(max(0, 3 - selected.prefix(3).count)))
        // A folder JPEG is already a composite. Keep it whole if no photos are resident.
        let cards = samples.isEmpty ? Array(visible.filter { $0.folder }.prefix(1)) : samples
        guard !cards.isEmpty else { return }
        let signature = String(Int(size.height)) + ":" + identity + "@" + String(tab ?? -1) + cards.map(\.key).joined(separator: ";")
        guard signature != lastSignature else { return }
        lastSignature = signature
        pending = Snapshot(cells: cards, size: size)
        delivery = deliver
        guard task == nil else { return }
        task = Task(priority: .utility) { [weak self] in
            while let self, self.pending != nil, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(220))
                guard let snapshot = self.pending, !Task.isCancelled else { break }
                self.pending = nil
                let generation = self.generation
                let deliver = self.delivery
                if let image = await Rasterizer.shared.make(snapshot), !Task.isCancelled,
                   self.generation == generation, self.pending == nil { deliver?(image) }
            }
            self?.delivery = nil
            self?.task = nil
        }
    }

    private actor Rasterizer {
        static let shared = Rasterizer()

        func make(_ input: Snapshot) -> CGImage? {
            var images: [CGImage] = []
            for cell in input.cells {
                guard !Task.isCancelled else { return nil }
                if let cover = cell.mosaic { return cover }
                if let data = cell.jpeg, let image = ThumbnailMaker.decodeCell(data, maxPixel: Int(input.size.width)) {
                    if cell.folder { return image }
                    images.append(image)
                }
            }
            return AdaptiveFolderCover.tab(images, size: input.size)
        }
    }
}
