import Foundation

extension SequenceLabPlan {
    enum PhraseRole:String,Sendable {
        case rhyme = "Rhyme", answer = "Response", variation = "Variation"
        case double = "Double rhyme", echo = "Reprise", rest = "Resolution"
    }

    // Finish already selected shots. No extra sources, new beats or changes
    // to story order. The next visit reads the very same frozen crops.
    func directRhymes(_ beats:inout [Beat],story:Bool,detail:ContextSettings.Detail) {
        guard detail.explores, mix != .profile, allowsCloseUps,
              let screen = screenPixels, screen.width > screen.height, screen.height > 0 else { return }
        struct Insert {
            let id:Int
            let key:String
            let target:CGRect
        }
        func insert(_ beat:Beat) -> Insert? {
            guard beat.inspection, beat.layout == .standard, !beat.columns, !beat.replay,
                  beat.panels.count == 2, beat.panels.first == beat.lead,
                  beat.cut == nil, beat.nativeCell == nil, !beat.settled,
                  beat.destination == nil, beat.cameraTarget == nil, beat.matched[beat.lead] == nil else { return nil }
            let token = beat.panels[1]
            guard token != beat.lead else { return nil }
            let id = Self.source(token), shot = shots[id]
            let index = beat.choices[id] ?? 0
            guard let target = beat.matched[token] ?? (shot.lenses.indices.contains(index) ? shot.lenses[index] : nil),
                  let key = themeKey(target,shot:shot), shot.subjects[key] == target else { return nil }
            return Insert(id:id,key:key,target:target)
        }
        func changed(_ a:Insert,_ b:Insert) -> Bool {
            guard a.id != b.id, a.key == b.key, !Self.similar(a.target,b.target,threshold:0.72) else { return false }
            let first = ViewPrint(a.id,shot:shots[a.id],crop:a.target,theme:a.key)
            return !first.repeats(ViewPrint(b.id,shot:shots[b.id],crop:b.target,theme:b.key))
        }
        var start = 0, lastPair = -5, lastEcho = -10
        var previous:Insert?
        var history = [(index:Int,insert:Insert)]()
        for k in beats.indices {
            if Task.isCancelled { return }
            let beat = beats[k], lead = beat.lead, shot = shots[lead]
            if k > 0 {
                let prior = beats[k-1], other = shots[prior.lead]
                if (story && prior.chapter != beat.chapter) || prior.replay || beat.replay ||
                    events[shot.gridNumber]?.scene != events[other.gridNumber]?.scene ||
                    shot.url.deletingLastPathComponent() != other.url.deletingLastPathComponent() {
                    start = k
                    history.removeAll(keepingCapacity:true)
                    previous = nil
                }
            }
            let current = insert(beat)
            defer { previous = current }
            guard let current else {
                guard k > start else { continue }
                let prior = beats[k-1]
                if prior.isCollection || (prior.phraseRole != nil && prior.phraseRole != .rest),
                   beat.panels == [lead], beat.overview, !beat.replay, beat.cut == nil,
                   beat.destination == nil, beat.nativeCell == nil, !beat.inspection,
                   beat.matched.isEmpty, beat.cameraTarget == nil {
                    beats[k].settled = true
                    beats[k].phraseRole = .rest
                }
                continue
            }
            history.removeAll { k-$0.index > (detail == .study ? 10 : 6) }
            defer { history.append((k,current)) }
            if let a = previous, k-lastPair >= 4, beats[k-1].lead == lead, beats[k-1].phraseRole == nil {
                let rhyme = changed(a,current)
                let related = a.key != current.key && ((shot.actionSubject == a.key && (shots[current.id].faces.contains(current.target) || shots[current.id].interaction == current.target)) ||
                    beats[k-1].companion == current.key || beat.companion == a.key)
                if rhyme || (related && !Self.similar(a.target,current.target,threshold:0.6)) {
                    let share = beats[k-1].leadShare
                    let slots = SequenceLab.slots(count:2,size:screen,share:share,fraction:1,nested:false)
                    if let wide = shot.wideCrop(in:slots[0].size,zoom:zoom), wide.width*wide.height <= 1.25,
                       let first = studyView(a.id,key:a.key,cell:slots[1].size),
                       let second = studyView(current.id,key:current.key,cell:slots[1].size) {
                        let x = first.target.height/first.crop.height, y = second.target.height/second.crop.height
                        guard !rhyme || min(x,y) >= 0.7*max(x,y) else { continue }
                        for (index,view,subject) in [(k-1,first,a.key),(k,second,current.key)] {
                            let token = beats[index].panels[1]
                            beats[index].leadShare = share
                            beats[index].pageCrops = [lead:wide,token:view.crop]
                            beats[index].detailCeilings[token] = view.ceiling
                            beats[index].matched[token] = view.target
                            beats[index].theme = subject
                            beats[index].companion = nil
                            beats[index].phraseRole = index == k-1 ? .variation : rhyme ? .rhyme : .answer
                        }
                        lastPair = k
                        continue
                    }
                }
            }
            // Accentuate a returning motif only after a different subject.
            if k-lastEcho >= 7, k-lastPair >= 3,
               let last = history.last(where:{ $0.insert.key == current.key }), k-last.index >= 3,
               history.contains(where:{ $0.index > last.index && $0.insert.key != current.key }),
               changed(last.insert,current), shots[current.id].legibilityLoss(current.target) < 0.3 {
                beats[k].phraseRole = .echo
                beats[k].theme = current.key
                beats[k].companion = nil
                lastEcho = k
            }
        }
    }
}
