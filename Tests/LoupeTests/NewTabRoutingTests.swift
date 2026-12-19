import AppKit
@testable import HomeScreenKit
import LoupeCore
import LoupeRender
import Testing
@testable import Loupe

@MainActor @Suite(.serialized) struct NewTabRoutingTests {
    @Test func newTabFromFileViewOpensStartAndKeepsTheOriginalBrowser() throws {
        let registry = makeRegistry()
        defer { close(registry) }
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let origin = try #require(registry.makeController?())
        let originWindow = try #require(origin.window)
        originWindow.tabbingMode = .disallowed
        origin.startBrowsing(folder)
        origin.showWindow(nil)
        originWindow.tabbingMode = .preferred
        let browser = try #require(origin.browserView)

        origin.newWindowForTab(nil)

        let tab = try #require(registry.controllers.last)
        #expect(tab !== origin)
        #expect(tab.isShowingRecent)
        #expect(tab.browserView?.location == MissionStartPage.location)
        #expect(originWindow.tabGroup?.windows.contains { $0 === tab.window } == true)
        #expect(origin.browserView === browser)
        #expect(browser.location == .folder(folder))
    }

    @Test func lazyRestoredFolderUsesItsSavedPathInTheTabStrip() throws {
        let registry = makeRegistry()
        defer { close(registry) }
        let first = try #require(registry.makeController?())
        let anchor = try #require(first.window)
        anchor.tabbingMode = .disallowed
        first.startEmpty()
        first.showWindow(nil)
        anchor.tabbingMode = .preferred

        let restored = try #require(registry.makeController?())
        let restoredWindow = try #require(restored.window)
        anchor.addTabbedWindow(restoredWindow, ordered: .above)
        anchor.tabGroup?.selectedWindow = anchor
        let folder = SessionSnapshot.Tab.homeOver(.folders, folder: "/Volumes/Photos/Trips/Winter", under: nil)
        restored.restore(.lazy(folder))

        let tab = try #require(registry.missionTabs(for: first).first { $0.id == restored.session.cacheID.raw })
        #expect(tab.title == "Winter")
        #expect(tab.subtitle == "Trips")
        #expect(tab.symbol == "folder")
        #expect(restored.pending == folder)
        #expect(restored.browserView == nil)
    }

    @Test func newTabWithNoWindowsAlsoShowsStart() throws {
        let registry = makeRegistry()
        defer { close(registry) }

        registry.newTab()

        let tab = try #require(registry.controllers.first)
        #expect(registry.controllers.count == 1)
        #expect(tab.isShowingRecent)
    }

    @Test func openingAFolderInANewTabKeepsBothFolderLocations() async throws {
        let registry = makeRegistry()
        defer { close(registry) }
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let child = folder.appendingPathComponent("Child", isDirectory: true)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        let origin = try #require(registry.makeController?())
        let originWindow = try #require(origin.window)
        originWindow.tabbingMode = .disallowed
        origin.startBrowsing(folder)
        origin.showWindow(nil)
        originWindow.tabbingMode = .preferred
        let browser = try #require(origin.browserView)

        let deadline = ContinuousClock.now + .seconds(5)
        while !browser.hasCompleteListing, .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        let source = try #require(browser.source)
        let entry = try #require(browser.completeEntries.first { $0.name == "Child" })
        let action = try #require(source.menu(for: entry, in: browser.location).first)
        #expect(action.id == "openNewTab")
        source.perform(action.id, on: entry, in: browser.location)

        let tab = try #require(registry.controllers.last)
        #expect(tab !== origin)
        #expect(tab.browserView?.location == .folder(child))
        #expect(origin.browserView === browser)
        #expect(browser.location == .folder(folder))
    }

    @Test func detachMoveAndReturnRetainTheSameBrowserAndFilter() throws {
        let registry = makeRegistry()
        defer { close(registry) }
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try #require(registry.makeController?())
        let anchor = try #require(first.window)
        anchor.tabbingMode = .disallowed
        first.startEmpty()
        first.showWindow(nil)
        anchor.tabbingMode = .preferred
        registry.browseInNewTab(folder, beside: first)
        let second = try #require(registry.controllers.last)
        let window = try #require(second.window)
        let browser = try #require(second.browserView)
        browser.filterText = "Coast"
        let id = second.session.cacheID.raw
        second.refreshMissionTabs()
        #expect(window.toolbar?.isVisible != true)
        let visibleTabs = window.titlebarAccessoryViewControllers.filter { !$0.isHidden && strip(in: $0.view) != nil }
        #expect(visibleTabs.isEmpty)
        #expect(window.tabGroup?.windows.count == 2)
        #expect(registry.moveMissionTab(id, from: second, to: second, gap: 0))
        #expect(window.tabGroup?.windows.first === window)
        registry.detachMissionTab(id, beside: second, at: NSPoint(x: anchor.frame.midX, y: anchor.frame.midY))
        #expect(window.tabGroup?.windows.contains(anchor) != true)
        #expect(second.browserView === browser)
        #expect(registry.moveMissionTab(id, from: second, to: first, gap: 1))
        #expect(anchor.tabGroup?.windows.last === window)
        #expect(window.tabGroup?.windows.count == 2)
        #expect(second.browserView === browser)
        #expect(browser.filterText == "Coast")
        let original = try #require(strip(in: window.contentView))
        second.hideHome()
        second.refreshMissionTabs()
        let visible = window.titlebarAccessoryViewControllers.filter { !$0.isHidden && strip(in: $0.view) != nil }
        #expect(visible.count == 1)
        #expect(strip(in: visible.first?.view) === original)
        #expect(strip(in: window.contentView) == nil)
        second.showHome(tab: .folders)
        #expect(strip(in: window.contentView) === original)
        #expect(visible.first?.isHidden == true || visible.first?.parent == nil)
        #expect(second.browserView === browser)
        #expect(browser.filterText == "Coast")
        #expect(browser.location == .folder(folder))
    }

