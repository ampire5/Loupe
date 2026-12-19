import AppKit

/// Event-driven native windowed toolbar reveal. AppKit handles fullscreen.
@MainActor final class WindowToolbarRevealController {
    private let hideDelay: TimeInterval
    private let pointerLocation: @MainActor (NSWindow) -> NSPoint
    private let buttonsUp: @MainActor () -> Bool
    init(hideDelay: TimeInterval,
         buttonsUp: @escaping @MainActor () -> Bool = { NSEvent.pressedMouseButtons == 0 },
         pointerLocation: @escaping @MainActor (NSWindow) -> NSPoint = { $0.mouseLocationOutsideOfEventStream }) {
        self.buttonsUp = buttonsUp
        self.hideDelay = hideDelay
        self.pointerLocation = pointerLocation
    }

    var trackingNumbers: (() -> Bool)?
    var onVisibilityChange: (() -> Void)?
    var isReorderingOverviewTabs: () -> Bool = { false }
    private weak var window: NSWindow?
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var hideWork: DispatchWorkItem?
    private var menusOpen = 0

    deinit { MainActor.assumeIsolated { stop() } }

    func setEnabled(_ enabled: Bool, for window: NSWindow) {
        if !enabled { stop(); return }
        guard self.window !== window || monitor == nil else { return }
        stop()
        self.window = window
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .mouseEntered, .mouseExited,
            .leftMouseUp, .rightMouseUp, .otherMouseUp]
        monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated {
                if event.window === self?.window { self?.evaluate() }
            }
            return event
        }
        observe(NSMenu.didBeginTrackingNotification, object: nil) { owner in
            owner.menusOpen += 1; owner.cancelHide()
        }
        observe(NSMenu.didEndTrackingNotification, object: nil) { owner in
            owner.menusOpen = max(0, owner.menusOpen - 1); owner.evaluate()
        }
        observe(NSWindow.didResignKeyNotification, object: window) {
            if !$0.isReorderingOverviewTabs() { $0.setVisible(false) }
        }
        observe(NSWindow.didBecomeKeyNotification, object: window) {
            if !$0.isReorderingOverviewTabs() { $0.evaluate() }
        }
        observe(NSWindow.didEndLiveResizeNotification, object: window) { $0.interactionEnded() }
        observe(NSWindow.willCloseNotification, object: window) { $0.stop() }
        evaluate()
    }

    private func observe(_ name: Notification.Name, object: AnyObject?, action: @escaping @MainActor (WindowToolbarRevealController) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { action(self) } }
        })
    }

    private func stop() {
        cancelHide()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        window = nil
        menusOpen = 0
    }

    private func cancelHide() { hideWork?.cancel(); hideWork = nil }

    /// Closing a popover need not produce a mouse move.
    /// Wait for layout before testing the toolbar hit area.
    func interactionEnded() {
        guard let window else { return }
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.window === window else { return }
            window.contentView?.layoutSubtreeIfNeeded()
            self.evaluate()
        }
    }

    private func evaluate(hideElapsed: Bool = false) {
        guard let window, let container = window.contentView, let toolbar = window.toolbar,
              menusOpen == 0 else { return }
        let point = container.convert(pointerLocation(window), from: nil)
        let shown = toolbar.isVisible
        let inside = window.isKeyWindow && container.bounds.contains(point)
        if trackingNumbers?() == true {
            cancelHide()
            return
        }
        let layoutTop = container.convert(NSPoint(x: 0, y: window.contentLayoutRect.maxY), from: nil).y
        if inside && layoutTop - point.y <= 8 {
            cancelHide()
            setVisible(true)
            return
        }
        guard self.buttonsUp(), hideWork == nil, shown else { return }
        if hideElapsed {
            setVisible(false)
            return
        }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.hideWork = nil
                // AppKit can swallow the return move while clicking through a
                // popover. Apply the same geometry check as on a new event.
                self.evaluate(hideElapsed: true)
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + hideDelay, execute: work)
    }

    private func setVisible(_ visible: Bool) {
        guard let toolbar = window?.toolbar, toolbar.isVisible != visible else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            toolbar.isVisible = visible
        }
        onVisibilityChange?()
    }
}
