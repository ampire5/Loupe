import Foundation
import LoupeCore

extension SequenceLabPlan.Shot {
    // A small translation is cheaper than losing half of an adjacent subject.
    // An enclosing object can leave the frame for an intentional interior view.
    func collectionCrop(_ target:CGRect, size:CGSize, ceiling:CGFloat) -> CGRect {
        let base = detailCrop(target,in:size,zoom:ceiling)
        let unit = CGRect(x:0,y:0,width:1,height:1)
        let protected = faces + protectedDetails + subjects.keys.sorted().compactMap { subjects[$0] }
        var keep = target
        for region in protected where !region.isEmpty {
            let visible = base.intersection(region)
            guard !visible.isEmpty, !base.contains(region) else { continue }
            let joined = keep.union(region)
            let fits = joined.width <= base.width && joined.height <= base.height
            let interior = region.contains(target) && region.width*region.height > 2*target.width*target.height
            if fits || (!interior && joined.width <= 1.12*base.width && joined.height <= 1.12*base.height) {
                keep = joined
            }
        }
        let scale = max(1,keep.width/base.width,keep.height/base.height)
        func origin(_ initial:CGFloat,_ length:CGFloat,_ low:CGFloat,_ high:CGFloat) -> CGFloat {
            if length >= 1 { return (1-length)/2 }
            return max(0,min(1-length,min(low,max(initial-length/2,high-length))))
        }
        let w = base.width*scale, h = base.height*scale
        let shifted = CGRect(x:origin(base.midX,w,keep.minX,keep.maxX),
                             y:origin(base.midY,h,keep.minY,keep.maxY),width:w,height:h)
        let safe = protect(shifted,focus:keep.intersection(unit))
        return safe.insetBy(dx:-0.001,dy:-0.001).contains(target) ? safe : shifted
    }
}

extension SequenceLabPlan {
    struct CollectionChoice {
        let score:Int
        let key:String
        let ids:[Int]
        let contrast:Bool
    }

    // Keep area credit and elapsed exposure in separate units.
    struct CollectionHistory {
        var pages = [Set<Int>]()
        var topics = [String?]()
        var leads = [Int]()
        private var shares = [[Int:Double]]()
        private var durations = [Double]()
        mutating func record(_ group:ArraySlice<Beat>, reach:Int, plan:SequenceLabPlan, story:Bool) {
            if let id = group.first?.lead { leads.append(id) }
            for page in group {
                let slots = plan.planningSlots(page,screen:plan.screenPixels ?? plan.viewport,story:story)
                let weights = page.screenFractions(slots)
                var usage = [Int:Double]()
                for (key,weight) in zip(page.panels,weights) {
                    usage[SequenceLabPlan.source(key),default:0] += weight
                }
                shares.append(usage)
                durations.append(plan.readingTime(page,story:story,hold:plan.plannedHold))
                pages.append(page.sourceSet)
                topics.append(page.theme)
            }
            if leads.count > reach { leads.removeFirst(leads.count-reach) }
            if pages.count > reach {
                durations.removeFirst(pages.count-reach)
                shares.removeFirst(pages.count-reach)
                topics.removeFirst(pages.count-reach)
                pages.removeFirst(pages.count-reach)
            }
        }
        func allows(_ sources:Set<Int>,topic:String,depth:Int) -> Bool {
            for (i,page) in pages.enumerated() where page == sources {
                if depth < 85 || i == pages.count-1 || !topics.indices.contains(i) || topics[i] == topic { return false }
            }
            return true
        }
        func seconds(_ id:Int) -> Double {
            zip(shares,durations).reduce(0) { $0+($1.0[id] ?? 0)*$1.1 }
        }
        func exposure(_ id:Int) -> Double { shares.reduce(0) { $0 + ($1[id] ?? 0) } }
    }

