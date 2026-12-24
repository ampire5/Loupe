import Foundation

extension SequenceLabPlan {
    // All coordinates here are top-left and normalized to the whole display.
    // Box area alone is misleading for an insert on top of a full-size lead.
    struct Attention {
        let source:Int
        let theme:String?
        let point:CGPoint
        let span:CGFloat
    }

    private struct Option {
        var beat:Beat
        var points:[Attention]
        var score:Double
    }

    private func displayBoxes(_ page:Beat,screen:CGSize,story:Bool) -> [CGRect] {
        let ids = page.panels
        var boxes = page.spread?.boxes ?? []
        if boxes.isEmpty {
            let slots:[CGRect]
            if let custom = page.layout.slots(ids,size:screen) { slots = custom }
            else if story && !page.inspection && page.cut == nil && (2...3).contains(ids.count) {
                slots = SequenceLab.storySlots(aspects:ids.map { shots[Self.source($0)].aspect },size:screen,share:page.leadShare)
            } else {
                slots = SequenceLab.slots(count:ids.count,size:screen,share:page.leadShare,
                                          fraction:1,nested:story && !page.inspection,columns:page.columns)
            }
            boxes = slots.map { CGRect(x:$0.minX/screen.width,y:1-$0.maxY/screen.height,
                                       width:$0.width/screen.width,height:$0.height/screen.height) }
            if let circle = page.lensBox, boxes.count == 2 { boxes[1] = circle }
        }
        return boxes
    }

    private func evaluate(_ page:Beat,screen:CGSize,story:Bool) -> Option {
        let ids = page.panels
        let boxes = displayBoxes(page,screen:screen,story:story)
        var score = page.intent?.preference(page.layout) ?? 0
        var points = [Attention]()
        for (key,box) in zip(ids,boxes) {
            let id = Self.source(key), shot = shots[id]
            guard !box.isEmpty else { continue }
            let ratio = box.width*screen.width/(box.height*screen.height*max(0.01,shot.aspect))
            let w = max(1,ratio), h = max(1,1/ratio)
            let crop = page.pageCrops[key] ?? CGRect(x:(1-w)/2,y:(1-h)/2,width:w,height:h)
            guard !crop.isEmpty else { continue }
            let area = box.width*box.height
            let fill = 1/(max(1,crop.width)*max(1,crop.height))
            score -= Double((1-fill)*(area+0.18))
            if let goal = coverage { score -= Double(max(0,goal.floor-fill)*area) }
            guard let target = page.matched[key] ?? shot.interaction ?? shot.focus ?? shot.faces.first,
                  !target.isEmpty, crop.intersects(target) else { continue }
            let visible = crop.intersection(target)
            score -= Double(1-visible.width*visible.height/(target.width*target.height))*0.4
            let point = CGPoint(x:box.minX+(visible.midX-crop.minX)*box.width/crop.width,
                                y:box.minY+(visible.midY-crop.minY)*box.height/crop.height)
            let span = max(visible.width*box.width/crop.width,visible.height*box.height/crop.height)
            let theme = themeKey(target,shot:shot) ?? page.theme
            points.append(Attention(source:id,theme:theme,point:point,span:span))
            if page.matched[key] != nil {
                let pixels = CGSize(width:box.width*screen.width,height:box.height*screen.height)
                score -= shot.cropLoss(target,crop:crop,pixels:pixels)*0.25
            }
        }
        return Option(beat:page,points:points,score:score)
    }

    private func connected(_ a:Beat,_ b:Beat) -> Bool {
        guard !a.replay, !b.replay else { return false }
        if a.lead == b.lead { return true }
        let x = shots[a.lead], y = shots[b.lead]
        return x.url.deletingLastPathComponent() == y.url.deletingLastPathComponent()
            && events[x.gridNumber]?.scene == events[y.gridNumber]?.scene
            && abs(x.gridNumber-y.gridNumber) <= max(1,max(a.reach,b.reach)/2)
    }

