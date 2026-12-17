import AppKit
import HomeScreenKit
import LoupeCore
import LoupeRender
import Testing
@testable import Loupe

@MainActor struct DirectFolderProgressTests {
    @Test func viewMenuFollowsVisibleFolderAndDropsOldCounts() throws {
        _ = NSApplication.shared
        let thumbnails = ThumbnailStore(directory: nil, reader: FileReader(threads: 1), thumbSize: 320, limitBytes: 0)
        let controller = ViewerWindowController(cache: ImageCache(loader: MetalPyramidLoader()), thumbnails: thumbnails,
                                                thumbnailsReady: nil, positions: FolderPositions(database: nil),
                                                folderSettings: FolderSettings(database: nil), recent: nil)
        defer { controller.window?.close() }
        controller.useDirectFolders = true
        controller.webFilePilotEnabled = true
        controller.browserVisibilityChanged(true)
        controller.startEmpty()
        let host = try #require(controller.directFolder)
        host.load(.places)
        #expect(!controller.canShowThumbsProgress)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        host.load(.folder(root))
        #expect(controller.canShowThumbsProgress)
        let progress = ThumbsProgress(paused: .user, subtreeRunning: true)
        host.folders.onProgress?(progress)
        #expect(host.header.progressDetail == progress.display)
        controller.browserVisibilityChanged(false)
        #expect(!controller.canShowThumbsProgress)
        controller.browserVisibilityChanged(true)
        #expect(controller.canShowThumbsProgress)
        #expect(host.header.progressDetail == progress.display)
        host.load(.places)
        #expect(host.header.progressDetail == nil)
        #expect(!controller.canShowThumbsProgress)
        #expect(controller.browserView == nil)
    }
}
