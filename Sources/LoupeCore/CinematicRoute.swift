import Foundation

public enum CinematicStyle: String, CaseIterable, Sendable {
    case subtle, cinematic, explore, director

    var limit: Int {
        switch self {
        case .subtle: 2
        case .cinematic, .director: 3
        case .explore: 4
        }
    }
}

public enum CinematicEnding: String, CaseIterable, Sendable {
    case automatic, subject, group, overview, original
}

/// The composition solver supplies up to four protected views in profile order.
/// Keep the destination separate so a shorter route can still arrive there.
package struct CinematicPlan: Sendable {
    package var action: CameraAction?
    package var views: [ViewTransform]
    var opensWithGroup: Bool
    var primary: ViewTransform?
    var ambiguous: Bool
    var attention: CameraAttention?
    var alternatives: [ViewTransform] = []
    var finalCrops: [FinalCrop] = []
    package func finalCrop(for view: ViewTransform) -> FinalCrop? {
        finalCrops.first { $0.base == view }
    }
    var closerEndings: [(ViewTransform, ViewTransform)] = []
    var preferredEndings: [ViewTransform] = []
    var weights: [SubjectKind: Double] = [:]
    var holdWeights: [SubjectKind: Double] = [:]
    var finishWeights: [SubjectKind: Double] = [:]
    var referenceScene: DirectorScene?
    var contextPair: SubjectKind?
    var subjectsByView: [(ViewTransform, SubjectKind)] = []
    package func subject(for view: ViewTransform) -> SubjectKind? {
        subjectsByView.first { $0.0 == view }?.1
    }
    var skipRepeats = true

    package init(views: [ViewTransform], opensWithGroup: Bool = false,
                 primary: ViewTransform? = nil, ambiguous: Bool = false) {
        self.views = views
        self.opensWithGroup = opensWithGroup
        self.primary = primary
        self.ambiguous = ambiguous
    }

    package func stops(from start: ViewTransform, style: CinematicStyle, ending: CinematicEnding,
                       maximumStops: Int, variation: Int = 0) -> [ViewTransform] {
        let route = defaultStops(from: start, style: style, ending: ending, maximumStops: maximumStops, variation: variation)
        guard !finishWeights.isEmpty, maximumStops > 0, ending != .original, ending != .overview else { return route }
        // Rank only eligible, protected shots. Keep the original ending on ties.
        let original = route.last ?? start
        func priority(_ view: ViewTransform) -> Double {
            subject(for: view).flatMap { finishWeights[$0] } ?? 1
        }
        var chosen = original
        for candidate in route + views where !Self.same(start, candidate) && priority(candidate) > priority(chosen) {
            chosen = candidate
        }
        guard priority(chosen) > priority(original) else { return route }
        var revised = route.filter { Self.distance($0, chosen) >= 0.08 && subject(for: $0) != subject(for: chosen) }
        if revised.count >= min(style.limit, maximumStops) { revised.removeLast() }
        return revised + [chosen]
    }

    private func defaultStops(from start: ViewTransform, style: CinematicStyle, ending: CinematicEnding,
                              maximumStops: Int, variation: Int) -> [ViewTransform] {
        guard let first = views.first, maximumStops > 0 else { return [] }
        let final: ViewTransform
        switch ending {
        case .automatic:
            let intended = style == .subtle || ambiguous ? first : primary ?? first
            final = preferredEndings.isEmpty || preferredEndings.contains(intended) ? intended
                : views.first(where: { preferredEndings.contains($0) }) ?? intended
        case .subject: final = primary ?? first
        case .group: final = first
        case .overview:
            var overview = start.withMode(.fit)
            overview.center = CGPoint(x: 0.5, y: 0.5)
            final = overview
        case .original: final = start
        }

        let limit = min(style.limit, maximumStops)
        var opening: [ViewTransform] = []
        if opensWithGroup, limit > 1, !Self.same(first, final), !Self.same(first, start) {
            opening.append(first)
        }
        // A group already visible at the start needs no repeat until the finish.
        // Subtle takes the direct path unless a group establishes the subject.
        let pool = views.prefix(4).enumerated().filter { index, view in
            !Self.same(view, start) && !Self.same(view, final) && !(opensWithGroup && index == 0)
        }
        var best = opening
        var bestScore = 0.0
        let origin = opening.last ?? start
        let direct = Self.distance(origin, final)
        func visit(_ path: [ViewTransform], used: Int, travel: Double, reward: Double) {
            guard path.count + 1 < limit else { return }
            let previous = path.last ?? start
            for (index, candidate) in pool where used & (1 << index) == 0 {
                let step = Self.distance(previous, candidate)
                let novelty = ([start, final] + path).map { Self.distance($0, candidate) }.min() ?? 0
                // Camera tuning in viewport widths and scale doublings. A tiny
                // change in framing cannot justify another pause or reversal.
                guard novelty >= 0.10 else { continue }
                let total = travel + step
                let detour = max(0, total + Self.distance(candidate, final) - direct)
                let value = reward + min(1, novelty * 3) / (1 + 0.15 * Double(index))
                var score = value - detour * (style == .explore ? 0.12 : 0.32)
                if style == .director, let action {
                    let wide = candidate.scale < final.scale
                    if action.stage == .opening && wide { score += 0.25 }
                    if action.stage == .resolution { score -= Double(path.count + 1) * 0.25 }
                    switch action.grammar {
                    case .dialogue, .parallel: score += wide ? 0.20 : -0.12
                    case .exchange, .progression: score += min(0.2,novelty)
                    case .observation: score -= detour * 0.24
                    case .accent: score -= Double(path.count + 1) * 0.18
                    case .cadence, nil: break
                    }
                }
                let next = path + [candidate]
                if score > bestScore {
                    best = next
                    bestScore = score
                }
                visit(next, used: used | (1 << index), travel: total, reward: value)
            }
        }
        if style != .subtle || Self.same(start, final) {
            visit(opening, used: 0, travel: 0, reward: 0)
        }
        if !Self.same(best.last ?? start, final) { best.append(final) }
        func finish(_ path: [ViewTransform]) -> [ViewTransform] {
            guard ending == .automatic, style != .subtle, maximumStops > 2,
                  let last = path.last, let closer = closerEndings.first(where: { $0.0 == last })?.1,
                  Self.distance(path.dropLast().last ?? start, closer) >= 0.10,
                  !path.dropLast().contains(where: { Self.distance($0, closer) < 0.08 }) else { return path }
            return path.dropLast() + [closer]
        }
        if style == .director, let attention, !best.isEmpty,
           start.viewSize.width > 0, start.viewSize.height > 0 {
            var candidates = [start] + best
            for candidate in views.prefix(4) + alternatives.prefix(2) {
                if !candidates.contains(where: { Self.distance($0, candidate) < 0.08 }) {
                    candidates.append(candidate)
                }
            }
            let group = opensWithGroup && !Self.same(start, first)
                ? candidates.firstIndex(where: { Self.same($0, first) }) : nil
            let endings = Set(candidates.indices.dropFirst().filter {
                preferredEndings.isEmpty || preferredEndings.contains(candidates[$0])
            })
            var director = CinemaDirector(attention: attention, views: candidates, weights: weights)
            return finish(director.choose(original: Array(1...best.count), limit: limit,
                                   automaticEndings: ending == .automatic ? endings : nil,
                                   group: group == best.count && ending != .automatic ? nil : group,
                                   variation: variation, skipRepeats: skipRepeats))
        }
        return finish(attention?.refine(start: start, stops: best, keepOpening: !opening.isEmpty) ?? best)
    }

    private static func same(_ a: ViewTransform, _ b: ViewTransform) -> Bool {
        distance(a, b) < 1e-8
    }

    static func pan(_ a: ViewTransform, _ b: ViewTransform) -> Double {
        let scale = min(a.scale, b.scale)
        return hypot((b.center.x - a.center.x) * a.imageSize.width / a.viewSize.width,
                     (b.center.y - a.center.y) * a.imageSize.height / a.viewSize.height) * scale
    }

    static func distance(_ a: ViewTransform, _ b: ViewTransform) -> Double {
        hypot(pan(a, b), log2(b.scale / a.scale))
    }
}