    // Only credit a visual match if the two shots have a common subject.
    // An inset becoming the lead can change scale much more than a match cut.
    private func continuity(_ prior:Option,_ next:Option) -> Double {
        let a = prior.beat, b = next.beat
        guard connected(a,b) else { return 0 }
        if a.nearRepeat(of:b) || a.echoes(b) { return -0.65 }
        var value = a.layout == b.layout && a.panels.count > 1 ? -0.055 : 0
        if a.isCollection && b.panels.count == 1 { value += 0.12 }
        if a.lead == b.lead && a.panels != b.panels,
           let main = a.pageCrops[a.lead], main == b.pageCrops[b.lead] { value += 0.13 }
        guard let target = next.points.first(where:{ $0.source == b.lead }) else { return value }
        var match = 0.0
        for p in prior.points where p.source == b.lead || (p.theme != nil && p.theme == target.theme) {
            let travel = hypot(p.point.x-target.point.x,p.point.y-target.point.y)
            let scale = min(p.span,target.span)/max(0.001,max(p.span,target.span))
            let bridge = p.source == b.lead && a.lead != b.lead
            if bridge || scale > 0.65 {
                match = max(match,(bridge ? 0.18 : 0.10)*Double(max(0,1-travel*2)))
            }
        }
        return value+match
    }

    // Compare the finished page with other legal arrangements of the same
    // material. Score a short path, keeping the original on ties.
    func selectSpreads(_ pages:inout [Beat],drafts:[Beat],screen:CGSize,story:Bool,detail:ContextSettings.Detail) {
        guard pages.count == drafts.count, min(screen.width,screen.height) > 0 else { return }
        var previous:Option?
        let span = detail == .study ? 8 : 6
        for start in stride(from:0,to:pages.count,by:span) {
            var rows = [[Option]](), links = [[Int]](), scores = [Double]()
            for i in start..<min(start+span,pages.count) {
                if Task.isCancelled { return }
                let base = pages[i]
                var input = drafts[i]
                input.intent = base.intent
                input.emphasisHold = base.emphasisHold
                var options = [evaluate(base,screen:screen,story:story)]
                func offer(_ b:Beat) {
                    guard !options.contains(where:{ $0.beat == b }), b.panels == base.panels,
                          b.panels.allSatisfy({ b.pageCrops[$0] != nil }) else { return }
                    var option = evaluate(b,screen:screen,story:story)
                    option.score -= 0.065
                    options.append(option)
                }
                if !base.replay, !base.settled, base.destination == nil, base.nativeCell == nil,
                   base.panels == input.panels, !base.inspection, !base.columns, base.cut == nil {
                    if base.isCollection && base.spread?.mask == 38 {
                        offer(input)
                    } else if base.layout == .lens {
                        offer(input)
                    } else if (2...3).contains(base.panels.count), base.panels.allSatisfy({ $0 >= 0 }),
                              [.standard,.soft,.diagonal].contains(input.layout) {
                        offer(input)
                        if allowsCloseUps, closeRate != .fewer,
                           let portrait = portraitInset(input,screen:screen,story:story) {
                            offer(portrait)
                        }
                        func offerSpread(_ candidate:CardSpread?) {
                            guard let candidate, candidate.boxes.count == base.panels.count else { return }
                            var b = input
                            let spread = shaped(candidate,beat:b)
                            b.spread = spread
                            b.layout = spread.layout
                            b.pageCrops = spread.crops
                            if spread.layout == .framing { b.theme = framingSubject(b) ?? base.theme }
                            offer(b)
                        }
                        if base.layout != .oblique { offerSpread(sharedHeight(input,screen:screen)) }
                        if base.layout != .framing && framingSubject(input) != nil {
                            offerSpread(spread(for:input,screen:screen,story:story,previous:nil,expanded:true,frameOnly:true))
                        }
                        if base.panels.count == 3 { offerSpread(landscapeTriptych(input,screen:screen)) }
                    }
                }
                var totals = [Double](), parents = [Int]()
                for option in options {
                    var best = previous.map { continuity($0,option) } ?? 0, parent = 0
                    if let prior = rows.last {
                        for j in prior.indices {
                            let score = scores[j] + continuity(prior[j],option)
                            if j == 0 || score > best { best = score; parent = j }
                        }
                    }
                    totals.append(best + option.score)
                    parents.append(parent)
                }
                rows.append(options)
                links.append(parents)
                scores = totals
            }
            var pick = scores.indices.max(by:{ scores[$0] < scores[$1] }) ?? 0
            previous = rows.last?[pick]
            for j in rows.indices.reversed() {
                let chosen = rows[j][pick]
                pages[start+j] = chosen.beat
                if rows[j].count > 1 { pages[start+j].editorialNote = "Compared \(rows[j].count) layouts" }
                pick = links[j][pick]
            }
        }
        if story { finishArc(&pages,screen:screen,detail:detail,story:true) }
    }
}

