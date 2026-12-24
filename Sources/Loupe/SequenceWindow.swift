import AppKit
import LoupeCore
import LoupeRender

// A block is addressed by absolute grid position. Planning and reversing it
// never depend on the direction of entry, cache hits or decode completion.
extension SequenceLabPlan {
    enum Layout: String, Sendable {
        case framing, oblique, rail, standard, diagonal, inset, soft, strip, gallery, center, film, parallel, sheet
        case arc, lens, folio, triptych, rounded, bands, filmPair, filmColumn, filmSurround

        var customSpread: Bool { self == .framing || self == .oblique || self == .rail }
        var masked: Bool { customSpread || self == .diagonal || self == .inset || self == .arc || self == .lens || self == .rounded }
        var overlay: Bool { self == .framing || self == .rounded || self == .lens || self == .inset }

        func contains(_ point:CGPoint, in cell:CGRect) -> Bool {
            guard cell.contains(point) else { return false }
            let radius = min(cell.width,cell.height) * (self == .lens ? 0.5 : 0.12)
            let dx = max(0, abs(point.x-cell.midX)-cell.width/2+radius)
            let dy = max(0, abs(point.y-cell.midY)-cell.height/2+radius)
            return hypot(dx,dy) <= radius
        }

        func styled(_ shape:ContextSettings.Shape, count:Int) -> Self {
            guard count == 2 else { return self }
            switch shape {
            case .automatic: return self == .inset ? .rounded : self
            case .grid: return .standard
            case .diagonal: return .diagonal
            case .rounded: return .rounded
            case .lens: return .lens
            }
        }

        func slots(_ ids: [Int], size: CGSize) -> [CGRect]? {
            let w = size.width, h = size.height
            func box(_ x:CGFloat,_ y:CGFloat,_ a:CGFloat,_ b:CGFloat) -> CGRect {
                CGRect(x:w*x,y:h*y,width:w*a,height:h*b)
            }
            let order = ids.sorted()
            let n = CGFloat(ids.count)
            switch self {
            case .arc where ids.count == 2:
                return [box(0.42,0,0.58,1),box(0,0,0.58,1)]
            case .lens where ids.count == 2:
                let d = min(h*0.44,w*0.255)
                return [box(0,0,1,1),CGRect(x:w*0.025,y:(h-d)/2,width:d,height:d)]
            case .folio where ids.count == 3:
                return [box(0,0.5,0.5,0.5),box(0.5,0,0.5,1),box(0,0,0.5,0.5)]
            case .triptych where ids.count == 3:
                return [box(0.25,0,0.50,1),box(0,0,0.25,1),box(0.75,0,0.25,1)]
            case .diagonal where ids.count == 2:
                return [box(0.42,0,0.58,1),box(0,0,0.58,1)]
            case .rounded where ids.count == 2:
                return [box(0,0,1,1),box(0.032,0.065,0.31,0.46)]
            case .inset where ids.count == 2:
                return [box(0,0,1,1),box(0.025,0.06,0.28,0.42)]
            case .bands where (4...6).contains(ids.count):
                let top = ids.count-2
                return ids.indices.map { j in
                    j < top ? box(CGFloat(j)/CGFloat(top),0.36,1/CGFloat(top),0.64)
                            : box(CGFloat(j-top)/2,0,0.5,0.36)
                }
            case .strip:
                return ids.map { box(CGFloat(order.firstIndex(of:$0)!)/n,0,1/n,1) }
            case .gallery where ids.count == 4:
                return [box(0,0,0.66,1)] + (0..<3).map { box(0.66,CGFloat(2-$0)/3,0.34,1/3) }
            case .center where ids.count == 5:
                return [box(0.30,0,0.40,1),box(0,0.5,0.30,0.5),box(0,0,0.30,0.5),
                        box(0.70,0.5,0.30,0.5),box(0.70,0,0.30,0.5)]
            case .filmColumn where ids.count == 5:
                return [box(0,0,0.37,1),box(0.37,0,0.37,1)]
                    + (0..<3).map { box(0.74,CGFloat(2-$0)/3,0.26,1/3) }
            case .filmPair where (4...8).contains(ids.count):
                let row = n-2
                let band = max(0.25,min(0.41,1.08/row))
                let leads = [box(0,band,0.5,1-band),box(0.5,band,0.5,1-band)]
                return leads + (0..<(ids.count-2)).map { box(CGFloat($0)/row,0,1/row,band) }
            case .filmSurround where (6...8).contains(ids.count):
                let upper = (ids.count-2)/2, lower = ids.count-2-upper
                let top:CGFloat = upper == 2 ? 0.29 : 0.25
                let bottom:CGFloat = lower == 2 ? 0.29 : 0.25
                var cells = [box(0,bottom,0.5,1-top-bottom),box(0.5,bottom,0.5,1-top-bottom)]
                for j in 0..<upper { cells.append(box(CGFloat(j)/CGFloat(upper),1-top,1/CGFloat(upper),top)) }
                for j in 0..<lower { cells.append(box(CGFloat(j)/CGFloat(lower),0,1/CGFloat(lower),bottom)) }
                return cells
            case .film where ids.count >= 4:
                return [box(0,0.32,1,0.68)] + (1..<ids.count).map { box(CGFloat($0-1)/(n-1),0,1/(n-1),0.32) }
            case .parallel where ids.count == 6:
                let sources = ids.filter { $0 >= 0 }.sorted()
                guard sources.count == 3 else { return nil }
                return ids.map { id in
                    box(CGFloat(sources.firstIndex(of:SequenceLabPlan.source(id))!)/3,id < 0 ? 0 : 0.5,1/3,0.5)
                }
            case .sheet where ids.count == 8:
                return ids.map { id in
                    let index = order.firstIndex(of:id)!
                    return box(CGFloat(index%4)/4,index<4 ? 0.5 : 0,0.25,0.5)
                }
            default: return nil
            }
        }
    }

    func reach(_ i:Int, width:Int) -> Int {
        contextChoice(i,width:width).size
    }

