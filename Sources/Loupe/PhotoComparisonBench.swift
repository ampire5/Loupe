#if DEBUG
import AppKit
import HomeScreenKit
import LoupeCore
import LoupeRender

/// Opens the production comparison tab from two loaded source tabs and exercises its controls.
@MainActor enum PhotoComparisonBench {
    static func run(first: URL, second: URL) async -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let reader = FileReader(threads: 1)
        let cache = ImageCache(loader: MetalPyramidLoader(), reader: reader)
        let thumbs = ThumbnailStore(directory: nil, reader: reader, thumbSize: 320, limitBytes: 0)
        let settings = FolderSettings(database: nil)
        let registry = WindowRegistry()
        registry.makeController = { [unowned registry] in
            let controller = ViewerWindowController(cache: cache, thumbnails: thumbs, thumbnailsReady: nil,
                positions: FolderPositions(database: nil), folderSettings: settings, recent: nil)
            registry.add(controller)
            return controller
        }

        let a = registry.makeController!()
        a.window?.setContentSize(CGSize(width: 1000, height: 700))
        a.showWindow(nil)
        a.bringToFront()
        a.open(first)
        await wait("first source") { a.session.image != nil }
        registry.open(.file(second), force: .tab, from: a)
        guard let b = registry.controllers.last, b !== a else { fail("second source tab") }
        await wait("second source") { b.session.image != nil }
        b.selectForComparison(nil)
        let secondCaption = comparisonMenuCaption(in: a, selected: second, current: first)
        a.selectForComparison(nil)
        let firstCaption = comparisonMenuCaption(in: b, selected: first, current: second)
        let compare = NSMenuItem(title: "", action: #selector(ViewerWindowController.compareWithSelectedPhoto(_:)), keyEquivalent: "")
        guard firstCaption != secondCaption, !a.validateMenuItem(compare) else { fail("comparison menus should distinguish the two sources") }
        a.session.transform = a.session.transform.withMode(.actual(0.9)).panned(by: CGVector(dx: 100, dy: -50))
        b.session.transform = b.session.transform.withMode(.actual(1.2)).panned(by: CGVector(dx: -100, dy: 50))
        let originalA = SavedView(a.session.transform), originalB = SavedView(b.session.transform)
        let zoomMenu = Settings.shared.makeZoomMenu()
        guard let actual = zoomMenu.items.first(where: { $0.representedObject as? String == KeyAction.actual100.rawValue }),
              let fit = zoomMenu.items.first(where: { $0.representedObject as? String == KeyAction.fit.rawValue }) else {
            fail("shared zoom menu")
        }

        print("round\taction\tmain-thread-ms")
        for round in 1...5 {
            measure(round, "open-tab") { b.compareWithSelectedPhoto(nil) }
            guard let comparison = registry.controllers.last, comparison.isShowingComparison,
                  let window = comparison.window, let content = window.contentView,
                  let view = content.subviews.compactMap({ $0 as? PhotoComparisonView }).first
            else { fail("comparison tab") }
            let buttons = descendants(of: view).compactMap { $0 as? NSButton }
            guard let link = buttons.first(where: { $0.title == "Link Pan & Zoom" }),
                  let match = buttons.first(where: { $0.title == "Match Visual Scale" })
            else { fail("comparison controls") }
            if ProcessInfo.processInfo.environment["LOUPE_BENCH_OCCLUDED"] == "1",
               !window.occlusionState.contains(.visible) {
                // WindowRegistry.openComparison posts a deferred activation that reapplies real
                // occlusion. Let it finish before supplying the synthetic visibility for this run.
                await withCheckedContinuation { continuation in
                    DispatchQueue.main.async { continuation.resume() }
                }
                print("comparison window occluded; requesting visible-tab cache and rendering for benchmark")
                comparison.session.setActivity(active: true, visible: true, lastActive: round)
                comparison.playbackVisibilityChanged(true, active: true)
                content.layoutSubtreeIfNeeded()
            }
            await wait("pair to load with matching proportions") { link.state == .on && match.isEnabled }
            guard let canvas = window.firstResponder as? NSView, canvas.isDescendant(of: view) else {
                fail("focused comparison canvas")
            }
            let zoom = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "=", charactersIgnoringModifiers: "=",
                isARepeat: false, keyCode: 24)!
            let switchPane = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "\t", charactersIgnoringModifiers: "\t",
                isARepeat: false, keyCode: 48)!
            canvas.keyDown(with: switchPane)
            guard let other = window.firstResponder as? NSView, other !== canvas,
                  other.accessibilityLabel() == secondCaption + ", active photo",
                  canvas.accessibilityLabel() == firstCaption,
                  other.superview?.subviews.compactMap({ $0 as? NSTextField }).contains(where: {
                      $0.stringValue.hasPrefix("✓  ")
                  }) == true else { fail("keyboard pane selection and active marker") }
            other.keyDown(with: switchPane)
            zoomMenu.delegate?.menuNeedsUpdate?(zoomMenu)
            guard comparison.validateMenuItem(actual), !window.isKeyWindow || actual.title == "Both at 100%" else {
                fail("linked zoom menu title")
            }
            measure(round, "linked-actual") { sendZoom(actual, in: comparison) }
            let actualPercent = 1.0.formatted(.percent)
            guard (canvas.accessibilityValue() as? String)?.hasSuffix(actualPercent) == true,
                  (other.accessibilityValue() as? String)?.hasSuffix(actualPercent) == true else { fail("both at actual size") }
            guard comparison.validateMenuItem(fit), !window.isKeyWindow || fit.title == "Fit Both" else { fail("linked fit menu title") }
            measure(round, "linked-fit") { sendZoom(fit, in: comparison) }
            let before = canvas.accessibilityValue() as? String
            measure(round, "linked-zoom") { canvas.keyDown(with: zoom) }
            guard before != (canvas.accessibilityValue() as? String) else { fail("linked zoom changed scale") }
            measure(round, "unlink") {
                link.state = .off
                link.sendAction(link.action, to: link.target)
            }
            guard link.state == .off else { fail("unlink") }
            zoomMenu.delegate?.menuNeedsUpdate?(zoomMenu)
            guard comparison.validateMenuItem(actual), !window.isKeyWindow || actual.title == "100%" else { fail("independent zoom menu title") }
            let rightBefore = other.accessibilityValue() as? String
            measure(round, "independent-actual") { sendZoom(actual, in: comparison) }
            guard (canvas.accessibilityValue() as? String)?.hasSuffix(actualPercent) == true,
                  other.accessibilityValue() as? String == rightBefore else { fail("actual size kept other pane") }
            sendZoom(fit, in: comparison)
            measure(round, "match") { match.sendAction(match.action, to: match.target) }
            guard link.state == .off else { fail("matching should keep independent movement") }

