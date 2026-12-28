import AppKit
import LoupeCore
import HomeScreenKit

/// Folder identity is independent of the visible range, selection and destination size.
/// Prefer the card actually shown in the parent over a reconstructed fallback.
@MainActor final class FolderArtwork {
    static let shared = FolderArtwork()
    private final class Record {
        let image: CGImage
        let textureKey = "artwork-" + UUID().uuidString
        let components: [CGImage]
        var tab: CGImage?
        var tabSize: CGSize?
        init(_ image: CGImage, components: [CGImage]) {
            self.image = image
            self.components = Array(components.prefix(4))
        }

        var cost: Int {
            ([image] + components + [tab].compactMap { $0 }).reduce(0) { $0 + $1.bytesPerRow * $1.height }
        }
    }
    private let images = NSCache<NSString, Record>()
    private var positions: FolderPositions?
    private var fallbackAspect: CGFloat = 1.5
    init() {
        // Share one cache across windows, capped like the existing browser image window.
        images.countLimit = BrowserImageStore.maxItems
        images.totalCostLimit = BrowserImageStore().budget
    }

    func configure(positions: FolderPositions) { self.positions = positions }

    func setFallbackAspect(_ aspect: CGFloat) {
        guard aspect.isFinite, aspect > 0 else { return }
        fallbackAspect = aspect
    }

    static func fitted(_ image: CGImage, in box: CGRect) -> CGRect {
        let scale = min(box.width / CGFloat(image.width), box.height / CGFloat(image.height))
        let width = CGFloat(image.width) * scale, height = CGFloat(image.height) * scale
        return CGRect(x: box.midX - width / 2, y: box.midY - height / 2, width: width, height: height)
    }

    func samples(_ folder: URL, matching image: CGImage) -> [CGImage] {
        guard let record = images.object(forKey: folder.path as NSString), record.image === image else { return [] }
        return record.components
    }

    func image(_ folder: URL) -> CGImage? { images.object(forKey: folder.path as NSString)?.image }

    func textureKey(_ image: CGImage, for folder: URL) -> String? {
        guard let record = images.object(forKey: folder.path as NSString), record.image === image else { return nil }
        return record.textureKey
    }

    func tabImage(_ folder: URL) -> CGImage? {
        images.object(forKey: folder.path as NSString)?.tab
    }

    static var tabSize: CGSize {
        let card = MissionTabStrip.cardSize(stripHeight: MissionTabStrip.height)
        return CGSize(width: card.width * 2, height: card.height * 2)
    }

    func needsTabLayout(_ folder: URL, size: CGSize) -> Bool {
        guard let record = images.object(forKey: folder.path as NSString) else { return false }
        return record.tabSize != size
    }

    func publish(_ image: CGImage?, for folder: URL, components: [CGImage] = []) {
        let key = folder.path as NSString
        guard let image else { images.removeObject(forKey: key); return }
        if images.object(forKey: key)?.image === image { return }
        let record = Record(image, components: components)
        images.setObject(record, forKey: key, cost: record.cost)
    }

    func resolve(_ folder: URL, store: ThumbnailStore) async -> CGImage? {
        if let hit = image(folder) { return hit }
        let size = CGSize(width: 636, height: 636 / fallbackAspect)
        let fallback = await store.navigationFolderArtworkSource(folder, size: size, lastViewed: positions?.fileName(in: folder))
        guard !Task.isCancelled else { return nil }
        // A real card may have arrived while the fallback was being prepared.
        if let hit = image(folder) { return hit }
        if let fallback { publish(fallback.image, for: folder, components: fallback.components) }
        return fallback?.image
    }

    /// Compose once on demand for a real tab, using the same decoded samples as the folder card.
    func resolveTab(_ folder: URL, store: ThumbnailStore) async -> CGImage? {
        if let hit = tabImage(folder), !needsTabLayout(folder, size: Self.tabSize) { return hit }
        guard let source = await resolve(folder, store: store), !Task.isCancelled else { return nil }
        return await composeCachedTab(folder) ?? source
    }

    func composeCachedTab(_ folder: URL, size: CGSize = FolderArtwork.tabSize) async -> CGImage? {
        let key = folder.path as NSString
        guard let record = images.object(forKey: key) else { return nil }
        if let hit = record.tab, record.tabSize == size { return hit }
        let components = record.components.isEmpty ? [record.image] : record.components
        let result = await TabArtworkComposer.shared.make(components, size: size)
        guard !Task.isCancelled else { return nil }
        // Parent-card refresh can replace the record while composition is in flight.
        guard images.object(forKey: key) === record else { return tabImage(folder) }
        if let result {
            record.tabSize = size
            record.tab = result
            images.setObject(record, forKey: key, cost: record.cost)
        }
        return result
    }
}

private actor TabArtworkComposer {
    static let shared = TabArtworkComposer()

    func make(_ components: [CGImage], size: CGSize) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        // A lone portrait needs its full height. The strip puts its caption beside it.
        if components.count == 1, let image = components.first, image.width < image.height {
            return image
        }
        return AdaptiveFolderCover.tab(components, size: size)
    }
}
