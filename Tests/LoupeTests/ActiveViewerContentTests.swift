import AppKit
import LoupeCore
import LoupeRender
import PDFKit
import Testing
@testable import Loupe

@Suite(.serialized) @MainActor struct ActiveViewerContentTests {
    @Test func pdfSurvivesHidingAndReleasesItsOldCallbacksAfterReplacement() async throws {
        let recent = RecentStore(database: nil)
        let controller = makeController(recent: recent)
        let window = try #require(controller.window)
        var closed = false
        defer { if !closed { window.close() } }

        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        let document = PDFDocument()
        let image = NSImage(size: NSSize(width: 240, height: 320), flipped: false) { rect in
            NSColor.white.setFill()
            NSBezierPath.fill(rect)
            return true
        }
        for index in 0..<3 {
            document.insert(try #require(PDFPage(image: image)), at: index)
        }
        try #require(document.write(to: url))
        defer { try? FileManager.default.removeItem(at: url) }

        controller.open(url)
        controller.playbackVisibilityChanged(true, active: true)
        let first = try #require(controller.pdfReader)
        try await waitForDocument(first)
        first.canvas.displayMode = .singlePage
        first.canvas.go(to: try #require(first.canvas.document?.page(at: 1)))
        first.setScale(1.25)
        try #require(first.pageIndex == 1)
        let saved = controller.sessionTab()
        let reportFirstPage = try #require(first.onReadingPage)
        let performFirstTabAction = try #require(first.onTabAction)
        #expect(recent.shown(limit: 1).first?.index == 1)

        controller.playbackVisibilityChanged(false, active: false)
        reportFirstPage(0, 3)
        performFirstTabAction(.home)
        #expect(controller.pdfReader === first)
        #expect(first.canvas.document != nil)
        #expect(controller.sessionTab() == saved)
        #expect(recent.shown(limit: 1).first?.index == 1)

        controller.playbackVisibilityChanged(true, active: true)
        #expect(controller.pdfReader === first)
        #expect(first.pageIndex == 1)
        #expect(first.canvas.scaleFactor == 1.25)

        controller.restore(.open(saved))
        controller.playbackVisibilityChanged(true, active: true)
        let replacement = try #require(controller.pdfReader)
        #expect(replacement !== first)
        #expect(first.canvas.document == nil)
        #expect(first.superview == nil)
        reportFirstPage(0, 3)
        performFirstTabAction(.home)
        #expect(controller.pdfReader === replacement)
        #expect(recent.shown(limit: 1).first?.index == 1)

        try await waitForDocument(replacement)
        #expect(replacement.pageIndex == 1)
        #expect(replacement.canvas.scaleFactor == 1.25)
        let savedBeforeClose = controller.sessionTab()
        let reportReplacementPage = try #require(replacement.onReadingPage)
        window.close()
        closed = true
        reportReplacementPage(2, 3)
        #expect(controller.pdfReader == nil)
        #expect(replacement.superview == nil)
        #expect(replacement.canvas.document == nil)
        #expect(recent.shown(limit: 1).first?.index == 1)
        #expect(controller.sessionTab() == savedBeforeClose)
    }

    @Test func comparisonKeepsItsViewOnReturnAndItsClosedTabStaysTransient() throws {
        let controller = makeController()
        let window = try #require(controller.window)
        var closed = false
        defer { if !closed { window.close() } }
        let container = try #require(window.contentView)
        let files = ["first", "second", "third"].map { URL(fileURLWithPath: "/\($0).jpg") }
        controller.showComparison(Array(files.prefix(2)))
        controller.playbackVisibilityChanged(true, active: true)
        let first = try #require(container.subviews.compactMap { $0 as? PhotoComparisonView }.first)
        let closeFirstComparison = try #require(first.onClose)

        controller.playbackVisibilityChanged(false, active: false)
        controller.playbackVisibilityChanged(true, active: true)
        #expect(first.superview === container)
        #expect(controller.isShowingComparison)

        controller.showComparison(Array(files.suffix(2)))
        let replacement = try #require(container.subviews.compactMap { $0 as? PhotoComparisonView }.first)
        #expect(replacement !== first)
        #expect(first.superview == nil)
        #expect(first.onClose == nil)
        closeFirstComparison()
        #expect(replacement.superview === container)
        #expect(replacement.files == Array(files.suffix(2)))

        window.close()
        closed = true
        #expect(replacement.superview == nil)
        #expect(replacement.onRetry == nil)
        #expect(controller.isShowingComparison)
    }

    private func makeController(recent: RecentStore? = nil) -> ViewerWindowController {
        _ = NSApplication.shared
        let reader = FileReader(threads: 1)
        let thumbnails = ThumbnailStore(directory: nil, reader: reader, thumbSize: 64, limitBytes: 0)
        let controller = ViewerWindowController(cache: ImageCache(loader: MetalPyramidLoader(), reader: reader),
                                                thumbnails: thumbnails, thumbnailsReady: nil,
                                                positions: FolderPositions(database: nil),
                                                folderSettings: FolderSettings(database: nil), recent: recent)
        controller.window?.tabbingMode = .disallowed
        return controller
    }

    private func waitForDocument(_ reader: PDFReaderView) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while reader.canvas.document == nil, .now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(reader.canvas.document != nil)
    }
}
