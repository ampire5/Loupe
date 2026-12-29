import Foundation
import LoupeCore

extension SequenceLabPlan {
    // Top-left normalized page coordinates. Only the AppKit slot boundary flips Y.
    struct CardSpread: Equatable, Sendable {
        let aspect: CGFloat
        let boxes: [CGRect]
        let crops: [Int:CGRect]
        let mask: Int32
        let reason: String
        var curve = [Float]()
        var matte:ForegroundMap?
        var matteCrop:CGRect?
        var layout:Layout { mask >= 40 ? .oblique : mask == 0 ? .rail : .framing }

        func slots(_ size:CGSize) -> [CGRect] {
            boxes.map { CGRect(x:$0.minX*size.width,y:(1-$0.maxY)*size.height,
                               width:$0.width*size.width,height:$0.height*size.height) }
        }
        static func trim(_ mask:Int32, y:CGFloat) -> CGFloat {
            let slope = CGFloat(mask-34)*0.16
            return abs(slope)*(slope < 0 ? 1-y : y)
        }
        func contains(_ point:CGPoint,in rect:CGRect,index:Int = 1) -> Bool {
            guard rect.contains(point), mask != 0 else { return rect.contains(point) }
            let x = (point.x-rect.minX)/rect.width, y = (point.y-rect.minY)/rect.height
            if mask == 38 { return hypot(x-0.5,y-0.5) <= 0.5 }
            if layout == .oblique {
                let lo = max(boxes[0].minX,boxes[1].minX)
                let hi = min(boxes[0].maxX,boxes[1].maxX)
                var line = lo+(hi-lo)*(mask == 40 ? y : 1-y)
                if curve.count == 33 {
                    let t = y*32, k = min(31,max(0,Int(t)))
                    line = CGFloat(curve[k])+CGFloat(curve[k+1]-curve[k])*(t-CGFloat(k))
                }
                return rect.minX < 1 ? x*hi <= line : lo+x*(1-lo) >= line
            }
            if let matte {
                let crop = matteCrop ?? CGRect(x:0,y:0,width:1,height:1)
                return matte.contains(CGPoint(x:crop.minX+x*crop.width,y:crop.minY+y*crop.height))
            }
            let inward = rect.minX < 1 ? 1-x : x
            let dx = (inward-Self.trim(mask,y:y))*rect.width
            let card = boxes.indices.contains(index) ? boxes[index] : nil
            let dy = min(card?.minY == 0 ? 1 : y, card?.maxY == 1 ? 1 : 1-y)*rect.height
            let radius = min(rect.width,rect.height)*0.055
            return hypot(max(0,radius-dx),max(0,radius-dy)) <= radius
        }
    }

    // Last chance for a pair with no safe corner. Use an existing
    // high-resolution detail rather than borrowing an unrelated photograph.
    func detailBesidePair(_ beat:Beat,screen:CGSize) -> Beat? {
        let i = beat.lead
        guard beat.panels.count == 2, beat.panels[0] == i, beat.panels[1] >= 0,
              beat.layout == .standard || beat.layout == .soft || beat.layout == .diagonal, !beat.inspection,
              !beat.replay, beat.nativeCell == nil, beat.destination == nil,
              !shots[i].standalone, screen.width > screen.height,
              beat.panels.allSatisfy({ id in
                  guard shots[id].aspect > 1, !shots[id].standalone else { return false }
                  guard let c = beat.pageCrops[id] else { return true }
                  return c.width >= 0.94 && c.height >= 0.94
              }) else { return nil }
        var page = beat
        page.panels.insert(~i,at:1)
        page.inspection = true
        page.columns = false
        for box in shots[i].lenses.prefix(3) {
            page.matched[~i] = box
            if let trial = quadrant(page,screen:screen,poorPair:true),
               let crop = trial.pageCrops[~i], let native = shots[i].nativeSize,
               crop.width*native.width >= screen.width/2, crop.height*native.height >= screen.height {
                return trial
            }
        }
        return nil
    }

