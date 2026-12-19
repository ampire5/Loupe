import AppKit
import LoupeCore
import HomeScreenWeb

/// Folder identity is independent of the visible range, selection and destination size.
/// Prefer the card actually shown in the parent over a catalog-only fallback.
@MainActor final class FolderArtwork {
    static let shared = FolderArtwork()
    private final class Record {
        let image: CGImage
        let textureKey = "artwork-" + UUID().uuidString
        init(_ image: CGImage) { self.image = image }
    }
    private let images = NSCache<NSString, Record>()
    init() {
        // Share one cache across windows, capped like the existing browser image window.
        images.countLimit = BrowserImageStore.maxItems
        images.totalCostLimit = BrowserImageStore().budget
    }

    func image(_ folder: URL) -> CGImage? { images.object(forKey: folder.path as NSString)?.image }

    func textureKey(_ image: CGImage, for folder: URL) -> String? {
        guard let record = images.object(forKey: folder.path as NSString), record.image === image else { return nil }
        return record.textureKey
    }

    func publish(_ image: CGImage?, for folder: URL) {
        let key = folder.path as NSString
        guard let image else { images.removeObject(forKey: key); return }
        if images.object(forKey: key)?.image === image { return }
        images.setObject(Record(image), forKey: key, cost: image.bytesPerRow * image.height)
    }

    func resolve(_ folder: URL, store: ThumbnailStore) async -> CGImage? {
        if let hit = image(folder) { return hit }
        let fallback = await store.restoredTabCover(folder, folder: true, maxPixel: 636)
        guard !Task.isCancelled else { return nil }
        // A real card may have arrived while the catalog was being read.
        if let hit = image(folder) { return hit }
        if let fallback { publish(fallback, for: folder) }
        return fallback
    }
}
