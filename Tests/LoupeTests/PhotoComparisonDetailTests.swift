import AppKit
import LoupeCore
import LoupeRender
import Testing
@testable import Loupe

@Suite(.serialized) @MainActor struct PhotoComparisonDetailTests {
    @Test func onlyThePaneMissingDetailShowsPreviewAtTheSameZoom() async throws {
        _ = NSApplication.shared
        let files = [URL(fileURLWithPath: "/left.jpg"), URL(fileURLWithPath: "/right.jpg")]
        var config = Config()
        config.exifOrientation = true
        let view = PhotoComparisonView(files: files, config: config, visible: true)
        // Fit is 50% in physical pixels at either backing scale. Two keyboard steps take both to 100%.
        let window = makeWindow(for: view, drawableWidth: 1024, height: 600)
        window.orderFront(nil)
        defer {
            view.stopRendering()
            window.close()
        }

        let left = Fixture(files[0], size: .init(width: 1024, height: 768))
        let right = Fixture(files[1], size: .init(width: 768, height: 1024), orientation: .right)
        try await left.upload(0)
        try await right.upload(1)
        view.receive(left.entry(goal: .preview), for: left.url) // A preview request can deliver level zero.
        view.receive(right.entry(goal: .preview), for: right.url)

        let leftCanvas = try canvas(in: view, name: "left.jpg")
        let rightCanvas = try canvas(in: view, name: "right.jpg")
        let fit = 0.5.formatted(.percent)
        let actual = 1.0.formatted(.percent)
        func check(_ left: String?, _ right: String?) {
            for (canvas, value) in [(leftCanvas, left), (rightCanvas, right)] {
                #expect(canvas.accessibilityValue() as? String == value)
                if let value {
                    let menu = canvas.superview?.subviews.compactMap { $0 as? NSPopUpButton }.first
                    #expect(menu?.title.split(whereSeparator: \.isWhitespace) == value.split(whereSeparator: \.isWhitespace))
                    #expect(menu?.isHidden == false)
                }
            }
        }

        check(fit, fit)
        for _ in 0..<2 { leftCanvas.keyDown(with: zoomKey("=", in: window)) }
        view.layoutSubtreeIfNeeded()
        let frames = [leftCanvas.frame, rightCanvas.frame]
        check(actual, "Preview · \(actual)")

        try await right.upload(0)
        check(actual, "Preview · \(actual)")
        view.receive(right.entry(goal: .full), for: right.url)
        view.layoutSubtreeIfNeeded()
        check(actual, actual)
        #expect([leftCanvas.frame, rightCanvas.frame] == frames)

        right.image.evict(finerThan: 1)
        view.receive(right.entry(goal: .preview), for: right.url)
        check(actual, "Preview · \(actual)")
        view.setVisible(false)
        check(nil, nil)
        view.receive(right.entry(goal: .preview), for: right.url)
        check(nil, nil)
        view.setVisible(true)
        view.receive(left.entry(goal: .full), for: left.url)
        view.receive(right.entry(goal: .preview), for: right.url)
        check(actual, "Preview · \(actual)")

        view.receive(right.entry(failure: "Could not read the photo."), for: right.url)
        check(actual, nil)
        #expect(rightCanvas.superview?.subviews.compactMap { $0 as? NSTextField }.contains {
            $0.stringValue == "Could not read the photo." && !$0.isHidden
        } == true)
        let replacement = Fixture(right.url, size: right.info.pixelSize, orientation: .right)
        try await replacement.upload(0)
        view.receive(replacement.entry(goal: .preview), for: replacement.url)
        check(actual, actual)
    }

    @Test func zoomMenusExposeExactCommandsAndFollowTheLinkChoice() async throws {
        _ = NSApplication.shared
        let files = [URL(fileURLWithPath: "/left.jpg"), URL(fileURLWithPath: "/right.jpg")]
        var config = Config()
        config.fitUpscale = false
        let view = PhotoComparisonView(files: files, config: config, visible: true)
        let window = makeWindow(for: view, drawableWidth: 1800, height: 760)
        defer {
            view.stopRendering()
            window.close()
        }
        let left = Fixture(files[0], size: .init(width: 6000, height: 4000))
        let right = Fixture(files[1], size: .init(width: 3000, height: 2000))
        try await left.upload(2)
        try await right.upload(1)
        view.receive(left.entry(goal: .preview), for: left.url)
        let leftCanvas = try canvas(in: view, name: "left.jpg")
        let leftZoom = try #require(leftCanvas.superview?.subviews.compactMap { $0 as? NSPopUpButton }.first)
        #expect(leftZoom.accessibilityLabel() == "Zoom for left.jpg")
        #expect(leftZoom.accessibilityRole() == .popUpButton)

        func select(_ title: String, from popup: NSPopUpButton) throws {
            let item = try #require(popup.item(withTitle: title))
            let action = try #require(item.action)
            #expect(NSApp.sendAction(action, to: item.target, from: item))
        }

        let actual = "Preview · " + 1.0.formatted(.percent)
        try select("100%", from: leftZoom)
        #expect(leftCanvas.accessibilityValue() as? String == actual)
        view.receive(right.entry(goal: .preview), for: right.url)
        let rightCanvas = try canvas(in: view, name: "right.jpg")
        let rightZoom = try #require(rightCanvas.superview?.subviews.compactMap { $0 as? NSPopUpButton }.first)
        #expect(leftCanvas.accessibilityValue() as? String == actual)
        #expect(rightCanvas.accessibilityValue() as? String == 0.30.formatted(.percent))

        let link = try #require(view.subviews.flatMap(\.subviews).flatMap(\.subviews).compactMap { $0 as? NSButton }
            .first { $0.title == "Link Pan & Zoom" })
        #expect(link.state == .off)
        link.state = .on
        link.sendAction(link.action, to: link.target)
        try select("Both at 100%", from: rightZoom)
        #expect(leftCanvas.accessibilityValue() as? String == actual)
        #expect(rightCanvas.accessibilityValue() as? String == actual)
        #expect(window.firstResponder === rightCanvas)
        try select("Fit Both", from: rightZoom)
        #expect(leftCanvas.accessibilityValue() as? String == 0.15.formatted(.percent))
        #expect(rightCanvas.accessibilityValue() as? String == 0.30.formatted(.percent))
        #expect(link.state == .on)

        let switchPane = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .shift,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\t",
            charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
        rightCanvas.keyDown(with: switchPane)
        #expect(window.firstResponder === leftCanvas)
        leftCanvas.keyDown(with: zoomKey("1", in: window, keyCode: 18))
        #expect(leftCanvas.accessibilityValue() as? String == actual)
        #expect(rightCanvas.accessibilityValue() as? String == actual)
        leftCanvas.keyDown(with: zoomKey("0", in: window, keyCode: 29))
        #expect(leftCanvas.accessibilityValue() as? String == 0.15.formatted(.percent))
        #expect(rightCanvas.accessibilityValue() as? String == 0.30.formatted(.percent))
    }

    @Test func aStretchedThumbnailUsesItsNativeResolutionAtFit() async throws {
        _ = NSApplication.shared
        let files = [URL(fileURLWithPath: "/left.jpg"), URL(fileURLWithPath: "/right.jpg")]
        var config = Config()
        config.exifOrientation = true
        config.fitUpscale = true
        let view = PhotoComparisonView(files: files, config: config, visible: true)
        let window = makeWindow(for: view, drawableWidth: 768, height: 480)
        defer {
            view.stopRendering()
            window.close()
        }

        let url = files[1]
        let info = ImageInfo(pixelSize: .init(width: 256, height: 384), typeIdentifier: "public.jpeg",
                             isProgressive: false, fileSize: 0, colorSpaceName: "sRGB", orientation: .right)
        let bitmap = try #require(CGContext(data: nil, width: 192, height: 128, bitsPerComponent: 8, bytesPerRow: 0,
                                           space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        bitmap.fill(CGRect(x: 0, y: 0, width: 192, height: 128))
        let image = try #require(bitmap.makeImage())
        let jpeg = try #require(NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [:]))
        let level = try #require(ThumbnailMaker.seedLevel(jpeg, info: info))
        let cache = ImageCache(loader: MetalPyramidLoader(), reader: FileReader(threads: 1))
        await cache.seed(url, info: info, level: level)
        let entry = try #require(await cache.entry(url))
        #expect(entry.pyramid?.finestResidentLevel == 0)
        view.receive(entry, for: url)

        let canvas = try canvas(in: view, name: "right.jpg")
        let actual = 1.0.formatted(.percent)
        #expect(canvas.accessibilityValue() as? String == "Preview · \(actual)")
        for _ in 0..<2 { canvas.keyDown(with: zoomKey("-", in: window)) }
        #expect(canvas.accessibilityValue() as? String == 0.5.formatted(.percent))

        // A thumbnail can also retain every pixel of a small original. Fit naturally shows this one at 200%.
        let small = ImageInfo(pixelSize: .init(width: 192, height: 128), typeIdentifier: "public.jpeg",
                              isProgressive: false, fileSize: 0, colorSpaceName: "sRGB")
        let fullSizeSeed = try #require(ThumbnailMaker.seedLevel(jpeg, info: small))
        await cache.seed(files[0], info: small, level: fullSizeSeed)
        let smallEntry = try #require(await cache.entry(files[0]))
        view.receive(smallEntry, for: files[0])
        let left = try self.canvas(in: view, name: "left.jpg")
        #expect(left.accessibilityValue() as? String == 2.0.formatted(.percent))
    }

    private func makeWindow(for view: PhotoComparisonView, drawableWidth: CGFloat, height: CGFloat) -> NSWindow {
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: drawableWidth + 1, height: height),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true
        window.contentView = view
        // The two drawables share the available pixel width, with a one-point divider between them.
        window.setContentSize(.init(width: drawableWidth / window.backingScaleFactor + 1, height: height))
        view.layoutSubtreeIfNeeded()
        return window
    }

    @Test func sharedZoomMenuRestoresOrdinaryTitlesWithoutAKeyComparisonWindow() throws {
        _ = NSApplication.shared
        let menu = Settings.shared.makeZoomMenu()
        let fit = try #require(menu.items.first { $0.representedObject as? String == KeyAction.fit.rawValue })
        let actual = try #require(menu.items.first { $0.representedObject as? String == KeyAction.actual100.rawValue })
        fit.title = "Fit Both"
        actual.title = "Both at 100%"

        menu.delegate?.menuNeedsUpdate?(menu)

        #expect(fit.title == "Fit")
        #expect(actual.title == "Actual Size")
    }

    @Test func aCustomZoomKeyTakesPrecedenceOverPanePanningAndReservedKeysAreOmitted() async throws {
        _ = NSApplication.shared
        let files = [URL(fileURLWithPath: "/left.jpg"), URL(fileURLWithPath: "/right.jpg")]
        let keys = KeyMap(bindings: [
            KeyBinding(keyCodes: [123], allowsRepeat: false, action: .actual100),
            KeyBinding(keyCodes: [53], allowsRepeat: false, action: .fit),
            KeyBinding(keyCodes: [48], modifiers: .shift, allowsRepeat: false, action: .actual100),
        ])
        let view = PhotoComparisonView(files: files, config: Config(), visible: true, keys: { keys })
        let window = makeWindow(for: view, drawableWidth: 1024, height: 600)
        defer {
            view.stopRendering()
            window.close()
        }
        let left = Fixture(files[0], size: .init(width: 1024, height: 768))
        try await left.upload(0)
        view.receive(left.entry(goal: .full), for: left.url)
        let leftCanvas = try canvas(in: view, name: "left.jpg")
        let rightCanvas = try canvas(in: view, name: "right.jpg")
        let popup = try #require(leftCanvas.superview?.subviews.compactMap { $0 as? NSPopUpButton }.first)
        let menu = try #require(popup.menu)
        menu.delegate?.menuNeedsUpdate?(menu)
        #expect(popup.item(withTitle: "Fit")?.keyEquivalent == "")
        #expect(popup.item(withTitle: "100%")?.keyEquivalent == "←")

        view.focus()
        leftCanvas.keyDown(with: zoomKey("\u{F702}", in: window, keyCode: 123))
        #expect(leftCanvas.accessibilityValue() as? String == 1.0.formatted(.percent))
        let switchPane = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .shift,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\t",
            charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
        leftCanvas.keyDown(with: switchPane)
        #expect(window.firstResponder === rightCanvas)
    }

    @Test func aFailedPhotoOffersRetryOnItsOwnPane() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let left = directory.appendingPathComponent("left.jpg"), right = directory.appendingPathComponent("right.jpg")
        let bitmap = try #require(CGContext(data: nil, width: 32, height: 24, bitsPerComponent: 8, bytesPerRow: 0,
                                           space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try #require(bitmap.makeImage())
        let jpeg = try #require(NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [:]))
        try jpeg.write(to: left)

        let files = [left, right]
        var config = Config()
        config.fitUpscale = false
        let view = PhotoComparisonView(files: files, config: config, visible: true)
        let window = makeWindow(for: view, drawableWidth: 1024, height: 600)
        let reader = FileReader(threads: 1)
        let cache = ImageCache(loader: MetalPyramidLoader(), reader: reader)
        let thumbnails = ThumbnailStore(directory: nil, reader: reader, thumbSize: 64, limitBytes: 0)
        let session = ViewerSession(cache: cache, thumbnails: thumbnails, positions: FolderPositions(database: nil))
        defer {
            session.close()
            view.stopRendering()
            window.close()
        }
        var requested: [URL] = []
        view.onRetry = { [weak session, weak view] url in
            requested.append(url)
            session?.retryComparisonPhoto(url) { [weak view] entry in view?.finishRetry(entry, for: url) }
        }
        session.screenSize = .init(width: 1024, height: 600)
        session.showComparison(files) { [weak view] entry, url in view?.receive(entry, for: url) }
        session.setActivity(active: true, visible: true, lastActive: 1)

        let leftCanvas = try canvas(in: view, name: "left.jpg")
        let rightCanvas = try canvas(in: view, name: "right.jpg")
        func retry(in canvas: NSView) -> NSButton? {
            canvas.superview?.subviews.compactMap { $0 as? NSButton }.first { $0.title == "Retry" && !$0.isHidden }
        }
        try #require(await waitUntil { retry(in: rightCanvas) != nil && leftCanvas.accessibilityValue() != nil })
        let button = try #require(retry(in: rightCanvas))
        #expect(button.accessibilityLabel() == "Retry right.jpg")
        #expect(retry(in: leftCanvas) == nil)
        leftCanvas.keyDown(with: zoomKey("=", in: window))
        let leftScale = try #require(leftCanvas.accessibilityValue() as? String)

        // The first retry finds a version that still cannot be decoded and leaves a single usable retry action.
        try Data("Invalid JPEG data".utf8).write(to: right)
        button.sendAction(button.action, to: button.target)
        button.sendAction(button.action, to: button.target)
        #expect(requested == [right])
        #expect(button.isHidden)
        #expect(window.firstResponder === rightCanvas)
        try #require(await waitUntil { !button.isHidden })
        #expect(leftCanvas.accessibilityValue() as? String == leftScale)

        try jpeg.write(to: right, options: .atomic)
        button.sendAction(button.action, to: button.target)
        try #require(await waitUntil { rightCanvas.accessibilityValue() != nil })
        #expect(button.isHidden)
        #expect(requested == [right, right])
        #expect(leftCanvas.accessibilityValue() as? String == leftScale)
    }

    @Test func retryRecoveryKeepsTheUntouchedPaneFitAndAStoppedViewStaysStopped() async throws {
        _ = NSApplication.shared
        let files = [URL(fileURLWithPath: "/left.jpg"), URL(fileURLWithPath: "/right.jpg")]
        var config = Config()
        config.fitUpscale = false
        let view = PhotoComparisonView(files: files, config: config, visible: true)
        let window = makeWindow(for: view, drawableWidth: 1200, height: 600)
        defer {
            view.stopRendering()
            window.close()
        }
        let left = Fixture(files[0], size: .init(width: 6000, height: 4000))
        let right = Fixture(files[1], size: .init(width: 300, height: 200))
        try await left.upload(3)
        try await right.upload(0)
        view.receive(left.entry(goal: .preview), for: left.url)
        view.receive(right.entry(failure: "Read failed"), for: right.url)
        let leftCanvas = try canvas(in: view, name: "left.jpg")
        let rightCanvas = try canvas(in: view, name: "right.jpg")
        let button = try #require(rightCanvas.superview?.subviews.compactMap { $0 as? NSButton }.first { $0.title == "Retry" })
        let originalScale = try #require(leftCanvas.accessibilityValue() as? String)
        #expect(originalScale == 0.1.formatted(.percent))
        view.onRetry = { _ in }
        button.sendAction(button.action, to: button.target)
        view.finishRetry(right.entry(goal: .full), for: right.url)
        #expect(leftCanvas.accessibilityValue() as? String == originalScale)
        #expect(rightCanvas.accessibilityValue() as? String == 1.0.formatted(.percent))

        view.receive(right.entry(failure: "Read failed again"), for: right.url)
        button.sendAction(button.action, to: button.target)
        view.stopRendering()
        view.setVisible(true) // A callback already queued when the tab closed.
        view.finishRetry(right.entry(goal: .full), for: right.url)
        view.receive(right.entry(goal: .full), for: right.url)
        #expect(leftCanvas.accessibilityValue() == nil)
        #expect(rightCanvas.accessibilityValue() == nil)
    }

    @Test func retryQueuedBeforeHidingDoesNotReachTheNewVisibilityInterval() async {
        let reader = FileReader(threads: 1)
        let cache = ImageCache(loader: MetalPyramidLoader(), reader: reader)
        let thumbnails = ThumbnailStore(directory: nil, reader: reader, thumbSize: 64, limitBytes: 0)
        let session = ViewerSession(cache: cache, thumbnails: thumbnails, positions: FolderPositions(database: nil))
        defer { session.close() }
        let files = [URL(fileURLWithPath: "/left.jpg"), URL(fileURLWithPath: "/right.jpg")]
        session.showComparison(files) { _, _ in }
        session.setActivity(active: true, visible: true, lastActive: 1)
        var staleCompletion = false
        session.retryComparisonPhoto(files[1]) { _ in staleCompletion = true }
        session.setActivity(active: false, visible: false, lastActive: 1)
        session.setActivity(active: true, visible: true, lastActive: 2)

        var currentCompletion = false
        session.retryComparisonPhoto(files[1]) { _ in currentCompletion = true }
        #expect(await waitUntil { currentCompletion })
        #expect(!staleCompletion)
    }

    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    private func canvas(in view: PhotoComparisonView, name: String) throws -> NSView {
        try #require(view.subviews.flatMap(\.subviews).first {
            $0.accessibilityRole() == .image && $0.accessibilityLabel()?.hasPrefix(name) == true
        })
    }

    private func zoomKey(_ character: String, in window: NSWindow, keyCode: UInt16 = 24) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                         windowNumber: window.windowNumber, context: nil, characters: character,
                         charactersIgnoringModifiers: character, isARepeat: false, keyCode: keyCode)!
    }

    private struct Fixture {
        let url: URL
        let info: ImageInfo
        let image: TiledImage

        init(_ url: URL, size: PixelSize, orientation: ImageOrientation = .up) {
            self.url = url
            info = ImageInfo(pixelSize: size, typeIdentifier: "public.jpeg", isProgressive: false,
                             fileSize: 0, colorSpaceName: "sRGB", orientation: orientation)
            image = TiledImage.empty(grid: TileGrid(imageSize: size), colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        }

        func upload(_ level: Int) async throws {
            let size = image.grid.levelSize(level)
            let stride = size.width * 4
            let buffer = try PageAlignedBuffer(minimumLength: stride * size.height)
            memset(buffer.bytes, 255, stride * size.height)
            let pixels = DecodedImage(pixelSize: size, bytesPerRow: stride, buffer: buffer,
                                      colorSpace: image.colorSpace, hasAlphaChannel: false)
            try await image.upload(LevelImage(image: pixels, level: level))
        }

        func entry(goal: CacheGoal? = nil, failure: String? = nil) -> CacheEntryView<TiledImage> {
            CacheEntryView(url: url, info: info, pyramid: image, failure: failure, decoderName: nil,
                           timings: LoadTimings(), state: goal)
        }
    }
}
