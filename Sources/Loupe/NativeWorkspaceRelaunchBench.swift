#if DEBUG
import AppKit
import HomeScreenKit

/// Runs the actual application save/restore path in a separate QA bundle.
@MainActor enum NativeWorkspaceRelaunchBench {
    private struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    private static func check(_ condition: Bool, _ label: String) throws {
        guard condition else { throw Failure(description: label) }
    }

    private static func require<T>(_ value: T?, _ label: String) throws -> T {
        guard let value else { throw Failure(description: label) }
        return value
    }

    private static func wait(_ label: String, for condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !condition(), .now < deadline { try await Task.sleep(for: .milliseconds(30)) }
        try check(condition(), "Timeout at \(label)")
    }

    static func checkLaunch(_ viewer: ViewerWindowController) {
        let environment = ProcessInfo.processInfo.environment
        guard Bundle.main.bundleIdentifier == "local.loupe.mission-check",
              let phase = environment["LOUPE_RELAUNCH_PHASE"], ["seed", "restore", "cold-file"].contains(phase),
              let path = environment["LOUPE_NATIVE_RELAUNCH_FIXTURE"],
              DebugLog.isEnabled,
              environment["LOUPE_RELAUNCH_DIR"]?.isEmpty == false,
              environment["LOUPE_CONFIG_DIR"]?.isEmpty == false,
              environment["LOUPE_CACHE_DIR"]?.isEmpty == false else { return }
        Task { @MainActor in
            do {
                let sessions = try require(viewer.missionSessions, "Missing logical workspace")
                let window = try require(viewer.window, "Missing workspace window")
                let folder = URL(fileURLWithPath: path, isDirectory: true)
                    .appendingPathComponent("Roll 001", isDirectory: true)
                let toolbar = try require(window.toolbar, "Missing retained native toolbar")
                if phase == "cold-file" {
                    let expected = folder.appendingPathComponent("external.jpg")
                    try await wait("file beside restored tabs") {
                        sessions.tabs.count == 3 && viewer.session.playlist?.current.path == expected.path
                    }
                    try check(sessions.tabs.prefix(2).allSatisfy { $0.pinned }, "Missing pinned tabs")
                    try check(sessions.tabs.first?.viewer?.lastPathComponent == "previous.jpg", "Saved photo changed")
                    try check(sessions.current.id == sessions.tabs.last?.id, "File did not become active")
                    print("MISSION_APP PASS cold-file")
                    fflush(nil)
                    NSApp.perform(#selector(NSApplication.terminate(_:)), with:nil, afterDelay:0)
                    return
                }
                if phase == "seed" {
                    try await wait("Start") {
                        viewer.isShowingHome && viewer.directFolder?.gridMount.startPage?.isHidden == false
                    }
                    let id = viewer.missionAdd(folder)
                    try await wait("listing") { viewer.directFolder?.browserTab.collection.entries.count == 100 }
                    let host = try require(viewer.directFolder, "Missing folder host")
                    let header = host.header
                    let app = try require(NSApp.delegate as? AppDelegate, "Missing application delegate")
                    let menu = try require(NSApp.mainMenu, "Missing main menu")
                    window.makeKeyAndOrderFront(nil)
                    try await wait("key window") { window.isKeyWindow }
                    header.showFilter()
                    try await wait("filter field") { header.filterSelection != nil }
                    let editor = try require(window.firstResponder as? NSTextView, "Missing field editor")
                    editor.insertText("xxx-missing", replacementRange: editor.selectedRange())
                    try await wait("editor input") { host.browserTab.collection.filter.text == "xxx-missing" }
                    editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
                    try await wait("Escape and grid focus") {
                        host.browserTab.collection.entries.count == 100 &&
                        host.browserTab.collection.filter.text.isEmpty &&
                        host.page.hasGridFocus && header.filterSelection == nil
                    }
                    print("MISSION_APP filter and focus PASS")

                    @MainActor func tabKey(_ flags: NSEvent.ModifierFlags) throws {
                        let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero,
                            modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                            windowNumber: window.windowNumber, context: nil, characters: "\t",
                            charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48), "Cannot create tab key")
                        try check(menu.performKeyEquivalent(with: event), "Tab shortcut was not handled")
                    }

                    try tabKey(.control)
                    try check(sessions.current.start, "Next tab did not select Start")
                    try tabKey([.control, .shift])
                    try check(sessions.selected == id, "Previous tab did not select folder")
                    app.showPreviousTab(nil)
                    try check(sessions.current.start, "Previous Tab command did not select Start")
                    app.showNextTab(nil)
                    try check(sessions.selected == id, "Next Tab command did not select folder")
                    try await wait("listing before close") { host.browserTab.collection.entries.count == 100 }
                    app.closeTab(nil)
                    try check(sessions.current.start && sessions.canReopen, "Closed folder tab is unavailable")
                    app.reopenClosedTab(nil)
                    try await wait("reopen") { host.browserTab.collection.entries.count == 100 }
                    try check(sessions.current.folder == folder && sessions.selected != id && !sessions.canReopen,
                              "Reopened folder did not receive a new identity")
                    sessions.pin(sessions.selected)
                    app.closeTab(nil)
                    try check(sessions.tabs.count == 2 && sessions.current.pinned, "Close Tab closed a pinned tab")
                    print("MISSION_APP tab keys, close, reopen, pin PASS")
                    let file = try require(host.browserTab.collection.entries.first?.url, "Missing fixture photo")
                    viewer.open(file)
                    MissionToolbarStyle.current = .labeled
                } else {
                    try await wait("restore") { sessions.tabs.count == 2 }
                    try check(MissionToolbarStyle.current == .labeled, "Toolbar style did not survive relaunch")
                    try check(sessions.current.folder.path == folder.path && sessions.current.pinned,
                              "Pinned folder selection did not survive relaunch")
                }

                try await wait("native viewer") {
                    !viewer.isShowingHome && viewer.session.playlist?.current != nil && window.toolbar === toolbar
                }
                try check(sessions.tabs.first?.pinned == true && sessions.tabs.last?.start == true,
                          "Pin order and Start tab were not retained")
                guard case .file(let opened, _) = viewer.sessionTab() else {
                    throw Failure(description: "Missing restored photo session")
                }
                try check(opened == sessions.current.viewer?.path, "Viewer and saved photo disagree")

                if phase == "restore" {
                    viewer.missionSelect(try require(sessions.tabs.last?.id, "Missing Start tab"))
                    try await wait("return to Start") {
                        viewer.directFolder?.location == MissionStartPage.location &&
                        viewer.directFolder?.gridMount.startPage?.isHidden == false && window.toolbar === toolbar
                    }
                }
                print("MISSION_APP PASS", phase)
            } catch {
                print("MISSION_APP FAIL", error)
            }
            fflush(nil)
            // Let AppDelegate drain the logical workspace writer before exiting.
            NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
        }
    }
}
#endif