extension SequenceLabPlan {
    // Refine a chosen run without reordering sources, removing inspections
    // or altering the length of an anchor's navigation script.
    func finishArc(_ pages:inout [Beat],screen:CGSize,detail:ContextSettings.Detail,story:Bool = false) {
        guard !pages.isEmpty, min(screen.width,screen.height) > 0 else { return }
        var dense = 0, held = 0
        let unit = CGRect(x:0,y:0,width:1,height:1)
        for i in pages.indices {
            if Task.isCancelled { return }
            var b = pages[i]
            let id = b.lead, shot = shots[id]
            let prior = i > 0 && connected(pages[i-1],b) ? pages[i-1] : nil
            let next = i+1 < pages.count && connected(b,pages[i+1]) ? pages[i+1] : nil
            if prior == nil { dense = 0; held = 0 }
            defer { dense = b.panels.count >= 3 ? dense+1 : 0 }
            guard !b.replay, b.nativeCell == nil, b.destination == nil, b.cut == nil else { held = 0; continue }
            func note(_ text:String) {
                b.editorialNote = [b.editorialNote,text].compactMap { $0 }.joined(separator:" · ")
            }
            if let a = prior, a.destination == nil, a.nativeCell == nil, a.cut == nil {
                // A fixed hero can span a succession of different side panels.
                if a.lead == id, a.panels != b.panels, !b.inspection, !a.inspection,
                   held < (detail == .study ? 3 : 2), let old = a.pageCrops[id],
                   let keep = shot.pageSubject, old.contains(shot.columnGuard(keep)),
                   let boxes = a.spread?.boxes, let first = boxes.first {
                    if b.panels == [id], first == unit, b.overview, a.layout.overlay {
                        b.pageCrops[id] = old
                    } else if b.spread?.mask == 0, a.spread?.mask == 0 {
                        carryLead(&b,from:a)
                    }
                    if b.pageCrops[id] == old && (b.spread?.boxes.first ?? unit) == first {
                        held += 1
                        note("Hold lead across cut")
                    } else { held = 0 }
                } else { held = 0 }

                // A fixed split can keep the same framing as its side
                // images change. Never pin a different inspection subject.
                if a.lead == id, a.panels != b.panels, a.layout == .standard, b.layout == .standard,
                   a.panels.count > 1, b.panels.count > 1, !b.columns, !a.columns,
                   a.matched[id] == b.matched[id], a.choices[id] == b.choices[id],
                   let old = a.pageCrops[id], let current = b.pageCrops[id], old != current,
                   Self.similar(old,current,threshold:0.84),
                   let target = b.matched[id] ?? shot.pageSubject, old.contains(shot.columnGuard(target)),
                   displayBoxes(a,screen:screen,story:story).first == displayBoxes(b,screen:screen,story:story).first,
                   shot.previewRegions.allSatisfy({ !current.contains($0) || old.contains($0) }) {
                    b.pageCrops[id] = old
                    note("Hold lead across cut")
                }

                // Move only within measured background. The lead cell can
                // occupy part of the screen, even for an inspection pair.
                if (a.lead != id || (a.panels != b.panels && a.pageCrops[id] != b.pageCrops[id])), !b.settled,
                   b.layout == .standard, !b.columns, let crop = b.pageCrops[id],
                   unit.contains(crop), min(crop.width,crop.height) < 0.96,
                   let target = b.matched[id] ?? shot.interaction ?? shot.focus, crop.contains(target),
                   let slot = displayBoxes(b,screen:screen,story:story).first, slot.width*slot.height >= 0.36 {
                    let before = evaluate(a,screen:screen,story:story)
                    let theme = themeKey(target,shot:shot) ?? b.theme
                    let from = before.points.first { $0.source == id && ($0.theme == theme || a.lead != id) } ??
                        before.points.first { theme != nil && $0.theme == theme }
                    if let from {
                        func distance(_ c:CGRect) -> CGFloat {
                            let x = slot.minX+(target.midX-c.minX)/c.width*slot.width
                            let y = slot.minY+(target.midY-c.minY)/c.height*slot.height
                            return hypot(x-from.point.x,y-from.point.y)
                        }
                        let keep = shot.previewRegions + shot.poseContext + [target]
                        let alternatives = shot.placements(crop,protecting:keep)
                        if let best = alternatives.min(by:{ distance($0) < distance($1) }),
                           distance(best)+0.04 < distance(crop), best.contains(target) {
                            b.pageCrops[id] = best
                            note("Match subject position")
                        }
                    }
                }
                // Story progresses chronologically. Its bridge works in
                // reverse: the outgoing hero becomes the new supporting view.
                if story, a.lead != id, b.panels.dropFirst().contains(a.lead),
                   !a.inspection, !b.inspection, !b.layout.overlay {
                    b.intent = .bridge
                    b.emphasisHold = max(b.emphasisHold,1.08)
                    note("Lead becomes supporting view")
                }
                if a.lead != id && a.panels.dropFirst().contains(id) {
                    b.emphasisHold = max(b.emphasisHold,1.10)
                    note("Supporting view becomes lead")
                }
            }

            // Give an established series a distinct accent and a quiet exit.
            // Use existing event boundaries, never invent a peak on replay.
            if let next, next.lead != id, b.panels.dropFirst().contains(next.lead) {
                b.intent = .bridge
                note("Introduce next lead")
            } else if let prior, (prior.isCollection || dense >= 2), b.panels == [id], b.overview {
                b.intent = .resolve
                b.emphasisHold = max(b.emphasisHold,detail == .study ? 1.24 : 1.16)
                note("Rest after comparison")
            } else if b.isCollection && (b.sceneRole == .accent || events[shot.gridNumber]?.accent == true) {
                b.emphasisHold = max(b.emphasisHold,1.16)
                note("Hold comparison at peak")
            }
            pages[i] = b
        }
        shapeActTiming(&pages,detail:detail)
    }

