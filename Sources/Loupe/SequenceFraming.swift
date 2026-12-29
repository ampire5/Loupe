import Foundation

extension SequenceLabPlan {
    struct Framing:Equatable, Sendable {
        enum Scale:String, Sendable { case wide = "Overview", medium = "Context", close = "Close", extreme = "Extreme" }
        let crop:CGRect
        let scale:Scale
        let composition:Int
        let novelty:Int
        var reason:String? {
            if composition < 45 { return "Clipped subject or weak framing" }
            if novelty < 22 { return "Too little new detail" }
            return nil
        }
        var summary:String {
            "\(scale.rawValue) · Composition \(composition)/100 · New detail \(novelty)/100"
        }
    }

    // Compare the visible rectangle after the pixel guard. A wider field of
    // view and a tighter insert are different even with the same focal point.
    func projection(_ shot:Shot,target:CGRect,crop:CGRect,pixels:CGSize) -> CGRect {
        let sample = shot.planningSamples.first { Self.similar($0.0,target,threshold:0.76) }?.1
        let loss = shot.zoomLoss(target,native:sample?.loss) ?? 0
        return zoomGuard.adjusted(crop,image:shot.nativeSize ?? .zero,pixels:pixels,
                                  loss:loss,target:target,reading:sample)
    }

    func framing(_ shot:Shot,target:CGRect,crop:CGRect,pixels:CGSize,shown:[CGRect]) -> Framing {
        let unit = CGRect(x:0,y:0,width:1,height:1)
        let projected = projection(shot,target:target,crop:crop,pixels:pixels)
        let visible = projected.intersection(unit)
        func area(_ r:CGRect) -> Double { r.isEmpty ? 0 : r.width*r.height }
        func fraction(_ r:CGRect) -> Double { area(visible.intersection(r))/max(0.000001,area(r)) }
        let gain = sqrt(1/max(0.000001,area(visible)))
        let scale:Framing.Scale = gain < 1.12 ? .wide : gain < 1.65 ? .medium : gain < 3 ? .close : .extreme
        let fill = area(visible)/max(0.000001,area(projected))
        let margin = target.insetBy(dx:-projected.width*0.05,dy:-projected.height*0.05).intersection(unit)
        var cut = 0.0
        for box in shot.faces + shot.protectedDetails + Array(shot.subjects.values) where !box.isEmpty {
            // An intentional interior detail need not include its parent.
            if box.contains(target) || target.contains(box) { continue }
            let part = fraction(box)
            if part > 0.02 && part < 0.98 {
                cut = max(cut,(shot.faces.contains(box) ? 0.62 : 0.38)*min(1,4*(1-part)))
            }
        }
        let room = max(0,1-fraction(margin))
        // Small subjects against empty space need a closer framing.
        let occupancy = area(target.intersection(visible))/max(0.000001,area(visible))
        let empty = max(0,0.12-occupancy)*1.6
        let quality = fraction(target) < 0.98 ? 0 : max(0,1-cut-empty-min(0.25,room)-0.4*(1-fill))
        var change = 1.0
        for prior in shown + [unit] {
            let old = prior.intersection(unit)
            let overlap = area(old.intersection(visible))/max(0.000001,area(old),area(visible))
            change = min(change,1-overlap)
        }
        return Framing(crop:projected,scale:scale,composition:Int((100*quality).rounded()),
                       novelty:Int((100*change).rounded()))
    }

    struct Visit {
        let source:Int
        let slot:CGRect
        let crop:CGRect
        let topic:String?

        func repeats(_ other:Visit) -> Bool {
            guard source == other.source, SequenceLabPlan.similar(crop,other.crop,threshold:0.82) else { return false }
            let common = slot.intersection(other.slot)
            return !common.isEmpty && common.width*common.height >=
                0.75*max(slot.width*slot.height,other.slot.width*other.slot.height)
        }
    }

