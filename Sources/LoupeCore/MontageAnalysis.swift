import CoreGraphics
import Foundation

extension MontageEdit {
    /// Converts profile framing and detections into a compact collection of potential plans.
    /// Nearby configured subjects describe a possible shared composition. Their proximity alone
    /// does not establish an action or any other relationship.
    package static func analyze(boxes: SubjectBoxes, plans: [CGRect], options: CompositionOptions,
                                pose: Bool, aspect: CGFloat? = nil,
                                framing: DetectorFraming = SubjectFraming.detector) -> Scene {
        func valid(_ rect: CGRect) -> CGRect? { SubjectFraming.validRect(rect) }
        let paired = boxes.pairedForFraming(framing)
        let hits = montageHits(paired.detections, score: framing.score)
        let suppressed = hits.filter { framing.heads.contains($0.kind) && framing.panelReserve.contains($0.kind) }
            .map(\.rect)
        func deferred(_ rect: CGRect) -> Bool {
            suppressed.contains {
                hypot($0.midX - rect.midX, $0.midY - rect.midY) < max(0.018, min($0.width, $0.height) * 0.37)
            }
        }
        let heads = (boxes.faces + hits.filter { framing.heads.contains($0.kind) }.map(\.rect))
            .compactMap(valid).filter { !deferred($0) }
        let rear = hits.filter { framing.directorRear.contains($0.kind) }.compactMap { valid($0.rect) }
        func near(_ a: CGRect, _ b: CGRect) -> Bool {
            hypot(a.midX - b.midX, a.midY - b.midY) < max(0.055, 0.26 * min(a.width, a.height))
        }

        let handBoxes = hits.filter { CinematicSubjects.handDetail($0.kind) }.map(\.rect)
        let wristPoints: [CGPoint] = pose ? (boxes.poses ?? []).prefix(10).flatMap { person in
            [6,7].compactMap { person[$0] }
        } : []
        var scene = Scene()
        scene.emphasis = options.emphasis
        scene.handBoxes = handBoxes
        scene.wrists = wristPoints
        scene.contextual = options.sceneContext
        scene.paired = hits.filter { framing.pairedKinds.contains($0.kind) }.map(\.rect)
        // An explicitly detected subregion can be inspected separately.
        // Keep one representative per parent, even when both halves have one.
        for parent in scene.paired.prefix(8) {
            if let chosen = hits.first(where: {
                framing.insetKinds.contains($0.kind) && parent.contains($0.rect)
                    && $0.rect.width * $0.rect.height < 0.15 * parent.width * parent.height
            }), !scene.insets.contains(chosen.rect) {
                scene.insets.append(chosen.rect)
            }
        }
        var candidates: [Interaction] = []
        var contactFrames = [CGRect]()
        let cues = options.actions.map(\.subject) + framing.directorContext.filter { kind in
            !options.actions.contains(where: { $0.matches(kind) })
        }
        for cue in cues.prefix(options.sceneContext ? 64 : 0) {
            let action = options.actions.first { $0.matches(cue) }
            let hold = options.holdWeights[cue] ?? 1
            let finish = options.finishWeights[cue] ?? 1
            let parts = cue.parts
            guard parts.contains(where: { !CinematicSubjects.handDetail($0) }) else { continue }
            func offer(_ bounds: CGRect, members: [CGRect], evidence: Double) {
                let action = action.flatMap { candidate in
                    candidate.members.allSatisfy { members.contains($0.rect) } ? candidate : nil
                }
                let margin = max(0.04,0.62/(action?.scale ?? 1)-0.5)
                let evidence = evidence * (1 + 1.5 * (action?.preference ?? 0))
                guard let frame = valid(bounds.insetBy(dx: -bounds.width * margin, dy: -bounds.height * margin))
                else { return }
                candidates.append(.init(name: cue.title, frame: frame, members: members.filter { !handBoxes.contains($0) },
                                        rank: evidence,
                                        finish: evidence * finish, hold: hold))
            }
            let first = hits.filter { $0.kind == parts[0] }.prefix(6)
            if parts.count == 1 {
                for hit in first where !deferred(hit.rect) {
                    if let action, action.members.first?.rect != hit.rect { continue }
                    offer(hit.rect, members: [hit.rect], evidence: hit.score)
                }
            } else if parts.count == 2 {
                let second = hits.filter { $0.kind == parts[1] }.prefix(6)
                for a in first {
                    for b in second where a.rect != b.rect {
                        guard let r = valid(a.rect), let s = valid(b.rect), !deferred(r), !deferred(s) else { continue }
                        let dx = max(0, max(r.minX, s.minX) - min(r.maxX, s.maxX))
                        let dy = max(0, max(r.minY, s.minY) - min(r.maxY, s.maxY))
                        let gap = hypot(dx, dy)
                        let pair = r.union(s)
                        let area = pair.width * pair.height
                        guard gap <= min(0.10, 0.32 * sqrt(area)), area < 0.62 else { continue }
                        offer(pair, members: [r, s], evidence: min(a.score, b.score) / (1 + gap * 6))
                    }
                }
            }
        }
        // Wrist proximity can support a configured subject. It is not an
        // independent stop or proof that a particular action is occurring.
        if options.sceneContext, !framing.contactKinds.isEmpty {
            let points = wristPoints + handBoxes.map { CGPoint(x:$0.midX,y:$0.midY) }
            for hit in hits where framing.contactKinds.contains(hit.kind) {
                let r = hit.rect
                guard let point = points.first(where: { r.insetBy(dx:-0.1*r.width,dy:-0.1*r.height).contains($0) }),
                      let frame = valid(r.union(CGRect(x:point.x-0.04,y:point.y-0.04,width:0.08,height:0.08))
                        .insetBy(dx:-0.12*r.width,dy:-0.12*r.height)) else { continue }
                contactFrames.append(frame)
                let score = hit.score * 0.80
                candidates.append(.init(name:hit.kind.title + " + nearby hand",frame:frame,
                                        members:[],rank:score,finish:score,hold:1))
            }
        }
        scene.interactions = Interaction.ranked(candidates)
        scene.action = options.actions.first { cue in
            guard let lead = scene.interactions.first else { return false }
            return lead.name == cue.subject.title && cue.members.allSatisfy { lead.members.contains($0.rect) }
        }
        scene.contact = scene.interactions.first { contactFrames.contains($0.frame) }?.frame
        if scene.interactions.isEmpty {
            scene.inspection = paired.inspectionRoute(framing).map(\.rect)
        }
        let joint = scene.interactions.first?.frame
        scene.members = scene.interactions.first?.members ?? []
        scene.linkNames = scene.interactions.first?.name ?? ""
        for hit in hits {
            guard let rect = valid(hit.rect) else { continue }
            if !handBoxes.contains(rect), framing.panelDetails.contains(hit.kind), scene.panelDetails.count < 8 {
                scene.panelDetails.append(rect)
            }
            if !handBoxes.contains(rect), framing.panelReserve.contains(hit.kind), scene.reserve.count < 6 { scene.reserve.append(rect) }
            scene.marks.append(.init(rect: rect, label: hit.kind.title + (deferred(rect) ? " ↓" : ""), confidence: hit.score))
        }
        for (label, regions) in [("Face", boxes.faces), ("Person", boxes.people),
                                 ("Object", boxes.objects), ("Attention", boxes.saliency)] {
            for rect in regions.prefix(12).compactMap(valid) {
                scene.marks.append(.init(rect: rect, label: label, confidence: -1))
            }
        }

        let people = (boxes.people + hits.filter { framing.panelPeople.contains($0.kind) }.map(\.rect))
            .prefix(64).compactMap(valid)
        let largest = people.map { $0.width * $0.height }.max() ?? 0
        let front = people.filter { $0.width * $0.height >= max(0.035, largest * 0.44) }
        func relevance(_ rect: CGRect) -> CGFloat {
            var score = rect.width * rect.height - 0.15 * hypot(rect.midX - 0.5, rect.midY - 0.5)
            if let joint, rect.contains(CGPoint(x: joint.midX, y: joint.midY)) { score += 0.45 }
            if heads.contains(where: { rect.contains(CGPoint(x: $0.midX, y: $0.midY)) && $0.height > rect.height * 0.085 }) {
                score += 0.18
            }
            return score
        }
        if var lead = front.max(by: { relevance($0) < relevance($1) }) {
            let partner = front.filter { rect in
                let shared = rect.intersection(lead)
                if shared.isNull {
                    let gap = max(lead.minX - rect.maxX, rect.minX - lead.maxX)
                    return gap < 0.20 && abs(lead.midY - rect.midY) < 0.15 && min(rect.height, lead.height) > 0.46
                        && min(rect.height, lead.height) > 0.78 * max(rect.height, lead.height)
                }
                let overlap = shared.width * shared.height / min(rect.width * rect.height, lead.width * lead.height)
                return overlap > 0.06 && overlap < 0.86 && rect.height > lead.height * 0.64
            }.max { relevance($0) < relevance($1) }
            if let partner { lead = lead.union(partner) }
            scene.body = valid(lead.insetBy(dx: -0.035 * lead.width, dy: -0.035 * lead.height))
        }

        let crowd = front.count < people.count && largest > 0.23
        func foreground(_ rect: CGRect) -> Bool {
            guard crowd, let body = scene.body else { return true }
            return body.insetBy(dx: 0.08 * body.width, dy: 0).contains(CGPoint(x: rect.midX, y: rect.midY))
                && rect.height > body.height * 0.073
        }
        func add(_ rect: CGRect, _ role: Role) {
            guard let region = valid(rect), scene.targets.count < 7 else { return }
            if role == .detail && scene.isIsolatedHand(region) { return }
            if role == .detail, !scene.insets.contains(region),
               scene.paired.contains(where: { $0 != region && $0.contains(region) }) { return }
            for target in scene.targets {
                let overlap = target.intersection(region)
                let area = overlap.isNull ? 0 : overlap.width * overlap.height
                if area > 0.65 * max(target.width * target.height, region.width * region.height)
                    || hypot(target.midX - region.midX, target.midY - region.midY) < 0.095 { return }
            }
            scene.targets.append(region)
            scene.roles.append(role)
        }
        for item in scene.interactions { add(item.frame, .link) }
        // A head and a nearby detail on the same subject make a portrait,
        // without asserting a detected interaction. Keep the parts as inserts.
        if options.sceneContext, joint == nil, let body = scene.body {
            let visibleHeads = heads.filter { body.contains($0) }
            if visibleHeads.count == 1, let head = visibleHeads.first {
                let nearby = scene.panelDetails.filter {
                    body.contains($0) && $0.midY > head.midY
                        && $0.minY - head.maxY < 0.24 * body.height
                        && abs($0.midX-head.midX) < 0.28 * body.width
                        && $0.intersection(head).isEmpty
                }
                if let part = nearby.min(by: { $0.midY < $1.midY }) {
                    let pair = head.union(part)
                    if pair.height < body.height * 0.72 {
                        add(pair.insetBy(dx:-0.06*pair.width,dy:-0.06*pair.height), .detail)
                    }
                }
            }
        }
        let blocked = hits.filter { framing.directorGroupOnly.contains($0.kind) }.map(\.rect)
        if joint == nil, let body = scene.body, crowd {
            if let face = heads.filter(foreground).max(by: { $0.height < $1.height }) {
                add(face.insetBy(dx: -0.34 * face.width, dy: -0.52 * face.height), .face)
            } else {
                add(CGRect(x: body.minX + 0.25 * body.width, y: body.minY + 0.04 * body.height,
                           width: 0.50 * body.width, height: 0.26 * body.height), .detail)
            }
            add(CGRect(x: body.minX + 0.22 * body.width, y: body.minY + 0.36 * body.height,
                       width: 0.56 * body.width, height: 0.25 * body.height), .detail)
        }
        for rect in scene.paired where foreground(rect) && joint == nil { add(rect, .detail) }
        for rect in plans.prefix(32) where !deferred(rect) && foreground(rect) {
            if scene.paired.contains(where: { $0.contains(rect) && $0 != rect }) { continue }
            let face = heads.contains { near(rect, $0) }
            if joint != nil && !face && (blocked.contains(where: { near(rect, $0) })
                || scene.interactions.contains(where: { $0.members.contains(where: { near(rect, $0) }) })) { continue }
            add(rect, face ? .face : rear.contains(where: { near(rect, $0) }) ? .reverse : .detail)
        }
        for face in heads.filter(foreground).prefix(4) {
            add(face.insetBy(dx: -0.22 * face.width, dy: -0.22 * face.height), .face)
        }
        if heads.isEmpty, let rect = rear.first { add(rect, .reverse) }
        for rect in boxes.objects.prefix(3) where foreground(rect) && rect.width * rect.height < 0.55 {
            add(rect, .detail)
        }
        if scene.targets.isEmpty {
            if let body = scene.body { add(body, .detail) }
            else if let attention = boxes.saliency.first { add(attention, .detail) }
            else if let fallback = suppressed.first { add(fallback, .face) }
        }
        // Keep nested details available to the camera even if a broader
        // region won the profile chain. Group-only members remain inserts.
        for rect in scene.panelDetails where foreground(rect) {
            if joint != nil && blocked.contains(rect) { continue }
            add(rect, .detail)
        }
        scene.semantic = scene.targets.first
        if pose, let poses = boxes.poses, !poses.isEmpty {
            applyPoses(poses, aspect: aspect ?? boxes.poseAspect ?? 1, to: &scene)
        }
        // Keep the action and its members for context and protection even when
        // the camera is following a different subject.
        switch scene.emphasis {
        case .wide:
            let ensemble = scene.body ?? scene.targets.reduce(CGRect.null) { $0.union($1) }
            let wide = ensemble.isEmpty || ensemble.width * ensemble.height < 0.24
                ? CGRect(x:0,y:0,width:1,height:1) : ensemble
            let others = scene.targets.filter { $0 != wide && [.face,.link].contains(scene.role($0)) }
            scene.roles = [.detail] + others.map { scene.role($0) }
            scene.targets = [wide] + others
            scene.semantic = wide
        case .detail:
            let details = scene.panelDetails.filter { foreground($0) && !blocked.contains($0) && !scene.isIsolatedHand($0) }
            let ordered = details + scene.targets.filter { !details.contains($0) }
            scene.roles = ordered.map { scene.role($0) }
            scene.targets = ordered
            scene.semantic = ordered.first
        case .contrast, .narrative: break
        }
        return scene
    }

