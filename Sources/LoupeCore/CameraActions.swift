import Foundation

/// A catalog score has no position. Only matching detections
/// can turn it into a camera cue. The vocabulary stays in the local config.
package struct CameraAction: Equatable, Sendable {
    package struct Rule: Decodable, Sendable {
        let provider, label: String
        let subjects: [String]
        let threshold, scale, speed, dwell: Double
        var grammar: String? = nil
    }
    package let label: String
    package let subject: SubjectKind
    package let confidence: Double
    package var scale, speed, dwell: Double
    var grammar: Grammar?
    package var signalsAccent:Bool { grammar == .accent }
    var stage = Stage.single
    var prevalence = Prevalence.unknown
    var support = 0, variation = 0, samples = 0, occurrences = 0

    var members = [SubjectComposition.Region]()
    package var interactionBounds: CGRect? {
        let bounds = members.reduce(CGRect.null) { $0.union($1.rect) }
        return bounds.isEmpty ? nil : bounds
    }

    // One read shared by all windows, independent of any one visit's cancellation.
    static let rules = Task(priority: .utility) { @concurrent () -> [Rule] in
        let url = Config.directory.appendingPathComponent("camera-actions.json")
        guard let data = try? Data(contentsOf: url), data.count <= 65536,
              let rules = try? JSONDecoder().decode([Rule].self, from: data) else { return [] }
        return Array(rules.prefix(32))
    }

    static func cues(_ rule: Rule, score: Double) -> [Self] {
        guard (0.5...1).contains(rule.threshold), (rule.threshold...1).contains(score) else { return [] }
        func blend(_ value: Double) -> Double { 1 + (min(1.3,max(0.75,value))-1)*score }
        return rule.subjects.prefix(4).compactMap {
            guard let subject = SubjectKind(rawValue:$0), subject.parts.count <= 2, !CinematicSubjects.handDetail(subject) else { return nil }
            return Self(label:rule.label,subject:subject,confidence:score,scale:blend(rule.scale),
                        speed:blend(rule.speed),dwell:blend(rule.dwell),grammar:rule.grammar.flatMap(Grammar.init(rawValue:)))
        }
    }

    func matches(_ kind: SubjectKind) -> Bool {
        subject == kind || (kind.isCombination && Set(subject.parts) == Set(kind.parts))
    }

    func grounded(in boxes: SubjectBoxes, framing: DetectorFraming) -> Self? {
        let parts = subject.parts
        let objects = boxes.boxes(parts[0],framing:framing)
        if parts.count == 1 {
            // A global label cannot disambiguate instances. Several models
            // may have reported the same subject, so collapse overlapping hits.
            guard let a = objects.first, !a.isEmpty, objects.count <= 6,
                  objects.dropFirst().allSatisfy({ b in
                      let overlap = a.intersection(b)
                      return !overlap.isNull && overlap.width*overlap.height >= 0.55*min(a.width*a.height,b.width*b.height)
                  }) else { return nil }
            var result = self
            result.members = [.init(kind:parts[0],rect:a)]
            return result
        }
        let first = objects.prefix(6)
        let second = boxes.boxes(parts[1],framing:framing).prefix(6)
        var result = self
        var best = CGFloat.infinity
        for a in first where !a.isEmpty {
            for b in second where !b.isEmpty && a != b {
                let dx = max(0,max(a.minX,b.minX)-min(a.maxX,b.maxX))
                let dy = max(0,max(a.minY,b.minY)-min(a.maxY,b.maxY))
                let union = a.union(b), area = union.width*union.height
                let gap = hypot(dx,dy)
                guard area < 0.62, gap <= min(0.10,0.32*sqrt(area)) else { continue }
                // Two classifiers can label the same face differently.
                if parts.allSatisfy(framing.heads.contains) {
                    let overlap = a.intersection(b)
                    if !overlap.isNull && overlap.width*overlap.height > 0.5*min(a.width*a.height,b.width*b.height) { continue }
                }
                let distance = gap + hypot(a.midX-b.midX,a.midY-b.midY)
                guard distance < best else { continue }
                best = distance
                result.members = [.init(kind:parts[0],rect:a),.init(kind:parts[1],rect:b)]
            }
        }
        return result.members.isEmpty ? nil : result
    }

}

