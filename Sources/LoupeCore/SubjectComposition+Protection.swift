import Foundation

/// Apply extra magnification once, from the unmodified resting frame.
/// The existing solver may shift the centre or reduce the requested scale.
package struct FinalCrop: Sendable {
    package let base: ViewTransform
    private let composition: SubjectComposition
    private let limit: Double

    /// Normalised subject bounds for reframing a planned shot in another viewport.
    /// Preserve all selected instances and keep the partner of a contextual pair.
    package var subjectBounds: CGRect? {
        let region = composition.objects.reduce(composition.interaction ?? .null) { $0.union($1) }
        return SubjectFraming.validRect(region)
    }

    package init(base: ViewTransform, composition: SubjectComposition, limit: Double) {
        self.base = base
        self.composition = composition
        self.limit = limit
    }

    /// An explicit magnification relative to profile framing. Keep the same hard
    /// protection constraints as Final Crop, including every member of a group.
    package func tuned(_ multiplier: Double) -> ViewTransform {
        guard multiplier != 1, multiplier.isFinite, multiplier > 0 else { return base }
        if multiplier > 1 { return applying(Int(((multiplier-1)*100).rounded())) }
        let scale = max(base.fitScale, base.scale * multiplier)
        return composition.resolve(base.withMode(.actual(scale)), autoZoom: false, size: 1,
                                   preferredCenter: base.center).transform
    }

    package func applying(_ percent: Int) -> ViewTransform {
        guard percent > 0 else { return base }
        let amount = Double(min(100, percent)) / 100
        let pair = composition.interaction.flatMap { rect in
            FramingEvaluation.visibility(FramingEvaluation.project(rect, in: base)) >= 0.999 ? rect : nil
        }
        // A pair needs space around both subjects. Saturate the extra zoom
        // gradually, while allowing a centre adjustment even at the scale cap.
        let gain = pair == nil ? amount : amount / (1 + 2 * amount)
        let scale = max(base.scale, min(limit, base.scale * (1 + gain)))
        guard scale > base.scale || pair != nil else { return base }
        var protected = composition
        protected.panOverflow = .fit
        // Tighten the sizing circles around their own centres. The model's
        // hard crop limits and protection margins stay at original size.
        if !composition.circles.isEmpty {
            let inset = (1 - base.scale / scale) / 2
            let support = composition.circles.reduce(CGRect.null) { union, circle in
                let r = circle.rect
                return union.union(r.insetBy(dx: r.width * inset, dy: r.height * inset))
            }
            protected.support = SubjectFraming.validRect(support)
        }
        var center = base.center
        if let pair {
            let strength = amount / (amount + 0.2)
            center.x += (pair.midX - center.x) * strength
            center.y += (pair.midY - center.y) * strength
            let padded = pair.insetBy(dx: -pair.width * 0.1, dy: -pair.height * 0.1)
            let room = padded.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            let fits = room.width * base.imageSize.width * base.scale <= base.viewSize.width
                && room.height * base.imageSize.height * base.scale <= base.viewSize.height
            protected.support = (protected.support ?? protected.frame).union(fits ? room : pair)
        }
        let result = protected.resolve(base.withMode(.actual(scale)), autoZoom: false,
                                       size: 1, preferredCenter: center).transform
        guard result.scale >= base.scale else { return base }
        if pair != nil, result.center != base.center { return result }
        return result.scale > base.scale + 1e-9 ? result : base
    }
}

extension SubjectComposition {
    public enum Adjustment: Equatable, Sendable {
        case none, shifted, zoomedOut, blocked
        public var note: String? {
            switch self {
            case .none: return nil
            case .shifted: return "Shifted to preserve protected objects"
            case .zoomedOut: return "Zoom reduced to preserve protected objects"
            case .blocked: return "Keep zoom prevents full protection"
            }
        }
    }
    public struct Resolution: Equatable, Sendable {
        public var transform: ViewTransform
        public var adjustment: Adjustment
        public var protectedCount: Int
    }

