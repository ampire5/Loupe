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
    /// A combination target remains a group. The two-stop limit bounds the camera and slideshow duration.
    package static func targets(from fit: ViewTransform, boxes: SubjectBoxes, chain: [SubjectKind],
                                options: CompositionOptions, size: Double,
                                maximumFitScale: Double, intensity: Double) -> [ViewTransform] {
        guard intensity > 0, maximumFitScale > 1, !boxes.isEmpty else { return [] }
        var targets: [ViewTransform] = []
        var mainRegion: CGRect?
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
                if let mainRegion, mainRegion.intersects(region) { continue }
                composition.maxZoom = min(composition.maxZoom, fit.scale * maximumFitScale)
                let suggested = composition.resolve(fit, autoZoom: true, size: size).transform
                let target: ViewTransform
                if intensity < 1 {
                    composition.maxZoom = scale(from: fit.scale, to: suggested.scale, fraction: intensity)
                    let center = CGPoint(x: fit.center.x + (suggested.center.x - fit.center.x) * intensity,
                                         y: fit.center.y + (suggested.center.y - fit.center.y) * intensity)
                    target = composition.resolve(fit, autoZoom: true, size: size, preferredCenter: center).transform
                } else {
                    target = suggested
                }
                guard target.scale > fit.scale, !targets.contains(target) else { continue }
                targets.append(target)
                if targets.count == 2 { return targets }
                mainRegion = region
            }
        }
        return targets
    }
}