    /// Whole-photo and per-person crops, including a supplemental detector, can return
    /// slightly different extents of the same class. Keep the best hit at each location.
    /// Distinct classes remain separate, including overlapping objects which form a group.
    static func montageHits(_ detections: [SubjectBoxes.Detection], score: Double) -> [SubjectBoxes.Detection] {
        let candidates = detections.filter { $0.score.isFinite && $0.score >= score }
            .sorted { $0.score > $1.score }.prefix(256)
        var retained = [SubjectBoxes.Detection]()
        for hit in candidates {
            guard let rect = SubjectFraming.validRect(hit.rect) else { continue }
            let area = rect.width * rect.height
            let duplicate = retained.contains { prior in
                guard prior.kind == hit.kind else { return false }
                let overlap = prior.rect.intersection(rect)
                guard !overlap.isNull, !overlap.isEmpty else { return false }
                let shared = overlap.width * overlap.height
                let previousArea = prior.rect.width * prior.rect.height
                let smaller = min(area, previousArea)
                let larger = max(area, previousArea)
                if shared / (area + previousArea - shared) >= 0.5 { return true }
                // A crop detector can tightly enclose an instance that the whole-photo
                // detector frames more broadly. Require comparable size and centres.
                let distance = hypot(prior.rect.midX - rect.midX, prior.rect.midY - rect.midY)
                return smaller / larger >= 0.35 && shared / smaller >= 0.92
                    && distance < 0.20 * sqrt(larger)
            }
            if !duplicate {
                retained.append(.init(kind: hit.kind, rect: rect, score: hit.score))
                if retained.count == 64 { break }
            }
        }
        return retained
    }

