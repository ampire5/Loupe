import AppKit
import Testing
@testable import Loupe

@MainActor struct MissionTabStripTests {
    @Test func browsingPhotosKeepsCollectionTitleWithoutChangingOverview() {
        let folder = URL(fileURLWithPath: "/sample/Lake", isDirectory: true)
        var tab = MissionTabSessions.Tab(id: 1, folder: folder)
        for name in ["one.jpg", "panorama.png", "portrait.heic"] {
            tab.viewer = folder.appendingPathComponent(name)
            #expect(tab.stripTitle == "Lake")
            #expect(tab.title == name)
        }
        tab.viewer = folder.appendingPathComponent("journal.pdf")
        #expect(tab.stripTitle == "journal.pdf")
        tab.viewer = folder.appendingPathComponent("clip.mov")
        #expect(tab.stripTitle == "clip.mov")
        tab.viewer = folder.appendingPathComponent("Forest/trees.jpg")
        #expect(tab.stripTitle == "Forest")
    }

    @Test func retainedCardsUpdateTheirLabelsAndActions() throws {
        _ = NSApplication.shared
        let strip = MissionTabStrip()
        strip.frame.size = NSSize(width: 840, height: 118)
        let first = tab(10, title: "Winter", selected: true)
        strip.apply([first, tab(20, title: "Studio")])

        let original = try #require(button(in: strip, tip: "Winter"))
        #expect(buttons(in: strip).filter { $0.toolTip == "Close Tab" && !$0.isHidden }.count == 2)

        strip.apply([tab(20, title: "Winter Coast", selected: true, pinned: true), first])
        let updated = try #require(button(in: strip, tip: "Winter Coast"))
        #expect(original !== updated)
        #expect(original === button(in: strip, tip: "Winter"))
        #expect(button(in: strip, tip: "Unpin Tab")?.tag == 20)
        #expect(buttons(in: strip).filter { $0.toolTip == "Close Tab" && !$0.isHidden }.map(\.tag) == [10])

        strip.apply([tab(10, title: "Winter Updated", selected: true)])
        #expect(original === button(in: strip, tip: "Winter Updated"))
        #expect(button(in: strip, tip: "Winter Coast") == nil)
        #expect(buttons(in: strip).filter { $0.toolTip == "Close Tab" && !$0.isHidden }.isEmpty)
    }

    @Test func layoutUsesNativeOrderAndRevealsSelectedCard() throws {
        _ = NSApplication.shared
        let strip = MissionTabStrip()
        strip.frame.size = NSSize(width: 410, height: 63)
        strip.apply((0..<10).map { tab($0, title: "Folder \($0)", selected: $0 == 9) })
        strip.layoutSubtreeIfNeeded()

        let view = try #require(strip.subviews.compactMap { $0 as? NSScrollView }.first)
        let first = try #require(button(in: strip, tip: "Folder 0")?.superview)
        let last = try #require(button(in: strip, tip: "Folder 9")?.superview)
        #expect(first.frame.minX < last.frame.minX)
        let add = try #require(button(in: strip, tip: "New Tab"))
        #expect(add.superview === strip)
        #expect(add.frame.minX >= view.frame.maxX)
        #expect(view.documentVisibleRect.contains(last.frame))
        #expect(strip.bounds.contains(add.frame))
        #expect(!view.documentVisibleRect.intersects(first.frame))
        #expect(strip.intrinsicContentSize.height == MissionTabStrip.height)
    }

    @Test func tabUpdatesKeepManualScrollUntilSelectionChanges() throws {
        _ = NSApplication.shared
        let strip = MissionTabStrip()
        strip.frame.size = NSSize(width: 420, height: 63)
        let tabs = (0..<10).map { tab($0, title: "Folder \($0)", selected: $0 == 0) }
        strip.apply(tabs)
        strip.layoutSubtreeIfNeeded()

        let view = try #require(strip.subviews.compactMap { $0 as? NSScrollView }.first)
        let forward = try #require(button(in: strip, tip: "Scroll Tabs Right"))
        forward.performClick(nil)
        forward.performClick(nil)
        let manualOffset = view.documentVisibleRect.minX
        #expect(manualOffset > 0)

        let pin = tab(3, title: "Folder 3", pinned: true)
        let grouped = [pin] + tabs.filter { $0.id != pin.id }
        strip.apply(grouped)
        strip.layoutSubtreeIfNeeded()
        #expect(view.documentVisibleRect.minX == manualOffset)

        strip.apply(grouped.map { tab($0.id, title: $0.title, selected: $0.id == 9, pinned: $0.isPinned) })
        strip.layoutSubtreeIfNeeded()
        let last = try #require(button(in: strip, tip: "Folder 9")?.superview)
        #expect(view.documentVisibleRect.contains(last.frame))
    }

    @Test func addButtonStaysFixedWhenTheRowFits() throws {
        _ = NSApplication.shared
        let strip = MissionTabStrip()
        strip.frame.size = NSSize(width: 840, height: 118)
        strip.apply([tab(10, title: "Winter", selected: true)])
        strip.layoutSubtreeIfNeeded()

        let add = try #require(button(in: strip, tip: "New Tab"))
        let first = try #require(button(in: strip, tip: "Winter")?.superview)
        let fixed = add.frame
        #expect(fixed.minX >= strip.convert(first.bounds, from: first).maxX)

        strip.apply([tab(10, title: "Winter", selected: true), tab(20, title: "Studio")])
        strip.layoutSubtreeIfNeeded()
        let last = try #require(button(in: strip, tip: "Studio")?.superview)
        #expect(add === button(in: strip, tip: "New Tab"))
        #expect(add.frame == fixed)
        #expect(fixed.minX >= strip.convert(last.bounds, from: last).maxX)
    }

