import AppKit
import LoupeCore
import LoupeDirector

/// All application windows use logical sessions. Lab and probe builds may use a separate state profile.
enum MissionWorkspace {
    static let usesReleaseProfile = Bundle.main.object(forInfoDictionaryKey: "LoupeNavigationRC") as? Bool
        ?? (Bundle.main.object(forInfoDictionaryKey: "LoupeZoomLab") as? Bool != true)
    static let directorPlugin = DirectorPlugin(
        available: !usesReleaseProfile || Bundle.main.object(forInfoDictionaryKey: "LoupeContextEditor") as? Bool == true,
        preferences: .standard)
    static let contextEditorEnabled: Bool = {
        #if DEBUG
        // Isolated replay tools exercise the plugin without saving an opt-in.
        if CommandLine.arguments.contains("--photo-transition-bench"),
           CommandLine.arguments.contains("--context-audit") || CommandLine.arguments.contains("--context-fullscreen")
            || CommandLine.arguments.contains("--director-navigation") {
            return true
        }
        #endif
        return directorPlugin.enabled
    }()
    static let directory: URL = {
        #if DEBUG
        if let directory = SettingsReloadBench.stateDirectory { return directory }
        if Bundle.main.bundleIdentifier == "local.loupe.mission-check",
           let path = ProcessInfo.processInfo.environment["LOUPE_RELAUNCH_DIR"] {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        #endif
        if usesReleaseProfile { return URL.applicationSupportDirectory.appendingPathComponent("Loupe", isDirectory: true) }
        let lab = Bundle.main.object(forInfoDictionaryKey: "LoupeZoomLab") as? Bool == true
        return URL.applicationSupportDirectory.appendingPathComponent(lab ? "Loupe Zoom Lab" : "Loupe Mission", isDirectory: true)
    }()
    @MainActor static let store = MissionTabSessionStore(url: directory.appendingPathComponent("windows.json"))

    @MainActor static func startupWindows(sessions: SessionStore?, restoreAll: Bool) async -> [MissionTabSessions.Snapshot] {
        let saved = await store.loadWindows()
        guard usesReleaseProfile else { return saved }
        if !saved.isEmpty {
            return saved.compactMap { $0.forStartup(restoreAll: restoreAll) }
        }
        guard let legacy = await sessions?.last() else { return [] }
        let source = restoreAll ? legacy : legacy.pinnedOnly
        return source.windows.compactMap { MissionTabSessions.importing($0) }
    }

    @MainActor static func configure(_ viewer: ViewerWindowController) {
        let sessions = MissionTabSessions(folder: URL(fileURLWithPath: "/", isDirectory: true))
        sessions.current.start = true
        viewer.missionSessions = sessions
        viewer.useDirectFolders = true
        viewer.window?.tabbingMode = .disallowed
    }

    @MainActor static func save(_ controllers: [ViewerWindowController]) {
        let snapshots = controllers.compactMap { controller -> MissionTabSessions.Snapshot? in
            controller.captureMission()
            guard var snapshot = controller.missionSessions?.snapshot(), let window = controller.window else { return nil }
            snapshot.fullScreen = window.styleMask.contains(.fullScreen)
            return snapshot
        }
        if !snapshots.isEmpty { store.saveWindows(snapshots) }
    }
}

extension WindowRegistry {
    @discardableResult
    func transferMission(_ id: Int, from source: ViewerWindowController, to target: ViewerWindowController,
                         gap: Int?, newWindow: Bool = false) -> Bool {
        guard !isQuitting, source !== target, hasViewer(source), hasViewer(target),
              source.window?.attachedSheet == nil, target.window?.attachedSheet == nil,
              let origin = source.missionSessions, let destination = target.missionSessions else { return false }
        let sole = origin.tabs.count == 1
        let active = origin.selected == id
        source.captureMission()
        if !newWindow { target.captureMission() }
        guard origin.transfer(id, to: destination, replacingDestination: newWindow,
                              replacingSoleSource: true, gap: gap) != nil else { return false }
        if sole { source.window?.close() }
        else if active { source.activateMission() }
        else { source.refreshMissionTabs() }
        target.activateMission()
        target.window?.makeKeyAndOrderFront(nil)
        return true
    }

    func detachLogicalTab(_ id: Int, from source: ViewerWindowController, at point: NSPoint) {
        guard !isQuitting, let tabs = source.missionSessions, tabs.tabs.count > 1,
              tabs.tabs.contains(where: { $0.id == id }), let size = source.window?.frame.size,
              let target = makeController?(), let window = target.window else { return }
        if target.missionSessions == nil { MissionWorkspace.configure(target) }
        window.setFrame(NSRect(origin: .zero, size: size), display: false)
        window.setFrameTopLeftPoint(point)
        if !transferMission(id, from: source, to: target, gap: nil, newWindow: true) { window.close() }
    }
}

extension MissionTabSessions.Snapshot {
    func forStartup(restoreAll: Bool) -> Self? {
        guard !restoreAll else { return self }
        var snapshot = self
        snapshot.tabs = tabs.filter(\.pinned)
        guard let first = snapshot.tabs.first else { return nil }
        if !snapshot.tabs.contains(where: { $0.id == selected }) { snapshot.selected = first.id }
        return snapshot
    }
}
