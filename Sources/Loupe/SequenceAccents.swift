import Foundation
import LoupeCore

// Runs on the same immutable five-anchor phrase as the rest of the reel.
// All sizes used for sampling limits are backing pixels.
extension SequenceLabPlan {
    struct FocusStudy {
        let target:CGRect
        let crop:CGRect
        let ceiling:CGFloat
        let score:Double
    }

    func studyView(_ id:Int, key:String, cell:CGSize) -> FocusStudy? {
        let shot = shots[id]
        guard let screen = screenPixels, let native = shot.nativeSize, !shot.standalone,
              let target = shot.subjects[key], !target.isEmpty,
              min(native.width,native.height,cell.width,cell.height) > 0, zoom > 1 else { return nil }
        let fit = min(cell.width/native.width,cell.height/native.height)
        let full = min(screen.width/native.width,screen.height/native.height)
        let sampling = min(1,8192/max(native.width,native.height))
        // The profile budget applies to the whole screen. A smaller cell
        // may therefore spend more than the same multiplier of cell fit.
        let ceiling = min(sampling,zoom*full)/fit
        guard ceiling >= 1.32 else { return nil }
        let crop = shot.detailCrop(target,in:cell,zoom:ceiling)
        let fill = min(1,1/crop.width)*min(1,1/crop.height)
        let area = target.width*target.height/(crop.width*crop.height)
        let gain = cell.width/(crop.width*native.width*fit)
        let loss = shot.legibilityLoss(target)
        guard fill >= 0.90, area >= 0.085, gain >= 1.32, loss < 0.40,
              crop.insetBy(dx:-0.001,dy:-0.001).contains(target) else { return nil }
        var priority = shot.attention[key] ?? 1
        if let group = shot.interaction {
            // An optional cutaway must still describe the interaction.
            let shared = group.intersection(target)
            guard !shared.isEmpty, shared.width*shared.height >= target.width*target.height*0.50,
                  crop.contains(CGPoint(x:group.midX,y:group.midY)) else { return nil }
            priority *= group == target ? 1.6 : 1.15
        }
        let score = priority*(1-loss)*sqrt(min(0.48,area))*min(1,gain/2.5)
        return FocusStudy(target:target,crop:crop,ceiling:ceiling,score:score)
    }

    // One subject across the vertical cells. A second subject may answer
    // below, using other photos from the same uninterrupted scene.
    func comparison(_ i:Int, reach:Int, detail:ContextSettings.Detail, previous:String? = nil, history:ClosedRange<Int>? = nil) -> Beat? {
        guard let screen = screenPixels, viewport.width > viewport.height*1.32,
              reach >= 3, allowsCloseUps, !shots[i].standalone else { return nil }
        let lead = shots[i]
        func connected(_ a:Int,_ b:Int) -> Bool {
            let x = shots[a], y = shots[b]
            guard x.gridNumber+1 == y.gridNumber,
                  x.url.deletingLastPathComponent() == y.url.deletingLastPathComponent() else { return false }
            // A single fluctuating label should not split a visual run.
            if let left = x.action, let right = y.action, left != right { return false }
            return true
        }
        var lo = i, hi = i
        let first = history?.lowerBound ?? max(0,i-reach/2)
        let last = history?.upperBound ?? min(shots.count-1,i+reach/2)
        while lo > first, connected(lo-1,lo) { lo -= 1 }
        while hi < last, connected(hi,hi+1) { hi += 1 }
        guard hi > lo else { return nil }
        let arc = theme(at:i,reach:reach,history:history)
        let keys = lead.subjects.keys.sorted()
        let nearest = (lo...hi).filter { $0 != i && !shots[$0].standalone }.sorted {
            (abs($0-i),$0) < (abs($1-i),$1)
        }
        var winner:Beat?
        var best = 0.0
        for key in keys {
            guard let box = lead.subjects[key], box.width*lead.aspect <= box.height*1.50 else { continue }
            let peers = nearest.filter { shots[$0].subjects[key] != nil }
            guard !peers.isEmpty else { continue }
            for count in stride(from:min(detail == .study ? 4 : 3,peers.count+1),through:2,by:-1) {
                let top = [i]+peers.prefix(count-1).sorted()
                let remaining = nearest.filter { !top.contains($0) }
                let mixed = remaining.count >= 2 && reach >= 5 && WindowSchedule.block(gridNumber:lead.gridNumber) % 3 != 1
                for layout in (mixed ? [Layout.bands,.strip] : [.strip]) {
                    let ids = top + (layout == .bands ? remaining.prefix(2).sorted() : [])
                    guard let cells = layout.slots(ids,size:screen) else { continue }
                    var page = Beat(lead:i,panels:ids,seconds:3,chapter:lead.motif,
                                    cut:.series(key),layout:layout,reach:reach)
                    var score = 0.0
                    var first:FocusStudy?
                    var distinct = false
                    for j in top.indices {
                        let id = ids[j]
                        guard let v = studyView(id,key:key,cell:cells[j].size) else { break }
                        if let first {
                            if !Self.similar(first.target,v.target,threshold:0.72) { distinct = true }
                            else if let a = lead.quality, let b = shots[id].quality,
                                    !a.resembles(first.crop,other:b,in:v.crop) { distinct = true }
                        } else { first = v }
                        page.matched[id] = v.target
                        page.detailCeilings[id] = v.ceiling
                        score += v.score
                    }
                    guard page.matched.count == count, distinct else { continue }
                    if layout == .bands {
                        let a = ids[count], b = ids[count+1], cell = cells[count].size
                        var support = 0.0
                        for other in shots[a].subjects.keys.sorted() where other != key {
                            guard let x = studyView(a,key:other,cell:cell), let y = studyView(b,key:other,cell:cell),
                                  x.score+y.score > support else { continue }
                            support = x.score+y.score
                            page.matched[a] = x.target
                            page.matched[b] = y.target
                            page.detailCeilings[a] = x.ceiling
                            page.detailCeilings[b] = y.ceiling
                        }
                        guard support > 0 else { continue }
                        score += support
                    }
                    score /= sqrt(Double(ids.count))
                    if key == arc?.subject { score *= 1.3 }
                    if key == arc?.companion { score *= 1.15 }
                    if key == previous { score *= 0.48 }
                    if score > best { best = score; winner = page }
                }
            }
        }
        return winner
    }

