import AppKit
@testable import HomeScreenKit
@testable import LoupeCore
import Testing
@testable import Loupe

@Suite(.serialized) @MainActor struct FileViewUpscaleThumbnailTests {
    @Test(arguments: [false, true])
    func returningToTheSameViewportUpdatesTheSavedUpscaleThumbnail(inArchive: Bool) async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent("pages", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let file = folder.appendingPathComponent("page.png")
        let context = try #require(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let bitmap = NSBitmapImageRep(cgImage: try #require(context.makeImage()))
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: file)
        let opened: URL
        let photo: URL
        let stamp: FileStamp
        if inArchive {
            opened = root.appendingPathComponent("pages.cbz")
            let zip = Process()
            zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            zip.currentDirectoryURL = folder
            zip.arguments = ["-q", opened.path, file.lastPathComponent]
            try zip.run()
            zip.waitUntilExit()
            try #require(zip.terminationStatus == 0)
            (photo, stamp) = try #require(ArchiveReader.shared.entries(of: opened).first)
        } else {
            opened = folder
            photo = try #require(fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
            stamp = try #require(FileStamp(photo.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])))
        }
        let photoID = BrowseTarget.location(for: photo).select

        let thumbnails = ThumbnailStore(directory: root.appendingPathComponent("cache"), reader: FileReader(threads: 1),
                                        thumbSize: 320, limitBytes: 1_000_000)
        await thumbnails.setOnThumbnail { url in
            Task { @MainActor in NotificationCenter.default.post(name: .thumbnailChanged, object: url) }
        }
        let folders = FolderBrowserSource(thumbnails: thumbnails, places: BrowserPlaces(database: nil), settings: nil,
                                          positions: FolderPositions(database: nil), recent: nil, stores: [])
        defer { folders.stop() }
        let collections = CollectionSource(thumbnails: thumbnails, recent: { [] }, sessions: { [] }, stashPage: { nil })
        let source = LoupeHomeSource(folders: folders, collections: collections, hasStash: { false })
        let browser = HomeBrowserView(source: source)
        browser.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        let window = NSWindow(contentRect: browser.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = browser
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        source.view = browser
        browser.show(.folder(opened), selecting: photoID)
        browser.layoutSubtreeIfNeeded()

        func image(where matches: (CGImage) -> Bool) async throws -> CGImage {
            let deadline = ContinuousClock.now + .seconds(5)
            while .now < deadline {
                if let image = browser.card(for: photoID)?.image, matches(image) { return image }
                try await Task.sleep(for: .milliseconds(15))
            }
            return try #require(browser.card(for: photoID)?.image.flatMap { matches($0) ? $0 : nil })
        }
        let original = try await image { $0.width == 32 }
        folders.isPaused = true
        let saved = SavedUpscale(source: photo, stamp: stamp)
        func savePreview(side: Int) throws {
            let stride = DecodedImage.bytesPerRow(width: side)
            let buffer = try PageAlignedBuffer(minimumLength: stride * side)
            memset(buffer.bytes, 255, stride * side)
            let pixels = DecodedImage(pixelSize: .init(width: side, height: side), bytesPerRow: stride, buffer: buffer,
                                      colorSpace: CGColorSpaceCreateDeviceRGB(), hasAlphaChannel: false)
            try saved.write(pixels, orientation: .up, model: "comic")
        }
        try savePreview(side: 64)
        NotificationCenter.default.post(name: .savedUpscaleChanged, object: photo)
        #expect(browser.card(for: photoID)?.image === original)
        folders.isPaused = false
        let firstPreview = try await image { $0.width == 64 }

        // A second save keeps the same badge and IDs, so the grid won't ask for a different card.
        try savePreview(side: 96)
        await thumbnails.discardUpscaledCell(saved)
        NotificationCenter.default.post(name: .savedUpscaleChanged, object: photo)
        #expect(browser.card(for: photoID)?.image === firstPreview)
        _ = try await image { $0.width == 96 }
    }
}