    @Test func pinnedNameAndPreviewScaleTogether() throws {
        _ = NSApplication.shared
        let strip = MissionTabStrip()
        strip.apply([tab(1, title: "Winter", selected: true, pinned: true), tab(2, title: "Studio")])
        let chip = try #require(button(in: strip, tip: "Winter")?.superview)
        let label = try #require(chip.subviews.compactMap { $0 as? NSTextField }.first)
        let artwork = try #require(chip.subviews.first)
        var lastHeight: CGFloat = 0
        for height: CGFloat in [82, 118, 186] {
            strip.frame.size = NSSize(width: 940, height: height)
            strip.layoutSubtreeIfNeeded()
            #expect(!label.isHidden && label.frame.width > 60)
            #expect(artwork.frame.height > lastHeight)
            #expect(artwork.frame == chip.bounds)
            #expect(artwork.frame.contains(label.frame))
            lastHeight = artwork.frame.height
        }
    }

    @Test func bottomEdgeResizesFromTheOriginalPointerAndSupportsAccessibleSteps() throws {
        _ = NSApplication.shared
        let key = "mission-tab-preview-height"
        let defaults = UserDefaults.standard
        let expandedKey = "mission-tab-last-expanded-height"
        let saved = defaults.object(forKey: key)
        let savedExpanded = defaults.object(forKey: expandedKey)
        defer {
            defaults.set(saved, forKey: key)
            defaults.set(savedExpanded, forKey: expandedKey)
        }
        defaults.set(118, forKey: key)

        let strip = MissionTabStrip()
        strip.frame.size = NSSize(width: 840, height: 118)
        strip.layoutSubtreeIfNeeded()
        let edge = try #require(strip.hitTest(NSPoint(x: 420, y: 3)))
        #expect(strip.hitTest(NSPoint(x: 200, y: 3)) === edge)
        #expect(strip.hitTest(NSPoint(x: 800, y: 3)) !== edge)
        #expect(strip.hitTest(NSPoint(x: 420, y: 9)) !== edge)
        #expect(edge.accessibilityLabel() == "Tab Preview Size")
        var changes: [CGFloat] = []
        strip.onHeight = { changes.append($0) }

        func mouse(_ type: NSEvent.EventType, _ y: CGFloat, clicks: Int = 1) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: 420, y: y), modifierFlags: [],
                                            timestamp: 0, windowNumber: 0, context: nil,
                                            eventNumber: 0, clickCount: clicks, pressure: 1))
        }

        edge.mouseDown(with: try mouse(.leftMouseDown, 60))
        edge.mouseDragged(with: try mouse(.leftMouseDragged, 48))
        edge.mouseDragged(with: try mouse(.leftMouseDragged, -60))
        edge.mouseDragged(with: try mouse(.leftMouseDragged, 56))
        #expect(defaults.integer(forKey: key) == 118)
        #expect(strip.displayedHeight == 122)
        edge.mouseUp(with: try mouse(.leftMouseUp, 56))
        #expect(changes == [130, 186, 122])
        #expect(edge.accessibilityValue() as? Int == 122)
        #expect(edge.accessibilityPerformDecrement())
        #expect(edge.accessibilityPerformIncrement())
        #expect(changes == [130, 186, 122, 121, 122])
        #expect(MissionTabStrip().intrinsicContentSize.height == 122)
        edge.mouseDown(with: try mouse(.leftMouseDown, 60, clicks: 2))
        #expect(strip.displayedHeight == MissionTabStrip.compactHeight)
        #expect(defaults.integer(forKey: expandedKey) == 122)
        edge.mouseDown(with: try mouse(.leftMouseDown, 60, clicks: 2))
        #expect(strip.displayedHeight == 122)
    }

    @Test func verticalResizeKeepsWidthsAndManualScroll() throws {
        _ = NSApplication.shared
        let strip = MissionTabStrip()
        strip.frame.size = NSSize(width: 840, height: 118)
        strip.apply((0..<10).map { tab($0, title: "Folder \($0)", selected: $0 == 0) })
        strip.layoutSubtreeIfNeeded()
        let scroll = try #require(strip.subviews.compactMap { $0 as? NSScrollView }.first)
        let card = try #require(button(in: strip, tip: "Folder 0")?.superview)
        try #require(button(in: strip, tip: "Scroll Tabs Right")).performClick(nil)
        let offset = scroll.documentVisibleRect.minX
        let width = card.frame.width
        #expect(offset > 0)
        for height: CGFloat in [82, 140, 186, 118, MissionTabStrip.compactHeight] {
            strip.frame.size.height = height
            strip.layoutSubtreeIfNeeded()
            #expect(card.frame.width == width)
            #expect(scroll.documentVisibleRect.minX == offset)
        }
    }

    private func tab(_ id: Int, title: String, selected: Bool = false, pinned: Bool = false) -> MissionTabStrip.Tab {
        .init(id: id, title: title, subtitle: "", symbol: "folder", picture: nil,
              isSelected: selected, isPinned: pinned)
    }

    private func button(in view: NSView, tip: String) -> NSButton? {
        buttons(in: view).first { $0.toolTip == tip }
    }

    private func buttons(in view: NSView) -> [NSButton] {
        (view as? NSButton).map { [$0] } ?? view.subviews.flatMap { buttons(in: $0) }
    }
}