    func contextChoice(_ i:Int,width:Int) -> (size:Int,reason:String) {
        guard width == 0 else { return (width,"Fixed window") }
        let near = Self.neighborhood(anchor:i,count:shots.count,radius:3)
        let labels = near.compactMap { shots[$0].action }
        let cuts = zip(labels,labels.dropFirst()).filter { $0 != $1 }.count
        if let event = events[shots[i].gridNumber], let act = event.act {
            let number = shots[i].gridNumber
            let distance = act.peak.map { abs($0-number) } ?? Int.max
            if distance <= 2 || event.phase == .onset || event.phase == .peak {
                let room = min(number-act.chapter.lowerBound,act.chapter.upperBound-number)
                if room >= 5 && cuts <= 1 { return (11,"Space around the peak") }
                return (room >= 2 || distance == 0 ? 7 : 5,"Approach or peak · respect chapter edge")
            }
            if event.phase == .release || event.closing { return (5,"Release · narrow the comparison") }
            if cuts > 1 {
                // A recurring anchor can bridge noisy changes of label.
                let keys = shots[i].subjects.keys
                let support = near.filter { j in keys.contains { shots[j].subjects[$0] != nil } }.count
                let same = near.filter { events[shots[$0].gridNumber]?.scene == event.scene }.count
                if same <= 2 && (support < 4 || cuts >= 3) { return (3,"Short scene · changing action") }
                return (support >= 4 && same >= 4 ? 7 : support >= 2 ? 5 : 3, support >= 2 ? "Recurring subject across cuts" : "No common subject")
            }
        }
        if cuts > 1 { return (3,"Several action changes") }
        if cuts == 1 { return (5,"Action change") }
        let observed = near.filter { !shots[$0].subjects.isEmpty }
        if observed.count >= 4 {
            let tracks = observed.map { Set(shots[$0].subjects.keys) }
            let jumps = zip(tracks,tracks.dropFirst()).filter { a,b in
                a.intersection(b).count * 3 < a.union(b).count
            }.count
            if jumps >= 3 { return (3,"Changing subjects") }
            if jumps >= 2 { return (5,"Subject change") }
            if jumps == 0 && tracks.dropFirst().allSatisfy({ $0 == tracks[0] }) { return (11,"Stable subjects") }
        }
        let frames = near.compactMap { shots[$0].focus }
        if frames.count >= 4, let first = frames.first,
           frames.allSatisfy({ Self.similar(first,$0,threshold:0.65) }) { return (11,"Stable framing") }
        return (7,"Local continuity")
    }

    // Compare the same localized subject across a continuous scene.
    // Separate evidence is required for both rows of a parallel edit.
    func feature(_ i:Int, width:Int, detail:ContextSettings.Detail) -> Beat? {
        guard width >= 5, !shots[i].standalone else { return nil }
        let lead = shots[i]
        let radius = width/2
        var lo = i, hi = i
        while lo > max(0,i-radius), shots[lo-1].action == lead.action,
              shots[lo-1].gridNumber+1 == shots[lo].gridNumber { lo -= 1 }
        while hi < min(shots.count-1,i+radius), shots[hi+1].action == lead.action,
              shots[hi].gridNumber+1 == shots[hi+1].gridNumber { hi += 1 }
        let run = Array(lo...hi)
        guard run.count >= 4 else { return nil }
        var tracks = [(key:String,ids:[Int],score:CGFloat)]()
        for key in lead.trackKeys {
            let ids = run.filter { shots[$0].subjects[key] != nil && !shots[$0].standalone }
            guard ids.count >= 3 else { continue }
            let boxes = ids.compactMap { shots[$0].subjects[key] }
            var change: CGFloat = 0
            for (a,b) in zip(boxes,boxes.dropFirst()) {
                change += hypot(a.midX-b.midX,a.midY-b.midY) + abs(a.width-b.width)+abs(a.height-b.height)
            }
            if change >= 0.12 { tracks.append((key,ids,change)) }
        }
        tracks.sort { $0.score == $1.score ? $0.key < $1.key : $0.score > $1.score }
        func make(_ layout: Layout, _ ids:[Int], _ tracksUsed:[String]) -> Beat? {
            guard let slots = layout.slots(ids,size:viewport) else { return nil }
            var result = Beat(lead:i,panels:ids,seconds:0,chapter:lead.motif,overview:true)
            result.layout = layout
            for (j,id) in ids.enumerated() {
                if j == 0 && [.film,.gallery,.center].contains(layout) { continue }
                let k = Self.source(id)
                let key = tracksUsed[id < 0 ? 1 : 0]
                guard let box = shots[k].subjects[key] else { return nil }
                if layout == .sheet {
                    let crop = shots[k].sheetCrop(box,in:slots[j].size)
                    let visible = crop.intersection(box)
                    guard crop.width <= 1.10, crop.height <= 1.10, !visible.isNull,
                          visible.width*visible.height >= box.width*box.height*0.85 else { return nil }
                    result.matched[id] = box
                    continue
                }
                let crop = shots[k].detailCrop(box,in:slots[j].size,zoom:zoom)
                let visible = crop.intersection(CGRect(x:0,y:0,width:1,height:1))
                guard visible.width*visible.height > 0.72*crop.width*crop.height,
                      min(box.width/crop.width,box.height/crop.height) >= 0.10 else { return nil }
                if id < 0, let other = result.matched[k] {
                    let previous = shots[k].detailCrop(other,in:slots[j].size,zoom:zoom)
                    if Self.similar(previous,crop,threshold:0.55) { return nil }
                }
                result.matched[id] = box
            }
            result.cut = .series(tracksUsed.joined(separator:" / "))
            return result
        }
        // An eight-shot recap needs a continuous, changing run. A shared
        // format or eight unrelated detections do not qualify.
        let purpose = intent(i)
        if events[lead.gridNumber] != nil && purpose == .resolve { return nil }
        let recap = events[lead.gridNumber] == nil ? (lead.gridNumber-1)/5 % 2 == 1 : purpose == .compare
        if width >= 11, lead.gridNumber > 4, recap,
           let track = tracks.first(where: { $0.ids.count >= 8 && $0.score >= 0.6 }) {
            let peers = track.ids.filter { $0 != i }.sorted { (abs($0-i),$0) < (abs($1-i),$1) }
            if let beat = make(.sheet,[i]+peers.prefix(7),[track.key]) { return beat }
        }
        let parallel = events[lead.gridNumber] == nil ? (lead.gridNumber-1)/5 % 3 != 1 : purpose == .compare || purpose == .explore
        if width >= 7 && detail.explores && parallel {
            for a in tracks {
                for b in tracks where a.key != b.key {
                    let both = a.ids.filter { b.ids.contains($0) }
                    guard let l = both.last(where:{$0<i}),let r = both.first(where:{$0>i}) else { continue }
                    if let beat = make(.parallel,[i,l,r,~i,~l,~r],[a.key,b.key]) { return beat }
                }
            }
        }
        for track in tracks where track.ids.count >= 4 {
            let others = track.ids.filter { $0 != i }
            if width >= 7 && others.count >= 4 {
                let left = others.filter { $0 < i }.suffix(2)
                let right = others.filter { $0 > i }.prefix(2)
                if left.count == 2 && right.count == 2 {
                    let ids = [i]+left+right
                    let layouts: [Layout] = lead.aspect < 1 ? [.center,.strip] :
                        track.score >= 0.60 ? [.strip,.film] : [.film,.strip]
                    for layout in layouts.sorted(by:{ purpose.preference($0) > purpose.preference($1) }) {
                        if let beat = make(layout,ids,[track.key]) { return beat }
                    }
                }
            }
            let peers = others.sorted { (abs($0-i),$0) < (abs($1-i),$1) }.prefix(3).sorted()
            if let beat = make(.gallery,[i]+peers,[track.key]) { return beat }
        }
        return nil
    }

