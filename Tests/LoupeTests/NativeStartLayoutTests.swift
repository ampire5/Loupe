import AppKit
import HomeScreenKit
import Testing
@testable import Loupe

@MainActor struct NativeStartLayoutTests {
    @Test func sessionsHasItsOwnStartDestination() throws {
        _ = NSApplication.shared
        let page = NativeStart69(frame: NSRect(x: 0, y: 0, width: 1040, height: 720))
        let button = try #require(page.subviews.compactMap { $0 as? NSButton }.first { $0.title == "Sessions" })
        var route: String?
        page.action = { action, _, _ in route = action }
        button.performClick(nil)
        #expect(route == "sessions")
        #expect(page.categoryIndex == 0)
    }

    @Test func startHeaderKeepsControlsInsideAndApart() throws {
        _ = NSApplication.shared
        let page = NativeStart69(frame: .zero)
        let title = try #require(page.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == "New Tab" })
        let slider = try #require(page.subviews.compactMap { $0 as? NSSlider }.first)
        let choose = try #require(page.subviews.compactMap { $0 as? NSButton }.first { $0.title == "Open Folder…" })
        for width: CGFloat in [137, 390, 580, 1040] {
            page.frame = NSRect(x: 0, y: 0, width: width, height: 720)
            for category in [0, 1, 2, 3, 4] {
                page.selectCategory(category)
                page.layoutSubtreeIfNeeded()
                for control in page.subviews where !control.isHidden && control is NSControl {
                    #expect(control.frame.minX >= 0 && control.frame.maxX <= width)
                    #expect(control.frame.minY >= 0 && control.frame.maxY <= page.bounds.height)
                }
                #expect(!title.frame.intersects(choose.frame))
                if !slider.isHidden {
                    #expect(!slider.frame.intersects(title.frame))
                    #expect(!slider.frame.intersects(choose.frame))
                }
            }
        }
    }

    @Test func sidebarSearchKeepsTextAndClearButtonSeparate() throws {
        _ = NSApplication.shared
        let sidebar = HomeSidebar()
        sidebar.searchEnabled = true
        let field = try #require(sidebar.subviews.compactMap { $0 as? NSSearchField }.first)
        let cell = try #require(field.cell as? NSSearchFieldCell)
        field.stringValue = "A long folder query that needs clipping"
        for width: CGFloat in [188, 264, 390, 580, 1040] {
            sidebar.frame = NSRect(x: 0, y: 0, width: width, height: 720)
            sidebar.layoutSubtreeIfNeeded()
            #expect(field.frame.minX > 0 && field.frame.maxX < width)
            let text = cell.searchTextRect(forBounds: field.bounds)
            let clear = cell.cancelButtonRect(forBounds: field.bounds)
            let search = cell.searchButtonRect(forBounds: field.bounds)
            #expect(text.width > 0 && clear.width > 0 && search.width > 0)
            #expect(field.bounds.contains(text) && field.bounds.contains(clear) && field.bounds.contains(search))
            // The native magnifier hit box has two points of trailing padding.
            #expect(text.maxX <= clear.minX && text.minX >= search.maxX - 2)
        }
    }
}
