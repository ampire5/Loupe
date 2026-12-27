import Foundation

extension SequenceLabPlan {
    enum CameraCue:String, Sendable {
        case establish = "Establish scene", detail = "Read detail", approach = "Move into detail"
        case withdraw = "Return to context", push = "Follow action", sustain = "Continue detail"
        case pull = "Reveal surroundings", rest = "Hold context"
    }

    func sameScene(_ a:Beat,_ b:Beat,story:Bool) -> Bool {
        let x = shots[a.lead], y = shots[b.lead]
        if useShotSearch, direction != nil, a.lead != b.lead,
           let similarity = sceneAffinity(a.lead,b.lead), similarity < 0.55 { return false }
        return a.chapter == b.chapter && x.url.deletingLastPathComponent() == y.url.deletingLastPathComponent() &&
            (story || WindowSchedule.block(gridNumber:x.gridNumber) == WindowSchedule.block(gridNumber:y.gridNumber)) &&
            events[x.gridNumber]?.scene == events[y.gridNumber]?.scene
    }

    // A wide/tight pair followed by a related wide/tight pair can cut on
    // the action and reveal the second setting on the way out. Keep both
    // sources in playlist order and spend exactly the accepted visits.
    func sequenceScales(_ draft:[Beat],story:Bool,screen:CGSize) -> [Beat] {
        guard draft.count >= 4, let options = direction, options.depth >= 50,
              options.policy.weight(.variation) > 0 else { return draft }
        var pages = draft
        func pair(_ i:Int) -> (String,CGRect)? {
            let a = pages[i], b = pages[i+1], id = a.lead
            guard a.lead == b.lead, a.cameraEligible, b.cameraEligible,
                  !a.inspection, !a.settled, !b.settled, !a.studyExtra,
                  a.matched[id] == nil, a.pageCrops[id] == nil,
                  b.phraseRole != .echo, sameScene(a,b,story:story),
                  let view = visits(b,screen:screen,story:story).first,
                  view.crop.width*view.crop.height < 0.62,
                  let topic = view.topic ?? shots[id].actionSubject,
                  let box = shots[id].subjects[topic], view.crop.intersects(box) else { return nil }
            return (topic,view.crop)
        }
        var i = 0
        while i+3 < pages.count {
            if Task.isCancelled { return draft }
            guard pages[i].lead != pages[i+2].lead,
                  sameScene(pages[i],pages[i+2],story:story),
                  let a = pair(i), let b = pair(i+2), a.0 == b.0,
                  min(a.1.width,b.1.width) >= 0.56*max(a.1.width,b.1.width),
                  i+4 == pages.count || pages[i+4].lead != pages[i+2].lead || pages[i+4].panels.count > 1 else {
                i += 1
                continue
            }
            pages.swapAt(i+2,i+3)
            i += 4
        }
        return pages
    }

    // Read the surviving edit in order. Never move a page past another lead,
    // turn an inset into a solo, or carry a camera instruction into a new scene.
    func cameraCues(_ pages:[Beat],story:Bool,screen:CGSize) -> [Beat] {
        guard let options = direction, options.enabled, !options.compare else { return pages }
        var result = pages
        var run = [Int]()
        var key:String?
        func finish() {
            defer { run.removeAll(keepingCapacity:true); key = nil }
            guard run.count >= 2, let key else { return }
            // At most three related close views. Leave room for the scene
            // to settle after the retreat, even if the subject persists.
            let last = min(2,run.count-1)
            for (offset,i) in run.enumerated() {
                let cue:CameraCue = offset == 0 ? .push : offset > last ? .rest : offset == last ? .pull : .sustain
                result[i].cameraCue = cue
                result[i].cameraTopic = key
            }
        }
        var prior:CGRect?
        var priorTopic:String?
        var priorClose = false
        for (i,b) in pages.enumerated() {
            if Task.isCancelled { return pages }
            guard b.cameraEligible, let visit = visits(b,screen:screen,story:story).first else {
                finish(); prior = nil; continue
            }
            let crop = visit.crop
            let shot = shots[b.lead]
            let close = b.inspection || b.matched[b.lead] != nil || crop.width*crop.height < 0.68
            let linked = i > 0 && prior != nil && sameScene(pages[i-1],b,story:story)
            defer {
                priorClose = close
                priorTopic = visit.topic ?? shot.actionSubject
            }
            if !linked { finish() }
            if linked, let from = prior, pages[i-1].lead == b.lead {
                finish()
                if Self.scaleChange(from,crop) {
                    if result[i-1].cameraCue == nil { result[i-1].cameraCue = from.width > crop.width ? .establish : .detail }
                    result[i].cameraCue = from.width > crop.width ? .approach : .withdraw
                    prior = crop
                    continue
                }
            }
            prior = crop
            if close {
                finish()
                result[i].cameraCue = .detail
                continue
            }
            let event = events[shot.gridNumber]
            let release = b.settled || b.sceneRole == .release || event?.closing == true
            // If the preceding detail is present again, cut at the same
            // scale and pull back on the second source. A different joint
            // action always takes precedence over a recurring participant.
            let follow = linked && priorClose && pages[i-1].lead != b.lead &&
                (i+1 == pages.count || pages[i+1].lead != b.lead || pages[i+1].panels.count > 1)
            let topics = detailTopics(motifs(b.lead,options:options),shot:shot,policy:options.policy)
            let preferred = shot.jointSubject != nil ? shot.actionSubject : (follow ? priorTopic : b.theme)
            let topic = topics.first { $0.key == preferred } ?? topics.first
            guard !shot.standalone, !b.settled, let topic = topic?.key,
                  closeRate != .fewer, options.policy.weight(.variation) > 0 else {
                finish()
                if release { result[i].cameraCue = .rest }
                continue
            }
            if follow, topic == priorTopic {
                finish()
                result[i].cameraCue = .pull
                result[i].cameraTopic = topic
                continue
            }
            if release { finish(); result[i].cameraCue = .rest; continue }
            if b.originalFrames.contains(b.lead) { finish(); continue }
            if topic != key || (linked && pages[i-1].lead == b.lead) { finish() }
            key = topic
            run.append(i)
        }
        finish()
        // Let a retreat breathe. Do not immediately start another automatic
        // zoom on the next overview of the same scene.
        for i in result.indices.dropFirst() where result[i].cameraCue == nil && result[i].cameraEligible {
            let previous = result[i-1]
            if previous.cameraCue == .withdraw || previous.cameraCue == .pull,
               previous.lead != result[i].lead, sameScene(previous,result[i],story:story) {
                result[i].cameraCue = .rest
            }
        }
        return result
    }

    static func scaleChange(_ a:CGRect,_ b:CGRect) -> Bool {
        guard !a.isEmpty, !b.isEmpty else { return false }
        let (wide,tight) = a.width > b.width ? (a,b) : (b,a)
        let overlap = wide.intersection(tight)
        return wide.width >= tight.width*1.18 && !overlap.isEmpty &&
            overlap.width*overlap.height >= 0.85*tight.width*tight.height
    }
}

extension SequenceLabPlan.Beat {
    var cameraEligible:Bool {
        directedFraming && panels == [lead] && layout == .standard && !replay &&
        nativeCell == nil && cut == nil && destination == nil && cameraTarget == nil
    }
}
