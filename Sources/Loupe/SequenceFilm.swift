import Foundation
import LoupeCore

extension SequenceLabPlan.Layout {
    var isFilm:Bool { self == .film || self == .filmPair || self == .filmColumn || self == .filmSurround }
}

extension SequenceLabPlan.Beat {
    var isCollection:Bool {
        guard panels.count >= 3 else { return false }
        if spread?.mask == 38 { return true }
        switch layout {
        case .film, .filmPair, .filmColumn, .filmSurround, .gallery, .center, .strip, .bands, .sheet, .parallel: return true
        case .triptych: if case .series = cut { return true }; return false
        default: return false
        }
    }

    var sourceSet:Set<Int> { Set(panels.map(SequenceLabPlan.source)) }
}

extension SequenceLabPlan {
    // Compare the projected images, including nonadjacent repetitions.
    // Tiny regions have too few descriptor cells to prove a change of view.
    func repeatsFilmView(_ id:Int, target:CGRect, crop:CGRect, in page:Beat,
                         against peers:ArraySlice<Int>) -> Bool {
        for other in peers {
            guard let prior = page.pageCrops[other], let box = page.matched[other] else { continue }
            let scale = (crop.width*crop.height)/(prior.width*prior.height)
            guard (0.55...1.82).contains(scale) else { continue }
            if let a = shots[id].quality, let b = shots[other].quality,
               min(crop.width,crop.height,prior.width,prior.height) >= 0.22 {
                if a.resembles(crop,other:b,in:prior) { return true }
                if !Self.similar(target,box,threshold:0.80) { continue }
            }
            if Self.similar(target,box,threshold:0.64) && Self.similar(crop,prior,threshold:0.68) {
                return true
            }
        }
        return false
    }

    // Try a sequence of related close views before the quieter
    // three-frame fallback. Each strip reads in grid order.
    func filmPage(_ i:Int, reach:Int, history:ClosedRange<Int>? = nil) -> Beat? {
        guard allowsCloseUps, reach >= 5, let screen = screenPixels, screen.height > 0,
              screen.width > 1.35*screen.height, !shots[i].standalone, zoom > 1 else { return nil }
        let lead = shots[i]
        guard let arc = theme(at:i,reach:reach,history:history), arc.span.count >= 4 else { return nil }
        if let page = layeredFilm(i,reach:reach,arc:arc) { return page }
        var keys = [arc.subject]
        if let companion = arc.companion { keys.append(companion) }
        for key in lead.trackKeys.sorted() where !keys.contains(key) { keys.append(key) }
        for key in keys.prefix(4) {
            guard let subject = lead.subjects[key] else { continue }
            var peers = arc.span.filter { j in
                guard j != i, !shots[j].standalone, let box = shots[j].subjects[key] else { return false }
                return !box.isEmpty && shots[j].legibilityLoss(box) < 0.38
            }.sorted { (abs($0-i),$0) < (abs($1-i),$1) }
            guard peers.count >= 3 else { continue }
            if reach >= 7, peers.count > 4, let first = peers.min(), let last = peers.max() {
                // Quote the beginning, the strongest change and the end.
                // Story's span contains only photos already introduced.
                var selected = [Int]()
                for id in [first,arc.peak,last]+peers where peers.contains(id) && !selected.contains(id) {
                    selected.append(id)
                }
                peers = selected
            }
            var options = [(Layout,[Int])]()
            if peers.count >= 4, let partner = peers.prefix(4).first(where:{
                guard let other = shots[$0].subjects[key] else { return false }
                return !Self.similar(subject,other,threshold:0.65)
            }) {
                let ids = [i,partner]+peers.prefix(4).filter { $0 != partner }.sorted()
                let tall = lead.aspect < 0.95 && shots[partner].aspect < 0.95
                let subjectHeight = lead.pageSubject?.union(subject).height ?? subject.height
                if tall && subjectHeight > 0.45 { options.append((.filmColumn,ids)) }
                options.append((.filmPair,ids))
                if tall && subjectHeight <= 0.45 { options.append((.filmColumn,ids)) }
            }
            options.append((.film,[i]+peers.prefix(3).sorted()))
            for (layout,ids) in options {
                guard let cells = layout.slots(ids,size:screen) else { continue }
                let start = ids.count-3
                var page = Beat(lead:i,panels:ids,seconds:0,chapter:lead.motif,overview:true,
                                cut:.series(key),layout:layout,reach:reach)
                var spans = [CGFloat]()
                for (j,id) in ids.enumerated() {
                    let shot = shots[id], cell = cells[j].size
                    guard let target = shot.subjects[key], let native = shot.nativeSize,
                          native.width > 0, native.height > 0 else { break }
                    // The motif in the strip must also be present in each
                    // establishing frame, not just in the source metadata.
                    let focus = j < start ? (shot.pageSubject ?? target).union(target) : target
                    let fit = min(cell.width/native.width,cell.height/native.height)
                    let ceiling = min(zoom,1/fit)
                    let crop: CGRect
                    if j < start {
                        crop = shot.sheetCrop(focus,in:cell)
                    } else {
                        crop = shot.detailCrop(target,in:cell,zoom:ceiling)
                        guard !repeatsFilmView(id,target:target,crop:crop,in:page,against:ids[start..<j]),
                              shot.legibilityLoss(target) < 0.35 else { break }
                        spans.append(max(target.width/crop.width,target.height/crop.height))
                    }
                    let gain = cell.width/(native.width*fit*crop.width)
                    guard gain <= ceiling+0.001, crop.insetBy(dx:-0.002,dy:-0.002).contains(focus),
                          min(1,1/crop.width)*min(1,1/crop.height) >= 0.91,
                          min(target.width/crop.width,target.height/crop.height) > 0.075 else { break }
                    page.pageCrops[id] = crop
                    page.matched[id] = focus
                    if j >= start { page.detailCeilings[id] = ceiling }
                }
                if page.pageCrops.count == ids.count,
                   let smallest = spans.min(), let largest = spans.max(),
                   smallest >= 0.18, largest <= 2.2*smallest { return page }
            }
        }
        return nil
    }

