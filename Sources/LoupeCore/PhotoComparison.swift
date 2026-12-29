import CoreGraphics
import Foundation

/// Two fixed viewports. Linked movement is measured in screen pixels, so it also
/// works after the user aligns a detail in differently cropped photos.
public struct PhotoComparison: Sendable {
    public enum Side: CaseIterable, Hashable, Sendable {
        case left, right
        public var other: Side { self == .left ? .right : .left }
    }

    public enum ZoomPreset: Sendable {
        case fit, actualSize

        var mode: ZoomMode { self == .fit ? .fit : .actual(1) }
    }

    private var left: ViewTransform
    private var right: ViewTransform
    private var leftAvailable: Bool
    private var rightAvailable: Bool
    public var bothAvailable: Bool { leftAvailable && rightAvailable }
    private var initiallyFitted = true
    private var actualPresets: Set<Side> = []
    public var isLinked: Bool {
        didSet { if isLinked != oldValue { initiallyFitted = false } }
    }

    public init(_ left: ViewTransform, _ right: ViewTransform) {
        self.left = left
        self.right = right
        leftAvailable = left.imageSize != .zero
        rightAvailable = right.imageSize != .zero
        isLinked = false
        if bothAvailable { fit() }
    }

    public private(set) subscript(_ side: Side) -> ViewTransform {
        get { side == .left ? left : right }
        set {
            switch side {
            case .left: left = newValue
            case .right: right = newValue
            }
        }
    }

    /// A missing preview suspends linked motion. Keep its framing across cache refreshes.
    public mutating func updateImages(left leftSize: CGSize?, right rightSize: CGSize?) {
        let wasReady = bothAvailable
        leftAvailable = leftSize != nil
        rightAvailable = rightSize != nil
        var sizeChanged = false
        for (side, size) in [(Side.left, leftSize), (.right, rightSize)] {
            guard let size, size != self[side].imageSize else { continue }
            let previous = self[side]
            self[side] = ViewTransform(imageSize: size, viewSize: previous.viewSize, fitUpscale: previous.fitUpscale)
            actualPresets.remove(side)
            sizeChanged = true
        }
        if bothAvailable && initiallyFitted && (!wasReady || sizeChanged) { fit() }
    }

    public func isAvailable(_ side: Side) -> Bool { side == .left ? leftAvailable : rightAvailable }

    /// An explicit retry should leave the currently visible photo where it is when the other photo recovers.
    public mutating func preserveFramingOnArrival() { initiallyFitted = false }

    public mutating func setZoomPreset(_ preset: ZoomPreset, from side: Side) {
        guard isAvailable(side) else { return }
        self[side] = self[side].withMode(preset.mode)
        if isLinked { self[side.other] = self[side.other].withMode(preset.mode) }
        let sides: Set<Side> = isLinked ? [.left, .right] : [side]
        if preset == .actualSize { actualPresets.formUnion(sides) }
        else { actualPresets.subtract(sides) }
        initiallyFitted = false
    }

    public enum MatchScaleLimit: Sendable {
        case missingPhoto, differentProportions, zoomLimit
    }

    public func matchScaleLimit(from side: Side) -> MatchScaleLimit? {
        guard bothAvailable else { return .missingPhoto }
        guard hasCompatibleProportions else { return .differentProportions }
        guard self[side.other].scaleLimits.contains(matchedScale(from: side)) else { return .zoomLimit }
        return nil
    }

    public func canMatchScale(from side: Side) -> Bool { matchScaleLimit(from: side) == nil }

    public mutating func matchScale(from side: Side) {
        guard canMatchScale(from: side) else { return }
        let other = side.other
        self[other] = self[other].zoomed(toScale: matchedScale(from: side), anchor: viewportCenter(other))
        actualPresets.remove(other)
        initiallyFitted = false
    }

    public mutating func resize(left leftSize: CGSize, right rightSize: CGSize) {
        guard left.viewSize != leftSize || right.viewSize != rightSize else { return }
        let leftScale = left.scale, rightScale = right.scale
        left.viewSize = leftSize
        right.viewSize = rightSize
        if initiallyFitted {
            if bothAvailable { fit() }
            return
        }
        let canResizeTogether = bothAvailable && isLinked && actualPresets.isEmpty && left.mode != .fit && right.mode != .fit
        let factor = canResizeTogether ? sharedZoomFactor(1, leftScale: leftScale, rightScale: rightScale) : 1
        if left.mode != .fit { left = left.withMode(.actual(leftScale * factor)).clamped }
        if right.mode != .fit { right = right.withMode(.actual(rightScale * factor)).clamped }
    }

