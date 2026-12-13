#if DEBUG
import AppKit
import HomeScreenModel
import ImageIO
import QuartzCore
import LoupeCore
import LoupeRender
import Synchronization

/// Real CAMetalDrawable presentation verification under NSApplication.run, with generated temporary images only.
@MainActor enum FileViewHistoryBench {
    private enum Failure: Error { case missingValue, failedCheck }
    private nonisolated static func require<T>(_ value: T?) throws -> T {
        guard let value else { throw Failure.missingValue }; return value
    }
    private nonisolated static func check(_ value: Bool) throws { if !value { throw Failure.failedCheck } }
    static func run() async -> Never {
        do { try await checks(); print("HISTORY PRESENT BENCH PASS"); exit(0) }
        catch { fputs("HISTORY PRESENT BENCH FAIL: \(error)\n", stderr); exit(1) }
    }
    private static func checks() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let folder = dir.appendingPathComponent("photos", isDirectory: true)
        let files = (1...100).map { folder.appendingPathComponent(String(format: "%03d.png", $0)) }
        let a = files[0], b = files[99]
        let positions = try await Task.detached(priority: .utility) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let context = try require(CGContext(data: nil, width: 256, height: 192, bitsPerComponent: 8, bytesPerRow: 1024,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.setFillColor(red: 0, green: 0.3, blue: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 256, height: 192))
            let image = try require(context.makeImage())
            let destination = try require(CGImageDestinationCreateWithURL(a as CFURL, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, nil)
            try check(CGImageDestinationFinalize(destination))
            for url in files.dropFirst() { try FileManager.default.linkItem(at: a, to: url) }
            return FolderPositions(database: try StateDatabase(directory: dir.appendingPathComponent("state")))
        }.value
        let reader = FileReader(threads: 1)
        let cache = ImageCache(loader: MetalPyramidLoader(), reader: reader, pool: DecodePool(), limits: CacheLimits(config: Config()))
        let thumbs = ThumbnailStore(directory: nil, reader: reader, thumbSize: 320, limitBytes: 0)
        let folderSettings = FolderSettings(database: nil)
        folderSettings.set("spread", "no", for: folder)
        let controller = ViewerWindowController(cache: cache, thumbnails: thumbs, thumbnailsReady: nil,
            positions: positions, folderSettings: folderSettings, recent: nil)
        let session = controller.session
        let window = try require(controller.window)
        func findView(_ root: NSView) -> ViewerView? {
            if let view = root as? ViewerView { return view }
            for child in root.subviews { if let found = findView(child) { return found } }
            return nil
        }
        let view = try require(window.contentView.flatMap(findView))
        defer { session.close(); view.teardown(); window.close() }
        let screen = try require(window.screen ?? NSScreen.main).visibleFrame
        let width = min(screen.width / 2, 720), height = min(screen.height, 540)
        window.setFrame(CGRect(x: screen.minX, y: screen.minY, width: width, height: height), display: true)
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        window.contentView?.layoutSubtreeIfNeeded()
        CATransaction.flush()
        session.setActivity(active: true, visible: true, lastActive: 1)
        session.open(a)
        let deadline = ContinuousClock.now + .seconds(8)
        var first: Date?
        while first == nil, ContinuousClock.now < deadline {
            first = await positions.fileViews.lastViewed([a])[a]
            try? await Task.sleep(for: .milliseconds(10))
        }
        if first == nil { print("HISTORY DIAGNOSTIC visible=\(window.isVisible) occlusion=\(window.occlusionState.rawValue) hidden=\(view.isHiddenOrHasHiddenAncestor) entry=\(String(describing: session.entry?.url)) image=\(session.image != nil) transform=\(session.transform)") }
        try check(first != nil)
        try check(await positions.fileViews.lastViewed([b])[b] == nil)
        for _ in 0..<3 { view.sessionDidChange() }
        try check(await positions.fileViews.lastViewed([a])[a] == first)
        view.isHidden = true
        session.open(b)
        let hiddenDeadline = ContinuousClock.now + .seconds(3)
        while session.entry?.url != b, ContinuousClock.now < hiddenDeadline { try? await Task.sleep(for: .milliseconds(10)) }
        try? await Task.sleep(for: .milliseconds(100))
        try check(await positions.fileViews.lastViewed([b])[b] == nil)
        view.isHidden = false
        let revealDeadline = ContinuousClock.now + .seconds(5)
        var second: Date?
        while second == nil, ContinuousClock.now < revealDeadline {
            second = await positions.fileViews.lastViewed([b])[b]
            try? await Task.sleep(for: .milliseconds(10))
        }
        try check(second != nil)
        try check(await positions.fileViews.lastViewed([a])[a] == first)
        let dates = try require(await positions.fileViews.read(files).completeDates)
        try check(ViewingCoverage.snapshot(order: files, dates: dates)?.seen == IndexSet([0, 99]))
        try check(PhotoMarks.unseen(order: files, history: .complete(dates), modified: { _ in nil }).count == 98)
        try check(positions.fileName(in: folder) == b.lastPathComponent)
        print("HISTORY PRESENT BENCH 001 → 100 covered 2/100, with 98 gaps and the position at 100")

        let comparisonFiles = [files[29], files[59]]
        let comparison = PhotoComparisonView(files: comparisonFiles, config: Config(), visible: false, history: positions.fileViews)
        let comparisonWindow = NSWindow(contentRect: CGRect(x: screen.minX + width, y: screen.minY, width: width, height: height),
                                        styleMask: [.titled, .closable], backing: .buffered, defer: false)
        comparisonWindow.isReleasedWhenClosed = false
        comparisonWindow.contentView = comparison
        let comparisonSession = ViewerSession(cache: cache, thumbnails: thumbs, positions: positions)
        defer { comparison.stopRendering(); comparisonSession.close(); comparisonWindow.close() }
        comparisonSession.setActivity(active: false, visible: true, lastActive: 2)
        comparisonSession.showComparison(comparisonFiles) { [weak comparison] entry, url in
            comparison?.receive(entry, for: url)
        }
        try? await Task.sleep(for: .milliseconds(100))
        try check(await positions.fileViews.lastViewed(comparisonFiles).isEmpty)
        comparisonWindow.orderFront(nil)
        comparisonWindow.contentView?.layoutSubtreeIfNeeded()
        CATransaction.flush()
        comparison.setVisible(true)
        comparisonSession.refreshComparisonEntries()
        let compareDeadline = ContinuousClock.now + .seconds(5)
        var compared: [URL: Date] = [:]
        while compared.count < 2, ContinuousClock.now < compareDeadline {
            compared = await positions.fileViews.lastViewed(comparisonFiles)
            try? await Task.sleep(for: .milliseconds(10))
        }
        try check(compared.count == 2)
        comparison.setVisible(false)
        comparisonWindow.orderOut(nil)
        comparisonWindow.orderFront(nil)
        comparison.setVisible(true)
        comparisonSession.refreshComparisonEntries()
        try? await Task.sleep(for: .milliseconds(100))
        try check(await positions.fileViews.lastViewed(comparisonFiles) == compared)
        try check(await positions.fileViews.lastViewed([a, b]) == dates)
        positions.flush()
        print("HISTORY PRESENT BENCH visible, hidden, refinement, reveal and separate comparison window checks completed")
        if CommandLine.arguments.contains("--during-photo-transition") {
            comparisonWindow.orderOut(nil)
            try await checkTransitionHistory(view: view, window: window, history: positions.fileViews,
                                             outgoing: b, incoming: files[98], original: dates)
        }
    }

