import AppKit
import HomeScreenKit
import LoupeCore
import LoupeRender
import Testing
@testable import Loupe

@MainActor @Suite(.serialized) struct RecentNavigationTests {
    @Test func startKeepsBrowserBetweenDestinations() async throws {
        _ = NSApplication.shared
        let reader = FileReader(threads: 1)
        let thumbnails = ThumbnailStore(directory: nil, reader: reader, thumbSize: 320, limitBytes: 0)
        let registry = WindowRegistry()
        registry.onTabOverviewVisibilityChange = { $0.setTabOverviewVisible($1) }
        let recent = RecentStore(database: nil)
        let fixture = ProcessInfo.processInfo.environment["LOUPE_MISSION_CAPTURE"]
        if let fixture {
            for name in ["Lake", "Coast", "North Pass"] {
                let folder = URL(fileURLWithPath: fixture + "/demo/" + name, isDirectory: true)
                recent.entered(folder, kind: .folder, gallery: nil, title: nil, clearsGallery: true)
                recent.viewed(folder, file: "01.jpg", index: 0, count: 12)
            }
        }
        let viewer = ViewerWindowController(cache: ImageCache(loader: MetalPyramidLoader(), reader: reader),
                                            thumbnails: thumbnails, thumbnailsReady: nil,
                                            positions: FolderPositions(database: nil),
                                            folderSettings: FolderSettings(database: nil), recent: recent)
        registry.add(viewer)
        let window = try #require(viewer.window)
        defer { registry.isQuitting = true; window.close() }
        window.tabbingMode = .disallowed
        window.setContentSize(NSSize(width: 1100, height: 720))
        let root = try #require(window.contentView)
        func showStart() {
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            viewer.startEmpty()
            root.layoutSubtreeIfNeeded()
            let elapsed = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start
            print("Start + layout, main CPU ms", Double(elapsed) / 1e6)
        }
        func buttons(_ v: NSView) -> [NSButton] {
            v.subviews.compactMap { $0 as? NSButton } + v.subviews.flatMap { buttons($0) }
        }
        func capture(_ name: String) async throws {
            guard let fixture else { return }
            viewer.browserVisibilityChanged(true)
            try await Task.sleep(for: .milliseconds(3900))
            print("CAPTURE", name, root.frame, viewer.browserView?.frame as Any, viewer.browserView?.liveIDs.count as Any)
            root.layoutSubtreeIfNeeded()
            let rep = try #require(root.bitmapImageRepForCachingDisplay(in: root.bounds))
            root.cacheDisplay(in: root.bounds, to: rep)
            let data = try #require(rep.representation(using: .png, properties: [:]))
            try data.write(to: URL(fileURLWithPath: fixture + "/" + name + ".png"))
        }
        if fixture != nil { viewer.browserVisibilityChanged(true) }
        showStart()
        let browser = try #require(viewer.browserView)
        let mount = try #require(root.subviews.compactMap { $0 as? MissionTabMount }.first)
        let bar = try #require(mount.subviews.compactMap { $0 as? MissionTabStrip }.first)
        let page = try #require(browser.subviews.compactMap { $0 as? MissionStartPage }.first)
        #expect(bar.frame.height == MissionTabStrip.height)
        #expect(bar.frame.width == root.bounds.width)
        #expect(!page.isHidden)
        #expect(browser.location == MissionStartPage.location)
        func open(_ name: String) throws {
            let button = try #require(buttons(page).first { $0.title == name })
            #expect(!bar.isHidden)
            #expect(button.sendAction(button.action, to: button.target))
        }
        try await capture("start")
        for _ in 0..<3 {
            try open("Favorites")
            #expect(browser.location == .source(HomeFavorites.sourceID))
            #expect(page.isHidden)
            showStart()
            try open("Files")
            #expect(browser.location == .places)
            #expect(page.isHidden)
            showStart()
            #expect(viewer.browserView === browser)
        }
        try open("Recent")
        #expect(browser.location == .source(HomeCollections.recent))
        registry.showTabOverview(in: window)
        #expect(viewer.isTabOverviewVisible)
        registry.dismissTabOverview(in: window, restoreFocus: true)
        #expect(!viewer.isTabOverviewVisible)
        #expect(viewer.browserView === browser)
        if let fixture {
            browser.show(.folder(URL(fileURLWithPath: fixture + "/demo/North Pass", isDirectory: true)), selecting: nil)
            try await capture("grid")
        }
        viewer.hideHome()
        #expect(bar.isHidden)
    }

    #if DEBUG
    @Test func overviewMatchesBothFilesAndKeepsIdentityAcrossReorder() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let overview = TabOverviewController()
        defer { overview.dismiss(restoreFocus: false); window.close() }
        let folder = "/Fixtures/Ålesund"
        let primary = URL(fileURLWithPath: folder + "/primary.jpg", isDirectory: false)
        let archive = URL(fileURLWithPath: folder + "/bound.cbz", isDirectory: false)
        let companion = try #require(ArchivePath.url(archive: archive, entry: "chapter-03/companion.jpg"))
        func spread(_ id: Int) -> TabOverviewCard {
            TabOverviewCard(id: id, number: id, name: "Spread", folder: folder, kind: .spread, rank: 1,
                            preview: .files([primary, companion], applyingOrientation: true, revisions: [nil, nil]))
        }
        let first = spread(1), second = spread(2)
        let folderCard = TabOverviewCard(id: 3, number: 3, name: "Ålesund", folder: folder, kind: .fileView, rank: 1,
                                        preview: .folderCover([companion], revisions: [:]))
        var chosen: Int?
        overview.present(in: window, cards: [first, second, folderCard], current: first.id,
                         requestPreview: { _, _ in TabOverviewPreviewResult() },
                         onChoose: { chosen = $0 }, onCancel: { [weak overview] in overview?.dismiss(restoreFocus: true) })
        overview.updateSearchForBench("alesund chapter-03/companion primary")
        #expect(overview.filteredIDs == [first.id, second.id])
        #expect(overview.focusedID == first.id)
        overview.updateSearchForBench("companion")
        #expect(overview.filteredIDs == [first.id, second.id])
        func press(_ code: UInt16, _ characters: String) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                     timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                     characters: characters, charactersIgnoringModifiers: characters,
                                                     isARepeat: false, keyCode: code))
            #expect(overview.handle(event))
        }
        try press(124, "\u{f703}")
        overview.update(cards: [second, folderCard, first], current: first.id)
        #expect(overview.filteredIDs == [second.id, first.id])
        #expect(overview.focusedID == second.id)
        try press(36, "\r")
        #expect(chosen == second.id)
        try press(53, "\u{1b}")
        #expect(overview.window == nil)
    }
    #endif
}