    // One sustained high point per mapped act. Do not invent a climax
    // when the available event evidence is weak or the peak is outside
    // this Window block. A Story act can span multiple local sequences.
    private func shapeActTiming(_ pages:inout [Beat],detail:ContextSettings.Detail) {
        var start = 0
        while start < pages.count {
            if Task.isCancelled { return }
            let lead = shots[pages[start].lead]
            guard let act = events[lead.gridNumber]?.act, let peak = act.peak else { start += 1; continue }
            let folder = lead.url.deletingLastPathComponent()
            var end = start, accent:Int?, best = -Double.infinity
            while end < pages.count {
                let b = pages[end], s = shots[b.lead]
                guard let event = events[s.gridNumber], event.act?.number == act.number,
                      s.url.deletingLastPathComponent() == folder else { break }
                if s.gridNumber == peak, !b.replay, b.cut == nil {
                    var value:Double = b.inspection ? 2 : 0
                    if b.isCollection { value += 1 }
                    if b.sceneRole == .accent { value += 1 }
                    if let interaction = s.interaction, b.matched[b.lead] == interaction { value += 2 }
                    if value > best { best = value; accent = end }
                }
                end += 1
            }
            if let accent {
                func hold(_ i:Int,_ factor:Double,_ text:String) {
                    pages[i].emphasisHold = max(pages[i].emphasisHold,factor)
                    pages[i].editorialNote = [pages[i].editorialNote,text].compactMap { $0 }.joined(separator:" · ")
                }
                hold(accent,detail == .study ? 1.32 : 1.20,"Act accent")
                if let release = ((accent+1)..<end).first(where:{ i in
                    let b = pages[i]
                    return !b.replay && b.cut == nil && b.overview && !b.inspection &&
                        b.panels.count <= 2 && shots[b.lead].gridNumber > peak
                }) {
                    hold(release,detail == .study ? 1.20 : 1.12,"Return to overview")
                }
            }
            start = max(start+1,end)
        }
    }
}
