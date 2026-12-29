import Foundation
import LoupeCore

extension SequenceLabPlan {
    // Normalized spatial coverage. A tile on the strip contributes its
    // exposed fraction, not a full visit. A later close view can still earn
    // credit for revealing the same region at a larger display scale.
    struct Footprint {
        let source:Int
        let crop:CGRect
        let share:Double
        let seconds:Double
        let topic:String?
        let mask:SIMD4<UInt64>
        let cells:Int

        init(_ visit:Visit,share:Double,time:Double) {
            source = visit.source
            crop = visit.crop
            topic = visit.topic
            self.share = share
            seconds = time*share
            let r = crop.intersection(CGRect(x:0,y:0,width:1,height:1))
            var bits = SIMD4<UInt64>.zero
            if !r.isEmpty {
                let x = Int(r.minX*16), end = Int(ceil(r.maxX*16))
                let line = ((UInt64(1) << (end-x))-1) << x
                for y in Int(r.minY*16)..<Int(ceil(r.maxY*16)) { bits[y/4] |= line << ((y%4)*16) }
            }
            mask = bits
            cells = max(1,Self.count(bits))
        }

        static func count(_ v:SIMD4<UInt64>) -> Int {
            v[0].nonzeroBitCount+v[1].nonzeroBitCount+v[2].nonzeroBitCount+v[3].nonzeroBitCount
        }

        func fatigue(_ prior:Self) -> Double {
            guard source == prior.source else { return 0 }
            let overlap = Double(Self.count(mask & prior.mask))/Double(cells)
            let resolution = (prior.share*Double(cells))/max(0.001,share*Double(prior.cells))
            return overlap*min(1,resolution)*min(1,prior.seconds/3)
        }
    }

    enum ScriptRole { case establish, interaction, follow, detail, release }

    struct ShotOption {
        let page:Beat
        let visits:[Visit]
        let footprints:[Footprint]
        let merit:Double
        let primary:Int
        let track:Int?
        let eye:CGPoint?
        var subject:Visit { visits[primary] }
    }

    // Change on screen, independent of how many panel keys were replaced.
    // A nearly identical crop with a different zoom token is still a hold.
    static func visibleChange(_ old:[Visit],_ new:[Visit],shares:[Double]) -> Double {
        var held = 0.0
        for (j,b) in new.enumerated() {
            var same = 0.0
            for a in old where a.source == b.source {
                let overlap = a.slot.intersection(b.slot), common = a.crop.intersection(b.crop)
                guard !overlap.isEmpty, !common.isEmpty else { continue }
                let pos = overlap.width*overlap.height/max(1,a.slot.width*a.slot.height,b.slot.width*b.slot.height)
                let area = common.width*common.height/max(0.000001,a.crop.width*a.crop.height,b.crop.width*b.crop.height)
                same = max(same,pos*area*area)
            }
            held += same*shares[j]
        }
        return max(0,1-held)
    }

