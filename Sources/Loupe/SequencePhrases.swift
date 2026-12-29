import Foundation
import LoupeRender

extension SequenceLabPlan {
    // A phrase owns edges between accepted stops. It cannot insert a visit,
    // borrow another source, change a crop or bypass Solo.
    struct Phrase:Equatable, Sendable {
        enum Kind:String, CaseIterable, Sendable {
            case roll = "Rolling strip", promotion = "Promotion", build = "Build and resolve"
            case anchor = "Anchor and variations", match = "Match cut", reveal = "Source reveal"
            case cascade = "Cascade", accordion = "Accordion", callback = "Callback"
        }
        let kind:Kind
        let before:[Int]
        let after:[Int]
        let focus:Int
        let stage:Int
        let length:Int
        let held:Int
        let gap:Int
        var rollSteps = 1
        var film = false
        var verticalFilm = false
        var continuity:String?
        var matchFrom:CGRect?
        var matchTo:CGRect?
        var label:String {
            var text = kind.rawValue + " · \(stage)/\(length)"
            if let continuity { text += " · " + continuity }
            if held > 0 { text += " · \(held) held" }
            if gap > 0 { text += " · return after \(gap) steps" }
            return text
        }
    }

    // One shared recovery period across styles. A chapter cut within a
    // folder does not undo motion the viewer has just seen.
    struct MotionMemory {
        private(set) var load = 0
        mutating func advance() { load = max(0,load-1) }
        func penalty(_ kind:Phrase.Kind,film:Bool) -> Int {
            load * Self.intensity(kind,film:film)
        }
        mutating func record(_ kind:Phrase.Kind,film:Bool,length:Int) {
            let intensity = Self.intensity(kind,film:film)
            guard intensity > 0 else { return }
            load = min(10,load/2 + intensity/2 + length)
        }
        private static func intensity(_ kind:Phrase.Kind,film:Bool) -> Int {
            switch kind {
            case .roll: return film ? 4 : 14
            case .cascade: return 12
            case .build,.promotion,.reveal: return 7
            case .accordion,.callback: return 4
            case .anchor,.match: return 0
            }
        }
    }

