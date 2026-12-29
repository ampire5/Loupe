import Foundation
import LoupeCore
import LoupeRender

extension SequenceLabPlan.Shot {
    // A wide shot must retain the relationship between the detected heads
    // and the action. A large scene box need not pin empty background.
    var pageSubject: CGRect? {
        var region = interaction ?? subjects[SequenceLabPlan.portraitKey] ?? .null
        for box in portraitBounds + faces { region = region.union(box) }
        if region.isNull { region = focus ?? foregroundBounds ?? .null }
        let unit = CGRect(x:0,y:0,width:1,height:1)
        region = region.intersection(unit)
        guard !region.isEmpty else { return nil }
        return region
    }

    // A detector covering the entire photograph should not immobilize a
    // landscape. Retain the focal group and heads. Use the other detections
    // to choose between safe offsets rather than unioning them into one veto.
    func standaloneCrop(in cell:CGSize,zoom:CGFloat) -> CGRect? {
        guard standalone, aspect > 1, let nativeSize, cell.width > 0, cell.height > 0,
              let anchor = pageSubject, !anchor.isEmpty, let band = protectedBand else { return nil }
        let ratio = cell.width/cell.height/aspect
        let w = min(1,ratio), h = min(1,1/ratio)
        guard min(w,h) >= 0.70, zoom*min(w,h) >= 1,
              nativeSize.width*w >= cell.width, nativeSize.height*h >= cell.height else { return nil }
        let unit = CGRect(x:0,y:0,width:1,height:1)
        let hard = columnGuard(anchor)
        guard w >= hard.width, h >= hard.height else { return nil }
        let horizontal = w < 1
        let extent = horizontal ? w : h
        func start(_ r:CGRect) -> CGFloat { horizontal ? r.minX : r.minY }
        func end(_ r:CGRect) -> CGFloat { horizontal ? r.maxX : r.maxY }
        let lo = max(0,end(hard)-extent), hi = min(1-extent,start(hard))
        guard lo <= hi else { return nil }
        let mid = (start(band)+end(band)-extent)/2
        var origins = [mid,lo,hi,(1-extent)/2]
        let soft = protectedDetails.map { $0.intersection(unit) }.filter { !$0.isEmpty }
        for r in soft { origins += [start(r)-0.012,end(r)+0.012-extent] }
        var best:CGRect?, cost = CGFloat.infinity
        for offset in origins {
            let t = min(hi,max(lo,offset))
            let crop = CGRect(x:horizontal ? t : 0,y:horizontal ? 0 : t,width:w,height:h)
            var loss = abs(t-mid)
            for box in soft {
                let part = box.intersection(crop)
                let fraction = part.isEmpty ? 0 : part.width*part.height/(box.width*box.height)
                loss += (1-fraction)*0.4 + min(fraction,1-fraction)
            }
            if loss < cost { best = crop; cost = loss }
        }
        return best
    }

    // Reduce letterboxing only as far as the protected interval permits.
    // Normalized spans above one represent unused screen space.
    func fillOverview(_ crop:CGRect,screen:CGSize,goal:ContextSettings.Coverage,zoom:CGFloat) -> CGRect {
        guard screen.width > 0, screen.height > 0, let nativeSize,
              min(nativeSize.width,nativeSize.height) > 0, zoom > 1,
              crop.width >= 1, crop.height >= 1, min(crop.width,crop.height) < 1.001,
              max(crop.width,crop.height)*goal.floor > 1 else { return crop }
        let horizontal = crop.width > crop.height
        let full = max(crop.width,crop.height)
        let unit = CGRect(x:0,y:0,width:1,height:1)
        let protected = faces + portraitBounds + protectedDetails + [focus,interaction].compactMap { $0 }
        let regions = protected.isEmpty ? silhouette : protected
        let keep = regions.reduce(CGRect.null) { $0.union($1) }.insetBy(dx:-0.02,dy:-0.02).intersection(unit)
        guard !keep.isEmpty else { return crop }
        let extent = horizontal ? keep.height : keep.width
        let center = horizontal ? keep.midY : keep.midX
        let span = max(1/(full*goal.floor),extent,1/zoom,
                       screen.width/(crop.width*nativeSize.width),screen.height/(crop.height*nativeSize.height))
        guard span < 1 else { return crop }
        let origin = max(0,min(1-span,center-span/2))
        let margin = (1-full*span)/2
        let result = horizontal ? CGRect(x:margin,y:origin,width:full*span,height:span)
                                : CGRect(x:origin,y:margin,width:span,height:full*span)
        return result.insetBy(dx:-0.0001,dy:-0.0001).contains(keep) ? result : crop
    }