    func planningSlots(_ page:Beat,screen:CGSize,story:Bool) -> [CGRect] {
        let ids = page.panels
        if page.layout.customSpread, let spread = page.spread { return spread.slots(screen) }
        if case .series = page.cut, page.layout == .standard, !ids.isEmpty {
            let order = ids.sorted(), width = screen.width/CGFloat(ids.count)
            return ids.map { CGRect(x:CGFloat(order.firstIndex(of:$0) ?? 0)*width,y:0,width:width,height:screen.height) }
        }
        if let slots = page.layout.slots(ids,size:screen) { return slots }
        if story && !page.inspection && page.cut == nil && (2...3).contains(ids.count) {
            return SequenceLab.storySlots(aspects:ids.map { shots[Self.source($0)].aspect },size:screen,share:page.leadShare)
        }
        return SequenceLab.slots(count:ids.count,size:screen,share:page.leadShare,
                                 fraction:1,nested:story && !page.inspection,columns:page.columns)
    }

    func visits(_ page:Beat,screen:CGSize,story:Bool) -> [Visit] {
        let cells = planningSlots(page,screen:screen,story:story)
        let unit = CGRect(x:0,y:0,width:1,height:1)
        return zip(page.panels,cells).enumerated().map { j,item in
            let (key,cell) = item
            let id = Self.source(key), shot = shots[id], index = page.choices[id] ?? 0
            let implicit = page.inspection && j > 0 && shot.lenses.indices.contains(index)
            let target = page.matched[key] ?? (implicit ? shot.lenses[index] : nil)
            var crop = unit
            if !page.originalFrames.contains(key) {
                crop = page.pageCrops[key] ?? target.map {
                    shot.detailCrop($0,in:cell.size,zoom:page.detailCeilings[key] ?? zoom)
                } ?? page.destination ?? unit
                if let target {
                    crop = projection(shot,target:target,crop:crop,pixels:cell.size)
                }
            }
            return Visit(source:id,slot:cell,crop:crop,topic:target.flatMap { themeKey($0,shot:shot) } ?? page.theme)
        }
    }
}

