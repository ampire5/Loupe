import Foundation
import LoupeCore

extension SequenceLabPlan.Shot {
    // Candidate translations within the source. The nearest legal positions
    // to either edge give the companion room without moving a protected box
    // out of view. Keep partially visible annotations from getting worse.
    func placements(_ crop:CGRect, protecting boxes:[CGRect]) -> [CGRect] {
        let keep = boxes.filter { crop.intersects($0) }.reduce(CGRect.null) { $0.union($1.intersection(crop)) }
        guard !keep.isEmpty else { return [crop] }
        let x0 = max(0,keep.maxX-crop.width), x1 = min(1-crop.width,keep.minX)
        let y0 = max(0,keep.maxY-crop.height), y1 = min(1-crop.height,keep.minY)
        var options = [crop]
        func propose(_ x:CGFloat,_ y:CGFloat) {
            let moved = CGRect(origin:CGPoint(x:x,y:y),size:crop.size)
            guard !options.contains(moved), moved.insetBy(dx:-0.0001,dy:-0.0001).contains(keep),
                  boxes.allSatisfy({ !moved.intersects($0) || crop.intersects($0) || moved.contains($0) }) else { return }
            options.append(moved)
        }
        if x1-x0 > 0.04 {
            propose(x0,crop.minY)
            propose(x1,crop.minY)
        }
        if y1-y0 > 0.04 {
            propose(crop.minX,y0)
            propose(crop.minX,y1)
        }
        return options
    }

    // Always protect the selected relationship and heads. A broad secondary
    // detection can stay entirely outside the view, never sliced at an edge.
    func columnGuard(_ anchor:CGRect) -> CGRect {
        (faces + portraitBounds + [interaction].compactMap { $0 })
            .reduce(anchor) { $0.union($1) }.insetBy(dx:-0.022/aspect,dy:-0.022)
            .intersection(CGRect(x:0,y:0,width:1,height:1))
    }

    func columnCrop(_ size:CGSize, target:CGRect?, zoom:CGFloat) -> CGRect? {
        guard !standalone, let nativeSize, nativeSize.width > 0, size.height > 0,
              aspect > 0, let anchor = target ?? pageSubject, !anchor.isEmpty else { return nil }
        let ratio = size.width/size.height/aspect
        let keep = columnGuard(anchor)
        guard !keep.isEmpty else { return nil }
        let width = max(keep.width,keep.height*ratio,min(1,ratio),size.width/nativeSize.width,
                        max(1,ratio)/min(ratio > 1.8 ? 2.65 : 1.85,max(zoom,1)))
        let height = width/ratio
        func origin(_ center:CGFloat,_ length:CGFloat) -> CGFloat {
            length >= 1 ? (1-length)/2 : min(1-length,max(0,center-length/2))
        }
        let crop = CGRect(x:origin(keep.midX,width),y:origin(keep.midY,height),width:width,height:height)
        let alternatives = placements(crop,protecting:[keep])
        var result:CGRect?, best:CGFloat = -.infinity
        for option in alternatives {
            guard option.insetBy(dx:-0.001,dy:-0.001).contains(keep),
                  protectedDetails.allSatisfy({ !option.intersects($0) || option.contains($0) }) else { continue }
            var value = -abs(option.midX-anchor.midX)*0.08
            for row in silhouette where row.intersects(option) {
                let visible = option.intersection(row)
                value += visible.width*visible.height
            }
            if value > best { best = value; result = option }
        }
        return result
    }
}