    /// The feasible centre interval is exact on each axis. Its intersection keeps every required region visible;
    /// its nearest point changes pan first. Scale decreases only when either intersection cannot exist at all.
    public func resolve(_ t: ViewTransform, autoZoom: Bool, size: Double,
                        preferredCenter: CGPoint? = nil) -> Resolution {
        if autoZoom, preferredCenter == nil, let scene = directorScene {
            // Every alternative passes through the same hard constraints. Keep any
            // optional regions that the original adaptive decision already retained.
            var plain = self
            plain.directorScene = nil
            let base = plain.resolve(t, autoZoom: true, size: size)
            guard base.transform.scale.isFinite, base.transform.scale > 0,
                  t.imageSize.width > 0, t.imageSize.height > 0 else { return base }
            if base.protectedCount > protectedRegions.count { plain.protectedRegions += contextRegions }
            var best = base
            var score = scene.score(base.transform)
            let window = base.transform.visibleRect
            for (dx, dy, factor) in [(0.0, 0.0, 0.9), (0, 0, 1.1), (-0.08, 0, 1),
                                     (0.08, 0, 1), (0, -0.08, 1), (0, 0.08, 1)] {
                let center = CGPoint(x: base.transform.center.x + dx * window.width / t.imageSize.width,
                                     y: base.transform.center.y + dy * window.height / t.imageSize.height)
                let candidate = plain.resolvedView(t, autoZoom: true, size: size * factor, preferredCenter: center)
                guard candidate.transform != base.transform else { continue }
                let reward = scene.score(candidate.transform)
                if reward > score { best = candidate; score = reward }
            }
            return best
        }
        let primary = resolvedView(t, autoZoom: autoZoom, size: size, preferredCenter: preferredCenter)
        guard autoZoom, adaptiveContext > 0, !contextRegions.isEmpty,
              t.imageSize.width > 0, t.imageSize.height > 0, primary.transform.scale > 0 else { return primary }
        // Multiple boxes of one class get one vote. Tiny clipped slivers should not
        // cost a whole zoom step, but a second, distant group can justify a wide view.
        var missing: [SubjectKind: Double] = [:]
        for region in contextRegions {
            let projected = FramingEvaluation.project(region.rect, in: primary.transform)
            let fraction = 1 - FramingEvaluation.visibility(projected)
            if fraction > 1e-9 { missing[region.kind] = max(missing[region.kind] ?? 0, fraction) }
        }
        guard !missing.isEmpty else { return primary }
        var wide = self
        wide.protectedRegions += contextRegions
        let overview = wide.resolvedView(t, autoZoom: true, size: size, preferredCenter: preferredCenter)
        let weight = missing.values.sorted().reduce(0, +)
        let minimumScale = primary.transform.scale * pow(max(0, 1 - adaptiveContext), weight)
        return overview.transform.scale >= minimumScale ? overview : primary
    }

    private func resolvedView(_ t: ViewTransform, autoZoom: Bool, size: Double,
                              preferredCenter: CGPoint?) -> Resolution {
        let inputs = [t.imageSize.width, t.imageSize.height, t.viewSize.width, t.viewSize.height,
                      frame.width, frame.height, frame.minX, frame.minY, desiredCenter.x, desiredCenter.y, size]
        guard inputs.allSatisfy(\.isFinite), inputs.prefix(6).allSatisfy({ $0 > 0 }) else {
            return .init(transform: t, adjustment: .none, protectedCount: 0)
        }
        var proposal = proposedTransform(t, autoZoom: autoZoom, size: size)
        if let preferredCenter, preferredCenter.x.isFinite, preferredCenter.y.isFinite {
            proposal.center = preferredCenter
            proposal = proposal.clamped
        }
        let group = SubjectFraming.validRect(support ?? frame)
        let protection = protectedRegions.compactMap { SubjectFraming.validRect($0.rect) }
        var required = CGRect.null
        // Keep zoom explicitly allows a clipped group. Protection still gets every feasible pan at this scale.
        if autoZoom || panOverflow == .fit, let group { required = group }
        for region in protection { required = required.union(region) }
        guard !required.isNull else {
            return .init(transform: proposal, adjustment: .none, protectedCount: 0)
        }
        let cap = min(t.viewSize.width / (required.width * t.imageSize.width),
                      t.viewSize.height / (required.height * t.imageSize.height))
        var result = proposal
        let canOutzoom = autoZoom || panOverflow == .fit
        if canOutzoom, cap < proposal.scale {
            let scale = min(proposal.scale, max(t.fitScale, cap))
            if scale < proposal.scale { result = proposal.withMode(.actual(scale)) }
        }
        let window = CGSize(width: t.viewSize.width / (result.scale * t.imageSize.width),
                            height: t.viewSize.height / (result.scale * t.imageSize.height))
        func project(_ target: Double, _ lo: Double, _ hi: Double, _ width: Double) -> Double {
            guard width < 1 else { return 0.5 }
            let lower = max(width / 2, hi - width / 2)
            let upper = min(1 - width / 2, lo + width / 2)
            if lower > upper + 1e-12 { return min(max(target, width / 2), 1 - width / 2) }
            return min(max(target, lower), max(lower, upper))
        }
        result.center = CGPoint(x: project(proposal.clamped.center.x, required.minX, required.maxX, window.width),
                                y: project(proposal.clamped.center.y, required.minY, required.maxY, window.height))
        result = result.clamped
        let blocked = !protection.isEmpty && (required.width > window.width + 1e-10 || required.height > window.height + 1e-10)
        let adjustment: Adjustment
        if blocked { adjustment = .blocked }
        else if !protection.isEmpty && result.scale < proposal.scale - 1e-10 { adjustment = .zoomedOut }
        else if !protection.isEmpty && hypot(result.center.x - proposal.clamped.center.x,
                                            result.center.y - proposal.clamped.center.y) > 1e-10 { adjustment = .shifted }
        else { adjustment = .none }
        return .init(transform: result, adjustment: adjustment, protectedCount: protection.count)
    }
}