    func phrases(_ pages:[Beat],story:Bool,rememberMotion:Bool = true) -> [Beat] {
        guard let options = direction, options.enabled, !options.compare, options.creativity > 0,
              options.depth > 15, mix != .profile, allowsCloseUps, let screen = screenPixels,
              min(screen.width,screen.height) > 0, pages.count > 1 else { return pages }
        let policy = options.policy
        typealias Kind = Phrase.Kind
        let clean = pages.map { page in
            var copy = page
            copy.quietStep = false
            copy.episode = nil
            copy.spotlight = nil
            copy.cameraCue = nil
            copy.cameraTopic = nil
            copy.phrase = nil
            return copy
        }
        let grouped = groupReveals(clean,story:story,screen:screen)
        let pages = sequenceScales(grouped,story:story,screen:screen)
        var result = cameraCues(pages,story:story,screen:screen)
        var history = [[Visit]]()
        var last = [Kind:Int]()
        let span = options.depth >= 85 ? 12 : 6
        var rest = 0
        var motion = MotionMemory()
        var previous = visits(pages[0],screen:screen,story:story)
        func valid(_ page:Beat) -> Bool {
            !page.replay && page.nativeCell == nil && page.cameraTarget == nil &&
            page.destination == nil && !page.layout.masked && !page.panels.isEmpty
        }
        func crossesBlock(_ a:Beat,_ b:Beat) -> Bool {
            !story && WindowSchedule.block(gridNumber:shots[a.lead].gridNumber) !=
                WindowSchedule.block(gridNumber:shots[b.lead].gridNumber)
        }
        for k in 1..<pages.count {
            if Task.isCancelled { return pages }
            let a = pages[k-1], b = pages[k]
            let next = visits(b,screen:screen,story:story)
            defer { previous = next }
            let folderChanged = shots[a.lead].url.deletingLastPathComponent() != shots[b.lead].url.deletingLastPathComponent()
            if folderChanged { motion = MotionMemory() }
            if result[k-1].phrase.map({ $0.stage == $0.length }) ?? true { motion.advance() }
            if a.chapter != b.chapter || folderChanged || crossesBlock(a,b) {
                history.removeAll(); last.removeAll(); rest = 0
                continue
            }
            history.append(previous)
            if history.count > span { history.removeFirst() }
            let crowded = previous.count + next.count > 8
            guard result[k].cameraCue != .approach, result[k].cameraCue != .withdraw, k >= rest, valid(a), valid(b), (!crowded || b.canRollFilm(from:a)),
                  previous.count == a.panels.count, next.count == b.panels.count else { continue }
            let held = next.filter { v in previous.contains { v.repeats($0) } }.count
            let shared = a.sourceSet.intersection(b.sourceSet)
            let n = previous.count, m = next.count
            var candidates = [(Kind,Int,Int,Int)]()
            func offer(_ kind:Kind,_ score:Int,_ focus:Int = 0,_ gap:Int = 0) {
                if crowded && kind != .roll { return }
                let weight = min(200,max(0,policy.styles[kind.rawValue] ?? 100))
                guard weight > 0 else { return }
                let distance = k-(last[kind] ?? -100)
                // A whole row entering again is much louder than one new
                // cell. Keep real sliding windows and film runs independent.
                let sweep = kind == .cascade || (kind == .roll && !b.layout.isFilm &&
                    !(n == m && a.panels.dropFirst().elementsEqual(b.panels.dropLast())))
                let fatigue = sweep ? 14 : 9
                let reveal = kind == .promotion || kind == .reveal || kind == .match
                let accent = options.profile == .wow && reveal ? min(30,options.creativity/3) : 0
                let value = score + accent + (weight-100) - fatigue*max(0,10-distance)
                    - motion.penalty(kind,film:b.layout.isFilm)
                if value >= 105-options.creativity/2 { candidates.append((kind,value,focus,gap)) }
            }
            let rows = next.filter { abs($0.slot.minY-next[0].slot.minY) < 1 && abs($0.slot.height-next[0].slot.height) < 1 }
            if b.layout.isFilm || (m >= 2 && rows.count == m && b.sourceSet.count > 1) {
                offer(.roll,b.layout.isFilm ? 154 : m >= 3 ? 111 : 87)
            }
            // The same file can supply several unrelated details. Promote a
            // secondary cell only when its subject survives the enlargement.
            if let j = previous.indices.dropFirst().first(where:{ index in
                let old = previous[index], lead = next[0]
                guard old.source == lead.source,
                      lead.slot.width*lead.slot.height > 1.16*old.slot.width*old.slot.height else { return false }
                let unit = CGRect(x:0,y:0,width:1,height:1)
                let x = old.crop.intersection(unit), y = lead.crop.intersection(unit)
                let common = x.intersection(y)
                guard !common.isEmpty, common.width*common.height >= 0.65*min(x.width*x.height,y.width*y.height) else { return false }
                if previous[0].source != lead.source { return true }
                return Self.similar(x,y,threshold:0.35) && !Self.similar(previous[0].crop,y,threshold:0.7)
            }) {
                offer(.promotion,previous[0].source == b.lead ? 95 : 113,j)
            }
            if m > n && m >= 2 && !shared.isEmpty { offer(.build,83) }
            if n > m, m == 1, let main = previous.first(where:{ $0.source == b.lead }),
               Self.similar(main.crop,next[0].crop,threshold:0.45) {
                offer(.build,80)
            }
            if n >= 2 && m >= 2 && previous[0].slot == next[0].slot && previous[0].repeats(next[0]) && held < m { offer(.anchor,110) }
            var alignment:Alignment?
            if a.lead != b.lead, sameScene(a,b,story:story),
               let match = matchCut(previous[0],next[0],screen:screen) {
                alignment = match
                offer(.match,match.score)
            }
            if m == 1 && n > 1 && a.sourceSet == [b.lead] && !b.inspection &&
                Self.similar(next[0].crop,CGRect(x:0,y:0,width:1,height:1),threshold:0.75) {
                offer(.reveal,137)
            }
            if m >= 3 && held < m { offer(.cascade,95) }
            if n == m && m >= 2 && m <= 4 && a.panels == b.panels && rows.count == m &&
                previous.allSatisfy({ abs($0.slot.height-screen.height) < 1 }) { offer(.accordion,128) }
            if options.depth >= 60 {
                for j in next.indices where !a.sourceSet.contains(next[j].source) {
                    let view = next[j]
                    if let i = history.lastIndex(where:{ $0.contains { $0.source == view.source } }),
                       history.count-1-i >= 2, let old = history[i].first(where:{ $0.source == view.source }),
                       !view.repeats(old), view.topic == old.topic || m > 1 {
                        offer(.callback,108,j,history.count-1-i)
                        break
                    }
                }
            }
            guard let winner = candidates.max(by:{ $0.1 < $1.1 }) else { continue }
            let (kind,_,focus,gap) = winner
            // Reserve a bounded run before advancing the cooldown. A strip can
            // keep rolling only while the suffix survives in the next window.
            var end = k
            let limit = options.depth >= 85 ? 3 : 2
            while end+1 < pages.count && end-k+1 < limit {
                let current = pages[end], future = pages[end+1]
                guard valid(future), !crossesBlock(current,future), current.panels.count + future.panels.count <= 8 || future.canRollFilm(from:current),
                      future.chapter == b.chapter, shots[future.lead].url.deletingLastPathComponent() ==
                        shots[b.lead].url.deletingLastPathComponent() else { break }
                if kind == .build && m > n && future.panels == [b.lead] {
                    end += 1
                    break
                }
                guard kind == .roll, future.layout == b.layout, future.panels.count == m,
                      future.sourceSet != current.sourceSet, future.theme == current.theme else { break }
                let from = visits(current,screen:screen,story:story)
                let to = visits(future,screen:screen,story:story)
                func strip(_ cells:[Visit]) -> [Visit] {
                    guard let last = cells.last else { return [] }
                    if b.layout == .filmColumn {
                        return cells.filter { $0.slot.minX == last.slot.minX }.sorted { $0.slot.minY > $1.slot.minY }
                    }
                    return cells.filter { $0.slot.minY == last.slot.minY && $0.slot.height == last.slot.height }
                        .sorted { $0.slot.minX < $1.slot.minX }
                }
                let row = strip(from), target = strip(to)
                guard row.count > 1, row.count == target.count,
                      zip(row.dropFirst(),target).allSatisfy({ x,y in
                          x.source == y.source && x.slot.size == y.slot.size &&
                          Self.similar(x.crop,y.crop,threshold:0.90)
                      }) else { break }
                end += 1
            }
            let length = end-k+1
            result[k].phrase = Phrase(kind:kind,before:a.panels,after:b.panels,focus:focus,
                                      stage:1,length:length,held:held,gap:gap)
            result[k].phrase?.film = b.layout.isFilm
            result[k].phrase?.verticalFilm = b.layout == .filmColumn
            if kind == .match, let alignment {
                result[k].phrase?.continuity = alignment.reason
                result[k].phrase?.matchFrom = alignment.from
                result[k].phrase?.matchTo = alignment.to
            }
            for i in (k+1)..<(end+1) {
                let from = visits(pages[i-1],screen:screen,story:story)
                let to = visits(pages[i],screen:screen,story:story)
                let carry = to.filter { v in from.contains { v.repeats($0) } }.count
                result[i].phrase = Phrase(kind:kind,before:pages[i-1].panels,after:pages[i].panels,focus:0,
                                          stage:i-k+1,length:length,held:carry,gap:0,
                                          film:pages[i].layout.isFilm,verticalFilm:pages[i].layout == .filmColumn)
            }
            if kind == .roll {
                var old = previous
                for i in k...end {
                    let new = i == k ? next : visits(pages[i],screen:screen,story:story)
                    if !new.isEmpty, let edge = result[i].phrase {
                        result[i].phrase?.rollSteps = edge.rollGeometry(old.map(\.tile),new.map(\.tile)).3
                    }
                    old = new
                }
            }
            if rememberMotion { motion.record(kind,film:b.layout.isFilm,length:length) }
            last[kind] = end
            rest = end + (options.creativity >= 75 ? 2 : 3)
        }
        let edit = episodes(result,story:story,screen:screen)
        guard useShotSearch else { return edit }
        return markHolds(edit,screen:screen,story:story)
    }
}

