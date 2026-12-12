#if DEBUG
import AppKit
import LoupeCore
import LoupeRender
import PDFKit

/// Measures the production overview in real AppKit windows, with fixture setup outside every timed interval.
@MainActor enum TabOverviewBench {
    static func run(first: URL, second: URL, pdf: URL, video: URL,
                    sources: ((ViewerWindowController, Int) -> TabOverviewSources)? = nil,
                    visibility: ((ViewerWindowController, Bool) -> Void)? = nil,
                    thumbnailInvalidations: ((ThumbnailStore, TabOverviewThumbnailEpoch) async -> AsyncStream<Void>)? = nil,
                    useWindowInput: Bool = false) async -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        if useWindowInput, !AppDelegate.checkTabOverviewMenuRoute() { fail("Window menu action route") }
        let photos = [first, second]
        let urls = photos + [pdf, video]
        print("tabs\tround\taction\tmain-thread-ms")
        for count in [1, 15, 30] {
            let reader = FileReader(threads: 1)
            let cache = ImageCache(loader: MetalPyramidLoader(), reader: reader)
            let thumbs = ThumbnailStore(directory: nil, reader: reader, thumbSize: 320, limitBytes: 0)
            let positions = FolderPositions(database: nil)
            let settings = FolderSettings(database: nil)
            let history = positions.fileViews
            let registry = WindowRegistry()
            registry.tabOverviewSources = sources
            registry.onTabOverviewVisibilityChange = visibility
            registry.tabOverviewThumbnailInvalidations = thumbnailInvalidations
            await thumbs.setOnThumbnail { url in
                Task { @MainActor in NotificationCenter.default.post(name: .thumbnailChanged, object: url) }
            }
            registry.makeController = { [unowned registry] in
                let controller = ViewerWindowController(cache: cache, thumbnails: thumbs, thumbnailsReady: nil,
                    positions: positions, folderSettings: settings, recent: nil)
                registry.add(controller)
                return controller
            }
            let anchor = registry.makeController!()
            guard let window = anchor.window else { fail("missing anchor window") }
            window.tabbingMode = .disallowed
            window.setContentSize(NSSize(width: 1050, height: 720))
            window.center()
            anchor.showWindow(nil)
            window.tabbingMode = .preferred
            anchor.bringToFront()
            anchor.open(first)
            await wait("photo tab") { anchor.session.image != nil }
            var deferred: [ViewerWindowController] = []
            var deferredPDF: (first: ViewerWindowController, later: ViewerWindowController)?
            if count > 1 {
                let other = addTab(to: window, registry: registry)
                other.bringToFront()
                other.open(second)
                await wait("second photo tab") { other.session.image != nil }
                let document = addTab(to: window, registry: registry)
                document.bringToFront()
                document.open(pdf)
                await wait("PDF tab") { document.pdfReader?.canvas.document != nil }
                if useWindowInput, let pdfReader = document.pdfReader, let pdfWindow = document.window {
                    pdfReader.focus()
                    pdfReader.showNavigation(.pages, pinned: false)
                    await wait("floating PDF navigation") {
                        !pdfReader.navigation.isHidden && pdfReader.navigation.frame.minX > 0
                    }
                    show(registry, window: pdfWindow)
                    guard registry.tabOverview(in: pdfWindow) != nil else { fail("overview over PDF") }
                    pdfWindow.sendEvent(keyEvent(53, characters: "\u{1b}", in: pdfWindow))
                    let repeated = keyEvent(53, characters: "\u{1b}", isRepeat: true, in: pdfWindow)
                    pdfWindow.sendEvent(repeated)
                    guard registry.tabOverview(in: pdfWindow) == nil,
                          !pdfReader.navigation.isHidden,
                          pdfReader.navigation.layer?.animation(forKey: "hiding") == nil else {
                        fail("Escape repeat reached PDF navigation")
                    }
                    pdfWindow.sendEvent(keyEvent(53, characters: "\u{1b}", type: .keyUp, in: pdfWindow))
                    pdfWindow.sendEvent(keyEvent(53, characters: "\u{1b}", in: pdfWindow))
                    guard pdfReader.navigation.isHidden ||
                          pdfReader.navigation.layer?.animation(forKey: "hiding") != nil else {
                        fail("fresh Escape did not reach PDF navigation")
                    }
                }
                let browser = addTab(to: window, registry: registry)
                browser.bringToFront()
                browser.startBrowsing(first.deletingLastPathComponent())
                let home = addTab(to: window, registry: registry)
                home.bringToFront()
                home.showHome(tab: .recent)
                registry.openComparison(photos, from: anchor)
                guard registry.controllers.last?.isShowingComparison == true else { fail("comparison tab") }
                let firstPDF = addTab(to: window, registry: registry)
                let laterPDF = addTab(to: window, registry: registry)
                firstPDF.restore(.lazy(.file(path: pdf.path, view: "pdf:0")))
                laterPDF.restore(.lazy(.file(path: pdf.path, view: "pdf:1")))
                deferredPDF = (firstPDF, laterPDF)
                deferred += [firstPDF, laterPDF]
                let movie = addTab(to: window, registry: registry)
                movie.restore(.lazy(.file(path: video.path, view: nil)))
                deferred.append(movie)
                while registry.controllers.count < count {
                    let tab = addTab(to: window, registry: registry)
                    tab.restore(.lazy(.file(path: photos[deferred.count % photos.count].path, view: nil)))
                    deferred.append(tab)
                }
                anchor.bringToFront()
                guard let stamp = try? await reader.stamp(pdf, priority: ReadPriority.background) else { fail("PDF fixture stamp") }
                let request = ThumbnailRequest(files: [pdf], current: 0, visible: [0], isKey: false, visibleOnly: true)
                await thumbs.setRequest(window: -1, request, stamps: [pdf: stamp])
                await waitAsync("ready PDF cover") { await thumbs.status(pdf) == .ready }
            }
            await wait("native group of \(count)") {
                (window.tabGroup?.windows.count ?? 1) == count && (window.tabGroup?.selectedWindow ?? window) === window
            }
            // Let the already-visible source settle before taking the history and activity baseline.
            _ = await history.lastViewed(urls)
            var peakPreviewBytes = 0
            for round in 1...5 {
                let ranks = registry.controllers.map(registry.activityRank)
                let before = await history.lastViewed(urls)
                let firstResponder = window.firstResponder
                time(count, round, round == 1 ? "show-first" : "show-return") {
                    show(registry, window: window)
                    window.contentView?.layoutSubtreeIfNeeded()
                }
                guard let overview = registry.tabOverview(in: window) else { fail("overview did not open") }
                let nativeIDs = (window.tabGroup?.windows ?? [window]).compactMap {
                    ($0.windowController as? ViewerWindowController)?.session.cacheID.raw
                }
                guard overview.filteredIDs == nativeIDs, nativeIDs.count == count,
                      overview.focusedID == anchor.session.cacheID.raw else { fail("native tab order or initial focus") }
                if count > 1 {
                    let kinds = Set(overview.filteredKinds)
                    guard Set([TabOverviewCard.Kind.pdf, .comparison, .home, .fileView, .video]).isSubset(of: kinds) else {
                        fail("missing media types in overview")
                    }
                }
                await wait("overview previews settled") { !overview.isPreviewWorkPending }
                peakPreviewBytes = max(peakPreviewBytes, overview.loadedPreviewBytes)
                time(count, round, "filter-empty") { overview.updateSearchForBench("no-such-overview-fixture-307b") }
                guard overview.filteredIDs.isEmpty, overview.focusedID == nil else { fail("no-match search") }
                time(count, round, "filter-reset") { overview.updateSearchForBench("") }
                guard overview.filteredIDs == nativeIDs else { fail("search changed native order") }
                time(count, round, "arrow-right") {
                    key(124, characters: "\u{f703}", window: window, overview: overview, useWindowInput: useWindowInput)
                }
                if count > 1, overview.focusedID == anchor.session.cacheID.raw, nativeIDs.last != anchor.session.cacheID.raw {
                    fail("arrow did not move focus")
                }
                if round == 1 {
                    TabOverviewController.applyMemoryPressure(.warning)
                    guard overview.loadedPreviewCount == 0 else { fail("memory pressure retained previews") }
                    TabOverviewController.applyMemoryPressure(.normal)
                }
                time(count, round, "cancel") {
                    key(53, characters: "\u{1b}", window: window, overview: overview, useWindowInput: useWindowInput)
                }
                guard registry.tabOverview(in: window) == nil, window.firstResponder === firstResponder,
                      registry.controllers.map(registry.activityRank) == ranks, deferred.allSatisfy({ $0.pending != nil }) else {
                    fail("cancelling changed focus, activity, or deferred opens")
                }
                guard await history.lastViewed(urls) == before else { fail("overview changed Last Viewed") }
            }
            print("\(count) tabs, peak retained preview bytes at rest \(peakPreviewBytes)")
            if count == 1 {
                verifyHeaderWithToolbar(registry, window: window)
                await verifyFocus(registry, window: window, viewer: anchor.viewerView, useWindowInput: useWindowInput)
                await verifyPreviewReplacement(in: window, id: anchor.session.cacheID.raw, url: first)
                await verifyRejectedPreviews(in: window, id: anchor.session.cacheID.raw, url: first, store: thumbs)
            }
            if let deferredPDF {
                show(registry, window: window)
                guard let overview = registry.tabOverview(in: window) else { fail("open for deferred PDF") }
                overview.updateSearchForBench(pdf.lastPathComponent)
                let firstID = deferredPDF.first.session.cacheID.raw, laterID = deferredPDF.later.session.cacheID.raw
                await wait("deferred first-page cover") { overview.previewForBench(firstID) != nil && !overview.isPreviewWorkPending }
                if thumbnailInvalidations != nil {
                    await thumbs.setViewerActivity(.current)
                    await thumbs.clear()
                    await wait("catalog invalidation replaced the displayed cover") { overview.previewForBench(firstID) == nil }
                    await thumbs.setViewerActivity(.idle)
                    await wait("ready announcement refreshed the deferred cover") { overview.previewForBench(firstID) != nil }
                }
                guard overview.previewForBench(laterID) == nil,
                      deferredPDF.first.pending != nil, deferredPDF.later.pending != nil else { fail("deferred PDF page or activation") }
                key(53, characters: "\u{1b}", window: window, overview: overview, useWindowInput: useWindowInput)
            }
            if let closing = deferred.last {
                show(registry, window: window)
                guard let overview = registry.tabOverview(in: window) else { fail("open before external close") }
                let id = closing.session.cacheID.raw
                closing.window?.close()
                await wait("closed tab removed from live overview") { !overview.filteredIDs.contains(id) }
                guard overview.filteredIDs.count == count - 1 else { fail("external close changed unrelated cards") }
                key(36, characters: "\r", window: window, overview: overview, useWindowInput: useWindowInput)
                guard registry.tabOverview(in: window) == nil, (window.tabGroup?.selectedWindow ?? window) === window else {
                    fail("Return on current tab")
                }
                show(registry, window: window)
                guard let reopened = registry.tabOverview(in: window) else { fail("reopen after external close") }
                let code: UInt16 = reopened.filteredIDs.last == reopened.focusedID ? 123 : 124
                key(code, characters: code == 123 ? "\u{f702}" : "\u{f703}", window: window, overview: reopened,
                    useWindowInput: useWindowInput)
                guard let target = reopened.focusedID, target != anchor.session.cacheID.raw else { fail("focus another tab") }
                key(36, characters: "\r", window: window, overview: reopened, useWindowInput: useWindowInput)
                await wait("Return selected another native tab") {
                    let selected = window.tabGroup?.selectedWindow?.windowController as? ViewerWindowController
                    return registry.tabOverview(in: window) == nil && selected?.session.cacheID.raw == target
                }
                await wait("preview work released") { !reopened.isPreviewWorkPending }
            }
            for tab in registry.controllers.reversed() { tab.window?.close() }
            await wait("close fixture window") { registry.controllers.isEmpty }
        }
        print("tab overview bench passed")
        exit(0)
    }

    private static func addTab(to window: NSWindow, registry: WindowRegistry) -> ViewerWindowController {
        let controller = registry.makeController!()
        guard let tab = controller.window else { fail("missing native tab window") }
        window.addTabbedWindow(tab, ordered: .above)
        return controller
    }

    private static func show(_ registry: WindowRegistry, window: NSWindow) {
        if NSApp.keyWindow === window { registry.showTabOverview() }
        else { registry.showTabOverview(in: window) }
    }

    private static func verifyHeaderWithToolbar(_ registry: WindowRegistry, window: NSWindow) {
        guard let toolbar = window.toolbar, let content = window.contentView,
              window.styleMask.contains(.fullSizeContentView) else { fail("full-size content window with a toolbar") }
        let savedToolbarVisibility = toolbar.isVisible, savedTransparency = window.titlebarAppearsTransparent
        toolbar.isVisible = true
        window.titlebarAppearsTransparent = false
        defer {
            toolbar.isVisible = savedToolbarVisibility
            window.titlebarAppearsTransparent = savedTransparency
        }
        let savedFocus = window.firstResponder
        show(registry, window: window)
        content.layoutSubtreeIfNeeded()
        guard toolbar.isVisible, window.contentLayoutRect.maxY < content.convert(content.bounds, to: nil).maxY,
              let overview = registry.tabOverview(in: window), overview.headerIsHittable else {
            fail("the opaque toolbar covered the overview's search or Close control")
        }
        let unrelated = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        registry.dismissTabOverview(in: unrelated, restoreFocus: true)
        guard registry.tabOverview(in: window) === overview else { fail("another window dismissed the overview") }
        registry.dismissTabOverview(in: window, restoreFocus: true)
        guard registry.tabOverview(in: window) == nil, window.firstResponder === savedFocus else {
            fail("owner dismissal did not restore focus")
        }
    }

    private static func verifyFocus(_ registry: WindowRegistry, window: NSWindow, viewer: NSView, useWindowInput: Bool) async {
        let saved = window.firstResponder
        for (code, characters) in [(UInt16(49), " "), (36, "\r")] {
            show(registry, window: window)
            guard let overview = registry.tabOverview(in: window), overview.focusedSearchControl,
                  overview.allowsFirstResponder(window.firstResponder), !overview.allowsFirstResponder(viewer),
                  !overview.allowsFirstResponder(nil) else { fail("initial overview focus ownership") }
            if useWindowInput {
                // A delayed reader or browser completion tries to focus a covered view from a later main-actor turn.
                let keptFocus = await withCheckedContinuation { result in
                    DispatchQueue.main.async {
                        let focused = window.firstResponder
                        result.resume(returning: !window.makeFirstResponder(viewer) && window.firstResponder === focused)
                    }
                }
                guard keptFocus else { fail("a delayed viewer focus request displaced overview search") }
            }
            key(48, characters: "\t", modifiers: .shift, window: window, overview: overview, useWindowInput: useWindowInput)
            guard overview.focusedCloseControl else { fail("Shift-Tab did not focus the Close button") }
            let event = keyEvent(code, characters: characters, in: window)
            guard !overview.handle(event) else { fail("overview intercepted the Close button's activation key") }
            if useWindowInput { window.sendEvent(event) }
            else { window.firstResponder?.keyDown(with: event) }
            guard registry.tabOverview(in: window) == nil, window.firstResponder === saved else {
                fail("Close button activation did not dismiss and restore focus")
            }
        }
    }

    private static func verifyPreviewReplacement(in window: NSWindow, id: Int, url: URL) async {
        let overview = TabOverviewController()
        let oldPicture = picture(red: 1, blue: 0), newPicture = picture(red: 0, blue: 1)
        let oldStamp = FileStamp(modified: Date(timeIntervalSinceReferenceDate: 1), size: 2)
        let newStamp = FileStamp(modified: Date(timeIntervalSinceReferenceDate: 2), size: 2)
        func card(_ stamp: FileStamp) -> TabOverviewCard {
            TabOverviewCard(id: id, number: 1, name: url.lastPathComponent, folder: "", kind: .photo, rank: 1,
                            preview: .files([url], applyingOrientation: true, revisions: [stamp]))
        }
        var oldRequest: CheckedContinuation<TabOverviewPreviewResult, Never>?
        var newRequest: CheckedContinuation<TabOverviewPreviewResult, Never>?
        let original = card(oldStamp)
        overview.present(in: window, cards: [original], current: id, requestPreview: { card, _ in
            await withCheckedContinuation { continuation in
                if card == original { oldRequest = continuation }
                else { newRequest = continuation }
            }
        }, onChoose: { _ in fail("unexpected tab choice") }, onCancel: {})
        await wait("old preview request") { oldRequest != nil }
        overview.update(cards: [card(newStamp)], current: id)
        oldRequest?.resume(returning: TabOverviewPreviewResult(images: [oldPicture]))
        await wait("replacement preview request") { newRequest != nil }
        guard overview.previewForBench(id) == nil else { fail("late preview was published for a replaced source") }
        newRequest?.resume(returning: TabOverviewPreviewResult(images: [newPicture]))
        await wait("replacement preview publication") { !overview.isPreviewWorkPending }
        guard overview.previewForBench(id) === newPicture else { fail("replacement preview was dropped") }
        overview.dismiss(restoreFocus: true)
    }

    private static func verifyRejectedPreviews(in window: NSWindow, id: Int, url: URL, store: ThumbnailStore) async {
        let overview = TabOverviewController()
        let card = TabOverviewCard(id: id, number: 1, name: url.lastPathComponent, folder: "", kind: .photo, rank: 1,
                                   preview: .files([url], applyingOrientation: true, revisions: [nil]))
        let image = picture(red: 1, blue: 0)
        let epoch = TabOverviewThumbnailEpoch()
        let revoked = await store.currentTabOverviewThumbnails([:], epoch: epoch).publication
        epoch.invalidate()
        var requests = 0
        var attempt = 1
        overview.present(in: window, cards: [card], current: id, requestPreview: { _, _ in
            requests += 1
            guard requests == attempt else { fail("retried a rejected preview without invalidation") }
            return TabOverviewPreviewResult(images: [image], publication: attempt == 2 ? revoked : nil)
        }, isPreviewSourceCurrent: { _ in attempt != 1 }, onChoose: { _ in fail("unexpected tab choice") }, onCancel: {})
        for expected in 1...3 {
            attempt = expected
            if expected > 1 { overview.thumbnailChanged(url) }
            await wait("preview attempt \(expected) settled") { requests == expected && !overview.isPreviewWorkPending }
            if expected < 3 {
                guard overview.previewForBench(id) == nil, overview.loadedPreviewBytes == 0 else { fail("published rejected preview") }
            } else if overview.previewForBench(id) !== image { fail("invalidation did not restore preview") }
        }
        overview.dismiss(restoreFocus: true)
    }

    private static func picture(red: CGFloat, blue: CGFloat) -> CGImage {
        guard let context = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { fail("fixture bitmap context") }
        context.setFillColor(red: red, green: 0, blue: blue, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        guard let image = context.makeImage() else { fail("fixture bitmap image") }
        return image
    }

    private static func key(_ code: UInt16, characters: String, modifiers: NSEvent.ModifierFlags = [], window: NSWindow,
                            overview: TabOverviewController, useWindowInput: Bool) {
        let event = keyEvent(code, characters: characters, modifiers: modifiers, in: window)
        if useWindowInput { window.sendEvent(event) }
        else if !overview.handle(event) { fail("overview did not handle key \(code)") }
    }

    private static func keyEvent(_ code: UInt16, characters: String, modifiers: NSEvent.ModifierFlags = [],
                                 isRepeat: Bool = false, type: NSEvent.EventType = .keyDown, in window: NSWindow) -> NSEvent {
        guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                          windowNumber: window.windowNumber, context: nil, characters: characters,
                                          charactersIgnoringModifiers: characters, isARepeat: isRepeat, keyCode: code)
        else { fail("could not create key \(code)") }
        return event
    }

    private static func time(_ count: Int, _ round: Int, _ action: String, _ block: () -> Void) {
        let start = cpuTime()
        block()
        let milliseconds = (cpuTime() - start) * 1_000
        print("\(count)\t\(round)\t\(action)\t\(String(format: "%.3f", milliseconds))")
    }

    private static func cpuTime() -> Double {
        var time = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
        return Double(time.tv_sec) + Double(time.tv_nsec) / 1e9
    }

    private static func waitAsync(_ reason: String, ready: () async -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(12)
        while !(await ready()) {
            guard ContinuousClock.now < deadline else { fail("timed out: \(reason)") }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private static func wait(_ reason: String, ready: () -> Bool) async {
        await waitAsync(reason) { ready() }
    }

    private static func fail(_ message: String) -> Never {
        print("tab overview bench failed: \(message)")
        exit(1)
    }
}
#endif
