import AppKit
import PDFKit
import LoupeCore
import MouseClient

/// Route a press before PDFKit's text view enters its own tracking loop. Once claimed,
/// a drag stays ours even when the pointer leaves the page or crosses the toolbar.
@MainActor final class PDFPointer {
    private unowned let reader: PDFReaderView
    private var canvas: PDFView { reader.canvas }
    private var scroll: NSScrollView? { canvas.documentView?.enclosingScrollView }
    private var last: CGPoint?
    private var pressedLink: PDFAnnotation?
    private var hold = PDFLinkPreviewDelay()
    private var linkHeld = false
    private var consumeLinkRelease = false
    private var velocity = DragVelocityTracker()
    private var clicks = PrimaryClickGestures()
    private var glide: InertiaCoast?
    private var wheelGate = StepGate()
    private var photoWheelInput = DiscreteWheelInput()
    private var thumb: ThumbZoom?
    private var rightHeld = false
    private var rightAxis = GestureAxisLock()
    private var zoom: RMBZoom?
    private var stops: ZoomStopGesture?
    private var zoomVelocity = ZoomVelocityTracker()
    private var zoomTravel = 0.0
    private var zoomGlide: RMBZoomCoast?
    private var link: CADisplayLink?
    private var lastFrame: CFTimeInterval?
    private var scale: CGFloat { canvas.window?.backingScaleFactor ?? 1 }
    var isLinkHoldPending: Bool { hold.isPending }

    init(reader: PDFReaderView) { self.reader = reader }

    func cancel() {
        if last != nil { NSCursor.arrow.set() }
        last = nil
        cancelLinkInteraction()
        thumb = nil
        wheelGate.cancel()
        photoWheelInput.reset()
        velocity.reset()
        glide = nil
        zoom = nil
        stops = nil
        zoomGlide = nil
        zoomVelocity.reset()
        link?.invalidate()
        link = nil
        lastFrame = nil
    }

