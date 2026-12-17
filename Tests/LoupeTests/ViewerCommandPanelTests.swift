import AppKit
import Testing
import WebKit
@testable import Loupe

@MainActor private final class CommandTestWindow: NSWindow {
    var acceptsInput = false
    override var isKeyWindow: Bool { acceptsInput }
}

@MainActor @Suite(.serialized) struct ViewerCommandPanelTests {
    private func validState(_ position: String) -> [String: Any] {
        ["position": position, "zoom": "100%", "back": "Files", "profile": "Default",
         "group": "All", "meta": "", "details": "", "active": ["manual"], "smart": false,
         "strength": 0.8, "amount": 0.5, "progress": 0.0]
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(condition())
    }

    @Test func processLossRetiresPendingWorkAndRetriesOnlyOnce() async throws {
        _ = NSApplication.shared
        let panel = ViewerCommandPanel(frame: .zero)
        try await waitUntil { panel.ready }
        var changes: [Bool] = []
        panel.changed = { [weak panel] in
            guard let panel else { return }
            changes.append(panel.ready)
            panel.present(panel.ready, visible: panel.ready)
        }
        panel.present(true, visible: true)
        // No active array makes render throw. Its late failure must not retire the replacement.
        panel.publish(["position": "old"])
        panel.publish(validState("queued"))
        panel.webViewWebContentProcessDidTerminate(panel.web)
        #expect(!panel.ready && !panel.active && !panel.shown)
        try await waitUntil { panel.ready }
        let position = try await panel.web.evaluateJavaScript("$('position').textContent") as? String
        #expect(position == "")
        #expect(changes == [false, true])

        panel.webViewWebContentProcessDidTerminate(panel.web)
        panel.webViewWebContentProcessDidTerminate(panel.web)
        #expect(!panel.ready && !panel.active && !panel.shown)
        #expect(changes == [false, true, false])
    }

