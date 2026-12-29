import Foundation
import LoupeCore
import LoupeRender

extension SequenceLabPlan {
    struct Act: Sendable {
        let number: Int
        let range: ClosedRange<Int>
        let chapter: ClosedRange<Int>
        let peak: Int?
    }

    // Join a short introduction, cutaway or return to a related chapter.
    // Never bridge a file gap, folder boundary or unrelated pair of long scenes.
    func groupChapters(_ chapters:[(String,[Int])], events:inout [Int:Event]) {
        var start = 0, number = 0
        while start < chapters.count {
            guard !Task.isCancelled, let first = chapters[start].1.first else { return }
            number += 1
            var end = start
            while end+1 < chapters.count, end-start < 3,
                  let i = chapters[end].1.last, let j = chapters[end+1].1.first {
                let a = shots[i], b = shots[j]
                guard j == i+1, b.gridNumber == a.gridNumber+1,
                      a.url.deletingLastPathComponent() == b.url.deletingLastPathComponent() else { break }
                let through = events[a.gridNumber]?.phase != nil && events[b.gridNumber]?.phase != nil
                let related = a.subjects.keys.contains { b.subjects[$0] != nil }
                let short = min(chapters[end].1.count,chapters[end+1].1.count) <= 4
                let returns = chapters[start].0 == chapters[end+1].0
                guard through || (related && (short || returns)) else { break }
                end += 1
            }
            let ids = chapters[start...end].flatMap { $0.1 }
            guard let last = ids.last else { return }
            let grid = ids.map { shots[$0].gridNumber }
            func rank(_ n:Int) -> Double {
                guard let e = events[n] else { return -1 }
                return e.climax ? 4 : (e.phase == .peak ? 2 : 0) + min(1,e.score)
            }
            let peak = grid.filter { events[$0]?.accent == true || events[$0]?.climax == true }
                .max { rank($0) < rank($1) }
            for n in grid {
                guard let scene = events[n]?.scene, let lo = chapters[scene].1.first,
                      let hi = chapters[scene].1.last else { continue }
                events[n]?.act = Act(number:number,range:shots[first].gridNumber...shots[last].gridNumber,
                                     chapter:shots[lo].gridNumber...shots[hi].gridNumber,peak:peak)
            }
            start = end+1
        }
    }

    func featurePriority(_ id:Int) -> Int {
        let n = shots[id].gridNumber
        guard let e = events[n] else { return 0 }
        if e.climax { return 4 }
        if e.act?.peak == n { return 3 }
        if e.phase == .peak { return 2 }
        if e.phase == .release || e.closing { return -1 }
        return 0
    }

    // Resolve the same fallback as drawBeat before counting stops. A weak
    // inset can turn an A / detail / A edit into three identical overviews.
    func projectedStop(_ page:Beat,screen:CGSize) -> Beat {
        let id = page.lead
        guard page.nativeCell == nil, page.panels == [id,~id], [.standard,.soft,.rail].contains(page.layout),
              page.cut == nil, !page.replay, page.destination == nil,
              let main = page.pageCrops[id], let inset = page.pageCrops[~id],
              let wide = page.soloFallback ?? shots[id].wideCrop(in:screen,zoom:zoom) else { return page }
        let slots = page.spread?.slots(screen) ?? SequenceLab.slots(count:2,size:screen,share:page.leadShare,fraction:1,nested:false)
        guard slots.count == 2 else { return page }
        let tile = MontageTile(rect:slots[0],source:main)
        let shot = shots[id], pick = page.choices[id] ?? 0
        let target = page.matched[~id] ?? (shot.lenses.indices.contains(pick) ? shot.lenses[pick] : nil)
        let weak = SequenceLab.redundantInsert(main:tile,rect:slots[1],crop:inset,target:target)
        // Avoid a detached sliver touching the edge of the source. Keep a
        // meaningful close-up when the underlying target itself is complete.
        var fragment = false
        if let target, page.inspection, !target.isEmpty,
           page.choices[id] != nil || page.matched[~id] != nil {
            let unit = CGRect(x:0,y:0,width:1,height:1)
            let clipped = target.intersection(unit)
            let edge = !unit.contains(target.insetBy(dx:-0.003,dy:-0.003))
            let small = clipped.isEmpty || clipped.width*clipped.height < inset.width*inset.height*0.16
            fragment = (edge && small) || shot.legibilityLoss(target) > 0.65
        }
        guard weak || fragment else { return page }
        var result = page
        result.panels = [id]
        result.layout = .standard
        result.spread = nil
        result.choices = [:]
        result.settled = true
        result.pageCrops = [id:wide]
        result.inspection = false
        result.overview = true
        result.matched = [:]
        result.nativeCell = nil
        result.detailCeilings = [:]
        result.detailSource = nil
        result.leadShare = 1
        // A requested inspection can still work as a single large detail
        // when the inset was too narrow to magnify it.
        if !fragment, page.inspection, page.choices[id] != nil, let target, !target.isEmpty,
           let native = shot.nativeSize {
            let crop = shot.detailCrop(target,in:screen,zoom:zoom)
            let fitWidth = min(screen.width,screen.height*shot.aspect)
            if crop.contains(target), crop.width*native.width >= screen.width,
               crop.height*native.height >= screen.height,
               screen.width/crop.width >= fitWidth*MontageFrame.minimumDetailGain,
               wide.width/crop.width > 1.2 {
                result.overview = false
                result.inspection = true
                result.pageCrops = [id:crop]
                result.choices = [id:pick]
                result.matched = [id:target]
            }
        }
        return result
    }