extension SequenceLabPlan {
    struct PhotoCoverage {
        var crops = [CGRect]()
        var peakShares = [Double]()
        var equivalentViews:Double { peakShares.reduce(0,+) }
        var holds = 0
        var returns = 0
        var steps = 0
        var screenSeconds = 0.0
        var last = -1
    }

    // Credit content independently of screen time. A second alias on
    // the same page can add a new detail, but cannot create another visit.
    // Compare nominal settled compositions, independent of transition speed.
    func attentionLedger(_ pages:[Beat],story:Bool,hold:ContextSettings.Hold = .normal) -> [Int:PhotoCoverage] {
        var ledger = [Int:PhotoCoverage]()
        let screen = screenPixels ?? viewport
        for (step,page) in pages.enumerated() {
            if Task.isCancelled { return [:] }
            let views = visits(page,screen:screen,story:story)
            let shares = page.screenFractions(views.map(\.slot))
            var seconds = page.replay ? page.seconds : readingTime(page,story:story,hold:hold)
            // Charge a stationary intermediate row to the cells actually in
            // it. No new visits, crop identities or returns for the pause.
            if step > 0, let edge = page.phrase, edge.kind == .roll, edge.rollSteps > 1 {
                let prior = visits(pages[step-1],screen:screen,story:story)
                let old = prior.map(\.tile), new = views.map(\.tile)
                let sources = (prior+views).map(\.source)
                let span = min(0.70*seconds,edge.rollDuration(steps:edge.rollSteps,transition:0))
                let ticks = Double(3*edge.rollSteps-2)
                let pause = 2*span*(edge.film ? 0.78 : 1)/ticks
                for index in 0..<(edge.rollSteps-1) {
                    let t = Double(3*index+2)/ticks
                    let layers = edge.layers(old,new,at:edge.film ? 0.22+0.78*t : t)
                    let weights = page.screenFractions(layers.map { $0.tile.rect })
                    guard !layers.isEmpty else { continue }
                    for (layer,weight) in zip(layers,weights) {
                        ledger[sources[layer.index],default:PhotoCoverage()].screenSeconds += pause*weight
                    }
                    seconds -= pause
                }
            }
            for (source,group) in Dictionary(grouping:views.indices,by:{ views[$0].source }) {
                var entry = ledger[source] ?? PhotoCoverage()
                entry.steps += 1
                let count = entry.crops.count
                var perCrop = [Int:Double]()
                for j in group {
                    let crop = views[j].crop
                    entry.screenSeconds += seconds*shares[j]
                    let index = entry.crops.firstIndex(where:{ Self.similar(crop,$0,threshold:0.75) }) ?? entry.crops.count
                    if index == entry.crops.count {
                        entry.crops.append(crop)
                        entry.peakShares.append(0)
                    }
                    perCrop[index,default:0] += shares[j]
                }
                for (i,share) in perCrop { entry.peakShares[i] = max(entry.peakShares[i],share) }
                if entry.last >= 0 {
                    if entry.last < step-1 { entry.returns += 1 }
                    else if count == entry.crops.count { entry.holds += 1 }
                }
                entry.last = step
                ledger[source] = entry
            }
        }
        return ledger
    }
}

