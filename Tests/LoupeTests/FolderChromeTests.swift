import AppKit
import Testing
@testable import Loupe

@MainActor struct FolderChromeTests {
    @Test func nativeControlsKeepSelectionAndRejectStaleStatus() throws {
        _ = NSApplication.shared
        let chrome = FolderChrome67()
        let snapshot: [String: Any] = [
            "gen": 6, "place": 12, "total": 320, "folders": 87, "title": "Photos",
            "selectedCount": 3, "options": ["metadata": true, "names": "auto", "style": "square"] as [String: Any],
            "sizes": ["linked": false, "folder": 220, "photo": 150] as [String: Any]
        ]
        chrome.apply(snapshot: snapshot)
        chrome.status(["gen": 5, "selectedCount": 123])
        let labels = chrome.footer.subviews.compactMap { ($0 as? NSTextField)?.stringValue }
        #expect(labels.contains("3 of 320 selected"))
        var command: [String: Any] = [:]
        chrome.send = { command = $0 }
        let favorite = try #require(chrome.header.subviews.compactMap { $0 as? NSButton }.first { $0.title == "☆" })
        favorite.performClick(nil)
        #expect(command["gen"] as? Int == 6)
        #expect(command["place"] as? Int == 12)
        #expect(command["op"] as? String == "favorite")
    }

    @Test func controlsWrapInsideTheHeader() {
        _ = NSApplication.shared
        let chrome = FolderChrome67()
        chrome.apply(snapshot: ["total": 200, "folders": 17, "title": String(repeating: "A", count: 120),
                                "sizes": ["linked": false]])
        for width: CGFloat in [390, 670, 1040, 1680] {
            chrome.header.frame = CGRect(x: 0, y: 0, width: width, height: 400)
            chrome.header.layoutSubtreeIfNeeded()
            for view in chrome.header.subviews where !view.isHidden {
                #expect(view.frame.minX >= 0 && view.frame.maxX <= width)
                #expect(view.frame.minY >= 0 && view.frame.maxY <= chrome.headerHeight)
            }
        }
    }
}
