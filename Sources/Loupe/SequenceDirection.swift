import Foundation
import LoupeCore
import LoupeRender

extension SequenceLabPlan {
    struct Motif: Equatable {
        var key:String
        var score:Int
        var close:Bool
        var interaction:Bool
    }

    // Only the current source can establish a relationship. A cue on
    // one object, even throughout a long sequence, is still a solo.
    enum DetailRole:Equatable {
        case original, joint, portrait, subject, detail
    }

    func detailRole(_ shot:Shot,key:String,target:CGRect) -> DetailRole {
        if target == shot.jointSubject { return .joint }
        if shot.standalone || max(target.width,target.height) >= 0.65 {
            return .original
        }
        if shot.faces.contains(target) || key == Self.portraitKey { return .portrait }
        if shot.actionSubject == nil || key == shot.actionSubject { return .subject }
        return .detail
    }

    // Only optional close views use these preferences. Do not reweight
    // the themes that drive collections, opening shots or transitions.
    func detailTopics(_ topics:[Motif],shot:Shot,policy:DirectorPolicy) -> [Motif] {
        let ranked = topics.compactMap { topic -> (Motif,Int)? in
            guard let box = shot.subjects[topic.key], !box.isEmpty else { return nil }
            let role = detailRole(shot,key:topic.key,target:box)
            guard role != .original, shot.legibilityLoss(box) < 0.3 else { return nil }
            if role == .joint || topic.key == shot.actionSubject { return (topic,0) }
            if shot.jointSubject != nil && policy.soloRate(topic.key) == .never { return nil }
            return (topic,role == .portrait || role == .subject ? 1 : 2)
        }
        // Preserve explicit priorities and stable order within each role.
        return ranked.sorted { $0.1 < $1.1 }.map { $0.0 }
    }

    // Inspect the actual lens, including unlabelled inserts inherited
    // from the editorial draft. Never discard a source's only visit.
    func spaceSolos(_ pages:[Beat],policy:DirectorPolicy) -> [Beat] {
        var last = [String:Int]()
        var result = [Beat]()
        var previousFolder:URL?
        var visit = 0
        for page in pages {
            let folder = shots[page.lead].url.deletingLastPathComponent()
            if previousFolder != folder { last.removeAll(); previousFolder = folder }
            let first = result.last?.lead != page.lead
            if first { visit += 1 }
            var keys = Set<String>()
            var blocked = Set<Int>()
            var keepOtherDetails = false
            for (j,id) in page.panels.enumerated() where !page.originalFrames.contains(id) {
                let index = Self.source(id), shot = shots[index]
                let pick = page.choices[index] ?? 0
                let implied = page.inspection && j > 0 && shot.lenses.indices.contains(pick)
                guard let box = page.matched[id] ?? (implied ? shot.lenses[pick] : nil) else { continue }
                guard let joint = shot.jointSubject, box != joint, let key = themeKey(box,shot:shot),
                      policy.soloRate(key) != .normal else {
                    keepOtherDetails = true
                    continue
                }
                let rate = policy.soloRate(key)
                let role = detailRole(shot,key:key,target:box)
                let weak = shot.legibilityLoss(box) >= 0.3
                let redundant = role == .original || Self.similar(box,joint,threshold:0.72)
                if rate == .never || weak || redundant || last[key].map({ visit-$0 < rate.spacing }) == true {
                    blocked.insert(id)
                } else {
                    keys.insert(key)
                    keepOtherDetails = true
                }
            }
            for key in keys { last[key] = visit }
            guard !blocked.isEmpty else { result.append(page); continue }
            if !keepOtherDetails && !first && page.cut == nil && !page.settled && page.destination == nil { continue }
            // Preserve other panels and navigation metadata. A native patch
            // cannot be reused once its cell switches to an overview.
            var revised = page
            revised.originalFrames.formUnion(blocked)
            for id in blocked {
                revised.matched[id] = nil
                revised.pageCrops[id] = nil
                revised.detailCeilings[id] = nil
                if revised.detailSource == id { revised.detailSource = nil }
            }
            if let cell = page.nativeCell, page.panels.indices.contains(cell), blocked.contains(page.panels[cell]) {
                revised.nativeCell = nil
                revised.projectedNativeCrop = nil
            }
            revised.framingScore = nil
            revised.skippedDetail = "Solo limit in a shared scene"
            if blocked.contains(page.lead) {
                revised.cameraTarget = nil
                revised.destination = nil
            }
            revised.editorialNote = "Full view · solo close-up limit"
            result.append(revised)
        }
        return result
    }

