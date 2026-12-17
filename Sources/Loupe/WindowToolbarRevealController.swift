import AppKit

enum FullScreenRevealGeometry {
    static let band: ClosedRange<CGFloat> = 24...76
    static let retreatDepth: CGFloat = 96
    static let systemEdge: CGFloat = 4
    static let dwell = DispatchTimeInterval.milliseconds(90)

}

/// Event-driven native windowed toolbar and WebKit panel reveal.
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

    weak var panel: ViewerCommandPanel?
    var trackingNumbers: (() -> Bool)?
    var onVisibilityChange: (() -> Void)?
    var isReorderingOverviewTabs: () -> Bool = { false }
    private weak var window: NSWindow?
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var hideWork: DispatchWorkItem?
    private var menusOpen = 0
    private var revealWork: DispatchWorkItem?
    private var fullScreen = false
    private var armed = true

    deinit { MainActor.assumeIsolated { stop() } }

    func setEnabled(_ enabled: Bool, for window: NSWindow, fullScreen: Bool = false) {
        if !enabled { stop(); return }
        guard self.window !== window || self.fullScreen != fullScreen || monitor == nil else { return }
        stop()
        self.fullScreen = fullScreen
        self.window = window
        var mask: NSEvent.EventTypeMask = [.mouseMoved, .mouseEntered, .mouseExited,
            .leftMouseUp, .rightMouseUp, .otherMouseUp]
        if fullScreen { mask.formUnion([.leftMouseDown, .rightMouseDown, .otherMouseDown]) }
        monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated {
                if event.window === self?.window { self?.evaluate() }
            }
            return event
        }
        observe(NSMenu.didBeginTrackingNotification, object: nil) { owner in
            owner.armed = false
            owner.menusOpen += 1; owner.cancelHide(); owner.cancelReveal()
        }
        observe(NSMenu.didEndTrackingNotification, object: nil) { owner in
            owner.menusOpen = max(0, owner.menusOpen - 1); owner.evaluate()
        }
        observe(NSWindow.didResignKeyNotification, object: window) {
            $0.cancelReveal()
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
        cancelReveal()
        armed = true
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        window = nil
        menusOpen = 0
    }

    private func cancelHide() { hideWork?.cancel(); hideWork = nil }

    private func cancelReveal() {
        revealWork?.cancel()
        revealWork = nil
    }

    /// Closing a popover or the More tray need not produce a mouse move.
    /// Wait for the smaller panel to finish layout before testing its hit area.
    func interactionEnded() {
        guard let window else { return }
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.window === window else { return }
            window.contentView?.layoutSubtreeIfNeeded()
            self.evaluate()
        }
    }

    private func evaluate(dwellElapsed: Bool = false, hideElapsed: Bool = false) {
        guard let window, let container = window.contentView, let toolbar = window.toolbar,
              menusOpen == 0 else { return }
        let point = container.convert(pointerLocation(window), from: nil)
        let shown = panel?.shown ?? toolbar.isVisible
        let inside = window.isKeyWindow && container.bounds.contains(point)
        if panel?.tracking == true || trackingNumbers?() == true {
            cancelHide()
            cancelReveal()
            return
        }
        if fullScreen, let panel {
            typealias Zone = FullScreenRevealGeometry
            let depth = container.bounds.maxY - point.y
            guard buttonsUp() else {
                armed = false
                cancelReveal()
                cancelHide()
                return
            }
            if window.isKeyWindow && depth < Zone.systemEdge {
                armed = false
                cancelReveal()
                cancelHide()
                setVisible(false)
                return
            }
            if inside && depth > Zone.retreatDepth { armed = true }
            if !shown {
                guard inside, armed, Zone.band.contains(depth) else {
                    cancelReveal()
                    return
                }
                // Recheck the pointer when the timer fires. Travel within the
                // band must not postpone reveal or disarm the next approach.
                if dwellElapsed {
                    setVisible(true)
                    return
                }
                guard revealWork == nil else { return }
                let work = DispatchWorkItem { [weak self] in
                    self?.revealWork = nil
                    self?.evaluate(dwellElapsed: true)
                }
                revealWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + Zone.dwell, execute: work)
                return
            }
            cancelReveal()
            // With no tab row the controls end above the trigger. Keep the
            // short path from the trigger to the controls interactive.
            let inApproach = depth <= Zone.band.upperBound
            if inside && (depth <= panel.bounds.height + 8 || inApproach) {
                cancelHide()
                return
            }
        } else {
            let layoutTop = container.convert(NSPoint(x: 0, y: window.contentLayoutRect.maxY), from: nil).y
            if inside && layoutTop - point.y <= (shown ? panel?.bounds.height ?? 0 : 0) + 8 {
                cancelHide()
                setVisible(true)
                return
            }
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
        if let panel {
            guard panel.shown != visible, !panel.tracking, trackingNumbers?() != true else { return }
            panel.present(true, visible: visible, animated: true)
            onVisibilityChange?()
            return
        }
        guard let toolbar = window?.toolbar, toolbar.isVisible != visible else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            toolbar.isVisible = visible
        }
        onVisibilityChange?()
    }
}