    public mutating func pan(from side: Side, by delta: CGVector) {
        guard isAvailable(side) else { return }
        if !bothAvailable || !isLinked {
            let moved = self[side].panned(by: delta)
            guard moved != self[side] else { return }
            if !bothAvailable { isLinked = false }
            self[side] = moved
            initiallyFitted = false
            return
        }
        let l = left.panLeftover(delta), r = right.panLeftover(delta)
        func shared(_ delta: CGFloat, _ l: CGFloat, _ r: CGFloat) -> CGFloat {
            let magnitude = max(0, abs(delta) - max(abs(l), abs(r)))
            return delta < 0 ? -magnitude : magnitude
        }
        let common = CGVector(dx: shared(delta.dx, l.dx, r.dx), dy: shared(delta.dy, l.dy, r.dy))
        guard common != .zero else { return }
        left = left.panned(by: common)
        right = right.panned(by: common)
        initiallyFitted = false
    }

    public mutating func zoom(from side: Side, by multiplier: Double, anchor: CGPoint) {
        guard isAvailable(side), multiplier.isFinite, multiplier > 0 else { return }
        let source = self[side]
        let other = side.other
        let target = self[other]
        let lower = source.scaleLimits.lowerBound / source.scale
        let upper = source.scaleLimits.upperBound / source.scale
        let factor = bothAvailable && isLinked
            ? sharedZoomFactor(multiplier, leftScale: left.scale, rightScale: right.scale)
            : min(max(multiplier, lower), upper)
        guard factor != 1 else { return }
        self[side] = source.zoomed(toScale: source.scale * factor, anchor: anchor)
        actualPresets.remove(side)
        if !bothAvailable { isLinked = false }
        if isLinked {
            let fromCenter = viewportCenter(side), toCenter = viewportCenter(other)
            let corresponding = CGPoint(x: anchor.x - fromCenter.x + toCenter.x,
                                        y: anchor.y - fromCenter.y + toCenter.y)
            self[other] = target.zoomed(toScale: target.scale * factor, anchor: corresponding)
            actualPresets.remove(other)
        }
        initiallyFitted = false
    }

    private var hasCompatibleProportions: Bool {
        let a = left.imageSize, b = right.imageSize
        guard a.width > 0, a.height > 0, b.width > 0, b.height > 0 else { return false }
        let lhs = a.width * b.height, rhs = b.width * a.height
        // A one-pixel change on the shorter edge of the smaller image changes the cross
        // product by the longer edge of the larger one. Cap the relative error for tiny images.
        let onePixel = max(a.width, a.height, b.width, b.height)
        let relativeTolerance = 0.005 * max(lhs, rhs)
        return abs(lhs - rhs) <= min(onePixel, relativeTolerance)
    }

    private func matchedScale(from side: Side) -> Double {
        self[side].scale * (self[side].imageSize.width / self[side.other].imageSize.width)
    }

    private func viewportCenter(_ side: Side) -> CGPoint {
        let size = self[side].viewSize
        return CGPoint(x: size.width / 2, y: size.height / 2)
    }

    private func sharedZoomFactor(_ requested: Double, leftScale: Double, rightScale: Double) -> Double {
        let lower = max(left.scaleLimits.lowerBound / leftScale, right.scaleLimits.lowerBound / rightScale)
        let upper = min(left.scaleLimits.upperBound / leftScale, right.scaleLimits.upperBound / rightScale)
        return min(max(requested, lower), upper)
    }

    private mutating func fit() {
        left.mode = .fit
        right.mode = .fit
        left.center = CGPoint(x: 0.5, y: 0.5)
        right.center = left.center
        guard hasCompatibleProportions else {
            isLinked = false
            initiallyFitted = true
            return
        }
        let leftWidth = left.imageSize.width, rightWidth = right.imageSize.width
        let desired = min(left.scale * leftWidth, right.scale * rightWidth)
        let lower = max(left.scaleLimits.lowerBound * leftWidth, right.scaleLimits.lowerBound * rightWidth)
        func fittingWidth(_ transform: ViewTransform) -> Double {
            min(transform.viewSize.width, transform.viewSize.height * transform.imageSize.width / transform.imageSize.height)
        }
        let upper = min(fittingWidth(left), fittingWidth(right),
                        left.scaleLimits.upperBound * leftWidth, right.scaleLimits.upperBound * rightWidth)
        isLinked = lower <= upper
        initiallyFitted = true
        guard isLinked else { return }
        let width = min(max(desired, lower), upper)
        left.mode = .actual(width / leftWidth)
        right.mode = .actual(width / rightWidth)
    }
}
