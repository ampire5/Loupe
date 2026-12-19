#if DEBUG
import AppKit
import HomeScreenKit
import LoupeCore
import WebKit

extension WebFileBench {
    static func exerciseDirect(_ viewer: ViewerWindowController, root: URL) async throws {
        func wait(_ label: String, _ match: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(10)
            while !match() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(30)) }
            print("DIRECT", label, match(), viewer.isShowingHome, viewer.directFolder?.webTab.collection.entries.count ?? -1)
            if !match(), let host = viewer.directFolder {
                print("DIRECT JS", try await host.page.web.evaluateJavaScript("JSON.stringify({...pilot.report(), parked, layoutDirty, anchor, frameRequest})") as Any)
                print("DIRECT anchor", host.webAnchor?.index as Any, host.webTab.anchor?.index as Any)
                print("DIRECT state", host.location, host.webSelection as Any, host.webTab.phase, host.page.running, host.page.metrics)
            }
            try check(match())
        }
        func waitPage(_ page: WebFilePilot, total: Int) async throws {
            let end = ContinuousClock.now + .seconds(6)
            while ContinuousClock.now < end {
                let ready = try await page.web.evaluateJavaScript("!parked && !layoutDirty && model.gen === \(page.generation) && model.total === \(total) && pilot.report().loaded > 0") as? Bool
                if ready == true { return }
                try await Task.sleep(for: .milliseconds(30))
            }
            throw Failure.failed(#line)
        }
        let started = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        viewer.startEmpty()
        print("DIRECT start CPU ms", Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - started) / 1e6)
        let host = try require(viewer.directFolder)
        let page = try require(viewer.webFilePilot)
        try await wait("start") { page.ready && page.showsStart && page.images.served > 0 }
        try check(viewer.browserView == nil && !host.header.allowsNameFilter)
        viewer.window?.contentView?.layoutSubtreeIfNeeded()
        let initialSize = host.container.bounds.size
        let search = NSSearchField()
        var lookups = 0
        host.tools.lookup = { id in
            if id == HomeCollections.everything {
                lookups += 1
                return HomeSourceInfo(title: id, page: search)
            }
            return HomeSourceInfo(title: id, page: NSView())
        }
        viewer.showHome(tab: .everything)
        viewer.browserVisibilityChanged(true)
        try check(host.showsTool && !page.running && !host.tools.isHidden && search.window === viewer.window)
        search.stringValue = "Fixture"
        viewer.browserVisibilityChanged(false)
        try check(host.tools.isHidden && host.target.liveIDs.isEmpty)
        viewer.browserVisibilityChanged(true)
        host.load(.source(HomeCollections.webImages))
        try check(search.isHiddenOrHasHiddenAncestor && host.locationTitle == "Web Images")
        host.load(.source(HomeCollections.stash))
        try check(host.locationTitle == "Library" && !host.tools.isHidden)
        host.performWebCommand(.history(back: true))
        host.performWebCommand(.history(back: true))
        try check(host.locationTitle == "Everything" && search.stringValue == "Fixture" && lookups == 1)
        viewer.window?.contentView?.layoutSubtreeIfNeeded()
        print("DIRECT sizes", initialSize, host.container.bounds.size, page.web.bounds.size, host.tools.bounds.size)
        try check(host.container.bounds.size == initialSize && page.web.bounds.height > 300)
        print("DIRECT tool pages PASS")
        host.load(.source(HomeCollections.recent))
        try check(host.tools.isHidden && viewer.browserView == nil)
        try await wait("recent") { host.webTab.collection.entries.count == 14 && page.images.count > 0 }
        try await waitPage(page, total: 14)
        try check(host.webMenu(id: host.webTab.collection.entries[0].id) != nil)
        host.load(.source(HomeCollections.sessions))
        try await wait("sessions") { host.webTab.collection.hasComplete && viewer.browserView == nil }
        host.load(.places)
        try await wait("places") { host.webTab.collection.hasComplete && !host.webTab.collection.entries.isEmpty }
        try check(!viewer.canChooseCardStyle)
        let large = root.appendingPathComponent("Long", isDirectory: true)
        viewer.startBrowsing(large)
        let collection = host.webTab.collection
        try await wait("listing") { collection.entries.count == 10000 && page.images.count > 0 && collection.hasComplete }
        try await wait("preview") { viewer.missionTabImage != nil }
        try check(host.header.allowsNameFilter)
        let sidebar = try require(host.header.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == "Toggle Sidebar" })
        for _ in 0..<2 {
            page.toggleSide()
            try check(sidebar.contentTintColor == .labelColor && (sidebar.accessibilityValue() as? NSNumber)?.boolValue == page.sidebarVisible)
        }
        let second = collection.entries[1].id
        _ = try await page.web.evaluateJavaScript("document.querySelector('.card[data-i=\"1\"]').click()")
        try await wait("selection") { host.webSelection == second }
        try check(host.webMenu(id: second)?.items.isEmpty == false)
        let keyWindow = try require(viewer.window)
        // The foreground app may change between events during this automated replay.
        viewer.benchReplayKeys(true)
        defer { viewer.benchReplayKeys(false) }
        func arrowFromChrome(_ code: UInt16, command: Bool = false) throws {
            try check(keyWindow.makeFirstResponder(nil))
            let scalar = [0xf702, 0xf703, 0xf701, 0xf700][Int(code) - 123]
            let chars = String(UnicodeScalar(scalar)!)
            let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: command ? [.command, .function, .numericPad] : [.function, .numericPad],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: keyWindow.windowNumber,
                context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
            keyWindow.sendEvent(event)
        }
        try arrowFromChrome(124)
        try await wait("chrome right") { host.webSelection == collection.entries[2].id }
        try arrowFromChrome(123)
        try await wait("chrome left") { host.webSelection == second }
        try arrowFromChrome(125)
        try await wait("chrome down") { host.webSelection != nil && host.webSelection != second }
        try arrowFromChrome(126)
        try await wait("chrome up") { host.webSelection == second }
        _ = try await page.web.evaluateJavaScript("""
            document.activeElement.blur();
            document.body.dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowRight',bubbles:true,cancelable:true}))
            """)
        try await wait("body right") { host.webSelection == collection.entries[2].id }
        try arrowFromChrome(123)
        try await wait("grid return") { host.webSelection == second }
        let keptControl = try await page.web.evaluateJavaScript("""
            (() => {
                const input = document.getElementById('size');
                input.focus();
                const local = input.dispatchEvent(new KeyboardEvent('keydown',
                    {key:'ArrowRight', bubbles:true, cancelable:true}));
                return local && document.activeElement === input;
            })()
            """)
        try check(keptControl as? Bool == true)
        _ = try await page.web.evaluateJavaScript("""
            document.getElementById('metadata').focus();
            document.activeElement.dispatchEvent(new KeyboardEvent('keydown',
                {key:'ArrowRight',bubbles:true,cancelable:true}))
            """)
        try await wait("switch right") { host.webSelection == collection.entries[2].id }
        _ = try await page.web.evaluateJavaScript("""
            document.getElementById('fit').focus();
            document.activeElement.dispatchEvent(new KeyboardEvent('keydown',
                {key:'ArrowLeft',bubbles:true,cancelable:true}))
            """)
        try await wait("button left") { host.webSelection == second }
        print("DIRECT arrows PASS")
        host.toggleInspector()
        try check(host.webInspector)
        host.toggleInspector()
        host.filter(BrowserFilter(text: "Frame 00001.jpg"))
        try await wait("filter") { collection.entries.count == 1 }
        try await waitPage(page, total: 1)
        host.filter(BrowserFilter())
        try await wait("clear") { collection.entries.count == 10000 && page.images.count > 0 }
        try await waitPage(page, total: 10000)
        _ = try await page.web.evaluateJavaScript("pilot.scrollTo(.45)")
        try await wait("anchor") { (host.webAnchor?.index ?? 0) > 3500 }
        let anchor = try require(host.webAnchor)
        guard case .homeOver(.folders, let path, _, let browser) = viewer.sessionTab() else { throw Failure.failed(#line) }
        try check(path == large.path && browser?.selection == second && browser?.anchor == anchor)
        let snapshot = viewer.sessionTab()
        try arrowFromChrome(126, command: true)
        try await wait("up") { host.location == .folder(root) && collection.selection.primaryID == large.path && collection.hasComplete }
        try await wait("verified mixed folder") { host.webTab.listingStatus.phase == .complete && !host.webTab.listingStatus.isWaiting }
        try await waitPage(page, total: collection.entries.count)
        try check(viewer.canChooseCardStyle)
        let folderGeneration = page.generation
        let originalWidth = try require(try await page.web.evaluateJavaScript("photoLayout.width") as? Double)
        for style in [CardStyle.cards, .list, .posters] {
            let item = NSMenuItem(title: "", action: #selector(ViewerWindowController.chooseCardStyle(_:)), keyEquivalent: "")
            item.tag = try require(CardStyle.allCases.firstIndex(of: style))
            viewer.chooseCardStyle(item)
            try check(viewer.validateMenuItem(item) && item.state == .on)
            try check(host.folders.cardStyle(for: .folder(large)) == style)
            var ready = false
            for _ in 0..<100 {
                try await Task.sleep(for: .milliseconds(20))
                ready = try await page.web.evaluateJavaScript("""
                    !layoutDirty && folderCards.dataset.style === '\(style.rawValue)' &&
                    !!folderCards.querySelector('.card') && photoLayout.width === \(originalWidth)
                    """) as? Bool == true
                if ready { break }
            }
            print("DIRECT mode", style, ready, folderGeneration, page.generation)
            try check(ready && host.webSelection == large.path && collection.hasComplete)
        }
        print("DIRECT folder layouts PASS")
        host.performWebCommand(.history(back: true))
        try await wait("back") { host.webSelection == second && host.webAnchor?.id == anchor.id && !host.target.visibleIDs.isEmpty }
        let original = collection.entries[1].url
        let scratch = try await Task.detached {
            let fm = FileManager.default
            let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: false)
            do { try fm.copyItem(at: original, to: dir.appendingPathComponent("Original.jpg")) }
            catch { try? fm.removeItem(at: dir); throw error }
            return dir
        }.value
        defer { Task.detached { try? FileManager.default.removeItem(at: scratch) } }
        viewer.startBrowsing(scratch)
        try await wait("temporary folder") { collection.hasComplete && collection.entries.count == 1 }
        let item = collection.entries[0].id
        try check(host.webMenu(id: item) != nil)
        try await host.renameWebEntry(id: item, revision: collection.selection.revision, name: "Renamed.jpg")
        try await wait("rename") { collection.entries.first?.name == "Renamed.jpg" }
        let names = try await Task.detached { try FileManager.default.contentsOfDirectory(atPath: scratch.path) }.value
        try check(names == ["Renamed.jpg"])
        viewer.restore(.open(snapshot))
        viewer.browserVisibilityChanged(true)
        try await wait("restore") {
            collection.hasComplete && host.webSelection == second && host.webTab.anchor?.id == anchor.id &&
                host.target.visibleIDs.contains(anchor.id)
        }
        viewer.browserVisibilityChanged(false)
        try check(host.webTab.phase == .parked && host.target.liveIDs.isEmpty)
        viewer.browserVisibilityChanged(true)
        try await wait("resume") { host.webAnchor?.id == anchor.id && !host.target.visibleIDs.isEmpty }
        try await waitPage(page, total: 10000)
        print("DIRECT layout", host.container.frame, page.web.frame, try await page.web.evaluateJavaScript("JSON.stringify([innerWidth,innerHeight,viewport.clientHeight,grid.offsetTop])") as Any)
        _ = try await page.web.evaluateJavaScript("pilot.scrollTo(0)")
        try await wait("top") { host.webAnchor?.index == 0 && page.images.count > 0 }
        let tabBar = try require(host.tabMount.subviews.compactMap { $0 as? MissionTabStrip }.first)
        tabBar.layoutSubtreeIfNeeded()
        try check(tabBar.bounds.width == host.container.bounds.width && tabBar.bounds.height == MissionTabStrip.height)
        if ProcessInfo.processInfo.environment["LOUPE_TAB_CAPTURE"] != nil {
            let bitmap = try require(tabBar.bitmapImageRepForCachingDisplay(in: tabBar.bounds))
            tabBar.cacheDisplay(in: tabBar.bounds, to: bitmap)
            let tabs = try require(bitmap.representation(using: .png, properties: [:]))
            let tabsOutput = root.deletingLastPathComponent().appendingPathComponent("pilot-tabs.png")
            try await Task.detached { try tabs.write(to: tabsOutput) }.value
            let shot = try await page.web.takeSnapshot(configuration: nil)
            let data = try require(shot.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?.representation(using: .png, properties: [:]))
            let output = root.deletingLastPathComponent().appendingPathComponent("pilot-direct.png")
            try await Task.detached { try data.write(to: output) }.value
        }
        host.filter(BrowserFilter(text: "Frame 0000"))
        try await wait("viewer filter") { collection.entries.count == 10 }
        try await waitPage(page, total: 10)
        try arrowFromChrome(125, command: true)
        try await wait("viewer") { !viewer.isShowingHome && host.webTab.phase == .hidden }
        guard case .file(let opened, _) = viewer.sessionTab() else { throw Failure.failed(#line) }
        try check(opened == second)
        try await wait("command panel") { viewer.commandPanel?.active == true }
        let panel = try require(viewer.commandPanel)
        try check(!panel.isHidden && viewer.window?.toolbar?.isVisible == false)
        func command(_ name: String, until condition: String) async throws {
            _ = try await panel.web.evaluateJavaScript("document.getElementById('\(name)').click()")
            for _ in 0..<100 {
                try await Task.sleep(for: .milliseconds(30))
                if try await panel.web.evaluateJavaScript(condition) as? Bool == true { return }
            }
            print("PANEL failed", name, try await panel.web.evaluateJavaScript("document.querySelector('nav').innerText") as Any)
            throw Failure.failed(#line)
        }
        try await command("actual", until: "$('actual').getAttribute('aria-pressed') === 'true'")
        try await command("fit", until: "$('fit').getAttribute('aria-pressed') === 'true'")
        try await command("next", until: "$('position').textContent.startsWith('3')")
        try await command("previous", until: "$('position').textContent.startsWith('2')")
        try check(viewer.commandPanel === panel)
        let window = try require(viewer.window)
        let size = try require(window.contentView?.bounds.size)
        window.setContentSize(NSSize(width: 390, height: size.height))
        try await wait("narrow panel") { panel.web.bounds.width < 420 }
        try await command("more", until: "!tray.hidden && nav.scrollWidth <= nav.clientWidth")
        try check(panel.tracking)
        try await command("more", until: "tray.hidden")
        window.setContentSize(size)
        try await wait("restored panel") { panel.web.bounds.width > 900 }
        try await command("zoom", until: "true")
        try await wait("numeric zoom") { viewer.benchTrackingNumbers }
        viewer.closeBenchNumbers()
        try await wait("closed numeric zoom") { !viewer.benchTrackingNumbers }
        let peer = try require(viewer.registry?.makeController?())
        let other = try require(peer.window)
        window.tabbingMode = .preferred
        window.addTabbedWindow(other, ordered: .below)
        window.tabGroup?.selectedWindow = window
        viewer.refreshMissionTabs()
        window.contentView?.layoutSubtreeIfNeeded()
        let shared = try require(panel.tabs.subviews.first as? MissionTabStrip)
        try check(shared.bounds.height == MissionTabStrip.height && panel.web.bounds.height == panel.headerHeight - MissionTabStrip.height)
        try check(!shared.isHidden && !panel.isHidden && window.toolbar?.isVisible == false)
        let headerHeight = panel.headerHeight
        try check(viewer.benchViewerInset == headerHeight)
        for _ in 0..<3 {
            viewer.benchViewerPresentation(fullScreen: true, pinned: true)
            try check(panel.shown && panel.active && viewer.benchViewerInset == headerHeight)
            try check(shared.superview === panel.tabs && window.toolbar?.isVisible == false)
            viewer.benchViewerPresentation(fullScreen: true, pinned: false)
            try check(panel.active && viewer.benchViewerInset == 0 && window.toolbar?.isVisible == false)
            viewer.benchViewerPresentation(fullScreen: false, pinned: true)
            try check(panel.shown && viewer.commandPanel === panel && viewer.benchViewerInset == headerHeight)
        }
        print("DIRECT fullscreen policy PASS")
        print("DIRECT grouped panel PASS")
        let registry = try require(viewer.registry)
        let viewerID = viewer.session.cacheID.raw
        func checkSingleStrip(in mount: NSView) throws {
            window.contentView?.layoutSubtreeIfNeeded()
            let mounts = [host.tabMount as NSView, panel.tabs] + window.titlebarAccessoryViewControllers.map { $0.view }
            let strips = mounts.flatMap { $0.subviews.compactMap { $0 as? MissionTabStrip } }
            try check(strips.count == 1 && strips.first === tabBar && tabBar === shared)
            try check(shared.superview === mount && !shared.isHiddenOrHasHiddenAncestor && shared.bounds.width > 0)
            try check(registry.missionTabs(for: viewer).filter(\.isSelected).map(\.id) == [viewerID])
        }
        try checkSingleStrip(in: panel.tabs)
        registry.detachMissionTab(viewerID, beside: viewer,
                                  at: NSPoint(x: window.frame.midX, y: window.frame.maxY - 24))
        try check(window.tabGroup?.windows.contains(other) != true)
        try await wait("standalone viewer") { shared.isHidden && panel.acceptsCommands && viewer.benchViewerInset == panel.headerHeight }
        try check(viewer.commandPanel === panel && collection.selection.primaryID == second)
        try await command("actual", until: "$('actual').getAttribute('aria-pressed') === 'true'")
        try check(registry.moveMissionTab(viewerID, from: viewer, to: peer, gap: 1))
        try await wait("rejoined viewer") {
            window.tabGroup?.selectedWindow === window && window.tabGroup?.windows.count == 2 &&
            panel.acceptsCommands && !shared.isHidden && viewer.benchViewerInset == headerHeight
        }
        try check(other.tabGroup?.windows.last === window && viewer.commandPanel === panel)
        try checkSingleStrip(in: panel.tabs)
        let overviewButton = try require(shared.subviews.compactMap { $0 as? NSButton }.first {
            $0.title == "2" && $0.toolTip?.hasPrefix("Tab Overview") == true
        })
        overviewButton.performClick(nil)
        try await wait("rejoined strip overview") { registry.tabOverview(in: window) != nil }
        registry.dismissTabOverview(in: window, restoreFocus: true)
        try await wait("rejoined commands") { viewer.commandPanel === panel && panel.acceptsCommands }
        try await command("fit", until: "$('fit').getAttribute('aria-pressed') === 'true'")
        try check(collection.selection.primaryID == second && host.webTab.phase == .hidden)
        print("DIRECT commands PASS")
        _ = try await panel.web.evaluateJavaScript("$('back').click()")
        try await wait("command back") { viewer.isShowingHome && !panel.active && panel.isHidden }
        try check(shared.isDescendant(of: host.container))
        try checkSingleStrip(in: host.tabMount)
        try check(collection.selection.primaryID == second)
        print("DIRECT viewer detach and rejoin PASS")
        other.close()
        viewer.browserVisibilityChanged(true)
        try await wait("return") { viewer.directFolder === host && page.running && host.webSelection == second && page.images.count > 0 }
        try check(tabBar.superview === host.tabMount && !tabBar.isHidden)
        try check(collection.filter.text == "Frame 0000" && collection.entries.count == 10)
        host.filter(BrowserFilter(kind: .photos, text: "Frame 00"))
        try await waitPage(page, total: 1000)
        _ = try await page.web.evaluateJavaScript("pilot.scrollTo(.45)")
        try await wait("filtered scroll") { (host.webAnchor?.index ?? 0) > 300 }
        let expectedAnchor = try require(host.webAnchor)
        let extra = collection.entries[3].id
        collection.select(.toggle, id: extra)
        let group = collection.selection.ids
        try check(group.count == 2)
        let encoded = try JSONEncoder().encode(viewer.sessionTab())
        let restored = try JSONDecoder().decode(SessionSnapshot.Tab.self, from: encoded)
        viewer.restore(.open(restored))
        viewer.browserVisibilityChanged(true)
        try await wait("multi session") {
            collection.hasComplete && collection.selection.ids == group && collection.filter.kind == .photos &&
                collection.filter.text == "Frame 00" && host.webAnchor?.id == expectedAnchor.id
        }
        let expectedSelection = try require(host.webSelection)
        host.header.showFilter()
        let caret = host.header.filterSelection
        viewer.toggleWebFilePilot()
        try await wait("fallback") { viewer.directFolder == nil && viewer.browserView?.location == .folder(large) }
        let native = try require(viewer.browserView)
        try await wait("filtered handoff") {
            native.pilotEntries.count == 1000 && native.selectedEntry?.id == expectedSelection && native.filterText == "Frame 00"
        }
        try check(Set(native.selectedEntries.map(\.id)) == group)
        if caret != nil { try check(keyWindow.firstResponder is NSTextView) }
        try check(abs((native.anchor?.index ?? 0) - expectedAnchor.index) < 20)
        print("DIRECT handoff PASS")
        print("DIRECT PASS")
    }
}
#endif
