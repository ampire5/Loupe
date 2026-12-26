import Foundation
import LoupeCore

extension SequenceLabPlan {
    private func ovalCrop(_ shot:Shot,target:CGRect,size:CGSize,shape:CGFloat,cap:CGFloat) -> CGRect? {
        guard let native = shot.nativeSize, native.width > 0, native.height > 0 else { return nil }
        let base = shot.detailCrop(target,in:size,zoom:cap)
        // A rectangle needs extra space to keep its corners in an oval.
        let w = max(base.width,size.width/native.width,
                    hypot(target.width,target.height*shape/shot.aspect)*1.12)
        let h = w*shot.aspect/shape
        guard max(w,h) <= 1, max(target.width/w,target.height/h) > 0.20 else { return nil }
        let crop = CGRect(x:min(1-w,max(0,target.midX-w/2)),y:min(1-h,max(0,target.midY-h/2)),width:w,height:h)
        guard hypot((abs(target.midX-crop.midX)+target.width/2)/w,
                    (abs(target.midY-crop.midY)+target.height/2)/h) < 0.47,
              shot.cropLoss(target,crop:crop,pixels:size) < 0.40 else { return nil }
        return crop
    }

    // Restore a point of interest lost to a close composition without
    // changing the lead camera or adding another source to the decode queue.
    func outsideInset(_ beat:Beat,screen:CGSize) -> Beat? {
        let id = beat.lead, shot = shots[id]
        guard beat.panels == [id], beat.layout == .standard, !beat.replay,
              beat.sceneRole != .release, beat.destination == nil, !beat.widthApproach,
              beat.cut == nil, beat.nativeCell == nil, let main = beat.pageCrops[id],
              main.width > 0, main.height > 0, main.width*main.height < 0.72,
              screen.height > 0, abs(main.width*shot.aspect/main.height-screen.width/screen.height) < 0.005,
              let anchor = ([beat.matched[id],shot.focus].compactMap { $0 } + shot.lenses)
                .first(where:{ !$0.isEmpty && main.contains($0) }) else { return nil }
        let targets = [shot.interaction].compactMap { $0 } + shot.faces + shot.probeTargets
        for target in targets.prefix(12) where !target.isEmpty {
            guard !main.intersects(target.insetBy(dx:-target.width*0.1,dy:-target.height*0.1)),
                  shot.legibilityLoss(target) < 0.35 else { continue }
            if let owner = shot.instances?.owner(of:anchor), let other = shot.instances?.owner(of:target),
               owner != other && target != shot.interaction { continue }
            let ratio = shot.aspect*target.width/target.height
            let natural = min(1.65,max(0.60,abs(ratio-1) < 0.18 ? 1 : ratio))
            var best:(CGRect,CGRect,CGFloat)?
            for shape:CGFloat in [natural,0.65,1.55,1] {
                guard let slot = shot.lensFrame(crop:main,screen:screen,preferRight:anchor.midX < main.midX,
                                                anchor:anchor,shape:shape),
                      let crop = ovalCrop(shot,target:target,size:slot.size,shape:shape,cap:zoom) else { continue }
                let score = slot.width*slot.height/(crop.width*crop.height) * (shape == natural ? 1.12 : 1)
                if score > (best?.2 ?? 0) { best = (slot,crop,score) }
            }
            guard let (slot,crop,_) = best else { continue }
            let size = slot.size
            let box = CGRect(x:(slot.midX-size.width/2)/screen.width,y:(slot.midY-size.height/2)/screen.height,
                             width:size.width/screen.width,height:size.height/screen.height)
            var page = beat
            page.panels = [id,~id]
            page.soloFallback = main
            page.layout = .framing
            page.matched[~id] = target
            page.pageCrops[~id] = crop
            page.spread = CardSpread(aspect:screen.width/screen.height,
                                     boxes:[CGRect(x:0,y:0,width:1,height:1),box],
                                     crops:page.pageCrops,mask:38,reason:"Outside the frame")
            page.emphasisHold = max(page.emphasisHold,1.12)
            return page
        }
        return nil
    }

