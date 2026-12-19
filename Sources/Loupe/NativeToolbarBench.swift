#if DEBUG
import AppKit
import HomeScreenKit
import LoupeCore
import LoupeRender

/// Real-window integration check for Photos-style native toolbar pinning.
/// Uses an empty session and disposable configuration; never opens user media.
@MainActor enum NativeToolbarBench {
    static func run() async -> Never {
        let scratch = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("loupe-native-toolbar-bench-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        // Do not browse NSTemporaryDirectory: following its ancestors can expose
        // tens of thousands of host build directories in the sidebar. Keep the
        // browser fixture under the workspace's ignored build directory instead.
        let fixturePath = Bundle.main.object(forInfoDictionaryKey: "LoupeToolbarBenchFolder") as? String
        let fixture = fixturePath.map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("build/NativeToolbarBench", isDirectory: true)
        try? FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
        let preferenceKeys = ["viewerToolbar", "fullScreenToolbar", "fullScreenStatus", "fullScreen", "statsMode"]
        let savedPreferences = Dictionary(uniqueKeysWithValues: preferenceKeys.compactMap { key in
            UserDefaults.standard.object(forKey: key).map { (key, $0) }
        })
        func restorePreferences() {
            for key in preferenceKeys {
                if let value = savedPreferences[key] { UserDefaults.standard.set(value, forKey: key) }
                else { UserDefaults.standard.removeObject(forKey: key) }
            }
        }
        UserDefaults.standard.set(true, forKey: "viewerToolbar")
        UserDefaults.standard.set(true, forKey: "fullScreenToolbar")
        let detectorSuite = "loupe.native-toolbar-bench.\(ProcessInfo.processInfo.processIdentifier)"
        setenv("LOUPE_DETECTOR_PREFERENCES_SUITE", detectorSuite, 1)
        setenv("LOUPE_CONFIG_DIR", scratch.path, 1)
        Settings.shared.reload(applyingIcon: false)
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        // Native full-screen reveal needs a real application menu, as the app has.
        let menu = NSMenu()
        let appMenu = NSMenuItem()
        appMenu.submenu = NSMenu(title: "Loupe Toolbar Probe")
        appMenu.submenu?.addItem(withTitle: "Quit Probe", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(appMenu)
        app.mainMenu = menu
        app.finishLaunching()
        let reader = FileReader(threads: 1)
        let cache = ImageCache(loader: MetalPyramidLoader(), reader: reader, pool: DecodePool(), limits: CacheLimits(config: Config()))
        let thumbs = ThumbnailStore(directory: nil, reader: reader, thumbSize: 320, limitBytes: 0)
        if CommandLine.arguments.contains("--restored-session-probe") {
            let windowed = CommandLine.arguments.contains("--windowed-auto")
            let passed = await checkRestoredSession(scratch: scratch, cache: cache, thumbs: thumbs, windowed: windowed)
            restorePreferences()
            UserDefaults(suiteName: detectorSuite)?.removePersistentDomain(forName: detectorSuite)
            exit(passed ? 0 : 1)
        }
        let controller = ViewerWindowController(cache: cache, thumbnails: thumbs, thumbnailsReady: nil,
            positions: FolderPositions(database: nil), folderSettings: FolderSettings(database: nil), recent: nil)
        let window = controller.window!
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        var entered = false, exited = false
        let center = NotificationCenter.default
        let enter = center.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated { entered = true }
        }
        let leave = center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated { exited = true }
        }
        var report: [String] = [], failed = false
        func check(_ name: String, _ condition: Bool) {
            let line = "\(condition ? "PASS" : "FAIL") \(name)"
            report.append(line)
            print(line)
            fflush(stdout)
            if !condition { failed = true }
        }
        func hasExtendedBackground(_ view: NSView) -> Bool {
            if #available(macOS 26.0, *), view is NSBackgroundExtensionView { return true }
            return view.subviews.contains(where: hasExtendedBackground)
        }
        let proposed: NSApplication.PresentationOptions = [.fullScreen, .autoHideMenuBar, .autoHideDock]
        check("delegate requests native auto-hide", controller.window(window, willUseFullScreenPresentationOptions: proposed).contains(.autoHideToolbar))
        window.toggleFullScreen(nil)
        for _ in 0..<250 {
            if entered { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        check("entered full screen", entered)
        check("system accepted native auto-hide", app.currentSystemPresentationOptions.contains(.autoHideToolbar))
        let viewerToolbar = window.toolbar
        func nativeHost(_ toolbar: NSToolbar?) -> NSWindow? {
            toolbar?.items.compactMap(\.view).compactMap(\.window).first
        }
        func backButton(in view: NSView) -> NSView? {
            if view.toolTip == "Back" || view.toolTip?.hasPrefix("Back to ") == true { return view }
            return view.subviews.lazy.compactMap { backButton(in: $0) }.first
        }
        check("viewer hosted by native full-screen window", nativeHost(viewerToolbar) != nil && nativeHost(viewerToolbar) !== window)
        UserDefaults.standard.set(true, forKey: "fullScreenStatus")
        let statusBar = window.contentView?.subviews.compactMap { $0 as? StatsBar }.first
        let pinStart = ThreadCPU.milliseconds()
        controller.toggleToolbarPin()
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        check("B pins viewer native toolbar in full screen", (window.contentView?.safeAreaInsets.top ?? 0) > 0)
        check("pinned toolbar suppresses stats", statusBar?.isHidden == true)
        let statusMenu = NSMenuItem(title: "Image Status", action: #selector(ViewerWindowController.toggleStatsBar(_:)), keyEquivalent: "")
        _ = controller.validateMenuItem(statusMenu)
        check("pinned stats menu reports actual hidden state", statusMenu.state == .off)
        report.append(String(format: "B pin CPU %.3f ms", ThreadCPU.milliseconds() - pinStart))
        let unpinStart = ThreadCPU.milliseconds()
        controller.toggleToolbarPin()
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        check("B restores native autohiding", window.contentView?.safeAreaInsets.top == 0)
        check("unpin restores saved stats visibility", statusBar?.isHidden == false)
        report.append(String(format: "B unpin CPU %.3f ms", ThreadCPU.milliseconds() - unpinStart))
        for round in 1...3 {
            let start = ThreadCPU.milliseconds()
            controller.showHome(tab: .recent)
            window.contentView?.superview?.layoutSubtreeIfNeeded()
            let homeToolbar = window.toolbar
            let homeCPU = ThreadCPU.milliseconds() - start
            check("round \(round): Home reserves native toolbar safe area", (window.contentView?.safeAreaInsets.top ?? 0) > 0)
            check("round \(round): Home draws the native titlebar backdrop", !window.titlebarAppearsTransparent)
            check("round \(round): Home does not reflect browser content under toolbar", !hasExtendedBackground(window.contentView!))
            if #available(macOS 26.0, *), let browser = controller.browserView {
                // Without a background-extension wrapper the browser itself
                // spans the content view and its native safe area supplies the
                // toolbar inset. Check that usable area, not the outer frame.
                let usableTop = browser.convert(browser.safeAreaLayoutGuide.frame, to: nil).maxY
                check("round \(round): browser content stays below native toolbar", usableTop <= window.contentLayoutRect.maxY + 0.5)
                check("round \(round): browser avoids a second toolbar inset", abs(usableTop - window.contentLayoutRect.maxY) < 0.5)
            }
            // NSToolbar schedules item attachment for the next AppKit update. A
            // synchronous layout of the content view does not run that update.
            for _ in 0..<25 {
                if nativeHost(homeToolbar) != nil && nativeHost(homeToolbar) !== window { break }
                try? await Task.sleep(for: .milliseconds(10))
            }
            check("round \(round): same toolbar with Home items", homeToolbar === viewerToolbar && homeToolbar?.isVisible == true && homeToolbar?.items.contains(where: { $0.itemIdentifier.rawValue.hasPrefix("file.navigation.") || $0.itemIdentifier.rawValue.hasPrefix("home.") }) == true)
            check("round \(round): Home hosted by native full-screen window", nativeHost(homeToolbar) != nil && nativeHost(homeToolbar) !== window)
            let returnStart = ThreadCPU.milliseconds()
            controller.hideHome()
            window.contentView?.superview?.layoutSubtreeIfNeeded()
            let returnCPU = ThreadCPU.milliseconds() - returnStart
            check("round \(round): viewer toolbar auto-hides over full content", window.contentView?.safeAreaInsets.top == 0)
            check("round \(round): viewer keeps native titlebar backdrop", !window.titlebarAppearsTransparent)
            for _ in 0..<25 {
                if nativeHost(viewerToolbar) != nil && nativeHost(viewerToolbar) !== window { break }
                try? await Task.sleep(for: .milliseconds(10))
            }
            check("round \(round): viewer toolbar restored and enabled", window.toolbar === viewerToolbar && viewerToolbar?.isVisible == true)
            check("round \(round): viewer reattached to native full-screen window", nativeHost(viewerToolbar) != nil && nativeHost(viewerToolbar) !== window)
            // Attachment precedes AppKit's native titlebar animation. Inspect
            // the settled frame, not its intermediate presentation offset.
            try? await Task.sleep(for: .milliseconds(300))
            if let root = nativeHost(viewerToolbar)?.contentView?.superview, let back = backButton(in: root) {
                let rect = back.convert(back.bounds, to: nil)
                report.append("round \(round): Back frame \(rect)")
                check("round \(round): viewer has no parked sidebar gutter", rect.minX < 100)
            } else {
                check("round \(round): viewer Back button is attached", false)
            }
            check("round \(round): native auto-hide retained", app.currentSystemPresentationOptions.contains(.autoHideToolbar))
            report.append(String(format: "round %d Home CPU %.3f ms; viewer CPU %.3f ms", round, homeCPU, returnCPU))
            try? await Task.sleep(for: .milliseconds(100))
        }
        controller.showHome(tab: .folders)
        if let host = controller.directFolder { host.load(.folder(fixture)) }
        else { controller.browserView?.show(.folder(fixture), selecting: nil) }
        try? await Task.sleep(for: .milliseconds(150))
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        let folderSort = controller.directFolder?.gridMount.chrome?.header.subviews.compactMap { $0 as? NSSegmentedControl }
            .first { $0.accessibilityLabel() == "Sort by" }
        let compatibilitySort = window.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == "home.sort" })?.view as? NSSegmentedControl
        if let sort = folderSort ?? compatibilitySort, let action = sort.action {
            let start = ThreadCPU.milliseconds()
            sort.selectedSegment = 1
            NSApp.sendAction(action, to: sort.target, from: sort)
            let elapsed = ThreadCPU.milliseconds() - start
            check("native sort selects date", sort.selectedSegment == 1 && sort.label(forSegment: 1)?.contains("Date") == true)
            report.append(String(format: "native sort CPU %.3f ms", elapsed))
        } else {
            check("native sort available in folder", false)
        }
        controller.hideHome()
        controller.toggleViewerToolbar(nil)
        check("toolbar shortcut disables viewer toolbar", viewerToolbar?.isVisible == false)
        controller.showHome(tab: .recent)
        check("Home stays enabled when viewer toolbar disabled", window.toolbar?.isVisible == true)
        controller.hideHome()
        check("return restores disabled viewer toolbar", viewerToolbar?.isVisible == false)
        controller.toggleViewerToolbar(nil)
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        check("toolbar shortcut re-enables native toolbar", viewerToolbar?.isVisible == true && nativeHost(viewerToolbar) != nil && nativeHost(viewerToolbar) !== window)
        window.toggleFullScreen(nil)
        for _ in 0..<250 {
            if exited { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        check("exited full screen", exited)
        check("windowed toolbar remains unified", window.toolbarStyle == .unified)
        // didExit is delivered before AppKit's deferred titlebar teardown/display.
        // Let that native update finish before starting a second transition.
        try? await Task.sleep(for: .milliseconds(300))
        controller.showHome(tab: .folders)
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(300))
        entered = false
        exited = false
        window.toggleFullScreen(nil)
        for _ in 0..<250 {
            if entered { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        check("entered full screen directly from Home", entered)
        check("direct Home entry reserves native toolbar safe area", (window.contentView?.safeAreaInsets.top ?? 0) > 0)
        check("direct Home entry draws the native titlebar backdrop", !window.titlebarAppearsTransparent)
        let registry = WindowRegistry()
        registry.add(controller)
        registry.makeController = { [weak registry] in
            let viewer = ViewerWindowController(cache: cache, thumbnails: thumbs, thumbnailsReady: nil,
                positions: FolderPositions(database: nil), folderSettings: FolderSettings(database: nil), recent: nil)
            registry?.add(viewer)
            return viewer
        }
        let photo = scratch.appendingPathComponent("sample.png")
        let sample = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
            NSColor.systemBlue.setFill()
            rect.fill()
            return true
        }
        let png = sample.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?
            .representation(using: .png, properties: [:])
        try? png?.write(to: photo)
        // A folder with a photo goes through the same external-open route as a file,
        // with the directory listing completing asynchronously.
        for (name, target) in [("photo", OpenTarget.file(photo)), ("folder", .folder(scratch))] {
            registry.open(target)
            if let viewer = registry.active, viewer !== controller, let photoWindow = viewer.window {
                for _ in 0..<50 {
                    if viewer.session.playlist?.current.path == photo.standardizedFileURL.path { break }
                    try? await Task.sleep(for: .milliseconds(20))
                }
                photoWindow.contentView?.superview?.layoutSubtreeIfNeeded()
                check("external \(name) joins fullscreen File View in a new tab",
                      photoWindow.styleMask.contains(.fullScreen) && photoWindow.tabGroup?.selectedWindow === photoWindow
                        && window.tabGroup?.windows.contains(photoWindow) == true
                        && viewer.session.playlist?.current.path == photo.standardizedFileURL.path)
                check("external \(name) starts with the fullscreen header collapsed",
                      photoWindow.contentView?.safeAreaInsets.top == 0 && photoWindow.toolbar?.isVisible == true)
                controller.bringToFront()
                try? await Task.sleep(for: .milliseconds(300))
                check("return from external \(name) restores File View's pinned toolbar",
                      (window.contentView?.safeAreaInsets.top ?? 0) > 0)
                photoWindow.close()
            } else {
                check("external \(name) opens a new viewer tab", false)
            }
        }
        registry.makeController = nil
        controller.hideHome()
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        check("viewer after direct Home entry auto-hides", window.contentView?.safeAreaInsets.top == 0)
        controller.showHome(tab: .folders)
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        check("Home repins after direct Home entry", (window.contentView?.safeAreaInsets.top ?? 0) > 0)
        window.toggleFullScreen(nil)
        for _ in 0..<250 {
            if exited { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        check("exited second full screen", exited)
        // An explicit pin must outrank fullscreen-toolbar=hidden, including
        // entry from a window and exit/re-entry with AppKit's host recreated.
        controller.hideHome()
        controller.toggleToolbarPin() // Legacy windowed visibility -> auto.
        controller.toggleToolbarPin() // Explicit B pin to carry into full screen.
        check("B pins windowed toolbar", window.toolbar?.isVisible == true)
        let originalFullScreenPolicy = Settings.shared.config.fullScreenToolbar.rawValue
        Settings.shared.saveAsDefault(["fullscreen-toolbar": "hidden"])
        let originalStatsTogether = Settings.shared.config.statsBarWithToolbar
        Settings.shared.saveAsDefault(["stats-bar-with-toolbar": "no"])
        var statsHiddenAtExit = false
        let willLeave = center.addObserver(forName: NSWindow.willExitFullScreenNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated { statsHiddenAtExit = statusBar?.isHidden == true }
        }
        for round in 1...2 {
            entered = false; exited = false; statsHiddenAtExit = false
            window.toggleFullScreen(nil)
            for _ in 0..<250 {
                if entered { break }
                try? await Task.sleep(for: .milliseconds(20))
            }
            window.contentView?.superview?.layoutSubtreeIfNeeded()
            check("pin entry \(round): enters full screen", entered)
            check("pin entry \(round): pin overrides hidden preference", (window.contentView?.safeAreaInsets.top ?? 0) > 0 && window.toolbar?.isVisible == true)
            if round == 2 {
                controller.toggleToolbarPin()
                window.contentView?.superview?.layoutSubtreeIfNeeded()
                check("B unpins after hidden-policy re-entry", window.contentView?.safeAreaInsets.top == 0)
                check("stats restore after pinned re-entry", statusBar?.isHidden == false)
            }
            window.toggleFullScreen(nil)
            for _ in 0..<250 {
                if exited { break }
                try? await Task.sleep(for: .milliseconds(20))
            }
            check("pin entry \(round): exits full screen", exited)
            if round == 2 { check("status bar hides before the windowed toolbar returns", statsHiddenAtExit) }
            try? await Task.sleep(for: .milliseconds(300))
            check("pin entry \(round): restores the visible windowed toolbar",
                  window.toolbar === viewerToolbar && viewerToolbar?.isVisible == true && nativeHost(viewerToolbar) != nil)
        }
        center.removeObserver(willLeave)
        Settings.shared.saveAsDefault(["fullscreen-toolbar": originalFullScreenPolicy,
                                           "stats-bar-with-toolbar": originalStatsTogether ? "yes" : "no"])
        let recentController = ViewerWindowController(cache: cache, thumbnails: thumbs, thumbnailsReady: nil,
            positions: FolderPositions(database: nil), folderSettings: FolderSettings(database: nil), recent: nil)
        let recentWindow = recentController.window!
        Settings.shared.saveAsDefault(["home-sidebar": "yes"])
        recentController.showHome(tab: .recent)
        func sidebarIsOpen() -> Bool {
            if let host = recentController.directFolder {
                return host.isSidebarVisible && (host.gridMount.panel?.bounds.width ?? 0) > 80
            }
            guard let home = recentWindow.contentView?.subviews.compactMap({ $0 as? HomeView }).first else { return false }
            return home.isSidebarVisible && home.browser.convert(home.browser.bounds, to: home).minX > 80
        }
        window.addTabbedWindow(recentWindow, ordered: .above)
        recentWindow.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .milliseconds(300))
        check("File View styles the native tab title", recentWindow.tab.attributedTitle?.string == recentWindow.tab.title)
        check("File View starts with the sidebar open", sidebarIsOpen())
        let divider = recentWindow.tab.accessoryView
        check("File View shows a divider in the native tab", divider?.window != nil && (divider?.bounds.height ?? 0) > 0)
        window.tabGroup?.selectedWindow = window
        window.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .milliseconds(300))
        if let root = window.contentView?.superview, let back = backButton(in: root) {
            let rect = back.convert(back.bounds, to: nil)
            report.append("viewer beside Recent tab: Back frame \(rect)")
            check("viewer beside Recent tab has no sidebar gutter", rect.minX < 100)
        } else { check("tabbed viewer Back button is attached", false) }
        entered = false; exited = false
        window.toggleFullScreen(nil)
        for _ in 0..<250 {
            if entered { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        window.tabGroup?.selectedWindow = recentWindow
        recentWindow.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .milliseconds(300))
        window.tabGroup?.selectedWindow = window
        window.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .milliseconds(300))
        if let root = nativeHost(viewerToolbar)?.contentView?.superview, let back = backButton(in: root) {
            let rect = back.convert(back.bounds, to: nil)
            report.append("full-screen viewer beside Recent tab: Back frame \(rect)")
            check("full-screen viewer beside Recent tab has no sidebar gutter", rect.minX < 100)
        } else { check("full-screen tabbed viewer Back button is attached", false) }
        let originalTabPolicy = Settings.shared.config.fullScreenTabs.rawValue
        Settings.shared.saveAsDefault(["fullscreen-tabs": "auto"])
        Settings.shared.saveAsDefault(["fullscreen-tabs": "shown"])
        try? await Task.sleep(for: .milliseconds(300))
        check("shown tabs keep the native header stable", (window.contentView?.safeAreaInsets.top ?? 0) > 0 && viewerToolbar?.isVisible == true)
        check("shown tab header suppresses duplicate stats", statusBar?.isHidden == true)
        if let view = viewerToolbar?.items.first(where: { $0.itemIdentifier.rawValue == "viewer.status" })?.view,
           let host = view.window {
            let rect = view.convert(view.bounds, to: nil)
            check("summary is centred in the full-screen header", abs(rect.midX - host.frame.width / 2) < 2)
        } else { check("centred full-screen summary is attached", false) }
        let tabAccessories = window.titlebarAccessoryViewControllers.filter { !$0.isHidden && $0.view.subviews.contains { $0 is MissionTabStrip } }
        check("shown tabs retain their native visible height", !tabAccessories.isEmpty && tabAccessories.allSatisfy { $0.layoutAttribute == .trailing || $0.fullScreenMinHeight == $0.view.frame.height })
        if let tabs = tabAccessories.first(where: { $0.layoutAttribute == .trailing })?.view,
           let status = viewerToolbar?.items.first(where: { $0.itemIdentifier.rawValue == "viewer.status" })?.view {
            let tabFrame = tabs.convert(tabs.bounds, to: nil)
            let statusFrame = status.convert(status.bounds, to: nil)
            check("tabs are above the native viewer toolbar", tabs.window === status.window && tabFrame.minY >= statusFrame.maxY - 1)
        }
        controller.toggleViewerToolbar(nil)
        try? await Task.sleep(for: .milliseconds(300))
        report.append("tabbed shortcut hide: toolbar=\(viewerToolbar?.isVisible.description ?? "nil") inset=\(window.contentView?.safeAreaInsets.top ?? -1) minima=\(tabAccessories.map(\.fullScreenMinHeight)) current=\(window.titlebarAccessoryViewControllers.map(\.fullScreenMinHeight))")
        check("toolbar shortcut overrides shown tabs", viewerToolbar?.isVisible == false && window.contentView?.safeAreaInsets.top == 0)
        controller.toggleViewerToolbar(nil)
        try? await Task.sleep(for: .milliseconds(300))
        check("toolbar shortcut restores shown tabs", viewerToolbar?.isVisible == true && (window.contentView?.safeAreaInsets.top ?? 0) > 0)
        controller.toggleToolbarPin()
        try? await Task.sleep(for: .milliseconds(300))
        check("B temporarily auto-hides a shown tab header", window.contentView?.safeAreaInsets.top == 0 && tabAccessories.allSatisfy { $0.fullScreenMinHeight == 0 })
        Settings.shared.saveAsDefault(["fullscreen-tabs": "auto"])
        try? await Task.sleep(for: .milliseconds(300))
        check("auto tabs share the toolbar reveal policy", window.contentView?.safeAreaInsets.top == 0 && tabAccessories.allSatisfy { $0.fullScreenMinHeight == 0 })
        window.tabGroup?.selectedWindow = recentWindow
        recentWindow.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .milliseconds(300))
        check("auto viewer can switch to the pinned Recent tab", (recentWindow.contentView?.safeAreaInsets.top ?? 0) > 0)
        check("switching from the full-screen viewer preserves the File View sidebar", sidebarIsOpen())
        check("native tab switching keeps the saved sidebar preference", Settings.shared.config.homeSidebar)
        recentController.showHome(tab: .folders)
        if let host = recentController.directFolder { host.load(.folder(fixture)) }
        else { recentController.browserView?.show(.folder(fixture), selecting: nil) }
        recentController.toggleHomeSidebar(nil)
        window.tabGroup?.selectedWindow = window
        window.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .milliseconds(300))
        window.tabGroup?.selectedWindow = recentWindow
        recentWindow.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .milliseconds(300))
        check("the File View sidebar stays closed after an explicit hide", !sidebarIsOpen() && !Settings.shared.config.homeSidebar)
        window.tabGroup?.selectedWindow = window
        window.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .milliseconds(300))
        check("return from Recent restores viewer auto-hide", window.contentView?.safeAreaInsets.top == 0)
        Settings.shared.saveAsDefault(["fullscreen-tabs": "shown"])
        try? await Task.sleep(for: .milliseconds(300))
        check("changing tab policy restores the stable header live", (window.contentView?.safeAreaInsets.top ?? 0) > 0 && tabAccessories.allSatisfy { $0.layoutAttribute == .trailing || $0.fullScreenMinHeight == $0.view.frame.height })
        Settings.shared.saveAsDefault(["fullscreen-tabs": originalTabPolicy])
        window.toggleFullScreen(nil)
        for _ in 0..<250 {
            if exited { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        recentWindow.close()
        center.removeObserver(enter); center.removeObserver(leave)
        let text = report.joined(separator: "\n") + "\n"
        await Task.detached(priority: .utility) {
            try? text.write(to: scratch.appendingPathComponent("result.txt"), atomically: true, encoding: .utf8)
        }.value
        controller.session.close()
        await Settings.shared.waitForFileWork()
        restorePreferences()
        UserDefaults(suiteName: detectorSuite)?.removePersistentDomain(forName: detectorSuite)
        exit(failed ? 1 : 0)
    }

    private static func checkRestoredSession(scratch: URL, cache: ImageCache<MetalPyramidLoader>,
                                             thumbs: ThumbnailStore, windowed: Bool) async -> Bool {
        let registry = WindowRegistry()
        registry.makeController = { [weak registry] in
            let viewer = ViewerWindowController(cache: cache, thumbnails: thumbs, thumbnailsReady: nil,
                positions: FolderPositions(database: nil), folderSettings: FolderSettings(database: nil), recent: nil)
            if windowed { viewer.window?.collectionBehavior.insert(.moveToActiveSpace) }
            registry?.add(viewer)
            return viewer
        }
        let photo = scratch.appendingPathComponent("sample.png")
        let image = NSImage(size: NSSize(width: 640, height: 480), flipped: false) { rect in
            NSColor.systemBlue.setFill()
            rect.fill()
            return true
        }
        guard let png = image.tiffRepresentation.flatMap({ NSBitmapImageRep(data: $0) })?
            .representation(using: .png, properties: [:]),
            (try? png.write(to: photo)) != nil, let screen = NSScreen.main else { return false }
        let area = screen.visibleFrame
        // Keep the actual pointer away from the test window's reveal zone.
        let width = min(area.width / 2 - 24, 850)
        let x = NSEvent.mouseLocation.x < area.midX ? area.maxX - width - 12 : area.minX + 12
        let frame = NSRect(x: x, y: area.minY + 48, width: width, height: min(area.height - 96, 700))
        let file = SessionSnapshot.Tab.file(path: photo.path, view: nil)
        let tabs: [SessionSnapshot.Tab] = windowed ? [file] : [file, .homeKeeping(.recent, folder: nil, under: file)]
        let snapshot = SessionSnapshot(windows: [.init(frame: frame, screen: nil, fullScreen: !windowed,
            selected: tabs.count - 1, tabs: tabs)])
        var completed = false
        registry.open(session: snapshot, completion: { completed = true })
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        while !completed && ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        guard completed, let active = registry.active, let window = active.window, let toolbar = window.toolbar else {
            print("FAIL session restoration did not complete")
            return false
        }
        if windowed {
            active.bringToFront()
            NSApp.activate(ignoringOtherApps: true)
            let keyDeadline = ContinuousClock.now.advanced(by: .seconds(2))
            while !window.isKeyWindow && ContinuousClock.now < keyDeadline { try? await Task.sleep(for: .milliseconds(20)) }
            guard window.isKeyWindow else {
                print("FAIL test window did not become key")
                return false
            }
            active.toggleToolbarPin()
        }
        func check(_ phase: String, showingHome: Bool) async -> Bool {
            // AppKit attaches the native item views on its next update. Windowed auto-hide also has a short hold.
            try? await Task.sleep(for: .milliseconds(350))
            window.contentView?.superview?.layoutSubtreeIfNeeded()
            let fullScreen = window.styleMask.contains(.fullScreen)
            let host = toolbar.items.compactMap(\.view).compactMap(\.window).first
            let top = window.contentView?.safeAreaInsets.top ?? -1
            let nativeReveal = NSApp.currentSystemPresentationOptions.contains(.autoHideToolbar)
            let visibility = windowed ? toolbar.isVisible == showingHome
                : host != nil && host !== window && toolbar.isVisible && (showingHome ? top > 0 : top == 0 && nativeReveal)
            // In fullscreen AppKit can give its native titlebar host key status during the transition.
            let selected = window.tabGroup?.selectedWindow
            let focused = windowed ? window.isKeyWindow : NSApp.isActive && (selected == nil || selected === window)
            let passed = focused && fullScreen == !windowed && active.isShowingHome == showingHome && visibility
            print("\(passed ? "PASS" : "FAIL") \(phase): appActive=\(NSApp.isActive) key=\(window.isKeyWindow) fullscreen=\(fullScreen) toolbar=\(toolbar.isVisible) topInset=\(top) nativeReveal=\(nativeReveal)")
            return passed
        }
        let restored = await check("restored selected tab", showingHome: !windowed)
        if windowed { active.showHome(tab: .recent) }
        let home = await check("File View toolbar", showingHome: true)
        active.hideHome()
        let viewer = await check("viewer auto-hide without changing focus", showingHome: false)
        return restored && home && viewer && active.session.playlist?.current.standardizedFileURL == photo.standardizedFileURL
    }
}
#endif