    func wideCrop(in cell:CGSize, zoom:CGFloat) -> CGRect? {
        guard aspect > 1, !standalone, let subject = pageSubject,
              let nativeSize, nativeSize.width > 0, cell.width > 0, cell.height > 0 else { return nil }
        let ratio = cell.width/cell.height/aspect
        let fit = max(1,ratio)
        let padded = subject.insetBy(dx:-0.045,dy:-0.04).intersection(CGRect(x:0,y:0,width:1,height:1))
        let width = min(fit,max(1/1.85,min(1,ratio),fit/max(1,zoom),cell.width/nativeSize.width,
                                padded.width,ratio*padded.height))
        let height = width/ratio
        func start(_ span:CGFloat,_ center:CGFloat) -> CGFloat {
            span >= 1 ? (1-span)/2 : max(0,min(1-span,center-span/2))
        }
        let proposed = CGRect(x:start(width,padded.midX),y:start(height,padded.midY),width:width,height:height)
        let safe = protect(proposed,focus:subject)
        guard safe.insetBy(dx:-0.001,dy:-0.001).contains(subject) else { return nil }
        return safe
    }
}

extension SequenceLabPlan {
    // Only a deliberate move to an exact width fit can bypass the normal
    // close-up threshold. A partial correction would look like zoom jitter.
    func approachWidth(_ beat:inout Beat,screen:CGSize) {
        let id = beat.lead, s = shots[id]
        guard beat.panels == [id], beat.overview, !beat.settled, !beat.replay,
              beat.cut == nil, !beat.inspection, beat.destination == nil, beat.nativeCell == nil,
              beat.matched.isEmpty, !s.standalone, s.aspect > 1, screen.height > 0,
              let native = s.nativeSize, native.width >= screen.width,
              let start = beat.pageCrops[id], start.width >= 1.12,
              start.width <= min(1.4,zoom), abs(start.height-1) < 0.001 else { return }
        let h = s.aspect*screen.height/screen.width
        let boxes = s.faces + s.portraitBounds + s.protectedDetails + [s.focus,s.interaction].compactMap { $0 }
        let unit = CGRect(x:0,y:0,width:1,height:1)
        let keep = boxes.reduce(CGRect.null) { $0.union($1) }.insetBy(dx:0,dy:-0.02).intersection(unit)
        guard !keep.isEmpty, keep.height <= h, h < 1 else { return }
        let y = max(0,min(1-h,keep.midY-h/2))
        let end = CGRect(x:0,y:y,width:1,height:h)
        guard end.contains(keep), start.contains(end) else { return }
        beat.widthApproach = true
        beat.destination = end
    }