    // One vote per photograph. A second detection only replaces the winner.
    // Position is deliberately absent from the ordering and area is banded.
    func motifs(_ id:Int, options:ContextSettings.Direction) -> [Motif] {
        let shot = shots[id]
        let keys = Set(shot.subjects.keys).union(shot.closeSubjects.keys)
        let policy = options.policy
        let position = Double(id)/Double(max(1,shots.count-1))
        return keys.sorted().compactMap { key -> Motif? in
            let action = key == shot.actionSubject
            let rect = shot.subjects[key] ?? .zero
            let close = shot.closeSubjects[key] != nil || rect.width*rect.height >= 0.18
            if key.split(separator:"+").contains(where:{ options.priorities[String($0)] == 0 }) { return nil }
            let priority = min(200,options.priorities[key] ?? 100)
            let timing = policy.timing(key,at:position)
            guard timing > 0 else { return nil }
            if policy.pairedFace && policy.portraitKinds.contains(key) && !action { return nil }
            let attention = max(shot.closeSubjects[key] ?? 0,shot.attention[key] ?? 1)
            guard priority > 0, attention > 0, attention.isFinite else { return nil }
            let bonus = (close ? (options.profile == .close ? 1.8 : 1.3) : 1)
                * (action ? (options.profile == .interaction ? 1.65 : 1.2) : 1)
            var impact = 1.0
            if options.profile == .wow, !rect.isEmpty {
                let readability = max(0,1-shot.legibilityLoss(rect)*3)
                let emphasis = action && shot.jointSubject != nil ? 0.55 : close ? 0.30 : 0.12
                impact = 0.65 + (0.35+emphasis)*readability
            }
            let preference = useShotSearch ? taste.themeMultiplier(key) : 1
            let weight = preference * impact * min(100,attention)*Double(priority)/100 * timing * policy.pairBonus(key,available:keys)
            return Motif(key:key,score:Int((weight*bonus*100).rounded()),close:close,interaction:action && shot.jointSubject != nil)
        }.sorted { $0.score == $1.score ? $0.key < $1.key : $0.score > $1.score }
    }