    private func strip(in view: NSView?) -> MissionTabStrip? {
        guard let view else { return nil }
        if let bar = view as? MissionTabStrip { return bar }
        for child in view.subviews {
            if let bar = strip(in: child) { return bar }
        }
        return nil
    }

    @Test func directGridSharesItsStripAcrossGroupedViewer() async throws {
        let registry = makeRegistry()
        defer { close(registry) }
        let first = try #require(registry.makeController?())
        let anchor = try #require(first.window)
        anchor.tabbingMode = .disallowed
        first.startEmpty()
        first.showWindow(nil)
        anchor.tabbingMode = .preferred
        let tab = try #require(registry.makeController?())
        let window = try #require(tab.window)

        tab.useDirectFolders = true
        anchor.addTabbedWindow(window, ordered: .above)
        window.tabGroup?.selectedWindow = window
        tab.startEmpty()
        let host = try #require(tab.directFolder)
        let bar = try #require(strip(in: host.container) ?? window.titlebarAccessoryViewControllers.lazy.compactMap { strip(in: $0.view) }.first)
        var snapshot: Data?
        for round in 0..<3 {
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            tab.hideHome()
            tab.refreshMissionTabs()
            let visible = window.titlebarAccessoryViewControllers.filter { !$0.isHidden && strip(in: $0.view) != nil }
            #expect(visible.count == 1)
            #expect(strip(in: visible.first?.view) === bar)
            #expect(strip(in: host.container) == nil)
            window.contentView?.layoutSubtreeIfNeeded()
            bar.layoutSubtreeIfNeeded()
            let open = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start
            print("GROUPED height", bar.frame.height, visible.first?.view.frame.height as Any, MissionTabStrip.height)
            #expect(bar.frame.width > 0 && bar.frame.height == MissionTabStrip.height)
            #expect(!bar.isHidden)
            if round == 2, ProcessInfo.processInfo.environment["LOUPE_TAB_CAPTURE"] != nil {
                let bitmap = try #require(bar.bitmapImageRepForCachingDisplay(in: bar.bounds))
                bar.cacheDisplay(in: bar.bounds, to: bitmap)
                snapshot = bitmap.representation(using: .png, properties: [:])
            }
            let back = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            tab.startEmpty()
            window.contentView?.layoutSubtreeIfNeeded()
            print("GROUPED CPU ms", round, Double(open) / 1e6, Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - back) / 1e6)
            if WindowToolbarController.supportsExpandedTitleRow(in: window), host.fileToolbar != nil {
                #expect(strip(in: visible.first?.view) === bar)
                #expect(visible.first?.layoutAttribute == .trailing)
                #expect(window.toolbar?.isVisible == true)
            } else {
                #expect(strip(in: host.container) === bar)
                #expect(visible.first?.isHidden == true || visible.first?.parent == nil)
            }
        }
        if let snapshot, let path = ProcessInfo.processInfo.environment["LOUPE_TAB_CAPTURE"] {
            try await Task.detached { try snapshot.write(to: URL(fileURLWithPath: path)) }.value
        }
    }

    private func makeRegistry() -> WindowRegistry {
        _ = NSApplication.shared
        let registry = WindowRegistry()
        let reader = FileReader(threads: 1)
        let thumbnails = ThumbnailStore(directory: nil, reader: reader, thumbSize: 320, limitBytes: 0)
        let cache = ImageCache(loader: MetalPyramidLoader(), reader: reader)
        let positions = FolderPositions(database: nil)
        let folderSettings = FolderSettings(database: nil)
        registry.makeController = { [unowned registry] in
            let controller = ViewerWindowController(cache: cache, thumbnails: thumbnails, thumbnailsReady: nil,
                                                    positions: positions, folderSettings: folderSettings, recent: nil)
            registry.add(controller)
            return controller
        }
        return registry
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder.quicklyStandardized
    }

    private func close(_ registry: WindowRegistry) {
        registry.isQuitting = true
        for controller in registry.controllers.reversed() { controller.window?.close() }
    }
}
