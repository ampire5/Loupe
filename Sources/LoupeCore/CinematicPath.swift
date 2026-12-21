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
        // Interpolate the viewport edges together. An off-centre zoom then keeps
        // a shared screen anchor fixed instead of drifting away and coming back.
        let travel = abs(log(to.scale / from.scale)) < 1e-8 ? eased :
            (frame.scale - from.scale) / (to.scale - from.scale) * (to.scale / frame.scale)
        frame.center = CGPoint(x: from.center.x + (to.center.x - from.center.x) * travel,
                               y: from.center.y + (to.center.y - from.center.y) * travel)
        return frame.clamped
    }

    /// Follow the profile chain and crop protections, visiting individual instances when they offer distinct views.
    /// A combination opens as a group. The four-stop limit bounds the camera and slideshow duration.
    package static func plan(from start: ViewTransform, boxes: SubjectBoxes, chain: [SubjectKind],
                                options: CompositionOptions, size: Double,
                                maximumFitScale: Double, intensity: Double, mode: SmartZoomMode = .frame,
                                closeUps: Bool = false, attention: Bool = false, director: Bool = false, framing: DetectorFraming = SubjectFraming.detector) -> CinematicPlan {
        guard mode != .off, intensity > 0, maximumFitScale > 0, !boxes.isEmpty else { return .init(views: []) }
        // The live transform starts playback. Always derive the destination from a
        // stable reference so replaying a partial-strength move cannot compound it.
        var fit = start.withMode(mode == .frame ? .fit : .actual(start.scale))
        fit.center = CGPoint(x: 0.5, y: 0.5)
        let emphasize = closeUps && mode == .frame
        let subjects = CinematicSubjects(boxes: boxes, chain: chain, framing: framing)
        var plan = CinematicPlan(views: [])
        plan.skipRepeats = attention
        if attention || director {
            plan.attention = CameraAttention(subjects: subjects)
            plan.weights = options.weights
            plan.referenceScene = options.directorStyle?.prepare(boxes, framing: framing, adapt: options.sceneContext)
        }
        var favorite: SubjectKind?
        var endingKinds = Set<SubjectKind>()
        var visitedRegions: [CGRect] = []
        var detailRegions: [CGRect] = []
        let cameraLimit = max(fit.scale, fit.fitScale * maximumFitScale)
        // Keep the Fit-relative proposal independent of resolution. Spend
        // the extra range above 1.9× only while source pixels are available.
        let reserveLimit = max(1, 1.9 * fit.fitScale)
        let adaptive = options.adaptiveContext > 0 && options.protectionScope == .selected && mode == .frame
        // Context belongs to the establishing shot. Carrying it into a close-up can
        // force every individual stop back out to the same group framing.
        var detailOptions = options
        detailOptions.adaptiveContext = 0
        var details: ArraySlice<SubjectKind> = []
        var remaining = chain[...]
        while !details.isEmpty || !remaining.isEmpty {
            let isDetail = !details.isEmpty
            let kind = isDetail ? details.removeFirst() : remaining.removeFirst()
            let compositions: [SubjectComposition]
            let opening = adaptive && plan.views.isEmpty
            let shotOptions = adaptive && !opening ? detailOptions : options
            if kind.isCombination || opening {
                let selected = kind.isCombination ? subjects.groupRegions(kind)
                    : subjects.independentRegions(kind).map { SubjectComposition.Region(kind: kind, rect: $0) }
                compositions = SubjectFraming.composition(boxes, selected: selected, expandHeads: !kind.isCombination,
                    options: shotOptions, imageSize: fit.imageSize, framing: framing).map { [$0] } ?? []
            } else {
                let rects = subjects.independentRegions(kind)
                    .sorted { $0.midX == $1.midX ? $0.midY < $1.midY : $0.midX < $1.midX }
                compositions = rects.compactMap { rect in
                    SubjectFraming.composition(boxes, selected: [.init(kind: kind, rect: rect)], expandHeads: true,
                                               options: shotOptions, imageSize: fit.imageSize, framing: framing)
                }
            }
            for var composition in compositions {
                let visited = isDetail ? detailRegions : visitedRegions
                if composition.objects.contains(where: { rect in visited.contains { $0.intersects(rect) } }) { continue }
                // Apply the profile's native-pixel ceiling only after estimating
                // useful zoom. Otherwise it changes the curve even below the ceiling.
                let adaptiveZoom = mode == .frame && (attention || director)
                let ceiling = max(fit.fitScale, composition.maxZoom)
                composition.maxZoom = adaptiveZoom ? cameraLimit : min(composition.maxZoom, cameraLimit)
                let multiple = opening && !kind.isCombination && composition.objects.count > 1
                let detail = emphasize && !kind.isCombination && !multiple
                let framingSize = detail ? 1 : size
                // Keep the profile's protected area in frame even at partial strength.
                if mode == .frame { composition.panOverflow = .fit }
                let suggested = composition.resolve(fit, autoZoom: mode == .frame, size: framingSize).transform
                let target: ViewTransform
                var scaleGoal = suggested.scale
                if adaptiveZoom, suggested.scale > 1.9 * fit.fitScale {
                    // Keep ordinary zoom intact. When a small subject is still
                    // gaining readable detail, defer compression up to 3× Fit.
                    let ratio = suggested.scale / fit.fitScale
                    let gain = composition.objects.reduce(0.0) { best, rect in
                        let base = CameraAttention.fitDetail(rect, in: fit)
                        return max(best, min(1, base * min(3, ratio)) - min(1, base * 1.9))
                    }
                    let knee = 1.9 + 1.1 * min(1, gain / 0.3)
                    let excess = max(0, ratio - knee)
                    scaleGoal = fit.fitScale * (ratio - excess + excess / (1 + excess))
                }
                if adaptiveZoom { scaleGoal = min(scaleGoal, ceiling, reserveLimit) }
                if intensity < 1 || scaleGoal < suggested.scale {
                    let strength = detail ? 1 - (1 - intensity) * (1 - intensity) : intensity
                    let blendedScale = scale(from: fit.scale, to: scaleGoal, fraction: strength)
                    let center = CGPoint(x: fit.center.x + (suggested.center.x - fit.center.x) * strength,
                                         y: fit.center.y + (suggested.center.y - fit.center.y) * strength)
                    target = composition.resolve(fit.withMode(.actual(blendedScale)), autoZoom: false,
                                                 size: framingSize, preferredCenter: center).transform
                } else {
                    target = suggested
                }
                let previous = plan.views.last ?? fit
                let changed = abs(log(target.scale / previous.scale)) > 1e-8
                    || hypot(target.center.x - previous.center.x, target.center.y - previous.center.y) > 1e-8
                if isDetail, let overview = plan.views.first {
                    // A close-up should reveal detail, not just nudge the group framing.
                    guard target.scale >= overview.scale * 1.15 else { continue }
                }
                guard (changed || plan.views.isEmpty), !plan.views.contains(target) else { continue }
                // Reserve the last slot for a recognized subject when the chain
                // starts with several anonymous foreground patches.
                if plan.views.count == 3, endingKinds.isEmpty, !subjects.preferredEnding(kind) { continue }
                if multiple {
                    plan.opensWithGroup = true
                    plan.ambiguous = true
                    details = [kind]
                } else if plan.views.isEmpty && kind.isCombination {
                    // Only visit members the profile also allows as standalone subjects.
                    // Stable sorting preserves chain order for equal weights.
                    plan.opensWithGroup = true
                    let members = kind.parts
                    let eligible = members.filter { !subjects.independentRegions($0).isEmpty }
                    details = remaining.filter { eligible.contains($0) }.sorted {
                        (options.weights[$0] ?? 1) > (options.weights[$1] ?? 1)
                    }[...]
                    if let top = details.first {
                        favorite = top
                        let weight = options.weights[top] ?? 1
                        plan.ambiguous = eligible.contains { $0 != top && (options.weights[$0] ?? 1) >= weight }
                    }
                    remaining.removeAll { members.contains($0) }
                }
                if isDetail, kind == favorite, plan.primary == nil {
                    // At reduced intensity the subject might still be off screen.
                    let rect = composition.objects[0]
                    let point = CGPoint(x: rect.midX * fit.imageSize.width, y: rect.midY * fit.imageSize.height)
                    if target.visibleRect.contains(point) {
                        plan.primary = target
                        if compositions.count > 1 { plan.ambiguous = true }
                    }
                }
                // The profile's leading subject or group owns the resting frame.
                // Equally weighted stand-alone members can give it different legitimate endings.
                if endingKinds.isEmpty, subjects.preferredEnding(kind) {
                    endingKinds.insert(kind)
                    if plan.views.isEmpty, kind.isCombination, let top = details.first {
                        let weight = options.weights[top] ?? 1
                        endingKinds.formUnion(details.filter { (options.weights[$0] ?? 1) == weight })
                    }
                }
                let preferred = endingKinds.contains(kind)
                func registerEnding(_ view: ViewTransform, limit: Double) {
                    guard preferred else { return }
                    plan.preferredEndings.append(view)
                    if adaptiveZoom, intensity == 1, emphasize, let attention = plan.attention,
                       let closer = plan.closerEnding(view, composition: composition, attention: attention,
                                                      limit: min(1, ceiling, limit)) {
                        plan.closerEndings.append((view, closer))
                        plan.subjectsByView.append((closer, kind))
                    }
                }
                // Keep an already framed overview as a possible endpoint.
                if director, mode == .frame, plan.alternatives.count < 2, target.scale > fit.scale * 1.15 {
                    // A second crop of this group, still subject to the same protection
                    // and camera limits, can bridge the overview and the closest shot.
                    let scale = max(fit.scale, target.scale * 0.82)
                    let wider = composition.resolve(fit.withMode(.actual(scale)), autoZoom: false,
                        size: framingSize, preferredCenter: target.center).transform
                    if CinematicPlan.distance(wider, fit) >= 0.10 {
                        plan.alternatives.append(wider)
                        plan.subjectsByView.append((wider, kind))
                        registerEnding(wider, limit: target.scale)
                    }
                }
                let view = changed ? target : fit
                plan.views.append(view)
                if plan.attention != nil { plan.subjectsByView.append((view, kind)) }
                registerEnding(view, limit: cameraLimit)
                if plan.views.count == 4 { return plan }
                if isDetail { detailRegions.append(contentsOf: composition.objects) }
                else { visitedRegions.append(contentsOf: composition.objects) }
            }
        }
        return plan
    }
}