    func finishPages(_ pages:inout [Beat],map:[Int:Event],story:Bool,detail:ContextSettings.Detail) {
        // A comparison which repeats the next collection and leaves a
        // nearly empty column is a false start. Let the collection open.
        if !story, pages.count >= 2, pages[1].isCollection {
            let pair = pages[0]
            if pair.panels.count == 2, pair.layout == .standard, pair.cut == nil,
               !pair.inspection, pair.nativeCell == nil,
               pair.panels.allSatisfy({ $0 >= 0 && shots[$0].aspect > 1 && pages[1].panels.contains($0) }),
               pair.pageCrops.values.contains(where:{ max($0.width,$0.height) > 1.75 }) {
                // The optional approach was calculated for the rejected slot.
                // Keep the accent and its own settled exit together.
                pages.removeFirst()
            }
        }
        let drafts = editorial && detail.explores && mix != .profile ? pages : []
        var previous:CardSpread?
        var lastInset = -5
        let hasInset = !story && pages.contains { $0.layout == .lens }
        for j in pages.indices {
            if Task.isCancelled { return }
            let n = shots[pages[j].lead].gridNumber
            pages[j].intent = intent(pages[j].lead,beat:pages[j])
            if let e = map[n], detail != .quick, let peak = e.act?.peak {
                let first = j == 0 || pages[j-1].lead != pages[j].lead
                let last = j+1 == pages.count || pages[j+1].lead != pages[j].lead
                if peak == n && first && !story {
                    pages[j].emphasisHold = e.climax ? 1.35 : 1.18
                } else if last && n > peak && (e.phase == .release || n == peak+1) {
                    pages[j].emphasisHold = 1.12
                    if pages[j].panels.count == 1 && !pages[j].inspection && pages[j].cut == nil &&
                        pages[j].nativeCell == nil && pages[j].matched.isEmpty {
                        pages[j].overview = true
                        pages[j].destination = nil
                    }
                } else if n+1 == peak && last && pages[j].panels.count == 1 && !pages[j].inspection {
                    pages[j].emphasisHold = 1.08
                }
            }
            guard let screen = screenPixels else { continue }
            if !story, detail.explores, previous?.layout != .framing,
               j == 0 || (j == 1 && pages.count > 2 && pages[0].panels.count > 1 && !pages[0].layout.overlay),
               let framed = framedSequence(pages[j],screen:screen,matteOnly:pages.count > 1) {
                pages[j] = framed
                previous = framed.spread
                continue
            }
            if pages[j].layout == .lens { lastInset = j }
            if !hasInset, detail.explores, allowsCloseUps, closeRate != .fewer,
               j-lastInset >= 4, (story || j == 0 || (j == 1 && pages[j].panels.count == 2)), previous?.layout != .framing,
               let portrait = portraitInset(pages[j],screen:screen,story:story) {
                pages[j] = portrait
                lastInset = j
                previous = nil
                continue
            }
            if !story, j == 0, detail.explores { approachWidth(&pages[j],screen:screen) }
            var selected = spread(for:pages[j],screen:screen,story:story,previous:previous)
            let preserveArc = pages[j].layout == .arc && pages[j].panels.allSatisfy {
                shots[Self.source($0)].aspect <= screen.width*0.58/screen.height
            }
            if pages[j].layout == .arc, !preserveArc, !story, detail.explores,
               let extended = supportingRail(pages[j],screen:screen) {
                pages[j].panels = extended.ids
                selected = extended.spread
            }
            if !preserveArc, selected == nil || selected?.layout == .oblique,
               let fit = sharedHeight(pages[j],screen:screen) { selected = fit }
            if selected == nil, !story, detail.explores, previous?.layout != .rail, pages[j].layout != .arc,
               let extended = supportingRail(pages[j],screen:screen) {
                pages[j].panels = extended.ids
                selected = extended.spread
            }
            if selected == nil, detail.explores, allowsCloseUps,
               let page = detailBesidePair(pages[j],screen:screen) {
                pages[j] = page
            }
            if selected == nil, !story, previous?.layout == .rail, j > 0,
               pages[j].panels.count == 2, pages[j].cut == nil, !pages[j].inspection,
               pages[j].destination == nil, pages[j].nativeCell == nil,
               pages[j].panels.allSatisfy({ $0 >= 0 && pages[j-1].panels.contains($0) }),
               pages[j].pageCrops.values.contains(where:{ max($0.width,$0.height) > 1.55 }) {
                // Both views were just established. Resolve to the lead rather
                // than show the same support again in a half-empty column.
                let id = pages[j].lead
                pages[j].panels = [id]
                pages[j].layout = .standard
                pages[j].overview = true
                pages[j].intent = .resolve
                pages[j].matched = [:]
                pages[j].pageCrops = [:]
                pages[j].pageCrops[id] = shots[id].wideCrop(in:screen,zoom:zoom)
            }
            if let selected {
                let spread = shaped(selected,beat:pages[j])
                pages[j].spread = spread
                pages[j].layout = spread.layout
                if spread.layout == .framing, let subject = framingSubject(pages[j]) { pages[j].theme = subject }
                pages[j].pageCrops = spread.crops
            }
            if pages[j].layout == .standard, pages[j].overview, !pages[j].inspection,
               pages[j].cut == nil, pages[j].panels.count <= 2, !story || pages[j].panels.count == 1 {
                let cells = SequenceLab.slots(count:pages[j].panels.count,size:screen,share:pages[j].leadShare,
                                              fraction:1,nested:false)
                for (k,key) in pages[j].panels.enumerated() where key >= 0 && pages[j].pageCrops[key] == nil {
                    if let crop = shots[key].standaloneCrop(in:cells[k].size,zoom:zoom) {
                        pages[j].pageCrops[key] = crop
                    }
                }
            }
            occupy(&pages[j],screen:screen,story:story)
            if detail.explores {
                refineFilm(&pages[j],screen:screen)
            }
            if detail.explores || coverage != nil && pages[j].panels.count == 2 {
                rebalance(&pages[j],screen:screen,story:story,previous:previous)
            }
            if editorial, detail.explores, mix != .profile {
                let prior = j > 0 ? pages[j-1] : nil
                if let prior { carryLead(&pages[j],from:prior) }
                if previous?.layout != .framing, allowsCloseUps, closeRate != .fewer,
                   let strip = medallions(pages[j],screen:screen,previous:prior) {
                    pages[j].layout = .framing
                    pages[j].spread = strip
                    pages[j].pageCrops = strip.crops
                    pages[j].emphasisHold = max(pages[j].emphasisHold,1.12)
                }
                if j >= 2, pages[j-2].panels.count >= 3, pages[j-1].panels.count >= 3,
                   pages[j].panels.count == 1, pages[j].destination == nil {
                    pages[j].emphasisHold = max(pages[j].emphasisHold,1.18)
                }
            }
            previous = pages[j].spread
        }
        if let goal = coverage, let screen = screenPixels {
            for j in pages.indices {
                let page = pages[j], id = page.lead
                guard page.panels == [id], page.layout == .standard, !page.inspection,
                      !page.replay, page.nativeCell == nil, page.destination == nil,
                      let crop = page.pageCrops[id] else { continue }
                pages[j].pageCrops[id] = shots[id].fillOverview(crop,screen:screen,goal:goal,zoom:zoom)
            }
        }
        if !drafts.isEmpty, let screen = screenPixels {
            selectSpreads(&pages,drafts:drafts,screen:screen,story:story,detail:detail)
        }
        if pages.count > 1 {
            var kept = [Beat]()
            for (index,planned) in pages.enumerated() {
                // Story inspection choices are mandatory across detail levels.
                var page = story ? planned : (screenPixels.map { projectedStop(planned,screen:$0) } ?? planned)
                if !story, coverage != nil, let screen = screenPixels {
                    let around = pages[max(0,index-2)..<min(pages.count,index+3)]
                    releaseSparsePair(&page,nearby:around,screen:screen)
                }
                if let prior = kept.last, page.nearRepeat(of:prior) || page.echoes(prior) {
                    // Study extends the base edit. An optional insert must
                    // never displace a requested inspection in Story.
                    if story && (prior.inspection || page.inspection) && prior.choices != page.choices {
                        if prior.studyExtra && !page.studyExtra { kept[kept.count-1] = page }
                        else if !page.studyExtra { kept.append(page) }
                    } else if page.settled || page.sceneRole == .release { kept[kept.count-1] = page }
                } else { kept.append(page) }
            }
            pages = kept
        }
        if editorial, detail.explores, mix != .profile, allowsCloseUps, closeRate != .fewer,
           let screen = screenPixels {
            var last = -4
            for i in pages.indices where i-last >= 4 {
                guard !pages[max(0,i-1)...min(pages.count-1,i+1)].contains(where:{ $0.layout.overlay }),
                      let inset = outsideInset(pages[i],screen:screen) else { continue }
                pages[i] = inset
                last = i
            }
        }
    }
}

