import AppKit
import HomeScreenKit
import Testing
@testable import Loupe

@MainActor private final class TitleTestWindow: NSWindow {
    var zooms = 0
    override func performZoom(_ sender: Any?) { zooms += 1 }
}

@MainActor struct MissionTitleTests {
    @Test func nativeZoomExpandsAndRestoresTheWindow() async throws {
        _ = NSApplication.shared
        let screen = try #require(NSScreen.main)
        let frame = screen.visibleFrame
        let rect = NSRect(x: frame.midX - 200, y: frame.midY - 150, width: 400, height: 300)
        let window = NSWindow(contentRect: rect, styleMask: [.titled, .resizable, .closable, .miniaturizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.animationBehavior = .none
        window.orderBack(nil)
        defer { window.close() }
        let original = window.frame
        #expect(MissionTitleAction.zoom(window))
        for _ in 0..<100 {
            if window.isZoomed { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(window.frame.width > original.width)
        #expect(window.frame.height > original.height)
        #expect(!window.styleMask.contains(.fullScreen))
        #expect(MissionTitleAction.zoom(window))
        for _ in 0..<100 {
            if window.frame == original { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(window.frame == original)
    }

    @Test func zoomRoutesOnlyFromUnoccupiedChrome() throws {
        _ = NSApplication.shared
        let window = TitleTestWindow(contentRect: NSRect(x: 50, y: 60, width: 1024, height: 600),
                                     styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let root = try #require(window.contentView)
        let header = MissionNavigationBar()
        header.frame = NSRect(x: 0, y: 530, width: 1024, height: 48)
        root.addSubview(header)
        let strip = MissionTabStrip()
        strip.frame = NSRect(x: 0, y: 454, width: 1024, height: 63)
        root.addSubview(strip)
        strip.apply([MissionTabStrip.Tab(id: 1, title: "Lake", subtitle: "", symbol: "folder", picture: nil,
                                         isSelected: true, isPinned: false)])
        root.layoutSubtreeIfNeeded()
        func route(_ view: NSView, _ x: CGFloat, _ y: CGFloat, clicks: Int = 2, flags: NSEvent.ModifierFlags = []) throws -> Bool {
            let point = view.convert(NSPoint(x: x, y: y), to: nil)
            let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point,
                                                         modifierFlags: flags, timestamp: 1, windowNumber: window.windowNumber,
                                                         context: nil, eventNumber: 1, clickCount: clicks, pressure: 1))
            return MissionTitleAction.handle(event, in: window)
        }
        #expect(try route(header, 550, 24))
        #expect(try route(strip, 650, 30))
        #expect(try !route(header, 550, 24, clicks: 1))
        #expect(try !route(header, 550, 24, flags: .control))
        #expect(try !route(strip, 110, 30))
        #expect(try !route(strip, 512, 2))
        #expect(try route(strip, 650, 2))
        #expect(try !route(root, 650, 100))
        for button in header.subviews.compactMap({ $0 as? NSButton }) where !button.isHidden {
            #expect(try !route(button, button.bounds.midX, button.bounds.midY))
        }
        #expect(window.zooms == 3)
    }
}
