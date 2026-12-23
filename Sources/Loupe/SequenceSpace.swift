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
    func columnCrop(_ size:CGSize, target:CGRect?, zoom:CGFloat) -> CGRect? {
        guard !standalone, let nativeSize, nativeSize.width > 0, size.height > 0,
              aspect > 0, let anchor = target ?? pageSubject, !anchor.isEmpty else { return nil }
        let unit = CGRect(x:0,y:0,width:1,height:1)
        let ratio = size.width/size.height/aspect
        let keep = (faces + portraitBounds + [interaction].compactMap { $0 })
            .reduce(anchor) { $0.union($1) }.insetBy(dx:-0.022/aspect,dy:-0.022).intersection(unit)
        guard !keep.isEmpty else { return nil }
        let width = max(keep.width,keep.height*ratio,min(1,ratio),size.width/nativeSize.width,
                        max(1,ratio)/min(1.85,max(zoom,1)))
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
    // Compare whole spreads in screen space. Never enlarge a lead at the
    // cost of an unreadable companion or reflow a timed move.
    func rebalance(_ beat:inout Beat,screen:CGSize,story:Bool) {
        let ids = beat.panels
        guard (2...3).contains(ids.count), ids.first == beat.lead, Set(ids).count == ids.count,
              [.standard,.soft,.rail].contains(beat.layout), !beat.replay, beat.cut == nil,
              beat.destination == nil, beat.nativeCell == nil, !beat.columns,
              screen.width > screen.height, screen.height > 0, zoom > 1,
              ids.allSatisfy({ !shots[Self.source($0)].standalone }),
              ids.contains(where:{ shots[Self.source($0)].instances != nil }) else { return }
        let lead = shots[beat.lead], aspect = screen.width/screen.height
        let current = beat.spread?.slots(screen) ?? (story && !beat.inspection ?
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
        guard worst < 0.90 else { return }
        var best = baseline+0.025
        var selected:CardSpread?
        let ideal = min(0.76,max(0.46,lead.aspect/aspect))
        for share:CGFloat in [ideal,0.52,0.60,0.68,0.74,0.43] {
            if Task.isCancelled { return }
            var boxes = [CGRect(x:0,y:0,width:share,height:1)]
            let rows = CGFloat(ids.count-1)
            for j in 1..<ids.count {
                boxes.append(CGRect(x:share,y:CGFloat(j-1)/rows,width:1-share,height:1/rows))
            }
            var crops = [Int:CGRect](), score:CGFloat = 0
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
                } else if let wide = shot.columnCrop(size,target:target,zoom:cap) {
                    crop = wide
                } else { break }
                if let old = beat.pageCrops[key], current[j].width/old.width > size.width/crop.width*(j == 0 ? 1.03 : 1.26) { break }
                guard fill(crop) > max(0.76,worst-0.02) else { break }
                score += rect.width*rect.height*fill(crop)
                crops[key] = crop
            }
            score -= abs(share-ideal)*0.045
            if crops.count == ids.count, score > best {
                best = score
                selected = CardSpread(aspect:aspect,boxes:boxes,crops:crops,mask:0,reason:"Full-height lead · balanced companions")
            }
        }
        if let selected {
            beat.layout = selected.layout
            beat.spread = selected
            beat.pageCrops = selected.crops
            beat.leadShare = selected.boxes[0].width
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