    /// A short explanation for the Collage page, from the same scene the planner consumes.
    /// These are priorities, not probabilities of an observed action.
    package static func analysisSummary(_ scene: Scene) -> String {
        var lines = [String]()
        if let cue = scene.action {
            lines.append(String(format:"%@ %.0f%% · scale %.2f× · speed %.2f× · dwell %.2f×",
                                cue.label, cue.confidence*100, cue.scale, cue.speed, cue.dwell))
            let genre = cue.grammar?.rawValue ?? "auto"
            lines.append("Grammar \(genre) · \(cue.stage.rawValue) · neighbors \(cue.support) · set \(cue.occurrences)/\(cue.samples) (\(cue.prevalence.rawValue))")
        }
        if scene.interactions.isEmpty {
            lines.append("No configured nearby group found.")
        } else {
            lines.append("Group priorities (scene · ending · hold weight)")
            for (index, group) in scene.interactions.enumerated() {
                lines.append(String(format: "%d. %@ — %.2f · %.2f · %.2f",
                                    index + 1, group.name, group.rank, group.finish, group.hold))
            }
            if let ending = scene.interactions.max(by: { $0.finish < $1.finish }) {
                lines.append("Highest ending priority: " + ending.name)
            }
        }
        lines.append("Plans: \(scene.targets.count) · extra details: \(scene.panelDetails.count) · reserve: \(scene.reserve.count)")
        lines.append("Accepted detector hits: \(scene.marks.filter { $0.confidence >= 0 }.count)")
        lines.append("Poses used: \(scene.skeletons.count)")
        return lines.joined(separator: "\n")
    }

