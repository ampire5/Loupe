import Foundation
import LoupeCore

extension SequenceLabPlan {
    // Replace one existing inspection in a phrase. No extra source, stop,
    // or camera move. Story uses chapter-local groups of reading beats.
    func nativeAccents(_ beats:inout [Beat],story:Bool,detail:ContextSettings.Detail) {
        guard nativeRate != .off, mix != .profile, detail.explores, allowsCloseUps, zoom > 1,
              emphasis != .wide || prefersDetail, let screen = screenPixels,
              screen.width > 0, screen.height > 0 else { return }
        let group = nativeRate == .often ? 7 : nativeRate == .rare ? 24 : 12
        let gap = nativeRate == .often ? 4 : nativeRate == .rare ? 12 : 6
        if !story, nativeRate == .rare, let first = beats.first,
           WindowSchedule.block(gridNumber:shots[first.lead].gridNumber) % 2 != 0 { return }
        var start = 0
        var last:Int?
        var lastPrint:ViewPrint?
        while start < beats.count {
            if Task.isCancelled { return }
            var end = start+1
            while end < beats.count {
                if story {
                    if end-start >= group || beats[end].chapter != beats[start].chapter { break }
                } else if nativeRate == .often, (shots[beats[start].lead].gridNumber-1)%WindowSchedule.blockSize < 3,
                          (shots[beats[end].lead].gridNumber-1)%WindowSchedule.blockSize >= 3 { break }
                end += 1
            }
            var best:(index:Int,slot:Int,target:CGRect,crop:CGRect,cap:CGFloat,score:Double,framing:Framing)?
            for k in start..<end {
                let b = beats[k]
                guard b.layout == .standard, b.cut == nil, !b.replay, !b.settled,
                      b.destination == nil, b.inspection || (!story && b.panels.contains(~b.lead)),
                      (2...3).contains(b.panels.count),
                      last.map({ k-$0 >= gap }) ?? true else { continue }
                let cells = SequenceLab.slots(count:b.panels.count,size:screen,share:b.leadShare,
                                              fraction:1,nested:false,columns:b.columns)
                for j in b.panels.indices.dropFirst() {
                    let id = b.panels[j], source = Self.source(id), shot = shots[source]
                    let cell = cells[j].size
                    guard !shot.standalone, let size = shot.nativeSize, min(size.width,size.height) > 0,
                          let map = shot.quality, min(cell.width,cell.height) > 0 else { continue }
                    let edge = max(size.width,size.height)
                    if edge > 8192 && !["jpg","jpeg","jxl"].contains(shot.url.pathExtension.lowercased()) { continue }
                    let fit = min(cell.width/size.width,cell.height/size.height)
                    let screenFit = min(screen.width/size.width,screen.height/size.height)
                    let pick = b.choices[source] ?? 0
                    let old = b.matched[id] ?? (shot.lenses.indices.contains(pick) ? shot.lenses[pick] : nil)
                    let keys = Set(shot.featureKeys + [SubjectKind.face.rawValue] +
                        [shot.actionSubject,b.theme,b.companion,old.flatMap { themeKey($0,shot:shot) }].compactMap { $0 })
                    for key in keys.sorted() {
                        guard let target = shot.subjects[key], !target.isEmpty,
                              Self.readable(target,on:map,local:true), shot.legibilityLoss(target) < 0.21 else { continue }
                        // Isolate only a related subject. Keep a wide view of
                        // the action available when cutting away to a detail.
                        let linked = key == b.theme || key == b.companion || target == shot.interaction
                        if !linked && target != old && (id >= 0 || !b.overview && !b.inspection) { continue }
                        // On a very large photo a full-screen zoom multiple
                        // can still undersample a small insert. Stop at 1:1.
                        // Allow slight oversampling only with strong evidence.
                        let boost = shot.legibilityLoss(target) < 0.08
                        let scale = edge > 8192 ? 1 : min(boost ? 1.12 : 1,zoom*screenFit)
                        guard scale/fit >= 1.65 else { continue }
                        let w = cell.width/(size.width*scale), h = cell.height/(size.height*scale)
                        let x = ((target.midX-w/2)*size.width).rounded()/size.width
                        let y = ((target.midY-h/2)*size.height).rounded()/size.height
                        let shape = CGRect(x:max(0,min(1-w,x)),y:max(0,min(1-h,y)),width:w,height:h)
                        let crop = shot.protect(shape,focus:target)
                        let margin = target.insetBy(dx:-target.width*0.075,dy:-target.height*0.075)
                        let area = target.width*target.height/(crop.width*crop.height)
                        let actual = cell.width/(size.width*crop.width)
                        guard actual >= 0.95, crop.contains(margin), max(crop.width,crop.height) <= 1,
                              area >= 0.10, shot.cropLoss(target,crop:crop,pixels:cell) < 0.24 else { continue }
                        let prior = b.pageCrops[id] ?? old.map { shot.detailCrop($0,in:cell,zoom:b.detailCeilings[id] ?? zoom) }
                        let assessment = framing(shot,target:target,crop:crop,pixels:cell,shown:[prior].compactMap { $0 })
                        guard assessment.reason == nil, assessment.novelty >= 35 else {
                            beats[k].skippedDetail = "Extreme · " + (assessment.reason ?? "Insufficient gain")
                            continue
                        }
                        if id < 0 {
                            let hero = b.pageCrops[b.lead] ?? CGRect(x:0,y:0,width:1,height:1)
                            guard cell.width/crop.width >= cells[0].width/hero.width*1.65 else { continue }
                        }
                        let weight = linked ? 1.5 : target == old ? 1.15 : 1
                        let fingerprint = ViewPrint(source,shot:shot,crop:crop,theme:key)
                        if let lastPrint, lastPrint.id != source, lastPrint.repeats(fingerprint), k-(last ?? 0) < 12 { continue }
                        var bias = b.sceneRole == .accent ? 1.45 : b.sceneRole == .release ? 0.50 : 1.0
                        // At a Window boundary the preceding edit may not be
                        // resident. Compare the homologous view in the earlier
                        // source without replanning an adjacent phrase.
                        if !story, source > 0, source < 2+(beats.first?.lead ?? 0) {
                            let prior = shots[source-1]
                            if let anchor = prior.subjects[key], Self.similar(anchor,target,threshold:0.60),
                               fingerprint.repeats(ViewPrint(source-1,shot:prior,crop:crop,theme:key)) { bias *= 0.35 }
                        }
                        let score = bias*weight*affinity(key,shot:shot)*(1-shot.legibilityLoss(target)) *
                            sqrt(min(0.45,area)) * (b.panels.count == 2 ? 1.1 : 1)
                        let merit = score * Double(assessment.composition+assessment.novelty)/200
                        if merit > (best?.score ?? 0) { best = (k,j,target,crop,actual/fit,merit,assessment) }
                    }
                }
            }
            if let best {
                let id = beats[best.index].panels[best.slot]
                beats[best.index].nativeCell = best.slot
                beats[best.index].framingScore = best.framing
                beats[best.index].skippedDetail = nil
                beats[best.index].matched[id] = best.target
                beats[best.index].pageCrops[id] = best.crop
                beats[best.index].detailCeilings[id] = best.cap
                let source = Self.source(id)
                lastPrint = ViewPrint(source,shot:shots[source],crop:best.crop,theme:themeKey(best.target,shot:shots[source]))
                last = best.index
            }
            start = end
        }
    }
}