    private func overCanvas(_ point: CGPoint) -> Bool {
        guard let content = canvas.window?.contentView,
              let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point),
              hit === canvas || hit.isDescendant(of: canvas) else { return false }
        return !(hit is NSScroller)
    }

    private func annotation(at position: CGPoint) -> PDFAnnotation? {
        guard overCanvas(position) else { return nil }
        let point = canvas.convert(position, from: nil)
        guard let page = canvas.page(for: point, nearest: false) else { return nil }
        return page.annotation(at: canvas.convert(point, to: page))
    }

    func hover(at position: CGPoint, pressedButtons: Int) {
        guard reader.canPreviewLinks, last == nil, zoom == nil, pressedButtons == 0 else { return }
        reader.linkPreview.hover(annotation(at: position), in: reader)
    }

    func cancelLinkInteraction() {
        if pressedLink != nil {
            pressedLink = nil
            last = nil
            consumeLinkRelease = true
        }
        hold.cancel()
        linkHeld = false
        reader.linkPreview.dismiss()
    }

    private func beginLinkHold(_ annotation: PDFAnnotation) {
        let id = UUID()
        let task = Task { [weak self] in
            do { try await Task.sleep(for: PDFLinkPreview.holdDelay) } catch { return }
            guard let self, pressedLink === annotation, hold.claim(id) else { return }
            guard reader.canPreviewLinks else { return }
            // Claim release before trying to open or draw the destination.
            linkHeld = true
            reader.linkPreview.show(annotation, mode: .hold, in: reader)
        }
        hold.replace(id: id, task: task)
    }

    func handle(_ event: NSEvent, selectsText: Bool) -> Bool {
        switch event.type {
        case .leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .rightMouseDragged, .rightMouseUp,
             .otherMouseDown, .otherMouseDragged, .otherMouseUp, .scrollWheel, .magnify, .smartMagnify: break
        default: return false
        }
        let p = event.locationInWindow, t = event.timestamp
        let pixels = CGPoint(x: p.x * scale, y: p.y * scale)
        let buttons = MouseButtons.shared
        switch event.type {
        case .leftMouseDown:
            guard zoom == nil else { return true }
            cancel()
            consumeLinkRelease = false
            guard overCanvas(p) else { return false }
            guard event.modifierFlags.isDisjoint(with: [.option, .control, .command]) else { return false }
            if let annotation = annotation(at: p) {
                guard let target = PDFLinkTarget(annotation) else { return false }
                pressedLink = annotation
                clicks = PrimaryClickGestures()
                if target.canPreview, reader.canPreviewLinks { beginLinkHold(annotation) }
            } else {
                guard !selectsText else { return false }
                clicks.mouseDown(at: p, time: t, touching: false)
            }
            last = p
            velocity.add(pixels, at: t)
            reader.focus()
        case .leftMouseDragged:
            if consumeLinkRelease { return true }
            guard let previous = last else { return false }
            if let pressedLink {
                if linkHeld {
                    if annotation(at: p) !== pressedLink { reader.linkPreview.dismiss() }
                    return true
                }
                if annotation(at: p) !== pressedLink {
                    hold.cancel()
                }
                guard hypot(p.x - previous.x, p.y - previous.y) >= GestureAxisLock.slop else { return true }
                self.pressedLink = nil
                hold.cancel()
            }
            clicks.mouseDragged(to: p)
            velocity.add(pixels, at: t)
            last = p
            NSCursor.closedHand.set()
            pan(x: p.x - previous.x, y: p.y - previous.y)
        case .leftMouseUp:
            if consumeLinkRelease {
                consumeLinkRelease = false
                return true
            }
            guard let start = last else { return false }
            last = nil
            if let link = pressedLink {
                let held = linkHeld
                pressedLink = nil
                cancelLinkInteraction()
                if PDFLinkPreview.shouldFollow(sameLink: annotation(at: p) === link,
                                               dragged: hypot(p.x - start.x, p.y - start.y) >= GestureAxisLock.slop,
                                               held: held) {
                    reader.follow(link)
                }
                return true
            }
            NSCursor.arrow.set()
            if clicks.mouseUp(at: p, interval: NSEvent.doubleClickInterval) {
                reader.perform(.browse)
                return true
            }
            let config = Settings.shared.config
            if config.dragInertia {
                let coast = InertiaCoast(velocity: velocity.releaseVelocity(at: t),
                                         decayPerMillisecond: config.inertiaDeceleration)
                if !coast.isFinished { glide = coast; startLink() }
            }
        case .scrollWheel:
            cancelLinkInteraction()
            guard overCanvas(p) else { return false }
            if buttons.wheel(event) { photoWheelInput.reset(); return true }
            // AppKit owns precise scrolling, including the device's momentum phase.
            if event.hasPreciseScrollingDeltas || event.scrollingDeltaY == 0 { cancel(); return false }
            guard photoWheelInput.acceptsStep(event) else { return true }
            guard !wheelGate.isActive else { return true }
            let next = Settings.shared.config.wheelDirection.isNext(deltaY: event.scrollingDeltaY,
                                                                    invertedFromDevice: event.isDirectionInvertedFromDevice)
            reader.perform(next ? .next : .previous)
            // Navigation cancels motion, including the previous frame gate.
            _ = wheelGate.request(now: t)
            startLink()
        case .magnify, .smartMagnify:
            cancel()
            return false
        case .otherMouseDown:
            cancelLinkInteraction()
            guard overCanvas(p) else { return false }
            return buttons.otherMouseDown(event)
        case .otherMouseDragged:
            buttons.moved(event)
        case .otherMouseUp:
            return buttons.otherMouseUp(event)
        case .rightMouseDown:
            guard overCanvas(p), last == nil, let transform = reader.pageTransform else { return false }
            cancel()
            reader.focus()
            rightHeld = true
            rightAxis.reset()
            buttons.press(.right, at: t)
            let config = Settings.shared.config
            zoom = RMBZoom(anchor: p, transform: transform, pointsPerDoubling: RMBZoom.pointsPerDoubling(speed: config.rmbZoomSpeed),
                           inverted: config.rmbZoomInvert)
            stops = ZoomStopGesture(transform: transform, stops: config.zoomStopMode == .off ? [] : config.zoomStops,
                                    fixed: config.zoomStopMode == .fixed, breakaway: config.zoomStopBreakaway, at: t)
            zoomTravel = 0
            zoomVelocity.add(0, at: t)
        case .rightMouseDragged:
            guard let zoom, var stops else { return false }
            buttons.moved(event)
            guard !buttons.rightZoomSuppressed else { return true }
            let dy = zoom.anchor.y - p.y
            _ = rightAxis.project(x: p.x - zoom.anchor.x, y: dy)
            guard rightAxis.axis == .vertical else { return true }
            buttons.claimRightDrag()
            zoomTravel = zoom.doublings(dyPoints: dy)
            zoomVelocity.add(zoomTravel, at: t)
            let result = stops.constrain(zoom.scale(doublings: zoomTravel), at: t)
            self.stops = stops
            if stops.justHit { MouseHaptics.shared.zoomStop() }
            zoomAt(zoom.anchor, to: result.scale)
        case .rightMouseUp:
            guard rightHeld else { return false }
            rightHeld = false
            let coast = Settings.shared.config.rmbZoomInertia && !buttons.rightZoomSuppressed
            buttons.release(.right, at: t)
            guard let zoom, let stops else { return true }
            self.zoom = nil
            self.stops = nil
            let speed = zoomVelocity.releaseVelocity(at: t)
            if coast, speed != 0 {
                zoomGlide = RMBZoomCoast(zoom: zoom, stops: stops, doublings: zoomTravel, velocity: speed)
                startLink()
            }
        default: return false
        }
        return true
    }

    /// Move the document by a window-space delta. The PDF clip may have a flipped y axis.
    @discardableResult func pan(x: CGFloat, y: CGFloat) -> CGVector {
        guard let scroll else { return .zero }
        let clip = scroll.contentView
        let before = clip.bounds.origin
        let zero = clip.convert(CGPoint.zero, from: nil)
        let offset = clip.convert(CGPoint(x: x, y: y), from: nil)
        let proposed = clip.bounds.offsetBy(dx: zero.x - offset.x, dy: zero.y - offset.y)
        clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
        scroll.reflectScrolledClipView(clip)
        return CGVector(dx: before.x - clip.bounds.origin.x, dy: before.y - clip.bounds.origin.y)
    }

    func thumbWheel(delta: Int, perTurn: Int, began: Bool, ended: Bool, at time: TimeInterval) {
        if began { cancel() }
        defer { if ended { thumb = nil } }
        let config = Settings.shared.config
        let travel = ThumbZoom.doublings(delta: config.thumbZoomInvert ? delta : -delta,
                                         stepsPerRevolution: perTurn, speed: config.thumbZoomSpeed)
        guard travel != 0, let transform = reader.pageTransform, let window = canvas.window else { return }
        if thumb == nil {
            cancel()
            thumb = ThumbZoom(transform: transform, stops: config.zoomStopMode == .off ? [] : config.zoomStops,
                              mode: config.thumbZoomStops, fixed: config.zoomStopMode == .fixed,
                              breakaway: config.zoomStopBreakaway)
        }
        guard let result = thumb?.turn(doublings: travel, at: time) else { return }
        zoomAt(window.mouseLocationOutsideOfEventStream, to: result.scale)
        switch result.bump {
        case .stop: MouseHaptics.shared.zoomStop()
        case .limit: MouseHaptics.shared.limit()
        case nil: break
        }
    }

    private func zoomAt(_ pointer: CGPoint, to scale: CGFloat) {
        let center = CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY)
        let anchor = Settings.shared.config.zoomAnchor == .center || !canvas.bounds.contains(canvas.convert(pointer, from: nil))
            ? canvas.convert(center, to: nil) : pointer
        let point = canvas.convert(anchor, from: nil)
        guard let page = canvas.page(for: point, nearest: true) else { return }
        let location = canvas.convert(point, to: page)
        reader.setScale(scale)
        let after = canvas.convert(canvas.convert(location, from: page), to: nil)
        pan(x: anchor.x - after.x, y: anchor.y - after.y)
    }

    private func startLink() {
        guard link == nil, canvas.window != nil else { return }
        let display = canvas.displayLink(target: DisplayLinkTarget { [weak self] in self?.tick($0) },
                                         selector: #selector(DisplayLinkTarget.tick(_:)))
        display.add(to: .main, forMode: .common)
        link = display
    }

    private func tick(_ display: CADisplayLink) {
        // The registry cancels on occlusion and tab changes. AppKit can briefly report
        // an empty occlusion state while a newly presented window gets its first frame.
        guard canvas.window?.isVisible == true else { cancel(); return }
        wheelGate.frame()
        let dt = display.targetTimestamp - (lastFrame ?? display.timestamp)
        lastFrame = display.targetTimestamp
        if var coast = glide {
            let d = coast.step(dt: dt)
            let moved = pan(x: d.dx / scale, y: d.dy / scale)
            coast.stopAxis(x: moved.dx == 0, y: moved.dy == 0)
            glide = coast.isFinished ? nil : coast
        } else if var coast = zoomGlide {
            let result = coast.advance(dt: dt)
            zoomAt(coast.zoom.anchor, to: result.transform.scale)
            if result.landedOnStop { MouseHaptics.shared.zoomStop() }
            zoomGlide = coast.isFinished ? nil : coast
        }
        if glide == nil && zoomGlide == nil { cancel() }
    }
}
