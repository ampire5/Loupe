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
        let sessions = try #require(origin.missionSessions)
        let original = sessions.selected
        origin.startBrowsing(folder)
        let browser = try #require(origin.directFolder)

        origin.newWindowForTab(nil)

        #expect(registry.controllers.count == 1)
        #expect(sessions.tabs.count == 2 && sessions.current.start)
        #expect(browser.location == MissionStartPage.location)
        origin.missionSelect(original)
        #expect(origin.directFolder === browser && browser.location == .folder(folder))
    }

    @Test func newTabWithNoWindowsShowsStart() throws {
        let registry = makeRegistry()
        defer { close(registry) }
        registry.newTab()
        let owner = try #require(registry.controllers.first)
        #expect(registry.controllers.count == 1)
        #expect(owner.missionSessions?.current.start == true)
        #expect(owner.directFolder?.location == MissionStartPage.location)
    }

    @Test func openingAFolderInANewTabKeepsBothFolderLocations() throws {
        let registry = makeRegistry()
        defer { close(registry) }
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let child = folder.appendingPathComponent("Child", isDirectory: true)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        let origin = try #require(registry.makeController?())
        let sessions = try #require(origin.missionSessions)
        let original = sessions.selected
        origin.startBrowsing(folder)
        let browser = try #require(origin.directFolder)

        registry.browseInNewTab(child, beside: origin)

        #expect(registry.controllers.count == 1)
        #expect(sessions.tabs.count == 2 && sessions.current.folder == child)
        #expect(browser.location == .folder(child))
        origin.missionSelect(original)
        #expect(browser.location == .folder(folder))
    }

    @Test func detachMoveAndReturnPreservesLogicalFolderAndFilter() throws {
        let registry = makeRegistry()
        defer { close(registry) }
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let origin = try #require(registry.makeController?())
        origin.startEmpty()
        let original = try #require(origin.missionSessions?.selected)
        let id = origin.missionAdd(folder)
        let browser = try #require(origin.directFolder)
        browser.filter(BrowserFilter(text: "Coast"))

        registry.detachLogicalTab(id, from: origin, at: .init(x: 300, y: 500))
        let second = try #require(registry.controllers.first { $0 !== origin })
        let detached = try #require(second.missionSessions)
        #expect(origin.missionSessions?.selected == original)
        #expect(detached.tabs.count == 1 && detached.current.folder == folder)
        #expect(second.directFolder?.browserTab.collection.filter.text == "Coast")

        #expect(registry.transferMission(detached.selected, from: second, to: origin, gap: 1))
        #expect(origin.missionSessions?.tabs.count == 2)
        #expect(origin.directFolder === browser)
        #expect(browser.location == .folder(folder))
        #expect(browser.browserTab.collection.filter.text == "Coast")
    }

    @Test(arguments: [false, true])
    func restoredViewerKeepsAutoHideWithAlwaysVisibleTabs(quitInGrid: Bool) throws {
        let registry = makeRegistry()
        defer { close(registry) }
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "fullScreenToolbar")
        defer { defaults.set(previous, forKey: "fullScreenToolbar") }
        defaults.set(true, forKey: "fullScreenToolbar")
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let owner = try #require(registry.makeController?())
        let original = try #require(owner.missionSessions)
        owner.startEmpty()
        original.pin(original.selected)
        original.pin(owner.missionAdd(folder))
        let photo = folder.appendingPathComponent("sample.png")
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: photo)
        owner.open(photo)
        owner.applyFullScreenTabs(.shown)
        let originalWindow = try #require(owner.window)
        NotificationCenter.default.post(name: NSWindow.willEnterFullScreenNotification, object: originalWindow)
        let header = try #require(originalWindow.titlebarAccessoryViewControllers.first { $0.layoutAttribute == .bottom })
        #expect(header.fullScreenMinHeight > 0)
        owner.toggleToolbarPin()
        #expect(header.fullScreenMinHeight == 0)
        if quitInGrid {
            owner.showHome(tab: .folders)
            #expect(header.fullScreenMinHeight > 0)
        }
        owner.captureMission()
        let data = try JSONEncoder().encode(original.snapshot())
        let restored = try #require(registry.makeController?())
        restored.applyFullScreenTabs(.shown)
        let window = try #require(restored.window)
        NotificationCenter.default.post(name: NSWindow.willEnterFullScreenNotification, object: window)
        let snapshot = try JSONDecoder().decode(MissionTabSessions.Snapshot.self, from: data)
        let sessions = try #require(restored.missionSessions)
        let startup = try #require(snapshot.forStartup(restoreAll: false))
        try #require(sessions.restore(startup))
        restored.activateMission()
        #expect(restored.isShowingHome == quitInGrid)
        if quitInGrid { restored.open(photo) }
        #expect(!restored.isShowingHome)
        let tabs = try #require(window.titlebarAccessoryViewControllers.first { $0.layoutAttribute == .bottom })
        #expect(!tabs.isHidden)
        #expect(window.toolbar?.isVisible == true)
        #expect(tabs.fullScreenMinHeight == 0)
        restored.applyFullScreenTabs(.auto)
        restored.applyFullScreenTabs(.shown)
        #expect(tabs.fullScreenMinHeight > 0)
        #expect(sessions.snapshot().viewerToolbarPin == nil)
    }

    @Test func directGridSharesItsStripAcrossLogicalViewer() throws {
        let registry = makeRegistry()
        defer { close(registry) }
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let owner = try #require(registry.makeController?())
        let window = try #require(owner.window)
        owner.startEmpty()
        _ = owner.missionAdd(folder)
        let host = try #require(owner.directFolder)
        let bar = try #require(strip(in: window, host: host))
        for _ in 0..<3 {
            owner.hideHome()
            owner.refreshMissionTabs()
            let viewerMount = window.titlebarAccessoryViewControllers.first { !$0.isHidden && strip(in: $0.view) != nil }
            #expect(strip(in: viewerMount?.view) === bar)
            #expect(strip(in: host.container) == nil)
            owner.showHome(tab: .folders)
            #expect(strip(in: window, host: host) === bar)
        }
    }

    private func strip(in window: NSWindow, host: DirectFolderHost) -> MissionTabStrip? {
        strip(in: host.container) ?? window.titlebarAccessoryViewControllers.lazy.compactMap { strip(in: $0.view) }.first
    }

    private func strip(in view: NSView?) -> MissionTabStrip? {
        guard let view else { return nil }
        if let bar = view as? MissionTabStrip { return bar }
        return view.subviews.lazy.compactMap { strip(in: $0) }.first
    }

    private func makeRegistry() -> WindowRegistry {
        _ = NSApplication.shared
        let registry = WindowRegistry()
        let reader = FileReader(threads: 1)
        let thumbnails = ThumbnailStore(directory: nil, reader: reader, thumbSize: 320, limitBytes: 0)
        let cache = ImageCache(loader: MetalPyramidLoader(), reader: reader)
        let positions = FolderPositions(database: nil)
        let settings = FolderSettings(database: nil)
        registry.makeController = { [unowned registry] in
            let controller = ViewerWindowController(cache: cache, thumbnails: thumbnails, thumbnailsReady: nil,
                positions: positions, folderSettings: settings, recent: nil)
            MissionWorkspace.configure(controller)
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
