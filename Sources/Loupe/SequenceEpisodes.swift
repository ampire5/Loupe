import Foundation

extension SequenceLabPlan {
    struct Episode:Equatable,Sendable {
        enum Role:String,Sendable { case opening, development, peak, release }
        enum Rhythm:String,Sendable { case calm, flowing, brisk }
        let rhythm:Rhythm
        let returnGap:Int?
        let topic:String
        let role:Role
        let step:Int
        let count:Int
        var seconds:Double
        var extra:Double
        let buildUp:Bool

        func horizon(direction:Int,minimum:Int) -> Int {
            max(minimum,direction > 0 ? count-step : step-1)
        }
    }

    // Keep a reveal together. Only move an unreserved comparison within
    // its own lead, leaving explicit cuts, echoes and native inserts alone.
    func groupReveals(_ input:[Beat],story:Bool,screen:CGSize) -> [Beat] {
        guard input.count >= 4, let options = direction, options.depth >= 50,
              options.policy.weight(.variation) > 0 else { return input }
        var pages = input
        for i in 1..<(input.count-1) {
            if Task.isCancelled { return input }
            let wide = pages[i-1], group = pages[i], close = pages[i+1]
            let id = wide.lead
            guard group.lead == id, close.lead == id, sameScene(wide,group,story:story),
                  sameScene(group,close,story:story), wide.cameraEligible, close.cameraEligible,
                  !wide.inspection, !wide.settled, !close.settled, wide.pageCrops[id] == nil,
                  wide.matched[id] == nil, close.phraseRole != .echo,
                  group.panels.count > 1, group.cut == nil, !group.replay, group.nativeCell == nil,
                  !group.settled, group.cameraTarget == nil, group.destination == nil,
                  group.phraseRole == nil, !group.layout.isFilm,
                  let target = close.matched[id], let topic = themeKey(target,shot:shots[id]),
                  target == shots[id].jointSubject || group.theme == topic || wide.theme == topic,
                  let detail = visits(close,screen:screen,story:story).first,
                  detail.crop.width*detail.crop.height < 0.65,
                  i+2 == pages.count || group.panels != pages[i+2].panels else { continue }
            pages.swapAt(i,i+1)
        }
        return pages
    }

    // Evaluate the accepted lead at its actual cell size. A striking
    // detail in a tiny support cell cannot turn the whole page into a peak.
    func impact(_ page:Beat,lead:Visit,topics:[String],screen:CGSize) -> Int {
        let shot = shots[page.lead]
        let area = lead.slot.width*lead.slot.height/(screen.width*screen.height)
        guard area >= 0.45, !page.replay, page.directedFraming,
              !page.settled, page.cameraCue != .withdraw,
              page.phrase == nil || page.phrase?.stage == page.phrase?.length else { return 0 }
        let key = lead.topic ?? page.cameraTopic ?? shot.actionSubject
        let candidates: [String]
        if let key, shot.subjects[key] != nil {
            candidates = topics.contains(key) ? [key] : []
        } else { candidates = topics }
        var best = 0
        for key in candidates {
            guard let box = shot.subjects[key], !box.isEmpty else { continue }
            let framing = framing(shot,target:box,crop:lead.crop,pixels:lead.slot.size,shown:[])
            let loss = shot.cropLoss(box,crop:framing.crop,pixels:lead.slot.size)
            guard framing.composition >= 70, loss < 0.25 else { continue }
            let share = box.width*box.height/(framing.crop.width*framing.crop.height)
            let presence = Int(22*min(1,share/0.24))
            let fullScreen = page.panels.count == 1 && framing.composition >= 85 && share >= 0.06 ? 8 : 0
            let action = shot.jointSubject == box ? 12 : 0
            let reveal = page.cameraCue == .approach || page.phrase?.kind == .promotion ? 8 : 0
            let event = featurePriority(page.lead) > 0 ? 10 : 0
            let score = framing.composition/2 + presence + action + reveal + event + fullScreen
                + Int(12*min(1,area)) - Int(80*loss)
            best = max(best,min(100,score))
        }
        return best
    }