extension SequenceLabPlan.Event {
    var notes:[String] {
        guard let act else { return [] }
        return ["Act \(act.number) · #\(act.range.lowerBound)–\(act.range.upperBound)" +
                (act.peak.map { " · Peak #\($0)" } ?? " · No confirmed peak"),
                "Chapter \(scene+1) · #\(act.chapter.lowerBound)–\(act.chapter.upperBound) · " + role +
                (phase.map { " · " + $0.rawValue } ?? "")]
    }
}

extension SequenceLabPlan.Beat {
    var editNotes:[String] {
        var notes = [String]()
        if let spotlight { notes.append("Wow · Featured shot · \(spotlight)/100") }
        if let episode {
            notes.append("Episode · \(episode.topic) · \(episode.role.rawValue) · \(episode.step)/\(episode.count)" +
                         String(format:" · %.1f s",episode.seconds) + " · " + episode.rhythm.rawValue)
            if let gap = episode.returnGap {
                notes.append("Theme returns after " + String(gap) + (gap == 1 ? " intervening episode" : " intervening episodes"))
            }
        }
        if let phrase { notes.append(phrase.label) }
        if let cameraCue { notes.append("Plan · " + cameraCue.rawValue) }
        if let intent { notes.append(intent.rawValue) }
        if let editorialNote { notes.append(editorialNote) }
        if let framingScore { notes.append(framingScore.summary) }
        if let skippedDetail { notes.append("Skipped · " + skippedDetail) }
        if let windowReason { notes.append(windowReason) }
        if widthApproach && destination != nil { notes.append("Overview → fit width") }
        if let spread { notes.append(spread.reason) }
        else if isCollection { notes.append("Compare related views") }
        else if overview { notes.append("Restore the wider framing") }
        else if inspection { notes.append("Inspect a selected detail") }
        if let role = sceneRole { notes.append("Local sequence · " + role.rawValue.capitalized) }
        if emphasisHold > 1 { notes.append(String(format:"Event timing ×%.2f",emphasisHold)) }
        return notes
    }
}