    func arrangeAccents(_ reel:inout [Int:[Beat]],detail:ContextSettings.Detail) {
        guard let screen = screenPixels, screen.width > 0, screen.height > 0 else { return }
        let ids = reel.keys.sorted()
        let existing = ids.contains { reel[$0]?.contains { $0.panels.count >= 4 || $0.layout == .strip } == true }
        var compared = false
        var pairs = 0
        var previous:String?
        for i in ids {
            guard var steps = reel[i], let first = steps.first, !shots[i].standalone else { pairs = 0; continue }
            let plain = steps.allSatisfy { $0.panels.count == 2 && $0.layout == .standard && $0.cut == nil }
            pairs = plain ? pairs+steps.count : 0
            guard first.cut == nil, !steps.contains(where:{ $0.cut != nil }) else { continue }
            let lead = shots[i]
            let stalled = pairs >= 3 || (plain && steps.count == 1 && pairs >= 2)
            if !compared && (stalled || !plain || ids.count == 1),
               let series = (!existing && first.reach >= 7 ? filmPage(i,reach:first.reach) : nil)
                    ?? comparison(i,reach:first.reach,detail:detail,previous:previous),
               (!existing || series.layout == .strip) {
                steps.insert(series,at:max(1,steps.count-1))
                if case .series(let key) = series.cut { previous = key }
                compared = true
                pairs = 0
            } else if stalled && !steps[0].inspection && !steps[0].panels.contains(~i) {
                // End a run of nearly identical bridges on the authored frame.
                steps[0] = Beat(lead:i,panels:[i],seconds:0,chapter:first.chapter,overview:true,reach:first.reach)
                pairs = 0
            }
            if emphasis != .wide || prefersDetail {
                let needsDetail = !steps.contains { $0.panels.contains(~i) || $0.matched[i] != nil }
                if needsDetail && (stalled || prefersDetail || detail == .study || steps.count == 1) {
                    let share:CGFloat = lead.aspect < 1 ? 0.38 : min(0.55,max(0.46,lead.aspect*screen.height/screen.width*0.68))
                    let cell = CGSize(width:screen.width*(1-share),height:screen.height)
                    var best:FocusStudy?
                    var chosenKey:String?
                    for key in lead.subjects.keys.sorted() {
                        guard let view = studyView(i,key:key,cell:cell),
                              cell.width/view.crop.width > min(screen.width*share,screen.height*lead.aspect)*1.85,
                              view.target.width*view.target.height >= view.crop.width*view.crop.height*0.15 else { continue }
                        let score = view.score * (previous == key ? 0.55 : 1)
                        if score > (best?.score ?? 0) {
                            chosenKey = key
                            best = FocusStudy(target:view.target,crop:view.crop,ceiling:view.ceiling,score:score)
                        }
                    }
                    if let best, let key = chosenKey {
                        previous = key
                        let accent = Beat(lead:i,panels:[i,~i],seconds:3,chapter:first.chapter,
                                          leadShare:share,overview:true,matched:[~i:best.target],
                                          reach:first.reach,detailCeilings:[~i:best.ceiling])
                        steps.insert(accent,at:max(1,steps.count-1))
                    }
                }
            }
            if plain && steps.count > 1 && steps[0].panels.count == 2 { pairs += 1 }
            reel[i] = steps
        }
    }
}

