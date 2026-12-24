import Foundation
import LoupeCore

extension SequenceLabPlan {
    // Walk the immutable scripts in playback order, including multiple
    // short passages. Never plan or fetch a missing passage from input.
    static func upcoming(_ current:[Beat],at position:Int,direction:Int,count:Int,scripts:[Int:[Beat]]) -> [Beat] {
        guard current.indices.contains(position), abs(direction) == 1 else { return [] }
        var lead = current[position].lead, pages = current, index = position
        var result = [Beat]()
        while result.count < count {
            index += direction
            if !pages.indices.contains(index) {
                lead += direction
                guard let adjacent = scripts[lead], !adjacent.isEmpty else { break }
                pages = adjacent
                index = direction == 1 ? 0 : pages.count-1
            }
            result.append(pages[index])
        }
        return result
    }
}

extension SequenceLabPlan {
    enum SceneRole:String,Sendable { case establish, develop, compare, accent, release }

    // A crop can serve a new purpose when the page around it changes.
    // Keep the raw image comparison for duplicate detection within a page.
    struct Spread {
        let layout:Layout
        let panels:[Int]
        let index:Int
        let cut:Beat.Cut?
        let inspection:Bool
        let slot:CGRect

        init(_ beat:Beat,index:Int,slot:CGRect) {
            self.index = index
            layout = beat.layout
            panels = beat.panels
            cut = beat.cut
            inspection = beat.inspection
            self.slot = slot
        }

        func matches(_ other:Self) -> Bool {
            guard layout == other.layout, index == other.index, panels.count == other.panels.count,
                  panels.indices.allSatisfy({ $0 == index || panels[$0] == other.panels[$0] }),
                  cut == other.cut,
                  inspection == other.inspection else { return false }
            let overlap = slot.intersection(other.slot)
            return !overlap.isEmpty && overlap.width*overlap.height >=
                0.70*max(slot.width*slot.height,other.slot.width*other.slot.height)
        }
    }

    // The descriptor is computed from the frozen catalog map, never the
    // asynchronously arriving texture. Compare only like-sized views.
    struct ViewPrint {
        let id:Int
        let crop:CGRect
        let theme:String?
        let cells:[CropQuality.Sample]
        var spread:Spread?
        var participant:Participant?

        init(_ id:Int,shot:Shot,crop:CGRect,theme:String?) {
            self.id = id
            self.crop = crop
            self.theme = theme
            guard let map = shot.quality else { cells = []; return }
            let w = crop.width/3, h = crop.height/3
            cells = (0..<9).map { j in
                let x = crop.minX+CGFloat(j%3)*w
                let y = crop.minY+CGFloat(j/3)*h
                return map.sample(CGRect(x:x,y:y,width:w,height:h))
            }
        }

        func repeats(_ other:Self) -> Bool {
            if let spread, let prior = other.spread, !spread.matches(prior) { return false }
            if id == other.id { return SequenceLabPlan.similar(crop,other.crop,threshold:0.76) }
            guard abs(id-other.id) <= 3, !cells.isEmpty, cells.count == other.cells.count,
                  theme != nil, theme == other.theme,
                  min(crop.width,other.crop.width) >= max(crop.width,other.crop.width)*0.77,
                  min(crop.height,other.crop.height) >= max(crop.height,other.crop.height)*0.77 else { return false }
            var delta = 0.0
            for (a,b) in zip(cells,other.cells) {
                delta += abs(a.light-b.light)+0.6*abs(a.contrast-b.contrast)+0.25*abs(a.edge-b.edge)
            }
            return delta < 16*Double(cells.count)
        }
    }

    // Local mask indices cannot identify anyone in a different exposure.
    // For adjacent frames use only weak continuity evidence: a common
    // annotation within the silhouette and a similar position and scale.
    struct Participant {
        let local:Int
        let bounds:CGRect
        let keys:Set<String>

        func continues(_ earlier:Self,samePhoto:Bool) -> Bool {
            if samePhoto { return local == earlier.local }
            let a = bounds, b = earlier.bounds
            return !keys.isDisjoint(with:earlier.keys) &&
                abs(a.midX-b.midX) < 0.16 && abs(a.midY-b.midY) < 0.16 &&
                min(a.height,b.height) > max(a.height,b.height)*0.66 &&
                min(a.width,b.width) > max(a.width,b.width)*0.58
        }
    }