    // Only use the immutable local draft. A comparison never substitutes a new
    // page in the viewer. A cancelled pass cannot publish a partial sequence.
    func directed(_ draft:[Beat],window:Int?) -> [Beat] {
        guard let options = direction, options.enabled, !draft.isEmpty, mix != .profile, allowsCloseUps, !Task.isCancelled else { return draft }
        let policy = options.policy
        let depth = max(0,min(100,options.depth)), creative = max(0,min(100,options.creativity))
        let reach = max(1,min(ContextSettings.widths.max() ?? 11,window == 0 ? 11 : window ?? 11))
        let story = window == nil
        let anthology = story && spansFolders
        var result = [Beat]()
        var history = CollectionHistory()
        var cache = [Int:[Motif]]()
        func evidence(_ id:Int) -> [Motif] {
            if let stored = cache[id] { return stored }
            let value = motifs(id,options:options)
            cache[id] = value
            return value
        }
        var first = 0
        while first < draft.count {
            guard !Task.isCancelled else { return draft }
            let original = draft[first], id = original.lead
            var end = first+1
            while end < draft.count && draft[end].lead == id { end += 1 }
            let group = draft[first..<end]
            let start = result.count
            defer {
                history.record(result[start...],reach:reach,plan:self,story:story)
                if policy.gap > 0 {
                    history.topics = result.suffix(reach).map(\.theme)
                }
                first = end
            }
            guard shots.indices.contains(id), !original.replay else { return draft }
            let lead = shots[id]
            let radius = min(reach,window == nil || original.reach == 0 ? reach : original.reach)
            let lower = max(0,id-radius+1)
            cache = cache.filter { $0.key >= lower && $0.key <= id }
            let topics = evidence(id)
            let best = topics.first
            let hero = best.map { ($0.close || $0.key == lead.actionSubject) && $0.score >= 100 } ?? false
            let full = group.contains { $0.panels == [id] && !$0.inspection }
            let establish = hero && best?.close == true && !full && depth >= 25 &&
                (best?.score ?? 0) + depth*4 >= 405
            if establish {
                var page = Beat(lead:id,panels:[id],seconds:original.seconds,chapter:original.chapter,
                                overview:true,reach:original.reach)
                page.originalFrames = [id]
                page.theme = best?.key
                page.editorialNote = "Original framing · priority subject"
                result.append(page)
            }

            // Preserve navigation, arrivals and the only appearance of a source.
            // Trim optional returns only. A changed label alone is not a new view.
            var seen = [CGRect]()
            var returns = 0
            var replaceable:Int?
            for var page in group {
                let optional = result.count > start && page.panels.allSatisfy { Self.source($0) == id }
                    && page.cut == nil && !page.settled && page.destination == nil
                if result.count > start && !page.settled && page.destination == nil {
                    if let key = page.theme, (options.priorities[key] == 0 || policy.timing(key,at:Double(id)/Double(max(1,shots.count-1))) == 0) { continue }
                    if policy.pairedFace, let key = page.theme, policy.portraitKinds.contains(key), page.companion == nil, lead.actionSubject != key { continue }
                    if optional || page.theme != nil {
                        let w = policy.weight(page.directorStyle)
                        let previousUses = result.suffix(reach).filter { $0.directorStyle == page.directorStyle }.count
                        if w == 0 || (w < 100 && 100-w+previousUses*18 > 65) { continue }
                        let followsScene = page.panels == [id] && page.matched[id] == lead.jointSubject &&
                            lead.jointSubject != nil && result.last?.panels == [id] && result.last?.inspection == false
                        if !followsScene, let key = page.theme, policy.gap > 0, result.suffix(min(5,policy.gap)).contains(where:{ $0.theme == key }) { continue }
                    }
                }
                if optional {
                    if result[start...].contains(where:{ $0.nearRepeat(of:page) || Self.sameView($0,page) }) { continue }
                    if let key = page.theme, options.priorities[key] == 0 { continue }
                    let threshold = (page.studyExtra ? 75 : 35) + 10*(result.count-start-1) - (policy.weight(page.directorStyle)-100)/4
                    if depth < threshold && (page.inspection || page.studyExtra) { continue }
                    if page.inspection || page.panels.contains(~id) {
                        let index = page.choices[id] ?? 0
                        let target = page.matched[~id] ?? page.matched[id] ??
                            (lead.lenses.indices.contains(index) ? lead.lenses[index] : nil)
                        if let target {
                            if seen.contains(where:{ Self.similar($0,target,threshold:0.72) }) {
                                guard depth >= 75, result.count > start+1, let screen = screenPixels else { continue }
                                let proposed = visits(page,screen:screen,story:story).filter { $0.source == id }
                                let earlier = result[start...].suffix(reach).flatMap { visits($0,screen:screen,story:story) }
                                guard proposed.contains(where:{ view in
                                    !earlier.contains(where:{ view.repeats($0) || Self.similar(view.crop,$0.crop,threshold:0.82) })
                                }) else {
                                    result[start].skippedDetail = "Same position and framing"
                                    continue
                                }
                            }
                            seen.append(target)
                        }
                        let key = target.flatMap { themeKey($0,shot:lead) } ?? page.theme
                        let score = topics.first { $0.key == key }?.score ?? 100
                        if let key, options.priorities[key] == 0 || (policy.pairedFace && policy.portraitKinds.contains(key) && lead.actionSubject != key) { continue }
                        // More labels do not buy more returns. An unusually
                        // valuable detail can still earn a later appearance.
                        if 200*returns > depth*2 + min(300,score/2) { continue }
                        if returns > 0 && page.nativeCell == nil && score < 500 {
                            replaceable = result.count
                        }
                        returns += 1
                    }
                }
                if hero, best?.close == true, page.panels == [id], !page.inspection, page.destination == nil,
                   page.cameraTarget == nil, page.nativeCell == nil, page.matched.isEmpty, page.pageCrops.isEmpty {
                    page.originalFrames.insert(id)
                }
                if policy.weight(.reveal) > 0, creative + (policy.weight(.reveal)-100)/4 >= 45, depth >= 40, let screen = screenPixels,
                   !result.suffix(3).contains(where:{ $0.layout.overlay }),
                   let inset = directedInset(page,screen:screen) {
                    page = inset
                }
                result.append(page)
            }

            // Include a finished close view as a partner without demanding an
            // interior crop. Keep each candidate within the same local episode.
            if depth >= 30, creative > 0, radius > 1, !topics.isEmpty,
               !anthology, lower < id, end < draft.count || window != nil {
                var excluded = result.last?.sourceSet ?? []
                for attempt in 0..<(depth >= 75 ? 3 : 2) {
                    guard let choice = collectionChoice(group,lower:lower,story:window == nil,history:history,
                        options:options,excluding:excluded,evidence:evidence) else { break }
                    let canQuote = window != nil || (lower..<id).allSatisfy { history.leads.contains($0) }
                    var page = collectionPage(choice,after:original,prior:result.last,creative:creative,lower:lower,
                                              allowFilm:attempt == 0 && canQuote && policy.weight(.theme) > 0 && depth + (policy.weight(.theme)-100)/5 >= 60 && !result.suffix(3).contains { $0.layout.isFilm },
                                              evidence:evidence)
                    page.mirrorSides = policy.wings && creative >= 80 && page.panels.count == 3
                    let allowed = history.allows(page.sourceSet,topic:choice.key,depth:depth)
                    if policy.weight(page.directorStyle) > 0 && allowed, !group.contains(where:{ $0.sourceSet == page.sourceSet }),
                       freshPartners(&page,after:result,reach:reach,story:story) {
                        if let replaceable, depth < 75 { result.remove(at:replaceable) }
                        if let last = result.last, last.lead == id, last.panels == [id],
                           last.nativeCell == nil, last.destination == nil, last.cut == nil,
                           last.originalFrames.isEmpty, policy.weight(.variation) > 0, creative + (policy.weight(.variation)-100)/4 >= 55, depth >= 50,
                           let target = page.matched[id], let screen = screenPixels,
                           lead.legibilityLoss(target) < 0.3 {
                            let focus = lead.collectionCrop(target,size:screen,ceiling:min(zoom,2))
                            if focus.width*focus.height < 0.7, lead.cropLoss(target,crop:focus,pixels:screen) < 0.35 {
                                result[result.count-1].pageCrops[id] = focus
                                result[result.count-1].theme = choice.key
                                result[result.count-1].phraseRole = .variation
                                result[result.count-1].editorialNote = "Detail before comparison"
                            }
                        }
                        result.append(page)
                        break
                    }
                    excluded.formUnion(choice.ids.dropFirst())
                    result[start].skippedDetail = "Comparison · repeated layout or excluded technique"
                }
            }
            if depth >= 60, let screen = screenPixels, min(screen.width,screen.height) > 0 {
                completeViews(&result,from:start,original:original,topics:topics,options:options,screen:screen,story:story)
            }
        }
        guard !Task.isCancelled else { return draft }
        if let screen = screenPixels, min(screen.width,screen.height) > 0 {
            if useShotSearch && !options.compare && depth >= 40 {
                result = searchShots(result,screen:screen,story:story,options:options)
            }
            result = refineInserts(result,screen:screen,depth:depth,story:story)
        }
        result = spaceSolos(result,policy:policy)
        if !options.compare {
            for i in result.indices { result[i].directedFraming = true }
            return result
        }
        var baseline = draft
        let note = "Compare · Editorial \(draft.count) steps · Directed \(result.count) steps"
        for i in baseline.indices {
            baseline[i].editorialNote = [baseline[i].editorialNote,note].compactMap { $0 }.joined(separator:" · ")
        }
        return baseline
    }