            b.bringToFront()
            if b.window?.isKeyWindow == true {
                zoomMenu.delegate?.menuNeedsUpdate?(zoomMenu)
                guard fit.title == "Fit", actual.title == "Actual Size" else { fail("restored source viewer zoom menu") }
            }
            measure(round, "return-tab") { comparison.bringToFront() }
            guard registry.snapshot().windows.flatMap(\.tabs).count == 2 else { fail("transient tab leaked into session") }
            window.close()
            await wait("comparison close") { registry.controllers.count == 2 }
            guard SavedView(a.session.transform) == originalA, SavedView(b.session.transform) == originalB else {
                print("source A: \(originalA.text) -> \(SavedView(a.session.transform).text)")
                print("source B: \(originalB.text) -> \(SavedView(b.session.transform).text)")
                fail("source view changed")
            }
        }
        if first.deletingLastPathComponent() == second.deletingLastPathComponent() {
            b.window?.close()
            await wait("close the second source before exercising File View") { registry.controllers.count == 1 }
            a.bringToFront()
            a.browseFolder(nil)
            guard let content = a.window?.contentView,
                  let browser = descendants(of: content).compactMap({ $0 as? HomeBrowserView }).first
            else { fail("File View") }
            await wait("File View source selected") {
                browser.selectedEntry?.url.standardizedFileURL == first.standardizedFileURL
            }
            let openSelection = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: a.window!.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36)!
            browser.keyDown(with: openSelection)
            await wait("open selected file from File View") { !a.isShowingHome && a.session.playlist?.files.count == 2 }
            guard a.session.go(by: a.session.playlist?.index == 0 ? 1 : -1) else { fail("step to the other photo") }
            a.browseFolder(nil)
            await wait("return to the photo last viewed in File View") {
                browser.selectedEntry?.url.standardizedFileURL == second.standardizedFileURL
            }
            for code: UInt16 in [124, 125, 123, 126] where browser.selectedEntries.count < 2 {
                let shiftArrow = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0,
                    windowNumber: a.window!.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                    isARepeat: false, keyCode: code)!
                browser.keyDown(with: shiftArrow)
            }
            guard Set(browser.selectedEntries.map { $0.url.standardizedFileURL }) ==
                  Set([first.standardizedFileURL, second.standardizedFileURL]) else { fail("File View multi-selection") }
            measure(1, "open-selection") { a.compareSelectedPhotos(nil) }
            guard registry.controllers.last?.isShowingComparison == true else { fail("File View comparison") }
        }
        print("photo comparison: PASS")
        exit(0)
    }

    private static func descendants(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { descendants(of: $0) }
    }

    private static func sendZoom(_ item: NSMenuItem, in viewer: ViewerWindowController) {
        if viewer.window?.isKeyWindow == true {
            guard let action = item.action, NSApp.sendAction(action, to: item.target, from: item) else {
                fail("shared zoom menu action")
            }
        } else {
            viewer.performKeyAction(item)
        }
    }

    private static func comparisonMenuCaption(in viewer: ViewerWindowController, selected: URL, current: URL) -> String {
        let item = NSMenuItem(title: "", action: #selector(ViewerWindowController.compareWithSelectedPhoto(_:)), keyEquivalent: "")
        let prefix = "Compare with “"
        guard viewer.validateMenuItem(item), item.title.hasPrefix(prefix), item.title.hasSuffix("”"),
              let toolbarItem = viewer.window?.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == "viewer.comparison" })
                  as? NSMenuToolbarItem else { fail("comparison File and toolbar menus") }
        let menu = toolbarItem.menu
        menu.delegate?.menuNeedsUpdate?(menu)
        guard menu.items.first?.title == item.title, menu.items.first?.isEnabled == true else {
            fail("comparison menu titles and enabled state should agree")
        }
        let caption = String(item.title.dropFirst(prefix.count).dropLast())
        let name = ArchivePath.displayName(selected)
        if name == ArchivePath.displayName(current) {
            guard caption.hasSuffix(" › \(name)") else { fail("comparison menu should include the source of a duplicate name") }
        } else {
            guard caption == name else { fail("comparison menu should use the existing unique name") }
        }
        return caption
    }

    private static func wait(_ description: String, until ready: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(10)
        while !ready() {
            guard ContinuousClock.now < deadline else { fail(description) }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private static func measure(_ round: Int, _ action: String, _ body: () -> Void) {
        let before = cpu()
        body()
        print("\(round)\t\(action)\t\(String(format: "%.3f", (cpu() - before) * 1000))")
    }

    private static func cpu() -> Double {
        var time = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
        return Double(time.tv_sec) + Double(time.tv_nsec) / 1e9
    }

    private static func fail(_ description: String) -> Never {
        print("photo comparison: FAIL (\(description))")
        exit(1)
    }
}
#endif