extension SequenceLabPlan {
    static let portraitKey = "Portrait group"

    static func readable(_ rect:CGRect,on quality:CropQuality?, local:Bool = false) -> Bool {
        guard let quality, !rect.isEmpty else { return false }
        let sample = quality.sample(rect)
        let reference = quality.sample(CGRect(x:0,y:0,width:1,height:1))
        // A highly textured background can dominate the frame-wide edge
        // response. Use the neighborhood as a second reference for inserts.
        var edge = reference.edge
        if local {
            let region = rect.insetBy(dx:-max(0.08,rect.width/2),dy:-max(0.08,rect.height/2))
            edge = min(edge,quality.sample(region).edge)
        }
        return sample.light >= max(35,reference.light*0.62)
            && sample.contrast >= max(8,reference.contrast*0.65)
            && sample.edge >= max(38,edge*0.72)
    }

    static func portraitGroup(face:CGRect,parts:[CGRect],poses:[[Int:CGPoint]]) -> CGRect? {
        guard !face.isEmpty else { return nil }
        let nearby = parts.filter {
            !$0.isEmpty && abs($0.midX-face.midX) < max(face.width,$0.width)*1.25
                && $0.midY > face.midY && $0.minY < face.maxY + face.height*2
        }
        guard let part = nearby.min(by:{ abs($0.midY-face.midY) < abs($1.midY-face.midY) }) else { return nil }
        return Shot.portrait(face,poses:poses).union(part).intersection(CGRect(x:0,y:0,width:1,height:1))
    }
}

extension SequenceLabPlan.Shot {
    // Only trim empty lateral margins on the context side of a detail pair.
    // Without subject evidence keep the authored frame intact.
    func contextOverview(in cell:CGSize,aspect:CGFloat) -> CGRect? {
        guard aspect > 1, cell.height > 0, let group = interaction else { return nil }
        let span = cell.width/(cell.height*aspect)
        guard span > 0, span < 0.85 else { return nil }
        let unit = CGRect(x:0,y:0,width:1,height:1)
        let bounds = (faces + portraitBounds + protectedDetails).reduce(group) { $0.union($1) }
            .insetBy(dx:-0.04,dy:0).intersection(unit)
        let width = max(0.79,span,bounds.width)
        guard width < 0.98 else { return nil }
        let left = max(0,min(1-width,bounds.midX-width/2))
        return CGRect(x:left,y:(1-width/span)/2,width:width,height:width/span)
    }
}

extension SequenceLabPlan {
    // One optional feature per phrase. The establishing view remains beside
    // the insert, so a cutaway can leave the principal action briefly.
    func spotlight(_ ids:[Int], excluding steps:[Beat], chapter:String? = nil, avoidAll:Bool = false) -> Beat? {
        guard allowsCloseUps, emphasis != .wide || prefersDetail,
              let screen = screenPixels, screen.width > screen.height else { return nil }
        var best:Beat?
        var bestScore = 0.0
        for id in ids {
            let shot = shots[id]
            guard !shot.standalone, let native = shot.nativeSize,
                  native.width > 0, native.height > 0, shot.quality != nil else { continue }
            let share:CGFloat = shot.aspect < 1 ? 0.39 : 0.54
            let cell = CGSize(width:screen.width*(1-share),height:screen.height)
            let fit = min(cell.width/native.width,cell.height/native.height)
            let cap = min(1,8192/max(native.width,native.height),
                          zoom*min(screen.width/native.width,screen.height/native.height))/fit
            let faceKey = SubjectKind.face.rawValue
            var keys = ([faceKey]+shot.featureKeys.filter { $0 != faceKey }).filter { shot.subjects[$0] != nil }
            if avoidAll {
                let known = Set(keys)
                keys += shot.subjects.keys.filter { !known.contains($0) }.sorted().prefix(12)
            }
            for (index,key) in keys.enumerated() {
                guard let target = shot.subjects[key], !target.isEmpty,
                      Self.readable(target,on:shot.quality,local:true), shot.legibilityLoss(target) < 0.25 else { continue }
                let crop = shot.detailCrop(target,in:cell,zoom:cap)
                let coverage = target.width*target.height/(crop.width*crop.height)
                let gain = cell.width/(crop.width*native.width*fit)
                guard gain >= 1.65, gain <= cap+0.001, coverage >= (avoidAll ? 0.10 : 0.14),
                      max(crop.width,crop.height) <= 1.02, crop.contains(target),
                      !steps.contains(where:{ beat in
                          guard avoidAll || beat.panels.count == 2, beat.panels.contains(~id) else { return false }
                          let pick = beat.choices[id] ?? 0
                          let other = beat.matched[~id] ?? (shot.lenses.indices.contains(pick) ? shot.lenses[pick] : nil)
                          return other.map { Self.similar($0,target,threshold:avoidAll ? 0.55 : 0.65) } ?? false
                      }) else { continue }
                let loss = shot.cropLoss(target,crop:crop,pixels:cell)
                guard loss < 0.32 else { continue }
                let turn = WindowSchedule.block(gridNumber:shot.gridNumber) % keys.count
                let priority = key == faceKey ? 1.3 : min(1.45,1+0.09*(shot.attention[key] ?? 1))
                let bias = mix == .profile ? 1 : affinity(key,shot:shot)
                let score = bias*priority*(1-loss)*sqrt(min(0.5,coverage)) * (turn == index ? 1.65 : 1)
                guard score > bestScore else { continue }
                bestScore = score
                best = Beat(lead:id,panels:[id,~id],seconds:3,chapter:chapter ?? shot.motif,leadShare:share,
                            inspection:chapter != nil,overview:true,matched:[~id:target],detailCeilings:[~id:cap])
            }
        }
        return best
    }
}

