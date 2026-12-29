import Foundation
import LoupeCore

extension ForegroundMap {
    // A few pixels at the edge of a photo can expand the envelope to the
    // whole image. For composition only, retain coherent occupied cells.
    // The diagnostic overlay and the renderer keep the original bits.
    func occupiedRows() -> [CGRect] {
        let side = Self.side/8
        var mass = [Int](repeating:0,count:side*side)
        bits.withUnsafeBytes { (p:UnsafeRawBufferPointer) in
            for i in 0..<side*Self.side {
                mass[i/(side*8)*side+i%side] += p[i].nonzeroBitCount
            }
        }
        var rows = [CGRect]()
        for y in 0..<side {
            var first = side, last = -1
            for x in 0..<side {
                let i = y*side+x
                guard mass[i] >= 20 else { continue }
                let horizontal = (x > 0 ? mass[i-1] : 0)+(x+1 < side ? mass[i+1] : 0)
                let vertical = (y > 0 ? mass[i-side] : 0)+(y+1 < side ? mass[i+side] : 0)
                guard horizontal+vertical >= 85 else { continue }
                first = min(first,x)
                last = max(last,x)
            }
            if last >= first {
                rows.append(CGRect(x:CGFloat(first)/CGFloat(side),y:CGFloat(y)/CGFloat(side),
                                   width:CGFloat(last-first+1)/CGFloat(side),height:1/CGFloat(side)))
            }
        }
        return rows
    }
}

extension SequenceLabPlan.Shot {
    // Treat labeled boxes as hard protection. For an overview, also
    // preserve the core silhouette. A detail can leave the rest offscreen.
    func occupiedCrop(cell:CGSize, target:CGRect?, detail:Bool, zoom:CGFloat) -> CGRect? {
        guard !standalone, cell.width > 0, cell.height > 0, aspect > 0, zoom > 1,
              let nativeSize, nativeSize.width > 0 else { return nil }
        let unit = CGRect(x:0,y:0,width:1,height:1)
        let ratio = cell.width/cell.height/aspect
        var keep = (target ?? pageSubject ?? focus ?? .null).intersection(unit)
        if !detail {
            for r in faces + portraitBounds + protectedDetails { keep = keep.union(r) }
            if let interaction { keep = keep.union(interaction) }
            let rows = silhouette
            if !rows.isEmpty {
                // Ignore a lone projecting row at the extremities. Physical
                // landmarks and annotations remain protected independently.
                let rank = rows.count >= 12 ? 1 : 0
                let x = rows.map(\.minX).sorted()[rank]
                let end = rows.map(\.maxX).sorted(by:>)[rank]
                if end > x, end-x < 0.94 {
                    let bounds = rows.reduce(CGRect.null) { $0.union($1) }
                    keep = keep.union(CGRect(x:x,y:bounds.minY,width:end-x,height:bounds.height))
                }
            }
        }
        guard !keep.isEmpty else { return nil }
        let pad:CGFloat = detail ? 0.045 : 0.022
        keep = keep.insetBy(dx:-pad/aspect,dy:-pad).intersection(unit)
        let fit = max(1,ratio)
        let width = min(fit,max(keep.width,keep.height*ratio,min(1,ratio),
                                cell.width/nativeSize.width,fit/min(zoom,detail ? 3.2 : 1.85)))
        let height = width/ratio
        func start(_ mid:CGFloat,_ span:CGFloat) -> CGFloat {
            span >= 1 ? (1-span)/2 : min(1-span,max(0,mid-span/2))
        }
        let r = CGRect(x:start(keep.midX,width),y:start(keep.midY,height),width:width,height:height)
        guard r.insetBy(dx:-0.0001,dy:-0.0001).contains(keep) else { return nil }
        return r
    }

