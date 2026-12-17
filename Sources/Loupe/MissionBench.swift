#if DEBUG
import AppKit
import WebKit
import HomeScreenKit

extension WebFileBench {
    static func missionBench(_ registry: WindowRegistry, root: URL) async throws {
        let viewer = try require(registry.makeController?())
        let window = try require(viewer.window)
        let long = root.appendingPathComponent("Long", isDirectory: true)
        let sessions = MissionTabSessions(folder: long)
        viewer.missionSessions = sessions
        viewer.webFilePilotEnabled = true
        viewer.useDirectFolders = true
        let interactive = interactiveMission && !CommandLine.arguments.contains("--lab-smoke")
        if !interactive { window.level = .floating }
        window.tabbingMode = .disallowed
        window.setContentSize(NSSize(width: 1240, height: 780))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        viewer.startBrowsing(long)
        viewer.browserVisibilityChanged(true)
        let host = try require(viewer.directFolder)
        let page = try require(host.page)
        let web = page.web
        defer { registry.isQuitting = true; if window.isVisible { window.close() } }
        func wait(_ label: String, _ condition: () async throws -> Bool) async throws {
            for _ in 0..<600 {
                if try await condition() { return }
                try await Task.sleep(for: .milliseconds(25))
            }
            print("MISSION timeout", label, page.running, host.webTab.collection.entries.count, host.webTab.phase, window.isKeyWindow, window.occlusionState.contains(.visible))
            throw Failure.failed(#line)
        }
        func grid(_ count: Int) async throws {
            try await wait("grid") {
                guard page.running, page.ready, host.webTab.collection.entries.count == count else { return false }
                return try await web.evaluateJavaScript("!parked && model.total === \(count) && pilot.report().loaded > 0") as? Bool == true
            }
            try check(viewer.window === window && viewer.directFolder === host && host.page.web === web)
        }
        try await grid(10000)
        let local = sessions.selected
        if interactive {
            let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard event.modifierFlags.contains(.command) else { return event }
                switch event.charactersIgnoringModifiers {
                case "t": registry.newTab(beside: viewer)
                case "w":
                    if sessions.tabs.count == 1 { window.performClose(nil) }
                    else { viewer.missionClose(sessions.selected) }
                case "o":
                    let picker = NSOpenPanel()
                    picker.canChooseFiles = false
                    picker.canChooseDirectories = true
                    picker.beginSheetModal(for: window) { result in
                        if result == .OK, let url = picker.url { viewer.missionAdd(url) }
                    }
                default: return event
                }
                return nil
            }
            defer { if let monitor { NSEvent.removeMonitor(monitor) } }
            for await _ in NotificationCenter.default.notifications(named: NSWindow.willCloseNotification, object: window) { break }
            return
        }
        for i in 1...19 {
            viewer.missionAdd(root.appendingPathComponent(String(format: "Roll %03d", (i-1)%14+1), isDirectory: true))
        }
        try check(sessions.tabs.count == 20)
        try await grid(100)
        let other = sessions.selected
        let originalStyle = MissionToolbarStyle.current
        defer { MissionToolbarStyle.current = originalStyle }
        if CommandLine.arguments.contains("--mission-qa") {
            for style in [MissionToolbarStyle.labeled, .compact] {
                MissionToolbarStyle.current = style
                try await wait("file toolbar") {
                    let expected = style == .compact ? 48.0 : 64.0
                    let live = try await web.evaluateJavaScript("document.getElementById('fileView').dataset.toolbarStyle") as? String
                    return live == style.rawValue && abs(host.header.bounds.height - expected) < 1
                }
            }
            print("MISSION FileView toolbar A/B PASS")
        }
        let filter = BrowserFilter(kind: .photos, text: "Frame")
        host.filter(filter)
        try await wait("filter") { host.webTab.collection.filter == filter && host.webTab.collection.entries.count == 100 }
        let collection = host.webTab.collection
        collection.select(.toggle, id: collection.entries[4].id)
        let selection = collection.selection.ids
        try check(selection.count == 2)
        _ = try await web.evaluateJavaScript("pilot.scrollTo(.55)")
        try await wait("scroll") { (host.webAnchor?.index ?? 0) > 10 }
        let y = try require(try await web.evaluateJavaScript("viewport.scrollTop") as? Double)
        viewer.missionSelect(local)
        try await grid(10000)
        try check(collection.filter == BrowserFilter())
        viewer.missionSelect(other)
        try await grid(100)
        try await wait("state") {
            let restored = try await web.evaluateJavaScript("viewport.scrollTop") as? Double
            return collection.selection.ids == selection && collection.filter == filter && abs((restored ?? -100) - y) < 2
        }
        print("MISSION filter, multiselect, scroll PASS")
        if CommandLine.arguments.contains("--mission-qa") {
            try check(viewer.hasFileMenuTarget && viewer.fileMenuURLs == host.target.selectedEntries.map(\.url))
            try check(viewer.fileMenuURLs.count == 2)
            let duplicate = viewer.missionAdd(sessions.current.folder)
            try await grid(100)
            try check(collection.filter == BrowserFilter())
            try await wait("fresh origin") {
                (try await web.evaluateJavaScript("viewport.scrollTop") as? Double) == 0
            }
            viewer.missionClose(duplicate)
            try await grid(100)
            try await wait("duplicate folder independence") {
                let top = try await web.evaluateJavaScript("viewport.scrollTop") as? Double
                return collection.selection.ids == selection && collection.filter == filter && abs((top ?? -100) - y) < 2
            }
            print("MISSION duplicate folder PASS")
        }
        let renderer = viewer.viewerView
        let file = try require(host.webTab.collection.entries.first).url
        viewer.open(file)
        if CommandLine.arguments.contains("--accessory-lab") {
            try await wait("native viewer") { viewer.commandPanel?.active == true }
            let row = try require(viewer.commandPanel)
            let item = try require(window.titlebarAccessoryViewControllers.first { $0 is ViewerTitleAccessory })
            try check(row.web !== web && row.isDescendant(of: item.view))
            print("LAB before", row.frame, item.view.frame, row.shown, row.isHiddenOrHasHiddenAncestor, window.isVisible, window.isKeyWindow)
            viewer.benchReplayKeys(true)
            defer { viewer.benchReplayKeys(false) }
            try await wait("accessible row") { row.acceptsCommands }
            for style in [MissionToolbarStyle.labeled, .compact] {
                MissionToolbarStyle.current = style
                try await wait("row geometry") {
                    window.contentView?.superview?.layoutSubtreeIfNeeded()
                    return abs(row.frame.height - item.view.frame.height) < 1 &&
                        abs(row.frame.width - window.frame.width) < 2 && !item.isHidden &&
                        window.toolbar?.isVisible == false && viewer.benchViewerInset == 0
                }
                print("LAB row", row.frame, "content", window.contentLayoutRect, "tabs", row.tabs.frame)
            }
            for name in ["actual", "fit"] {
                _ = try await row.web.evaluateJavaScript("$('\(name)').click()")
                try await wait(name) {
                    try await row.web.evaluateJavaScript("$('\(name)').getAttribute('aria-pressed')==='true'") as? Bool == true
                }
            }
            let height = row.headerHeight
            _ = try await row.web.evaluateJavaScript("$('more').click()")
            try await wait("More") { row.tracking && item.view.frame.height > height }
            row.collapse()
            try await wait("collapse") { item.view.frame.height == height }
            if CommandLine.arguments.contains("--check-native-fullscreen") {
                viewer.benchReplayKeys(false)
                window.level = .normal
                window.toggleFullScreen(nil)
                try await wait("fullscreen entry") { window.styleMask.contains(.fullScreen) && row.window !== window && row.window != nil }
                try await Task.sleep(for: .milliseconds(900))
                print("LAB fullscreen", item.view.frame, row.frame, row.window !== window, item.fullScreenMinHeight,
                      NSApp.currentSystemPresentationOptions.contains(.autoHideToolbar), window.isKeyWindow)
                let native = row.window !== window && row.window != nil && row.shown && window.toolbar?.isVisible == false
                window.toggleFullScreen(nil)
                try await wait("fullscreen exit") { !window.styleMask.contains(.fullScreen) && row.window === window }
                try await Task.sleep(for: .milliseconds(850))
                try check(native)
                viewer.benchReplayKeys(true)
            }
            viewer.benchViewerPresentation(fullScreen: true, pinned: false)
            try check(item.fullScreenMinHeight == 0 && row.shown)
            viewer.benchViewerPresentation(fullScreen: true, pinned: true)
            try check(item.fullScreenMinHeight == height && viewer.benchViewerInset == height)
            viewer.benchViewerPresentation(fullScreen: false, pinned: true)
            viewer.missionSelect(local)
            try await grid(10000)
            try check(!window.titlebarAccessoryViewControllers.contains(item))
            viewer.missionSelect(other)
            try await wait("remount") { row.acceptsCommands }
            print("MISSION accessory A/B, commands, More, pinning, remount PASS")
            return
        }
        try await wait("viewer") { viewer.commandPanel?.active == true && viewer.commandPanel?.web === web }
        let panel = try require(viewer.commandPanel)
        try await wait("commands") { try await web.evaluateJavaScript("!!window.missionRow") as? Bool == true }
        if CommandLine.arguments.contains("--mission-qa") {
            for style in [MissionToolbarStyle.labeled, .compact] {
                MissionToolbarStyle.current = style
                try await wait("viewer toolbar") {
                    let live = try await web.evaluateJavaScript("document.getElementById('missionViewerRow').shadowRoot.querySelector('nav').dataset.style") as? String
                    return live == style.rawValue
                }
            }
            print("MISSION Viewer toolbar A/B PASS")
        }
        func countPages(_ view: NSView) -> Int {
            (view is WKWebView ? 1 : 0) + view.subviews.reduce(0) { $0 + countPages($1) }
        }
        let content = try require(window.contentView)
        try check(countPages(content) == 1)
        if CommandLine.arguments.contains("--lab-smoke") {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            try await wait("key window") { window.isKeyWindow }
            panel.present(true, visible: true)
            try await wait("panel input") { panel.acceptsCommands }
            let row = "document.getElementById('missionViewerRow').shadowRoot"
            for name in ["actual", "fit"] {
                _ = try await web.evaluateJavaScript("\(row).getElementById('\(name)').click()")
                try await wait(name) {
                    try await web.evaluateJavaScript("\(row).getElementById('\(name)').getAttribute('aria-pressed') === 'true'") as? Bool == true
                }
            }
            print("MISSION shared toolbar commands PASS")
        }
        viewer.missionSelect(local)
        try await grid(10000)
        viewer.missionSelect(other)
        try await wait("restore") {
            if case .file(let path, _) = viewer.sessionTab() { return path == file.path && viewer.commandPanel?.active == true }
            return false
        }
        try check(viewer.viewerView === renderer && viewer.commandPanel?.web === web)
        try check(viewer.fileMenuURLs == [file])
        viewer.missionClose(other)
        if CommandLine.arguments.contains("--mission-qa") {
            viewer.missionReopen()
            try await wait("reopen viewer") {
                if case .file(let path, _) = viewer.sessionTab() {
                    return path == file.path && viewer.commandPanel?.active == true
                }
                return false
            }
            try check(sessions.selected != other && viewer.viewerView === renderer && viewer.commandPanel?.web === web)
            viewer.missionClose(sessions.selected)
            print("MISSION reopen viewer PASS")
        }
        viewer.missionSelect(local)
        try await grid(10000)
        try check(countPages(content) == 1)
        print("MISSION 20 tabs, shared grid + viewer PASS")
        if CommandLine.arguments.contains("--mission-qa") {
            viewer.missionOverview()
            try check(registry.tabOverview(in: window) != nil)
            registry.dismissTabOverview()
            let previous = sessions.selected
            let picked = root.appendingPathComponent("Roll 002", isDirectory: true)
            registry.openMissionItem(picked, force: .tab, from: viewer)
            try await grid(100)
            try check(sessions.current.folder == picked && sessions.selected != previous)
            try check(!viewer.fileMenuURLs.contains(file))
            viewer.missionClose(sessions.selected)
            viewer.missionSelect(local)
            try await grid(10000)
            print("MISSION file menu targets and folder picker routes PASS")
            let moving = try require(sessions.tabs.last?.id)
            sessions.pin(moving)
            let pinned = try require(sessions.tabs.first(where: { $0.id == moving }))
            try check(pinned.pinned)
            let receiver = try require(registry.makeController?())
            receiver.useDirectFolders = true
            receiver.webFilePilotEnabled = true
            MissionWorkspace.configure(receiver)
            let receiving = try require(receiver.missionSessions)
            let second = try require(receiver.window)
            second.orderFront(nil)
            try check(registry.transferMission(moving, from: viewer, to: receiver, gap: nil, newWindow: true))
            try check(receiving.current.folder == pinned.folder && receiving.current.pinned)
            try check(receiver.directFolder?.page.web !== web)
            try check(registry.transferMission(receiving.selected, from: receiver, to: viewer, gap: 0))
            try check(sessions.current.pinned && sessions.current.folder == pinned.folder)
            try await grid(100)
            viewer.missionSelect(local)
            try await grid(10000)
            print("MISSION overview, window transfer, rejoin PASS")
        }
        if let share = ProcessInfo.processInfo.environment["LOUPE_COMPARE_SHARE"] {
            try await missionNetwork(viewer, root: root, share: URL(fileURLWithPath: share, isDirectory: true))
        }
    }
}
#endif