    // Compare the assembled layout as well as the proposed topic. Film
    // and triptych treatments can introduce sources not in the proposal.
    func freshPartners(_ page:inout Beat,after pages:[Beat],reach:Int,story:Bool = false) -> Bool {
        guard let screen = screenPixels else { return true }
        let peers = visits(page,screen:screen,story:story).filter { $0.source != page.lead }
        let previous = pages.suffix(reach)
        var past = [Visit]()
        for old in previous where !old.sourceSet.isDisjoint(with:page.sourceSet.subtracting([page.lead])) {
            past += visits(old,screen:screen,story:story)
        }
        for view in peers {
            if pages.last?.sourceSet.contains(view.source) == true { return false }
            let prior = past.filter { $0.source == view.source }
            let repeated = prior.contains(where:{ view.repeats($0) })
            let depth = direction?.depth ?? 0
            guard repeated || (depth >= 85 && !prior.isEmpty && page.layout == .standard) else { continue }
            guard let target = page.matched[view.source], !page.layout.customSpread,
                  page.spread == nil, !page.originalFrames.contains(view.source) else {
                if repeated { return false }
                continue
            }
            let shot = shots[view.source]
            let ceiling = depth >= 95 ? zoom : min(zoom,2)
            let crop = shot.collectionCrop(target,size:view.slot.size,ceiling:ceiling)
            let score = framing(shot,target:target,crop:crop,pixels:view.slot.size,shown:prior.map(\.crop))
            if score.reason == nil, score.novelty >= 35, score.composition >= 60,
               shot.cropLoss(target,crop:crop,pixels:view.slot.size) < 0.32 {
                page.pageCrops[view.source] = crop
                page.detailCeilings[view.source] = ceiling
                page.framingScore = score
                page.editorialNote = "Return · New framing for comparison"
            } else if repeated { return false }
        }
        return true
    }

    func collectionChoice(_ group:ArraySlice<Beat>, lower:Int, story:Bool,
                          history:CollectionHistory, options:ContextSettings.Direction,
                          excluding:Set<Int> = [], evidence:(Int)->[Motif]) -> CollectionChoice? {
        guard let id = group.first?.lead, lower < id else { return nil }
        let lead = shots[id], folder = lead.url.deletingLastPathComponent()
        let themes = evidence(id)
        let policy = options.policy
        let partners = (lower..<id).reversed().filter { j in
            let other = shots[j]
            if excluding.contains(j) || (story && !history.leads.contains(j)) { return false }
            if let a = lead.action, let b = other.action, a != b { return false }
            return lead.gridNumber-other.gridNumber == id-j && other.url.deletingLastPathComponent() == folder
        }
        let creative = min(100,max(0,options.creativity))
        let depth = min(100,max(0,options.depth))
        var winner:CollectionChoice?
        for topic in themes {
            if Task.isCancelled { return nil }
            if history.topics.suffix(max(0,min(5,policy.gap))).contains(topic.key) { continue }
            var peers = [(id:Int,merit:Int,contrast:Bool)]()
            for j in partners {
                guard let match = evidence(j).first(where:{ $0.key == topic.key }) else { continue }
                let contrast = match.close != topic.close || match.interaction != topic.interaction
                let frequency = useShotSearch ? history.seconds(j)/3 : history.exposure(j)
                var visual = 0
                if let a = lead.visual, let b = shots[j].visual {
                    let pair = a.similarity(b,theme:topic.key)
                    let local = pair.local ?? pair.scene
                    // Reward related details across different viewpoints. A near-copy
                    // cannot buy a return by sharing many detector labels.
                    if pair.scene > 0.992 && local > 0.985 && !contrast { continue }
                    visual = Int(145*local + 65*pair.scene - 85)
                    if pair.scene > 0.95 && !contrast { visual -= 140 }
                }
                let exposureCost = Int(((depth >= 85 && contrast ? 30.0 : 70.0)*frequency).rounded())
                let merit = visual + min(650,match.score) + (contrast ? 80 : 0) - exposureCost - 10*(id-j)
                if merit > 0 { peers.append((j,merit,contrast)) }
            }
            peers.sort { $0.merit == $1.merit ? $0.id > $1.id : $0.merit > $1.merit }
            let uses = history.topics.filter { $0 == topic.key }.count
            let fatigue = uses * (options.profile == .variety ? 160 : options.profile == .wow ? 20 : 65)
            for count in [2,1] where peers.count >= count {
                // If the strongest grouping has already appeared, try the
                // next partner without granting another vote to the lead.
                for offset in 0...min(1,peers.count-count) {
                    let chosen = peers[offset..<(offset+count)]
                    let ids = [id] + chosen.map(\.id).sorted()
                    let sources = Set(ids)
                    guard history.allows(sources,topic:topic.key,depth:depth), !group.contains(where:{ $0.sourceSet == sources }) else { continue }
                    let strength = min(650,topic.score) + chosen.reduce(0) { $0+$1.merit }/count
                    let attention = useShotSearch ? history.seconds(id)/3 : history.exposure(id)
                    let cost = (depth >= 95 ? 75 : 100)*max(0,group.count-1) + Int((65*attention).rounded())
                    let style:DirectorPolicy.Style = count == 2 ? .angles : (chosen.contains(where:{ $0.contrast }) ? .dialogue : .rhyme)
                    var preference = policy.weight(style)
                    // A pair can have several functions. Reward a compatible
                    // requested treatment only when supported by the sources.
                    if preference > 0 {
                        var roles = [DirectorPolicy.Style]()
                        if uses > 0 { roles.append(.reprise) }
                        if chosen.contains(where:{ $0.contrast }) { roles.append(.contrast) }
                        if topic.interaction { roles.append(.counter) }
                        if chosen.contains(where:{ id-$0.id > 2 }) { roles.append(.bridge) }
                        if topic.close && chosen.contains(where:{ $0.contrast }) { roles.append(.rise) }
                        if count == 2 { roles.append(.puzzle) }
                        for role in roles { preference += (policy.weight(role)-100)/2 }
                    }
                    guard preference > 0 else { continue }
                    let triple = count == 2 ? 3*creative-185 + (policy.triples ? 165 : 0) : 0
                    // A weaker third panel should not shrink two strong ones.
                    let layoutBonus = options.profile == .wow && !policy.triples ? min(0,triple) : triple
                    let learned = useShotSearch ? taste.panelBonus(count+1) : 0
                    let score = strength - fatigue - cost + layoutBonus + 3*(preference-100) + learned
                    if score >= 925-4*creative-3*depth, score > (winner?.score ?? 0) {
                        winner = CollectionChoice(score:score,key:topic.key,ids:ids,contrast:chosen.contains(where:{ $0.contrast }))
                    }
                    break
                }
            }
        }
        return winner
    }