    // A close-up that almost includes another related region can slide
    // without changing scale. Avoid exposing a new clipped face on the way.
    func slide(_ original:CGRect, toward target:CGRect) -> CGRect {
        guard let map = instances, let owner = map.owner(of:target), !original.isEmpty,
              max(original.width,original.height) <= 1.25 else { return original }
        let required = target.insetBy(dx:-0.025*original.width,dy:-0.025*original.height)
            .intersection(CGRect(x:0,y:0,width:1,height:1))
        var crop = original
        for box in portraitBounds + protectedDetails {
            guard map.owner(of:box) == owner, !crop.contains(box) else { continue }
            let part = crop.intersection(box)
            guard !part.isEmpty, part.width*part.height > box.width*box.height*0.5 else { continue }
            let pad = box.insetBy(dx:-0.012,dy:-0.012).intersection(CGRect(x:0,y:0,width:1,height:1))
            let dx = max(0,pad.maxX-crop.maxX)+min(0,pad.minX-crop.minX)
            let dy = max(0,pad.maxY-crop.maxY)+min(0,pad.minY-crop.minY)
            let moved = crop.offsetBy(dx:dx,dy:dy)
            guard abs(moved.midX-original.midX) < original.width*0.14,
                  abs(moved.midY-original.midY) < original.height*0.14,
                  moved.minX >= min(0,original.minX), moved.maxX <= max(1,original.maxX),
                  moved.minY >= min(0,original.minY), moved.maxY <= max(1,original.maxY),
                  moved.contains(required), moved.insetBy(dx:-0.0001,dy:-0.0001).contains(pad),
                  (faces+portraitBounds+protectedDetails).allSatisfy({ r in
                      !moved.intersects(r) || moved.contains(r) || (!crop.contains(r) && crop.intersects(r))
                  }) else { continue }
            crop = moved
        }
        return crop
    }
}

extension SequenceLabPlan {
    // Resolve the actual slots after the director has finished substituting
    // panels. Never trade a close view for a smaller-scale overview.
    func occupy(_ page:inout Beat,screen:CGSize,story:Bool) {
        let ids = page.panels
        guard ids.count >= 2, !page.replay, page.destination == nil, page.nativeCell == nil,
              page.spread == nil, !page.layout.masked else { return }
        if page.layout == .triptych, let spread = landscapeTriptych(page,screen:screen) {
            page.layout = spread.layout
            page.spread = spread
            page.pageCrops = spread.crops
            return
        }
        let cells:[CGRect]
        if let custom = page.layout.slots(ids,size:screen) { cells = custom }
        else if page.cut != nil { return }
        else if story && !page.inspection && ids.count <= 3 {
            cells = SequenceLab.storySlots(aspects:ids.map { shots[Self.source($0)].aspect },size:screen,share:page.leadShare)
        } else {
            cells = SequenceLab.slots(count:ids.count,size:screen,share:page.leadShare,fraction:1,
                                      nested:story && !page.inspection,columns:page.columns)
        }
        guard cells.count == ids.count else { return }
        for (j,key) in ids.enumerated() {
            let id = Self.source(key), shot = shots[id], size = cells[j].size
            guard shot.instances != nil, !shot.standalone else { continue }
            let pick = page.choices[id] ?? 0
            let detail = key < 0 || (page.inspection && j > 0) || page.matched[key] != nil
            let target = page.matched[key] ?? (detail && shot.lenses.indices.contains(pick) ? shot.lenses[pick] : nil)
            let cap = page.detailCeilings[key] ?? zoom
            if let old = page.pageCrops[key], max(old.width,old.height) < 1.055 {
                if let target { page.pageCrops[key] = shot.slide(old,toward:target) }
                continue
            }
            if detail && target == nil { continue }
            let fitted = max(1,size.width/size.height/shot.aspect)
            let oldWidth = page.pageCrops[key]?.width ?? fitted
            guard let crop = shot.occupiedCrop(cell:size,target:target,detail:detail,zoom:cap),
                  crop.width < oldWidth*0.965 else { continue }
            if let target {
                let close = shot.detailCrop(target,in:size,zoom:cap)
                page.pageCrops[key] = close.width < crop.width && close.contains(target) ? close : crop
            } else { page.pageCrops[key] = crop }
        }
    }