    // A tile in a collection is evidence of a relationship, not a full-size
    // showing. Check the finished local edit, after substitutions and insets.
    private func completeViews(_ pages:inout [Beat],from start:Int,original:Beat,topics:[Motif],
                               options:ContextSettings.Direction,screen:CGSize,story:Bool) {
        let id = original.lead, shot = shots[id], policy = options.policy
        let unit = CGRect(x:0,y:0,width:1,height:1)
        let solos = pages[start...].filter { $0.panels.count == 1 && $0.sourceSet.contains(id) }
        var shown = solos.compactMap { visits($0,screen:screen,story:story).first?.crop }
        // A live ArraySlice would force every insertion to copy the whole timeline.
        let recent = Array(pages[..<start].suffix(8))
        let previous = recent.compactMap { $0.inspection || $0.framingScore != nil ? $0.theme : nil }
        let otherViews = pages[start...].filter { $0.panels.count > 1 }.flatMap { visits($0,screen:screen,story:story) }
            .filter { $0.source == id }
        var focused = solos.compactMap { $0.matched[$0.panels[0]] }
        let depth = min(100,options.depth)
        let needsOriginal = !shown.contains { Self.similar($0,unit,threshold:0.72) } &&
            (depth >= 95 || (depth >= 75 && (solos.isEmpty || topics.first?.close == true)))
        if needsOriginal {
            var view = Beat(lead:id,panels:[id],seconds:original.seconds,chapter:original.chapter,
                            overview:true,reach:original.reach)
            view.originalFrames = [id]
            view.editorialNote = "Full view"
            let arrival = pages[start].cut != nil || pages[start].destination != nil
            pages.insert(view,at:arrival ? start+1 : start)
            shown.append(unit)
        }
        let weight = policy.weight(.variation)
        guard weight > 0, zoom > 1, closeRate != .fewer else { return }
        // More depth buys opportunities, never a quota. A return must
        // survive the projected crop and placement tests below.
        var details = shown.filter { !Self.similar($0,unit,threshold:0.72) }.count
        let limit = depth >= 95 && closeRate == .more ? 3 : depth >= 85 ? 2 : 1
        let candidates = detailTopics(topics,shot:shot,policy:policy)
        if candidates.isEmpty && !topics.isEmpty { pages[start].skippedDetail = "Already close or low legibility" }
        for topic in candidates {
            guard details < limit, !Task.isCancelled else { break }
            let key = topic.key
            guard let target = shot.subjects[key], !target.isEmpty, shot.legibilityLoss(target) < 0.3,
                  depth + min(20,topic.score/50) + (weight-100)/5 >= 80 + details*12,
                  details == 0 || topic.score >= 200 || topic.interaction || depth >= 95 else { continue }
            let revisit = focused.contains { Self.similar($0,target,threshold:0.72) }
            if revisit && (depth < 85 || !pages[start...].contains(where:{
                $0.panels.count > 1 && ($0.theme == key || $0.companion == key)
            })) {
                pages[start].skippedDetail = "Same subject without a new comparison"
                continue
            }
            // Prefer a cut from a related group. Leave the arrival and the final
            // hold in place, and avoid a run of three single-source views.
            let stop = pages[start...].firstIndex { $0.settled || $0.destination != nil } ?? pages.endIndex
            guard stop > start else { continue }
            let gap = max(0,min(5,policy.gap))
            var insert:Int?
            var best = Int.min
            for i in (start+1)...stop {
                let left = pages[i-1]
                let right = i < pages.count ? pages[i] : nil
                let before = pages[start..<i].suffix(2).reversed().prefix { $0.panels.count == 1 }.count
                let after = pages[i...].prefix(2).prefix { $0.panels.count == 1 }.count
                // A wide view and its first joint detail form one action.
                // Topic spacing still applies to independent returns.
                if topic.interaction, !revisit, details == 0, before == 1, after == 0,
                   left.panels == [id], !left.inspection, left.cut == nil, left.matched[id] == nil {
                    insert = i
                    break
                }
                // Once the interaction is clear, an eligible participant can
                // carry the next cut. Still require a genuinely new framing
                // and leave the final decision to the per-subject Solo pass.
                if depth >= 85, details == 1, !revisit, after == 0,
                   left.panels == [id], let joint = shot.jointSubject, left.matched[id] == joint,
                   joint.contains(CGPoint(x:target.midX,y:target.midY)),
                   !Self.similar(joint,target,threshold:0.65), policy.soloRate(key) != .never {
                    insert = i
                    break
                }
                guard before + after < 2,
                      !pages[..<i].suffix(gap).contains(where:{ $0.theme == key }),
                      !pages[i...].prefix(gap).contains(where:{ $0.theme == key }) else { continue }
                if details > 0 && (left.inspection || right?.inspection == true) { continue }
                if revisit && (left.panels.count == 1 || right?.panels.count == 1) { continue }
                let rank = (left.theme == key || right?.theme == key ? 2 : 0) - before - after
                if rank >= best { insert = i; best = rank }
            }
            guard let insert else {
                pages[start].skippedDetail = "No separated return before the hold"
                continue
            }
            let repeats = previous.suffix(4).filter { $0 == key }.count
            var winner:(crop:CGRect,score:Framing,rank:Int)?
            var skipped = "Resolution or visibility"
            for ceiling in [zoom, min(zoom,2), min(zoom,1.5)] {
                let crop = shot.collectionCrop(target,size:screen,ceiling:ceiling)
                guard shot.cropLoss(target,crop:crop,pixels:screen) < 0.35 else { continue }
                let score = framing(shot,target:target,crop:crop,pixels:screen,shown:shown)
                if let reason = score.reason { skipped = reason; continue }
                // A detail already seen in a small panel can earn the full
                // screen, provided it actually reveals more of the subject.
                let priorScale = otherViews.filter { Self.similar($0.crop,score.crop,threshold:0.75) }
                    .map { $0.slot.width/$0.crop.width }.max() ?? 0
                if screen.width/score.crop.width <= priorScale*1.25 {
                    skipped = "Already shown at this scale"
                    continue
                }
                let similarRun = repeats >= 2 && !topic.interaction &&
                    recent.contains { $0.theme == key && ($0.framingScore?.scale == score.scale || $0.inspection && $0.framingScore == nil) }
                let striking = options.profile == .wow && score.composition >= 80 &&
                    shot.cropLoss(target,crop:score.crop,pixels:screen) < 0.18
                let threshold = similarRun && !striking ? (depth >= 85 ? 45 : 65) : 25
                if score.novelty < threshold {
                    skipped = similarRun ? "Repeated subject at the same scale" : "Too little new detail"
                    continue
                }
                // Build from context toward detail. A later independent
                // subject may open a new scale progression of its own.
                let context = shown.count <= 1 && score.scale == .extreme && !topic.interaction ? 32 : 0
                let rank = (options.profile == .wow ? 4 : 2)*score.composition + score.novelty
                    - context - (similarRun && !striking ? 45 : 0)
                if rank > (winner?.rank ?? Int.min) { winner = (crop,score,rank) }
            }
            guard let winner else {
                pages[start].skippedDetail = skipped
                continue
            }
            var view = Beat(lead:id,panels:[id],seconds:original.seconds,chapter:original.chapter,
                            inspection:true,matched:[id:target],reach:original.reach,
                            pageCrops:[id:winner.crop],theme:key,phraseRole:revisit ? .echo : .variation)
            view.editorialNote = topic.interaction ? "Keep participants together" :
                (revisit ? "Return at a new scale" : "Reveal a distinct detail")
            view.framingScore = winner.score
            pages.insert(view,at:insert)
            shown.append(winner.score.crop)
            focused.append(target)
            details += 1
        }
    }