    // A turn of the page is a change of subject, a deliberate detail or
    // a still overview. Do not follow a comparison with its own subset.
    func finishSeries(_ steps:inout [Beat],story:Bool) {
        guard let screen = screenPixels, !steps.isEmpty else { return }
        var output = [Beat]()
        var lastSeries:Set<Int>?
        var lead:Int?
        for var beat in steps {
            if lead != beat.lead { lastSeries = nil; lead = beat.lead }
            if let last = output.last, last.settled, last.overview, beat.panels == last.panels,
               beat.overview, beat.cut == nil, !beat.inspection, beat.matched.isEmpty, !story {
                continue
            }
            let sources = beat.sourceSet
            if beat.isCollection {
                if sources == lastSeries && !beat.inspection && !story { continue }
                lastSeries = sources
                beat.destination = nil
                beat.cameraTarget = nil
                output.append(beat)
                continue
            }
            guard let series = output.last, series.isCollection,
                  beat.lead == series.lead, beat.cut == nil,
                  sources.isSubset(of:series.sourceSet) else {
                output.append(beat)
                continue
            }
            let id = beat.lead, shot = shots[id]
            // Do not delete a requested inspection. A genuinely different
            // detail can occupy the screen alone, with no repeated overview.
            let key = ~id
            let pick = beat.choices[id] ?? 0
            let requested = beat.matched[key] ?? (shot.lenses.indices.contains(pick) ? shot.lenses[pick] : nil)
            let linked = beat.companion.flatMap { shot.subjects[$0] }
            let candidate = beat.inspection ? requested : linked ?? requested
            if beat.panels.contains(key), let target = candidate, let native = shot.nativeSize,
               series.matched[id].map({ !Self.similar($0,target,threshold:0.65) }) ?? true,
               let previous = series.pageCrops[id] ?? series.matched[id],
               let subject = shot.pageSubject,
               subject.insetBy(dx:-0.04,dy:-0.04).contains(CGPoint(x:target.midX,y:target.midY)),
               shot.legibilityLoss(target) < 0.25 {
                let fit = min(screen.width/native.width,screen.height/native.height)
                let cap = min(zoom,1/fit)
                let crop = shot.detailCrop(target,in:screen,zoom:cap)
                if min(1,1/crop.width)*min(1,1/crop.height) >= 0.93,
                   crop.width*crop.height < previous.width*previous.height*0.60,
                   crop.contains(target) {
                    beat.panels = [id]
                    beat.matched = [id:target]
                    beat.detailCeilings = [id:cap]
                    beat.pageCrops = [id:crop]
                    beat.overview = false
                    beat.settled = true
                }
            }
            // Never replace an unrelated requested inspection by an
            // overview just because it belongs to the same photograph.
            let covered = requested.map { box in
                if let area = series.matched[id], Self.similar(area,box,threshold:0.60) { return true }
                guard let crop = series.pageCrops[id] else { return false }
                return crop.contains(box) && box.width*box.height > crop.width*crop.height*0.20
            } ?? false
            let release = beat.panels.count == 1 || (!beat.inspection && !story) || (beat.panels == [id,key] && covered)
            if !beat.settled && release {
                beat.panels = [id]
                beat.overview = true
                beat.matched = [:]
                beat.detailCeilings = [:]
                beat.pageCrops = [:]
                if let crop = shot.wideCrop(in:screen,zoom:zoom) { beat.pageCrops[id] = crop }
                beat.settled = true
            }
            if beat.settled {
                beat.detailSource = nil
                beat.cameraTarget = nil
                beat.destination = nil
                beat.soloFallback = nil
            }
            output.append(beat)
        }
        steps = output
    }
}