    // Resolve the whole spread on the planning worker. No image or cache
    // state participates in choosing the split.
    func composePage(_ original:Beat, screen:CGSize, allowRail:Bool, allowSeam:Bool) -> Beat {
        let i = original.lead, hero = shots[i]
        guard original.layout == .standard, original.cut == nil, !original.replay,
              hero.aspect > 1, !hero.standalone, hero.nativeSize != nil,
              screen.width > screen.height*1.3, screen.height > 0, zoom > 1 else { return original }
        var result = original
        if original.panels.count == 1 {
            if original.matched[i] == nil, let crop = hero.wideCrop(in:screen,zoom:zoom) {
                result.pageCrops[i] = crop
            }
            return result
        }
        if allowRail, let page = quadrant(original,screen:screen) { return page }
        guard original.panels.count == 2, original.panels.first == i else { return original }
        let key = original.panels[1], peerID = Self.source(key), peer = shots[peerID]
        guard peer.aspect > 1, !peer.standalone, peer.nativeSize != nil else { return original }
        let pick = original.choices[peerID] ?? 0
        let target = original.matched[key] ?? (original.inspection && peer.lenses.indices.contains(pick)
            ? peer.lenses[pick] : peer.interaction ?? peer.focus)
        guard let target, !target.isEmpty else { return original }
        let detail = original.inspection || key < 0 || original.matched[key] != nil
        func fill(_ crop:CGRect) -> CGFloat { min(1,1/crop.width)*min(1,1/crop.height) }
        func atSeam(_ shot:Shot,_ crop:CGRect,lead:Bool) -> CGRect? {
            guard let box = shot.pageSubject, crop.width <= 1 else { return nil }
            // The diagonal overlaps 16% of the canvas, or 28% of a cell.
            let left = lead ? min(crop.minX,box.minX-crop.width*0.28) : max(crop.minX,box.maxX-crop.width*0.72)
            let moved = crop.offsetBy(dx:left-crop.minX,dy:0)
            guard left >= 0, moved.maxX <= 1, moved.contains(box),
                  shot.protect(moved,focus:box) == moved else { return nil }
            return moved
        }
        var best:CGFloat = -.infinity
        func trial(_ share:CGFloat, layout:Layout = .standard, extra:Int? = nil) {
            let seam = layout == .diagonal
            let a = CGSize(width:screen.width*share,height:screen.height)
            let b = CGSize(width:screen.width*(seam ? share : 1-share),height:screen.height/(extra == nil ? 1 : 2))
            guard var wide = hero.wideCrop(in:a,zoom:zoom) else { return }
            let ceiling = original.detailCeilings[key] ?? zoom
            var side: CGRect
            if detail {
                side = peer.detailCrop(target,in:b,zoom:ceiling)
            } else if let crop = peer.wideCrop(in:b,zoom:zoom) {
                side = crop
            } else { return }
            if seam {
                guard let right = atSeam(hero,wide,lead:true), let left = atSeam(peer,side,lead:false) else { return }
                wide = right
                side = left
            }
            if key < 0, let group = hero.interaction, group == target,
               hero.portraitBounds.contains(where:{ $0.intersects(group) }),
               !hero.faces.contains(where:{ side.contains(CGPoint(x:$0.midX,y:$0.midY)) }) { return }
            if key < 0 && SequenceLab.redundantInsert(
                main:MontageTile(rect:CGRect(origin:.zero,size:a),source:wide),
                rect:CGRect(origin:.zero,size:b),crop:side,target:target) { return }
            let first = fill(wide), second = fill(side)
            var support = second
            var crops = [i:wide,key:side]
            if let extra {
                guard let third = shots[extra].wideCrop(in:b,zoom:zoom), fill(third) >= 0.9, second >= 0.88 else { return }
                support = (support+fill(third))/2
                crops[extra] = third
            }
            let weight = seam ? 0.5 : share
            var score = weight*first + (1-weight)*support - 0.22*(1-min(first,second))
            score -= 0.09*abs(share-original.leadShare)
            if seam { score += 0.035 }
            if extra != nil { score += 0.025 }
            guard score > best else { return }
            best = score
            result = original
            result.layout = layout
            result.pageCrops = crops
            result.leadShare = share
            if let extra { result.panels.append(extra) }
        }
        for share in [original.leadShare,0.50,0.57,0.64,0.44] { trial(share) }
        if allowSeam && key >= 0 { trial(0.58,layout:.diagonal) }
        if allowRail && key >= 0 && original.reach >= 3 && abs(peerID-i) == 1 {
            if !detail, let sequence = contactPage(original,screen:screen), sequence.layout != .standard {
                return sequence
            }
            // Two related horizontal views can share the side column.
            let next = i+(i-peerID)
            if shots.indices.contains(next), abs(shots[next].gridNumber-hero.gridNumber) == 1,
               shots[next].url.deletingLastPathComponent() == hero.url.deletingLastPathComponent(),
               let track = hero.actionSubject, peer.actionSubject == track, shots[next].actionSubject == track,
               let nextBox = shots[next].interaction, let peerBox = peer.interaction,
               !Self.similar(nextBox,peerBox,threshold:0.80) {
                trial(0.59,extra:next)
                trial(0.65,extra:next)
            }
        }
        // A failed close-up used to disappear only at draw time, leaving
        // the previous shot at fit. Compare the local run instead.
        let crowded = result.pageCrops[i].map { fill($0) < 0.82 } ?? false
        if key < 0 && (result.pageCrops.isEmpty || crowded) && original.reach >= 3 {
            if !crowded, allowRail, let comparison = contactPage(original,screen:screen) { return comparison }
            // Without a full run, a neighboring frame can still carry the
            // context of a weak insert. Preserve its original lead.
            for id in [i-1,i+1] where shots.indices.contains(id) {
                let other = shots[id]
                guard abs(other.gridNumber-hero.gridNumber) == 1,
                      other.url.deletingLastPathComponent() == hero.url.deletingLastPathComponent(),
                      sameRun(i,id), let a = hero.interaction, let b = other.interaction,
                      !Self.similar(a,b,threshold:0.75) else { continue }
                var pair = original
                pair.panels = [i,id]
                pair.matched[key] = nil
                pair.detailCeilings[key] = nil
                pair.detailSource = nil
                pair.choices[id] = 0
                pair.inspection = false
                var candidate = composePage(pair,screen:screen,allowRail:false,allowSeam:allowSeam)
                candidate.inspection = original.inspection
                if let left = candidate.pageCrops[i], let right = candidate.pageCrops[id],
                   min(fill(left),fill(right)) >= 0.78, fill(left)+fill(right) >= 1.74 { return candidate }
            }
        }
        if allowRail, allowsCloseUps, key >= 0, !detail, !original.columns,
           result.panels.count == 2, result.layout == .standard,
           let wide = result.pageCrops[i], let side = result.pageCrops[key],
           min(fill(wide),fill(side)) < 0.75, !hero.lenses.isEmpty {
            // Prefer a complete wide pair plus one distinct close-up when
            // even the best two-column split would leave a deep gutter.
            var expanded = original
            expanded.inspection = true
            expanded.panels = [i,~i,key]
            if let page = quadrant(expanded,screen:screen,poorPair:true) { return page }
        }
        if key < 0 {
            result.soloFallback = hero.wideCrop(in:screen,zoom:zoom)
        }
        return result
    }