    func landscapeTriptych(_ page:Beat,screen:CGSize) -> CardSpread? {
        let ids = page.panels
        guard ids.count == 3, Set(ids).count == 3, ids.allSatisfy({ $0 >= 0 && shots[$0].aspect > 1 }),
              ids.contains(where:{ shots[$0].instances != nil }), screen.width > screen.height else { return nil }
        let hero = shots[ids[0]], aspect = screen.width/screen.height
        let unit = CGRect(x:0,y:0,width:1,height:1)
        func build(_ boxes:[CGRect],mask:Int32) -> CardSpread? {
            var crops = [Int:CGRect]()
            for j in ids.indices {
                let key = ids[j], shot = shots[key], box = boxes[j]
                let target = page.matched[key]
                let cell = CGSize(width:box.width*screen.width,height:box.height*screen.height)
                guard let crop = shot.occupiedCrop(cell:cell,target:target,detail:j>0,zoom:page.detailCeilings[key] ?? zoom),
                      max(crop.width,crop.height) <= (mask == 0 ? 1.32 : 1.05) else { return nil }
                if j > 0, mask != 0, let target {
                    let edge = j == 1 ? crop.maxX-target.maxX : target.minX-crop.minX
                    guard edge >= crop.width*0.07 else { return nil }
                }
                crops[key] = crop
            }
            if mask != 0, let c = crops[ids[0]] {
                var keep = hero.faces+hero.portraitBounds+hero.protectedDetails+hero.silhouette
                if let focus = hero.interaction ?? hero.focus { keep.append(focus) }
                guard !keep.isEmpty else { return nil }
                for r in keep {
                    let p = CGRect(x:(r.minX-c.minX)/c.width,y:(r.minY-c.minY)/c.height,
                                   width:r.width/c.width,height:r.height/c.height)
                    if boxes.dropFirst().contains(where:{ $0.intersects(p.insetBy(dx:-0.018,dy:-0.025)) }) { return nil }
                }
            }
            return CardSpread(aspect:aspect,boxes:boxes,crops:crops,mask:mask,
                              reason:mask == 0 ? "Landscape triptych · paired side views" : "Triptych · protected corners")
        }
        for w:CGFloat in [0.33,0.27] {
            let h = w*aspect/shots[ids[1]].aspect
            let k = w*aspect/shots[ids[2]].aspect
            guard max(h,k) < 0.6 else { continue }
            for y in [0,1-h] {
                for z in [1-k,0] {
                    if let page = build([unit,CGRect(x:0,y:y,width:w,height:h),CGRect(x:1-w,y:z,width:w,height:k)],mask:34) { return page }
                }
            }
        }
        let share = min(0.71,max(0.58,hero.aspect/aspect*0.82))
        return build([CGRect(x:0,y:0,width:share,height:1),
                      CGRect(x:share,y:0,width:1-share,height:0.5),
                      CGRect(x:share,y:0.5,width:1-share,height:0.5)],mask:0)
    }
}

extension SequenceLabPlan.Beat {
    func nearRepeat(of prior:Self) -> Bool {
        guard lead == prior.lead, panels == prior.panels, layout == prior.layout,
              !replay, !prior.replay, destination == nil, prior.destination == nil,
              cut == nil, prior.cut == nil, nativeCell == nil, prior.nativeCell == nil,
              columns == prior.columns, panels.count == 1 || abs(leadShare-prior.leadShare) < 0.09,
              !panels.isEmpty, spread?.boxes == prior.spread?.boxes else { return false }
        return panels.allSatisfy { key in
            guard let a = pageCrops[key], let b = prior.pageCrops[key] else { return false }
            // Empty margins are not picture content. A modest pan of an
            // otherwise identical solo frame should not create a new stop.
            let unit = CGRect(x:0,y:0,width:1,height:1)
            let x = a.intersection(unit), y = b.intersection(unit)
            let common = x.intersection(y)
            let threshold:CGFloat = panels.count == 1 && !inspection && !prior.inspection ? 0.68 : 0.75
            return !common.isEmpty && common.width*common.height >= threshold*max(x.width*x.height,y.width*y.height)
                && max(a.width,b.width) <= 1.19*min(a.width,b.width)
        }
    }
}

extension SequenceLabPlan {
    // Compare the photographs after the edit, even if the anchor and seam
    // changed. Preserve explicit movements, authored details and the last
    // remaining visit to every grid item.
    func joinWindows(_ script:inout [Int:[Beat]], boundariesOnly:Bool = false) {
        for i in script.keys.sorted() {
            if boundariesOnly && !shots[i].gridNumber.isMultiple(of:WindowSchedule.blockSize) { continue }
            guard var pages = script[i], var next = script[i+1],
                  shots[i+1].gridNumber == shots[i].gridNumber+1 else { continue }
            while let exit = pages.last, let entry = next.first,
                  exit.echoes(entry) || exit.repeatsComposition(entry) {
                if pages.count > 1 { pages.removeLast() }
                else if next.count > 1 { next.removeFirst() }
                else { break }
            }
            script[i] = pages
            script[i+1] = next
        }
    }

