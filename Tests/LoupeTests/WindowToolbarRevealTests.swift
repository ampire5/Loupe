import AppKit
import Testing
@testable import Loupe

@MainActor private final class RevealTestWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}

@MainActor private final class FullScreenRevealFixture {
    let window: NSWindow
    let panel: ViewerCommandPanel
    var dragging = false
    var x: CGFloat = 400
    var depth: CGFloat
    private(set) lazy var reveal = WindowToolbarRevealController(hideDelay: 0.05,
        buttonsUp: { [weak self] in self?.dragging == false }, pointerLocation: { [weak self] window in
        NSPoint(x: self?.x ?? 400, y: window.contentView!.bounds.maxY - (self?.depth ?? 100))
    })

    init(depth: CGFloat) {
        _ = NSApplication.shared
        window = RevealTestWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true
        window.toolbar = NSToolbar(identifier: UUID().uuidString)
        panel = ViewerCommandPanel(frame: NSRect(x: 0, y: 0, width: 800, height: 48))
        panel.present(true, visible: false)
        self.depth = depth
        reveal.panel = panel
        reveal.setEnabled(true, for: window, fullScreen: true)
    }

    func move(to depth: CGFloat) {
        self.depth = depth
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
    }

    func close() {
        reveal.setEnabled(false, for: window)
        window.close()
    }
}

@MainActor @Suite(.serialized) struct WindowToolbarRevealTests {
    @Test func windowedIntentRestoresThePreferenceAfterFullScreen() {
        let hidden = ViewerToolbarVisibility(.windowed(enabled: false), pinOverride: nil)
        #expect(!hidden.wanted && !hidden.pinned && !hidden.revealsInWindow)
        let shown = ViewerToolbarVisibility(.windowed(enabled: true), pinOverride: nil)
        #expect(shown.wanted && shown.pinned && !shown.revealsInWindow)
        let unpinned = ViewerToolbarVisibility(.windowed(enabled: true), pinOverride: false)
        #expect(unpinned.wanted && !unpinned.pinned && unpinned.revealsInWindow)
        #expect(unpinned.showsStatus(requested: true, toolbarVisible: false, toolbarArriving: false, allowsTogether: false))
        #expect(!unpinned.showsStatus(requested: true, toolbarVisible: true, toolbarArriving: false, allowsTogether: false))
    }

    @Test func fullScreenPolicyChangesWithTheSelectedSurfaceAndThePin() {
        func visibility(_ pin: Bool? = nil, tabsShown: Bool = false, enabled: Bool = true) -> ViewerToolbarVisibility {
            ViewerToolbarVisibility(.fullScreen(enabled: enabled, tabsPinToolbar: tabsShown), pinOverride: pin)
        }
        func decision(_ surface: ViewerToolbarVisibility.Surface, selected: Bool = true,
                      _ policy: @autoclosure () -> ViewerToolbarVisibility) -> ViewerToolbarVisibility.FullScreenDecision {
            ViewerToolbarVisibility.fullScreenDecision(for: surface, selected: selected, visibility: policy())
        }
        #expect(decision(.viewer, visibility()) == .apply(visible: true, autoHide: true))
        #expect(decision(.viewer, visibility(tabsShown: true)) == .apply(visible: true, autoHide: false))
        #expect(decision(.viewer, visibility(false, tabsShown: true)) == .apply(visible: true, autoHide: true))
        #expect(decision(.viewer, visibility(enabled: false)) == .apply(visible: false, autoHide: true))
        #expect(decision(.viewer, visibility(tabsShown: true, enabled: false)) == .apply(visible: false, autoHide: true))
        #expect(decision(.fileView, visibility()) == .apply(visible: true, autoHide: false))
        #expect(decision(.comparison, visibility()) == .apply(visible: false, autoHide: true))
        #expect(decision(.viewer, selected: false, visibility(true)) == .leaveUnchanged)
        #expect(decision(.fileView, selected: false, visibility()) == .leaveUnchanged)
        let autoHidden = visibility()
        #expect(autoHidden.showsStatus(requested: true, toolbarVisible: true, toolbarArriving: false, allowsTogether: false))
        #expect(!autoHidden.showsStatus(requested: true, toolbarVisible: true, toolbarArriving: true, allowsTogether: false))
    }

