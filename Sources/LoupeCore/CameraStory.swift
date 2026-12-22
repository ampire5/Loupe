import Foundation

/// Each scored photo casts at most one vote. No detections, file names or images are retained.
package struct CameraSet: Equatable, Sendable {
    package init() {}
    var counts = [String:Int]()
    var total = 0

    package func prevalence(of label: String) -> CameraAction.Prevalence {
        guard total >= 6, let count = counts[label], count > 0 else { return .unknown }
        let share = Double(count)/Double(total)
        return share >= 0.5 ? .recurring : share <= 0.2 ? .rare : .occasional
    }

    mutating func record(_ label: String) {
        counts[label, default:0] += 1
        total += 1
    }

    // Stream the indexed folder in file order on a separate read-only connection.
    // A cancelled visit never publishes a partial histogram.
    @concurrent static func read(path: String, seed: Int64, rules: [CameraAction.Rule]) async throws -> Self {
        guard !rules.isEmpty else { return Self() }
        try Task.checkCancellation()
        let db = try SQLiteConnection(path:path,pragmas:[],readOnly:true)
        var result = Self()
        var last: Int64?
        var best: (label:String, score:Double)?
        let labels = rules.map { SQLiteValue.text($0.label) }
        let marks = labels.map { _ in "?" }.joined(separator:",")
        try db.query("""
            SELECT f.id,s.label,s.provider,s.score
            FROM files f CROSS JOIN library_scores s ON s.file_id=f.id
            WHERE f.folder=(SELECT folder FROM files WHERE id=?)
              AND s.score>=0.5 AND s.label IN (\(marks))
            ORDER BY f.name
            """, [.int(seed)] + labels) { row in
            try Task.checkCancellation()
            let id = row.int(0)
            if last != id {
                if let best { result.record(best.label) }
                last = id
                best = nil
            }
            let label = row.text(1), provider = row.text(2), score = row.double(3)
            guard let rule = rules.first(where: { $0.label == label && $0.provider == provider }),
                  score >= rule.threshold, score <= 1 else { return }
            if score > (best?.score ?? 0) || (score == best?.score && label < (best?.label ?? "")) {
                best = (label,score)
            }
        }
        if let best { result.record(best.label) }
        return result
    }
}

extension ThumbnailStore {
    package func cameraSet(_ url: URL, stamp: FileStamp) async -> CameraSet? {
        let rules = await CameraAction.rules.value
        guard !Task.isCancelled, !rules.isEmpty, listed[url] == stamp, !provisional.contains(url),
              let id = ids[url], let path = database()?.subjectIndex.db.path else { return nil }
        let result = try? await CameraSet.read(path:path,seed:id,rules:rules)
        guard ids[url] == id, listed[url] == stamp, database()?.subjectIndex.db.path == path else { return nil }
        return result
    }
}

extension CameraAction {
    enum Grammar: String, Sendable {
        case dialogue, exchange, parallel, progression, cadence, accent, observation

        var styles: [MontageEdit.SequenceStyle] {
            switch self {
            case .dialogue: [.response,.reveal,.gather]
            case .exchange: [.trace,.response,.reveal]
            case .parallel: [.parallel,.gather,.trace]
            case .progression: [.trace,.parallel,.response]
            case .cadence: [.gather,.trace,.feint]
            case .accent: [.feint,.response,.reveal]
            case .observation: [.reveal,.gather,.trace]
            }
        }
    }

    enum Stage: String, Sendable { case single, opening, development, resolution, contrast }
    package enum Prevalence: String, Sendable { case unknown, recurring, occasional, rare }

    /// Neighbors only modulate a cue already present on this image. Missing scores are unknown.
    package func contextualized(before: [String?], after: [String?], set: CameraSet, index: Int) -> Self {
        var cue = self
        let left = before.first ?? nil, right = after.first ?? nil
        let sameLeft = left == label, sameRight = right == label
        let support = (before + after).filter { $0 == label }.count
        let count = set.counts[label,default:0]
        cue.support = support
        cue.samples = set.total
        cue.occurrences = count
        cue.prevalence = set.prevalence(of:label)
        let turn = index % 3
        if sameLeft && sameRight { cue.stage = .development }
        else if sameRight && (left != nil || before.isEmpty) { cue.stage = .opening }
        else if sameLeft && (right != nil || after.isEmpty) { cue.stage = .resolution }
        else if let left, left == right && left != label { cue.stage = .contrast }
        var motion = 1.0, pause = 1.0, size = 1.0
        switch cue.stage {
        case .opening: size = 0.91; motion = 0.95
        case .development: motion = 1.06; pause = 0.95
        case .resolution: motion = 0.94; pause = 1.12
        case .contrast: size = 0.95; pause = 1.09
        case .single: break
        }
        if cue.prevalence == .recurring || support >= 3 {
            cue.variation = turn
            motion *= [0.96,1.04,1][turn]
            size *= [0.95,1.03,1][turn]
        } else if cue.prevalence == .rare && count > 0 {
            pause *= 1.06
        }
        cue.speed = min(1.35,max(0.75,speed * motion))
        cue.dwell = min(1.4,max(0.75,dwell * pause))
        cue.scale = min(1.3,max(0.75,scale * size))
        return cue
    }

    package var preference: Double { confidence + min(0.06, Double(support)*0.015) }

    var opening: MontageEdit.Take {
        switch stage {
        case .opening: return .original
        case .resolution: return .reveal
        case .contrast: return .accent
        default: break
        }
        if variation == 1 { return .reveal }
        if variation == 2 && grammar != .dialogue && grammar != .observation { return .cascade }
        switch grammar {
        case .accent: return .accent
        case .observation: return .reveal
        case .parallel: return .cascade
        default: return .original
        }
    }

    func affinity(_ style: MontageEdit.SequenceStyle) -> Int {
        guard let grammar else { return 0 }
        let styles = grammar.styles
        let preferred: MontageEdit.SequenceStyle = switch stage {
        case .opening: .gather
        case .resolution: .reveal
        case .contrast: .response
        default: styles[variation]
        }
        return (style == preferred ? 10 : 0) + (styles.contains(style) ? 5 : 0)
    }
}