    func collectionPage(_ choice:CollectionChoice, after original:Beat, prior:Beat?,
                        creative:Int, lower:Int, allowFilm:Bool, evidence:(Int)->[Motif]) -> Beat {
        let ids = choice.ids, lead = original.lead, key = choice.key
        var page = Beat(lead:lead,panels:ids,seconds:original.seconds,chapter:original.chapter,
                        leadShare:0.5,overview:true,cut:.series(key),reach:original.reach)
        page.theme = key
        page.phraseRole = choice.contrast ? .answer : .rhyme
        for source in ids {
            if evidence(source).contains(where:{ $0.key == key && $0.close }) {
                page.originalFrames.insert(source)
            } else if let target = shots[source].subjects[key] {
                page.matched[source] = target
                page.detailCeilings[source] = min(zoom,1.4)
            }
        }
        let portraits = ids.filter { shots[$0].aspect <= 1 }.count
        page.layout = ids.count == 3 ? (portraits >= 2 ? .triptych : .folio) : .standard
        page.columns = portraits == ids.count
        page.editorialNote = choice.contrast ? "Context and detail" : "Related views"
        guard let screen = screenPixels, screen.height > 0, screen.width > 0 else { return page }
        let aspect = screen.width/screen.height
        if allowFilm, creative >= 65, lead-lower >= 3, page.originalFrames.isEmpty,
           let film = filmPage(lead,reach:lead-lower+1,history:lower...lead),
           film.matched[lead] == shots[lead].subjects[key], film.matched[lead] != nil,
           film.sourceSet.allSatisfy({ id in
               (lower...lead).contains(id) && evidence(id).contains { $0.key == key && !$0.close }
           }) {
            var strip = film
            strip.theme = key
            strip.cut = .series(key)
            strip.phraseRole = .variation
            strip.editorialNote = "Sequence of details"
            return strip
        }
        if allowFilm, creative >= 60, ids.count == 3, screen.width > screen.height,
           let peer = (lower..<lead).reversed().first(where:{ j in
               !ids.contains(j) && shots[j].url.deletingLastPathComponent() == shots[lead].url.deletingLastPathComponent() &&
               shots[lead].gridNumber-shots[j].gridNumber == lead-j &&
               (shots[j].action == nil || shots[lead].action == nil || shots[j].action == shots[lead].action) &&
               evidence(j).contains(where:{ $0.key == key })
           }) {
            let stripIDs = [lead] + (Array(ids.dropFirst())+[peer]).sorted()
            if let strip = comparisonStrip(page,ids:stripIDs,key:key,screen:screen,evidence:evidence) {
                return strip
            }
        }
        var spread:CardSpread?
        if creative >= 50, page.originalFrames.isEmpty, prior?.spread?.mask != 38 {
            if ids.count == 3 {
                spread = medallions(page,screen:screen,previous:prior) ?? landscapeTriptych(page,screen:screen)
            } else if let target = page.matched[lead], let crop = shots[lead].columnCrop(screen,target:target,zoom:zoom) {
                spread = foregroundCard(ids,theme:key,main:crop,guards:[target]+shots[lead].faces,aspect:aspect)
            }
        }
        if let spread {
            let shaped = shaped(spread,beat:page)
            page.layout = shaped.layout
            page.spread = shaped
            page.pageCrops = shaped.crops
            return page
        }
        // Compare projected fill including the worst slot, so a wide image
        // paired with a portrait cannot disappear into a thin letterbox.
        let candidates:[Layout] = ids.count == 2 ? [.strip] : [.triptych,.strip,.folio]
        var layouts = candidates.compactMap { layout -> [CGRect]? in
            layout.slots(ids,size:CGSize(width:1,height:1))
        }
        if ids.count == 2 {
            let a = shots[ids[0]].aspect, b = shots[ids[1]].aspect
            let share = min(0.67,max(0.33,a/max(0.01,a+b)))
            layouts.append([CGRect(x:0,y:0,width:share,height:1),CGRect(x:share,y:0,width:1-share,height:1)])
            layouts.append([CGRect(x:0,y:1-share,width:1,height:share),CGRect(x:0,y:0,width:1,height:1-share)])
        }
        func fitness(_ boxes:[CGRect]) -> CGFloat {
            var total:CGFloat = 0, worst:CGFloat = 1
            for (id,box) in zip(ids,boxes) {
                let ratio = aspect*box.width/box.height/max(0.01,shots[id].aspect)
                let fill = min(ratio,1/ratio)
                worst = min(worst,fill)
                total += box.width*box.height*fill
            }
            return total+0.45*worst
        }
        guard let boxes = layouts.max(by:{ fitness($0) < fitness($1) }) else { return page }
        for (id,box) in zip(ids,boxes) {
            let size = CGSize(width:screen.width*box.width,height:screen.height*box.height)
            if let target = page.matched[id] {
                page.pageCrops[id] = shots[id].collectionCrop(target,size:size,ceiling:page.detailCeilings[id] ?? zoom)
            }
        }
        page.spread = CardSpread(aspect:aspect,boxes:boxes,crops:page.pageCrops,mask:0,reason:"Matched proportions")
        page.layout = .rail
        return page
    }