    // Keep the chosen targets. Contrast a close view with a medium view
    // only when both would otherwise read at nearly the same scale.
    func paceInspections(_ steps:inout [Beat], detail:ContextSettings.Detail, afterAccent:Bool) {
        let indices = steps.indices.filter { steps[$0].inspection }
        guard !indices.isEmpty else { return }
        var history = [Int:[CGRect]]()
        for (ordinal,k) in indices.enumerated() {
            let beat = steps[k]
            let slots = SequenceLab.slots(count:beat.panels.count,size:viewport,share:beat.leadShare,
                                          fraction:1,nested:false,columns:beat.columns)
            var views = [(id:Int,cell:Int,target:CGRect,crop:CGRect,gain:CGFloat)]()
            for (j,id) in beat.panels.enumerated().dropFirst() {
                let source = Self.source(id), shot = shots[source]
                let lenses = detail == .study || prefersDetail ? shot.lenses : shot.targets
                guard let pick = beat.choices[source], lenses.indices.contains(pick) else { continue }
                let ceiling = beat.detailCeilings[id] ?? Beat.lensZoom(zoom,study:detail == .study,cell:j)
                let crop = shot.detailCrop(lenses[pick],in:slots[j].size,zoom:ceiling)
                let fit = min(slots[j].width,slots[j].height*shot.aspect)
                views.append((id,j,lenses[pick],crop,slots[j].width/crop.width/fit))
            }
            let peak = views.map(\.gain).max() ?? 1
            let low = views.map(\.gain).min() ?? 1
            let pair = views.count == 2 && peak < low*1.2
            // Open wider after a dense screen. Tighten toward the end
            // of an inspection run, then leave room for the next scene.
            let build = indices.count > 1 && ordinal < indices.count-1
            let release = afterAccent && ordinal == 0
            if pair {
                let fraction:CGFloat = release ? 0.62 : build ? 0.68 : 0.76
                let ceiling = max(1.45,peak*fraction)
                let candidates = views.indices.sorted { a,b in
                    // Preserve detail on the smaller subject and the lead.
                    func area(_ n:Int) -> CGFloat {
                        let v = views[n]
                        return v.id < 0 ? 0 : v.target.width*v.target.height
                    }
                    return area(a) > area(b)
                }
                for n in candidates {
                    let view = views[n], source = Self.source(view.id), shot = shots[source]
                    // Do not soften the only tight angle of a pair.
                    if view.gain >= 2.6 && low < 2.6 { continue }
                    let cell = slots[view.cell]
                    let crop = shot.detailCrop(view.target,in:cell.size,zoom:ceiling)
                    let projected = cell.width/crop.width
                    let fit = min(cell.width,cell.height*shot.aspect)
                    let leadFit = min(slots[0].width,slots[0].height*shot.aspect)
                    guard projected >= 1.35*fit, projected < view.gain*fit*0.85,
                          view.id >= 0 || projected >= MontageFrame.minimumDetailGain*leadFit,
                          !(history[source] ?? []).contains(where:{ Self.similar($0,crop) }) else { continue }
                    steps[k].detailCeilings[view.id] = ceiling
                    views[n].crop = crop
                    break
                }
            }
            for view in views { history[Self.source(view.id),default:[]].append(view.crop) }
        }
    }

    // Give one small subject the larger cell. Keep the overview alongside
    // it and reject a repeat at the same projected size, even in a new slot.
    private func closePair(_ i:Int, steps:[Beat], detail:ContextSettings.Detail) -> Beat? {
        let shot = shots[i]
        guard allowsCloseUps, !shot.standalone, (steps.count > 1 || prefersDetail),
              let native = shot.nativeSize, native.width > 0, native.height > 0 else { return nil }
        let screen = screenPixels ?? viewport
        let original:CGFloat = shot.aspect < 1 ? 0.38 : 0.34
        let roomy = min(0.48,max(original,shot.aspect*screen.height/screen.width*0.76))
        // Preserve the original screen-space zoom budget if the overview
        // takes more room. Native sampling still limits the insert.
        let share = roomy
        let slot = CGSize(width:screen.width*(1-share),height:screen.height)
        let fit = min(slot.width/native.width,slot.height/native.height)
        let originalFit = min(screen.width*(1-original)/native.width,screen.height/native.height)
        let ceiling = min(zoom*originalFit,1)/fit
        let lenses = detail == .study || prefersDetail ? shot.lenses : shot.targets
        var prior = [(CGRect,CGFloat)]()
        for beat in steps where beat.panels.contains(~i) {
            guard let j = beat.panels.firstIndex(of:~i) else { continue }
            let cell = SequenceLab.slots(count:beat.panels.count,size:screen,share:beat.leadShare,
                                         fraction:1,nested:false,columns:beat.columns)[j]
            let pick = beat.choices[i] ?? 0
            guard lenses.indices.contains(pick) else { continue }
            let crop = shot.detailCrop(lenses[pick],in:cell.size,zoom:beat.detailCeilings[~i] ?? zoom)
            prior.append((crop,cell.width/crop.width))
        }
        let baseline = min(screen.width,screen.height*shot.aspect)
        var best: (CGRect,CGFloat)?
        for target in lenses.prefix(24) where !target.isEmpty {
            let crop = shot.detailCrop(target,in:slot,zoom:ceiling)
            let projected = slot.width/crop.width
            guard projected >= baseline*MontageFrame.minimumDetailGain,
                  min(target.width/crop.width,target.height/crop.height) >= 0.12,
                  !prior.contains(where:{ Self.similar($0.0,crop,threshold:0.55) &&
                      projected < $0.1*MontageFrame.minimumDetailGain }) else { continue }
            let loss = shot.cropLoss(target,crop:crop,pixels:slot)
            let score = projected * (1-0.9*loss)
            if score > (best?.1 ?? 0) { best = (target,score) }
        }
        guard let target = best?.0, let first = steps.first else { return nil }
        return Beat(lead:i,panels:[i,~i],seconds:0,chapter:first.chapter,leadShare:share,
                    overview:true,matched:[~i:target],reach:first.reach,detailCeilings:[~i:ceiling])
    }

