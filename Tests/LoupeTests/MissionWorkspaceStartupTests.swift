import Foundation
import Testing
@testable import Loupe

@MainActor struct MissionWorkspaceStartupTests {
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
