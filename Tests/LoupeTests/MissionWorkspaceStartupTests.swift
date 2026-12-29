import Foundation
import Testing
@testable import Loupe

@MainActor struct MissionWorkspaceStartupTests {
    @Test func workspaceSnapshotsKeepIndependentFullscreenState() throws {
        let tabs = MissionTabSessions(folder: URL(fileURLWithPath: "/Pictures", isDirectory: true))
        tabs.pin(tabs.selected)
        var first = tabs.snapshot()
        first.fullScreen = true
        var second = tabs.snapshot()
        second.fullScreen = false
        let old = tabs.snapshot()
        let encoded = try JSONEncoder().encode([first, second, old])
        let decoded = try JSONDecoder().decode([MissionTabSessions.Snapshot].self, from: encoded)
        #expect(decoded.map(\.fullScreen) == [true, false, nil])
        #expect(decoded.compactMap { $0.forStartup(restoreAll: false) }.map(\.fullScreen) == [true, false, nil])
    }

    @Test func filteringKeepsPinIdentityAndRestoresAValidSelection() {
        let folder = URL(fileURLWithPath: "/Pictures", isDirectory: true)
        let tabs = MissionTabSessions(folder: folder)
        let first = tabs.selected
        #expect(tabs.snapshot().forStartup(restoreAll: false) == nil)
        tabs.pin(first)
        _ = tabs.add(folder)
        let window = tabs.snapshot()
        #expect(window.forStartup(restoreAll: true) == window)
        let filtered = window.forStartup(restoreAll: false)
        #expect(filtered?.selected == first)
        #expect(filtered?.tabs.map(\.id) == [first])
    }
}