/// Compute timing and the optional pull-back once when a leg starts.
package struct CinematicMove {
    package private(set) var duration: Double
    let pullback: Double
    private var passage: Passage?

    private struct Passage {
        let middle: ViewTransform
        let split: Double
        let tangent: CGPoint
        let logScaleSlope: Double
    }

    /// Join aligned, overlapping pans into a single render-clock flight.
    /// The Hermite correction has zero displacement at all three planned
    /// views and the same nonzero velocity on both sides of the middle.
    package func continuing(from a: ViewTransform, through b: ViewTransform, to c: ViewTransform,
                            next: CinematicMove, interest: Double) -> Self? {
        guard duration > 0, next.duration > 0, pullback == 0, next.pullback == 0,
              a.visibleRect.intersects(b.visibleRect), b.visibleRect.intersects(c.visibleRect) else { return nil }
        let x = b.center.x - a.center.x, y = b.center.y - a.center.y
        let u = c.center.x - b.center.x, v = c.center.y - b.center.y
        let z = log(b.scale / a.scale), q = log(c.scale / b.scale)
        let w = a.imageSize.width * b.scale / a.viewSize.width
        let h = a.imageSize.height * b.scale / a.viewSize.height
        let dot = x * u * w * w + y * v * h * h
        let alignment = hypot(x * w, y * h) * hypot(u * w, v * h)
        // A zoom can carry motion through a point even when one pan is tiny.
        // Never bridge a visible reversal or a hard change of direction.
        guard dot >= 0, z * q >= -0.015,
              (alignment > 0 && dot >= 0.8 * alignment) || (z * q > 0 && alignment < 0.01) else { return nil }
        var joined = self
        joined.duration += next.duration
        let split = duration / joined.duration
        func slope(_ l: Double, _ r: Double) -> Double {
            guard l * r > 0 else { return 0 }
            return copysign(min(abs(l) / split, abs(r) / (1 - split)) * 0.55 / max(0.4, interest), l)
        }
        let tangent = CGPoint(x: slope(x, u), y: slope(y, v))
        let scaleSlope = slope(z, q)
        guard hypot(tangent.x * w, tangent.y * h) + abs(scaleSlope) > 0.01 else { return nil }
        joined.passage = Passage(middle: b, split: split, tangent: tangent, logScaleSlope: scaleSlope)
        return joined
    }

    package init(from: ViewTransform, to: ViewTransform, style: CinematicStyle,
                 baseMS: Int, final: Bool, intensity: Double, maximumFitScale: Double, travel: Double = 1) {
        let distance = CinematicPlan.distance(from, to)
        let pace: Double
        switch style {
        case .subtle: pace = 1.35
        case .cinematic, .director: pace = 1.15
        case .explore: pace = 1.25
        }
        let factor = (0.65 + min(0.7, distance)) * pace * (final ? 1.15 : 1)
        duration = min(6, Double(baseMS) / 1000 * factor * travel)
        // Ease out for a long crossing at high magnification. Respect a carried
        // zoom above the profile's camera limit and never widen beyond Fit.
        let pan = CinematicPlan.pan(from, to)
        let room = min(from.scale, to.scale) / from.fitScale - 1
        if style != .subtle, from.scale <= from.fitScale * maximumFitScale,
           pan > 0.75, room > 0 {
            pullback = min(room, min(0.45, (pan - 0.75) * 0.4) * intensity)
        } else {
            pullback = 0
        }
    }

    package func frame(from: ViewTransform, to: ViewTransform, fraction: Double) -> ViewTransform {
        if let p = passage, fraction > 0, fraction < 1 {
            let first = fraction < p.split
            let width = first ? p.split : 1 - p.split
            let t = first ? fraction / width : (fraction - p.split) / width
            let a = first ? from : p.middle, b = first ? p.middle : to
            if t == 0 { return a }
            let ease = t * t * (3 - 2 * t)
            let offset = width * t * (1 - t) * (first ? -t : 1 - t)
            let scale = log(a.scale) + log(b.scale / a.scale) * ease + p.logScaleSlope * offset
            var view = a.withMode(.actual(exp(scale)))
            view.center = CGPoint(x: a.center.x + (b.center.x - a.center.x) * ease + p.tangent.x * offset,
                                  y: a.center.y + (b.center.y - a.center.y) * ease + p.tangent.y * offset)
            return view.clamped
        }
        let base = CinematicPath.transform(from: from, to: to, fraction: fraction)
        guard pullback > 0, fraction > 0, fraction < 1 else { return base }
        let envelope = 4 * fraction * (1 - fraction)
        return base.withMode(.actual(base.scale / (1 + pullback * envelope * envelope))).clamped
    }
}