    // Never allow search to bypass an authored cut, a native patch, a
    // prohibited subject, a coupled spread or the projected zoom ceiling.
    func alternateFrames(_ page:Beat,views:[Visit],options:ContextSettings.Direction) -> [Beat] {
        guard page.cut == nil, !page.replay, !page.settled, page.nativeCell == nil,
              page.cameraTarget == nil, page.destination == nil, page.spread == nil,
              !page.layout.masked, page.layout != .sheet, !page.layout.isFilm,
              page.panels.count == views.count, options.policy.weight(page.directorStyle) > 0 else { return [] }
        var result = [Beat]()
        for (j,view) in views.enumerated() {
            let key = page.panels[j], shot = shots[view.source]
            let index = page.choices[view.source] ?? 0
            let implicit = j > 0 && page.inspection && shot.lenses.indices.contains(index)
            guard !page.originalFrames.contains(key), !shot.standalone,
                  let target = page.matched[key] ?? (implicit ? shot.lenses[index] : nil),
                  !target.isEmpty, !view.slot.isEmpty else { continue }
            let topic = themeKey(target,shot:shot)
            if let topic, options.priorities[topic] == 0 { continue }
            var targets = [target]
            if let topic, shot.jointSubject == nil, shot.subjects[topic] == target,
               !options.policy.pairedFace, page.panels.count == 1 {
                for region in shot.regions where region.kind == topic && !Region.overlaps(target,region.box) {
                    if max(region.box.width,region.box.height) < 0.65 { targets.append(region.box) }
                    if targets.count == 3 { break }
                }
            }
            for focus in targets {
                let pixels = view.slot.size
                let ceiling = min(zoom,page.detailCeilings[key] ?? zoom)
                let tight = shot.collectionCrop(focus,size:pixels,ceiling:ceiling)
                let loose = shot.collectionCrop(focus,size:pixels,ceiling:min(1.65,ceiling))
                let third = focus.midX < 0.5 ? 1.0/3 : 2.0/3
                let x = min(max(0,1-tight.width),max(0,focus.midX-third*tight.width))
                let offset = shot.protect(tight.offsetBy(dx:x-tight.minX,dy:0),focus:focus)
                var accepted = [view.crop]
                for proposed in [tight,loose,offset] {
                    let f = framing(shot,target:focus,crop:proposed,pixels:pixels,shown:[])
                    let crop = f.crop
                    guard f.reason == nil, f.composition >= 64,
                          crop.width*crop.height < 0.77,
                          !accepted.contains(where:{ Self.similar($0,crop,threshold:0.94) }),
                          !views.indices.contains(where:{ $0 != j && views[$0].source == view.source &&
                              Self.similar(views[$0].crop,crop,threshold:0.78) }),
                          shot.cropLoss(focus,crop:crop,pixels:pixels) < 0.3 else { continue }
                    var option = page
                    option.matched[key] = focus
                    option.pageCrops[key] = crop
                    option.framingScore = f
                    accepted.append(crop)
                    result.append(option)
                    if result.count == 6 { return result }
                }
            }
        }
        return result
    }

    func shotOption(_ page:Beat,views:[Visit],role:ScriptRole,tracks:[Int],story:Bool,
                    wow:Bool,screen:CGSize) -> ShotOption {
        let weights = page.screenFractions(views.map(\.slot))
        let seconds = readingTime(page,story:story,hold:plannedHold)
        var footprints = [Footprint]()
        var primary = 0, merit = 0.0
        var eye:CGPoint?, track:Int?
        for (j,v) in views.enumerated() {
            let shot = shots[v.source], share = weights[j]
            footprints.append(Footprint(v,share:share,time:seconds))
            let key = page.panels[j]
            let pick = page.choices[v.source] ?? 0
            let implicit = page.inspection && j > 0 && shot.lenses.indices.contains(pick)
            let fallback = v.topic.flatMap { shot.subjects[$0] } ?? shot.interaction ?? shot.focus
            let target = page.matched[key] ?? (implicit ? shot.lenses[pick] : fallback)
            let area = v.crop.width*v.crop.height
            let close = area < 0.62
            var beauty = 0.5, presence = 0.0, joint = false
            if let box = target, !box.isEmpty, !v.crop.isEmpty {
                let x = (box.midX-v.crop.minX)/v.crop.width
                let y = (box.midY-v.crop.minY)/v.crop.height
                let third = min(abs(x-1/3),abs(x-2/3))
                let balance = min(hypot(x-0.5,y-0.5),hypot(third,y-0.42))
                let f = framing(shot,target:box,crop:v.crop,pixels:v.slot.size,shown:[])
                let loss = shot.cropLoss(box,crop:v.crop,pixels:v.slot.size)
                let visible = box.intersection(v.crop)
                joint = box == shot.jointSubject && v.crop.insetBy(dx:-0.001,dy:-0.001).contains(box)
                presence = visible.isEmpty ? 0 : min(1,visible.width*visible.height/max(0.001,0.24*area))
                beauty = Double(f.composition)/100 - min(0.5,balance) - loss
                if share >= weights[primary] || j == 0 {
                    primary = j
                    eye = CGPoint(x:(v.slot.minX+x*v.slot.width)/screen.width,y:1-(v.slot.maxY-y*v.slot.height)/screen.height)
                    track = nil
                    if v.source == page.lead, let r = shot.regions.firstIndex(where:{ Region.overlaps($0.box,box) }),
                       tracks.indices.contains(r) { track = tracks[r] }
                }
            } else if weights[primary] < share { primary = j; eye = nil; track = nil }
            let fill:Double
            if v.crop == CGRect(x:0,y:0,width:1,height:1) {
                let ratio = (v.slot.width/v.slot.height)/max(0.01,shot.aspect)
                fill = min(ratio,1/ratio)
            } else {
                let visible = v.crop.intersection(CGRect(x:0,y:0,width:1,height:1))
                fill = visible.isEmpty ? 0 : visible.width*visible.height/max(0.001,area)
            }
            var score = beauty*(wow ? 48 : 23) + presence*(wow ? 29 : 8) + taste.framingBonus(area)
            score -= (1-fill)*(wow ? 48 : 30)
            if wow && v.source == page.lead && beauty >= 0.69 {
                score += 24*presence
                if close && page.panels.count == 1 { score += 18*presence }
            }
            if joint { score += wow ? 15 : 7 }
            if v.source == page.lead {
                switch role {
                case .establish,.release: score += close ? 0 : 13
                case .interaction: score += joint ? 18*presence : 0
                case .detail: score += close ? 12 : 0
                case .follow: score += close ? 5 : 0
                }
            }
            merit += score*share
        }
        if page.panels.count > 1 {
            let least = weights.min() ?? 0
            if !wow { merit += 12*least }
            if wow && role == .interaction { merit += 10*weights[primary] }
        }
        return ShotOption(page:page,visits:views,footprints:footprints,merit:merit,primary:primary,track:track,eye:eye)
    }
}

