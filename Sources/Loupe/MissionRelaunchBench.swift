#if DEBUG
import AppKit
import HomeScreenKit

extension WebFileBench {
    // Runs only in a separate QA bundle. Use the app's own startup and termination paths.
    static func checkMissionLaunch(_ viewer: ViewerWindowController) {
        guard Bundle.main.bundleIdentifier == "local.loupe.mission-check",
              let phase = ProcessInfo.processInfo.environment["LOUPE_RELAUNCH_PHASE"],
              let path = ProcessInfo.processInfo.environment["LOUPE_WEB_PILOT_FIXTURE"] else { return }
        Task { @MainActor in
            do {
                @MainActor func wait(_ label: String, for condition: @MainActor () -> Bool) async throws {
                    for _ in 0..<500 {
                        if condition() { return }
                        try await Task.sleep(for: .milliseconds(30))
                    }
                    print("MISSION_APP timeout", label)
                    throw Failure.failed(#line)
                }
                let sessions = try require(viewer.missionSessions)
                let folder = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("Roll 001", isDirectory: true)
                if phase == "seed" {
                    try await wait("Start") { viewer.directFolder?.page.ready == true && viewer.isShowingHome }
                    let id = viewer.missionAdd(folder)
                    try await wait("listing") { viewer.directFolder?.webTab.collection.entries.count == 100 }
                    let window = try require(viewer.window)
                    let header = try require(viewer.directFolder?.header)
                    let app = try require(NSApp.delegate as? AppDelegate)
                    let menu = try require(NSApp.mainMenu)
                    window.makeKeyAndOrderFront(nil)
                    try await wait("key") { window.isKeyWindow }
                    header.showFilter()
                    let field = try require(header.subviews.compactMap { $0 as? NSSearchField }.first)
                    let editor = try require(field.currentEditor() as? NSTextView)
                    editor.insertText("xxx-missing", replacementRange: editor.selectedRange())
                    try await wait("editor input") { viewer.directFolder?.webTab.collection.filter.text == "xxx-missing" }
                    editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
                    try await wait("escape and grid focus") {
                        viewer.directFolder?.webTab.collection.entries.count == 100 &&
                        viewer.directFolder?.page.ownsInput == true && field.stringValue.isEmpty
                    }
                    print("MISSION_APP filter and focus PASS")
                    @MainActor func tabKey(_ flags: NSEvent.ModifierFlags) throws {
                        let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                            characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
                        try check(menu.performKeyEquivalent(with: event))
                    }
                    try tabKey(.control)
                    try check(sessions.current.start)
                    try tabKey([.control, .shift])
                    try check(sessions.selected == id)
                    app.showPreviousTab(nil)
                    try check(sessions.current.start)
                    app.showNextTab(nil)
                    try check(sessions.selected == id)
                    try await wait("before close") { viewer.directFolder?.webTab.collection.entries.count == 100 }
                    app.closeTab(nil)
                    try check(sessions.current.start && sessions.canReopen)
                    app.reopenClosedTab(nil)
                    try await wait("reopen") { viewer.directFolder?.webTab.collection.entries.count == 100 }
                    try check(sessions.current.folder == folder && sessions.selected != id && !sessions.canReopen)
                    sessions.pin(sessions.selected)
                    app.closeTab(nil)
                    try check(sessions.tabs.count == 2 && sessions.current.pinned)
                    print("MISSION_APP tab keys, close, reopen, pin PASS")
                    let file = try require(viewer.directFolder?.webTab.collection.entries.first?.url)
                    viewer.open(file)
                    MissionToolbarStyle.current = .labeled
                } else {
                    try await wait("restore") { sessions.tabs.count == 2 }
                    try check(MissionToolbarStyle.current == .labeled)
                    try check(sessions.current.folder.path == folder.path && sessions.current.pinned)
                }
                try await wait("shared viewer") { viewer.commandPanel?.active == true && viewer.commandPanel?.ready == true }
                try check(viewer.commandPanel?.web === viewer.directFolder?.page.web)
                try check(sessions.tabs.first?.pinned == true && sessions.tabs.last?.start == true)
                guard case .file(let opened, _) = viewer.sessionTab() else { throw Failure.failed(#line) }
                try check(opened == sessions.current.viewer?.path)
                if phase != "seed" {
                    viewer.missionSelect(try require(sessions.tabs.last?.id))
                    try await wait("return to Start") { viewer.directFolder?.location == MissionStartPage.location }
                }
                print("MISSION_APP PASS", phase)
            } catch { print("MISSION_APP FAIL", error) }
            fflush(nil)
            NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
        }
    }
}
#endif
