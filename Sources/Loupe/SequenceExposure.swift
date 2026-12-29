import Foundation
import LoupeCore
import LoupeRender

extension SequenceLabPlan {
    // Resolve a reading interval once from the same rules as playback. Pausing
    // and scrubbing never enter the edit. The reading floor protects dense pages.
    func readingTime(_ beat:Beat, story:Bool, hold:ContextSettings.Hold = .normal,
                     pause:Double = 0, entry:Double = 0) -> Double {
        let accentTime = (beat.episode?.extra ?? (beat.spotlight == nil ? 0 : 0.85))*hold.factor
        let base = story ? beat.seconds : beat.dwell * min(2,max(0.5,shots[beat.lead].pace))
        let close = beat.inspection || beat.matched[~beat.lead] != nil
        var seconds = holdFactor * beat.emphasisHold * base + (close && prefersDetail ? pause : 0)
        if let episode = beat.episode, episode.role == .development, episode.buildUp || episode.rhythm == .brisk {
            seconds = min(seconds,max(2.2,seconds*(episode.buildUp ? 0.75 : 0.82)))
        }
        if let cue = beat.cameraCue {
            let shot = shots[beat.lead]
            let dense = shot.jointSubject != nil || shot.faces.count >= 2 || shot.subjects.count >= 3
            let event = events[shot.gridNumber]
            let peak = event?.accent == true || event?.climax == true
            let floor:Double
            switch cue {
            case .establish: floor = dense ? 3.6 : 2.8
            case .rest: floor = dense ? 3.2 : 2.6
            case .detail,.sustain: floor = peak ? 3.1 : 2.3
            case .approach,.withdraw: floor = peak ? 4.2 : 3.6
            case .push,.pull: floor = dense ? 5.8 : 5.2
            }
            seconds = max(seconds,floor+entry)
        }
        if let edge = beat.phrase, edge.kind == .roll {
            // Budget the intermediate holds as well as a settled final page.
            if edge.rollSteps > 1 {
                seconds = max(seconds,edge.rollDuration(steps:edge.rollSteps,transition:entry) + 1.6)
            }
        }
        if beat.isCollection || beat.settled {
            let reading = beat.settled ? 2.3 : 3.0 + 0.35*Double(max(0,beat.panels.count-3))
            return accentTime + max(seconds*hold.factor, reading*max(1,hold.factor)+entry)
        }
        let floor:Double
        if beat.nativeCell != nil || beat.phraseRole == .echo { floor = 2.8 }
        else if beat.sceneRole == .accent || beat.phraseRole != nil { floor = 2.5 }
        else { floor = beat.sceneRole == .release ? 2.1 : 0 }
        return accentTime + max(floor == 0 ? 0.1 : floor+entry,seconds*hold.factor)
    }

    struct Exposure {
        var seconds = [String:Double]()
        var byPanel = [Int:String]()
    }

    // Detector aliases and a built-in face or interaction track may point
    // at exactly the same region. Debit and credit the same theme in both cases.
    func themeKey(_ target:CGRect,shot:Shot) -> String? {
        if shot.interaction == target, let action = shot.actionSubject { return action }
        if shot.faces.contains(target) { return SubjectKind.face.rawValue }
        return shot.subjects.keys.sorted().first(where:{ shot.subjects[$0] == target }) ?? shot.regions.first(where:{ $0.box == target })?.kind
    }

    func exposure(_ beat:Beat,story:Bool) -> Exposure {
        var result = Exposure()
        let ids = beat.panels
        guard !ids.isEmpty, viewport.width > 0, viewport.height > 0 else { return result }
        let cells = planningSlots(beat,screen:viewport,story:story)
        let shares = beat.screenFractions(cells)
        guard shares.count == ids.count else { return result }
        let time = readingTime(beat,story:story)
        for (j,key) in ids.enumerated() {
            let source = Self.source(key), shot = shots[source]
            let target = beat.matched[key] ?? (j > 0 && beat.inspection ?
                beat.choices[source].flatMap { shot.lenses.indices.contains($0) ? shot.lenses[$0] : nil } : nil)
            let subject:String
            if let target {
                guard let match = themeKey(target,shot:shot) else { continue }
                subject = match
            } else if let action = shot.actionSubject, shot.interaction != nil {
                subject = action
            } else { continue }
            // Only part of a wide establishing frame belongs to the event.
            let weight = target == nil ? 0.35 : 1.0
            result.byPanel[key] = subject
            result.seconds[subject,default:0] += time*weight*shares[j]
        }
        return result
    }