extension SequenceLabPlan {
    // If both panoramas need their full width, keep the response near its
    // native aspect in a clear corner. Never conceal a protected rectangle.
    private func cornerComparison(_ beat:Beat,screen:CGSize) -> CardSpread? {
        let a = beat.lead, b = beat.panels[1], lead = shots[a], peer = shots[b]
        let aspect = screen.width/screen.height, unit = CGRect(x:0,y:0,width:1,height:1)
        guard let main = lead.columnCrop(screen,target:nil,zoom:zoom),
              max(main.width,main.height) <= 1.22, let native = peer.nativeSize else { return nil }
        let hard = lead.faces + lead.portraitBounds + lead.protectedDetails +
            [lead.interaction,lead.focus].compactMap { $0 }
        guard !hard.isEmpty, hard.allSatisfy({ main.insetBy(dx:-0.001,dy:-0.001).contains($0) }) else { return nil }
        for width:CGFloat in [0.39,0.33,0.28,0.245] {
            let height = width*aspect/peer.aspect
            guard height < 0.51, width*screen.width <= native.width else { continue }
            for right in [true,false] {
                var view = main
                if view.width > 1 { view.origin.x = right ? 0 : 1-view.width }
                for bottom in [true,false] {
                    let box = CGRect(x:right ? 1-width : 0,y:bottom ? 1-height : 0,width:width,height:height)
                    let cover = CGRect(x:view.minX+box.minX*view.width,y:view.minY+box.minY*view.height,
                                       width:width*view.width,height:height*view.height)
                    guard !hard.contains(where:{ cover.insetBy(dx:-0.015,dy:-0.02).intersects($0) }) else { continue }
                    let overlap = lead.silhouette.reduce(CGFloat.zero) { sum,r in
                        let shared = cover.intersection(r)
                        return sum + shared.width*shared.height
                    }
                    guard overlap < cover.width*cover.height*0.18 else { continue }
                    var response = unit
                    if let target = beat.matched[b] {
                        let size = CGSize(width:screen.width*width,height:screen.height*height)
                        let crop = peer.detailCrop(target,in:size,zoom:beat.detailCeilings[b] ?? zoom)
                        guard crop.contains(target), crop.width*native.width >= size.width,
                              peer.cropLoss(target,crop:crop,pixels:size) < 0.4 else { continue }
                        response = crop
                    }
                    return CardSpread(aspect:aspect,boxes:[unit,box],crops:[a:view,b:response],
                                      mask:34,reason:"Landscape comparison · clear corner")
                }
            }
        }
        return nil
    }

    // The opening move was planned for the original column. Refit it only
    // after a replacement wins. A static shot is safer than sweeping across
    // a face or drifting a few pixels in the new slot.
    private func refitMove(_ page:inout Beat,cell:CGSize) {
        guard page.destination != nil else { return }
        page.destination = nil
        let shot = shots[page.lead]
        guard let start = page.pageCrops[page.lead], let target = page.cameraTarget,
              !page.layout.overlay, let native = shot.nativeSize else { page.cameraTarget = nil; return }
        let fit = min(cell.width,cell.height*shot.aspect)
        let ceiling = min(zoom,prefersDetail ? 2.65 : 2.25,native.width/fit)
        let end = shot.detailCrop(target,in:cell,zoom:ceiling)
        guard start.width >= 1.35*end.width, start.contains(end), end.contains(target),
              shot.faces.allSatisfy({ end.contains($0) }) else { page.cameraTarget = nil; return }
        page.destination = end
    }

    // A neighbor already in a nearby series need not occupy a second,
    // half-empty column here. Only remove it if the wide lead is safer
    // and substantially larger. Keep unique comparisons and explicit cues.
    func releaseSparsePair(_ page:inout Beat, nearby:ArraySlice<Beat>, screen:CGSize) {
        guard let coverage, page.panels.count == 2, page.panels.first == page.lead,
              page.overview, !page.inspection, page.cut == nil, !page.replay,
              !page.widthApproach, page.nativeCell == nil, page.matched.isEmpty,
              [.standard,.soft,.rail].contains(page.layout),
              page.panels.allSatisfy({ $0 >= 0 && shots[$0].aspect > 1 }),
              let a = page.pageCrops[page.lead], let b = page.pageCrops[page.panels[1]] else { return }
        let peer = page.panels[1], lead = page.lead
        guard nearby.contains(where:{ $0.panels.count >= 3 && $0.panels.contains(peer) && $0.panels.contains(lead) }) else { return }
        let box = page.spread?.boxes.first
        let share = box.map { $0.width*$0.height } ?? page.leadShare
        func fill(_ c:CGRect) -> CGFloat { 1/(max(c.width,1)*max(c.height,1)) }
        let total = share*fill(a)+(1-share)*fill(b)
        let shot = shots[lead]
        guard total < coverage.floor || min(fill(a),fill(b)) < coverage.cellFloor,
              let wide = shot.columnCrop(screen,target:nil,zoom:zoom) ?? shot.wideCrop(in:screen,zoom:zoom),
              fill(wide) > total+0.07, shot.protectedDetails.allSatisfy({ wide.contains($0) || !a.contains($0) }) else { return }
        page.panels = [lead]
        page.layout = .standard
        page.spread = nil
        page.pageCrops = [lead:wide]
        page.leadShare = 1
        // A later event accent must not discard this protected overview.
        page.settled = true
        page.choices = [:]
        refitMove(&page,cell:screen)
    }