    // Prefer the point of greatest change in a run of equally dense
    // candidates. Ties keep grid order, including when traversing backward.
    func movement(at i:Int) -> CGFloat {
        let shot = shots[i]
        var peak:CGFloat = 0
        for neighbor in [i-1,i+1] where shots.indices.contains(neighbor) {
            let peer = shots[neighbor]
            guard abs(peer.gridNumber-shot.gridNumber) == 1, peer.action == shot.action else { continue }
            for key in shot.trackKeys {
                guard let a = shot.subjects[key], let b = peer.subjects[key] else { continue }
                let motion = hypot(a.midX-b.midX,a.midY-b.midY)
                peak = max(peak,motion + abs(a.width-b.width) + abs(a.height-b.height))
            }
        }
        return peak
    }

    // Establish a subject, then cut into the next composition. Dense
    // comparisons, exit bridges and detail inserts are already moving the eye.
    private func direct(_ steps:inout [Beat], automatic:Bool, allowLens:Bool) {
        guard var first = steps.first else { return }
        let i = first.lead, shot = shots[i]
        guard !shot.standalone else { return }
        let screen = screenPixels ?? viewport
        if automatic && viewport.width > viewport.height {
            // At a confirmed boundary show the old state, the new lead and
            // a second observation. Otherwise emphasize a local motion peak.
            for j in steps.indices {
                switch steps[j].cut {
                case .arrival where steps[j].layout != .diagonal && i > 0 && i+1 < shots.count && steps[j].panels == [i,i-1]:
                    let ids = [i,i-1,i+1]
                    guard ids.allSatisfy({ !shots[$0].standalone }),
                          let before = shots[i-1].focus ?? shots[i-1].targets.first,
                          let after = shots[i+1].focus ?? shots[i+1].targets.first else { continue }
                    steps[j] = Beat(lead:i,panels:ids,seconds:0,chapter:shot.motif,overview:true,
                                    cut:steps[j].cut,matched:[i-1:before,i+1:after],layout:.triptych,reach:first.reach)
                case .series where steps[j].panels.count == 3 && steps[j].layout == .standard:
                    steps[j].layout = .triptych
                default: break
                }
            }
            first = steps[0]
            // Use a quiet corner of the photograph. Check again at draw
            // time against the actual crop, including manual framing.
            let ratio = viewport.width/viewport.height/shot.aspect
            let fitted = CGRect(x:min(0,(1-ratio)/2),y:min(0,(1-1/ratio)/2),
                                width:max(1,ratio),height:max(1,1/ratio))
            if allowLens, ratio < 1.65,
               shot.lensFrame(crop:fitted,screen:viewport,preferRight:false) != nil,
               let j = steps.firstIndex(where:{ beat in
                   guard beat.panels.count == 2, beat.panels[1] >= 0 else { return false }
                   if case .preview = beat.cut { return true }
                   return beat.inspection
               }) {
                let peer = steps[j].panels[1]
                let pick = steps[j].choices[peer] ?? 0
                let lenses = shots[peer].lenses
                if let box = steps[j].matched[peer] ?? (lenses.indices.contains(pick) ? lenses[pick] : nil) {
                    let crop = shots[peer].detailCrop(box,in:CGSize(width:1,height:1),zoom:zoom)
                    func withinLens(_ rect:CGRect) -> Bool {
                        let x = abs(rect.midX-crop.midX)+rect.width/2
                        let y = abs(rect.midY-crop.midY)+rect.height/2
                        return hypot(x/crop.width,y/crop.height) < 0.48
                    }
                    if withinLens(box), shots[peer].faces.allSatisfy({ !crop.intersects($0) || withinLens($0) }) {
                        steps[j].layout = .lens
                        steps[j].matched[peer] = box
                    }
                }
            }
            // Bend a seam only for related views with room on both sides.
            if first.panels.count == 2, first.cut == nil, first.panels[1] >= 0, first.overview {
                let peer = shots[first.panels[1]]
                if shot.action == peer.action && !peer.standalone,
                   !Set(shot.subjects.keys).isDisjoint(with:peer.subjects.keys),
                   shot.faces.allSatisfy({ $0.minX > 0.25 }),peer.faces.allSatisfy({ $0.maxX < 0.75 }),
                   movement(at:i) > 0.12,
                   (i == 0 || movement(at:i) > movement(at:i-1)),
                   (i+1 == shots.count || movement(at:i) >= movement(at:i+1)) {
                    steps[0].layout = .arc
                }
            }
        }
        guard first.overview, first.cut == nil, first.panels.count <= 3,
              (steps.count > 1 || (automatic && first.panels.count == 1 && shot.nativeSize != nil)),
              steps[0].layout == .standard, allowsCloseUps else { return }
        let cell = SequenceLab.slots(count:first.panels.count,size:screen,share:first.leadShare,
                                     fraction:1,nested:false)[0].size
        let fit = min(cell.width,cell.height*shot.aspect)
        let cap = prefersDetail ? 2.65 : 2.25
        let ceiling = min(zoom,cap,(shot.nativeSize?.width ?? .infinity)/fit)
        guard ceiling >= 1.35 else { return }
        let next = steps.dropFirst().first
        let follow = next?.matched[~i] ?? next?.matched[i]
        let subjects = shot.subjects.keys.sorted().compactMap { shot.subjects[$0] }
        let candidates = [follow].compactMap { $0 } + shot.targets + subjects
        for target in candidates where !target.isEmpty {
            let crop = shot.detailCrop(target,in:cell,zoom:ceiling)
            guard cell.width/crop.width >= fit*1.35, crop.contains(target),
                  min(target.width/crop.width,target.height/crop.height) >= 0.10 else { continue }
            // Interpolating a protected end alone can sweep over a face.
            let w = cell.width/fit, h = cell.height*shot.aspect/fit
            let start = CGRect(x:(1-w)/2,y:(1-h)/2,width:w,height:h)
            guard shot.faces.allSatisfy({ crop.insetBy(dx:-0.001,dy:-0.001).contains($0) }),
                  start.contains(crop) else { continue }
            steps[0].destination = crop
            steps[0].cameraTarget = target
            break
        }
    }