    private static func checkTransitionHistory(view: ViewerView, window: NSWindow, history: FileViewHistory,
                                               outgoing: URL, incoming: URL, original: [URL: Date]) async throws {
        let priorPath = outgoing.quicklyStandardized.path
        let nextPath = incoming.quicklyStandardized.path
        let proof = Mutex((captured: false, visiblePresentations: [Date]()))
        var completed = false
        view.onPhotoTransitionResolved = { _, presented in completed = presented }
        view.setPhotoTransitionBenchPresentation { frame, outcome in
            guard case .presented(let time) = outcome, time > 0 else { return }
            let path = frame.owner?.quicklyStandardized.path
            proof.withLock { state in
                if path == priorPath && frame.captured { state.captured = true }
                if path == nextPath, frame.visible, let progress = frame.fraction, progress > 0, progress < 1,
                   state.visiblePresentations.count < 64 {
                    state.visiblePresentations.append(Date(timeIntervalSinceNow: time - CACurrentMediaTime()))
                }
            }
        }
        defer {
            view.onPhotoTransitionResolved = nil
            view.setPhotoTransitionBenchPresentation(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        try check(window.makeFirstResponder(view))
        // The photo may still be key and its display link idle. Force a plain draw with its existing settings.
        view.setTransparency(TransparencySettings(config: Settings.shared.config))
        let ready = ContinuousClock.now + .seconds(5)
        while !proof.withLock({ $0.captured }) || !window.isKeyWindow {
            if ContinuousClock.now >= ready {
                print("HISTORY TRANSITION DIAGNOSTIC outgoing capture or key window unavailable")
                throw Failure.failedCheck
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        try check(await history.lastViewed([incoming])[incoming] == nil)
        let time = ProcessInfo.processInfo.systemUptime
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let key = try require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: time,
                windowNumber: window.windowNumber, context: nil, characters: "\u{f702}",
                charactersIgnoringModifiers: "\u{f702}", isARepeat: false, keyCode: 123))
            window.sendEvent(key)
        }
        let finish = ContinuousClock.now + .seconds(5)
        var receipt: Date?
        while ContinuousClock.now < finish {
            receipt = await history.lastViewed([incoming])[incoming]
            if completed, receipt != nil, proof.withLock({ !$0.visiblePresentations.isEmpty }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let matchingEffect = receipt.map { date in
            proof.withLock { $0.visiblePresentations.contains { abs($0.timeIntervalSince(date)) < 0.004 } }
        } == true
        print("HISTORY TRANSITION DIAGNOSTIC matching visible effect \(matchingEffect), completed \(completed), receipt \(receipt != nil)")
        try check(matchingEffect && completed)
        try check(await history.lastViewed(Array(original.keys)) == original)
        view.sessionDidChange()
        try await Task.sleep(for: .milliseconds(50))
        try check(await history.lastViewed([incoming])[incoming] == receipt)
        print("HISTORY TRANSITION BENCH confirmed a real incoming frame without duplicating either receipt")
    }
}
#endif