    private func sameRun(_ i:Int,_ id:Int) -> Bool {
        let lead = shots[i]
        let shot = shots[id]
        // A shared portrait can bridge a single noisy label.
        if let action = lead.action, let other = shot.action, action != other,
           let a = events[lead.gridNumber], let b = events[shot.gridNumber],
           a.scene != b.scene { return false }
        let portraits = lead.faces.count == 1 && shot.faces.count == 1 &&
            abs(lead.faces[0].midX-shot.faces[0].midX) < 0.32 &&
            abs(lead.faces[0].midY-shot.faces[0].midY) < 0.32
        return shot.gridNumber-lead.gridNumber == id-i && shot.interaction != nil &&
            (shot.actionSubject == lead.actionSubject || (lead.action != nil && shot.action == lead.action) || portraits) &&
            shot.url.deletingLastPathComponent() == lead.url.deletingLastPathComponent()
    }

    func contactPage(_ beat:Beat,screen:CGSize) -> Beat? {
        let i = beat.lead, lead = shots[i]
        guard let group = lead.interaction, i > 0, i+1 < shots.count else { return nil }
        guard sameRun(i,i-1), sameRun(i,i+1),
              let before = shots[i-1].interaction, let after = shots[i+1].interaction,
              !Self.similar(group,before,threshold:0.72) || !Self.similar(group,after,threshold:0.72) else { return nil }
        var variants:[(Layout,[Int],CGFloat)] = []
        if beat.reach >= 5 {
            for far in [i-2,i+2] where shots.indices.contains(far) && sameRun(i,far) {
                let run = [i]+[i-1,i+1,far].sorted()
                variants.append((.film,run,0.68))
                variants.append((.gallery,run,0.66))
            }
        }
        let ids = [i,i-1,i+1]
        variants.append((.strip,ids,1/3))
        // A horizontal rail keeps the common subject at a comparable
        // scale without asking the decoder for another copy of the lead.
        variants += [0.61,0.56,0.66].map { (.standard,ids,$0) }
        for (layout,panels,share) in variants {
            let cells = layout.slots(panels,size:screen) ??
                SequenceLab.slots(count:3,size:screen,share:share,fraction:1,nested:false)
            var crops = [Int:CGRect]()
            for (id,cell) in zip(panels,cells) {
                let shot = shots[id]
                guard var view = shot.wideCrop(in:cell.size,zoom:zoom) else { break }
                if layout == .strip, let target = shot.interaction, let native = shot.nativeSize {
                    let fit = min(cell.width/native.width,cell.height/native.height)
                    let cap = min(zoom,1/fit)
                    let close = shot.detailCrop(target,in:cell.size,zoom:cap)
                    if close.width < view.width, shot.legibilityLoss(target) < 0.3,
                       let box = shot.pageSubject, close.insetBy(dx:-0.002,dy:-0.002).contains(box) {
                        view = close
                    }
                }
                guard min(1,1/view.width)*min(1,1/view.height) >= (layout == .film && id == i ? 0.76 : 0.88) else { break }
                crops[id] = view
            }
            if crops.count == panels.count {
                var page = beat
                page.panels = panels
                page.layout = layout
                page.leadShare = share
                page.columns = false
                page.overview = true
                page.pageCrops = crops
                page.matched[~i] = nil
                page.detailCeilings[~i] = nil
                page.detailSource = nil
                page.destination = nil
                return page
            }
        }
        return nil
    }
}