    func directEvent(_ event:Event, at id:Int, steps:inout [Beat], limit:Int, detail:ContextSettings.Detail) {
        guard !steps.isEmpty else { return }
        for j in steps.indices { steps[j].chapterRole = event.stage }
        guard limit == 0, detail != .quick else { return }
        if event.closing {
            let last = steps.count-1
            if steps[last].cut == nil && !steps[last].inspection && steps[last].panels.count <= 2 {
                steps[last].overview = true
                steps[last].destination = nil
                steps[last].widthApproach = false
            }
        } else if event.accent, detail.explores, emphasis != .wide,
                  let target = shots[id].interaction ?? (event.phase == .peak ? nil : shots[id].focus), !shots[id].standalone,
                  let k = steps.firstIndex(where:{ !$0.settled && !$0.isCollection && !$0.inspection && $0.cut == nil && !$0.layout.masked && !$0.panels.contains(~id) }) {
            // A solo return after a close pair is a release. Repeating
            // the pair's subject full-screen would erase that distinction.
            if k > 0, steps[k].panels.count == 1, steps[k].overview,
               steps[k-1].matched[~id] != nil { return }
            if steps[k].pageCrops[id] != nil && steps[k].panels.count > 1 { return }
            steps[k].pageCrops[id] = nil
            steps[k].matched[id] = target
            steps[k].destination = nil
        }
    }

    // Kept only while planning one deterministic phrase. Never update on playback.
    struct EditMemory {
        var recent = [Beat]()
        var views = [[ProjectedView]]()
        var folder:URL?
    }

    // Re-evaluate the final slots after rhythm and variation. A thin column
    // can magnify a horizontal subject while still showing nearly the whole
    // pose. Compare subject area and displayed magnification together.
    func balanceInsert(_ beat:inout Beat) {
        let id = ~beat.lead
        guard beat.inspection, beat.layout == .standard, beat.matched[id] == nil, let j = beat.panels.firstIndex(of:id),
              let pick = beat.choices[beat.lead] else { return }
        let shot = shots[beat.lead]
        guard shot.lenses.indices.contains(pick) else { return }
        let target = shot.lenses[pick]
        func score(_ share:CGFloat,_ columns:Bool,_ ceiling:CGFloat) -> CGFloat {
            let cells = SequenceLab.slots(count:beat.panels.count,size:viewport,share:share,
                                          fraction:1,nested:false,columns:columns)
            let cell = cells[j], hero = cells[0]
            let crop = shot.detailCrop(target,in:cell.size,zoom:ceiling)
            let fit = min(hero.width,hero.height*shot.aspect)
            let gain = cell.width/crop.width/fit
            let occupancy = sqrt(target.width*target.height/(crop.width*crop.height))
            let fill = min(1,1/crop.width)*min(1,1/crop.height)
            let coverage = fit/hero.width * (fit/shot.aspect)/hero.height
            return min(gain/1.85,occupancy/0.31,fill/0.8,coverage/0.81)
        }
        let current = beat.detailCeilings[id] ?? zoom
        var best = score(beat.leadShare,beat.columns,current)
        guard best < 1 else { return }
        let options:[(CGFloat,Bool)] = [(beat.leadShare,beat.columns),(0.56,false),(0.63,false),(0.50,false),(0.40,true),(0.42,false)]
        for (share,columns) in options where !columns || beat.panels.count == 3 {
            var cap = zoom
            // A small cell has a much smaller fit scale. Express the permitted
            // magnification in screen pixels and stop at native sampling.
            if zoom > 1, let screen = screenPixels, let native = shot.nativeSize, native.width > 0, native.height > 0,
               screen.width > 0, screen.height > 0, shot.legibilityLoss(target) < 0.25 {
                let slot = SequenceLab.slots(count:beat.panels.count,size:screen,share:share,
                                              fraction:1,nested:false,columns:columns)[j]
                let fit = min(slot.width/native.width,slot.height/native.height)
                let fullFit = min(screen.width/native.width,screen.height/native.height)
                let sampling = min(1,8192/max(native.width,native.height))
                cap = max(zoom,min(zoom*fullFit,sampling)/fit)
            }
            let value = score(share,columns,cap)
            guard value > best+0.04 else { continue }
            best = value
            beat.leadShare = share
            beat.columns = columns
            beat.detailCeilings[id] = cap
            if best >= 1 { break }
        }
    }

    struct ProjectedView {
        let source:Int
        let crop:CGRect
        let scale:CGFloat
        var spread:Spread?
    }

    func repeats(_ a:ProjectedView, _ b:ProjectedView, samePage:Bool = false) -> Bool {
        if !samePage, let a = a.spread, let b = b.spread, !a.matches(b) { return false }
        guard min(a.scale,b.scale) >= 0.73*max(a.scale,b.scale) else { return false }
        if a.source == b.source { return Self.similar(a.crop,b.crop,threshold:0.60) }
        guard let first = shots[a.source].quality, let second = shots[b.source].quality else { return false }
        return first.resembles(a.crop,other:second,in:b.crop)
    }