    // Run after arc editing and the director. Both can add or replace the
    // pages previously compared at the seam.
    func finalStops(_ draft:[Beat]) -> [Beat] {
        var kept = [Beat]()
        for page in draft {
            if let prior = kept.last, prior.lead == page.lead, prior.repeatsComposition(page) || sameInspection(prior,page) {
                if page.settled { kept[kept.count-1] = page }
            } else { kept.append(page) }
        }
        return kept
    }

    // Two different lens indices can resolve to the same visible area,
    // especially when the source has fewer pixels than its display cell.
    private func sameInspection(_ a:Beat,_ b:Beat) -> Bool {
        guard a.inspection, b.inspection, a.panels == b.panels, a.panels.count >= 2,
              a.layout == .standard, b.layout == .standard, a.columns == b.columns,
              abs(a.leadShare-b.leadShare) < 0.06, a.mirrorSides == b.mirrorSides,
              a.originalFrames == b.originalFrames, let screen = screenPixels,
              let lead = a.panels.first, a.panels.first == a.lead,
              a.pageCrops[lead] == b.pageCrops[lead], a.matched[lead] == b.matched[lead] else { return false }
        func projected(_ page:Beat) -> [CGRect]? {
            guard page.destination == nil, page.cameraTarget == nil, !page.replay,
                  page.cut == nil, page.nativeCell == nil, page.spread == nil else { return nil }
            let cells = SequenceLab.slots(count:page.panels.count,size:screen,share:page.leadShare,
                                          fraction:1,nested:false,columns:page.columns)
            var crops = [CGRect]()
            for (j,key) in page.panels.enumerated().dropFirst() {
                let id = Self.source(key), shot = shots[id], size = cells[j].size
                let targets = direction?.detail == .study || prefersDetail ? shot.lenses : shot.targets
                let index = page.choices[id] ?? 0
                guard let target = page.matched[key] ?? (targets.indices.contains(index) ? targets[index] : nil),
                      !shot.standalone, !page.originalFrames.contains(key) else { return nil }
                let ceiling = page.detailCeilings[key] ?? Beat.lensZoom(zoom,study:direction?.detail == .study,cell:j)
                let crop = page.pageCrops[key] ?? shot.detailCrop(target,in:size,zoom:ceiling)
                let sample = shot.planningSamples.first { Self.similar($0.0,target,threshold:0.76) }?.1
                crops.append(zoomGuard.adjusted(crop,image:shot.nativeSize ?? .zero,pixels:size,
                                                loss:shot.zoomLoss(target,native:sample?.loss) ?? 0,target:target,reading:sample))
            }
            return crops
        }
        guard let x = projected(a), let y = projected(b) else { return false }
        return zip(x,y).allSatisfy { Self.similar($0,$1,threshold:0.87) }
    }

    // Compare projected silhouettes in the row, not just the coordinates
    // of the detector rectangles in two different source images.
    func similarDetail(_ a:Int,_ first:CGRect,_ b:Int,_ second:CGRect) -> Bool {
        guard let left = shots[a].foreground, let right = shots[b].foreground,
              first.width > 0, second.width > 0 else { return false }
        var changes = 0, area = 0
        for y in 0..<8 {
            for x in 0..<10 {
                let u = (CGFloat(x)+0.5)/10, v = (CGFloat(y)+0.5)/8
                let l = left.contains(CGPoint(x:first.minX+u*first.width,y:first.minY+v*first.height))
                let r = right.contains(CGPoint(x:second.minX+u*second.width,y:second.minY+v*second.height))
                if l != r { changes += 1 }
                if l { area += 1 }
                if changes > 6 { return false }
            }
        }
        return (14...66).contains(area)
    }