    /// Rank poses against the detected foreground and retain at most one plausible partner.
    private static func applyPoses(_ input: [[Int: CGPoint]], aspect: CGFloat, to scene: inout Scene) {
        let aspect = max(0.05, aspect)
        let photo = CGRect(x: 0, y: 0, width: 1, height: 1)
        func span(_ points: [CGPoint], margin: CGFloat) -> CGRect {
            guard let x = points.map(\.x).min(), let y = points.map(\.y).min(),
                  let right = points.map(\.x).max(), let bottom = points.map(\.y).max() else { return .null }
            return CGRect(x: x, y: y, width: right - x, height: bottom - y)
                .insetBy(dx: -margin / aspect, dy: -margin).intersection(photo)
        }
        var candidates: [(nodes: [Int: CGPoint], bounds: CGRect, rank: CGFloat)] = []
        for nodes in input.prefix(10) {
            guard nodes.count >= 6, [1, 2, 3, 8, 9, 10].filter({ nodes[$0] != nil }).count >= 3 else { continue }
            let bounds = span(Array(nodes.values), margin: 0.03)
            let size = hypot(bounds.width * aspect, bounds.height)
            guard !bounds.isNull, size > 0.21 else { continue }
            var rank = size * (0.68 + CGFloat(nodes.count) / 35)
            if let body = scene.body, body.contains(CGPoint(x: bounds.midX, y: bounds.midY)) { rank *= 1.35 }
            candidates.append((nodes, bounds, rank))
        }
        candidates.sort { $0.rank > $1.rank }
        guard let lead = candidates.first else { return }
        let partner = candidates.dropFirst().first { pose in
            let distance = hypot((pose.bounds.midX - lead.bounds.midX) * aspect, pose.bounds.midY - lead.bounds.midY)
            return pose.rank > lead.rank * 0.51 && distance > 0.052 && distance < max(0.55, lead.rank * 0.98)
        }
        let skeletons = [lead.nodes] + (partner.map { [$0.nodes] } ?? [])
        let details = skeletons.flatMap { pose in [0, 1, 2, 3, 4, 5, 6, 7, 15, 16].compactMap { pose[$0] } }
        let core = skeletons.flatMap { pose in [0, 1, 2, 3, 8, 9, 10, 15, 16].compactMap { pose[$0] } }
        guard details.count >= 3, core.count >= 3 else { return }

        let outline = span(skeletons.flatMap { Array($0.values) }, margin: 0.058)
        let upper = span(details, margin: 0.068)
        var protected = upper.union(span(core, margin: 0.068))
        if let body = scene.body, body.minY < protected.minY, protected.minY - body.minY < 0.26 {
            protected = protected.union(CGRect(x: protected.midX, y: body.minY, width: 0.001, height: 0.001))
        }
        if partner == nil, let body = scene.body, body.height > protected.height * 1.3 {
            protected = protected.union(body.insetBy(dx: body.width * 0.12, dy: body.height * 0.18))
        }
        scene.skeletons = skeletons
        scene.body = scene.body.map { $0.union(outline) } ?? outline
        scene.poseCrop = protected
        let knees = skeletons.flatMap { pose in [11, 12].compactMap { pose[$0] } }
        scene.poseOverview = knees.isEmpty ? protected : protected.union(span(knees, margin: 0.035))
        if scene.linkNames.isEmpty {
            // Preserve the semantic target when known. Pose supplies a fallback and a protected overview.
            if scene.targets.isEmpty {
                scene.targets.append(partner == nil ? upper : span(core, margin: 0.04))
                scene.roles.append(.detail)
                scene.semantic = scene.targets.first
            }
        }
    }
}