    static func sameView(_ a:Beat,_ b:Beat) -> Bool {
        guard a.panels == b.panels, a.layout == b.layout, a.choices == b.choices,
              a.destination == b.destination, a.nativeCell == b.nativeCell,
              a.cameraTarget == b.cameraTarget, a.spread == b.spread else { return false }
        func near(_ x:[Int:CGRect],_ y:[Int:CGRect]) -> Bool {
            x.count == y.count && x.allSatisfy { k,v in y[k].map { similar(v,$0,threshold:0.9) } ?? false }
        }
        return near(a.matched,b.matched) && near(a.pageCrops,b.pageCrops)
    }
}

extension SequenceLabPlan {
    /// Stops are in original photo coordinates. Interpolating all four edges
    /// together preserves aspect and keeps any shared subject in view.
    struct CameraRoute {
        let start:CGRect
        let focus:CGRect
        let finish:CGRect?
        var joined = false
        var spotlight = false
        var minimum:Double {
            if start == focus && finish == nil { return 0 }
            if joined { return 3.6 }
            return finish != nil ? 7.4 : 5.2
        }

        func crop(at phase:Double) -> CGRect {
            func travel(_ a:CGRect,_ b:CGRect,_ t:Double) -> CGRect {
                if t <= 0 { return a }
                if t >= 1 { return b }
                let ease = t*t*(3-2*t)
                // Geometric scale, with the same progress applied to the centre.
                let ratio = b.width/a.width
                let u = abs(ratio-1) < 0.001 ? ease : (pow(ratio,ease)-1)/(ratio-1)
                return CGRect(x:a.minX+(b.minX-a.minX)*u,y:a.minY+(b.minY-a.minY)*u,
                              width:a.width+(b.width-a.width)*u,height:a.height+(b.height-a.height)*u)
            }
            if let finish {
                if phase <= 0.5 { return travel(start,focus,(phase-0.21)/0.20) }
                return travel(focus,finish,(phase-0.59)/0.20)
            }
            if spotlight {
                // Arrive early on a push. Hold the close view before retreating.
                let onset = focus.width > start.width ? 0.46 : joined ? 0 : 0.16
                return travel(start,focus,(phase-onset)/0.38)
            }
            if joined { return travel(start,focus,phase/0.42) }
            return travel(start,focus,(phase-0.34)/0.31)
        }
    }

