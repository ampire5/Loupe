import AppKit
import ImageIO
import LoupeCore
import LoupeRender
import Testing
import UniformTypeIdentifiers
@testable import Loupe

@Suite(.serialized)
@MainActor struct SpreadUpscaleTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LOUPE_TEST_SPREAD_MODEL"] != nil), arguments: ["cbz", "cbr"])
    func bothPagesReachTheRendererWithTheirOwnUpscale(ext: String) async throws {
        let app = NSApplication.shared
        let policy = app.activationPolicy()
        app.setActivationPolicy(.accessory)
        defer { app.setActivationPolicy(policy) }
        app.finishLaunching()
        let model = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["LOUPE_TEST_SPREAD_MODEL"]))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let height = 640
        let widths = [384, 512, 448]
        let names = widths.indices.map { "page-\($0).png" }
        let archive = folder.appendingPathComponent("pages.\(ext)")
        if ext == "cbr" {
            // A solid RAR5 with three generated RGB panels of the same sizes as the ZIP fixture.
            let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Fixtures")
            try FileManager.default.copyItem(at: fixtures.appendingPathComponent("three-pages.cbr"), to: archive)
        } else {
            for (width, name) in zip(widths, names) {
                let file = folder.appendingPathComponent(name)
                let alpha: CGImageAlphaInfo = width == widths[1] ? .premultipliedLast : .noneSkipLast
                let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: alpha.rawValue))
                if alpha == .premultipliedLast { ctx.clear(CGRect(x: 0, y: 0, width: width, height: height)) }
                ctx.setFillColor(gray: 1, alpha: 1)
                ctx.fill(CGRect(x: 8, y: 12, width: width / 2, height: 118))
                let dest = try #require(CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil))
                CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), nil)
                try #require(CGImageDestinationFinalize(dest))
            }
            let zip = Process()
            zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            zip.currentDirectoryURL = folder
            zip.arguments = ["-q", archive.lastPathComponent] + names
            try zip.run()
            zip.waitUntilExit()
            try #require(zip.terminationStatus == 0)
        }
        let files = try names.map { try #require(ArchivePath.url(archive: archive, entry: $0)) }
        let reader = FileReader(threads: 1)
        let cache = ImageCache(loader: MetalPyramidLoader(), reader: reader)
        let session = ViewerSession(cache: cache, thumbnails: ThumbnailStore(directory: nil, reader: reader,
            thumbSize: 120, limitBytes: 0), positions: FolderPositions(database: nil))
        let view = ViewerView(session: session, resampling: ResampleSettings(config: Config()))
        defer { view.teardown(); session.close() }
        var config = Config()
        config.spread = true
        session.spreadRules = { _ in SpreadRules(config: config) }
        let settings = FolderSettings(database: nil)
        settings.setUpscaleModel(model, for: folder)
        let viewer = view.neuralUpscale
        viewer.folderSettings = settings
        viewer.refreshFolderRule(archive)
        viewer.reload()
        let scanDeadline = ContinuousClock.now + .seconds(45)
        while viewer.scanning && .now < scanDeadline { try await Task.sleep(for: .milliseconds(25)) }
        try #require(viewer.selected?.url.path == model.path)
        let factor = viewer.scale.rawValue
        let saveKey = "loupe.upscale-auto-save"
        let previous = UserDefaults.standard.object(forKey: saveKey)
        defer { UserDefaults.standard.set(previous, forKey: saveKey) }
        let depthKey = "loupe.upscale-lookahead"
        let previousDepth = UserDefaults.standard.object(forKey: depthKey)
        defer { UserDefaults.standard.set(previousDepth, forKey: depthKey) }
        viewer.setLookaheadDepth(1)
        viewer.setAutoSave(true)
        viewer.setEnabled(true)
        view.setUpscaleVisibility(true, active: true)
        viewer.onChange = { [weak view] in view?.sessionDidChange() }
        session.onChange = { [weak view] in view?.sessionDidChange() }
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 360, height: 220),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.level = .floating
        window.center()
        window.contentView = view
        window.orderFrontRegardless()
        window.displayIfNeeded()
        CATransaction.flush()
        defer { window.orderOut(nil) }
        session.screenSize = .init(width: 200, height: 130)
        session.setActivity(active: true, visible: true, lastActive: 1)
        session.open(archive)
        var copies: [SavedUpscale] = []
        for file in files.prefix(2) {
            copies.append(SavedUpscale(source: file, stamp: try await reader.stamp(file, priority: 0)))
        }
        let deadline = ContinuousClock.now + .seconds(45)
        while .now < deadline {
            let pages = view.panIndicatorsView.pages
            if pages.first.upscaleImage != nil, pages.second?.upscaleImage != nil, copies.allSatisfy(\.exists) { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        func check(_ widths: [Int]) throws {
            let pages = view.panIndicatorsView.pages
            let other = try #require(pages.second)
            for (page, width) in zip([pages.first, other], widths) {
                #expect(page.showsUpscaleAtFit)
                #expect(page.image?.grid.imageSize.width == width)
                #expect(page.upscaleImage?.grid.imageSize == PixelSize(width: width * factor, height: height * factor))
            }
            #expect(pages.first.rect.maxX == other.rect.minX)
        }
        try check([384, 512])
        if ext == "cbz" {
            let companion = view.panIndicatorsView.pages.second
            #expect(companion?.image?.hasAlpha == true)
            #expect(companion?.upscaleImage?.hasAlpha == false)
        }
        #expect(session.upscaleLookahead(depth: 1) == [files[2]])
        let savedBoth = copies.allSatisfy(\.exists)
        #expect(savedBoth)
        let nextCopy = SavedUpscale(source: files[2], stamp: try await reader.stamp(files[2], priority: 0))
        let aheadDeadline = ContinuousClock.now + .seconds(30)
        while !nextCopy.exists && .now < aheadDeadline { try await Task.sleep(for: .milliseconds(25)) }
        #expect(nextCopy.exists)
        viewer.setShowsOriginal(true)
        #expect(view.panIndicatorsView.pages.first.upscaleImage == nil)
        #expect(view.panIndicatorsView.pages.second?.upscaleImage == nil)
        view.setFrameStatsEnabled(true)
        viewer.setShowsOriginal(false)
        let presentedDeadline = ContinuousClock.now + .seconds(5)
        while view.frameStats().gpuP50 == nil && .now < presentedDeadline {
            // WindowServer may discard the first drawable while mapping the window.
            view.setBackground(config.background)
            CATransaction.flush()
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(view.frameStats().gpuP50 != nil)
        config.spreadRightToLeft = true
        session.updateSpreadRules()
        let flipDeadline = ContinuousClock.now + .seconds(3)
        while view.panIndicatorsView.pages.first.image?.grid.imageSize.width != 512 && .now < flipDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try check([512, 384])
        try #require(session.go(by: 1))
        let nextDeadline = ContinuousClock.now + .seconds(45)
        while .now < nextDeadline {
            let pages = view.panIndicatorsView.pages
            if pages.second == nil, pages.first.upscaleImage?.grid.imageSize.width == 448 * factor { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(view.panIndicatorsView.pages.second == nil)
        #expect(view.panIndicatorsView.pages.first.upscaleImage?.grid.imageSize.width == 448 * factor)
    }
}
