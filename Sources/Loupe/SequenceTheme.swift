import Foundation
import LoupeCore

extension SequenceLabPlan {
    struct Theme {
        let span:ClosedRange<Int>
        let subject:String
        let companion:String?
        let peak:Int
    }

    // Local continuity comes from the same observations as the event map.
    // An action label alone cannot anchor a view. Supporting subjects must
    // recur beside the same anchor on more than one photograph.
    func theme(at i:Int, reach:Int, history:ClosedRange<Int>? = nil) -> Theme? {
        guard reach >= 3, !shots[i].standalone, !shots[i].subjects.isEmpty else { return nil }
        let lead = shots[i]
        let first = history?.lowerBound ?? max(0,i-reach/2)
        let last = history?.upperBound ?? min(shots.count-1,i+reach/2)
        func related(_ j:Int) -> Bool {
            let other = shots[j]
            if let a = lead.action, let b = other.action, a != b { return false }
            return other.gridNumber-lead.gridNumber == j-i &&
                other.url.deletingLastPathComponent() == lead.url.deletingLastPathComponent()
        }
        var lo = i, hi = i
        while lo > first && related(lo-1) { lo -= 1 }
        while hi < last && related(hi+1) { hi += 1 }
        guard hi > lo else { return nil }
        let span = lo...hi
        var main:String?
        var best = 0.0
        let locked = lead.interaction != nil ? lead.actionSubject :
            (lead.subjects[Self.portraitKey] != nil ? Self.portraitKey : nil)
        for key in lead.subjects.keys.sorted() where locked == nil || locked == key {
            let count = span.filter { shots[$0].subjects[key] != nil && !shots[$0].standalone }.count
            let score = Double(count)*(lead.attention[key] ?? 1)
            if count >= 2 && score > best { best = score; main = key }
        }
        guard let main else { return nil }
        var peak = i, high = -1.0, previous:CGRect?
        var evidence = [String:Double](), counts = [String:Int]()
        for id in span {
            let shot = shots[id]
            guard !shot.standalone, let box = shot.subjects[main], !box.isEmpty else { continue }
            let change = previous.map { hypot(box.midX-$0.midX,box.midY-$0.midY) +
                abs(box.width-$0.width)+abs(box.height-$0.height) } ?? 0
            // Use immutable evidence, even before the whole-set index finishes.
            let weight = change + shot.accentConfidence*0.35
            if weight > high { peak = id; high = weight }
            previous = box
            guard reach >= 5 else { continue }
            let vicinity = box.insetBy(dx:-box.width*0.25,dy:-box.height*0.25)
            for (key,part) in shot.subjects where key != main && !part.isEmpty {
                guard vicinity.contains(CGPoint(x:part.midX,y:part.midY)),
                      !Self.similar(part,box,threshold:0.65), part.width*part.height < box.width*box.height,
                      shot.legibilityLoss(part) < 0.30 else { continue }
                counts[key,default:0] += 1
                evidence[key,default:0] += shot.attention[key] ?? 1
            }
        }
        var companion:String?
        best = 0
        for key in counts.keys.sorted() where (counts[key] ?? 0) >= 2 {
            if let value = evidence[key], value > best { best = value; companion = key }
        }
        return Theme(span:span,subject:main,companion:companion,peak:peak)
    }

    // Order existing inspections only. A larger window adds evidence and
    // changes emphasis, never the number of cuts or the user's zoom.
    func develop(_ steps:inout [Beat], theme:Theme, detail:ContextSettings.Detail) {
        guard allowsCloseUps, !steps.isEmpty else { return }
        for j in steps.indices {
            steps[j].theme = theme.subject
            if detail.explores { steps[j].companion = theme.companion }
        }
        guard detail.explores else { return }
        func rank(_ beat:Beat) -> Int {
            var score = 0
            for key in beat.panels.dropFirst() {
                let id = Self.source(key)
                guard theme.span.contains(id) else { continue }
                let shot = shots[id], pick = beat.choices[id] ?? 0
                guard let target = beat.matched[key] ?? (shot.lenses.indices.contains(pick) ? shot.lenses[pick] : nil) else { continue }
                let value:Int
                if let main = shot.subjects[theme.subject], Self.similar(main,target,threshold:0.68) {
                    value = 2
                } else if let secondary = theme.companion, let other = shot.subjects[secondary],
                          Self.similar(other,target,threshold:0.68) {
                    value = 3
                } else { value = 1 }
                score = max(score,value + (id == theme.peak && value > 1 ? 1 : 0))
            }
            return score
        }
        var first = 0
        while first < steps.count {
            var end = first
            while end < steps.count && steps[end].inspection && steps[end].cut == nil &&
                  steps[end].layout == .standard && steps[end].lead == steps[first].lead { end += 1 }
            if end-first > 1 {
                let order = (first..<end).map { (rank(steps[$0]),$0) }.sorted { $0 < $1 }
                // Start on the main relationship. Return to it after a
                // contrasting detail instead of front-loading every close-up.
                var indices = order.map { $0.1 }
                if let opening = order.firstIndex(where:{ $0.0 == 2 }) {
                    let id = indices.remove(at:opening)
                    indices.insert(id,at:0)
                }
                steps.replaceSubrange(first..<end,with:indices.map { steps[$0] })
            }
            first = max(first+1,end)
        }
    }
}