    func cameraRoute(_ beat:Beat, from start:CGRect, pixels:CGSize, image:CGSize,
                     motion:ContextSettings.CameraMotion, nativeLoss:(CGRect)->NativeDetail.Reading?) -> CameraRoute? {
        let id = beat.lead
        guard motion != .still, beat.directedFraming, beat.panels == [id], beat.layout == .standard,
              !beat.replay, beat.nativeCell == nil, !start.isEmpty, pixels.width > 0, pixels.height > 0,
              image.width > 0, image.height > 0, let direction, shots.indices.contains(id) else { return nil }
        let shot = shots[id]
        switch beat.cameraCue {
        case .establish,.detail,.approach,.withdraw,.rest: return nil
        default: break
        }
        let candidates = detailTopics(motifs(id,options:direction),shot:shot,policy:direction.policy).filter {
            beat.cameraTopic == nil || $0.key == beat.cameraTopic
        }
        let preferred = candidates.filter { shot.jointSubject == nil ? $0.key == beat.theme : $0.interaction }
        let ordered = preferred.isEmpty ? candidates : preferred + candidates.filter { $0.key != beat.theme }
        var first:CGRect?
        let cap = min(zoom,beat.detailCeilings[id] ?? zoom,motion == .explore ? 2.45 : 1.8)
        for motif in ordered {
            guard let box = shot.subjects[motif.key] ?? (motif.interaction ? shot.interaction : nil),
                  !box.isEmpty else { continue }
            let target = motif.interaction ? shot.interaction ?? box : box
            let proposal = shot.detailCrop(target,in:pixels,zoom:cap,imageAspect:image.width/image.height)
            let sample = nativeLoss(target)
            let loss = shot.zoomLoss(target,native:sample?.loss) ?? 0
            let end = zoomGuard.adjusted(proposal,image:image,pixels:pixels,loss:loss,target:target,reading:sample)
            guard end.insetBy(dx:-0.001,dy:-0.001).contains(target),
                  shot.cropLoss(target,crop:end,pixels:pixels) < 0.38 else { continue }
            let origin = first ?? start
            let shift = hypot((end.midX-origin.midX)/origin.width,(end.midY-origin.midY)/origin.height)
            let gain = origin.width/end.width
            guard gain >= 1.13 || (motion == .explore && shift > 0.23 && gain > 0.80),
                  shift <= (first == nil ? 0.85 : 1.10) else { continue }
            if let first {
                guard shift > 0.28, gain < 1.5, end != start else { continue }
                return CameraRoute(start:start,focus:first,finish:end)
            }
            first = end
            if motion == .focus || beat.cameraTopic != nil || motif.interaction { break }
        }
        guard let first else { return nil }
        if beat.cameraCue == .pull { return CameraRoute(start:first,focus:start,finish:nil,spotlight:beat.spotlight != nil) }
        if beat.cameraCue == .sustain { return CameraRoute(start:first,focus:first,finish:nil) }
        return CameraRoute(start:start,focus:first,finish:nil,spotlight:beat.spotlight != nil)
    }
}