extension Config {
    package static let profileCameraKeys: Set<String> = [
        "smart-zoom", "cinematic-motion", "cinematic-style", "cinematic-ending", "cinematic-close-ups", "cinematic-attention",
        "cinematic-move-duration", "cinematic-pause-duration", "cinematic-max-zoom", "cinematic-final-crop", "cinematic-intensity"
    ]

    package var selectedCameraProfile: DetectorSetup.Mode? {
        detector ? detectorSetup.mode(detectorMode) : nil
    }

    /// Manual is a viewer state. Saving a profile while it is active preserves its preferred behavior.
    package var profileCameraValues: [String: String] {
        var values = [String: String]()
        for key in Self.profileCameraKeys {
            if key == "smart-zoom", smartZoomMode == .off { continue }
            values[key] = text(forKey: key)
        }
        return values
    }

    /// Always start from the unmodified folder configuration, including on profile changes.
    package func applyingProfileCamera(_ drafts: [String: [String: String]]) -> Config {
        guard let profile = selectedCameraProfile else { return self }
        var result = self
        for (key, value) in profile.camera.merging(drafts[profile.name] ?? [:], uniquingKeysWith: { _, new in new }) {
            guard Self.profileCameraKeys.contains(key), key != "smart-zoom" || smartZoomMode != .off else { continue }
            _ = result.set(key, value)
        }
        return result
    }
}
