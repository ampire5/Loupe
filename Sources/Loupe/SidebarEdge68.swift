import AppKit
import QuartzCore

@MainActor final class SidebarEdge68: NSView {
    private let panel: NSView
    private let grip = NSView()
    private var area: NSTrackingArea?
    private var monitor: Any?
    private var hideTask: Task<Void, Never>?
    private var enabled = false
    private var pinned = true
    private var shown = false
    private var armed = true
    private var waitForEntry = false
    private var dragging = false
    private var width: CGFloat = 264
    private var dragOrigin: CGFloat = 0
    private var dragWidth: CGFloat = 0
    private var cursorPushed = false
    private var transition = 0

    var onResize: ((CGFloat, Bool) -> Void)?
    var keepOpen: (() -> Bool)?
    override var isFlipped: Bool { true }

    init(panel: NSView) {
        self.panel = panel
        super.init(frame: .zero)
        wantsLayer = true
        panel.wantsLayer = true
        panel.autoresizingMask = []
        panel.translatesAutoresizingMaskIntoConstraints = true
        addSubview(panel)
        addSubview(grip)
    }
    required init?(coder: NSCoder) { nil }

    func update(in host: NSView, pinned: Bool, width: CGFloat, enabled: Bool) {
        let modeChanged = self.pinned != pinned || self.enabled != enabled
        self.enabled = enabled
        self.pinned = pinned
        if !dragging { self.width = width }
        let next = CGRect(x: 0, y: 0, width: max(0, self.width + (pinned ? 0 : 10)), height: host.bounds.height)
        if frame != next { frame = next }
        if modeChanged {
            stop()
            shown = enabled && pinned
            armed = true
            panel.isHidden = !shown
            grip.isHidden = !shown
            panel.layer?.opacity = shown ? 1 : 0
            panel.layer?.transform = shown ? CATransform3DIdentity : CATransform3DMakeTranslation(-self.width, 0, 0)
        }
        isHidden = !enabled
        if modeChanged { window?.invalidateCursorRects(for: self) }
        let rect = pinned ? bounds : bounds.insetBy(dx: 5, dy: 5)
        if panel.frame != rect { panel.frame = rect }
        let gripRect = CGRect(x: rect.maxX - 3, y: rect.minY, width: 3, height: rect.height)
        if grip.frame != gripRect {
            grip.frame = gripRect
            window?.invalidateCursorRects(for: self)
        }
        layer?.shadowOpacity = pinned ? 0 : 0.24
        layer?.shadowRadius = 8
        panel.layer?.cornerRadius = pinned ? 0 : 9
        panel.layer?.masksToBounds = !pinned
        if enabled && !pinned { installMonitor() }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard enabled, frame.contains(point) else { return nil }
        if !shown { return point.x - frame.minX <= 3 ? self : nil }
        let local = convert(point, from: superview)
        if grip.frame.contains(local) { return self }
        return super.hitTest(point)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(next)
        area = next
    }

    override func mouseEntered(with event: NSEvent) { pointerChanged() }
    override func mouseMoved(with event: NSEvent) { pointerChanged() }
    override func mouseExited(with event: NSEvent) { pointerChanged() }
    override func mouseDown(with event: NSEvent) {
        guard enabled else { return }
        if !shown { reveal(); return }
        guard grip.frame.contains(convert(event.locationInWindow, from: nil)) else { return }
        cancelHide()
        dragging = true
        dragOrigin = event.locationInWindow.x
        dragWidth = width
        NSCursor.resizeLeftRight.push()
        cursorPushed = true
    }
    override func mouseDragged(with event: NSEvent) {
        guard dragging else { return }
        width = min(440, max(188, dragWidth + event.locationInWindow.x - dragOrigin))
        onResize?(width, false)
    }
    override func mouseUp(with event: NSEvent) {
        guard dragging else { return }
        dragging = false
        clearCursor()
        onResize?(width, true)
        pointerChanged()
    }

    override func resetCursorRects() {
        guard enabled, shown, !isHiddenOrHasHiddenAncestor else { return }
        let target = grip.frame.intersection(visibleRect)
        if !target.isEmpty { addCursorRect(target, cursor: .resizeLeftRight) }
    }
    private func clearCursor() {
        if cursorPushed { NSCursor.pop(); cursorPushed = false }
    }

    func reveal() {
        guard enabled, !pinned, !shown else { return }
        waitForEntry = true
        setShown(true)
        pointerChanged()
    }

    private func installMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseUp, .rightMouseUp]) { [weak self] event in
            self?.pointerChanged()
            return event
        }
    }

    private func cancelHide() {
        hideTask?.cancel()
        hideTask = nil
    }

    private func pointerChanged() {
        guard enabled, !pinned, let window, window.isVisible, window.isKeyWindow else { return }
        let p = convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        let atEdge = p.x >= 0 && p.x <= 3 && p.y >= 0 && p.y <= bounds.height
        let inside = p.x >= -200 && p.x <= bounds.width && p.y >= 0 && p.y <= bounds.height
        if !atEdge { armed = true }
        if !shown, armed, atEdge {
            setShown(true)
            return
        }
        if inside { waitForEntry = false }
        if !shown || inside || waitForEntry || dragging || keepOpen?() == true || NSEvent.pressedMouseButtons != 0 {
            cancelHide()
            return
        }
        guard hideTask == nil else { return }
        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self else { return }
            self.hideTask = nil
            guard !self.dragging, self.keepOpen?() != true, NSEvent.pressedMouseButtons == 0 else { return }
            self.setShown(false)
        }
    }

    private func setShown(_ visible: Bool) {
        guard shown != visible, let layer = panel.layer else { return }
        transition += 1
        let token = transition
        shown = visible
        armed = false
        grip.isHidden = !visible
        let from = layer.presentation()?.transform ?? layer.transform
        let fromOpacity = layer.presentation()?.opacity ?? layer.opacity
        let destination = visible ? CATransform3DIdentity : CATransform3DMakeTranslation(-width, 0, 0)
        panel.isHidden = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = destination
        layer.opacity = visible ? 1 : 0
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.transition == token else { return }
                self.panel.isHidden = !self.shown
            }
        }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            layer.removeAnimation(forKey: "sidebarMovement")
            layer.removeAnimation(forKey: "sidebarFade")
            CATransaction.commit()
            window?.invalidateCursorRects(for: self)
            return
        }
        let move: CABasicAnimation
        if visible {
            let spring = CASpringAnimation(keyPath: "transform")
            spring.mass = 1
            spring.stiffness = 300
            spring.damping = 28.4
            spring.duration = 0.28
            move = spring
        } else {
            move = CABasicAnimation(keyPath: "transform")
            move.duration = 0.15
        }
        move.fromValue = NSValue(caTransform3D: from)
        move.toValue = NSValue(caTransform3D: destination)
        layer.add(move, forKey: "sidebarMovement")
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.duration = move.duration
        fade.fromValue = fromOpacity
        fade.toValue = layer.opacity
        layer.add(fade, forKey: "sidebarFade")
        CATransaction.commit()
        window?.invalidateCursorRects(for: self)
    }

    func stop() {
        transition += 1
        cancelHide()
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        dragging = false
        clearCursor()
        panel.layer?.removeAllAnimations()
        waitForEntry = false
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { stop() }
        super.viewWillMove(toWindow: newWindow)
    }
}