extension ZoomRules {
    package mutating func applyActions(_ candidates: [CameraAction], boxes: SubjectBoxes,
                                       framing: DetectorFraming = SubjectFraming.detector) {
        guard composition.sceneContext, !candidates.isEmpty else { return }
        let allowed = Set(chain.flatMap(\.parts))
        var matches = [CameraAction]()
        // Apply the cap after prioritizing confirmed groups. A group-only member
        // is not an independent stop unless the profile also lists it on its own.
        tiers: for grouped in [true,false] {
            for cue in candidates where cue.subject.isCombination == grouped {
                guard grouped ? cue.subject.parts.allSatisfy(allowed.contains) : chain.contains(cue.subject),
                      !matches.contains(where: { $0.matches(cue.subject) }),
                      let grounded = cue.grounded(in:boxes,framing:framing) else { continue }
                matches.append(grounded)
                if matches.count == 3 { break tiers }
            }
        }
        guard let lead = matches.first else { return }
        composition.actions = matches
        // The wide and detail profiles use actions as supporting context.
        // Preserve their explicit subject order and framing.
        if composition.emphasis == .wide || composition.emphasis == .detail { return }
        // Keep profile spellings (including reversed pairs) and protection rules.
        let promoted = matches.map { cue in chain.first(where:cue.matches) ?? cue.subject }
        chain = promoted + chain.filter { !promoted.contains($0) }
        subjectSize = min(1,max(0.2,subjectSize * lead.scale))
        // Only spend the remainder in margin when the size control saturates.
        if !lead.subject.isCombination {
            composition.margin = max(composition.margin,0.22)
        } else if subjectSize == 1 && lead.scale > 1 {
            composition.margin = max(0,(0.5 + composition.margin)/lead.scale - 0.5)
        }
    }
}

extension ThumbnailStore {
    /// Already registered catalog rows only. No file access or inference on a miss.
    package func cameraActions(_ files: [URL: FileStamp]) async -> [URL:[CameraAction]] {
        let rules = await CameraAction.rules.value
        return cameraActions(files, rules: rules)
    }

    func cameraActions(_ files: [URL:FileStamp], rules: [CameraAction.Rule]) -> [URL:[CameraAction]] {
        guard !Task.isCancelled, !rules.isEmpty, !files.isEmpty else { return [:] }
        var keys = [Int64:URL]()
        for (url, stamp) in files where listed[url] == stamp && !provisional.contains(url) {
            if let id = ids[url] { keys[id] = url }
        }
        guard !keys.isEmpty else { return [:] }
        return perform("camera actions") { db in
            var result = [URL:[CameraAction]]()
            let ids = keys.keys.map(SQLiteValue.int)
            let marks = ids.map { _ in "?" }.joined(separator:",")
            let labels = rules.map { SQLiteValue.text($0.label) }
            let names = labels.map { _ in "?" }.joined(separator:",")
            try db.subjectIndex.db.query("""
                SELECT file_id,provider,label,score FROM library_scores
                WHERE file_id IN (\(marks)) AND label IN (\(names)) AND score >= 0.5
                ORDER BY score DESC, label, provider
                """,ids+labels) { row in
                guard let url = keys[row.int(0)],
                      let rule = rules.first(where: { $0.provider == row.text(1) && $0.label == row.text(2) }) else { return }
                let cues = CameraAction.cues(rule,score:row.double(3))
                if !cues.isEmpty { result[url,default:[]] += cues }
            }
            return result
        } ?? [:]
    }
}
