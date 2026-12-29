import Foundation

/// Rank candidate storyboards, never intermediate animation frames.
/// Spatial features come from the profile's cached boxes. Without a skeleton,
/// ownership and hand contact are unknown and contribute zero to score differences.
struct CinemaDirector {
    let attention: CameraAttention
    let views: [ViewTransform]
    let frames: [CameraAttention.Sample]
    let pair: (Int, Int, Double, CGRect)?
    let zoomValues: [Double]
    let resting: [Double]
    var transitions: [Int: Double] = [:]

    init(attention: CameraAttention, views: [ViewTransform], weights: [SubjectKind: Double] = [:]) {
        self.attention = attention
        self.views = views
        let samples = views.map(attention.sample)
        frames = samples
        // Score the resting composition once per candidate. Reward a readable
        // neighbour, without letting a crowd win by sheer detection count.
        let subjects = attention.targets
        let peak = max(1, subjects.map { weights[$0.kind] ?? 1 }.max() ?? 1)
        let contextual = !attention.rear.isEmpty || subjects.contains { $0.face || (weights[$0.kind] ?? 1) != 1 }
        resting = samples.map { frame in
            guard contextual else { return 0 }
            var best = 0.0, second = 0.0, rear = 0.0, face = 0.0
            for i in subjects.indices {
                let target = subjects[i]
                let quality = frame.detail[i] * (0.5 + 0.5 * frame.centrality[i])
                let value = quality * (weights[target.kind] ?? 1) / peak
                second = max(second, min(best, value))
                best = max(best, value)
                if target.face { face = max(face, quality) }
                if attention.rear.contains(target.kind) { rear = max(rear, quality) }
            }
            return 0.10 * best + 0.06 * second + 0.05 * face + rear * (0.24 - 0.10 * face)
        }
        let baseline = attention.targets.map { CameraAttention.fitDetail($0.rect, in: views[0]) }
        zoomValues = zip(views, samples).map { view, sample in
            let gain = baseline.indices.reduce(0.0) { max($0, sample.detail[$1] - baseline[$1]) }
            return CameraAttention.zoomValue(gain: gain, ratio: view.scale / view.fitScale)
        }
        let image = views[0].imageSize
        let targets = attention.targets
        let boxes = targets.map {
            CGRect(x: $0.rect.minX * image.width, y: $0.rect.minY * image.height,
                   width: $0.rect.width * image.width, height: $0.rect.height * image.height)
        }
        let sizes = boxes.map { sqrt($0.width * $0.height) }
        let largest = sizes.max() ?? 1
        var best: (Int, Int, Double, CGRect)?
        for a in boxes.indices {
            for b in boxes.indices where b > a {
                let x = boxes[a], y = boxes[b]
                let d = hypot(x.midX - y.midX, x.midY - y.midY) / (sizes[a] + sizes[b])
                let weight = 0.45 * exp(-d) + 0.3 * sqrt(sizes[a] * sizes[b]) / largest
                    + (targets[a].face || targets[b].face ? 0.15 : 0)
                if weight > best?.2 ?? 0 {
                    let rect = x.union(y)
                    best = (a, b, weight, rect.insetBy(dx: -0.14 * rect.width, dy: -0.14 * rect.height))
                }
            }
        }
        pair = best
    }

    static func overlap(_ a: CGRect, _ b: CGRect) -> Double {
        let r = a.intersection(b)
        guard !r.isEmpty else { return 0 }
        let area = r.width * r.height
        return area / (a.width * a.height + b.width * b.height - area)
    }

    struct Rating {
        var length = 0.0, jump = 0.0, risk = 0.0, transition = 0.0, value = 0.0
        var seen: [Double], visible: [Double]
    }

    mutating func rate(_ path: [Int]) -> Rating {
        let targets = attention.targets
        var r = Rating(seen: frames[0].detail, visible: Array(repeating: 0, count: targets.count))
        var early = 0.0, face = 0.0, repeated = 0.0, gains = 0.0, turn = 0.0
        var zoom = 0.0, lastZoom = 0.0, similarity = 0.0, together = 0.0, match = 0.0
        var prev = 0
        let count = Double(path.count)
        for (position, id) in path.enumerated() {
            let a = views[prev], b = views[id], f = frames[id]
            let distance = CinematicPlan.distance(a, b)
            r.length += distance
            r.jump = max(r.jump, distance)
            r.risk += f.risk / count
            let key = prev * views.count + id
            if transitions[key] == nil {
                var risk = 0.0
                for t in [0.25, 0.5, 0.75] {
                    let v = CinematicPath.transform(from: a, to: b, fraction: t)
                    risk = max(risk, attention.sample(v).risk)
                }
                transitions[key] = risk
            }
            r.transition = max(r.transition, transitions[key] ?? 0)
            let delta = log(b.scale / a.scale)
            if delta * lastZoom < -0.015 { turn = 1 }
            lastZoom = delta
            zoom += zoomValues[id] / count
            similarity = max(similarity, Self.overlap(a.visibleRect, b.visibleRect))
            var gain = 0.0
            for j in targets.indices {
                let improvement = f.detail[j] - r.seen[j]
                if position == 0 && targets[j].face { face = max(face, improvement) }
                gain = max(gain, improvement)
                r.seen[j] = max(r.seen[j], f.detail[j])
                r.visible[j] = max(r.visible[j], f.visibility[j])
            }
            if let (i, j, weight, rect) = pair {
                together = max(together, weight * min(f.detail[i], f.detail[j]))
                let share = min(f.visibility[i], f.visibility[j])
                match = max(match, Self.overlap(b.visibleRect, rect) * share / (1 + 0.22 * Double(position)))
            }
            early += r.seen.reduce(0, +) / Double(targets.count)
            if gain < 0.03 { repeated += 1 }
            gains += gain
            prev = id
        }
        let coverage = r.seen.reduce(0, +) / Double(targets.count)
        // Frozen pairwise ridge fit, rounded. Box clipping approximates joint risk.
        // The zero-weight single-shot flag and unavailable graph terms are omitted.
        r.value = (1.186291 * early - 0.011443 * repeated - 0.236211 * gains) / count
        r.value += 0.049610 * face - 0.033160 * turn - 0.060097 * count
        r.value -= 0.063261 * r.length + 0.220204 * r.jump + 0.122779 * r.risk
        r.value += 0.221978 * coverage - 0.024497 * r.transition - 0.015556 * together
        // Replace the original absolute-scale feature with bounded Fit-relative utility.
        r.value += 0.034259 * zoom - 0.038741 * match - 0.006249 * similarity
        // Gradually favour the main composition. Earlier views still compete
        // on newly exposed detail and travel cost.
        for (index, id) in path.enumerated() {
            let progress = Double(index + 1) / count
            r.value += resting[id] * progress * progress / count
        }
        r.value += resting[prev]
        return r
    }

