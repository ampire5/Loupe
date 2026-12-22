import Foundation

extension CinematicPlan {
    package struct Timing: Sendable, Equatable {
        package var hold: Double
        package var travel: Double

        package init(hold: Double = 1, travel: Double = 1) {
            self.hold = hold
            self.travel = travel
        }
    }

    /// Evaluate only the selected itinerary. The resting frame competes for
    /// attention but playback never schedules a wait after it.
    package func timing(for stops: [ViewTransform], from start: ViewTransform,
                        style: CinematicStyle) -> [Timing] {
        var beats = baselineTiming(for: stops, from: start, style: style)
        guard !holdWeights.isEmpty, stops.count > 1 else { return beats }
        for i in stops.indices.dropLast() {
            guard let kind = subject(for: stops[i]), let multiplier = holdWeights[kind] else { continue }
            if beats.isEmpty { beats = Array(repeating: Timing(), count: stops.count) }
            beats[i].hold *= multiplier
        }
        return beats
    }

    private func baselineTiming(for stops: [ViewTransform], from start: ViewTransform, style: CinematicStyle) -> [Timing] {
        guard let attention, style == .director || skipRepeats, stops.count > 1 else { return [] }
        let targets = attention.targets
        let peak = max(1, targets.map { weights[$0.kind] ?? 1 }.max() ?? 1)
        var seen = attention.sample(start).detail
        var scores = [Double]()
        for (position, view) in stops.enumerated() {
            let parts = subjectsByView.first { $0.0 == view }?.1.parts
            let frame = attention.sample(view)
            let rearGain: Double
            if style == .director, !attention.rear.isEmpty {
                let face = targets.indices.contains { targets[$0].face && frame.detail[$0] > 0.5 }
                let progress = Double(position + 1) / Double(stops.count)
                rearGain = (face ? 0.12 : 0.24) * (0.5 + 0.5 * progress)
            } else { rearGain = 0 }
            var best = 0.0, second = 0.0
            for i in targets.indices {
                let target = targets[i]
                let gain = max(0, frame.detail[i] - seen[i])
                seen[i] = max(seen[i], frame.detail[i])
                if let parts, !parts.contains(target.kind) { continue }
                let priority = (weights[target.kind] ?? 1) / peak
                let center = exp(-3 * (pow(target.rect.midX - 0.5, 2) + pow(target.rect.midY - 0.5, 2)))
                let base = CameraAttention.fitDetail(target.rect, in: view)
                let zoom = CameraAttention.zoomValue(gain: min(gain, frame.detail[i] - base),
                                                     ratio: view.scale / view.fitScale)
                let context = attention.rear.contains(target.kind) ? rearGain : 0
                let value = frame.detail[i] * (context + 0.4 * priority + 0.2 * center + 0.25 * frame.centrality[i])
                    + 0.15 * gain + 0.16 * zoom
                second = max(second, min(best, value))
                best = max(best, value)
            }
            // A readable pair gets credit. Extra detections cannot win by count.
            let paired = style == .director && contextPair != nil && parts == contextPair?.parts
            let subject = best + (paired ? 0.5 : 0.25) * second
            if let referenceScene, let parts {
                let geometry = referenceScene.score(view)
                let frequency = referenceScene.frequency(of: parts) ?? geometry
                scores.append(0.65 * subject + 0.2 * geometry + 0.15 * frequency)
            } else {
                scores.append(subject)
            }
        }
        let mean = scores.reduce(0, +) / Double(scores.count)
        return scores.map { score in
            // Editorial heuristics, not measured shot lengths. Keep distance
            // dominant and avoid amplifying near ties on similar crops.
            let emphasis = min(1, max(-1, 3 * (score - mean)))
            return Timing(hold: 1 + 0.6 * emphasis, travel: 1 + 0.10 * emphasis)
        }
    }
}

extension DirectorScene {
    /// Weighted co-occurrence in the reference set. Categories can have aliases.
    /// Unknown categories supply no evidence about a group's rarity.
    func frequency(of parts: [SubjectKind]) -> Double? {
        var columns = Set<Int>()
        for part in parts {
            guard let index = style.kinds.firstIndex(where: { $0.contains(part.rawValue) }) else { return nil }
            guard columns.insert(11 + index).inserted else { return nil }
        }
        guard !columns.isEmpty else { return nil }
        var total = 0.0
        for i in style.rows.indices where columns.allSatisfy({ style.rows[i][$0] > 0 }) {
            total += weights[i]
        }
        return total
    }
}

extension CinematicPlan {
    /// Compare protected crops without requiring an already clipped person
    /// surrounding the selected detail to occupy the same fraction of the view.
    func closerEnding(_ view: ViewTransform, composition: SubjectComposition,
                      attention: CameraAttention, limit: Double) -> ViewTransform? {
        guard limit >= view.scale * 1.05 else { return nil }
        let initial = attention.sample(view)
        let reference = referenceScene?.score(view) ?? 0
        let context = composition.contextRegions.filter {
            FramingEvaluation.visibility(FramingEvaluation.project($0.rect, in: view)) >= 0.999
        }
        var protected = composition
        protected.protectedRegions += context
        var best: ViewTransform?
        var bestScore = 0.0
        for factor in [1.05, 1.10, 1.15, 1.25] {
            let scale = min(limit, factor * view.scale)
            let crop = protected.resolve(view.withMode(.actual(scale)), autoZoom: false,
                                         size: 1, preferredCenter: view.center).transform
            guard crop.scale >= view.scale * 1.04 else { break }
            let frame = attention.sample(crop)
            guard initial.visibility.indices.allSatisfy({ i in
                if frame.visibility[i] + 1e-6 >= initial.visibility[i] { return true }
                let target = attention.targets[i]
                return target.kind == .person && initial.visibility[i] < 0.999
                    && !composition.objects.contains(target.rect)
                    && composition.objects.contains(where: { target.rect.contains($0) })
            }) else { continue }
            let gain = composition.objects.reduce(0.0) { result, rect in
                // A resting close-up can benefit from detail beyond the
                // 20% legibility threshold used for passing shots.
                let base = CameraAttention.fitDetail(rect, in: view, threshold: 0.35)
                return max(result, min(1, base * crop.scale / view.fitScale) - min(1, base * view.scale / view.fitScale))
            }
            let styleGain = (referenceScene?.score(crop) ?? 0) - reference
            let score = gain + styleGain - 0.08 * (crop.scale / view.scale - 1)
            if score > bestScore {
                best = crop
                bestScore = score
            }
            if scale == limit { break }
        }
        return best
    }
}