extension SequenceLabPlan.Beat {
    func canRollFilm(from old:Self) -> Bool {
        // Two fixed leads plus two rows of three fit the eight-panel pass.
        (layout == .filmColumn || layout == .filmPair) && old.layout == layout &&
        panels.count == 5 && old.panels.count == 5 && panels.prefix(2) == old.panels.prefix(2)
    }
}

private extension SequenceLabPlan.Visit {
    var tile:MontageTile { MontageTile(rect:CGRect(x:slot.minX,y:-slot.maxY,width:slot.width,height:slot.height),source:crop) }
}

extension SequenceLabPlan {
    // COCO nose, neck, ears. Facing estimates head orientation, not eye tracking.
    struct Gesture:Sendable {
        let nose:CGPoint
        let facing:Int
        let lean:CGFloat?
        init?(_ pose:[Int:CGPoint]) {
            guard let point = pose[0] else { return nil }
            nose = point
            let ears = [15,16].compactMap { pose[$0] }
            let offset = ears.isEmpty ? 0 : point.x - ears.map(\.x).reduce(0,+)/CGFloat(ears.count)
            let neck = pose[1]
            let length = neck.map { hypot(point.x-$0.x,point.y-$0.y) } ?? 0
            lean = length > 0.015 ? neck.map { (point.x-$0.x)/length } : nil
            facing = abs(offset) > max(0.008,length*0.14) ? (offset > 0 ? 1 : -1) : 0
        }
    }