    // Replace a rectangular comparison only when every detail reads inside
    // the ellipse and the row sits on the main photograph, clear of its focus.
    func medallions(_ beat:Beat, screen:CGSize, previous:Beat?) -> CardSpread? {
        let ids = beat.panels
        guard (3...7).contains(ids.count), ids.first == beat.lead, Set(ids).count == ids.count,
              ids.allSatisfy({ $0 >= 0 }), beat.nativeCell == nil, !beat.replay,
              beat.destination == nil, screen.width > screen.height, screen.height > 0,
              beat.layout.isFilm || beat.layout == .strip || beat.layout == .triptych,
              beat.isCollection, let focus = shots[beat.lead].pageSubject else { return nil }
        let lead = shots[beat.lead], aspect = screen.width/screen.height
        let unit = CGRect(x:0,y:0,width:1,height:1)
        let keep = lead.columnGuard(focus.union(beat.matched[beat.lead] ?? focus))
        var hero = lead.columnCrop(screen,target:nil,zoom:zoom) ?? lead.wideCrop(in:screen,zoom:zoom)
        if let prior = previous, prior.panels == [beat.lead], prior.destination == nil,
           let old = prior.pageCrops[beat.lead], old.contains(keep) { hero = old }
        guard let hero, hero.insetBy(dx:-0.001,dy:-0.001).contains(keep),
              max(hero.width,hero.height) < 1.14 else { return nil }
        var targets = [CGRect]()
        for id in ids.dropFirst() {
            let shot = shots[id]
            guard let box = beat.matched[id] ?? beat.theme.flatMap({ shot.subjects[$0] }) ?? shot.focus,
                  !box.isEmpty, shot.legibilityLoss(box) < 0.35 else { return nil }
            targets.append(box)
        }
        let ratios = zip(ids.dropFirst(),targets).map { shots[$0].aspect*$1.width/$1.height }.sorted()
        let ratio = ratios[ratios.count/2]
        let preferred:CGFloat = ratio > 1.25 ? 1.32 : ratio < 0.8 ? 0.8 : 1
        let n = CGFloat(targets.count), gap:CGFloat = 0.014
        var best:CardSpread?, bestScore:CGFloat = 0
        // Keep the original row as a candidate. Try taller or wider
        // apertures against the actual clear region on each side.
        let variants:[(Bool,CGFloat,CGFloat)] = [false,true].flatMap { vertical -> [(Bool,CGFloat,CGFloat)] in
            [(vertical,preferred,vertical ? 0.34 : 0.31),
             (vertical,preferred,0.42),(vertical,0.64,0.46),(vertical,1.55,0.36)]
        }
        for (vertical,shape,ceiling) in variants {
            let height = min(ceiling,(1-gap*(n+1))/n*(vertical ? 1 : aspect/shape))
            let width = height*shape/aspect
            guard height >= 0.15 else { continue }
            let size = CGSize(width:width*screen.width,height:height*screen.height)
            var crops = [beat.lead:hero]
            var reviewed = beat
            reviewed.pageCrops = [:]
            reviewed.matched = [:]
            for (j,id) in ids.dropFirst().enumerated() {
                let shot = shots[id], target = targets[j]
                guard let crop = ovalCrop(shot,target:target,size:size,shape:shape,cap:beat.detailCeilings[id] ?? zoom),
                      !repeatsFilmView(id,target:target,crop:crop,in:reviewed,against:ids[1..<(j+1)]) else { break }
                reviewed.matched[id] = target
                reviewed.pageCrops[id] = crop
                crops[id] = crop
            }
            guard crops.count == ids.count else { continue }
            let length = n*(vertical ? height : width)+(n-1)*gap
            for far in [true,false] {
                for alignment:CGFloat in [0.5,0,1] {
                    let origin = gap+(1-length-2*gap)*alignment
                    var boxes = [unit], overlap:CGFloat = 0
                    let protected = [keep]+lead.protectedDetails.filter { $0.width*$0.height < 0.5 }
                    for j in targets.indices {
                        let x = vertical ? (far ? 1-gap-width : gap) : origin+CGFloat(j)*(width+gap)
                        let y = vertical ? origin+CGFloat(j)*(height+gap) : (far ? 1-gap-height : gap)
                        let box = CGRect(x:x,y:y,width:width,height:height)
                        let region = CGRect(x:hero.minX+x*hero.width,y:hero.minY+y*hero.height,
                                            width:width*hero.width,height:height*hero.height)
                        guard unit.contains(region), !protected.contains(where:{ r in
                            let dx = max(0,abs(region.midX-r.midX)-r.width/2)
                            let dy = max(0,abs(region.midY-r.midY)-r.height/2)
                            return hypot(dx/region.width,dy/region.height) < 0.55
                        }) else { break }
                        for band in lead.silhouette where band.intersects(region) {
                            let shared = band.intersection(region)
                            overlap += shared.width*shared.height
                        }
                        boxes.append(box)
                    }
                    let suitability = min(shape/preferred,preferred/shape)
                    let score = n*width*height*(0.5+0.5*suitability)-overlap*2
                    if boxes.count == ids.count, score > bestScore {
                        bestScore = score
                        best = CardSpread(aspect:aspect,boxes:boxes,crops:crops,mask:38,
                                          reason:shape == 1 ? "Circular film" : "Oval film")
                    }
                }
            }
        }
        return best
    }