    @Test func parkedRenderCannotDisableAReactivatedPanel() async throws {
        _ = NSApplication.shared
        let panel = ViewerCommandPanel(frame: .zero)
        try await waitUntil { panel.ready }
        panel.present(true, visible: true)
        panel.publish(["position": "obsolete"])
        panel.present(false, visible: false)
        panel.present(true, visible: true)
        panel.publish(validState("current"))
        let deadline = ContinuousClock.now + .seconds(8)
        var position = ""
        while panel.ready, position != "current", ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
            position = try await panel.web.evaluateJavaScript("$('position').textContent") as? String ?? ""
        }
        #expect(panel.ready && position == "current")
        panel.publish(["position": "invalid"])
        try await waitUntil { !panel.ready }
        #expect(!panel.active && !panel.shown)
    }

    @Test func styleChangeUpdatesTheLiveRowAndPinnedInset() async throws {
        _ = NSApplication.shared
        let original = MissionToolbarStyle.current
        defer { MissionToolbarStyle.current = original }
        MissionToolbarStyle.current = .compact

        let panel = ViewerCommandPanel(frame: .zero)
        try await waitUntil { panel.ready }
        panel.resizeTabs(63)
        panel.present(true, visible: true)
        panel.publish(validState("2 / 20"))
        var reportedHeights: [CGFloat] = []
        panel.heightChanged = { [weak panel] in
            if let panel { reportedHeights.append(panel.headerHeight) }
        }

        MissionToolbarStyle.current = .labeled
        try await waitUntil { panel.headerHeight == 131 }
        #expect(reportedHeights == [131])

        let deadline = ContinuousClock.now + .seconds(8)
        var style: String?
        repeat {
            style = try await panel.web.evaluateJavaScript("nav.dataset.style") as? String
            if style != "B" { try await Task.sleep(for: .milliseconds(20)) }
        } while style != "B" && ContinuousClock.now < deadline
        #expect(style == "B")

        let result = try await panel.web.evaluateJavaScript("""
            [nav.offsetHeight, $('position').textContent, getComputedStyle($('fit'), '::after').content]
            """) as? [Any]
        #expect(result?[0] as? Int == 68)
        #expect(result?[1] as? String == "2 / 20")
        #expect(result?[2] as? String == "\"Fit\"")
    }

    @Test func moreFitsItsContentsAndLeavesControlsAlone() async throws {
        _ = NSApplication.shared
        let old = MissionToolbarStyle.current
        MissionToolbarStyle.current = .labeled
        defer { MissionToolbarStyle.current = old }
        let panel = ViewerCommandPanel(frame: .zero)
        let window = CommandTestWindow(contentRect: NSRect(x: 0, y: 0, width: 1600, height: 540),
                                       styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let root = try #require(window.contentView)
        root.addSubview(panel)
        NSLayoutConstraint.activate([panel.topAnchor.constraint(equalTo: root.topAnchor),
                                     panel.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                                     panel.trailingAnchor.constraint(equalTo: root.trailingAnchor)])
        window.acceptsInput = true
        window.orderFrontRegardless()
        panel.present(true, visible: true)
        panel.publish(validState("3 / 20"))
        try await waitUntil { panel.ready && panel.web.bounds.width > 0 }
        var commands: [String] = []
        var closes = 0
        panel.command = { id, _, _, _ in commands.append(id) }
        panel.onTrayClosed = { closes += 1 }
        _ = try await panel.web.evaluateJavaScript("document.getElementById('more').click()")
        try await waitUntil { panel.tracking && panel.web.bounds.height > 68 }
        #expect(panel.web.bounds.height < 220)
        _ = try await panel.web.evaluateJavaScript("""
        document.getElementById('next').dispatchEvent(new MouseEvent('dblclick',{bubbles:true}));
        document.querySelector('nav').dispatchEvent(new MouseEvent('dblclick',{bubbles:true}));
        """)
        try await waitUntil { !panel.tracking && !commands.isEmpty }
        #expect(commands == ["zoomWindow"])
        try await waitUntil { panel.web.bounds.height == 68 }
        panel.collapse()
        #expect(closes == 1)
    }

    @Test func openMoreTrayRefitsWhenOnlyTheWindowHeightChanges() async throws {
        _ = NSApplication.shared
        let panel = ViewerCommandPanel(frame: .zero)
        let window = CommandTestWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 540),
                                       styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let root = try #require(window.contentView)
        root.addSubview(panel)
        NSLayoutConstraint.activate([panel.topAnchor.constraint(equalTo: root.topAnchor),
                                     panel.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                                     panel.trailingAnchor.constraint(equalTo: root.trailingAnchor)])
        window.acceptsInput = true
        window.orderFrontRegardless()
        panel.present(true, visible: true)
        panel.resizeTabs(63)
        panel.publish(validState("3 / 20"))
        try await waitUntil { panel.ready && panel.web.bounds.width == 320 }
        _ = try await panel.web.evaluateJavaScript("""
            layout();
            if (tray.hidden) $('more').click();
            """)
        try await waitUntil { panel.tracking && panel.web.bounds.height > 150 }
        let tall = panel.web.bounds.height

        window.setContentSize(NSSize(width: 320, height: 240))
        try await waitUntil { panel.web.bounds.height < tall }
        #expect(panel.tracking)
        #expect(panel.web.bounds.height <= root.bounds.height - 63 - 40)

        window.setContentSize(NSSize(width: 320, height: 540))
        try await waitUntil { panel.web.bounds.height == tall }
        #expect(panel.tracking)
    }

    @Test func onlyShownCommandsInTheKeyWindowAreEligible() async throws {
        _ = NSApplication.shared
        let panel = ViewerCommandPanel(frame: .zero)
        let window = CommandTestWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 100),
                                       styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView?.addSubview(panel)
        window.orderFrontRegardless()
        panel.present(true, visible: true)
        #expect(!panel.acceptsCommands)
        try await waitUntil { panel.ready }
        #expect(!panel.acceptsCommands)
        window.acceptsInput = true
        #expect(panel.acceptsCommands)
        panel.present(true, visible: false)
        #expect(!panel.acceptsCommands)
        panel.present(false, visible: true)
        #expect(!panel.acceptsCommands && !panel.shown)
        panel.present(true, visible: true)
        panel.removeFromSuperview()
        #expect(!panel.acceptsCommands)
    }
}
