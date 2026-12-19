import Foundation

package enum CinematicPath {
    package static func scale(from: Double, to: Double, fraction: Double) -> Double {
        guard fraction > 0 else { return from }
        guard fraction < 1 else { return to }
        return exp(log(from) + (log(to) - log(from)) * fraction)
    }

    package static func transform(from: ViewTransform, to: ViewTransform, fraction: Double) -> ViewTransform {
        guard fraction > 0 else { return from }
        guard fraction < 1 else { return to }
        let eased = fraction * fraction * (3 - 2 * fraction)
        var frame = from.withMode(.actual(scale(from: from.scale, to: to.scale, fraction: eased)))
        frame.center = CGPoint(x: from.center.x + (to.center.x - from.center.x) * eased,
                               y: from.center.y + (to.center.y - from.center.y) * eased)
        return frame.clamped
    }

    /// Follow the profile chain and crop protections, visiting individual instances when they offer distinct views.
    /// A combination target remains a group. The four-stop limit bounds the camera and slideshow duration.
    package static func targets(from fit: ViewTransform, boxes: SubjectBoxes, chain: [SubjectKind],
                                options: CompositionOptions, size: Double,
                                maximumFitScale: Double, intensity: Double) -> [ViewTransform] {
        guard intensity > 0, maximumFitScale > 0, !boxes.isEmpty else { return [] }
        var targets: [ViewTransform] = []
        var visitedRegions: [CGRect] = []
        let cameraLimit = max(fit.scale, fit.fitScale * maximumFitScale)
        for kind in chain {
            let compositions: [SubjectComposition]
            if kind.isCombination {
                compositions = SubjectFraming.composition(boxes, kind: kind, options: options,
                                                          imageSize: fit.imageSize).map { [$0] } ?? []
            } else {
                let rects = boxes.boxes(kind).compactMap(SubjectFraming.validRect)
                    .sorted { $0.midX == $1.midX ? $0.midY < $1.midY : $0.midX < $1.midX }
                compositions = rects.compactMap { rect in
                    SubjectFraming.composition(boxes, selected: [.init(kind: kind, rect: rect)], expandHeads: true,
                                               options: options, imageSize: fit.imageSize, framing: SubjectFraming.detector)
                }
            }
            for var composition in compositions {
                let region = composition.objects.reduce(CGRect.null) { $0.union($1) }
                if visitedRegions.contains(where: { $0.intersects(region) }) { continue }
                composition.maxZoom = min(composition.maxZoom, cameraLimit)
                let framed = composition.resolve(fit, autoZoom: true, size: size).transform
                // When the carried view is already enlarged, prefer a pan at that scale.
                let basis = fit.withMode(.actual(max(fit.scale, framed.scale)))
                let suggested = composition.resolve(basis, autoZoom: false, size: size).transform
                let target: ViewTransform
                if intensity < 1 {
                    let blendedScale = scale(from: fit.scale, to: suggested.scale, fraction: intensity)
                    let center = CGPoint(x: fit.center.x + (suggested.center.x - fit.center.x) * intensity,
                                         y: fit.center.y + (suggested.center.y - fit.center.y) * intensity)
                    target = composition.resolve(fit.withMode(.actual(blendedScale)), autoZoom: false,
                                                 size: size, preferredCenter: center).transform
                } else {
                    target = suggested
                }
                let previous = targets.last ?? fit
                let changed = abs(log(target.scale / previous.scale)) > 1e-8
                    || hypot(target.center.x - previous.center.x, target.center.y - previous.center.y) > 1e-8
                // Retain an already framed first subject as the return point
                // when the next subject requires motion.
                if !changed && targets.isEmpty {
                    targets.append(fit)
                    visitedRegions.append(region)
                    continue
                }
                guard changed, !targets.contains(target) else { continue }
                targets.append(target)
                if targets.count == 4 { return targets }
                visitedRegions.append(region)
            }
        }
        return targets == [fit] ? [] : targets
    }
}
