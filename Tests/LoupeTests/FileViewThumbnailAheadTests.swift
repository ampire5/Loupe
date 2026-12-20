import AppKit
import HomeScreenModel
import LoupeCore
import Testing
@testable import Loupe

@MainActor struct FileViewThumbnailAheadTests {
    @Test func nativeViewportPreparesPhotosAndSubfolderCoversAhead() async throws {
        _ = NSApplication.shared
        try #require(Settings.shared.config.thumbsAhead == .folder)
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("Photos", isDirectory: true)
        let child = folder.appendingPathComponent("Child", isDirectory: true)
        let nested = child.appendingPathComponent("Nested", isDirectory: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let context = try #require(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let bitmap = NSBitmapImageRep(cgImage: try #require(context.makeImage()))
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        let photos = (0..<48).map { folder.appendingPathComponent("photo\($0).png") }
        for url in photos + [child.appendingPathComponent("cover.png"), nested.appendingPathComponent("cover.png")] {
            try png.write(to: url)
        }

        let store = ThumbnailStore(directory: root.appendingPathComponent("Cache"), reader: FileReader(threads: 1),
            thumbSize: 64, limitBytes: 1 << 20, idleDelay: .zero)
        let tab = BrowserTab(collection: BrowserCollection(start: .folder(folder)))
        let target = BrowserTabSourceTarget(tab: tab)
        let source = FolderBrowserSource(thumbnails: store, places: BrowserPlaces(database: nil), settings: nil,
            positions: FolderPositions(database: nil), recent: nil, stores: [])
        defer { source.stop() }
        source.sourceTarget = target
        source.onPilotJPEG = { _, _ in }
        let stream = source.list(.folder(folder))
        var iterator = stream.makeAsyncIterator()
        var entries: [BrowserEntry] = []
        while let listing = try await iterator.next() {
            if listing.complete {
                entries = listing.entries
                break
            }
        }

        let listedPhotos = entries.filter(\.isFile)
        try #require(listedPhotos.count == photos.count)
        let visiblePhoto = try #require(listedPhotos.first)
        let visibleFolder = try #require(entries.first { $0.kind == .folder })
        let location = try #require(ThumbnailLocation.resolve(visiblePhoto.url))
        let nestedLocation = location.subfolder("Child").subfolder("Nested")
        let started = ContinuousClock.now
        source.wantImages([visibleFolder.id, visiblePhoto.id], visible: 2, width: 100)
        let deadline = started + .seconds(5)
        var ready = 0
        var summary: FolderSummary?
        repeat {
            ready = 0
            for photo in listedPhotos where await store.status(photo.url) == .ready { ready += 1 }
            summary = await store.folderSummary(at: nestedLocation)
            if ready == photos.count, summary != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        } while .now < deadline
        print("Native work ahead: \(ready)/\(photos.count) photos, nested cover \(summary != nil), \(started.duration(to: .now))")
        #expect(await store.status(visiblePhoto.url) == .ready)
        #expect(await store.folderSummary(at: location.subfolder("Child"))?.photos == 1)
        #expect(ready == photos.count)
        #expect(summary?.photos == 1)
        #expect(await store.folderSamples(nested, limit: 1).count == 1)
    }
}