    // Work on the actual stops, after camera and strip timing is known.
    // Optimise the whole scene so an early greedy cut cannot strand its peak.
    func episodes(_ pages:[Beat],story:Bool,screen:CGSize) -> [Beat] {
        guard pages.count >= 4, let options = direction, options.depth >= 40 else { return pages }
        struct Evidence {
            let topics:[String]
            let visible:String?
            let wide:Bool
            let seconds:Double
            let strength:Int
            let impact:Int
        }
        struct Choice {
            let end:Int
            let peak:Int
            let topic:String
        }
        var evidence = [Evidence]()
        var cache = [Int:[String]]()
        for page in pages {
            if Task.isCancelled { return pages }
            let id = page.lead, shot = shots[id]
            if cache[id] == nil {
                let keys = motifs(id,options:options).map(\.key).filter { shot.subjects[$0]?.isEmpty == false }
                if shot.jointSubject != nil, let joint = shot.actionSubject, keys.contains(joint) {
                    cache[id] = [joint]
                } else { cache[id] = Array(keys.prefix(4)) }
            }
            let views = visits(page,screen:screen,story:story)
            // A subject elsewhere in the file cannot connect two crops.
            // A tight view inside a group can still show one participant.
            let visible = (cache[id] ?? []).filter { key in
                guard let box = shot.subjects[key] else { return false }
                return views.contains { view in
                    guard view.source == id else { return false }
                    let overlap = box.intersection(view.crop)
                    return !overlap.isEmpty && overlap.width*overlap.height >= 0.4 *
                        min(box.width*box.height,view.crop.width*view.crop.height)
                }
            }
            let subject = views.first { $0.source == id && $0.topic != nil }?.topic ?? page.cameraTopic
            let wide = !page.inspection && page.matched[id] == nil &&
                (page.originalFrames.contains(id) || (views.first.map { $0.crop.width*$0.crop.height } ?? 0) >= 0.72)
            let event = events[shot.gridNumber]
            var strength = 5*featurePriority(id)
            if event?.accent == true { strength += 4 }
            if shot.jointSubject != nil { strength += 3 }
            if !wide { strength += 2 }
            if page.panels.count == 1 { strength += 1 }
            let impact = options.profile == .wow ? views.first(where:{ $0.source == id }).map {
                self.impact(page,lead:$0,topics:visible,screen:screen)
            } ?? 0 : 0
            if impact >= 70 { strength += (impact-56)/2 }
            evidence.append(Evidence(topics:page.directedFraming && !page.replay ? visible : [],
                                     visible:subject,wide:wide,seconds:readingTime(page,story:story),strength:strength,impact:impact))
        }
        func boundary(_ i:Int) -> Bool {
            guard i > 0, i < pages.count else { return true }
            let b = pages[i]
            return b.phrase == nil && b.cameraCue != .approach && b.cameraCue != .withdraw &&
                b.cameraCue != .sustain && !(b.cameraCue == .pull && pages[i-1].cameraTopic == b.cameraTopic)
        }
        var score = Array(repeating:0.0,count:pages.count+1)
        var choices = [Choice?](repeating:nil,count:pages.count)
        for start in pages.indices.reversed() {
            if Task.isCancelled { return pages }
            score[start] = score[start+1]
            guard boundary(start), !evidence[start].topics.isEmpty else { continue }
            var common = evidence[start].topics
            var time = 0.0, peak = start+1, sources = Set<Int>()
            for j in start..<min(pages.count,start+12) {
                let b = pages[j], item = evidence[j]
                if j > start {
                    let prior = pages[j-1]
                    guard sameScene(prior,b,story:story) else { break }
                    let x = shots[prior.lead], y = shots[b.lead]
                    if abs(x.gridNumber-y.gridNumber) > 1 { break }
                    if let a = x.action, let c = y.action, a != c { break }
                }
                common.removeAll { !item.topics.contains($0) }
                if common.isEmpty { break }
                sources.insert(b.lead)
                time += item.seconds
                if time > 30 { break }
                if j > start+2, evidence[j-1].strength > evidence[peak].strength { peak = j-1 }
                guard j >= start+3, time >= 13.5, boundary(j+1), sources.count >= 2 else { continue }
                let topic = common.first(where:{ $0 == evidence[peak].visible }) ?? common[0]
                let featured = evidence[peak].impact >= 70
                let duration = min(30,max(15,time+(featured ? 2 : 0.6)))
                let pauseCost = featured ? max(0,time-28)*1.5 : 0
                let shape = (evidence[start].wide ? 2.0 : 0) + (item.wide ? 2.0 : 0)
                let value = time + shape + Double(evidence[peak].strength)*0.18
                    - abs(duration-22)*0.45 - pauseCost + score[j+1]
                if value > score[start] {
                    score[start] = value
                    choices[start] = Choice(end:j,peak:peak,topic:topic)
                }
            }
        }
        // Remember completed episodes within this immutable edit. Replaying
        // the same window or seeking backwards cannot change its decisions.
        struct Memory {
            let key:String
            let peak:Int
        }
        var history = [Memory]()
        var previousRhythm:Episode.Rhythm?
        var result = pages
        var i = 0
        while i < pages.count {
            if Task.isCancelled { return pages }
            if i > 0 {
                let changedFolder = shots[pages[i].lead].url.deletingLastPathComponent() != shots[pages[i-1].lead].url.deletingLastPathComponent()
                if changedFolder || pages[i].chapter != pages[i-1].chapter { history.removeAll() }
                if changedFolder { previousRhythm = nil }
            }
            guard let choice = choices[i] else { i += 1; continue }
            let range = i...choice.end
            let peakShot = shots[pages[choice.peak].lead]
            var topic = choice.topic
            var returnGap:Int?
            // A different action, scale or position on a new photo is a
            // development. Never redirect an explicit subject at the peak.
            for (gap,old) in history.reversed().enumerated() where gap > 0 {
                guard history.last?.key != old.key,
                      range.allSatisfy({ evidence[$0].topics.contains(old.key) }),
                      evidence[choice.peak].visible.map({ $0 == old.key }) ?? true else { continue }
                let prior = shots[pages[old.peak].lead]
                guard prior.url != peakShot.url, let x = prior.subjects[old.key], let y = peakShot.subjects[old.key] else { continue }
                let changed = prior.action != nil && peakShot.action != nil && prior.action != peakShot.action
                guard changed || !Self.similar(x,y,threshold:0.65) else { continue }
                topic = old.key
                returnGap = gap
                break
            }
            let busy = peakShot.jointSubject != nil || events[peakShot.gridNumber]?.accent == true ||
                range.filter { !evidence[$0].wide }.count*2 >= range.count
            let rhythm:Episode.Rhythm
            if previousRhythm == .brisk || returnGap != nil { rhythm = .calm }
            else if busy || (options.depth >= 85 && previousRhythm == .calm) { rhythm = .brisk }
            else { rhythm = previousRhythm == .calm ? .flowing : .calm }
            previousRhythm = rhythm
            history.append(Memory(key:topic,peak:choice.peak))
            if history.count > 5 { history.removeFirst() }
            var total = range.reduce(0) { $0+evidence[$1].seconds }
            // Spend free camera moves on the episode's subject. Preserve
            // already directed paths and any explicit crops. A comparison
            // may bridge an action without restarting the approach.
            for j in range {
                let page = pages[j]
                guard page.cameraEligible, page.cameraCue == nil, page.matched[page.lead] == nil,
                      page.pageCrops[page.lead] == nil, !page.inspection else { continue }
                var candidate = page
                let returning = j > i && evidence[j-1].visible == topic && !evidence[j-1].wide
                let follows = j < choice.end && evidence[j+1].visible == topic && !evidence[j+1].wide
                candidate.cameraCue = j == i ? .establish : .rest
                if j == choice.peak || (returning && result[j-1].cameraCue != .pull) {
                    let shot = shots[page.lead]
                    let eligible = detailTopics(motifs(page.lead,options:options),shot:shot,policy:options.policy)
                    if !shot.standalone, closeRate != .fewer, options.policy.weight(.variation) > 0,
                       eligible.contains(where:{ $0.key == topic }) {
                        let sustain = returning && follows && !page.originalFrames.contains(page.lead)
                        candidate.cameraCue = sustain ? .sustain : returning ? .pull : .push
                        candidate.cameraTopic = topic
                    }
                }
                let change = readingTime(candidate,story:story)-evidence[j].seconds
                if total+change <= 30 {
                    result[j] = candidate
                    total += change
                }
            }
            // Adjust only the flexible base dwell. Camera, roll and dense
            // layout reading floors stay in force even in a brisk passage.
            let impact = evidence[choice.peak].impact
            if impact >= 70 { result[choice.peak].spotlight = impact }
            var timed = 0.0
            for j in range {
                let role:Episode.Role = j == i ? .opening : j == choice.end ? .release : j == choice.peak ? .peak : .development
                result[j].episode = Episode(rhythm:rhythm,returnGap:returnGap,topic:topic,role:role,
                                            step:j-i+1,count:range.count,seconds:0,extra:0,buildUp:impact >= 70 && j < choice.peak)
                timed += readingTime(result[j],story:story)
            }
            let room = max(0,30-timed)
            let pause = impact >= 70 ? 2.0 : rhythm == .calm ? 1.5 : rhythm == .brisk ? 0.35 : 0.75
            let extra = min(room,max(15-timed,pause))
            for j in range {
                result[j].episode?.seconds = min(30,max(15,timed+extra))
                if j == choice.peak { result[j].episode?.extra = extra }
            }
            i = choice.end+1
        }
        // Short scenes may have no episode. Allow one isolated local
        // maximum, never a second accent right next to a planned peak.
        if options.profile == .wow {
            for j in result.indices where result[j].episode == nil && evidence[j].impact >= 75 {
                let nearby = max(0,j-3)...min(result.count-1,j+3)
                guard !nearby.contains(where:{ k in
                    guard k != j else { return false }
                    if result[k].episode?.role == .peak || result[k].spotlight != nil { return true }
                    return result[k].episode == nil && evidence[k].impact > evidence[j].impact
                }) else { continue }
                result[j].spotlight = evidence[j].impact
            }
        }
        return result
    }
}