extension SequenceLabPlan {
    // The editorial draft can supply inserts without a theme. Evaluate those
    // against the last few *accepted* pages too, after slot sizes are known.
    func refineInserts(_ draft:[Beat],screen:CGSize,depth:Int,story:Bool) -> [Beat] {
        var result = [Beat]()
        var history = [[Visit]]()
        for var page in draft {
            if Task.isCancelled { return draft }
            if let previous = result.last, previous.chapter != page.chapter ||
               shots[previous.lead].url.deletingLastPathComponent() != shots[page.lead].url.deletingLastPathComponent() {
                history.removeAll(keepingCapacity:true)
            }
            var current = visits(page,screen:screen,story:story)
            // A different theme alone does not make an identical still a new stop.
            func comparable(_ beat:Beat) -> Bool {
                beat.cut == nil && beat.destination == nil && beat.cameraTarget == nil &&
                beat.spread == nil && beat.nativeCell == nil && !beat.replay && !beat.settled &&
                beat.sceneRole != .accent && (beat.inspection || !beat.pageCrops.isEmpty || !beat.matched.isEmpty)
            }
            if let previous = result.last, let prior = history.last,
               comparable(previous), comparable(page), previous.lead == page.lead,
               previous.panels == page.panels, previous.layout == page.layout,
               previous.mirrorSides == page.mirrorSides, current.count == page.panels.count,
               prior.count == current.count, current.contains(where:{ $0.crop.width*$0.crop.height < 0.75 }),
               zip(prior,current).allSatisfy({ a,b in
                   a.slot == b.slot && a.source == b.source && Self.similar(a.crop,b.crop,threshold:0.87)
               }) {
                result[result.count-1].skippedDetail = "Repeated layout and framing"
                continue
            }
            let optional = page.inspection && page.layout == .standard && !page.replay &&
                page.cut == nil && page.spread == nil && !page.settled && page.destination == nil &&
                page.nativeCell == nil && page.cameraTarget == nil && page.sceneRole != .accent
            var skipped:String?
            var accepted = false
            if optional {
                for j in current.indices where j > 0 || current.count == 1 {
                    let token = page.panels[j], view = current[j], shot = shots[view.source]
                    let pick = page.choices[view.source] ?? 0
                    guard !page.originalFrames.contains(token),
                          let target = page.matched[token] ?? (j > 0 && shot.lenses.indices.contains(pick) ? shot.lenses[pick] : nil),
                          !target.isEmpty else { accepted = true; continue }
                    let prior = history.flatMap { $0 }.filter { view.source == $0.source }
                    let repeated = prior.contains { view.repeats($0) }
                    let adjacent = history.last?.contains { view.repeats($0) } == true
                    let sameScale = prior.filter { $0.slot.width/$0.crop.width >= view.slot.width/view.crop.width*0.8 }
                    let score = framing(shot,target:target,crop:view.crop,pixels:view.slot.size,shown:sameScale.map(\.crop))
                    // A shared view can be the only context for later details.
                    // An adjacent duplicate still has no second purpose.
                    if target == shot.jointSubject && !adjacent {
                        accepted = true
                        if page.framingScore == nil { page.framingScore = score }
                        continue
                    }
                    let streak = view.topic != nil && history.suffix(3).count == 3 && history.suffix(3).allSatisfy { previous in
                        previous.contains { $0.topic == view.topic && $0.source != view.source &&
                            Self.similar($0.crop,view.crop,threshold:0.72) }
                    }
                    if !repeated && score.reason == nil && !streak {
                        accepted = true
                        if page.framingScore == nil { page.framingScore = score }
                        continue
                    }
                    // Try another scale of the same subject. Do not replace
                    // the chosen motif, borrow subjects or exceed its ceiling.
                    let cap = page.detailCeilings[token] ?? Beat.lensZoom(zoom,study:depth >= 75,cell:j)
                    let reason = repeated ? "Repeated framing" : streak ? "Repeated visual rhythm" : score.reason ?? "Weak detail"
                    var replacement:(CGRect,Framing)?
                    if depth >= 60 && cap > 1 && (!adjacent || view.source != page.lead) {
                        for factor in [cap,min(cap,2),min(cap,1.5)] {
                            let crop = shot.collectionCrop(target,size:view.slot.size,ceiling:factor)
                            let next = framing(shot,target:target,crop:crop,pixels:view.slot.size,shown:prior.map(\.crop))
                            guard next.reason == nil, next.novelty > 32, next.composition >= 60,
                                  !Self.similar(next.crop,view.crop,threshold:0.78),
                                  shot.cropLoss(target,crop:crop,pixels:view.slot.size) < 0.35 else { continue }
                            if j > 0 && view.source == page.lead,
                               view.slot.width/next.crop.width < current[0].slot.width/current[0].crop.width*1.25 { continue }
                            if let old = replacement, old.1.composition+old.1.novelty >= next.composition+next.novelty { continue }
                            replacement = (crop,next)
                        }
                    }
                    if let (crop,next) = replacement {
                        page.pageCrops[token] = crop
                        current[j] = Visit(source:view.source,slot:view.slot,crop:next.crop,topic:view.topic)
                        page.framingScore = next
                        page.skippedDetail = reason
                        accepted = true
                    } else {
                        skipped = reason
                    }
                }
            }
            // A repeated support cell alone cannot veto a new comparison,
            // a distinct subject in another slot, or the only anchor visit.
            if let skipped, !accepted, result.last?.lead == page.lead,
               page.sourceSet == [page.lead] || (page.panels.count == 2 && history.last?.contains(where:{
                   current.last?.repeats($0) == true
               }) == true) {
                result[result.count-1].skippedDetail = skipped
                continue
            }
            history.append(current)
            if history.count > 5 { history.removeFirst() }
            result.append(page)
        }
        return result
    }
}