extension SequenceLabPlan {
    // Edit only optional detail views. Never remove the last visit to a
    // photograph, a comparison with another source, or a chapter boundary.
    func adjustCloseUps(_ beats:inout [Beat],story:Bool) {
        guard closeRate != .normal, mix != .profile, allowsCloseUps, !beats.isEmpty else { return }
        var edit = [Beat]()
        var start = 0, lastAdded = -3, eligible = 0
        while start < beats.count {
            if Task.isCancelled { return }
            let lead = beats[start].lead
            var end = start+1
            while end < beats.count, beats[end].lead == lead, beats[end].chapter == beats[start].chapter { end += 1 }
            var run = Array(beats[start..<end])
            if closeRate == .fewer {
                if run.contains(where:{ !$0.panels.contains(~lead) }) {
                    run.removeAll { b in
                        guard b.cut == nil, !b.settled, !b.replay, b.destination == nil,
                              b.panels == [lead,~lead], b.chapterRole == nil else { return false }
                        eligible += 1
                        return eligible.isMultiple(of:2)
                    }
                }
            } else if edit.count-lastAdded >= 3, !fullPage(lead),
                      !run.contains(where:{ $0.replay }),
                      let base = run.first, !base.isCollection, !base.settled, base.cut == nil, !story || end < beats.count && beats[end].chapter == base.chapter,
                      var extra = spotlight([lead],excluding:run,chapter:base.chapter,avoidAll:true) {
                extra.reach = base.reach
                lastAdded = edit.count+1
                run.insert(extra,at:1)
            }
            edit += run
            start = end
        }
        beats = edit
    }
}