extension SequenceLabPlan {
    struct Path {
        var picks = [Int]()
        var score = 0.0
    }

    func cutValue(_ a:ShotOption,_ b:ShotOption,wow:Bool) -> Double {
        let change = Self.visibleChange(a.visits,b.visits,shares:b.footprints.map(\.share))
        let x = a.subject, y = b.subject
        var value = -max(0,0.6-change)*38
        let follow = a.track != nil && a.track == b.track
        if let p = a.eye, let q = b.eye {
            let jump = hypot(p.x-q.x,p.y-q.y)
            if follow { value += 12-22*jump }
            else if x.topic != nil && x.topic == y.topic { value += 4-10*jump }
        }
        let ratio = abs(log(max(0.001,x.crop.width)/max(0.001,y.crop.width)))
        if x.source == y.source {
            if x.repeats(y) { value -= 35 }
            else if ratio > 0.38 { value += wow ? 11 : 6 }
        } else if let av = shots[x.source].visual, let bv = shots[y.source].visual {
            let affinity = av.similarity(bv,theme:y.topic ?? "")
            let local = affinity.local ?? affinity.scene
            if local > 0.96 && affinity.scene > 0.96 && ratio < 0.18 { value -= 13 }
            else if local > 0.72 && (follow || x.topic != nil && x.topic == y.topic) { value += 6 }
        }
        return value
    }

    // Choose the dramatic arc before selecting crops. A new event, edit
    // boundary or abrupt visual break ends the search. Never reorder anchors.
    func scriptRoles(_ pages:ArraySlice<Beat>) -> [ScriptRole] {
        var peak = pages.startIndex, best = -Double.infinity
        for i in pages.indices {
            let beat = pages[i], shot = shots[beat.lead]
            var strength = Double(featurePriority(beat.lead))*2 + shot.accentConfidence
            if shot.jointSubject != nil { strength += 2 }
            if beat.inspection { strength += 1 }
            if i > pages.startIndex && pages[i-1].lead != beat.lead,
               let similarity = sceneAffinity(pages[i-1].lead,beat.lead) {
                strength += min(2,max(0,1-similarity)*5)
            }
            let progress = Double(i-pages.startIndex)/Double(max(1,pages.count-1))
            strength -= abs(progress-0.62)*3
            if strength > best { best = strength; peak = i }
        }
        return pages.indices.map { i in
            let shot = shots[pages[i].lead]
            if i == pages.startIndex && i < peak { return .establish }
            if i == peak { return shot.jointSubject == nil ? .detail : .interaction }
            if i == pages.endIndex-1 { return .release }
            if shot.jointSubject != nil && i < peak { return .interaction }
            if i > pages.startIndex && pages[i-1].lead != pages[i].lead { return .follow }
            return .detail
        }
    }

