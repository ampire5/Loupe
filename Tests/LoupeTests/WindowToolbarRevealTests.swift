import AppKit
import Testing
@testable import Loupe

@MainActor private final class RevealTestWindow: NSWindow {
    override var isKeyWindow: Bool { true }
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

    @Test func repeatedFullscreenLayoutsPreserveNativeAutohideAndAccessoryGeometry() {
        _ = NSApplication.shared
        let window = RevealTestWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = WindowToolbarController()
        window.toolbar = host.toolbar
        host.prepareForFullScreen()

        // Exercise the policy before AppKit creates its real full-screen host.
        // Native visibility changing during a layout must be left to AppKit.
        func reconcile(_ visible: Bool = true, autoHide: Bool = true) {
            host.reconcileFullScreenToolbar(visible: visible, autoHide: autoHide, hostReady: false, in: window)
        }
        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 40))
        accessory.layoutAttribute = .bottom
        window.addTitlebarAccessoryViewController(accessory)
        reconcile()
        #expect(host.toolbar.isVisible)
        accessory.fullScreenMinHeight = 40
        host.toolbar.isVisible = false
        for _ in 0..<5 { reconcile() }
        #expect(!host.toolbar.isVisible)
        #expect(accessory.fullScreenMinHeight == 0)

        reconcile(autoHide: false)
        #expect(host.toolbar.isVisible)
        reconcile(false, autoHide: true)
        #expect(!host.toolbar.isVisible)
        reconcile()
        #expect(host.toolbar.isVisible)

        host.toolbar.isVisible = false
        host.prepareForFullScreen()
        reconcile()
        #expect(host.toolbar.isVisible)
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

}