    // An establishing image and three earlier views of the same subject.
    // Require an actual change of scale or position across the strip.
    private func comparisonStrip(_ base:Beat,ids:[Int],key:String,screen:CGSize,
                                 evidence:(Int)->[Motif]) -> Beat? {
        guard let cells = Layout.film.slots(ids,size:screen) else { return nil }
        var page = base
        page.panels = ids
        page.layout = .film
        page.phraseRole = .variation
        page.editorialNote = "Context and earlier views"
        var prior:CGRect?
        var changed = false
        for (index,id) in ids.enumerated() {
            let shot = shots[id], cell = cells[index].size
            let ratio = cell.width/cell.height/max(0.01,shot.aspect)
            if evidence(id).contains(where:{ $0.key == key && $0.close }) {
                guard min(ratio,1/ratio) >= 0.55 else { return nil }
                page.originalFrames.insert(id)
                continue
            }
            guard let target = shot.subjects[key], shot.legibilityLoss(target) < 0.3 else { return nil }
            let cap = min(zoom,index == 0 ? 1.4 : 2.4)
            let crop = shot.collectionCrop(target,size:cell,ceiling:cap)
            guard min(1,1/crop.width)*min(1,1/crop.height) >= 0.72,
                  shot.cropLoss(target,crop:crop,pixels:cell) < 0.36 else { return nil }
            if let prior, !Self.similar(prior,target,threshold:0.55) { changed = true }
            prior = target
            page.matched[id] = target
            page.pageCrops[id] = crop
            page.detailCeilings[id] = cap
        }
        guard changed, !page.pageCrops.isEmpty else { return nil }
        return page
    }
}