    struct Alignment {
        let score:Int
        let reason:String
        let from:CGRect
        let to:CGRect
    }

    func matchCut(_ a:Visit,_ b:Visit,screen:CGSize) -> Alignment? {
        guard a.source != b.source, !a.crop.isEmpty, !b.crop.isEmpty else { return nil }
        let firstShot = shots[a.source], lastShot = shots[b.source]
        func face(_ v:Visit) -> CGRect? {
            let visible = shots[v.source].faces.filter { !$0.isEmpty && v.crop.contains(CGPoint(x:$0.midX,y:$0.midY)) }
            return visible.count == 1 ? visible[0] : nil
        }
        let x:CGRect, y:CGRect
        let explicit = a.topic != nil || b.topic != nil
        if let key = a.topic, key == b.topic, let from = firstShot.subjects[key], let to = lastShot.subjects[key] {
            x = from; y = to
        } else if !explicit, let key = firstShot.actionSubject, key == lastShot.actionSubject,
                  let from = firstShot.interaction, let to = lastShot.interaction {
            x = from; y = to
        } else if !explicit, let from = face(a), let to = face(b) {
            x = from; y = to
        } else { return nil }
        guard !x.isEmpty, !y.isEmpty else { return nil }
        func projection(_ v:Visit,_ box:CGRect) -> CGRect {
            let sx = v.slot.width/v.crop.width, sy = v.slot.height/v.crop.height
            return CGRect(x:v.slot.minX+(box.minX-v.crop.minX)*sx,y:v.slot.minY+(box.minY-v.crop.minY)*sy,
                          width:box.width*sx,height:box.height*sy)
        }
        let p = projection(a,x), q = projection(b,y)
        guard a.slot.contains(CGPoint(x:p.midX,y:p.midY)), b.slot.contains(CGPoint(x:q.midX,y:q.midY)),
              min(p.width,q.width) > 0.45*max(p.width,q.width) else { return nil }
        let distance = hypot((p.midX-q.midX)/screen.width,(p.midY-q.midY)/screen.height)
        guard distance < 0.36 else { return nil }
        func gesture(_ v:Visit,_ box:CGRect) -> Gesture? {
            let visible = shots[v.source].gestures.filter { v.crop.contains($0.nose) && box.contains($0.nose) }
            return visible.count == 1 ? visible.first : nil
        }
        var score = 121-Int(distance*100)
        var reason = "Screen position"
        if let first = gesture(a,x), let last = gesture(b,y) {
            if first.facing != 0 && last.facing != 0 {
                guard first.facing == last.facing else { return nil }
                score += 24
                reason = "Head direction"
            }
            if let u = first.lean, let v = last.lean {
                guard abs(u-v) < 0.9 else { return nil }
                if abs(u-v) < 0.22 { score += 16; reason += " + pose" }
            }
        }
        // Unthemed cuts need a strong visual link to avoid replacing
        // ordinary cuts just because both photos have a face.
        if !explicit && reason == "Screen position" {
            guard distance < 0.12, min(p.width,q.width) > 0.7*max(p.width,q.width) else { return nil }
            score -= 25
        }
        return Alignment(score:score,reason:reason,from:x,to:y)
    }
}