    // A third photograph must add a different view of the same subject.
    // Never borrow future frames in Story or replace an explicit cut.
    func supportingRail(_ beat:Beat,screen:CGSize) -> (ids:[Int],spread:CardSpread)? {
        let i = beat.lead
        guard beat.reach >= 3, beat.panels.count == 2, beat.panels[0] == i,
              beat.panels[1] >= 0, beat.cut == nil, !beat.inspection, beat.destination == nil,
              beat.layout == .standard || beat.layout == .arc, beat.nativeCell == nil, shots[i].aspect > 1,
              beat.pageCrops.count < 2 || beat.pageCrops.values.contains(where:{ max($0.width,$0.height) > 1.35 })
        else { return nil }
        let peer = shots[beat.panels[1]]
        guard peer.aspect > 1, let key = shots[i].trackKeys.first(where:{ peer.subjects[$0] != nil }),
              let target = peer.subjects[key] else { return nil }
        for d in 1...min(3,beat.reach/2) {
            for id in [i-d,i+d] where shots.indices.contains(id) && !beat.panels.contains(id) {
                let other = shots[id]
                guard other.gridNumber-shots[i].gridNumber == id-i,
                      other.url.deletingLastPathComponent() == shots[i].url.deletingLastPathComponent(),
                      events[other.gridNumber]?.scene == events[shots[i].gridNumber]?.scene,
                      other.action == shots[i].action, let box = other.subjects[key],
                      !Self.similar(target,box,threshold:0.80), other.legibilityLoss(box) < 0.30 else { continue }
                var trial = beat
                trial.layout = .standard
                trial.panels.append(id)
                trial.matched[id] = box
                if let page = spread(for:trial,screen:screen,story:false,previous:nil,expanded:true) {
                    return (trial.panels,page)
                }
            }
        }
        return nil
    }