    // Resolve optional inspections on the planning worker. Keep story cues,
    // authored comparisons and the first visit to every grid anchor intact.
    private func editViews(_ beat:inout Beat, memory:EditMemory, optional:Bool) -> [ProjectedView]? {
        guard beat.layout == .standard, beat.cut == nil, (1...3).contains(beat.panels.count),
              viewport.width > 0, viewport.height > 0 else { return [] }
        let lead = shots[beat.lead]
        let insert = beat.panels.contains(~beat.lead)
        let inspection = beat.inspection || insert
        if lead.aspect < 1, beat.overview || beat.inspection, beat.panels.count > 1, !beat.columns {
            // A fitted portrait should occupy the entire overview column.
            let share = lead.aspect*viewport.height/viewport.width
            if (0.30...0.52).contains(share) { beat.leadShare = share }
        }
        if beat.inspection && beat.panels.count > 1 && !beat.columns {
            // A landscape overview in a narrow rail can lose half its area.
            let ideal = lead.aspect*viewport.height/viewport.width
            if beat.leadShare < ideal*0.68 {
                beat.leadShare = max(beat.leadShare,min(0.56,ideal*0.74))
            }
        }
        let cells = SequenceLab.slots(count:beat.panels.count,size:viewport,share:beat.leadShare,
                                      fraction:1,nested:false,columns:beat.columns)
        let unit = CGRect(x:0,y:0,width:1,height:1)
        let fit = min(cells[0].width,cells[0].height*lead.aspect)
        let hero = ProjectedView(source:beat.lead,crop:unit,scale:fit,spread:Spread(beat,index:0,slot:cells[0]))
        var views = [hero]
        var novel = false
        for (j,id) in beat.panels.enumerated().dropFirst() {
            let source = Self.source(id), shot = shots[source], cell = cells[j]
            let lenses = shot.lenses
            let pick = beat.choices[source] ?? 0
            let target = beat.matched[id] ?? (lenses.indices.contains(pick) ? lenses[pick] : nil)
            let ceiling = beat.detailCeilings[id] ?? zoom
            func project(_ box:CGRect) -> ProjectedView {
                let crop = shot.detailCrop(box,in:cell.size,zoom:ceiling)
                return ProjectedView(source:source,crop:crop,scale:cell.width/crop.width,spread:Spread(beat,index:j,slot:cell))
            }
            guard (inspection || beat.detailSource == id), let target, !target.isEmpty else {
                views.append(ProjectedView(source:source,crop:unit,scale:min(cell.width,cell.height*shot.aspect),spread:Spread(beat,index:j,slot:cell)))
                continue
            }
            func repeated(_ view:ProjectedView) -> Bool {
                views.contains { repeats(view,$0,samePage:true) } || memory.views.contains { page in
                    page.contains { repeats(view,$0) }
                }
            }
            var selected = target
            var view = project(target)
            if repeated(view), (beat.studyExtra || beat.detailSource == id), beat.matched[id] == nil {
                // Only use primary lenses here: reserve indices are not
                // addressable in every detail mode.
                for (index,box) in shot.targets.prefix(8).enumerated() where index != pick && !box.isEmpty {
                    let other = project(box)
                    if !repeated(other), shot.legibilityLoss(box) <= shot.legibilityLoss(target)+0.08,
                       other.scale >= (id < 0 ? fit : min(cell.width,cell.height*shot.aspect))*MontageFrame.minimumDetailGain {
                        beat.choices[source] = index
                        if !beat.inspection { beat.matched[id] = box }
                        selected = box
                        view = other
                        break
                    }
                }
            }
            let weak = id < 0 && SequenceLab.redundantInsert(
                main:MontageTile(rect:CGRect(x:0,y:0,width:fit,height:fit/lead.aspect),source:unit),
                rect:cell,crop:view.crop,target:selected)
            // Resolve the renderer’s weak-insert fallback before recording
            // history. Reflow changes the remaining crop and its scale.
            if weak && beat.studyExtra && beat.panels.count == 3 {
                beat.panels.remove(at:j)
                beat.choices[source] = nil
                beat.detailCeilings[id] = nil
                beat.columns = false
                return editViews(&beat,memory:memory,optional:optional)
            }
            if !weak && !repeated(view) { novel = true }
            views.append(view)
        }
        if optional && beat.studyExtra {
            if !novel { return nil }
            // Adjacent detections can describe the same portrait at slightly
            // different heights. Require a fresh angle or a real scale step.
            if beat.panels.count == 2, let last = memory.recent.last,
               last.lead == beat.lead, last.panels == beat.panels, last.inspection,
               let prior = memory.views.last?.last, let next = views.last,
               prior.source == next.source,
               let before = prior.spread, let after = next.spread, before.matches(after),
               min(prior.scale,next.scale) > 0.69*max(prior.scale,next.scale),
               Self.similar(prior.crop,next.crop,threshold:0.44) { return nil }
        }
        return views
    }

    func vary(_ beats:inout [Beat],memory:inout EditMemory) {
        var output = [Beat]()
        for var beat in beats {
            let folder = shots[beat.lead].url.deletingLastPathComponent()
            if folder != memory.folder { memory = EditMemory(folder:folder) }
            let recent = memory.recent
            if beat.studyExtra && beat.inspection && !beat.choices.isEmpty && !output.isEmpty,
               recent.contains(where: { beat.sameView(as:$0) }) { continue }

            // Change the balance only after a repeated page. Leave special cuts,
            // solo photographs and matched compositions in their intended order.
            if beat.layout == .standard, beat.cut == nil, beat.matched.isEmpty,
               (2...3).contains(beat.panels.count), recent.count >= 2,
               recent.suffix(2).allSatisfy({ $0.layout == .standard && $0.cut == nil &&
                   $0.panels.count == beat.panels.count && $0.columns == beat.columns &&
                   $0.leadShare == beat.leadShare && $0.inspection == beat.inspection }) {
                let columns = beat.panels.count == 3 && !beat.columns
                let share:CGFloat = columns ? 0.4 : beat.leadShare > 0.53 ? 0.44 : 0.61
                let cells = SequenceLab.slots(count:beat.panels.count,size:viewport,share:share,
                                              fraction:1,nested:false,columns:columns)
                let valid = beat.panels.enumerated().dropFirst().allSatisfy { j,id in
                    let source = Self.source(id), shot = shots[source]
                    guard beat.inspection else { return true }
                    guard let pick = beat.choices[source],shot.lenses.indices.contains(pick) else { return false }
                    let crop = shot.detailCrop(shot.lenses[pick],in:cells[j].size,zoom:beat.detailCeilings[id] ?? zoom)
                    let fit = min(cells[j].width,cells[j].height*shot.aspect)
                    let overview = min(cells[0].width,cells[0].height*shot.aspect)
                    return cells[j].width/crop.width >= MontageFrame.minimumDetailGain*(id < 0 ? overview : fit)
                }
                if valid { beat.columns = columns; beat.leadShare = share }
            }
            balanceInsert(&beat)
            guard let views = editViews(&beat,memory:memory,optional:output.last?.lead == beat.lead) else { continue }
            memory.views.append(views)
            if memory.views.count > 4 { memory.views.removeFirst() }
            memory.recent.append(beat)
            if memory.recent.count > 4 { memory.recent.removeFirst() }
            output.append(beat)
        }
        beats = output
    }

