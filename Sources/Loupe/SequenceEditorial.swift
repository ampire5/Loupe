import Foundation
import LoupeCore

extension SequenceLabPlan {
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
        let shape:CGFloat = ratio > 1.25 ? 1.32 : ratio < 0.8 ? 0.8 : 1
        let n = CGFloat(targets.count), gap:CGFloat = 0.014
        var best:CardSpread?, bestScore:CGFloat = 0
        for vertical in [false,true] {
            let height = min(vertical ? 0.34 : 0.31,(1-gap*(n+1))/n*(vertical ? 1 : aspect/shape))
            let width = height*shape/aspect
            guard height >= 0.15 else { continue }
            let size = CGSize(width:width*screen.width,height:height*screen.height)
            var crops = [beat.lead:hero]
            var reviewed = beat
            reviewed.pageCrops = [:]
            reviewed.matched = [:]
            for (j,id) in ids.dropFirst().enumerated() {
                let shot = shots[id], target = targets[j]
                guard let native = shot.nativeSize, native.width > 0, native.height > 0 else { break }
                let cap = beat.detailCeilings[id] ?? zoom
                let base = shot.detailCrop(target,in:size,zoom:cap)
                // A rectangle needs extra space to keep its corners in an oval.
                let w = max(base.width,size.width/native.width,
                            hypot(target.width,target.height*shape/shot.aspect)*1.12)
                let h = w*shot.aspect/shape
                guard max(w,h) <= 1, max(target.width/w,target.height/h) > 0.20 else { break }
                let crop = CGRect(x:min(1-w,max(0,target.midX-w/2)),y:min(1-h,max(0,target.midY-h/2)),width:w,height:h)
                guard hypot((abs(target.midX-crop.midX)+target.width/2)/w,
                            (abs(target.midY-crop.midY)+target.height/2)/h) < 0.47,
                      shot.cropLoss(target,crop:crop,pixels:size) < 0.40,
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
                    let score = n*width*height-overlap*2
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