    @Test func windowedToolbarRevealsHidesAndStopsWhenDisabled() async {
        _ = NSApplication.shared
        let window = RevealTestWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true
        let toolbar = NSToolbar(identifier: UUID().uuidString)
        window.toolbar = toolbar
        var point = NSPoint(x: 200, y: 200)
        let reveal = WindowToolbarRevealController(hideDelay: 0, buttonsUp: { true }, pointerLocation: { _ in point })
        defer { reveal.setEnabled(false, for: window); window.close() }
        reveal.setEnabled(true, for: window)
        for _ in 0..<100 {
            if !toolbar.isVisible { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(!toolbar.isVisible)
        point.y = window.contentView!.bounds.maxY - 1
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        #expect(toolbar.isVisible)
        point.y = 200
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        reveal.setEnabled(false, for: window)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(toolbar.isVisible) // A cancelled hide cannot hide a subsequently pinned toolbar.
    }

    @Test func fullScreenRevealWaitsInTheBandAndHidesAfterLeavingThePanel() async {
        let fixture = FullScreenRevealFixture(depth: 100)
        defer { fixture.close() }
        fixture.move(to: 60)
        #expect(!fixture.panel.shown)
        await expectStable(for: .milliseconds(40)) { !fixture.panel.shown }
        await expectEventually { fixture.panel.shown && !fixture.panel.isHidden }

        fixture.move(to: 70)
        await expectStable { fixture.panel.shown }
        // Above the reveal band, but still inside the visible 48-point row.
        fixture.move(to: 20)
        await expectStable { fixture.panel.shown }
        fixture.move(to: 100)
        await expectEventually { !fixture.panel.shown && fixture.panel.isHidden }
    }

    @Test func fullScreenMenuEdgeBlocksRevealUntilPointerRetreats() async {
        let fixture = FullScreenRevealFixture(depth: 60)
        defer { fixture.close() }
        fixture.move(to: 3)
        #expect(fixture.panel.isHidden)
        fixture.move(to: 60)
        await expectStable { !fixture.panel.shown }
        fixture.move(to: 96)
        fixture.move(to: 60)
        await expectStable { !fixture.panel.shown }
        fixture.move(to: 97)
        fixture.move(to: 60)
        await expectEventually { fixture.panel.shown }
    }

    @Test func fullScreenRechecksBoundsAndAcceptsBothSides() async {
        let fixture = FullScreenRevealFixture(depth: 60)
        defer { fixture.close() }
        fixture.x = 801
        await expectStable { !fixture.panel.shown }
        fixture.x = 30
        fixture.move(to: 23)
        await expectStable { !fixture.panel.shown }
        fixture.move(to: 24)
        await expectEventually { fixture.panel.shown }
        fixture.move(to: 84)
        await expectEventually { !fixture.panel.shown }
        // A normal hide did not visit the system edge. No retreat to 97 is needed.
        fixture.x = 770
        fixture.move(to: 76)
        await expectEventually { fixture.panel.shown }
        fixture.move(to: 3)
        #expect(!fixture.panel.shown)
    }

    @Test func fullScreenCanReopenAfterTabFocusChange() async {
        let fixture = FullScreenRevealFixture(depth: 60)
        defer { fixture.close() }
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: fixture.window)
        await expectStable { !fixture.panel.shown }
        fixture.move(to: 55)
        await expectEventually { fixture.panel.shown }
    }

    @Test func fullScreenMenuCancelsDwellUntilRetreat() async {
        let fixture = FullScreenRevealFixture(depth: 60)
        defer { fixture.close() }
        let menu = NSMenu()
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: menu)
        #expect(fixture.panel.isHidden)
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: menu)
        await expectStable { !fixture.panel.shown }
        fixture.move(to: 97)
        fixture.move(to: 44)
        await expectEventually { fixture.panel.shown }
    }

    @Test func dragDuringDwellDoesNotOpenPanel() async {
        let fixture = FullScreenRevealFixture(depth: 60)
        defer { fixture.close() }
        fixture.dragging = true
        await expectStable { !fixture.panel.shown }
        fixture.dragging = false
        fixture.move(to: 60)
        await expectStable { !fixture.panel.shown }
        fixture.move(to: 100)
        fixture.move(to: 60)
        await expectEventually { fixture.panel.shown }
    }

    @Test func disablingFullScreenRevealCancelsItsPendingDwell() async {
        let fixture = FullScreenRevealFixture(depth: 60)
        defer { fixture.close() }
        fixture.reveal.setEnabled(false, for: fixture.window)
        await expectStable { !fixture.panel.shown && fixture.panel.isHidden }
    }

    @Test func stationaryPointerAfterPopoverCloseResumesHiding() async {
        let fixture = FullScreenRevealFixture(depth: 60)
        defer { fixture.close() }
        await expectEventually { fixture.panel.shown }
        var editing = true
        fixture.reveal.trackingNumbers = { editing }
        fixture.move(to: 250)
        await expectStable { fixture.panel.shown }
        editing = false
        fixture.reveal.interactionEnded()
        await expectEventually { !fixture.panel.shown }
    }

    @Test func pendingHideChecksThePointerAgainWithoutAnotherMove() async {
        let fixture = FullScreenRevealFixture(depth: 60)
        defer { fixture.close() }
        await expectEventually { fixture.panel.shown }
        fixture.move(to: 160)
        fixture.depth = 42
        await expectStable { fixture.panel.shown }
        fixture.move(to: 160)
        await expectEventually { !fixture.panel.shown }
    }

    @Test func fullScreenMenuTrackingProtectsTheShownPanel() async {
        let fixture = FullScreenRevealFixture(depth: 60)
        defer { fixture.close() }
        await expectEventually { fixture.panel.shown }

        let menu = NSMenu()
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: menu)
        fixture.move(to: 100)
        await expectStable { fixture.panel.shown }
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: menu)
        await expectEventually { !fixture.panel.shown && fixture.panel.isHidden }
    }

    private func expectEventually(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(1)
        while !condition(), clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition(), sourceLocation: sourceLocation)
    }

    private func expectStable(for duration: Duration = .milliseconds(150), _ condition: () -> Bool,
                              sourceLocation: SourceLocation = #_sourceLocation) async {
        let clock = ContinuousClock()
        let deadline = clock.now + duration
        while condition(), clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition(), sourceLocation: sourceLocation)
    }
}
