import Foundation

extension SequenceLabPlan {
    enum Intent:String,Sendable {
        case establish = "Introduce the scene"
        case bridge = "Connect two scenes"
        case compare = "Compare a recurring subject"
        case focus = "Emphasize the lead"
        case resolve = "Resolve the sequence"
        case explore = "Develop the scene"

        // Preferences only break ties between feasible pages. A cut retains
        // its sources and a collection still has to pass the track checks.
        func preference(_ layout:Layout) -> Double {
            switch layout {
            case .framing, .inset, .lens, .rounded, .gallery, .center:
                return self == .focus || self == .establish ? 0.09 : self == .resolve ? -0.12 : 0
            case .oblique, .diagonal, .arc:
                return self == .bridge ? 0.14 : self == .compare ? 0.06 : -0.035
            case .sheet, .parallel, .strip, .bands:
                return self == .compare ? 0.12 : self == .explore ? 0.04 : -0.10
            case .film, .filmColumn, .filmPair, .filmSurround:
                return self == .focus || self == .compare ? 0.10 : self == .resolve ? -0.14 : 0
            case .rail, .folio, .triptych:
                return self == .explore || self == .compare ? 0.055 : 0
            case .standard, .soft:
                return self == .resolve || self == .establish ? 0.06 : 0
            }
        }
    }

    func intent(_ i:Int, beat:Beat? = nil) -> Intent {
        let n = shots[i].gridNumber, event = events[n]
        if case .preview = beat?.cut { return .bridge }
        if case .arrival = beat?.cut { return .bridge }
        if event?.climax == true || event?.phase == .peak || event?.act?.peak == n { return .focus }
        if event?.closing == true || event?.phase == .release || beat?.sceneRole == .release { return .resolve }
        if event?.role == "Return" || event?.phase == .onset || beat?.isCollection == true { return .compare }
        if event?.role == "Opening" || beat?.sceneRole == .establish { return .establish }
        if beat?.sceneRole == .accent || event?.accent == true { return .focus }
        return .explore
    }

    // A complete lead with empty space can host a short comparison.
    // Keep the anchor, preserve any explicit pairing and never borrow a
    // frame from ahead of a Story playhead.
    func framedSequence(_ beat:Beat,screen:CGSize,matteOnly:Bool = false) -> Beat? {
        let i = beat.lead, lead = shots[i]
        guard beat.reach >= 5, beat.panels == [i], beat.overview, !beat.inspection,
              !beat.replay, !beat.settled, beat.destination == nil, beat.cut == nil,
              beat.nativeCell == nil, !lead.standalone, lead.aspect > 1,
              let event = events[lead.gridNumber], !event.climax, event.phase != .release,
              beat.intent == .establish || beat.intent == .focus || (matteOnly && beat.intent == .explore) else { return nil }
        let near = Self.neighborhood(anchor:i,count:shots.count,radius:beat.reach/2)
        for key in lead.trackKeys.prefix(3) {
            guard let main = lead.subjects[key], lead.legibilityLoss(main) < 0.30 else { continue }
            var choices = [(Int,Double)]()
            for j in near where j != i {
                let other = shots[j]
                guard events[other.gridNumber]?.scene == event.scene,
                      other.gridNumber-lead.gridNumber == j-i, !other.standalone,
                      let box = other.subjects[key], !Self.similar(main,box,threshold:0.80) else { continue }
                let loss = other.legibilityLoss(box)
                guard loss < 0.30 else { continue }
                let change = hypot(main.midX-box.midX,main.midY-box.midY) + abs(main.width-box.width)
                choices.append((j,Double(change)-loss))
            }
            choices.sort { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }
            guard let first = choices.first?.0 else { continue }
            // A third panel rules out a silhouette inset. Test a few
            // readable peers individually before committing to that layout.
            for (id,_) in choices.filter({ shots[$0.0].instances != nil }).prefix(4) {
                var trial = beat
                trial.panels.append(id)
                guard let subject = framingSubject(trial),
                      let page = spread(for:trial,screen:screen,story:false,previous:nil,expanded:true,frameOnly:true),
                      page.matte != nil else { continue }
                trial.theme = subject
                trial.spread = page
                trial.layout = page.layout
                trial.pageCrops = page.crops
                return trial
            }
            if matteOnly { continue }
            let supports = choices.prefix(2).map { $0.0 }.sorted()
            for group in supports.count > 1 ? [supports,[first]] : [[first]] {
                var trial = beat
                trial.panels += group
                guard let page = spread(for:trial,screen:screen,story:false,previous:nil,expanded:true,frameOnly:true),
                      page.layout == .framing else { continue }
                trial.theme = key
                trial.spread = page
                trial.layout = page.layout
                trial.pageCrops = page.crops
                return trial
            }
        }
        return nil
    }

    // Frame the current anchor only if the supporting pictures reinforce it.
    // A detached or unreadable subject is not evidence for an overlay.
    func framingSubject(_ beat:Beat) -> String? {
        let lead = shots[beat.lead]
        guard !beat.settled, intent(beat.lead,beat:beat) != .bridge else { return nil }
        let primary = lead.trackKeys
        let alternatives = lead.subjects.keys.filter { !primary.contains($0) }.sorted()
        for key in primary + alternatives {
            guard let main = lead.subjects[key], lead.legibilityLoss(main) < 0.30 else { continue }
            var prior = [main]
            for id in beat.panels.dropFirst() {
                let peer = shots[id]
                guard peer.url.deletingLastPathComponent() == lead.url.deletingLastPathComponent(),
                      (peer.action == lead.action || events[lead.gridNumber]?.act?.number != nil &&
                        events[lead.gridNumber]?.act?.number == events[peer.gridNumber]?.act?.number),
                      let box = peer.subjects[key],
                      peer.legibilityLoss(box) < 0.30,
                      !prior.contains(where:{ Self.similar($0,box,threshold:0.93) }) else { break }
                prior.append(box)
            }
            if prior.count == beat.panels.count { return key }
        }
        return nil
    }
}
