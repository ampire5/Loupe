import AppKit
import Testing
@testable import Loupe

@MainActor struct LogicalOverviewCloseTests {
    @Test func closeFollowsPinStateInLogicalOverview() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let overview = TabOverviewController()
        defer { overview.dismiss(restoreFocus: false); window.close() }
        var first = TabOverviewCard(id: 1, number: 1, name: "First", folder: "", kind: .home,
                                    rank: 1, preview: .none, pinned: true)
        let second = TabOverviewCard(id: 2, number: 2, name: "Second", folder: "", kind: .home,
                                     rank: 0, preview: .none)
        var closed: [Int] = []
        func present(protectsPinnedTabs: Bool) {
            overview.present(in: window, cards: [first, second], current: first.id,
                             requestPreview: { _, _ in .init() }, onChoose: { _ in }, onCancel: {},
                             onClose: { closed.append($0) }, protectsPinnedTabs: protectsPinnedTabs)
        }

        present(protectsPinnedTabs: true)
        overview.closeFocusedTab()
        #expect(closed.isEmpty)
        first.pinned = false
        overview.update(cards: [first, second], current: first.id)
        overview.closeFocusedTab()
        #expect(closed == [first.id])

        overview.dismiss(restoreFocus: false)
        first.pinned = true
        present(protectsPinnedTabs: false)
        overview.closeFocusedTab()
        #expect(closed == [first.id, first.id])
    }

    @Test func closingFocusedTabKeepsFocusAtItsGridPosition() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let overview = TabOverviewController()
        defer { overview.dismiss(restoreFocus: false); window.close() }
        let cards = (1...4).map {
            TabOverviewCard(id: $0, number: $0, name: "Tab \($0)", folder: "", kind: .home, rank: 0,
                            preview: .none)
        }
        overview.present(in: window, cards: cards, current: 2, requestPreview: { _, _ in .init() },
                         onChoose: { _ in }, onCancel: {})
        #expect(overview.focusedID == 2)

        overview.update(cards: cards.filter { $0.id != 2 }, current: 1)
        #expect(overview.focusedID == 3)
    }
}
