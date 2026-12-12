import CoreGraphics
import Foundation

package enum TabOverviewModel {
    /// Each word can match either the name or the folder. The caller supplies both fields as search text.
    package static func filtered(ids: [Int], names: [Int: String], query: String) -> [Int] {
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return ids }
        return ids.filter { id in
            guard let text = names[id] else { return false }
            return words.allSatisfy {
                text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil
            }
        }
    }

    package static func focus(in ids: [Int], keeping previous: Int?, current: Int?) -> Int? {
        if let previous, ids.contains(previous) { return previous }
        if let current, ids.contains(current) { return current }
        return ids.first
    }

    package enum Move { case left, right, up, down }

    package static func move(_ direction: Move, from focused: Int?, in ids: [Int], columns: Int) -> Int? {
        guard let focused, let index = ids.firstIndex(of: focused) else { return ids.first }
        let columns = max(1, columns)
        let destination: Int
        switch direction {
        case .left: destination = max(0, index - 1)
        case .right: destination = min(ids.count - 1, index + 1)
        case .up: destination = index >= columns ? index - columns : index
        case .down:
            let nextRow = index / columns + 1
            destination = nextRow <= (ids.count - 1) / columns ? min(ids.count - 1, index + columns) : index
        }
        return ids[destination]
    }

    package static func resizedPreview(_ image: CGImage, maxPixel: Int) async -> CGImage? {
        await TabOverviewRasterizer.shared.resize(image, maxPixel: maxPixel)
    }

    package static func pendingPDFStartsAtFirstPage(_ view: String?) async -> Bool {
        await TabOverviewRasterizer.shared.isFirstPage(view)
    }
}

/// The prepared pixels and the store state that established their source revision.
package struct TabOverviewThumbnail: Sendable {
    package let image: CGImage
    fileprivate let stamp: FileStamp
    fileprivate let fileID: Int64?
    fileprivate let cellEpoch: Int
    fileprivate let databaseEpoch: Int
}

/// Shared only while an overview is open. The store invalidates before changing the source state; a
/// publication holds this lock only while committing the already prepared pictures in the main-actor view.
package final class TabOverviewThumbnailEpoch: @unchecked Sendable {
    private let lock = NSLock()
    private var generation: UInt64 = 0

    package init() {}

    package func invalidate() { lock.withLock { generation &+= 1 } }

    fileprivate func publication() -> TabOverviewThumbnailPublication {
        lock.withLock { TabOverviewThumbnailPublication(epoch: self, generation: generation) }
    }

    fileprivate func publish(ifCurrent expected: UInt64, _ body: () -> Void) -> Bool {
        lock.withLock {
            guard generation == expected else { return false }
            body()
            return true
        }
    }
}

package struct TabOverviewThumbnailPublication: Sendable {
    fileprivate let epoch: TabOverviewThumbnailEpoch
    fileprivate let generation: UInt64

    @discardableResult
    package func commitIfCurrent(_ body: () -> Void) -> Bool {
        epoch.publish(ifCurrent: generation, body)
    }
}

package struct TabOverviewThumbnailBatch: Sendable {
    package let images: [URL: CGImage]
    package let publication: TabOverviewThumbnailPublication
}

extension ThumbnailStore {
    /// A preview for the overview can only use a thumbnail this process already knows is ready. This query does
    /// not resolve a volume, open a database, register a miss, schedule work, or touch access timestamps.
    package func tabOverviewThumbnail(_ url: URL, maxPixel: Int, applyingOrientation: Bool,
                                      expectedStamp: FileStamp? = nil) async -> TabOverviewThumbnail? {
        guard !Task.isCancelled, activity != .current, let stamp = listed[url],
              expectedStamp == nil || expectedStamp == stamp else { return nil }
        let fileID = ids[url], epoch = cellEpoch, catalogEpoch = databaseEpoch
        let payload: (jpeg: Data, info: ImageInfo)
        if let found = made[url], found.stamp == stamp {
            payload = (found.jpeg, found.info)
        } else if stored.contains(url), let fileID, case .open(let database) = disk,
                  let found = try? database.thumbnail(fileID) {
            payload = found
        } else {
            return nil
        }
        let orientation = applyingOrientation ? ImageOrientation.up : payload.info.orientation
        guard let image = await TabOverviewRasterizer.shared.decode(payload.jpeg, maxPixel: maxPixel, orientation: orientation),
              !Task.isCancelled else { return nil }
        let preview = TabOverviewThumbnail(image: image, stamp: stamp, fileID: fileID,
                                           cellEpoch: epoch, databaseEpoch: catalogEpoch)
        return isOverviewThumbnailCurrent(preview, for: url) ? preview : nil
    }

    /// Recheck all pictures and take the publication token in the same actor turn. A stamp or catalog change
    /// can still revoke this token before the main actor commits the prepared pictures.
    package func currentTabOverviewThumbnails(_ previews: [URL: TabOverviewThumbnail],
                                               epoch: TabOverviewThumbnailEpoch) -> TabOverviewThumbnailBatch {
        let publication = epoch.publication()
        guard !Task.isCancelled, activity != .current else { return TabOverviewThumbnailBatch(images: [:], publication: publication) }
        let images: [URL: CGImage] = Dictionary(uniqueKeysWithValues: previews.compactMap { url, preview in
            isOverviewThumbnailCurrent(preview, for: url) ? (url, preview.image) : nil
        })
        return TabOverviewThumbnailBatch(images: images, publication: publication)
    }

    private func isOverviewThumbnailCurrent(_ preview: TabOverviewThumbnail, for url: URL) -> Bool {
        guard activity != .current, listed[url] == preview.stamp,
              cellEpoch == preview.cellEpoch, databaseEpoch == preview.databaseEpoch else { return false }
        if made[url]?.stamp == preview.stamp { return true }
        return preview.fileID != nil && ids[url] == preview.fileID && stored.contains(url)
    }
}

/// Even an overview that is closed and reopened quickly has at most one preview conversion running.
private actor TabOverviewRasterizer {
    static let shared = TabOverviewRasterizer()

    private struct PDFPosition: Decodable { let page: Int }

    func isFirstPage(_ view: String?) -> Bool {
        // A nil session view lets the reader restore a separate per-file position on activation.
        guard !Task.isCancelled, let view else { return false }
        guard view.hasPrefix("pdf:") else { return true }
        let saved = view.dropFirst(4)
        if let page = Int(saved) { return page == 0 }
        return (try? JSONDecoder().decode(PDFPosition.self, from: Data(saved.utf8)))?.page == 0
    }

    func decode(_ jpeg: Data, maxPixel: Int, orientation: ImageOrientation) -> CGImage? {
        guard !Task.isCancelled, let image = ThumbnailMaker.decodeCell(jpeg, maxPixel: maxPixel) else { return nil }
        return ThumbnailMaker.unturned(image, from: orientation) ?? image
    }

    func resize(_ image: CGImage, maxPixel: Int) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let side = max(image.width, image.height)
        guard side > maxPixel else { return image }
        let ratio = Double(maxPixel) / Double(side)
        let width = max(1, Int((Double(image.width) * ratio).rounded()))
        let height = max(1, Int((Double(image.height) * ratio).rounded()))
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}