    func reel(anchors:Range<Int>, width:Int, limit:Int, detail:ContextSettings.Detail) -> [Int:[Beat]] {
        var result = [Int:[Beat]]()
        var featured: Beat?
        var reasons = [Int:(size:Int,reason:String)]()
        for i in shots.indices where anchors.contains(shots[i].gridNumber-1) {
            if Task.isCancelled { return [:] }
            let choice = contextChoice(i,width:width)
            reasons[i] = choice
            let span = choice.size
            var beats = passage(i,size:span,limit:limit,detail:detail)
            if limit == 0 && span >= 5 {
                for j in beats.indices where beats[j].panels.count == 2 {
                    let peer = Self.source(beats[j].panels[1])
                    switch beats[j].cut {
                    case .arrival:
                        let safe = shots[i].faces.allSatisfy { $0.minX > 0.28 }
                            && shots[peer].faces.allSatisfy { $0.maxX < 0.72 }
                        beats[j].layout = safe ? .diagonal : .soft
                    case .preview:
                        let areas = shots[i].targets + shots[i].faces
                        if !areas.isEmpty && shots[i].aspect > 1 &&
                           areas.allSatisfy({ $0.minX > 0.42 }) { beats[j].layout = .inset }
                        else { beats[j].layout = .soft }
                    default: break
                    }
                }
                if beats.allSatisfy({ $0.cut == nil }), let candidate = feature(i,width:span,detail:detail) {
                    let replace = featured.map { old in
                        let priority = featurePriority(i), prior = featurePriority(old.lead)
                        if priority != prior { return priority > prior }
                        if candidate.panels.count != old.panels.count { return candidate.panels.count > old.panels.count }
                        return detail.explores && movement(at:i) > movement(at:old.lead)
                    } ?? true
                    if replace { featured = candidate }
                }
            }
            for j in beats.indices { beats[j].reach = span }
            result[i] = beats
        }
        // Adjacent three-photo comparisons share two sources. Keep one
        // local peak per phrase and avoid a second dense recap beside it.
        if limit == 0, detail.explores {
            var winner: Int?
            for id in result.keys.sorted() {
                guard result[id]?.contains(where: { $0.columns && $0.cut != nil }) == true else { continue }
                if let old = winner, featurePriority(old) > featurePriority(id) ||
                    (featurePriority(old) == featurePriority(id) && movement(at:old) >= movement(at:id)) { continue }
                winner = id
            }
            if let winner {
                // Keep a supported multi-photo overview in preference to
                // repeating a subset of its sources in adjacent triptychs.
                let keepComparison = featured == nil
                for id in result.keys.sorted() {
                    var kept = false
                    result[id]?.removeAll { beat in
                        guard beat.columns, case .series = beat.cut else { return false }
                        if !keepComparison || id != winner || kept { return true }
                        kept = true
                        return false
                    }
                }
            }
        }
        // Let a subject-led layout compete for the same slot as a
        // contact sheet. Appending both would repeat the same sources.
        if let old = featured, limit == 0, detail.explores, allowsCloseUps,
           old.layout != .sheet, let span = result[old.lead]?.first?.reach,
           let study = filmPage(old.lead,reach:span) ?? comparison(old.lead,reach:span,detail:detail),
           study.panels.count >= 3, intent(old.lead).preference(study.layout) >= intent(old.lead).preference(old.layout) {
            featured = study
        }
        // Only one dense accent per fixed phrase. Keep previews, arrivals
        // and a quiet return to the photograph after an inspection.
        if var beat = featured, var steps = result[beat.lead] {
            beat.reach = steps.first?.reach ?? width
            if detail == .quick {
                let bridge = steps[0].panels.filter { $0 == beat.lead-1 || $0 == shots.count-1 }
                if bridge.allSatisfy({ beat.panels.contains($0) }) { steps = [beat] }
            } else if detail == .balanced && steps.count > 1 {
                steps[steps.count-1] = beat
            } else {
                steps.insert(beat,at:max(1,steps.count-1))
                if detail.explores {
                    var pause = Beat(lead:beat.lead,panels:[beat.lead],seconds:0,chapter:beat.chapter,overview:true)
                    pause.reach = beat.reach
                    steps[steps.count-1] = pause
                }
            }
            result[beat.lead] = steps
        }
        if limit == 0 && detail.explores {
            let highlight = spotlight(result.keys.sorted(),excluding:[])
            var afterAccent = false
            for id in result.keys.sorted() {
                guard var steps = result[id] else { continue }
                paceInspections(&steps,detail:detail,afterAccent:afterAccent)
                promoteDetail(&steps,avoiding:highlight?.lead == id ? highlight?.matched[~id] : nil)
                if var pair = highlight, pair.lead == id, let target = pair.matched[~id] {
                    pair.reach = steps.first?.reach ?? pair.reach
                    // Promote an existing inspection in place. Otherwise introduce
                    // the feature before the comparison and its quiet exit.
                    let existing = steps.firstIndex { beat in
                        guard beat.panels == [id,~id], beat.cut == nil else { return false }
                        let pick = beat.choices[id] ?? 0
                        let lenses = shots[id].lenses
                        let other = beat.matched[~id] ?? (lenses.indices.contains(pick) ? lenses[pick] : nil)
                        return other.map { Self.similar($0,target,threshold:0.65) } ?? false
                    }
                    if let existing { steps[existing] = pair }
                    else { steps.insert(pair,at:min(1,steps.count)) }
                } else if let pair = closePair(id,steps:steps,detail:detail),
                          let target = pair.matched[~id], !steps.contains(where:{ beat in
                              beat.matched[~id].map { Self.similar($0,target,threshold:0.65) } ?? false
                          }) {
                    // Preserve the final bridge or quiet return.
                    steps.insert(pair,at:max(1,steps.count-1))
                }
                afterAccent = steps.contains { $0.panels.count >= 4 || $0.cut != nil }
                result[id] = steps
            }
        }
        if limit == 0 && detail.explores && allowsCloseUps {
            arrangeAccents(&result,detail:detail)
        }
        var memory = EditMemory()
        var usedLens = false
        var usedRail = false, usedSeam = false
        for id in result.keys.sorted() {
            guard var steps = result[id] else { continue }
            if limit == 0, fullPage(id) {
                result[id] = [Beat(lead:id,panels:[id],seconds:0,chapter:shots[id].motif,overview:true,
                                   pageCrops:[id:CGRect(x:0,y:0,width:1,height:1)],settled:true)]
                continue
            }
            if limit == 0, let area = shots[id].interaction, !shots[id].standalone,
               detail != .quick, emphasis != .wide || prefersDetail,
               let k = steps.firstIndex(where:{ if case .arrival = $0.cut { return true }; return false }) {
                steps[k].matched[id] = area
            }
            direct(&steps,automatic:limit == 0 && detail != .quick,allowLens:!usedLens)
            if steps.contains(where:{ $0.layout == .lens }) { usedLens = true }
            if limit == 0 { vary(&steps,memory:&memory) }
            if limit == 0, let screen = screenPixels {
                if let context = theme(at:id,reach:steps.first?.reach ?? width) {
                    develop(&steps,theme:context,detail:detail)
                }
                for k in steps.indices {
                    let old = steps[k]
                    let page = composePage(old,screen:screen,allowRail:!usedRail && detail.explores,
                                           allowSeam:!usedSeam && detail != .quick)
                    // A later authored comparison already owns this run.
                    if page.isCollection && !old.isCollection && steps.dropFirst(k+1).contains(where:{
                        $0.isCollection && $0.sourceSet == page.sourceSet
                    }) { continue }
                    if page.panels.count > old.panels.count || page.layout == .folio { usedRail = true }
                    if page.layout == .diagonal { usedSeam = true }
                    steps[k] = page
                }
            }
            if limit == 0 && detail.explores { finishSeries(&steps,story:false) }
            result[id] = steps
        }
        if limit == 0, detail.explores, mix != .profile, allowsCloseUps {
            let ids = result.keys.sorted()
            var phrase = ids.flatMap { result[$0] ?? [] }
            adjustCloseUps(&phrase,story:false)
            editExposure(&phrase,story:false,detail:detail)
            directScenes(&phrase,story:false,detail:detail)
            nativeAccents(&phrase,story:false,detail:detail)
            directRhymes(&phrase,story:false,detail:detail)
            result = Dictionary(grouping:phrase,by: \.lead)
        }
        for id in result.keys.sorted() {
            guard let choice = reasons[id], var pages = result[id] else { continue }
            for j in pages.indices {
                pages[j].reach = choice.size
                pages[j].windowReason = choice.reason
            }
            if limit == 0 { finishPages(&pages,map:events,story:false,detail:detail) }
            result[id] = pages
        }
        if limit == 0 {
            joinWindows(&result)
            if editorial, detail.explores, mix != .profile, let screen = screenPixels {
                let ids = result.keys.sorted()
                var sequence = ids.flatMap { result[$0] ?? [] }
                finishArc(&sequence,screen:screen,detail:detail)
                var cursor = 0
                for id in ids {
                    let end = cursor + (result[id]?.count ?? 0)
                    result[id] = Array(sequence[cursor..<end])
                    cursor = end
                }
            }
        }
        return result
    }
}