    func searchShots(_ draft:[Beat],screen:CGSize,story:Bool,options:ContextSettings.Direction) -> [Beat] {
        guard draft.count > 1, options.creativity > 0 else { return draft }
        let wow = options.profile == .wow
        #if DEBUG
        var offers = 0, switches = 0, promoted = 0
        #endif
        var output = [Beat]()
        var recent = [ShotOption]()
        var start = 0
        while start < draft.count {
            if Task.isCancelled { return draft }
            var end = start, duration = 0.0
            while end < draft.count && end-start < 12 {
                let page = draft[end]
                if end > start && !linked(draft[end-1],page,story:story) { break }
                let time = readingTime(page,story:story,hold:plannedHold)
                if end > start && duration+time > 30 { break }
                duration += time
                end += 1
                if duration >= 20 && (end == draft.count || draft[end].lead != page.lead) { break }
            }
            if start > 0 && !linked(draft[start-1],draft[start],story:story) { recent.removeAll() }
            let roles = scriptRoles(draft[start..<end])
            var tracks = [Int]()
            var beam = [Path()]
            var rows = [[ShotOption]]()
            for i in start..<end {
                if Task.isCancelled { return draft }
                var page = draft[i]
                let id = page.lead
                if i == start || draft[i-1].lead != id {
                    let regions = shots[id].regions
                    let links = i == start ? [:] : Region.links(shots[draft[i-1].lead].regions,regions)
                    let previous = tracks
                    tracks = regions.indices.map { j in links[j].map { previous[$0] } ?? (i*16+j) }
                }
                if !page.replay && !page.settled {
                    page.emphasisHold *= taste.rhythm(page.panels.count,seconds:readingTime(page,story:story))
                }
                let views = visits(page,screen:screen,story:story)
                guard !views.isEmpty, views.count == page.panels.count else { return draft }
                var alternatives = alternateFrames(page,views:views,options:options)
                    + alternateLayouts(page,screen:screen,story:story,options:options)
                if let hero = promotion(draft,at:i,screen:screen,story:story,options:options) {
                    alternatives.append(hero)
                }
                #if DEBUG
                offers += alternatives.count
                #endif
                let role = roles[i-start]
                var row = [shotOption(page,views:views,role:role,tracks:tracks,story:story,wow:wow,screen:screen)]
                for var alt in alternatives {
                    alt.editorialNote = [alt.editorialNote,"Episode · "+String(describing:role)].compactMap { $0 }.joined(separator:" · ")
                    row.append(shotOption(alt,views:visits(alt,screen:screen,story:story),role:role,tracks:tracks,story:story,wow:wow,screen:screen))
                }
                var next = [Path]()
                for (k,choice) in row.enumerated() {
                    for path in beam {
                        var trial = path
                        trial.score += choice.merit - (k == 0 ? 0 : wow ? 1 : 3)
                        let previous = path.picks.last.flatMap { rows.last?[$0] } ?? recent.last
                        if let previous { trial.score += cutValue(previous,choice,wow:wow) }
                        var fatigue = 0.0
                        for item in choice.footprints {
                            var spent = 0.0
                            for step in max(0,i-8)..<i {
                                let prior:ShotOption
                                if step < start {
                                    let pos = recent.count+step-start
                                    if pos < 0 { continue }
                                    prior = recent[pos]
                                } else { prior = rows[step-start][path.picks[step-start]] }
                                for past in prior.footprints where item.source == past.source {
                                    spent += item.fatigue(past)/Double(i-step)
                                }
                            }
                            fatigue += item.share*min(1,spent)
                        }
                        trial.score -= fatigue*(wow ? 9 : 22)
                        trial.picks.append(k)
                        next.append(trial)
                    }
                }
                next.sort { $0.score == $1.score ? $0.picks.lexicographicallyPrecedes($1.picks) : $0.score > $1.score }
                beam = Array(next.prefix(8))
                rows.append(row)
            }
            guard let winner = beam.first else { return draft }
            for (row,k) in zip(rows,winner.picks) {
                let chosen = row[k]
                #if DEBUG
                if k > 0 { switches += 1 }
                if chosen.page.panels.count < row[0].page.panels.count { promoted += 1 }
                #endif
                output.append(chosen.page)
                recent.append(chosen)
                if recent.count > 8 { recent.removeFirst() }
            }
            start = end
        }
        #if DEBUG
        if ProcessInfo.processInfo.environment["LOUPE_TRACE_VIEWS"] != nil {
            print("SEARCH",story,wow,draft.count,offers,switches,promoted)
        }
        #endif
        return output
    }