    // Compare whole spreads in screen space. Never enlarge a lead at the
    // cost of an unreadable companion or reflow a timed move.
    func rebalance(_ beat:inout Beat,screen:CGSize,story:Bool, previous:CardSpread? = nil) {
        let ids = beat.panels
        if case .series = beat.cut { return }
        let landscapePair = ids.count == 2 && ids.allSatisfy { $0 >= 0 && shots[$0].aspect > 1 }
        guard (2...3).contains(ids.count), ids.first == beat.lead, Set(ids).count == ids.count,
              [.standard,.soft,.rail].contains(beat.layout), !beat.replay, beat.cut == nil || landscapePair,
              beat.nativeCell == nil, !beat.columns,
              screen.width > screen.height, screen.height > 0, zoom > 1,
              (editorial && landscapePair && !beat.inspection) || ids.allSatisfy({ !shots[Self.source($0)].standalone }),
              ids.contains(where:{ shots[Self.source($0)].instances != nil }) ||
              landscapePair else { return }
        let lead = shots[beat.lead], aspect = screen.width/screen.height
        let current = beat.spread?.slots(screen) ?? (story && !beat.inspection && beat.cut == nil ?
            SequenceLab.storySlots(aspects:ids.map { shots[Self.source($0)].aspect },size:screen,share:beat.leadShare) :
            SequenceLab.slots(count:ids.count,size:screen,share:beat.leadShare,fraction:1,nested:false,columns:false))
        guard current.count == ids.count else { return }
        func fill(_ c:CGRect) -> CGFloat { 1/(max(c.width,1)*max(c.height,1)) }
        var baseline:CGFloat = 0, worst:CGFloat = 1
        for (j,key) in ids.enumerated() {
            let ratio = current[j].width/current[j].height/shots[Self.source(key)].aspect
            let value = beat.pageCrops[key].map(fill) ?? min(ratio,1/ratio)
            baseline += value*current[j].width*current[j].height/(screen.width*screen.height)
            worst = min(worst,value)
        }
        let goal = landscapePair ? coverage : nil
        let needsFill = goal.map { baseline < $0.floor || worst < $0.cellFloor } ?? false
        guard worst < 0.90 || needsFill,
              beat.destination == nil || (needsFill && !beat.widthApproach && beat.cameraTarget != nil) else { return }
        func rank(_ total:CGFloat,_ minimum:CGFloat) -> CGFloat {
            guard let goal, needsFill else { return total }
            return total - max(0,goal.floor-total) - 0.55*max(0,goal.cellFloor-minimum)
        }
        var best = rank(baseline,worst)+(needsFill ? 0.005 : 0.025)
        var selected:CardSpread?
        let ideal = min(0.76,max(0.46,lead.aspect/aspect))
        var columns:[CGFloat] = [ideal,0.52,0.60,0.68,0.74,0.43]
        var rows:[CGFloat] = [0.5,0.56,0.61,0.46]
        // The narrowest full-height slot for each protected box is a*u/R.
        // If they cannot both fit, proportional allocation equalizes the
        // coverage bound. Validate actual crops including all zoom limits.
        if needsFill || (editorial && landscapePair), let a = lead.pageSubject, let b = shots[ids[1]].pageSubject {
            let other = shots[ids[1]]
            let u = lead.columnGuard(a), v = other.columnGuard(b)
            func shares(_ l:CGFloat,_ r:CGFloat) -> [CGFloat] {
                guard l+r > 0 else { return [] }
                return [l,1-r,l/(l+r)].filter { (0.32...0.74).contains($0) }
            }
            if editorial {
                // Both photographs must be able to fill the proposed slot
                // with the focal group inside it and within the zoom budget.
                func feasible(_ shot:Shot, _ keep:CGRect) -> ClosedRange<CGFloat>? {
                    let scale = shot.aspect/aspect
                    let floor = shot.standalone ? max(0.7,1/zoom) : 1/min(1.85,zoom)
                    let lo = max(0.30,max(keep.width,floor)*scale)
                    let hi = min(0.74,scale/max(keep.height,floor))
                    return lo <= hi ? lo...hi : nil
                }
                if let left = feasible(lead,u), let right = feasible(other,v) {
                    let lo = max(left.lowerBound,1-right.upperBound)
                    let hi = min(left.upperBound,1-right.lowerBound)
                    if lo <= hi {
                        columns += [min(hi,max(lo,ideal)),(lo+hi)/2]
                    }
                }
            }
            columns += shares(u.width*lead.aspect/aspect,v.width*other.aspect/aspect)
            rows += shares(u.height*aspect/lead.aspect,v.height*aspect/other.aspect)
        }
        for share in columns {
            if Task.isCancelled { return }
            if beat.cut != nil && share < 0.60 { continue }
            var boxes = [CGRect(x:0,y:0,width:share,height:1)]
            let rows = CGFloat(ids.count-1)
            for j in 1..<ids.count {
                boxes.append(CGRect(x:share,y:CGFloat(j-1)/rows,width:1-share,height:1/rows))
            }
            var crops = [Int:CGRect](), score:CGFloat = 0, minimum:CGFloat = 1
            for (j,key) in ids.enumerated() {
                let id = Self.source(key), shot = shots[id], rect = boxes[j]
                let size = CGSize(width:rect.width*screen.width,height:rect.height*screen.height)
                let detail = j > 0 && (key < 0 || beat.inspection || beat.matched[key] != nil)
                let choice = beat.choices[id] ?? 0
                let target = beat.matched[key] ?? (detail && shot.lenses.indices.contains(choice) ? shot.lenses[choice] : nil)
                let cap = beat.detailCeilings[key] ?? zoom
                let crop:CGRect
                if detail, let target {
                    crop = shot.detailCrop(target,in:size,zoom:cap)
                    guard crop.insetBy(dx:-0.001,dy:-0.001).contains(target),
                          shot.cropLoss(target,crop:crop,pixels:size) < 0.40 else { break }
                } else if shot.standalone, let safe = shot.standaloneCrop(in:size,zoom:cap) {
                    crop = safe
                } else if let wide = shot.columnCrop(size,target:target,zoom:cap) {
                    crop = wide
                } else { break }
                if !needsFill, let old = beat.pageCrops[key], current[j].width/old.width > size.width/crop.width*(j == 0 ? 1.03 : 1.26) { break }
                guard fill(crop) > max(needsFill ? 0.55 : 0.76,worst-0.02) else { break }
                minimum = min(minimum,fill(crop))
                score += rect.width*rect.height*fill(crop)
                crops[key] = crop
            }
            score = rank(score,minimum) - abs(share-ideal)*(needsFill ? 0.018 : 0.045)
            if needsFill, previous?.boxes == boxes { score -= 0.012 }
            if crops.count == ids.count, score > best {
                best = score
                selected = CardSpread(aspect:aspect,boxes:boxes,crops:crops,mask:0,reason:"Full-height lead · balanced companions")
            }
        }
        // A wide group can be impossible to protect in either column.
        // Test stacked panoramas, with the primary above the response.
        if ids.count == 2, !beat.inspection, !beat.settled,
           ids.allSatisfy({ $0 >= 0 && shots[$0].aspect > 1 && beat.matched[$0] == nil }),
           best < 0.97 || needsFill {
            for share in rows {
                if Task.isCancelled { return }
                let boxes = [CGRect(x:0,y:0,width:1,height:share),CGRect(x:0,y:share,width:1,height:1-share)]
                var crops = [Int:CGRect](), score:CGFloat = 0, minimum:CGFloat = 1
                for (j,key) in ids.enumerated() {
                    let size = CGSize(width:screen.width,height:screen.height*boxes[j].height)
                    let shot = shots[key]
                    guard let crop = shot.columnCrop(size,target:nil,zoom:beat.detailCeilings[key] ?? zoom),
                          fill(crop) >= max(needsFill ? 0.55 : 0.76,worst-0.02),
                          shot.focus.map({ crop.contains($0) }) ?? true else { break }
                    crops[key] = crop
                    minimum = min(minimum,fill(crop))
                    score += fill(crop)*boxes[j].height
                }
                score = rank(score,minimum)
                if needsFill, previous?.boxes == boxes { score -= 0.012 }
                if crops.count == 2, score > best {
                    best = score
                    selected = CardSpread(aspect:aspect,boxes:boxes,crops:crops,mask:0,reason:"Full-width comparison")
                }
            }
        }
        // Preserve the main overview. When two wide shots cannot coexist,
        // try a legible supporting detail already related to the lead.
        var chosenTarget:CGRect?
        if needsFill, let goal, best < goal.floor, allowsCloseUps, !beat.inspection,
           beat.cut == nil, !beat.settled, beat.matched.isEmpty, beat.overview {
            let peer = shots[ids[1]]
            let shared = lead.trackKeys.compactMap { peer.subjects[$0] }.first
            let targets = [shared,peer.interaction,peer.focus,peer.portraitBounds.first].compactMap { $0 }
            let protected = peer.faces + peer.portraitBounds + peer.protectedDetails
            for share:CGFloat in [0.62,0.70,ideal] {
                if Task.isCancelled { return }
                let hero = CGSize(width:screen.width*share,height:screen.height)
                let side = CGSize(width:screen.width*(1-share),height:screen.height)
                guard let main = lead.columnCrop(hero,target:nil,zoom:zoom), fill(main) >= goal.cellFloor else { continue }
                var seen = [CGRect]()
                for target in targets where !seen.contains(target) {
                    seen.append(target)
                    let crop = peer.detailCrop(target,in:side,zoom:beat.detailCeilings[ids[1]] ?? zoom)
                    guard crop.contains(target), fill(crop) >= goal.cellFloor,
                          crop.width < 0.70, peer.cropLoss(target,crop:crop,pixels:side) < 0.35,
                          protected.allSatisfy({ !crop.intersects($0) || crop.contains($0) }) else { continue }
                    let total = share*fill(main)+(1-share)*fill(crop)
                    let score = rank(total,min(fill(main),fill(crop)))-0.025
                    if score > best {
                        best = score
                        chosenTarget = target
                        let boxes = [CGRect(x:0,y:0,width:share,height:1),CGRect(x:share,y:0,width:1-share,height:1)]
                        selected = CardSpread(aspect:aspect,boxes:boxes,crops:[ids[0]:main,ids[1]:crop],
                                              mask:0,reason:"Overview with a related detail")
                    }
                }
            }
        }
        if landscapePair, !beat.inspection, !beat.settled,
           (needsFill && best < (goal?.floor ?? 0)) || (selected == nil && worst < 0.67 && baseline < 0.79), beat.matched[ids[0]] == nil,
           let corner = cornerComparison(beat,screen:screen) {
            if !needsFill { selected = corner }
            else if let main = corner.crops[ids[0]], let inset = corner.crops[ids[1]] {
                // Count only the uncovered margin actually under the inset.
                let card = corner.boxes[1]
                let covered = min(card.width,max(0,1-fill(main)))*card.height
                let total = fill(main)+covered-card.width*card.height*(1-fill(inset))
                if rank(total,min(fill(main),fill(inset))) > best { selected = corner; chosenTarget = nil }
            }
        }
        if let selected {
            if let chosenTarget { beat.matched[ids[1]] = chosenTarget }
            beat.layout = selected.layout
            beat.spread = selected
            beat.pageCrops = selected.crops
            refitMove(&beat,cell:selected.slots(screen)[0].size)
            if selected.mask == 0 {
                beat.leadShare = selected.boxes[0].width < 1 ? selected.boxes[0].width : selected.boxes[0].height
            }
        }
    }
}