extension SequenceLabPlan {
    // A screen-shaped, lower-resolution outlier among larger originals is
    // often an already composed page. Preserve its edges, even without tags.
    func fullPage(_ i:Int) -> Bool {
        guard let screen = screenPixels, screen.height > 0, screen.width > screen.height,
              let size = shots[i].nativeSize else { return false }
        // A protected whole image cannot be cropped to fill the bridge.
        // When even the 65% lead column wastes a quarter, go straight to
        // the intact view instead of showing a smaller copy first.
        if shots[i].standalone, shots[i].aspect > 1,
           0.65*screen.width < 0.78*screen.height*shots[i].aspect { return true }
        guard shots[i].aspect >= 1.55, abs(shots[i].aspect*screen.height/screen.width-1) < 0.045,
              size.width <= screen.width*1.05 else { return false }
        return [i-1,i+1].contains { j in
            guard shots.indices.contains(j), let other = shots[j].nativeSize else { return false }
            return abs(shots[j].gridNumber-shots[i].gridNumber) == 1 &&
                abs(shots[j].aspect-shots[i].aspect) > 0.2 &&
                other.width*other.height > size.width*size.height*3 &&
                shots[j].url.deletingLastPathComponent() == shots[i].url.deletingLastPathComponent()
        }
    }