    mutating func choose(original: [Int], limit: Int, automaticEndings: Set<Int>?, group: Int?,
                         variation: Int, skipRepeats: Bool) -> [ViewTransform] {
        let reference = rate(original)
        let last = original.last!
        let automatic = automaticEndings != nil
        let endings = automaticEndings?.union([last]) ?? [last]
        var choices: [([Int], Double)] = [(original, reference.value + 0.015)]
        func visit(_ path: [Int], _ used: Int, _ director: inout CinemaDirector) {
            if let end = path.last, endings.contains(end), path != original,
               skipRepeats || path.count >= original.count {
                let score = director.rate(path)
                // An automatic ending can move a close-up from mid-route to the end.
                // Keep visibility on the route, and bound extra travel on a new ending.
                let allowance = automatic && end != last ? 0.15 : 0.0
                if score.length <= reference.length + allowance + 1e-7,
                   score.jump <= reference.jump + allowance + 1e-7,
                   score.risk <= reference.risk + 1e-7, score.transition <= reference.transition + 1e-7,
                   score.seen.indices.allSatisfy({ score.seen[$0] >= reference.seen[$0] - 1e-7
                        && score.visible[$0] >= reference.visible[$0] - 1e-7 }) {
                    choices.append((path, score.value))
                }
            }
            guard path.count < limit, automatic || path.last != last else { return }
            for id in 1..<director.views.count where used & (1 << id) == 0 {
                if path.isEmpty, let group, id != group, limit > 1 { continue }
                let d = CinematicPlan.distance(director.views[path.last ?? 0], director.views[id])
                if d < 0.10 && (automatic || id != last) { continue }
                if d < 1e-8 { continue }
                visit(path + [id], used | (1 << id), &director)
            }
        }
        visit([], 0, &self)
        choices.sort { $0.1 > $1.1 }
        let top = choices[0].1
        var shortlist = [[Int]]()
        for (path, value) in choices where value >= top - 0.12 {
            if shortlist.contains(where: { other in
                path.count == other.count && zip(path, other).allSatisfy { CinematicPlan.distance(views[$0], views[$1]) < 0.09 }
            }) { continue }
            shortlist.append(path)
            if shortlist.count == 5 { break }
        }
        if automatic, shortlist.count > 1,
           let next = shortlist.firstIndex(where: { $0.last != shortlist[0].last }) {
            shortlist.swapAt(1, next)
        }
        return shortlist[max(0, variation) % shortlist.count].map { views[$0] }
    }
}

/// Pick a path through ordered candidate crops. Each row starts with the
/// single-photo director's preferred target. A missing row breaks continuity.
/// A tag supports a visual match but never establishes subject identity.
package enum SequenceDirector {
    package struct Shot: Sendable {
        let targets: [CGRect]
        let motif: String

        package init(targets: [CGRect], motif: String) {
            self.targets = Array(targets.prefix(4))
            self.motif = motif
        }
    }

    /// Dynamic programming keeps one predecessor per candidate instead of
    /// enumerating complete paths. Equal costs preserve detector order.
    package static func route(_ shots: [Shot]) -> [Int] {
        var path = Array(repeating: 0, count: shots.count)
        var parents = [SIMD4<Int32>]()
        var previous = SIMD4<Double>.zero
        var end = 0
        for (i,shot) in shots.enumerated() {
            if Task.isCancelled { return [] }
            let prior = i > 0 ? shots[i-1] : nil
            var row = SIMD4<Int32>(repeating: Int32(end))
            var costs = SIMD4<Double>.zero
            end = 0
            for (k,b) in shot.targets.enumerated() {
                var best = Double.infinity
                if let prior, !prior.targets.isEmpty {
                    let continuity = prior.motif == shot.motif && !shot.motif.isEmpty ? 1.0 : 0.45
                    for (j,a) in prior.targets.enumerated() {
                        let distance = hypot(a.midX-b.midX, a.midY-b.midY)
                        let scale = abs(log2(max(0.001,a.width*a.height) / max(0.001,b.width*b.height)))
                        let cost = previous[j] + continuity * (distance + 0.055*scale)
                        if cost < best { best = cost; row[k] = Int32(j) }
                    }
                }
                costs[k] = (best.isFinite ? best : 0) + 0.14*Double(k)
                if costs[k] < costs[end] { end = k }
            }
            parents.append(row)
            previous = costs
        }
        for i in shots.indices.reversed() {
            path[i] = end
            end = Int(parents[i][end])
        }
        return path
    }
}