    // Keep an established hero still across a change of side photographs.
    // The slot and the protected region must both survive the edit.
    func carryLead(_ page:inout Beat, from prior:Beat) {
        let id = page.lead
        if prior.lead == id, prior.spread?.mask == 38, page.panels == [id], page.overview,
           !page.inspection, page.matched.isEmpty, page.cut == nil, !page.replay,
           page.destination == nil, page.nativeCell == nil, let crop = prior.pageCrops[id] {
            // Let the cameos leave without moving the underlying photograph.
            page.pageCrops[id] = crop
            page.emphasisHold = max(page.emphasisHold,1.12)
            return
        }
        guard prior.lead == id, prior.panels != page.panels, prior.destination == nil,
              page.destination == nil, !page.inspection, !prior.inspection,
              !page.replay, !prior.replay, page.nativeCell == nil, prior.nativeCell == nil,
              let a = prior.spread, let b = page.spread, a.boxes.first == b.boxes.first,
              a.mask == 0, b.mask == 0, let old = prior.pageCrops[id], let new = page.pageCrops[id],
              Self.similar(old,new,threshold:0.80), let target = shots[id].pageSubject,
              old.contains(shots[id].columnGuard(target)), old.width <= new.width*1.04 else { return }
        page.pageCrops[id] = old
        page.spread = CardSpread(aspect:b.aspect,boxes:b.boxes,crops:page.pageCrops,mask:0,reason:"Held lead")
    }
}

extension SequenceLabPlan {
    // Reframe an existing inspection. A loupe must enlarge its target relative
    // to its actual projected size, including margins on a fitted background.
    func directedInset(_ draft:Beat,screen:CGSize) -> Beat? {
        let id = draft.lead
        guard draft.panels == [id,~id], draft.nativeCell == nil, draft.layout == .standard,
              draft.cut == nil, draft.destination == nil, draft.inspection,
              screen.width > 0, screen.height > 0 else { return nil }
        let shot = shots[id], index = draft.choices[id] ?? 0
        guard let target = draft.matched[~id] ?? (shot.lenses.indices.contains(index) ? shot.lenses[index] : nil),
              !target.isEmpty, shot.aspect > 0, shot.legibilityLoss(target) < 0.3 else { return nil }
        let fit = min(screen.width/shot.aspect,screen.height)
        let w = screen.width/(fit*shot.aspect), h = screen.height/fit
        let main = CGRect(x:(1-w)/2,y:(1-h)/2,width:w,height:h)
        let ratio = target.width*shot.aspect/target.height
        let shape = abs(ratio-1) < 0.2 ? 1 : min(1.55,max(0.65,ratio))
        guard let slot = shot.lensFrame(crop:main,screen:screen,preferRight:target.midX < 0.5,anchor:target,shape:shape),
              let crop = ovalCrop(shot,target:target,size:slot.size,shape:shape,cap:zoom),
              slot.width*w/(screen.width*crop.width) >= 1.85 else { return nil }
        let box = CGRect(x:slot.minX/screen.width,y:slot.minY/screen.height,
                         width:slot.width/screen.width,height:slot.height/screen.height)
        var page = draft
        page.matched[~id] = target
        page.pageCrops = [id:main,~id:crop]
        page.layout = .framing
        page.soloFallback = main
        page.spread = CardSpread(aspect:screen.width/screen.height,
            boxes:[CGRect(x:0,y:0,width:1,height:1),box],crops:page.pageCrops,mask:38,reason:"Magnified detail")
        page.editorialNote = "Context and enlarged detail"
        return page
    }
}
