import AppKit
import LoupeCore
import LoupeRender
import Testing
@testable import Loupe

@MainActor struct ViewerFolderWatchVisibilityTests {
    @Test func coveredViewerDefersFolderChangesUntilReturn() async throws {
        _ = NSApplication.shared
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let pixel = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII="))
        let first = folder.appendingPathComponent("first.png", isDirectory: false)
        let second = folder.appendingPathComponent("second.png", isDirectory: false)
        let third = folder.appendingPathComponent("third.png", isDirectory: false)
        try pixel.write(to: first)
        let reader = FileReader(threads: 1)
        let session = ViewerSession(cache: ImageCache(loader: MetalPyramidLoader(), reader: reader),
            thumbnails: ThumbnailStore(directory: nil, reader: reader, thumbSize: 64, limitBytes: 0),
            positions: FolderPositions(database: nil))
        defer { session.close() }
        session.setActivity(active: true, visible: true, lastActive: 1)
        session.open(first)
        try await Task.sleep(for: .milliseconds(500))

        func waitFor(_ count: Int) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while session.playlist?.files.count != count, .now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(session.playlist?.files.count == count)
        }
        // Confirm the ordinary watcher is running and delivers a directory event.
        try pixel.write(to: second)
        try await waitFor(2)
        session.setPhotosViewerVisible(false)
        session.setActivity(active: false, visible: false, lastActive: 1)
        session.setActivity(active: true, visible: true, lastActive: 2)
        try pixel.write(to: third)
        try await Task.sleep(for: .seconds(1))
        #expect(session.playlist?.files.count == 2)

        session.setPhotosViewerVisible(true)
        try await waitFor(3)
    }
}