    func spread(for beat:Beat,screen:CGSize,story:Bool,previous:CardSpread?,expanded:Bool = false,frameOnly:Bool = false) -> CardSpread? {
        let ids = beat.panels
        guard (2...4).contains(ids.count), ids.first == beat.lead, ids.allSatisfy({ $0 >= 0 }),
              Set(ids).count == ids.count, beat.layout == .standard || beat.layout == .soft || beat.layout == .diagonal,
              beat.nativeCell == nil, beat.destination == nil, !beat.replay, !beat.inspection,
              screen.height > 0, screen.width > 0 else { return nil }
        let aspect = screen.width/screen.height
        let unit = CGRect(x:0,y:0,width:1,height:1)
        let lead = shots[beat.lead]
        let wide = aspect >= 1
        guard (lead.aspect > 1) == wide,
              ids.allSatisfy({ shots[$0].nativeSize != nil && !shots[$0].standalone && shots[$0].aspect > 0 })
        else { return nil }
        let purpose = intent(beat.lead,beat:beat)
        let subject = framingSubject(beat)
        let slots = story && beat.cut == nil && ids.count <= 3 ?
            SequenceLab.storySlots(aspects:ids.map { shots[$0].aspect },size:screen,share:beat.leadShare) :
            SequenceLab.slots(count:ids.count,size:screen,share:beat.leadShare,fraction:1,nested:false,columns:beat.columns)
        func fill(_ r:CGRect) -> CGFloat { min(1,1/r.width)*min(1,1/r.height) }
        var original:CGFloat = 0
        var guards = [[CGRect]]()
        for (j,id) in ids.enumerated() {
            let s = shots[id], cell = slots[j]
            let ratio = cell.width/cell.height/s.aspect
            let coverage = beat.pageCrops[id].map(fill) ?? min(ratio,1/ratio)
            original += coverage*cell.width*cell.height/(screen.width*screen.height)
            var boxes = s.faces + s.portraitBounds + s.protectedDetails
            boxes += [s.interaction,beat.matched[id],s.focus,subject.flatMap { s.subjects[$0] }].compactMap { $0 }
            guards.append(s.seamRegions(boxes.filter { !$0.isEmpty },margin:0.018))
        }
        let recovery = purpose == .resolve && beat.sceneRole == .release && original < 0.80 &&
            events[lead.gridNumber]?.closing != true && beat.pageCrops.count == 2
        let canFrame = subject != nil && (purpose != .resolve || recovery) && previous?.layout != .framing
        let matteCandidate = canFrame && ids.count == 2 && shots[ids[1]].instances != nil &&
            (purpose == .focus || purpose == .compare || purpose == .establish || purpose == .explore)
        guard matteCandidate || beat.layout == .diagonal || expanded || original < 0.89 || (canFrame && purpose == .focus && original < 0.98) else { return nil }
        func crop(_ j:Int,_ r:CGRect) -> CGRect {
            let s = shots[ids[j]]
            let ratio = aspect*r.width/r.height/s.aspect
            let protected = guards[j].reduce(CGRect.null) { $0.union($1) }
            let fit = max(1,ratio)
            guard !protected.isEmpty, let native = s.nativeSize else {
                return CGRect(x:(1-fit)/2,y:(1-fit/ratio)/2,width:fit,height:fit/ratio)
            }
            let w = min(fit,max(fit/min(1.45,max(1,zoom)),min(1,ratio),protected.width,
                                protected.height*ratio,screen.width*r.width/native.width))
            let h = w/ratio
            func origin(_ v:CGFloat,_ span:CGFloat) -> CGFloat {
                span >= 1 ? (1-span)/2 : min(1-span,max(0,v-span/2))
            }
            return CGRect(x:origin(protected.midX,w),y:origin(protected.midY,h),width:w,height:h)
        }
        if matteCandidate, let subject, !guards[0].isEmpty {
            // Only the face, selected action and annotated details are hard
            // exclusions. The silhouette itself is scored by projected overlap.
            let hard = lead.faces + lead.portraitBounds + lead.protectedDetails +
                [lead.interaction,beat.matched[ids[0]],lead.subjects[subject]].compactMap { $0 }
            var main = lead.columnCrop(screen,target:lead.subjects[subject],zoom:zoom) ?? crop(0,unit)
            let ratio = aspect/lead.aspect
            if main.width > 1, ratio > 1, ratio <= zoom, let native = lead.nativeSize,
               native.width >= screen.width {
                let keep = hard.reduce(CGRect.null) { $0.union($1) }
                let height = 1/ratio
                if keep.height+0.02 <= height {
                    main = CGRect(x:0,y:min(1-height,max(0,keep.midY-height/2)),width:1,height:height)
                }
            }
            if fill(main) >= 0.84, hard.allSatisfy({ main.insetBy(dx:-0.001,dy:-0.001).contains($0) }),
               let cutout = foregroundCard(ids,theme:subject,main:main,guards:hard,aspect:aspect) {
                return cutout
            }
        }
        let count = CGFloat(ids.count-1)
        var best:CardSpread?, score:CGFloat = expanded ? 0.86 : original+0.045
        if !frameOnly, wide, ids.count == 2, purpose != .resolve, previous?.layout != .oblique,
           let split = oblique(ids,aspect:aspect,guards:guards,crop:crop) {
            let value = 0.96+CGFloat(purpose.preference(.oblique))
            if beat.layout == .diagonal { return split }
            if value > score { best = split; score = value }
        }
        guard beat.layout != .diagonal else { return nil }
        // Try a full-height lead and stacked companions, or the transpose.
        let ideal = wide ? lead.aspect/aspect : aspect/lead.aspect
        for share in [min(0.79,max(0.53,ideal)),0.59,0.67,0.74] where !frameOnly {
            var boxes = [CGRect(x:0,y:0,width:share,height:1)]
            for j in 1..<ids.count {
                boxes.append(CGRect(x:share,y:CGFloat(j-1)/count,width:1-share,height:1/count))
            }
            if !wide { boxes = boxes.map { CGRect(x:$0.minY,y:$0.minX,width:$0.height,height:$0.width) } }
            var crops = [Int:CGRect](), value:CGFloat = 0
            for (j,id) in ids.enumerated() {
                let c = crop(j,boxes[j])
                crops[id] = c
                value += fill(c)*boxes[j].width*boxes[j].height
            }
            value += CGFloat(purpose.preference(.rail))
            if value > score && crops.values.allSatisfy({ fill($0) >= 0.75 }) {
                best = CardSpread(aspect:aspect,boxes:boxes,crops:crops,mask:0,reason:"Full lead · fitted side panels")
                score = value
            }
        }
        let centered = crop(0,unit)
        guard canFrame, !guards[0].isEmpty, fill(centered) >= 0.82 else { return best }
        if let subject, frameOnly || matteCandidate,
           let cutout = foregroundCard(ids,theme:subject,main:centered,guards:guards[0],aspect:aspect) {
            return cutout
        }
        guard score < 1.10 else { return best }
        for right in [false,true] {
            // Align the visible photograph away from the inserts. Empty
            // margins are now on their side instead of both screen edges.
            var main = centered
            if main.width > 1 { main.origin.x = right ? 0 : 1-main.width }
            let regions = guards[0].map { CGRect(x:($0.minX-main.minX)/main.width,y:($0.minY-main.minY)/main.height,
                                             width:$0.width/main.width,height:$0.height/main.height) }
            for width:CGFloat in [0.49,0.43,0.37,0.31,0.26] {
                let heights = ids.dropFirst().map { width*aspect/shots[$0].aspect }
                guard heights.allSatisfy({ $0 >= 0.16 && $0 <= 0.80 }) else { continue }
                let total = heights.reduce(0,+)+0.009*(count-1)
                guard total <= 1 else { continue }
                for bottom in [true,false] {
                    var y:CGFloat = bottom ? 1-total : 0
                    var boxes = [unit]
                    for h in heights {
                        boxes.append(CGRect(x:right ? 1-width : 0,y:y,width:width,height:h))
                        y += h+0.009
                    }
                    for mask:Int32 in [34,33,35,32,36] {
                        var safe = true
                        for j in 1..<ids.count {
                            let r = boxes[j]
                            for p in regions where p.intersects(r) {
                                let u = p.intersection(r)
                                let edge = right ? (u.maxX-r.minX)/width : (r.maxX-u.minX)/width
                                let a = CardSpread.trim(mask,y:(u.minY-r.minY)/r.height)
                                let b = CardSpread.trim(mask,y:(u.maxY-r.minY)/r.height)
                                if edge >= min(a,b) { safe = false; break }
                            }
                            // Conservative clearance for both the slope and the rounded tips.
                            if guards[j].isEmpty { safe = false }
                            for p in guards[j] {
                                let edge = right ? p.minX : 1-p.maxX
                                if edge < 0.065+max(CardSpread.trim(mask,y:p.minY),CardSpread.trim(mask,y:p.maxY)) { safe = false }
                            }
                            if !safe { break }
                        }
                        guard safe else { continue }
                        let repeatSide = previous.map { $0.mask != 0 && ($0.boxes[1].minX > 0) == right } ?? false
                        let recovered = max(0,1-1/main.width)*total*0.75
                        let value = fill(main)+recovered-0.075+width*0.15-CGFloat(abs(mask-34))*0.004-(repeatSide ? 0.04 : 0)
                        let ranked = value+(recovery ? 0 : CGFloat(purpose.preference(.framing)))
                        if ranked > score {
                            score = ranked
                            var crops = Dictionary(uniqueKeysWithValues:ids.map { ($0,unit) })
                            crops[ids[0]] = main
                            best = CardSpread(aspect:aspect,boxes:boxes,crops:crops,mask:mask,
                                          reason:mask == 34 ? "Framing · related views in clear space" : "Framing · trimmed around the subject")
                        }
                        break
                    }
                }
            }
        }
        return best
    }
}