    func affinity(_ key:String,shot:Shot) -> Double {
        switch accent {
        case .automatic: return 1
        case .action: return shot.actionSubject == key ? 2 : 1
        case .portraits: return key == SubjectKind.face.rawValue || key == Self.portraitKey ? 2 : 1
        case .details: return shot.featureKeys.contains(key) ? 2 : 1
        }
    }

    // Window has an immutable five-anchor forecast. Story only uses the
    // preceding portion of its chapter. Keep authored cuts and source order.
    func editExposure(_ beats:inout [Beat],story:Bool,detail:ContextSettings.Detail) {
        guard mix != .profile, allowsCloseUps, detail.explores, let screen = screenPixels,
              screen.width > 0, screen.height > 0, !beats.isEmpty else { return }
        // An optional diptych sometimes just enlarges the same overview
        // a little. Keep the existing establishing frame instead.
        if !story {
            // A plain exit pair is often the next entrance with its panels
            // reversed. Preserve authored previews, arrivals and detail shots.
            for k in beats.indices.dropFirst() {
                let b = beats[k], i = b.lead
                guard beats[k-1].lead == i, b.panels == [i,i+1],
                      b.cut == nil, !b.inspection, b.matched.isEmpty,
                      !b.settled, b.destination == nil, b.layout == .standard else { continue }
                if k+1 < beats.count {
                    let next = beats[k+1]
                    guard next.lead == i+1, next.panels == [i+1,i], next.matched.isEmpty,
                          !next.inspection, next.cut == nil, next.layout == .standard,
                          b.panels.allSatisfy({ id in
                              let unit = CGRect(x:0,y:0,width:1,height:1)
                              return Self.similar(b.pageCrops[id] ?? unit,next.pageCrops[id] ?? unit,threshold:0.65)
                          }) else { continue }
                } else {
                    // Across phrases do not plan the next five anchors here.
                    guard b.pageCrops.isEmpty, beats[k-1].panels == [i,i-1],
                          beats[k-1].cut == nil, !beats[k-1].inspection else { continue }
                }
                var rest = Beat(lead:i,panels:[i],seconds:0,chapter:b.chapter,overview:true,reach:b.reach)
                rest.settled = true
                if let crop = shots[i].wideCrop(in:screen,zoom:zoom) { rest.pageCrops[i] = crop }
                beats[k] = rest
            }
            var seen = Set<Int>()
            beats.removeAll { beat in
                let id = beat.lead
                guard !seen.insert(id).inserted, beat.panels == [id,~id],
                      !beat.inspection, beat.layout == .standard, beat.cut == nil,
                      beat.destination == nil, !beat.settled,
                      let wide = beat.pageCrops[id], let close = beat.pageCrops[~id],
                      beat.matched[~id] != nil,
                      close.width > 0, close.height > 0, beat.leadShare > 0 else { return false }
                let gain = (1-beat.leadShare)*wide.width/(beat.leadShare*close.width)
                let shared = wide.intersection(close)
                return gain < 1.65 && close.width*close.height > 0.45*wide.width*wide.height &&
                    shared.width*shared.height > close.width*close.height*0.85
            }
        }
        var totals = [String:Double]()
        var forecast = [Exposure]()
        var recent = [Exposure]()
        func record(_ view:Exposure,_ sign:Double) {
            for (key,value) in view.seconds { totals[key,default:0] += sign*value }
        }
        if !story {
            forecast = beats.map { exposure($0,story:false) }
            for item in forecast { record(item,1) }
        }
        var lastEdit:Int?
        var lastChange:Int?
        for k in beats.indices {
            if Task.isCancelled { return }
            let beat = beats[k]
            if story, k > 0, beat.chapter != beats[k-1].chapter {
                recent.removeAll(keepingCapacity:true)
                totals.removeAll(keepingCapacity:true)
                lastEdit = nil
                lastChange = nil
            }
            var view = story ? exposure(beat,story:true) : forecast[k]
            if !story { record(view,-1) }
            if beat.layout == .standard, beat.cut == nil, !beat.settled, !beat.replay,
               beat.destination == nil, beat.lead != lastEdit, beat.panels.count >= 2,
               lastChange.map({ k-$0 >= (mix == .explore ? 2 : 3) }) ?? true,
               beat.inspection || beat.panels.contains(~beat.lead) {
                let cells = SequenceLab.slots(count:beat.panels.count,size:screen,share:beat.leadShare,
                                              fraction:1,nested:false,columns:beat.columns)
                var winner:(Int,FocusStudy)?
                var best = mix == .explore ? 0.65 : 1.35
                for j in beat.panels.indices.dropFirst() {
                    let id = beat.panels[j], source = Self.source(id), shot = shots[source]
                    guard let old = view.byPanel[id], let original = shot.subjects[old],
                          !shot.standalone, shot.quality != nil else { continue }
                    let prior = totals[old,default:0]
                    let cell = cells[j].size
                    let existing = beat.pageCrops[id] ?? shot.detailCrop(original,in:cell,zoom:beat.detailCeilings[id] ?? zoom)
                    for key in shot.subjects.keys.sorted() where key != old {
                        guard let target = shot.subjects[key], let canonical = themeKey(target,shot:shot),
                              !view.byPanel.values.contains(canonical), recent.last?.byPanel.values.contains(canonical) != true,
                              Self.readable(target,on:shot.quality,local:true),
                              !Self.similar(target,original,threshold:0.55) else { continue }
                        // One change per lead. Favor a return to a related
                        // subject after a run, not adjacent identical inserts.
                        let balance = prior - totals[canonical,default:0]
                        let preference = affinity(canonical,shot:shot)-affinity(old,shot:shot)
                        let need = balance + preference*2.5
                        guard need > best, let candidate = studyView(source,key:key,cell:cell),
                              !Self.similar(existing,candidate.crop,threshold:0.56),
                              shot.cropLoss(target,crop:candidate.crop,pixels:cell) < 0.25 else { continue }
                        if id < 0 {
                            let hero = beat.pageCrops[beat.lead] ?? CGRect(x:0,y:0,width:1,height:1)
                            let main = MontageTile(rect:cells[0],source:hero)
                            if SequenceLab.redundantInsert(main:main,rect:cells[j],crop:candidate.crop,target:target) { continue }
                        }
                        let score = need * min(1,0.65+candidate.score*0.25)
                        if score > best { best = score; winner = (id,candidate) }
                    }
                }
                if let (id,choice) = winner {
                    var revised = beat
                    revised.matched[id] = choice.target
                    revised.detailCeilings[id] = choice.ceiling
                    revised.pageCrops[id] = choice.crop
                    let proposed = exposure(revised,story:story)
                    // Evaluate the final assignment. A change of rectangle may
                    // otherwise give more time to an already dominant theme.
                    func cost(_ item:Exposure) -> Double {
                        item.seconds.reduce(0) { partial,entry in
                            let (key,seconds) = entry
                            return partial + seconds*(2*(totals[key] ?? 0)+seconds)
                        }
                    }
                    if accent != .automatic || cost(proposed) < cost(view) {
                        beats[k] = revised
                        lastEdit = beat.lead
                        lastChange = k
                        view = proposed
                    }
                }
            }
            record(view,1)
            recent.append(view)
            if recent.count > (story ? 12 : 1) {
                let prior = recent.removeFirst()
                if story { record(prior,-1) }
            }
        }
    }
}

extension SequenceLabPlan.Beat {
    // Nominal layout, before playback overrides. In an inset only the
    // exposed portion of the background belongs to the main photograph.
    func screenFractions(_ slots:[CGRect]) -> [Double] {
        var areas = slots.map { $0.isEmpty ? 0.0 : Double($0.width*$0.height) }
        if layout.overlay && areas.count > 1 {
            if layout == .lens { areas[1] *= .pi/4 }
            for j in 1..<areas.count {
                let common = slots[0].intersection(slots[j])
                guard !common.isEmpty else { continue }
                areas[0] = max(0,areas[0]-min(areas[j],common.width*common.height))
            }
        }
        let sum = areas.reduce(0,+)
        return sum > 0 ? areas.map { $0/sum } : areas
    }
}