    func linked(_ a:Beat,_ b:Beat,story:Bool) -> Bool {
        guard sameScene(a,b,story:story), !a.replay, !b.replay else { return false }
        if a.lead == b.lead { return true }
        let x = shots[a.lead], y = shots[b.lead]
        if let left = x.action, let right = y.action, left != right { return false }
        return abs(x.gridNumber-y.gridNumber) == 1
    }
}

extension SequenceLabPlan {
    // Only suppress intermediate holds in manual travel. Anchor endpoints
    // remain addressable in either direction and playback keeps every phase.
    func markHolds(_ pages:[Beat],screen:CGSize,story:Bool) -> [Beat] {
        guard pages.count > 2 else { return pages }
        var result = pages
        var prior = visits(pages[0],screen:screen,story:story)
        for i in 1..<(pages.count-1) {
            if Task.isCancelled { return pages }
            let page = pages[i], current = visits(page,screen:screen,story:story)
            let shares = page.screenFractions(current.map(\.slot))
            if page.lead == pages[i-1].lead && page.lead == pages[i+1].lead,
               page.directedFraming, page.cut == nil, !page.replay, page.nativeCell == nil,
               page.spotlight == nil, page.episode?.role != .peak, page.cameraTarget == nil,
               page.destination == nil, !current.isEmpty,
               Self.visibleChange(prior,current,shares:shares) < 0.22 {
                result[i].quietStep = true
            } else { prior = current }
        }
        return result
    }
}

extension SequenceLabPlan {
    // Recompose a rectangular comparison as a whole. Keep its participants,
    // order, protected regions and the ceiling of every independent lens.
    func alternateLayouts(_ page:Beat,screen:CGSize,story:Bool,options:ContextSettings.Direction) -> [Beat] {
        let ids = page.panels
        guard (2...3).contains(ids.count), Set(ids).count == ids.count,
              !page.replay, page.nativeCell == nil, !page.settled, page.cameraTarget == nil,
              page.destination == nil, page.soloFallback == nil, !page.mirrorSides,
              page.spread?.mask ?? 0 == 0,
              [.standard,.rail,.strip,.triptych,.folio].contains(page.layout),
              options.creativity >= 45, options.policy.weight(page.directorStyle) > 0 else { return [] }
        switch page.cut {
        case .arrival,.preview: return []
        case nil,.series: break
        }
        let unit = CGSize(width:1,height:1)
        var layouts = [[CGRect]]()
        if ids.count == 2 {
            for share in [0.5,0.64] {
                layouts.append([CGRect(x:0,y:0,width:share,height:1),CGRect(x:share,y:0,width:1-share,height:1)])
            }
        } else {
            if ids.contains(~page.lead) {
                // A detail can occupy the large tile instead of repeatedly
                // pinning the same overview next to two changing inserts.
                var boxes = [CGRect(x:0,y:0,width:0.38,height:0.5),CGRect(x:0.38,y:0,width:0.62,height:1),
                             CGRect(x:0,y:0.5,width:0.38,height:0.5)]
                if let j = ids.firstIndex(of:~page.lead) { boxes.swapAt(1,j) }
                layouts.append(boxes)
            }
            for layout in [Layout.strip,.triptych,.folio] {
                if let boxes = layout.slots(ids,size:unit) { layouts.append(boxes) }
            }
        }
        let current = planningSlots(page,screen:screen,story:story)
        return layouts.compactMap { boxes -> Beat? in
            let slots = boxes.map { CGRect(x:$0.minX*screen.width,y:(1-$0.maxY)*screen.height,width:$0.width*screen.width,height:$0.height*screen.height) }
            if slots == current { return nil }
            var candidate = page
            candidate.pageCrops = [:]
            var seen = [Int:CGRect]()
            for (j,key) in ids.enumerated() {
                let id = Self.source(key), shot = shots[id], pixels = slots[j].size
                let pick = page.choices[id] ?? 0
                let implicit = j > 0 && page.inspection && shot.lenses.indices.contains(pick)
                if !page.originalFrames.contains(key),
                   let box = page.matched[key] ?? (implicit ? shot.lenses[pick] : nil) {
                    let cap = min(zoom,page.detailCeilings[key] ?? zoom)
                    let crop = shot.collectionCrop(box,size:pixels,ceiling:cap)
                    let f = framing(shot,target:box,crop:crop,pixels:pixels,shown:[])
                    guard f.composition >= 64, shot.cropLoss(box,crop:f.crop,pixels:pixels) < 0.30 else { return nil }
                    candidate.matched[key] = box
                    candidate.pageCrops[key] = f.crop
                } else {
                    guard page.originalFrames.contains(key) || page.pageCrops[key] == nil else { return nil }
                    let ratio = (pixels.width/pixels.height)/max(0.01,shot.aspect)
                    guard min(ratio,1/ratio) >= 0.56 else { return nil }
                    candidate.originalFrames.insert(key)
                }
                let crop = candidate.pageCrops[key] ?? CGRect(x:0,y:0,width:1,height:1)
                if let previous = seen[id], Self.similar(previous,crop,threshold:0.75) { return nil }
                seen[id] = crop
            }
            candidate.layout = .rail
            candidate.spread = CardSpread(aspect:screen.width/screen.height,boxes:boxes,crops:candidate.pageCrops,
                                          mask:0,reason:"Episode composition")
            candidate.framingScore = nil
            guard candidate.directorStyle == page.directorStyle else { return nil }
            return candidate
        }
    }
}