    private struct Page {
        var beat:Beat
        var score:Double
        var detail:ViewPrint?
    }

    private func pages(_ beat:Beat, screen:CGSize, story:Bool) -> [Page] {
        let lead = beat.lead
        let shot = shots[lead]
        let unit = CGRect(x:0,y:0,width:1,height:1)
        func rank(_ b:Beat) -> Page {
            let rects:[CGRect]
            if let custom = b.spread?.slots(screen) ?? b.layout.slots(b.panels,size:screen) { rects = custom }
            else if story, !b.inspection, b.cut == nil, (2...3).contains(b.panels.count) {
                rects = SequenceLab.storySlots(aspects:b.panels.map { shots[Self.source($0)].aspect },size:screen,share:b.leadShare)
            } else {
                rects = SequenceLab.slots(count:b.panels.count,size:screen,share:b.leadShare,
                                          fraction:1,nested:story && !b.inspection,columns:b.columns)
            }
            var cost = 0.0
            var detail:ViewPrint?
            for (j,key) in b.panels.enumerated() {
                let id = Self.source(key), source = shots[id], cell = rects[j].size
                let pick = b.choices[id] ?? 0
                let target = b.matched[key] ?? (j > 0 && b.inspection && source.lenses.indices.contains(pick) ? source.lenses[pick] : nil)
                let ratio = cell.width/cell.height/max(0.01,source.aspect)
                let fitted = CGRect(x:0,y:0,width:max(1,ratio),height:max(1,1/ratio))
                let crop = b.pageCrops[key] ?? target.map {
                    source.detailCrop($0,in:cell,zoom:b.detailCeilings[key] ?? zoom)
                } ?? fitted
                let fill = min(1,1/crop.width)*min(1,1/crop.height)
                cost += Double(1-fill)*(0.35+Double(cell.width*cell.height/(screen.width*screen.height)))
                if let target, crop.width < 0.8, crop.height < 0.9 {
                    cost += source.cropLoss(target,crop:crop,pixels:cell)*0.35
                    if detail == nil || crop.width < (detail?.crop.width ?? 0) {
                        detail = ViewPrint(id,shot:source,crop:crop,theme:themeKey(target,shot:source) ?? b.theme)
                        detail?.spread = Spread(b,index:j,slot:rects[j])
                        if let owner = source.instances?.owner(of:target) {
                            detail?.participant = source.participants[owner]
                        }
                    }
                }
            }
            if b.sceneRole == .accent && detail != nil { cost -= 0.25 }
            if b.sceneRole == .compare && b.layout == .folio { cost -= 0.1 }
            if b.sceneRole == .release || b.sceneRole == .establish {
                cost -= b.panels.count == 1 ? 0.3 : b.overview ? 0.1 : 0
            }
            let preference = intent(lead,beat:b).preference(b.layout)
            return Page(beat:b,score:preference-cost,detail:detail)
        }
        var result = [rank(beat)]
        guard beat.layout == .standard, beat.cut == nil, !beat.replay, !beat.settled,
              beat.destination == nil, beat.panels.first == lead, !shot.standalone,
              beat.panels.count <= 3, screen.width > screen.height, !beat.columns else { return result }
        if editorial, beat.panels.count == 2, !beat.inspection,
           beat.panels.allSatisfy({ $0 >= 0 && shots[$0].aspect > 1 }) {
            var alternative = beat
            rebalance(&alternative,screen:screen,story:story)
            if alternative.spread?.mask == 0 { result.append(rank(alternative)) }
        }
        if !beat.inspection, beat.choices.isEmpty, beat.panels == [lead,~lead], beat.sceneRole == .release, beat.chapterRole == nil {
            var release = beat
            release.panels = [lead]
            release.overview = true
            release.inspection = false
            release.matched = [:]
            release.pageCrops = [lead:shot.wideCrop(in:screen,zoom:zoom) ?? unit]
            release.settled = true
            result.append(rank(release))
        }
        guard beat.inspection, beat.panels.count >= 2, shot.aspect > 1 else { return result }
        if beat.panels.count == 3, let alt = quadrant(beat,screen:screen) { result.append(rank(alt)) }
        // Compare actual protected crops at two splits, keeping the same
        // subjects and the original order. Reject underfilled alternatives.
        for share:CGFloat in [0.49,0.67] where abs(beat.leadShare-share) > 0.06 {
            var variant = beat
            variant.leadShare = share
            let slots = SequenceLab.slots(count:beat.panels.count,size:screen,share:share,fraction:1,nested:false)
            guard let wide = shot.wideCrop(in:slots[0].size,zoom:zoom), wide.width*wide.height <= 1.35 else { continue }
            variant.pageCrops = [lead:wide]
            for (j,key) in beat.panels.enumerated().dropFirst() {
                let id = Self.source(key), source = shots[id], pick = beat.choices[id] ?? 0
                guard !source.standalone,
                      let target = beat.matched[key] ?? (source.lenses.indices.contains(pick) ? source.lenses[pick] : nil) else { break }
                let cell = slots[j].size
                let crop = source.detailCrop(target,in:cell,zoom:beat.detailCeilings[key] ?? zoom)
                guard crop.contains(target), max(crop.width,crop.height) <= 1.12,
                      source.cropLoss(target,crop:crop,pixels:cell) < 0.29 else { break }
                if key < 0 && cell.width/crop.width < slots[0].width/wide.width*1.65 { break }
                variant.pageCrops[key] = crop
            }
            if variant.pageCrops.count == beat.panels.count { result.append(rank(variant)) }
        }
        return result
    }
}