extension SequenceLabPlan {
    // All trials reuse metadata. Only the winning page enters prefetch.
    func layeredFilm(_ i:Int,reach:Int,arc:Theme) -> Beat? {
        guard let screen = screenPixels, let main = shots[i].subjects[arc.subject],
              arc.span.count >= 4, screen.height >= 720 else { return nil }
        let candidates = arc.span.filter { id in
            let shot = shots[id]
            guard id != i, !shot.standalone, let box = shot.subjects[arc.subject],
                  !box.isEmpty, shot.nativeSize != nil else { return false }
            return shot.legibilityLoss(box) < 0.35
        }
        // Choose a counterpoint to the lead rather than the next file.
        guard candidates.count >= 3, let partner = candidates.max(by:{ a,b in
            func contrast(_ id:Int) -> CGFloat {
                guard let box = shots[id].subjects[arc.subject] else { return 0 }
                return hypot(main.midX-box.midX,main.midY-box.midY) + abs(main.height-box.height)
            }
            return contrast(a) < contrast(b)
        }), let pair = shots[partner].subjects[arc.subject],
              !Self.similar(main,pair,threshold:0.72) else { return nil }
        let pool = candidates.filter { $0 != partner }
        // Spend the limited strip slots on changes of position and scale.
        // Restore reading order before testing the actual projected crops.
        var ranked = [Int]()
        while ranked.count < min(6,pool.count) {
            var winner:Int?, merit:CGFloat = -.infinity
            for id in pool where !ranked.contains(id) {
                guard let box = shots[id].subjects[arc.subject] else { continue }
                var distance:CGFloat = 2
                for other in ranked + [i,partner] {
                    guard let peer = shots[other].subjects[arc.subject] else { continue }
                    let shift = hypot(box.midX-peer.midX,box.midY-peer.midY)
                    let scale = abs(box.height-peer.height)/max(0.001,box.height,peer.height)
                    distance = min(distance,shift + 0.25*scale)
                }
                let score = distance - 0.3*shots[id].legibilityLoss(box)
                if score > merit { winner = id; merit = score }
            }
            guard let winner else { break }
            ranked.append(winner)
        }
        var best:Beat?
        var bestScore:CGFloat = 0
        // The Metal montage pass binds eight sources, including the two leads.
        for count in stride(from:ranked.count,through:2,by:-1) {
            let strip = pool.filter { ranked.prefix(count).contains($0) }
            let ids = [i,partner]+strip
            for layout in (count >= 4 ? [Layout.filmSurround,.filmPair] : [.filmPair]) {
                guard let cells = layout.slots(ids,size:screen) else { continue }
                let split = layout == .filmSurround ? 2+count/2 : 2
                // A close middle needs wider outer rows. A wide middle
                // lets the eye compare a run of details below it.
                enum Rhythm { case build, center, frame }
                let rhythms:[Rhythm] = layout == .filmSurround ? [.build,.center,.frame] : [.build]
                for rhythm in rhythms {
                    let closeMiddle = rhythm == .center
                    var page = Beat(lead:i,panels:ids,seconds:0,chapter:shots[i].motif,overview:!closeMiddle,
                                    cut:.series(arc.subject),layout:layout,reach:reach)
                    var score:CGFloat = 0
                    var changes = 0
                    var smallest:CGFloat = 1, largest:CGFloat = 0
                    var wideArea:CGFloat = 0, closeArea:CGFloat = 0
                    var wides = 0, closes = 0
                    let companion = arc.companion.flatMap { key in
                        ids[split...].allSatisfy { shots[$0].subjects[key] != nil } ? key : nil
                    }
                    // Two close rows must answer one another with different
                    // related subjects, not repeat a single crop at both edges.
                    if rhythm == .frame && companion == nil { continue }
                    for j in ids.indices {
                        let id = ids[j], shot = shots[id], cell = cells[j].size
                        let close = closeMiddle ? j < 2 : rhythm == .frame ? j >= 2 : j >= split
                        let key = close && j >= split ? companion ?? arc.subject : arc.subject
                        guard let target = shot.subjects[key], let native = shot.nativeSize,
                              native.width > 0, native.height > 0 else { break }
                        let crop:CGRect
                        if close {
                            guard let detail = studyView(id,key:key,cell:cell) else { break }
                            crop = detail.crop
                            page.detailCeilings[id] = detail.ceiling
                            page.matched[id] = target
                            closeArea += crop.width*crop.height
                            closes += 1
                        } else {
                            let frame = (shot.pageSubject ?? target).union(target)
                            crop = shot.sheetCrop(frame,in:cell)
                            guard crop.insetBy(dx:-0.002,dy:-0.002).contains(frame),
                                  cell.width/crop.width <= native.width,
                                  cell.width/crop.width <= zoom*min(cell.width,cell.height*shot.aspect) else { break }
                            page.matched[id] = frame
                            wideArea += crop.width*crop.height
                            wides += 1
                        }
                        let fill = min(1,1/crop.width)*min(1,1/crop.height)
                        let span = max(target.width/crop.width,target.height/crop.height)
                        guard fill >= 0.91, span >= 0.18 else { break }
                        if j == 1 && closeMiddle && repeatsFilmView(id,target:target,crop:crop,in:page,against:ids[..<1]) { break }
                        if j == 2 || j == split {
                            smallest = 1
                            largest = 0
                        }
                        if j >= 2 {
                            smallest = min(smallest,span)
                            largest = max(largest,span)
                            guard largest <= 1.95*smallest else { break }
                            let start = j >= split ? split : 2
                            guard !repeatsFilmView(id,target:target,crop:crop,in:page,against:ids[start..<j]) else { break }
                            if j > start { changes += 1 }
                        }
                        score += fill*(1-shot.legibilityLoss(target))
                        page.pageCrops[id] = crop
                    }
                    guard page.pageCrops.count == ids.count, changes > 0, closes > 0, wides > 0 else { continue }
                    let contrast = wideArea/CGFloat(wides)/max(0.01,closeArea/CGFloat(closes))
                    guard contrast >= 1.55 else { continue }
                    score = score/CGFloat(ids.count) + 0.075*CGFloat(changes) + 0.035*min(4,contrast)
                    if layout == .filmSurround { score += 0.14 }
                    if rhythm == .frame, let companion {
                        guard ids[split...].allSatisfy({ id in
                            guard let a = shots[id].subjects[arc.subject], let b = shots[id].subjects[companion] else { return false }
                            return !Self.similar(a,b,threshold:0.55)
                        }) else { continue }
                        page.theme = arc.subject
                        page.companion = companion
                        page.phraseRole = .double
                        score += 0.16
                    }
                    if score > bestScore { bestScore = score; best = page }
                }
            }
        }
        return best
    }
}
