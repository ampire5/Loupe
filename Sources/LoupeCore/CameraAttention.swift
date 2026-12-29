import Foundation

/// Refines an already legal route. No extra detection, no new zoom levels.
struct CameraAttention: Sendable {
    struct Target: Sendable {
        let rect: CGRect
        let kind: SubjectKind
        let face: Bool
    }
    let targets: [Target]
    let rear: Set<SubjectKind>

    init?(boxes: SubjectBoxes, framing: DetectorFraming, chain: [SubjectKind]) {
        self.init(subjects: CinematicSubjects(boxes: boxes, chain: chain, framing: framing))
    }

    init?(subjects: CinematicSubjects) {
        var result = [Target]()
        for kind in subjects.kinds {
            for rect in subjects.independentRegions(kind) {
                result.append(Target(rect: rect, kind: kind, face: kind == .face || subjects.framing.heads.contains(kind)))
                // For crowded scenes retain the complete original plan.
                if result.count > 64 { return nil }
            }
        }
        guard !result.isEmpty else { return nil }
        targets = result
        rear = subjects.framing.directorRear.intersection(result.map(\.kind))
    }

    // Use the same legibility threshold as sample(). The short side at Fit
    // estimates how much of the subject can become newly readable.
    static func fitDetail(_ rect: CGRect, in view: ViewTransform, threshold: Double = 0.2) -> Double {
        let side = min(rect.width * view.imageSize.width, rect.height * view.imageSize.height)
        return min(1, side * view.fitScale / max(1, view.viewSize.height) / threshold)
    }

    static func zoomValue(gain: Double, ratio: Double) -> Double {
        // A modest crop can unlock detail. Discount gains beyond 1.5× Fit
        // and charge for magnification even when detail has saturated.
        let excess = max(0, log2(ratio / 1.5))
        return min(1, max(0, gain) * 3) / (1 + 2 * excess) - min(1, excess)
    }

    struct Sample {
        var visibility = [Double]()
        var detail = [Double]()
        var centrality = [Double]()
        var risk = 0.0
    }

    func sample(_ view: ViewTransform) -> Sample {
        var result = Sample()
        for target in targets {
            let r = FramingEvaluation.project(target.rect, in: view)
            let share = FramingEvaluation.visibility(r)
            let side = min(r.width * view.viewSize.width / view.viewSize.height, r.height)
            result.visibility.append(share)
            result.detail.append(share * min(1, side / 0.2))
            result.centrality.append(exp(-3 * (pow(r.midX - 0.5, 2) + pow(r.midY - 0.5, 2))))
            result.risk += min(share, 1 - share)
        }
        return result
    }

    func refine(start: ViewTransform, stops: [ViewTransform], keepOpening: Bool) -> [ViewTransform] {
        guard (2...4).contains(stops.count), start.viewSize.height > 0, start.viewSize.width > 0 else { return stops }
        let views = [start] + stops
        let frames = views.map(sample)
        let original = Array(1...stops.count)
        var edges = [Int: Double]()
        func risk(_ a: Int, _ b: Int) -> Double {
            let key = a * views.count + b
            if let value = edges[key] { return value }
            var value = 0.0
            for t in [0.25, 0.5, 0.75] {
                let view = CinematicPath.transform(from: views[a], to: views[b], fraction: t)
                value = max(value, sample(view).risk)
            }
            edges[key] = value
            return value
        }
        struct Score {
            var length = 0.0, jump = 0.0, risk = 0.0, reward = 0.0
            var seen: [Double]
            var visible: [Double]
        }
        func evaluate(_ path: [Int]) -> Score {
            var score = Score(seen: frames[0].detail, visible: Array(repeating: 0, count: targets.count))
            var previous = 0
            for id in path {
                let frame = frames[id]
                let distance = CinematicPlan.distance(views[previous], views[id])
                score.length += distance
                score.jump = max(score.jump, distance)
                score.risk = max(score.risk, risk(previous, id))
                var gain = 0.0, face = 0.0
                for j in targets.indices {
                    let improvement = frame.detail[j] - score.seen[j]
                    if previous == 0 && targets[j].face { face = max(face, improvement * frame.centrality[j]) }
                    gain = max(gain, improvement)
                    score.seen[j] = max(score.seen[j], frame.detail[j])
                    score.visible[j] = max(score.visible[j], frame.visibility[j])
                }
                score.reward += score.seen.reduce(0,+) / Double(targets.count * path.count)
                score.reward += 0.15 * face - (gain < 0.03 ? 0.08 : 0) / Double(path.count)
                previous = id
            }
            score.reward -= 0.04 * score.length
            return score
        }
        let baseline = evaluate(original)
        var best = original
        var reward = baseline.reward
        let last = stops.count
        func visit(_ prefix: [Int], remaining: [Int]) {
            let path = prefix + [last]
            let score = evaluate(path)
            let improved = score.reward > reward + 0.001
            let shorter = path.count < best.count && abs(score.reward - reward) <= 0.001
            if improved || shorter, score.length > 1e-8, score.length <= baseline.length + 1e-8,
               score.jump <= baseline.jump + 1e-8, score.risk <= baseline.risk + 1e-8,
               targets.indices.allSatisfy({ score.seen[$0] + 1e-8 >= baseline.seen[$0]
                   && score.visible[$0] + 1e-8 >= baseline.visible[$0] }) {
                best = path
                reward = score.reward
            }
            for id in remaining { visit(prefix + [id], remaining: remaining.filter { $0 != id }) }
        }
        visit(keepOpening ? [1] : [], remaining: Array((keepOpening ? 2 : 1)..<last))
        return best.map { views[$0] }
    }
}