extension SequenceLabPlan {
    struct DetailHistory {
        struct Stop:Hashable { let grid:Int, step:Int }
        struct Decision {
            var ceilings = [Int:CGFloat]()
            var replacements = [Int:CGRect]()
        }
        var samples = [URL:[(CGRect,Double)]]()
        private var frozen = [Stop:Decision]()
        mutating func resetEdit() { frozen.removeAll() }

        mutating func prepare(_ beat:inout Beat,step:Int,shots:[Shot],zoom:CGFloat,study:Bool) {
            if beat.spread?.mask == 38 && beat.panels.count == 2 { return }
            guard beat.inspection || !beat.detailCeilings.isEmpty || beat.panels.contains(where:{ $0 < 0 }) else { return }
            let stop = Stop(grid:shots[beat.lead].gridNumber,step:step)
            if frozen[stop] == nil {
                var decision = Decision()
                for (j,id) in beat.panels.enumerated() where j > 0 || beat.detailCeilings[id] != nil {
                    let source = SequenceLabPlan.source(id), shot = shots[source]
                    guard let scores = samples[shot.url] else { continue }
                    let pick = beat.choices[source] ?? 0
                    let target = beat.matched[id] ?? (shot.lenses.indices.contains(pick) ? shot.lenses[pick] : nil)
                    guard let target, let loss = scores.first(where:{ $0.0 == target })?.1, loss > 0.4 else { continue }
                    // Keep mandatory inspection targets. Only an optional extra
                    // insert may switch to an equally meaningful sharper region.
                    if id < 0, !beat.inspection, beat.cut == nil, beat.overview,
                       shot.interaction == nil, let better = scores.first(where:{ box,value in
                           value+0.35 < loss && !box.isEmpty && max(box.width,box.height) < 0.35 &&
                           !SequenceLabPlan.similar(box,target)
                       }) {
                        decision.replacements[j] = better.0
                    } else {
                        let cap = beat.detailCeilings[id] ?? Beat.lensZoom(zoom,study:study,cell:j)
                        decision.ceilings[j] = 1+max(0,cap-1)*(1-0.6*(loss-0.4))
                    }
                }
                frozen[stop] = decision
            }
            guard let decision = frozen[stop] else { return }
            // Store slot numbers, since window indices are rebased across phrases.
            for (j,id) in beat.panels.enumerated() {
                if decision.ceilings[j] != nil || decision.replacements[j] != nil {
                    beat.pageCrops[id] = nil
                    if beat.nativeCell == j { beat.nativeCell = nil }
                }
                if let cap = decision.ceilings[j] { beat.detailCeilings[id] = cap }
                if let rect = decision.replacements[j] { beat.matched[id] = rect }
            }
        }
    }
}