extension SequenceLabPlan {
    // A cutaway can become a full shot only if the context already has
    // its own stop and the other participants are covered elsewhere.
    func promotion(_ pages:[Beat],at i:Int,screen:CGSize,story:Bool,
                   options:ContextSettings.Direction) -> Beat? {
        let page = pages[i], id = page.lead, shot = shots[id]
        guard options.profile == .wow, options.depth >= 60, options.policy.weight(.variation) >= 100,
              closeRate != .fewer, !shot.standalone, page.panels.count > 1, page.cut == nil,
              !page.replay, !page.settled, page.destination == nil, !page.layout.isFilm,
              page.nativeCell == nil, page.cameraTarget == nil, !page.mirrorSides,
              i > 0, pages[i-1].lead == id, page.panels.contains(~id) else { return nil }
        let neighbors = pages[max(0,i-5)..<i].filter { $0.lead == id }
        guard neighbors.contains(where:{ $0.panels == [id] }),
              page.sourceSet.isSubset(of:neighbors.reduce(into:Set<Int>()) { $0.formUnion($1.sourceSet) }) else { return nil }
        let pick = page.choices[id] ?? 0
        let implicit = page.inspection && shot.lenses.indices.contains(pick)
        guard let target = page.matched[~id] ?? (implicit ? shot.lenses[pick] : nil),
              let topic = themeKey(target,shot:shot),
              shot.jointSubject == nil || target == shot.jointSubject,
              !neighbors.suffix(options.policy.gap).contains(where:{ $0.theme == topic }),
              detailTopics(motifs(id,options:options),shot:shot,policy:options.policy).contains(where:{ $0.key == topic }) else { return nil }
        let seen = neighbors.filter { $0.panels.count == 1 }.compactMap { visits($0,screen:screen,story:story).first?.crop }
        let crop = shot.collectionCrop(target,size:screen,ceiling:min(zoom,page.detailCeilings[~id] ?? zoom))
        let framed = framing(shot,target:target,crop:crop,pixels:screen,shown:seen)
        guard framed.composition >= 80, framed.novelty >= 38,
              shot.cropLoss(target,crop:framed.crop,pixels:screen) < 0.2 else { return nil }
        var hero = Beat(lead:id,panels:[id],seconds:page.seconds,chapter:page.chapter,inspection:true,
                        matched:[id:target],reach:page.reach,pageCrops:[id:crop],theme:topic,
                        phraseRole:.variation,editorialNote:"Full-screen detail",framingScore:framed)
        hero.emphasisHold = page.emphasisHold
        return hero
    }
}