    // Reuse the three existing subjects. Give a wide overview a quadrant
    // and the supporting close-up the tall cell, without a new source.
    func quadrant(_ beat:Beat, screen:CGSize, poorPair:Bool = false) -> Beat? {
        let i = beat.lead
        guard beat.panels.count == 3, beat.panels.first == i, beat.inspection,
              !beat.columns, beat.destination == nil, beat.matched[i] == nil,
              poorPair || beat.leadShare*screen.width < 0.77*screen.height*shots[i].aspect,
              let cells = Layout.folio.slots(beat.panels,size:screen),
              let main = shots[i].wideCrop(in:cells[0].size,zoom:zoom) else { return nil }
        func fill(_ crop:CGRect) -> CGFloat { min(1,1/crop.width)*min(1,1/crop.height) }
        guard fill(main) > 0.90 else { return nil }
        for j in [1,2] {
            let key = beat.panels[j], id = Self.source(key), other = beat.panels[3-j]
            guard other >= 0, other != i, !shots[id].standalone,
                  let side = shots[other].wideCrop(in:cells[2].size,zoom:zoom), fill(side) > 0.90 else { continue }
            let shot = shots[id], pick = beat.choices[id] ?? 0
            guard let target = beat.matched[key] ?? (shot.lenses.indices.contains(pick) ? shot.lenses[pick] : nil),
                  !target.isEmpty else { continue }
            let crop = shot.detailCrop(target,in:cells[1].size,zoom:beat.detailCeilings[key] ?? zoom)
            guard fill(crop) > 0.91, crop.contains(target), crop.width < 0.60,
                  shot.cropLoss(target,crop:crop,pixels:cells[1].size) < 0.28 else { continue }
            if key < 0 && SequenceLab.redundantInsert(main:MontageTile(rect:cells[0],source:main),
                rect:cells[1],crop:crop,target:target) { continue }
            var page = beat
            page.layout = .folio
            page.panels = [i,key,other]
            page.pageCrops = [i:main,key:crop,other:side]
            page.matched[key] = target
            return page
        }
        return nil
    }
}

extension SequenceLabPlan.Shot {
    // Top-left coordinates inside the actual photo, excluding fit margins
    // and reflected pixels. The overlay follows manual pan and zoom.
    func lensFrame(crop:CGRect,screen:CGSize,preferRight:Bool,anchor:CGRect? = nil,shape:CGFloat = 1) -> CGRect? {
        guard crop.width > 0, crop.height > 0, screen.width > 0, screen.height > 0 else { return nil }
        let unit = CGRect(x:0,y:0,width:1,height:1)
        func project(_ r:CGRect) -> CGRect {
            CGRect(x:(r.minX-crop.minX)*screen.width/crop.width,y:(r.minY-crop.minY)*screen.height/crop.height,
                   width:r.width*screen.width/crop.width,height:r.height*screen.height/crop.height)
        }
        let visible = project(unit).intersection(CGRect(origin:.zero,size:screen))
        guard !visible.isEmpty else { return nil }
        let side = min(visible.width,visible.height)
        let inset = side*0.04
        // On a detail view a whole portrait box may cover the entire
        // viewport. Keep its actual features and check the silhouette below.
        let context = anchor.map { [$0] } ?? (portraitBounds + [focus].compactMap { $0 })
        let protected = (faces + context + protectedDetails + [interaction].compactMap { $0 }).map(project)
        let rows = silhouette.map(project)
        var best:CGRect?, score:CGFloat = -.infinity
        for scale:CGFloat in (anchor == nil ? [0.39,0.32,0.26] : [0.58,0.48,0.39,0.31,0.24]) {
            let w = side*scale*min(1,shape), h = side*scale/max(1,shape)
            guard min(w,h) >= min(screen.width,screen.height)*0.17 else { break }
            for right in [preferRight,!preferRight] {
                for fraction:CGFloat in [0,1,0.5,0.25,0.75] {
                    let y = visible.minY+inset+(visible.height-h-2*inset)*fraction
                    let box = CGRect(x:right ? visible.maxX-inset-w : visible.minX+inset,
                                     y:y,width:w,height:h)
                    if !protected.contains(where:{ region in
                        let dx = max(0,abs(box.midX-region.midX)-region.width/2)
                        let dy = max(0,abs(box.midY-region.midY)-region.height/2)
                        return hypot(dx/(w/2+inset),dy/(h/2+inset)) < 1
                    }) {
                        var overlap:CGFloat = 0
                        for row in rows where row.intersects(box) {
                            let common = row.intersection(box)
                            overlap += common.width*common.height
                        }
                        if anchor != nil && overlap > w*h*0.25 { continue }
                        let value = scale - overlap/(w*h)*0.30 - (fraction == 0 || fraction == 1 ? 0 : 0.055)
                        if value > score { score = value; best = box }
                    }
                }
            }
        }
        return best
    }
}