extension SequenceLabPlan {
    // Pick a reaction within this scene. Local mask indices describe a
    // single photograph and are never treated as identity across shots.
    func portraitInset(_ page:Beat,screen:CGSize,story:Bool) -> Beat? {
        let i = page.lead, hero = shots[i]
        // An existing portrait comparison can move into a corner. Preserve
        // both the chosen photograph and the particular face in that case.
        let pair = page.panels.count == 2 && page.panels.first == i && page.panels[1] >= 0 &&
            [.standard,.soft,.rail].contains(page.layout) && page.matched[i] == nil &&
            page.matched[page.panels[1]] != nil && !page.columns && !page.inspection
        guard pair || (page.panels == [i] && page.overview && page.matched.isEmpty),
              page.cut == nil, page.nativeCell == nil,
              !page.inspection, !page.replay, !page.settled, page.destination == nil,
              !hero.standalone, !hero.silhouette.isEmpty,
              let event = events[hero.gridNumber], !event.closing, event.phase != .release,
              page.intent == .establish || page.intent == .focus || page.intent == .explore,
              hero.interaction != nil || hero.faces.isEmpty || accent == .portraits,
              let crop = hero.columnCrop(screen,target:nil,zoom:zoom), max(crop.width,crop.height) <= 1.20
        else { return nil }
        let guards = hero.previewRegions + [hero.focus,hero.interaction].compactMap { $0 }
        var placement:(CGRect,CGRect)?
        for view in hero.placements(crop,protecting:guards) {
            guard let circle = hero.lensFrame(crop:view,screen:screen,preferRight:hero.gridNumber.isMultiple(of:2)),
                  circle.width > (placement?.1.width ?? 0) else { continue }
            placement = (view,circle)
        }
        guard let (main,circle) = placement else { return nil }
        let radius = story ? 3 : min(5,page.reach/2)
        guard radius > 0 else { return nil }
        var winner:Beat?, best:CGFloat = -.infinity
        for j in Self.neighborhood(anchor:i,count:shots.count,radius:radius) where j != i && (!story || j < i) {
            if pair && j != page.panels[1] { continue }
            let peer = shots[j]
            guard peer.gridNumber-hero.gridNumber == j-i, !peer.standalone,
                  events[peer.gridNumber]?.scene == event.scene,
                  hero.url.deletingLastPathComponent() == peer.url.deletingLastPathComponent(),
                  peer.action == hero.action || !Set(hero.trackKeys).isDisjoint(with:peer.trackKeys),
                  let native = peer.nativeSize, native.width > 0, native.height > 0 else { continue }
            for face in peer.faces.prefix(4) where !face.isEmpty {
                if let chosen = page.matched[j], !Self.similar(chosen,face,threshold:0.60) { continue }
                guard peer.legibilityLoss(face) < 0.26,
                      !hero.faces.contains(where:{ Self.similar($0,face,threshold:0.72) }) else { continue }
                let head = peer.portraitBounds.first(where:{ $0.contains(face) }) ?? face
                let span = max(head.width*native.width,head.height*native.height)
                let pixels = max(circle.width,span/0.59,min(native.width,native.height)/zoom)
                let w = pixels/native.width, h = pixels/native.height
                guard w <= 1, h <= 1, span/pixels >= 0.30 else { continue }
                let box = CGRect(x:max(0,min(1-w,head.midX-w/2)),y:max(0,min(1-h,head.midY-h/2)),width:w,height:h)
                let dx = (abs(box.midX-head.midX)+head.width/2)/w
                let dy = (abs(box.midY-head.midY)+head.height/2)/h
                guard hypot(dx,dy) < 0.47, !peer.faces.contains(where:{ $0 != face && box.intersects($0) }) else { continue }
                let loss = peer.cropLoss(face,crop:box,pixels:circle.size)
                let score = span/pixels-CGFloat(loss)-CGFloat(abs(j-i))*0.04
                guard loss < 0.28, score > best else { continue }
                var trial = page
                trial.layout = .lens
                trial.spread = nil
                trial.panels = [i,j]
                trial.matched[j] = face
                trial.pageCrops = [i:main,j:box]
                trial.lensBox = CGRect(x:circle.minX/screen.width,y:circle.minY/screen.height,
                                       width:circle.width/screen.width,height:circle.height/screen.height)
                trial.emphasisHold = max(trial.emphasisHold,1.15)
                winner = trial
                best = score
            }
        }
        return winner
    }
}
