import Foundation
import Testing
import LoupeRender
@testable import Loupe

extension ContextReplayTests {
    // A local catalog can change. Keep this comparison independent of file
    // names, detector vocabulary and timeline indices.
    func auditCoverage(_ plan:SequenceLabPlan, pages:[SequenceLabPlan.Beat], set:Int, story:Bool, depth:Int) {
        typealias Plan = SequenceLabPlan
        let screen = plan.screenPixels ?? plan.viewport
        let unit = CGRect(x:0,y:0,width:1,height:1)
        var views = [Int:[CGRect]](), recent = [Int:[(Int,CGRect,CGRect)]]()
        var repeatedDetails = 0, adjacentDetails = 0
        var causes = [String:Int]()
        var repeats = 0, returns = 0, paired = 0, details = 0
        let trace = ProcessInfo.processInfo.environment["LOUPE_TRACE_VIEWS"] != nil
        if depth == 100, trace {
            let plain = pages.map { page in var copy = page; copy.phrase = nil; return copy }
            let baseline = plan.phrases(plain,story:story,rememberMotion:false)
            let replay = plan.phrases(plain,story:story)
            #expect(replay == pages)
            for (tag,sequence) in [("before",baseline),("after",replay)] {
                let starts = sequence.compactMap(\.phrase).filter { $0.stage == 1 }
                let loud = starts.filter { $0.kind == .cascade || ($0.kind == .roll && !$0.film) }
                print("RHYTHM",set,story ? "story" : "window",tag,starts.count,loud.count)
            }
        }
        if trace {
            let cues:[Plan.CameraCue] = [.establish,.detail,.approach,.withdraw,.push,.sustain,.pull,.rest]
            let counts = cues.map { cue in pages.filter { $0.cameraCue == cue }.count }
            var projected = 0
            for page in pages where page.cameraTopic != nil && page.cameraCue != .rest {
                let shot = plan.shots[page.lead]
                guard let size = shot.nativeSize else { continue }
                let fit = min(screen.width/size.width,screen.height/size.height)
                let w = screen.width/(fit*size.width), h = screen.height/(fit*size.height)
                let full = CGRect(x:(1-w)/2,y:(1-h)/2,width:w,height:h)
                if let route = plan.cameraRoute(page,from:full,pixels:screen,image:size,motion:.explore,nativeLoss:{ _ in nil }) {
                    projected += 1
                    #expect(route.crop(at:1) == route.focus)
                    if page.cameraCue == .pull { #expect(route.focus == full) }
                }
            }
            print("CAMERA",set,story ? "story" : "window",depth,pages.count,counts,projected)
        }
        if plan.direction?.profile == .wow {
            let stars = pages.filter { $0.spotlight != nil }
            print("WOW",set,story ? "story" : "window",depth,pages.count,stars.count,
                  stars.filter { $0.episode != nil }.count,stars.filter { $0.cameraCue == .approach }.count,
                  Int((stars.reduce(0.0) { $0+($1.episode?.extra ?? 0.85) }*100).rounded()))
            #expect(stars.allSatisfy { !$0.replay && ($0.episode == nil || $0.episode?.role == .peak) })
        }
        let openings = pages.indices.filter { pages[$0].episode?.step == 1 }
        let episodes = openings.compactMap { pages[$0].episode }
        let links = pages.compactMap { $0.phrase?.continuity }
        print("CONTINUITY",set,story ? "story" : "window",depth,
              episodes.filter { $0.returnGap != nil }.count,
              episodes.filter { $0.rhythm == .calm }.count,
              episodes.filter { $0.rhythm == .flowing }.count,
              episodes.filter { $0.rhythm == .brisk }.count,
              links.count,links.filter { $0 != "Screen position" }.count)
        var coveredSteps = 0
        for start in openings {
            guard let episode = pages[start].episode else { continue }
            let span = pages[start...].prefix(episode.count)
            coveredSteps += span.count
            #expect(span.last?.episode?.role == .release)
            #expect(span.filter { $0.episode?.role == .peak }.count == 1)
            #expect(span.allSatisfy { $0.episode?.topic == episode.topic })
            #expect((15...30).contains(episode.seconds))
            let seconds = span.reduce(0.0) { $0+plan.readingTime($1,story:story) }
            #expect(abs(seconds-episode.seconds) < 0.001)
        }
        print("EPISODES",set,story ? "story" : "window",depth,openings.count,coveredSteps,pages.count,
              openings.map { Int((100*pages[$0].episode!.seconds).rounded()) })
        let ledger = plan.attentionLedger(pages,story:story)
        let total = ledger.values.reduce(0.0) { $0+$1.screenSeconds }
        let nominal = pages.reduce(0.0) { $0+plan.readingTime($1,story:story) }
        #expect(abs(total-nominal) < 0.001)
        print("ATTENTION",set,story ? "story" : "window",depth,Int(total.rounded()),
              ledger.values.reduce(0) { $0+$1.holds }, ledger.values.reduce(0) { $0+$1.returns })
        for (step,page) in pages.enumerated() {
            if let phrase = page.phrase {
                #expect(step > 0 && pages[step-1].panels == phrase.before)
                #expect(phrase.after == page.panels)
                #expect(phrase.before.count+phrase.after.count <= 8 || page.canRollFilm(from:pages[step-1]))
                func tiles(_ beat:Plan.Beat) -> [MontageTile] {
                    plan.visits(beat,screen:screen,story:story).map {
                        let r = $0.slot
                        return MontageTile(rect:CGRect(x:r.minX,y:screen.height-r.maxY,width:r.width,height:r.height),source:$0.crop)
                    }
                }
                let from = tiles(pages[step-1]), to = tiles(page)
                for t in [0.01,0.25,0.5,0.75,0.99] {
                    let layers = phrase.layers(from,to,at:t)
                    #expect((1...8).contains(layers.count))
                    #expect(layers.allSatisfy { !$0.tile.rect.isEmpty && !$0.tile.source.isEmpty && $0.tile.source.midX.isFinite })
                    let covered = (0..<7).allSatisfy { x in
                        (0..<5).allSatisfy { y in
                            let pt = CGPoint(x:(Double(x)+0.5)*screen.width/7,y:(Double(y)+0.5)*screen.height/5)
                            return layers.contains { $0.tile.rect.contains(pt) }
                        }
                    }
                    #expect(covered, "Uncovered area in \(phrase.label), step \(step), fraction \(t)")
                }
                print("PHRASE",set,story ? "story" : "window",depth,step+1,phrase.kind.rawValue.replacingOccurrences(of:" ",with:"_"),phrase.stage,phrase.length,phrase.held,phrase.gap,page.layout.rawValue)
            }
            var geometry = [String]()
            let slots = plan.planningSlots(page,screen:screen,story:story)
            #expect(slots.count == page.panels.count)
            for (j,key) in page.panels.enumerated() where slots.indices.contains(j) {
                let id = Plan.source(key), shot = plan.shots[id], slot = slots[j]
                let index = page.choices[id] ?? 0
                let inferred = page.inspection && j > 0 && shot.lenses.indices.contains(index)
                let target = page.matched[key] ?? (inferred ? shot.lenses[index] : nil)
                var crop = unit
                if !page.originalFrames.contains(key) {
                    if let target, target == shot.jointSubject { paired += 1 }
                    crop = page.pageCrops[key] ?? target.map {
                        shot.detailCrop($0,in:slot.size,zoom:page.detailCeilings[key] ?? plan.zoom)
                    } ?? unit
                    if let size = shot.nativeSize {
                        crop = plan.zoomGuard.adjusted(crop,image:size,pixels:slot.size,
                            loss:target.flatMap { shot.zoomLoss($0,native:nil) } ?? 0,target:target)
                    }
                }
                let visible = crop.intersection(unit)
                #expect(!visible.isEmpty && visible.width.isFinite && visible.height.isFinite)
                if !Plan.similar(visible,unit,threshold:0.75) { details += 1 }
                if trace {
                    let actual = CGRect(x:slot.minX/screen.width,y:slot.minY/screen.height,
                                        width:slot.width/screen.width,height:slot.height/screen.height)
                    let fractions = [actual,visible].flatMap { [$0.minX,$0.minY,$0.width,$0.height] }
                    geometry.append(String(id+1)+"/"+fractions.map { String(Int(($0*1000).rounded())) }.joined(separator:","))
                }
                let prior = recent[id] ?? []
                if let match = prior.last(where:{ old in
                    let common = old.1.intersection(slot)
                    return step-old.0 <= 5 && !common.isEmpty &&
                        common.width*common.height > 0.8*max(slot.width*slot.height,old.1.width*old.1.height)
                        && Plan.similar(visible,old.2,threshold:0.87)
                }) {
                    repeats += 1
                    if !Plan.similar(visible,unit,threshold:0.75) {
                        repeatedDetails += 1
                        if match.0 == step-1 {
                            adjacentDetails += 1
                            let role = page.cut != nil ? "cut" : page.settled ? "hold" :
                                page.destination != nil ? "move" : page.isCollection ? "series" :
                                j == 0 ? "lead" : page.inspection ? "insert" : "support"
                            causes[role,default:0] += 1
                        }
                    }
                }
                if !views[id,default:[]].contains(where:{ Plan.similar(visible,$0,threshold:0.75) }) {
                    if let last = prior.last, step-last.0 > 1 { returns += 1 }
                    views[id,default:[]].append(visible)
                }
                recent[id] = Array(prior.suffix(5)) + [(step,slot,visible)]
            }
            if trace {
                // Only fixed diagnostic labels, no private detector vocabulary.
                let reason = [page.framingScore?.summary,page.skippedDetail.map { "Skipped · "+$0 }]
                    .compactMap { $0 }.joined(separator:" / ")
                print("SHOT",set,story ? "story" : "window",depth,step+1,
                      Int(1000*plan.readingTime(page,story:story)),page.quietStep ? 1 : 0,
                      page.spotlight ?? 0,page.episode?.role.rawValue ?? "-",page.layout.rawValue)
                print("VIEW",set,story ? "story" : "window",depth,page.lead+1,step+1,
                      page.directorStyle.rawValue,geometry.joined(separator:"|"),reason.isEmpty ? "Draft" : reason)
            }
        }
        let leads = Set(pages.map(\.lead))
        #expect(leads.count == plan.shots.count)
        let counts = views.values.map(\.count)
        let cuts = pages.filter { $0.cut != nil }.count
        if depth == 100 {
            for k in causes.keys.sorted() { print("ADJACENT",set,story ? "story" : "window",k,causes[k] ?? 0) }
        }
        print("REPEATS",set,story ? "story" : "window",depth,repeats-repeatedDetails,repeatedDetails,adjacentDetails)
        print("DEPTH",set,story ? "story" : "window",depth,leads.count,pages.count,counts.reduce(0,+),
              counts.filter { $0 >= 2 }.count,details,returns,repeats,paired,cuts)
    }
}