extension SequenceLabPlan {
    // Reuse a compact inspection cell for a detail that would get lost in
    // a full-height column. Rank the improvement over the existing crop.
    func promoteDetail(_ steps:inout [Beat], avoiding featured:CGRect?) {
        guard allowsCloseUps, let screen = screenPixels, emphasis != .wide || prefersDetail else { return }
        var best:(step:Int, id:Int, target:CGRect, cap:CGFloat, share:CGFloat,score:Double)?
        for k in steps.indices {
            let beat = steps[k]
            let i = beat.lead, id = ~i, shot = shots[i]
            guard beat.inspection, beat.layout == .standard, beat.cut == nil,
                  beat.panels.count == 3, let j = beat.panels.firstIndex(of:id),
                  let native = shot.nativeSize, native.width > 0, native.height > 0,
                  !shot.featureKeys.isEmpty, !shot.standalone, beat.matched[id] == nil,
                  let pick = beat.choices[i], shot.lenses.indices.contains(pick) else { continue }
            // Match a landscape overview to the two stacked cells, while
            // keeping both detail panels large enough to read.
            let share: CGFloat = beat.columns ? beat.leadShare : max(beat.leadShare,min(0.68,shot.aspect*screen.height/screen.width))
            let cells = SequenceLab.slots(count:3,size:screen,share:share,fraction:1,nested:false,columns:beat.columns)
            let cell = cells[j].size
            let fit = min(cell.width/native.width,cell.height/native.height)
            let cap = min(1,8192/max(native.width,native.height),
                          zoom*min(screen.width/native.width,screen.height/native.height))/fit
            let old = shot.lenses[pick]
            let prior = shot.detailCrop(old,in:cell,zoom:beat.detailCeilings[id] ?? zoom)
            for key in shot.featureKeys {
                guard let target = shot.subjects[key], target != featured,
                      Self.similar(old,target,threshold:0.65) ||
                        (beat.studyExtra && old.contains(target) && old != shot.interaction),
                      Self.readable(target,on:shot.quality,local:true), shot.legibilityLoss(target) < 0.25 else { continue }
                let crop = shot.detailCrop(target,in:cell,zoom:cap)
                let ratio = prior.width/crop.width
                let area = target.width*target.height/(crop.width*crop.height)
                let span = max(target.width/crop.width,target.height/crop.height)
                let loss = shot.cropLoss(target,crop:crop,pixels:cell)
                guard ratio >= 1.3, loss < 0.3, crop.contains(target), max(crop.width,crop.height) <= 1.01,
                      area >= 0.065, span >= 0.36,
                      cell.width/crop.width >= min(cells[0].width,cells[0].height*shot.aspect)*MontageFrame.minimumDetailGain else { continue }
                let score = min(2,ratio)*sqrt(min(0.35,area))*(1-loss)
                if score > (best?.score ?? 0) { best = (k,id,target,cap,share,score) }
            }
        }
        guard let best else { return }
        steps[best.step].leadShare = best.share
        steps[best.step].matched[best.id] = best.target
        steps[best.step].detailCeilings[best.id] = best.cap
    }
}
