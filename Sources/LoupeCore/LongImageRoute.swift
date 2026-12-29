import CoreGraphics

/// Screen-wise reading in the oriented image's pixels, using the drawable viewport.
public struct LongImageRoute {
    private enum Axis { case vertical, horizontal }

    private let axis: Axis
    private let reversed: Bool
    private let transform: ViewTransform
    private let fitted: ViewTransform
    private let extent: Double

    /// A long photo has at least a 2:1 aspect ratio and still exceeds the viewport by 20% after fitting
    /// its shorter side. The two checks keep ordinary photos and essentially visible images in file navigation.
    public init?(_ transform: ViewTransform, rightToLeft: Bool, alreadyReading: Bool = false) {
        let size = transform.imageSize, view = transform.viewSize
        guard view.width.isFinite, view.height.isFinite, view.width > 0, view.height > 0 else { return nil }

        guard let axis = Self.axis(of: size) else { return nil }
        self.axis = axis
        let vertical = axis == .vertical
        reversed = !vertical && rightToLeft
        self.transform = transform.withStretch(nil)
        fitted = transform.withMode(vertical ? .fitWidth : .fitHeight)
        extent = vertical ? size.height : size.width
        let shown = vertical ? fitted.visibleRect.height : fitted.visibleRect.width
        // A resize can narrow the unread remainder of a photo that has already entered the route.
        guard alreadyReading || extent / shown >= 1.2 else { return nil }
    }

    /// Checks the drawable after a proposed layout without moving the current reading centre.
    public static func qualifies(_ transform: ViewTransform, projectedHeight: CGFloat) -> Bool {
        var projected = transform
        projected.viewSize.height = projectedHeight
        return LongImageRoute(projected, rightToLeft: false) != nil
    }

    private static func axis(of size: CGSize) -> Axis? {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
        if size.height / size.width >= 2 { return .vertical }
        if size.width / size.height >= 2 { return .horizontal }
        return nil
    }

    /// The edge a new photo opens at, in its reading direction.
    public func opening(atEnd: Bool) -> ViewTransform {
        var target = fitted
        target.center = CGPoint(x: 0.5, y: 0.5)
        let visible = visibleExtent(in: target)
        return placing(atEnd ? extent - visible : 0, visible: visible, in: target)
    }

    /// The next viewport, keeping the current pixel scale and position on the other axis.
    public func page(overlap: Double, forward: Bool) -> (transform: ViewTransform, atEdge: Bool)? {
        let (offset, visible) = position(in: transform)
        guard let next = Self.step(offset: offset, extent: extent, visible: visible, overlap: overlap, forward: forward)
        else { return nil }
        return (placing(next, visible: visible, in: transform), next == (forward ? extent - visible : 0))
    }

    /// A viewport resize keeps the reading centre except at an edge, where the edge stays fully in view.
    public func preservingEdge(in resized: ViewTransform) -> ViewTransform {
        let (offset, visible) = position(in: transform)
        let resizedExtent = visibleExtent(in: resized)
        guard visible < extent, resizedExtent < extent else { return resized }
        if offset <= extent.ulp * 8 { return placing(0, visible: resizedExtent, in: resized) }
        if extent - visible - offset <= extent.ulp * 8 {
            return placing(extent - resizedExtent, visible: resizedExtent, in: resized)
        }
        return resized
    }

    private func position(in transform: ViewTransform) -> (offset: Double, visible: Double) {
        let rect = transform.visibleRect
        let visible = axis == .vertical ? rect.height : rect.width
        let lower = axis == .vertical ? rect.minY : rect.minX
        return (reversed ? extent - visible - lower : lower, visible)
    }

    /// Advances one screen, clipping the last step exactly to the edge. Nil hands the action to file navigation.
    public static func step(offset: Double, extent: Double, visible: Double, overlap: Double, forward: Bool) -> Double? {
        guard offset.isFinite, extent.isFinite, visible.isFinite, visible > 0, extent > visible else { return nil }
        let edge = extent - visible
        let start = min(max(offset, 0), edge)
        let remaining = forward ? edge - start : start
        // ViewTransform stores a relative centre. Converting its exact edge back to pixels can round by a few ULPs.
        guard remaining > extent.ulp * 8 else { return nil }
        let distance = visible * (1 - clampedOverlap(overlap))
        return distance + extent.ulp * 8 >= remaining ? (forward ? edge : 0)
            : start + (forward ? distance : -distance)
    }

    public static func clampedOverlap(_ overlap: Double) -> Double {
        overlap.isFinite ? min(max(overlap, 0), 0.9) : 0.1
    }

    private func visibleExtent(in transform: ViewTransform) -> Double {
        let rect = transform.visibleRect
        return axis == .vertical ? rect.height : rect.width
    }

    private func placing(_ offset: Double, visible: Double, in transform: ViewTransform) -> ViewTransform {
        var target = transform.clamped
        let centre = (offset + visible / 2) / extent
        switch axis {
        case .vertical: target.center.y = centre
        case .horizontal: target.center.x = reversed ? 1 - centre : centre
        }
        return target
    }
}

/// The physical part of a precise photo pan owns the transform until the fingers lift. A reading
/// command may then take over while AppKit is still sending the previous gesture's momentum.
public struct LongImageScrollOwnership {
    public private(set) var hasFingerPan = false
    private var suppressesMomentum = false

    public init() {}

    /// Observes terminal phases even when another input path will consume the event.
    public mutating func receives(phase: ScrollPhase, momentum: ScrollPhase) -> Bool {
        let terminal: ScrollPhase = [.ended, .cancelled]
        if !momentum.isEmpty {
            hasFingerPan = false
            let allowed = !suppressesMomentum
            if !momentum.isDisjoint(with: terminal) { suppressesMomentum = false }
            return allowed
        }

        if phase.isEmpty || !phase.isDisjoint(with: [.began, .changed]) {
            suppressesMomentum = false
        }
        if phase.isEmpty || phase.contains(.began) || !phase.isDisjoint(with: terminal) {
            hasFingerPan = false
        }
        return true
    }

    /// True on the first accepted event of the physical pan, even when its initial delta is zero.
    public mutating func beganPanning(phase: ScrollPhase) -> Bool {
        guard !hasFingerPan, !phase.isDisjoint(with: [.began, .changed, .stationary]),
              phase.isDisjoint(with: [.ended, .cancelled]) else { return false }
        hasFingerPan = true
        return true
    }

    public mutating func takeOver() { suppressesMomentum = true }

    public mutating func fingersLifted() { hasFingerPan = false }
}
