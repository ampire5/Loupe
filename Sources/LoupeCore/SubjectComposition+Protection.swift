import Foundation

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