    func refineFilm(_ page:inout Beat,screen:CGSize) {
        let ids = page.panels
        guard page.layout.isFilm || page.layout == .parallel, ids.count >= 4, page.nativeCell == nil,
              let slots = page.layout.slots(ids,size:screen), slots.count == ids.count else { return }
        let start = page.layout == .parallel ? 0 : page.layout == .film ? 1 : 2
        var prior = [(Int,CGRect,CGFloat)]()
        for j in start..<ids.count {
            let key = ids[j], id = Self.source(key), shot = shots[id]
            if page.layout == .parallel && key >= 0 { continue }
            guard let box = page.matched[key], let old = page.pageCrops[key],
                  let size = shot.nativeSize, box.width > 0, box.height > 0,
                  !shot.standalone, shot.legibilityLoss(box) <= 0.30 else { continue }
            let cell = slots[j], ratio = cell.width/cell.height/shot.aspect
            let span = max(box.width,box.height*ratio)
            let priorSize = span/old.width
            let duplicate = prior.contains { item in
                min(item.2,priorSize) > max(item.2,priorSize)*0.80 &&
                    similarDetail(id,old,item.0,item.1)
            }
            let goal:CGFloat = duplicate ? 0.81 : min(0.71,max(0.53,prior.first?.2 ?? 0.62))
            let cap = page.detailCeilings[key] ?? zoom
            let width = max(span/goal,cell.width/size.width,max(1,ratio)/max(1,cap))
            let height = width/ratio
            var selected = old
            if width <= 1, height <= 1, width < old.width*(duplicate ? 0.82 : 0.94) {
                let c = CGRect(x:max(0,min(1-width,box.midX-width/2)),
                               y:max(0,min(1-height,box.midY-height/2)),width:width,height:height)
                let protected = shot.faces + shot.portraitBounds + [shot.interaction].compactMap { $0 }.filter { $0.intersects(box) }
                if c.contains(box), protected.allSatisfy({ !c.intersects($0) || c.contains($0) }),
                   shot.cropLoss(box,crop:c,pixels:cell.size) < 0.32 {
                    selected = c
                    page.pageCrops[key] = c
                }
            }
            prior.append((id,selected,span/selected.width))
        }
    }
}

extension SequenceLabPlan.Beat {
    // A changed anchor or editorial label does not change a still composition.
    // Unknown crops need matching focus choices. Never infer a full-frame
    // view from a missing crop on just one side.
    func repeatsComposition(_ next:Self) -> Bool {
        guard panels.count == next.panels.count, !panels.isEmpty,
              !replay, !next.replay, cut == nil, next.cut == nil,
              destination == nil, next.destination == nil,
              cameraTarget == nil, next.cameraTarget == nil,
              mirrorSides == next.mirrorSides, columns == next.columns,
              layout == next.layout, spread == next.spread,
              nativeCell == next.nativeCell, originalFrames == next.originalFrames,
              panels.count == 1 || abs(leadShare-next.leadShare) < 0.06,
              panels == next.panels || (lead != next.lead && panels.allSatisfy({ $0 >= 0 })
                && panels.sorted() == next.panels.sorted()) else { return false }
        for key in panels {
            if let a = pageCrops[key], let b = next.pageCrops[key] {
                guard SequenceLabPlan.similar(a,b,threshold:0.89),
                      max(a.width,b.width) <= min(a.width,b.width)*1.1 else { return false }
            } else {
                let source = SequenceLabPlan.source(key)
                guard pageCrops[key] == next.pageCrops[key], matched[key] == next.matched[key],
                      (choices[source] ?? 0) == (next.choices[source] ?? 0),
                      detailCeilings[key] == next.detailCeilings[key] else { return false }
            }
        }
        return true
    }

    func echoes(_ next:Self) -> Bool {
        guard panels.count == 2, next.panels.count == 2, sourceSet.count == 2,
              sourceSet == next.sourceSet, panels.allSatisfy({ $0 >= 0 }),
              next.panels.allSatisfy({ $0 >= 0 }) else { return false }
        for beat in [self,next] {
            guard !beat.replay, !beat.inspection, beat.nativeCell == nil, beat.cut == nil,
                  beat.destination == nil, !beat.layout.overlay, !beat.settled else { return false }
        }
        let unit = CGRect(x:0,y:0,width:1,height:1)
        for id in panels {
            let a = (pageCrops[id] ?? unit).intersection(unit)
            let b = (next.pageCrops[id] ?? unit).intersection(unit)
            let shared = a.intersection(b)
            guard !shared.isEmpty, shared.width*shared.height >= 0.67*max(a.width*a.height,b.width*b.height) else { return false }
            if let x = matched[id], let y = next.matched[id], !SequenceLabPlan.similar(x,y,threshold:0.55) { return false }
        }
        return true
    }
}
