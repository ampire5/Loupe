import Foundation

/// A private profile can carry anonymous framing examples without embedding images.
/// Each row contains a weight, ten geometric features, then capped counts per category.
struct DirectorStyle: Decodable, Equatable, Sendable {
    let kinds: [[String]]
    let scale: [Double]
    let rows: [[Double]]
    let ignore: [String]

    init?(_ text: String) {
        guard text.utf8.count <= 65536,
              let model = try? JSONDecoder().decode(Self.self, from: Data(text.utf8)),
              (1...16).contains(model.kinds.count), model.ignore.count <= 16,
              model.kinds.allSatisfy({ (1...8).contains($0.count) }),
              model.scale.count == 10, model.scale.allSatisfy({ (0.001...10).contains($0) }),
              (1...192).contains(model.rows.count), model.rows.allSatisfy({
                  $0.count == 11 + model.kinds.count && $0[0] > 0 && $0.allSatisfy { (0...10).contains($0) }
              }) else { return nil }
        self = model
    }

    func prepare(_ boxes: SubjectBoxes, framing: DetectorFraming, adapt: Bool) -> DirectorScene? {
        let objects = boxes.detections.filter {
            $0.score >= framing.score && !ignore.contains($0.kind.rawValue) && SubjectFraming.validRect($0.rect) != nil
        }
        guard !objects.isEmpty, objects.count <= 64 else { return nil }
        let sum = rows.reduce(0.0) { $0 + $1[0] }
        if !adapt {
            return DirectorScene(style: self, objects: objects, heads: framing.heads, weights: rows.map { $0[0] / sum })
        }
        let counts = kinds.map { names in Double(min(2, objects.filter { names.contains($0.kind.rawValue) }.count)) }
        let local = rows.map { row in
            let distance = zip(counts, row.dropFirst(11)).reduce(0.0) { $0 + pow($1.0 - $1.1, 2) }
            return row[0] * exp(-distance / 2)
        }
        let norm = local.reduce(0,+)
        guard norm > 0 else { return nil }
        let weights = rows.indices.map { 0.75 * rows[$0][0] / sum + 0.25 * local[$0] / norm }
        return DirectorScene(style: self, objects: objects, heads: framing.heads, weights: weights)
    }
}

struct DirectorScene: Equatable, Sendable {
    let style: DirectorStyle
    let objects: [SubjectBoxes.Detection]
    let heads: Set<SubjectKind>
    let weights: [Double]

    func score(_ view: ViewTransform) -> Double {
        let image = FramingEvaluation.project(CGRect(x: 0, y: 0, width: 1, height: 1), in: view)
        let window = image.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !window.isEmpty else { return 0 }
        var count = 0, edges = 0
        var largest = 0.0, features = [Double]()
        for object in objects {
            let rect = FramingEvaluation.project(object.rect, in: view).intersection(window)
            guard !rect.isEmpty else { continue }
            let size = sqrt(rect.width * rect.height / (window.width * window.height))
            guard size >= 0.01 else { continue }
            let left = (rect.minX - window.minX) / window.width
            let right = (window.maxX - rect.maxX) / window.width
            let top = (rect.minY - window.minY) / window.height
            let bottom = (window.maxY - rect.maxY) / window.height
            count += 1
            if min(left, right, top, bottom) < 0.015 { edges += 1 }
            if size > largest {
                largest = size
                features = [size, abs(left - right) / 2, (1 + top - bottom) / 2,
                            min(left, right), max(left, right), top, bottom, 0, 0, heads.contains(object.kind) ? 1 : 0]
            }
        }
        guard count > 0 else { return 0 }
        features[7] = Double(min(6, count))
        features[8] = Double(edges) / Double(count)
        var similarity = 0.0
        for i in style.rows.indices {
            let row = style.rows[i]
            var distance = 0.0
            for j in features.indices {
                let d = (features[j] - row[j + 1]) / style.scale[j]
                distance += d * d
            }
            similarity += weights[i] * exp(-distance / 8)
        }
        return similarity
    }
}

/// Weighted reference geometry. The training set folded left and right together,
/// so diagrams represent the nearest side, never a preferred direction.
package struct DirectorSummary: Equatable, Sendable {
    package let subject: CGRect
    package let faceShare: Double
    package let nearestSide: Double
    package let samples: Int
}

extension CompositionOptions {
    package var directorSummary: DirectorSummary? {
        guard let rows = directorStyle?.rows else { return nil }
        let total = rows.reduce(0.0) { $0 + $1[0] }
        func mean(_ index: Int) -> Double {
            min(1, rows.reduce(0.0) { $0 + $1[0] * $1[index] } / total)
        }
        let side = mean(4), top = mean(6)
        return DirectorSummary(subject: CGRect(x: side, y: top, width: max(0, 1 - side - mean(5)),
                                                height: max(0, 1 - top - mean(7))),
                               faceShare: mean(10), nearestSide: side, samples: rows.count)
    }
}
