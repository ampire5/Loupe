import Foundation

/// An immutable copy of the current episode, including its screen, quality
/// guards and cached evidence. Drafts never alter the playing canvas.
struct DirectorReview:Sendable {
    var plan:SequenceLabPlan
    let stages:[String]
    let limit:Int
    let replay:Int?
    let anchors:Range<Int>?
    let cold:Set<Int>
    struct Result:Sendable {
        var summary:String
        var changes:[String]
        var photos:[String]
        var counts:[String]
    }
    private func draft(_ settings:ContextSettings) -> SequenceLabPlan {
        var p = plan
        p.zoomGuard.level = settings.artifactLimit ?? .normal
        p.zoomGuard.ceiling = settings.zoomCeiling ?? .automatic
        p.direction = settings.activeDirection
        p.direction?.compare = false
        p.plannedHold = settings.hold
        p.mix = settings.mix
        p.accent = settings.accent
        p.closeRate = settings.closeRate
        p.nativeRate = settings.nativeRate
        return p
    }
    @concurrent func render(_ settings:ContextSettings) async throws -> [SequenceLabPlan.Beat] {
        let p = draft(settings)
        if let anchors {
            let script = try await p.windowScript(anchors:anchors,width:settings.width,limit:limit,
                                                  detail:settings.planningDetail,coldAnchors:cold)
            return script.keys.sorted().flatMap { script[$0] ?? [] }
        }
        return p.timeline(stages:stages,limit:limit,detail:settings.planningDetail,replayWidth:replay)
    }
    @concurrent func compare(_ old:[SequenceLabPlan.Beat],_ settings:ContextSettings) async throws -> Result {
        let new = try await render(settings)
        try Task.checkCancellation()
        typealias Page = SequenceLabPlan.Beat
        let a = Dictionary(grouping:old,by:\.lead), b = Dictionary(grouping:new,by:\.lead)
        func label(_ pages:[Page]) -> String {
            pages.prefix(5).map { p in
                let ids = p.panels.map { String(plan.shots[SequenceLabPlan.source($0)].gridNumber) }.joined(separator:"+")
                return ids + " " + p.layout.rawValue + (p.mirrorSides ? " ↔" : "") + (p.phrase.map { " · "+$0.kind.rawValue } ?? "")
            }.joined(separator:"   /   ")
        }
        let ledger = draft(settings).attentionLedger(new,story:anchors == nil,hold:settings.hold)
        var changes = [String](), photos = [String]()
        var motionOnly = 0
        var uses = [Int:[Int]](), solos = [Int:Int](), partners = [Int:Set<Set<Int>>]()
        for (n,page) in new.enumerated() {
            for id in page.sourceSet {
                uses[id,default:[]].append(n+1)
                if page.panels.count == 1 { solos[id,default:0] += 1 }
                else if page.sourceSet.count > 1 { partners[id,default:[]].insert(page.sourceSet) }
            }
        }
        for id in plan.shots.indices {
            try Task.checkCancellation()
            let shot = plan.shots[id], previous = a[id] ?? [], next = b[id] ?? []
            let sameContent = previous.elementsEqual(next,by:{
                SequenceLabPlan.sameView($0,$1) && $0.mirrorSides == $1.mirrorSides
            })
            if sameContent && !previous.elementsEqual(next,by:{ $0.phrase == $1.phrase }) {
                motionOnly += 1
                changes.append("#\(shot.gridNumber)   ·   transition only    \(label(previous))   →   \(label(next))")
            } else if !sameContent {
                let before = label(previous), after = label(next)
                changes.append("#\(shot.gridNumber)    \(before)   →   \(after)" + (before == after ? "   · crop" : ""))
            }
            guard uses[id] != nil || !previous.isEmpty else { continue }
            let steps = uses[id] ?? []
            let numbers = steps.prefix(16).map(String.init).joined(separator:", ")
            let attention = ledger[id] ?? SequenceLabPlan.PhotoCoverage()
            let time = String(format:"%.1f",attention.screenSeconds)
            let credit = String(format:"%.2f",attention.equivalentViews)
            photos.append("#\(shot.gridNumber)   \(shot.closeSubjects.isEmpty ? "—" : "close")   ·   \(attention.crops.count) distinct views   ·   \(credit) full-screen equivalents   ·   \(attention.holds) held   ·   \(attention.returns) returns   ·   \(time) screen s   ·   \(steps.count) steps   ·   \(solos[id] ?? 0) solo   ·   \(partners[id]?.count ?? 0) combinations   ·   steps \(numbers)")
        }
        func frequencies(_ pages:[Page]) -> [String:[Int]] {
            var values = [String:[Int]]()
            for (n,page) in pages.enumerated() {
                for key in Set([page.theme,page.companion].compactMap({$0})) { values[key,default:[]].append(n+1) }
                if let phrase = page.phrase, phrase.stage == 1 {
                    values["Phrase · "+phrase.kind.rawValue,default:[]].append(n+1)
                }
                if page.theme != nil || page.inspection || page.panels.count > 1 {
                    values["Edit · "+page.directorStyle.rawValue,default:[]].append(n+1)
                }
            }
            return values
        }
        let x = frequencies(old), y = frequencies(new)
        let counts = Set(x.keys).union(y.keys).sorted().map { key in
            let l = x[key] ?? [], r = y[key] ?? []
            return "\(key)    \(l.count) → \(r.count)    ·    first step   \(l.first.map(String.init) ?? "–") → \(r.first.map(String.init) ?? "–")"
        }
        let cached = plan.shots.filter { $0.visual != nil }.count
        let summary = "\(old.count) → \(new.count) steps    ·    \(changes.count-motionOnly) changed photos    ·    \(motionOnly) transition only    ·    \(solos.count)/\(uses.count) shown solo    ·    \(cached) analysed"
        return Result(summary:summary,changes:changes,photos:photos,counts:counts)
    }
}