extension SequenceLabPlan {
    // Solve a short sequence jointly. The state is bounded to one page per
    // candidate at the preceding stop. No history is tied to playback order.
    func directScenes(_ beats:inout [Beat],story:Bool,detail:ContextSettings.Detail) {
        guard mix != .profile, detail.explores, allowsCloseUps, let screen = screenPixels,
              screen.width > 0, screen.height > 0 else { return }
        var start = 0
        var recent = [ViewPrint]()
        var previous:Page?
        while start < beats.count {
            if Task.isCancelled { return }
            let first = beats[start], firstShot = shots[first.lead]
            if start > 0 {
                let prior = beats[start-1]
                if story && prior.chapter != first.chapter ||
                    events[shots[prior.lead].gridNumber]?.scene != events[firstShot.gridNumber]?.scene {
                    recent.removeAll(keepingCapacity:true)
                    previous = nil
                }
            }
            let scene = events[firstShot.gridNumber]?.scene
            let span = story ? (detail == .study ? 8 : 6) : min(8,max(4,first.reach))
            var end = start+1
            while end < beats.count, end-start < span {
                let b = beats[end], shot = shots[b.lead]
                if story && b.chapter != first.chapter || events[shot.gridNumber]?.scene != scene ||
                    abs(shot.gridNumber-firstShot.gridNumber) > span ||
                    shot.url.deletingLastPathComponent() != firstShot.url.deletingLastPathComponent() { break }
                end += 1
            }
            let indices = start..<end
            var peak:Int?, strength = -Double.infinity
            for k in indices where k > start && k+1 < end {
                let b = beats[k], event = events[shots[b.lead].gridNumber]
                guard !b.settled, !b.replay, b.cut == nil, b.inspection || !b.matched.isEmpty else { continue }
                let weight = (event?.accent == true ? 3.0 : 0) + (b.theme == nil ? 0 : 0.5)
                let score = weight + (event?.score ?? 0) - abs(0.67-Double(k-start)/Double(end-start))
                if score > strength { peak = k; strength = score }
            }
            var options = [[Page]](), links = [[Int]](), scores = [Double]()
            for k in indices {
                var b = beats[k]
                if b.isCollection { b.sceneRole = .compare }
                else if k == peak { b.sceneRole = .accent }
                else if k == start { b.sceneRole = .establish }
                else if k+1 == end { b.sceneRole = .release }
                else { b.sceneRole = .develop }
                var candidates = pages(b,screen:screen,story:story)
                // A quiet return next to the very same solo is a dead step.
                if candidates.count > 1, candidates.last?.beat.settled == true,
                   [k-1,k+1].contains(where:{ beats.indices.contains($0) && beats[$0].panels == [b.lead] }) {
                    candidates.removeLast()
                }
                var row = [Double](), back = [Int]()
                for (index,page) in candidates.enumerated() {
                    var base = page.score - (index == 0 ? 0 : 0.055)
                    if let key = page.detail, recent.contains(where:{ key.repeats($0) }) { base -= 0.45 }
                    func transition(_ prior:Page) -> Double {
                        if page.beat.sameView(as:prior.beat) { return -4 }
                        if let a = prior.detail, let b = page.detail, a.repeats(b) { return -0.95 }
                        if prior.beat.panels == page.beat.panels && prior.beat.layout == page.beat.layout &&
                            abs(prior.beat.leadShare-page.beat.leadShare) < 0.08 { return -0.22 }
                        if prior.beat.layout == page.beat.layout && page.beat.layout == .folio { return -0.32 }
                        if let a = prior.detail, let b = page.detail, let first = a.participant,
                           let second = b.participant, let theme = a.theme, let next = b.theme, theme != next,
                           abs(a.id-b.id) <= 1, shots[a.id].action == shots[b.id].action,
                           second.continues(first,samePhoto:a.id == b.id),
                           page.beat.sceneRole == .develop || page.beat.sceneRole == .accent {
                            return 0.13
                        }
                        if prior.beat.theme != nil && prior.beat.theme == page.beat.theme &&
                            prior.beat.inspection != page.beat.inspection { return 0.10 }
                        return 0
                    }
                    var winner = 0, value = -Double.infinity
                    if let prior = options.last {
                        for (n,p) in prior.enumerated() {
                            var v = scores[n]+transition(p)
                            if editorial {
                                // Remember two cuts along this candidate's winning path.
                                let earlier = options.count > 1 ? options[options.count-2][links[options.count-1][n]] : nil
                                if let earlier {
                                    if earlier.beat.sameView(as:page.beat) && page.beat.sceneRole != .release { v -= 0.44 }
                                    if let a = earlier.detail, let b = page.detail, a.repeats(b) { v -= 0.3 }
                                    if earlier.beat.panels.count >= 3 && p.beat.panels.count >= 3 {
                                        v += page.beat.panels.count == 1 ? 0.32 : page.beat.panels.count >= 3 ? -0.22 : 0
                                    }
                                }
                                if let a = p.detail, let b = page.detail, a.id != b.id,
                                   let theme = a.theme, theme == b.theme,
                                   let old = a.spread?.slot, let new = b.spread?.slot {
                                    let distance = hypot((old.midX-new.midX)/screen.width,(old.midY-new.midY)/screen.height)
                                    let scale = (new.width/b.crop.width)/(old.width/a.crop.width)
                                    if distance < 0.12 && (0.78...1.28).contains(scale) { v += 0.17 }
                                }
                            }
                            if v > value { value = v; winner = n }
                        }
                    } else { value = previous.map(transition) ?? 0 }
                    row.append(base+value)
                    back.append(winner)
                }
                options.append(candidates)
                links.append(back)
                scores = row
            }
            var pick = scores.indices.max(by:{ scores[$0] < scores[$1] }) ?? 0
            var selected = [ViewPrint]()
            for k in indices.reversed() {
                let page = options[k-start][pick]
                beats[k] = page.beat
                if k == end-1 { previous = page }
                if let key = page.detail { selected.append(key) }
                pick = links[k-start][pick]
            }
            recent.append(contentsOf:selected.reversed())
            if recent.count > 6 { recent.removeFirst(recent.count-6) }
            start = end
        }
        var clean = [Beat]()
        for beat in beats {
            if let prior = clean.last, beat.sameView(as:prior) {
                // Only collapse redundant holds with the same grid anchor.
                // Preserve the last beat when it carries the outgoing hold.
                if beat.sceneRole == .release { clean[clean.count-1] = beat }
            } else { clean.append(beat) }
        }
        beats = clean
    }
}

extension SequenceLabPlan.Beat {
    func sameView(as other:Self) -> Bool {
        guard lead == other.lead, chapter == other.chapter, panels == other.panels,
              layout == other.layout, spread == other.spread, cut == nil, other.cut == nil, !replay, !other.replay,
              destination == nil, other.destination == nil, choices == other.choices,
              matched == other.matched, overview == other.overview, inspection == other.inspection,
              columns == other.columns, detailCeilings == other.detailCeilings,
              panels.count == 1 || abs(leadShare-other.leadShare) < 0.015 else { return false }
        return panels.allSatisfy { id in
            if let a = pageCrops[id], let b = other.pageCrops[id] {
                return SequenceLabPlan.similar(a,b,threshold:0.92)
            }
            return pageCrops[id] == other.pageCrops[id]
        }
    }
}
