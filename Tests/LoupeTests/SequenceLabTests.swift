import Foundation
@testable import LoupeCore
import LoupeRender
import Testing
@testable import Loupe

struct SequenceLabTests {
    private func plan(_ tags: [[String]]) -> SequenceLabPlan {
        .init(shots: tags.enumerated().map { i, tags in
            .init(url: URL(fileURLWithPath: "/\(i).jpg"), tags: tags, focus: nil, pace: 1)
        })
    }

    @MainActor @Test func independentPreviewUsesFreeSlotWhileFlightIsBlocked() async throws {
        let pool = DecodePool(slots:2,reserved:1)
        let release = DispatchSemaphore(value:0)
        defer { release.signal() }
        let (started,signal) = AsyncStream<Void>.makeStream()
        let flight = Task {
            try await pool.run(forCurrent:false,rank:0) {
                signal.yield()
                signal.finish()
                return release.wait(timeout:.now()+5) == .success
            }
        }
        for await _ in started { break }
        var loads = [Int]()
        await SequenceLab.loadPanels(missing:[0,1],incoming:[(0,flight)]) { ids in
            loads += ids
            for id in ids {
                try? await pool.run(forCurrent:true,rank:0) {
                    if id == 1 { release.signal() }
                }
            }
        } join: { _, task in
            let overlapped = try? await task.value
            #expect(overlapped == true)
            return overlapped == true
        }
        #expect(loads == [1])
    }

    @MainActor @Test func fullLayoutNeverReservesAPreviewTwice() async {
        // Eight distinct sources and two retained reversals. Charge every
        // outstanding preview as a square at the maximum navigation edge.
        let urls = (0..<10).map { URL(fileURLWithPath:"/\($0).jpg") }
        let area = 1920 * 1920
        for a in 0..<7 {
            for b in (a+1)..<8 {
                var reservations = [urls[8],urls[9],urls[a],urls[b]]
                await SequenceLab.loadPanels(missing:Array(0..<8),incoming:[(a,urls[a]),(b,urls[b])]) { ids in
                    reservations += ids.map { urls[$0] }
                    #expect(reservations.count * area <= 10 * area)
                } join: { id,url in
                    #expect(url == urls[id])
                    return true
                }
                #expect(reservations.count == urls.count)
                #expect(Set(reservations) == Set(urls))
            }
        }
    }

    @MainActor @Test func onlyMissingFailedFlightsNeedAnotherPreview() async {
        var batches = [[Int]]()
        await SequenceLab.loadPanels(missing:[0,1,2],incoming:[(0,true),(1,false),(3,false)]) { ids in
            batches.append(ids)
        } join: { _, available in available }
        #expect(batches == [[2],[1]])
    }

    @Test func pacedStepsSkipTheScanDelayOnlyForSustainedNavigation() {
        #expect(!SequenceLab.pacedInterval(0.060))
        #expect(SequenceLab.pacedInterval(0.700))
        #expect(SequenceLab.pacedInterval(1))
        #expect(!SequenceLab.pacedInterval(2.4))
    }

    @Test func compactCellsUseTheFullProjectedResolution() {
        let screen = CGSize(width:6144,height:3456)
        #expect(SequenceLab.smallPanel(CGSize(width:2048,height:3456),screen:screen))
        #expect(!SequenceLab.smallPanel(CGSize(width:2049,height:3456),screen:screen))
        #expect(!SequenceLab.smallPanel(.zero,screen:screen))
        let rect = CGRect(x:0,y:0,width:1200,height:800)
        let full = CGRect(x:0,y:0,width:1,height:1)
        let detail = CGRect(x:0,y:0,width:0.25,height:0.25)
        #expect(SequenceLab.cellDemand(rect:rect,crop:full,end:full,native:nil) == 1200)
        #expect(SequenceLab.cellDemand(rect:rect,crop:full,end:detail,native:nil) == 4800)
        #expect(SequenceLab.refinementEdge(1200.1,compactOnly:true,native:nil) == 1201)
        #expect(SequenceLab.refinementEdge(1200.1,compactOnly:false,native:nil) == 1920)
        #expect(SequenceLab.refinementEdge(4800,compactOnly:true,native:nil) == 4800)
    }

    @Test func compactForecastDefersOnlyDistantEnlargements() {
        var cell = SequenceLab.PanelProjection(edge:1200,small:true)
        var lead = SequenceLab.PanelProjection(edge:3456,small:false)
        let enlarged = SequenceLab.PanelProjection(edge:6144,small:false)
        cell.include(enlarged,stepsAhead:3)
        #expect(cell.edge == 1200)
        cell.include(enlarged,stepsAhead:2)
        #expect(cell.edge == 6144)
        lead.include(enlarged,stepsAhead:3)
        #expect(lead.edge == 6144)
    }

    @Test func cellReadinessUsesBackingPixelsAndTheTightestCrop() {
        let rect = CGRect(x:0,y:0,width:2048,height:3456)
        let crop = CGRect(x:0,y:0,width:0.5,height:1)
        let end = CGRect(x:0,y:0,width:0.4,height:0.6)
        #expect(SequenceLab.cellDemand(rect:rect,crop:crop,end:crop,native:nil) == 4096)
        #expect(SequenceLab.cellDemand(rect:rect,crop:crop,end:end,native:nil) == 5760)
        #expect(SequenceLab.cellDemand(rect:rect,crop:crop,end:end,native:CGSize(width:1800,height:1200)) == 1800)
    }

    @Test func storyPrefetchCoversProtectedFillWithoutForcingAnOversizedCrop() {
        let cell = CGSize(width:3992,height:3456)
        #expect(SequenceLab.storyLeadEdge(cell:cell,aspect:4.0/3,zoom:2) == 4608)
        #expect(SequenceLab.storyLeadEdge(cell:cell,aspect:4.0/3,zoom:1) == 3992)
        #expect(SequenceLab.storyLeadEdge(cell:cell,aspect:2,zoom:2) == 3992)
        #expect(SequenceLab.storyLeadEdge(cell:CGSize(width:3000,height:3600),aspect:0.75,zoom:2) == 4000)
    }

    @Test func metadataReadsStayLocalAndClampAtEitherEnd() {
        #expect(SequenceLabPlan.neighborhood(anchor:0,count:10000,radius:5) == 0..<6)
        #expect(SequenceLabPlan.neighborhood(anchor:9999,count:10000,radius:5) == 9994..<10000)
        #expect(SequenceLabPlan.neighborhood(anchor:400,count:10000,radius:7) == 393..<408)
    }

    @Test func windowClampsToGridAndRestoresTheSamePanelsOnReturn() {
        let plan = plan(Array(repeating: ["cat"], count: 9))
        let windows = (0..<9).map { plan.window($0, size: 5, limit: 3) }
        #expect(windows.map(\.lead) == Array(0..<9))
        #expect(windows.first?.panels == [0,1,2])
        #expect(windows.last?.panels == [8,7,6])
        #expect(plan.window(3, size: 5, limit: 3).panels == windows[3].panels)
        #expect(plan.window(5, size: 3, limit: 5).panels.count == 3)
        #expect(plan.window(5, size: 7, limit: 5).panels.count == 5)
    }

    @Test func passageUsesMoreStopsWithoutAdvancingTheAnchor() {
        let source = plan(Array(repeating: ["cat"], count: 11))
        for (size,count) in [(3,1),(5,2),(7,2),(11,2)] {
            let passage = source.passage(5, size: size, limit: 0)
            #expect(passage.count == count)
            #expect(passage.allSatisfy { $0.lead == 5 && $0.panels.first == 5 })
            #expect(Set(passage.map(\.panels)).count == count)
            #expect(passage.allSatisfy { $0.panels.allSatisfy { abs($0 - 5) <= size/2 } })
        }
    }

    @Test func detailSharesItsSourceWithTheLeadAndRespectsTheLimit() {
        var shots = plan(Array(repeating: ["cat"], count: 7)).shots
        shots[0] = .init(url: shots[0].url, tags: ["cat"],
                         focus: CGRect(x:0.3,y:0.2,width:0.15,height:0.15), pace:1)
        let source = SequenceLabPlan(shots: shots)
        let pair = source.passage(0,size:7,limit:0)[1].panels
        #expect(pair.count == 3)
        #expect(pair.map(SequenceLabPlan.source) == [0,2,0])
        #expect(source.passage(0,size:7,limit:2).allSatisfy { $0.panels.count <= 2 })
    }

    @Test func outgoingMatchCanChangeMiddleCropAndAMissingShotBreaksTheLink() {
        let left = CGRect(x:0.1,y:0.4,width:0.1,height:0.1)
        let right = CGRect(x:0.8,y:0.4,width:0.1,height:0.1)
        let center = CGRect(x:0.45,y:0.4,width:0.1,height:0.1)
        let a = SequenceDirector.Shot(targets:[center],motif:"cat")
        let b = SequenceDirector.Shot(targets:[left,right],motif:"cat")
        let c = SequenceDirector.Shot(targets:[right],motif:"cat")
        #expect(SequenceDirector.route([a,b]) == [0,0])
        #expect(SequenceDirector.route([a,b,c]) == [0,1,0])
        #expect(SequenceDirector.route([a,b,.init(targets:[],motif:""),c]) == [0,0,0,0])
    }

    @MainActor @Test func growingStripCoversDrawableWithoutOverlaps() {
        let size = CGSize(width:1200,height:800)
        for count in 2...5 {
            for fraction in [0.0,0.1,0.5,0.9,1.0] {
                let slots = SequenceLab.slots(count:count,size:size,share:SequenceLabPlan.share(count),fraction:fraction,nested:true)
                if fraction == 0 {
                    let old = SequenceLab.slots(count:count-1,size:size,share:SequenceLabPlan.share(count-1),fraction:1,nested:true)
                    #expect(Array(slots.dropFirst()) == old)
                }
                let area = slots.reduce(0.0) { $0 + $1.width * $1.height }
                #expect(abs(area-size.width*size.height) < 0.01)
                for (i,r) in slots.enumerated() {
                    for other in slots.prefix(i) {
                        let overlap = r.intersection(other)
                        #expect(overlap.isNull || overlap.width*overlap.height < 0.01)
                    }
                }
            }
        }
    }

    @Test func chaptersKeepLocalOrderAndCrossNoBoundaries() {
        let plan = plan([["cat"], ["dog"], ["cat","dog"], [], ["dog"]])
        let scenes = plan.compilation(stages: [], limit: 0)
        #expect(scenes.map(\.lead) == [0,1,2,3,4])
        let filtered = plan.compilation(stages:["dog","cat"],limit:0)
        #expect(filtered.map(\.lead) == [0,1,2,4])
        let multiple = SequenceLabPlan(shots:plan.shots.enumerated().map { i,s in
            .init(url:URL(fileURLWithPath:"/set-\(i/2)/\(i).jpg"),tags:s.tags,focus:nil,pace:1)
        })
        let compilation = multiple.compilation(stages: ["dog","cat","dog"], limit: 6)
        #expect(compilation.map(\.lead) == [1,2,4,0])
        #expect(compilation.last?.panels == [0])
        #expect(plan.compilation(stages: ["ball"], limit: 0).isEmpty)
    }

    @Test func pairedDetailsCoverEachDistinctTargetOnceAcrossTwoAnchors() {
        let left = CGRect(x:0.1,y:0.3,width:0.1,height:0.1)
        let right = left.offsetBy(dx:0.6,dy:0)
        let source = SequenceLabPlan(shots:(1...5).map {
            .init(url:URL(fileURLWithPath:"/\($0).jpg"),tags:["cat"],focus:left,pace:1,
                  alternatives:[left.offsetBy(dx:0.01,dy:0),right],gridNumber:$0)
        })
        let beats = [0,1].flatMap { source.passage($0,size:5,limit:0,detail:.detailed) }.filter(\.inspection)
        #expect(beats.count == 2)
        for id in 0...1 {
            #expect(beats.allSatisfy { $0.panels.dropFirst().map(SequenceLabPlan.source).contains(id) })
            #expect(Set(beats.compactMap { $0.choices[id] }) == [0,2])
        }
        #expect(source.passage(0,size:5,limit:0,detail:.quick).count == 1)
        #expect(source.passage(0,size:5,limit:2,detail:.detailed).allSatisfy { $0.panels.count <= 2 })
        let edit = source.compilation(stages:[],limit:0,detail:.detailed)
        #expect(edit.filter { !$0.inspection }.map(\.lead) == Array(0..<5))
        #expect(edit.last?.panels == [4])
        #expect(edit.filter(\.inspection).flatMap { $0.panels.dropFirst() }.count == 10)
    }

    @Test func missingSubjectsAddNoArtificialInspections() {
        let source = plan(Array(repeating:[],count:7))
        #expect(source.passage(2,size:7,limit:0,detail:.detailed).count == 2)
        #expect(ContextReadout(numbers:[3,7]).title == "2 photos · 3, 7")
    }

    @Test func standaloneShotBridgesNeighborsAndKeepsAnIntactView() {
        var shots = plan(Array(repeating:["cat"],count:7)).shots
        shots[3].standalone = true
        let source = SequenceLabPlan(shots:shots)
        for level in ContextSettings.Detail.allCases {
            let steps = source.passage(3,size:5,limit:0,detail:level)
            #expect(steps.map(\.panels) == (level == .quick ? [[3,2]] : [[3,2],[3]]))
            let following = source.passage(4,size:5,limit:0,detail:level)
            #expect(following.first?.panels.contains(3) == true)
            let scenes = source.compilation(stages:[],limit:0,detail:level)
            #expect(scenes.filter { $0.panels.contains(3) }.map(\.panels) == [[3]])
        }
    }

    @Test func enteringASequenceKeepsOneBridgeAndChangesThePhotoSet() {
        let shots = (1...7).map { n in
            SequenceLabPlan.Shot(url:URL(fileURLWithPath:"/\(n).jpg"),tags:["cat"],
                                 focus:CGRect(x:0.6,y:0.2,width:0.1,height:0.2),pace:1,gridNumber:n)
        }
        let source = SequenceLabPlan(shots:shots)
        let screens = (2...4).map { source.passage($0,size:5,limit:0)[0] }
        #expect(screens.map(\.panels) == [[2,1],[3,2],[4,3]])
        #expect(screens.allSatisfy { $0.overview })
    }

    @Test func projectedCropsProtectFacesAtBothWindowShapes() {
        let face = CGRect(x:0.68,y:0.09,width:0.16,height:0.25)
        let target = CGRect(x:0.49,y:0.26,width:0.15,height:0.17)
        let shot = SequenceLabPlan.Shot(url:URL(fileURLWithPath:"/1.jpg"),tags:[],focus:target,
                                        pace:1,faces:[face],aspect:1.5)
        for width in [720.0,540.0] {
            let crop = shot.detailCrop(target,in:CGSize(width:width,height:900),zoom:2.7)
            #expect(!crop.intersects(face) || crop.insetBy(dx:-0.0001,dy:-0.0001).contains(face))
            #expect(crop.contains(target))
            #expect(abs(crop.width*shot.aspect/crop.height-width/900) < 0.0001)
        }
    }

    @Test func portraitColumnsFillTheFrameAndGiveTheDetailFullHeight() {
        let size = CGSize(width:1600,height:900)
        let slots = SequenceLab.slots(count:3,size:size,share:0.37,fraction:1,nested:false,columns:true)
        #expect(slots.allSatisfy { $0.height == size.height })
        #expect(slots[2].minX == 0)
        #expect(slots[2].maxX == slots[1].minX)
        #expect(slots[1].maxX == slots[0].minX)
        #expect(slots[0].maxX == size.width)
    }

    @Test func zoomCeilingCannotTurnAnOverviewIntoAnExtraStop() {
        var source = SequenceLabPlan(shots:[
            .init(url:URL(fileURLWithPath:"/1.jpg"),tags:[],focus:CGRect(x:0.2,y:0.2,width:0.1,height:0.1),
                  pace:1,gridNumber:1,aspect:1.5)
        ])
        source.zoom = 1
        #expect(source.passage(0,size:5,limit:0,detail:.detailed).count == 1)
        source.zoom = 2.7
        #expect(source.passage(0,size:5,limit:0,detail:.detailed).count == 2)
    }
}

extension SequenceLabTests {
    @Test func studyHoldsItsLeadForDistinctLensesAndIsReversible() {
        let centers = [CGPoint(x:0.1,y:0.15),CGPoint(x:0.8,y:0.8),CGPoint(x:0.5,y:0.3),
                       CGPoint(x:0.1,y:0.8),CGPoint(x:0.85,y:0.15),CGPoint(x:0.5,y:0.8)]
        let boxes = centers.map { CGRect(x:$0.x-0.05,y:$0.y-0.05,width:0.1,height:0.1) }
        let shots = (1...5).map { n in
            SequenceLabPlan.Shot(url:URL(fileURLWithPath:"/\(n).jpg"),tags:["cat"],focus:boxes[0],
                                 pace:1,alternatives:Array(boxes[1...3]),gridNumber:n,aspect:1.5,
                                 reserve:Array(boxes.dropFirst(4)))
        }
        let source = SequenceLabPlan(shots:shots,viewport:CGSize(width:6144,height:3456))
        let detailed = source.passage(2,size:5,limit:0,detail:.detailed)
        let study = source.passage(2,size:5,limit:0,detail:.study)
        #expect(study.count > detailed.count)
        #expect(study.allSatisfy { $0.lead == 2 && $0.panels.first == 2 })
        let lenses = study.filter(\.inspection).compactMap { $0.choices[2] }
        #expect(Set(lenses).count == lenses.count)
        #expect(lenses.count >= 4)
        #expect(study.map(\.choices) == source.passage(2,size:5,limit:0,detail:.study).map(\.choices))
    }
}

extension SequenceLabTests {
    @Test func widthAndDepthSurviveRelaunchWithoutRestoringAnOldSelection() throws {
        let name = UUID().uuidString
        let store = try #require(UserDefaults(suiteName:name))
        defer { store.removePersistentDomain(forName:name) }
        #expect(ContextSettings.preferredMode(in:store) == 0)
        ContextSettings.rememberMode(1,in:store)
        ContextSettings(mode:2,width:7,detail:.study,stages:["cat"]).save(to:store)
        #expect(ContextSettings.load(from:store) == ContextSettings(width:7,detail:.study))
        #expect(ContextSettings.preferredMode(in:store) == 1)
        ContextSettings.rememberMode(2,in:store)
        ContextSettings.rememberMode(8,in:store)
        #expect(ContextSettings.preferredMode(in:store) == 2)
        ContextSettings.rememberMode(ContextSettings.classic,in:store)
        #expect(ContextSettings.preferredMode(in:store) == ContextSettings.classic)
        #expect(ContextSettings.lastDirectorMode(in:store) == 2)
        #expect(!ContextSettings(mode:ContextSettings.classic).usesSequence)
        #expect(ContextSettings.controlOrder == [3,0,1,2])
        ContextSettings.rememberMode(0,in:store)
        #expect(ContextSettings.preferredMode(in:store) == 0)
        ContextSettings(width:99,detail:.quick).save(to:store)
        #expect(ContextSettings.load(from:store).width == 7)
    }
}

extension SequenceLabTests {
    @Test func automaticWindowCarriesEveryPhotoAcrossAtLeastTwoScreens() {
        var shots = plan(Array(repeating:["cat"],count:15)).shots
        for i in [0,5,6,13,14] { shots[i].standalone = true }
        let source = SequenceLabPlan(shots:shots)
        for width in ContextSettings.widths where width > 0 {
            for detail in ContextSettings.Detail.allCases {
                let screens = shots.indices.flatMap { source.passage($0,size:width,limit:0,detail:detail) }
                for i in shots.indices {
                    #expect(screens.filter { $0.panels.contains(i) }.count >= 2)
                }
            }
        }
    }
}

extension SequenceLabTests {
    @Test func confirmedActionGetsOnePreviewAndAnArrival() {
        var shots = plan(Array(repeating:["cat"],count:13)).shots
        for i in shots.indices {
            shots[i].gridNumber = i+1
            shots[i].action = i < 7 ? "walk" : "run"
        }
        let sequence = SequenceLabPlan(shots:shots)
        for size in [5,7,11] {
            let anchor = 8-size/2
            let preview = sequence.passage(anchor,size:size,limit:0)
            #expect(preview.last?.cut == .preview("run"))
            #expect(preview.last?.panels == [anchor,7])
            #expect(preview.dropLast().allSatisfy { !$0.panels.contains(7) })
            #expect(sequence.passage(7,size:size,limit:0).first?.cut == .arrival("run"))
            #expect(sequence.passage(anchor,size:size,limit:0,detail:.quick).allSatisfy { $0.cut == nil })
        }
        shots[8].action = "walk"
        #expect(SequenceLabPlan(shots:shots).passage(5,size:7,limit:0).allSatisfy { $0.cut == nil })
    }

    @Test func seriesRequiresCommonLocalizedSubjectsAndRespectsDetail() {
        var shots = plan(Array(repeating:["cat"],count:9)).shots
        for i in shots.indices {
            shots[i].gridNumber = i+1
            shots[i].aspect = 0.7
            let shift = i == 4 ? 0.15 : 0.0
            shots[i].subjects = ["cat":CGRect(x:0.1+shift,y:0.1,width:0.2,height:0.2),
                                 "ball":CGRect(x:0.7-shift,y:0.7,width:0.2,height:0.2)]
        }
        let sequence = SequenceLabPlan(shots:shots)
        func strips(_ detail: ContextSettings.Detail, _ limit: Int = 0) -> [SequenceLabPlan.Beat] {
            sequence.passage(4,size:7,limit:limit,detail:detail).filter { !$0.matched.isEmpty }
        }
        #expect(strips(.quick).isEmpty && strips(.balanced).isEmpty)
        #expect(strips(.detailed).count == 1)
        #expect(strips(.study).count == 2)
        #expect(strips(.study).allSatisfy { $0.panels == [4,3,5] && $0.matched.count == 3 })
        #expect(strips(.detailed,2).first?.panels == [4,5])
        #expect(strips(.study,4).isEmpty)
        #expect(sequence.passage(3,size:7,limit:0,detail:.study).allSatisfy { $0.matched.isEmpty })
        for k in 5...7 { shots[k].subjects = [:] }
        #expect(SequenceLabPlan(shots:shots).passage(4,size:7,limit:0,detail:.study).allSatisfy { $0.matched.isEmpty })
    }
}

extension SequenceLabTests {
    @Test func objectArrivalNeedsEvidenceOnBothSides() {
        var shots = plan(Array(repeating:["cat"],count:10)).shots
        let box = CGRect(x:0.2,y:0.4,width:0.2,height:0.3)
        for i in shots.indices {
            shots[i].gridNumber = i+1
            shots[i].subjects = ["cat":box]
            if i >= 6 { shots[i].subjects["ball"] = box }
        }
        let source = SequenceLabPlan(shots:shots)
        let preview = source.passage(4,size:7,limit:0).last
        #expect(preview?.cut == .preview("ball"))
        #expect(preview?.matched[6] == box)
        #expect(source.passage(6,size:7,limit:0).first?.cut == .arrival("ball"))
        shots[5].subjects = [:]
        #expect(SequenceLabPlan(shots:shots).passage(4,size:7,limit:0).last?.cut == nil)
    }
}

extension SequenceLabTests {
    private func movingSeries(_ count:Int) -> SequenceLabPlan {
        var shots = plan(Array(repeating:["cat"],count:count)).shots
        for k in shots.indices {
            shots[k].gridNumber = k+1
            shots[k].aspect = 1.35
            let x = 0.1 + Double(k%6)*0.095
            shots[k].subjects = ["cat":CGRect(x:x,y:0.13,width:0.16,height:0.2),
                                 "ball":CGRect(x:x,y:0.71,width:0.18,height:0.16)]
        }
        return SequenceLabPlan(shots:shots)
    }

    @Test func pairedDetailsHoldTheirLeadAndRespectSceneBoundaries() {
        var shots = movingSeries(6).shots
        for i in shots.indices {
            shots[i].nativeSize = CGSize(width:5400,height:4000)
            shots[i].actionSubject = "cat"
        }
        var p = SequenceLabPlan(shots:shots)
        p.screenPixels = CGSize(width:1920,height:1080)
        func page(_ id:Int,_ key:String) -> SequenceLabPlan.Beat {
            var beat = SequenceLabPlan.Beat(lead:5,panels:[5,id],seconds:1,chapter:"Scene",inspection:true)
            beat.matched[id] = shots[id].subjects[key]
            return beat
        }
        let rest = SequenceLabPlan.Beat(lead:5,panels:[5],seconds:1,chapter:"Scene",overview:true)
        let original = [page(0,"cat"),page(2,"cat"),rest,page(3,"ball"),rest,page(4,"cat")]
        var run = original
        p.directRhymes(&run,story:true,detail:.study)
        #expect(run.map(\.panels) == original.map(\.panels))
        #expect(run[0].pageCrops[5] != nil && run[0].pageCrops[5] == run[1].pageCrops[5])
        #expect(run[1].phraseRole == .rhyme)
        #expect(run[2].phraseRole == .rest && run[2].settled)
        #expect(run[5].phraseRole == .echo)
        #expect(p.readingTime(run[5],story:true) >= 2.8)
        var unrelated = [page(0,"cat"),page(2,"ball")]
        p.directRhymes(&unrelated,story:false,detail:.detailed)
        #expect(unrelated[1].phraseRole == nil)
        shots[2].actionSubject = nil
        p = SequenceLabPlan(shots:shots)
        p.screenPixels = CGSize(width:1920,height:1080)
        var answer = [page(0,"cat"),page(2,"ball")]
        answer[0].companion = "ball"
        p.directRhymes(&answer,story:false,detail:.detailed)
        #expect(answer[1].phraseRole == .answer)
        var boundary = [page(0,"cat"), SequenceLabPlan.Beat(lead:5,panels:[5,2],seconds:1,chapter:"Other",
                                                           inspection:true,matched:original[1].matched)]
        p.directRhymes(&boundary,story:true,detail:.study)
        #expect(boundary.allSatisfy { $0.phraseRole == nil })
    }

    @Test func protectedLandscapeOpensAtWidthOnlyWhenTheBandFits() throws {
        var s = movingSeries(1).shots[0]
        s.aspect = 4/3
        s.standalone = true
        s.nativeSize = CGSize(width:14000,height:10500)
        s.protectedBand = CGRect(x:0.2,y:0.07,width:0.5,height:0.72)
        let size = CGSize(width:6144,height:3456)
        let r = try #require(s.widthCrop(in:size))
        #expect(r.width == 1 && abs(r.height-0.75)<0.00001)
        #expect(r.contains(s.protectedBand!))
        s.protectedBand = CGRect(x:0,y:0,width:1,height:0.85)
        #expect(s.widthCrop(in:size) == nil)
    }

    @Test func denseLayoutsUseEvidenceAndStayWithinBounds() throws {
        let p = movingSeries(21)
        #expect(p.feature(9,width:11,detail:.study)?.layout == .sheet)
        #expect(p.feature(10,width:7,detail:.study)?.layout == .parallel)
        #expect(p.feature(10,width:5,detail:.balanced)?.layout == .gallery)
        #expect(p.feature(10,width:3,detail:.study) == nil)
        let size = CGSize(width:6144,height:3456)
        for (type,ids) in [(SequenceLabPlan.Layout.center,[2,0,1,3,4]),(.gallery,[1,0,2,3]),
                          (.parallel,[1,0,2,~1,~0,~2]),(.film,[2,0,1,3,4]),(.strip,[2,0,1,3,4]),
                          (.sheet,[2,0,1,3,4,5,6,7])] {
            let slots = try #require(type.slots(ids,size:size))
            #expect(slots.count == ids.count)
            #expect(abs(slots.reduce(0){$0+$1.width*$1.height}-size.width*size.height)<0.01)
            for (j,r) in slots.enumerated() {
                #expect(CGRect(origin:.zero,size:size).insetBy(dx:-0.01,dy:-0.01).contains(r))
                #expect(slots.dropFirst(j+1).allSatisfy { !r.insetBy(dx:0.01,dy:0.01).intersects($0) })
            }
        }
    }

    @Test func reversalReplaysSameScreensEvenWithDifferentLocalIndices() {
        let all = movingSeries(61)
        for width in ContextSettings.widths {
            for depth in ContextSettings.Detail.allCases {
                func run(_ start:Int) -> [SequenceLabPlan.Beat] {
                    let local = SequenceLabPlan(shots:Array(all.shots[start..<50]))
                    let reel = local.reel(anchors:25..<30,width:width,limit:0,detail:depth)
                    return (25..<30).flatMap { reel[$0-start] ?? [] }
                }
                let forward = run(10)
                let back = run(15)
                #expect(!forward.isEmpty && forward.count == back.count)
                for (a,b) in zip(forward,back) {
                    #expect(a.panels.map { a.detailCeilings[$0] } == b.panels.map { b.detailCeilings[$0] })
                    #expect(a.layout == b.layout && a.cut == b.cut && a.leadShare == b.leadShare)
                    #expect(a.panels.map { SequenceLabPlan.source($0)+10 } == b.panels.map { SequenceLabPlan.source($0)+15 })
                    #expect(a.panels.map { a.matched[$0] } == b.panels.map { b.matched[$0] })
                    #expect(a.panels.map { a.choices[SequenceLabPlan.source($0)] } == b.panels.map { b.choices[SequenceLabPlan.source($0)] })
                }
            }
        }
    }
}

extension SequenceLabTests {
    @Test func actKeepsRelatedChaptersButStopsAtGridGap() throws {
        var shots = movingSeries(10).shots
        for i in shots.indices {
            shots[i].action = i < 3 || i >= 6 ? "walk" : "run"
            if i == 4 { shots[i].subjects["cat"] = CGRect(x:0,y:0,width:0.3,height:0.3) }
            if i >= 8 { shots[i].gridNumber += 2 }
        }
        var p = SequenceLabPlan(shots:shots)
        p.events = p.eventMap()
        let act = try #require(p.events[4]?.act)
        #expect(act.range == 1...8)
        #expect(act.chapter == 4...6)
        #expect(p.events[11]?.act?.number != act.number)
        #expect(p.reach(4,width:3) == 3)
        #expect(p.reach(4,width:0) >= 5)
        let peak = try #require(act.peak)
        let e = try #require(p.events[peak])
        #expect(e.climax && e.stage == "Climax")
        var pages = [SequenceLabPlan.Beat(lead:peak-1,panels:[peak-1],seconds:2,chapter:"")]
        p.finishPages(&pages,map:p.events,story:false,detail:.detailed)
        #expect(pages[0].emphasisHold > 1)
    }

    @Test func adaptiveReachFollowsSceneBoundaries() {
        var shots = movingSeries(11).shots
        #expect(SequenceLabPlan(shots:shots).reach(5,width:0) == 11)
        for k in shots.indices { shots[k].action = k < 5 ? "walk" : "run" }
        #expect(SequenceLabPlan(shots:shots).reach(5,width:0) == 5)
        shots[7].action = "jump"
        #expect(SequenceLabPlan(shots:shots).reach(5,width:0) == 3)
        #expect(SequenceLabPlan(shots:shots).reach(5,width:11) == 11)
        #expect(plan(Array(repeating:[],count:11)).reach(5,width:0) == 7)
    }

    @Test func quietReturnAndFixedPanelLimitSurviveDenseEdit() {
        let p = movingSeries(15)
        let reel = p.reel(anchors:5..<10,width:11,limit:0,detail:.study)
        let all = reel.values.flatMap { $0 }
        let dense = all.filter { $0.panels.count > 5 }
        #expect(dense.count == 1)
        if let lead = dense.first?.lead {
            #expect(reel[lead]?.last?.panels == [lead])
        }
        let locked = p.reel(anchors:5..<10,width:11,limit:2,detail:.study)
        #expect(locked.values.flatMap { $0 }.allSatisfy { $0.panels.count <= 2 })
    }
}

extension SequenceLabTests {
    @Test func entryDetailDoesNotReturnInAnotherCellShape() {
        let box = CGRect(x:0.42,y:0.35,width:0.14,height:0.15)
        let shots = (0..<7).map { i in
            SequenceLabPlan.Shot(url:URL(fileURLWithPath:"/\(i).jpg"),tags:["cat"],
                focus:i == 1 ? CGRect(x:0,y:0,width:0.59,height:0.59) : nil,pace:1,alternatives:i == 1 ? [box] : [],gridNumber:i+1,aspect:4/3)
        }
        let p = SequenceLabPlan(shots:shots,viewport:CGSize(width:6144,height:3456))
        let steps = p.passage(2,size:7,limit:0,detail:.detailed)
        #expect(steps.first?.panels == [2,1])
        #expect(!steps.contains { $0.inspection && $0.panels.contains(1) })
    }
}

extension SequenceLabTests {
    @Test func sheetFillsPortraitCellsAndPreservesFaces() {
        var shot = movingSeries(1).shots[0]
        shot.aspect = 2/3
        let cell = CGSize(width:1536,height:1728)
        let box = CGRect(x:0.45,y:0.1,width:0.1,height:0.1)
        shot.faces = [box]
        let crop = shot.sheetCrop(box,in:cell)
        #expect(crop.contains(box))
        #expect(crop.width == 1 && abs(crop.height-0.75) < 0.00001)
        #expect(CGRect(x:0,y:0,width:1,height:1).contains(crop))
    }
}

extension SequenceLabTests {
    @Test func pairedInspectionKeepsTheTargetsAndBuildsToTheCloserView() {
        let p = SequenceLabPlan(shots:(0..<3).map { i in
            .init(url:URL(fileURLWithPath:"/\(i).jpg"),tags:["cat"],
                  focus:CGRect(x:0.2+CGFloat(i)*0.2,y:0.4,width:0.12,height:0.11),pace:1,gridNumber:i+1,aspect:1.5)
        })
        let pair = SequenceLabPlan.Beat(lead:0,panels:[0,1,2],seconds:0,chapter:"",
            choices:[1:0,2:0],leadShare:0.55,inspection:true)
        var steps = [pair]
        p.paceInspections(&steps,detail:.detailed,afterAccent:false)
        #expect(steps[0].choices == pair.choices)
        #expect(steps[0].panels == pair.panels)
        #expect(steps[0].detailCeilings.count == 1)
        let medium = steps[0].detailCeilings.values.first ?? p.zoom
        #expect(medium < p.zoom/1.2)
        steps = [pair]
        p.paceInspections(&steps,detail:.detailed,afterAccent:true)
        #expect((steps[0].detailCeilings.values.first ?? p.zoom) < medium)
        let locked = p.reel(anchors:0..<3,width:5,limit:2,detail:.detailed)
        #expect(locked.values.flatMap { $0 }.allSatisfy { $0.detailCeilings.isEmpty })
    }
}

extension SequenceLabTests {
    @Test func insetProtectsOnlyTheEdgesTouchingTheSubject() {
        let crop = CGRect(x:0.25,y:0.25,width:0.5,height:0.5)
        #expect(SequenceLabPlan.insetMask(crop:crop,regions:[CGRect(x:0.2,y:0.6,width:0.2,height:0.2)]) == 25)
    }

    @Test func preferCloseUsesReserveWithoutWideningWindow() {
        let target = CGRect(x:0.35,y:0.2,width:0.13,height:0.14)
        var plan = SequenceLabPlan(shots:(1...5).map { n in
            .init(url:URL(fileURLWithPath:"/\(n).jpg"),tags:[],focus:nil,pace:1,gridNumber:n,
                  aspect:1.5,reserve:[target],nativeSize:CGSize(width:12000,height:8000))
        })
        func steps() -> [SequenceLabPlan.Beat] {
            plan.reel(anchors:0..<5,width:3,limit:0,detail:.detailed)[2] ?? []
        }
        #expect(!steps().contains { $0.matched[~2] != nil })
        plan.prefersDetail = true
        #expect(steps().contains { $0.matched[~2] == target && $0.reach == 3 })
        plan.allowsCloseUps = false
        #expect(!steps().contains { $0.matched[~2] != nil })
    }

    @Test func closePairRequiresNativeHeadroomAndKeepsOverview() {
        let target = CGRect(x:0.35,y:0.2,width:0.13,height:0.14)
        let shots = (1...5).map { n in
            SequenceLabPlan.Shot(url:URL(fileURLWithPath:"/\(n).jpg"),tags:["cat"],focus:target,
                pace:1,alternatives:[target.offsetBy(dx:0.3,dy:0.44)],gridNumber:n,aspect:1.5,
                nativeSize:CGSize(width:12000,height:8000))
        }
        for depth in [ContextSettings.Detail.detailed,.study] {
            var p = SequenceLabPlan(shots:shots,viewport:CGSize(width:3072,height:1728))
            func pairs() -> [SequenceLabPlan.Beat] {
                p.reel(anchors:0..<5,width:0,limit:0,detail:depth).values.flatMap { $0 }.filter {
                    $0.overview && $0.matched[~$0.lead] != nil
                }
            }
            let accents = pairs()
            #expect(!accents.isEmpty)
            #expect(accents.allSatisfy { $0.leadShare < 0.5 && $0.panels == [$0.lead,~$0.lead] })
            p.allowsCloseUps = false
            #expect(pairs().isEmpty)
            p.allowsCloseUps = true
            p.screenPixels = CGSize(width:12288,height:6912)
            #expect(pairs().isEmpty)
        }
    }
}

extension SequenceLabTests {
    @Test func cameraMovesOneWayAndHoldsUntilCut() {
        let full = CGRect(x:0,y:0,width:1,height:1)
        var beat = SequenceLabPlan.Beat(lead:0,panels:[0],seconds:0,chapter:"")
        #expect(beat.cameraCrop(from:full,phase:0.5) == full)
        beat.destination = CGRect(x:0.3,y:0.1,width:0.5,height:0.5)
        var last = full
        for i in 1...100 {
            let crop = beat.cameraCrop(from:full,phase:Double(i)/100)
            #expect(crop.width <= last.width)
            if i > 85 { #expect(crop == last) }
            last = crop
        }
        #expect(last.width == 0.5)
        beat.destination = full.insetBy(dx:0.04,dy:0.04)
        #expect(beat.cameraCrop(from:full,phase:1) == full)
    }
}

extension SequenceLabTests {
    @Test func storyRespectsTheFirstAppearanceOfEachSourceAtAllDepths() {
        let box = CGRect(x:0.1,y:0.2,width:0.13,height:0.1)
        let shots = (0..<9).map { i in
            SequenceLabPlan.Shot(url:URL(fileURLWithPath:"/set/\(i).jpg"),tags:["cat"],focus:box,
                pace:i == 4 ? 0.6 : 1,gridNumber:i+1,aspect:1.5,reserve:[box.offsetBy(dx:0.6,dy:0.3)],
                action:(3...5).contains(i) ? "run" : "walk")
        }
        let p = SequenceLabPlan(shots:shots)
        var times = [Double]()
        for depth in ContextSettings.Detail.allCases {
            let edit = p.compilation(stages:[],limit:0,detail:depth)
            let leads = edit.filter { !$0.inspection }
            #expect(leads.map(\.lead) == Array(shots.indices))
            #expect(leads[4].chapterRole == "Accent")
            #expect(edit.allSatisfy { beat in beat.panels.allSatisfy { SequenceLabPlan.source($0) <= beat.lead } })
            #expect(edit.map(\.lead) == edit.map(\.lead).sorted())
            times.append(edit.reduce(0) { $0+$1.seconds })
        }
        #expect(zip(times,times.dropFirst()).allSatisfy { $0 < $1 })
    }
}

extension SequenceLabTests {
    @Test func actionDrivesAccentAndStripsRestAcrossRuns() {
        let face = CGRect(x:0.02,y:0.05,width:0.1,height:0.1)
        let shots = (0..<21).map { i in
            let ball = CGRect(x:i == 8 ? 0.70 : (i.isMultiple(of:2) ? 0.32 : 0.41),y:0.55,width:0.15,height:0.15)
            return SequenceLabPlan.Shot(url:URL(fileURLWithPath:"/set/\(i).jpg"),tags:["play"],focus:face,
                pace:1,gridNumber:i+1,faces:[face],action:"play",actionSubject:"ball",subjects:["face":face,"ball":ball])
        }
        let plan = SequenceLabPlan(shots:shots)
        let edit = plan.compilation(stages:[],limit:0,detail:.detailed)
        let leads = edit.filter { !$0.inspection }
        #expect(leads.filter { $0.layout == .strip }.count <= 1)
        #expect(leads.contains { $0.chapterRole == "Accent" && $0.matched[$0.lead] == shots[$0.lead].subjects["ball"] })
        #expect(leads.last?.chapterRole == "Final close" && leads.last?.panels == [20])
        #expect(leads.allSatisfy { $0.matched.values.allSatisfy { $0 != face } })
    }
}

extension SequenceLabTests {
    @Test func staticShapeIsIndependentOfPlaybackAndOnlyChangesPairs() {
        typealias Layout = SequenceLabPlan.Layout
        let cell = CGRect(x:10,y:10,width:100,height:100)
        #expect(Layout.standard.styled(.rounded,count:2) == .rounded)
        #expect(Layout.diagonal.styled(.grid,count:2) == .standard)
        #expect(Layout.triptych.styled(.lens,count:3) == .triptych)
        #expect(!Layout.rounded.contains(CGPoint(x:11,y:11),in:cell))
        #expect(Layout.rounded.contains(CGPoint(x:20,y:20),in:cell))
        #expect(!Layout.lens.contains(CGPoint(x:20,y:20),in:cell))
        #expect(Layout.lens.contains(CGPoint(x:60,y:60),in:cell))
    }

    @Test func repeatedMotifReturnsInOrderAndTheStoryEndsWithAnOverview() {
        let shots = (0..<12).map { i in
            SequenceLabPlan.Shot(url:URL(fileURLWithPath:"/album/\(i).jpg"),tags:[],focus:nil,
                pace:1,gridNumber:i+1,action:(4..<8).contains(i) ? "run" : "walk")
        }
        let story = SequenceLabPlan(shots:shots).compilation(stages:[],limit:0,detail:.study)
        #expect(story.filter { $0.chapterRole == "Return" }.map(\.lead) == [8])
        #expect(story.last?.panels == [11] && story.last?.overview == true)
    }
}

extension SequenceLabTests {
    @Test func mapSurvivesLocalIndicesAndEpilogueRespectsThemeAndWidth() throws {
        let shots = (0..<18).map { i in
            let subject = CGRect(x:0.1+Double(i%4)*0.16,y:0.2,width:0.16,height:0.14)
            return SequenceLabPlan.Shot(url:URL(fileURLWithPath:"/set/\(i).jpg"),
                tags:[i < 12 ? "walk" : "run"],focus:subject,pace:i == 8 ? 0.5 : 1,
                gridNumber:i+1,action:"scene-\(i/4)",actionSubject:"ball",subjects:["ball":subject])
        }
        var plan = SequenceLabPlan(shots:shots)
        plan.events = plan.eventMap()
        let snapshot = ViewerEventIndex.Snapshot(plan:plan,offsets:Dictionary(uniqueKeysWithValues:shots.indices.map { ($0+1,$0) }))
        let local = snapshot.slice(6..<12)
        #expect(local.shots.count == 6)
        #expect(local.events[9]?.scene == plan.events[9]?.scene)
        #expect(plan.events.values.filter(\.climax).count == 1)
        let timeline = plan.timeline(stages:["walk"],limit:0,detail:.detailed,replayWidth:3)
        let replay = timeline.filter(\.replay)
        #expect(replay.count == 3)
        #expect(Set(replay.map { $0.lead/4 }).count == 3)
        #expect(replay.allSatisfy { $0.lead < 12 && $0.panels == [$0.lead] && $0.cameraTarget == shots[$0.lead].interaction })
        #expect(timeline.suffix(replay.count).elementsEqual(replay))
        #expect(plan.timeline(stages:["walk"],limit:0,detail:.detailed,replayWidth:nil) == timeline.filter { !$0.replay })
        #expect(replay == plan.highlights(timeline,width:3,detail:.detailed))
    }

    @Test func bestMomentsRejectsRepeatedCropsAndHoldsAStillWhenUncertain() {
        let same = CGRect(x:0.3,y:0.2,width:0.2,height:0.2)
        let shots = (1...7).map { i in
            SequenceLabPlan.Shot(url:URL(fileURLWithPath:"/set/\(i).jpg"),tags:["same"],
                                 focus:same,pace:1,gridNumber:i,standalone:true)
        }
        let plan = SequenceLabPlan(shots:shots)
        let beats = plan.timeline(stages:[],limit:0,detail:.balanced,replayWidth:7)
        #expect(beats.filter(\.replay).count == 1)
        #expect(beats.last?.cameraTarget == nil)
        #expect(plan.timeline(stages:["missing"],limit:0,detail:.study,replayWidth:7).isEmpty)
    }
}

extension SequenceLabTests {
    @Test func storyUsesTallCellsForPortraitsAndKeepsTheLeadVisible() {
        let screen = CGSize(width:1920,height:1080)
        let tall = SequenceLab.storySlots(aspects:[0.67,0.67,0.67],size:screen,share:0.52)
        #expect(tall.allSatisfy { $0.height == screen.height })
        #expect(tall[0].width > tall[1].width)
        let mixed = SequenceLab.storySlots(aspects:[0.8,1.7,1.7],size:screen,share:0.52)
        #expect(mixed[0].height == screen.height)
        #expect(mixed[1].height == screen.height/2)
        for slots in [tall,mixed] {
            #expect(abs(slots.reduce(CGFloat.zero) { $0+$1.width*$1.height } - screen.width*screen.height) < 1)
        }
    }
}

extension SequenceLabTests {
    @Test func aHeldScoreNeedsCorroborationAndStopsAtFolderChanges() {
        let values = [0.6,0,0.91,0.99,0,0,0.7,0.8,0.9]
        let runs = SequenceEvidence.runs(count:values.count,continuous:{ $0 != 7 },confidence:{ values[$0] })
        #expect(runs.map(\.range) == [0...3,7...8])
        #expect(runs.map(\.peak) == [2,8])
    }

    @Test func portraitReservesSpaceBehindTheVisibleEarAndKeepsTheTarget() {
        let face = CGRect(x:0.35,y:0.32,width:0.15,height:0.21)
        let ear = CGPoint(x:0.50,y:0.41)
        let region = SequenceLabPlan.Shot.portrait(face,poses:[[0:CGPoint(x:0.39,y:0.41),15:ear]])
        #expect(region.maxX-face.maxX > face.minX-region.minX)
        #expect(face.minY-region.minY > region.maxY-face.maxY)
        var shot = movingSeries(1).shots[0]
        shot.faces = [face]
        shot.portraitBounds = [region]
        for width in [480.0,1600.0] {
            let crop = shot.detailCrop(face,in:CGSize(width:width,height:900),zoom:6)
            #expect(crop.insetBy(dx:-0.00001,dy:-0.00001).contains(region))
            #expect(abs(crop.width*shot.aspect/crop.height-width/900) < 0.0001)
        }
    }

    @Test func studyExtendsTheDetailedPassAndHistoryIsReproducible() throws {
        let shot = SequenceLabPlan.Shot(url:URL(fileURLWithPath:"/0.jpg"),tags:[],
            focus:CGRect(x:0.15,y:0.05,width:0.1,height:0.1),pace:1,
            alternatives:[CGRect(x:0.75,y:0.75,width:0.1,height:0.1)],gridNumber:1,
            reserve:[CGRect(x:0.5,y:0.48,width:0.06,height:0.06)])
        let p = SequenceLabPlan(shots:[shot])
        let detailed = p.inspections(lead:0,candidates:[0],choices:[:],limit:0,chapter:"")
        let study = p.inspections(lead:0,candidates:[0],choices:[:],limit:0,chapter:"",study:true)
        #expect(!detailed.isEmpty)
        #expect(study.prefix(detailed.count).map(\.choices) == detailed.map(\.choices))
        #expect(study.count > detailed.count)
        let original = SequenceLabPlan.Beat(lead:0,panels:[0,~0],seconds:1,chapter:"")
        func edit() -> [SequenceLabPlan.Beat] {
            var steps = Array(repeating:original,count:4)
            var memory = SequenceLabPlan.EditMemory()
            p.vary(&steps,memory:&memory)
            return steps
        }
        #expect(edit() == edit())
        #expect(edit()[2].leadShare != original.leadShare)
    }
}

extension SequenceLabTests {
    @Test func nativeProbeAffectsOnlyUnseenStopsAndNeverChangesAReversal() {
        let box = CGRect(x:0.2,y:0.45,width:0.1,height:0.12)
        let shot = SequenceLabPlan.Shot(url:URL(fileURLWithPath:"/a.jpg"),tags:[],focus:box,pace:1,gridNumber:4)
        let original = SequenceLabPlan.Beat(lead:0,panels:[0,~0],seconds:1,chapter:"",choices:[0:0],inspection:true)
        var history = SequenceLabPlan.DetailHistory()
        func visit(_ step:Int) -> Double {
            var page = original
            let cell = CGRect(x:0,y:0,width:1500,height:1500)
            history.prepare(&page,step:step,shots:[shot],slots:[cell,cell],limit:.init())
            return history.reading(grid:4,step:step,url:shot.url,target:box)?.loss ?? 0
        }
        let first = visit(1)
        history.samples[shot.url] = [(box,.init(loss:0.9,signal:.soft,patches:4))]
        let second = visit(2)
        #expect(first == 0 && second == 0.9)
        #expect(visit(1) == first)
        history.samples.removeAll()
        #expect(visit(2) == second)
    }

    @Test func uniformSoftnessLimitsCloseUpsUntilNativeDetailIsKnown() {
        let crop = CGRect(x:0.4,y:0.4,width:0.2,height:0.2)
        var shot = plan([[]]).shots[0]
        func shown(_ edge:UInt8, native:Double? = nil) -> CGRect {
            let bytes = Data(Array(repeating:[UInt8(120),20,edge],count:144).flatMap { $0 })
            shot.setQuality(CropQuality(data:bytes))
            let loss = shot.zoomLoss(crop,native:native) ?? 0
            return DetailLimit().adjusted(crop,image:CGSize(width:6000,height:6000),
                                          pixels:CGSize(width:1800,height:1800),loss:loss)
        }
        #expect(shown(70) == crop)
        #expect(shown(18).width > 0.3)
        #expect(shown(18,native:0) == crop)
        #expect(shown(70,native:0.86).width > 0.3)
    }

    @Test func guardReportsSeparatePreviewFromPixelBudgetAndSparseOriginal() {
        let image = CGSize(width:4000,height:4000), pixels = CGSize(width:1800,height:1800)
        let crop = CGRect(x:0.35,y:0.35,width:0.3,height:0.3)
        let limit = DetailLimit(ceiling:.native)
        var report = DetailLimit.Report()
        #expect(report.isEmpty)
        for (i,loss) in [nil,0.05,0.28].enumerated() {
            let shown = limit.adjusted(crop,image:image,pixels:pixels,loss:loss ?? 0)
            report.record(cell:i,planned:crop,shown:shown,image:image,pixels:pixels,loss:loss,
                          reading:i == 2 ? .init(loss:0.28,signal:.sparse,patches:2) : nil,limit:limit)
        }
        #expect(report.text.contains("Cell 1 · 150% → 100%"))
        #expect(report.text.contains("Resolution only"))
        #expect(report.text.contains("Preview"))
        #expect(report.text.contains("Original · Too little texture"))
        #expect(report.text.contains("Pixel limit 100%"))
        #expect(report.details.contains("2/5"))
        #expect(!report.details.contains("28/100"))
    }

    @Test func qualityForecastAndRankingUseTheProjectedSubject() {
        let limit = DetailLimit()
        let image = CGSize(width:6000,height:6000), cell = CGSize(width:2200,height:2200)
        let box = CGRect(x:0.45,y:0.45,width:0.1,height:0.1)
        let tiny = CGRect(x:0.49,y:0.49,width:0.02,height:0.02)
        let sharp = NativeDetail.Reading(loss:0,signal:.clear,patches:5)
        let grain = NativeDetail.Reading(loss:0.8,signal:.noise,patches:5)
        let blur = NativeDetail.Reading(loss:0.8,signal:.soft,patches:5)
        func prediction(_ sample:NativeDetail.Reading?,_ target:CGRect) -> DetailLimit.Forecast {
            limit.forecast(image:image,pixels:cell,target:target,loss:0,reading:sample)
        }
        let good = prediction(sharp,box)
        #expect(good.safe > 2.5)
        #expect(abs(good.score(good.safe)-70) < 0.001)
        #expect(good.score(1.5) > good.score(2))
        #expect(prediction(grain,box).safe < prediction(nil,box).safe)
        #expect(prediction(blur,box).safe < prediction(blur,tiny).safe)
        var shot = plan([[]]).shots[0]
        shot.nativeSize = image
        let crop = CGRect(x:0.4,y:0.4,width:0.2,height:0.2)
        var director = SequenceLabPlan(shots:[shot])
        director.prepareQuality(limit,samples:[shot.url:[(box,grain)]])
        let cost = director.shots[0].cropLoss(box,crop:crop,pixels:cell)
        director.prepareQuality(limit,samples:[shot.url:[(box,sharp)]])
        #expect(cost > director.shots[0].cropLoss(box,crop:crop,pixels:cell)+0.35)
        var report = DetailLimit.Report()
        report.record(cell:0,planned:crop,shown:crop,image:image,pixels:cell,
                      loss:0,reading:sharp,limit:limit,target:box)
        #expect(report.text.contains("Focus 100 · Clean 100"))
        #expect(report.details.contains("Subject 600×600"))
        #expect(report.details.contains("Confidence"))
    }

    @Test func artifactVisibilityUsesSourceCellAndMonitor() {
        let crop = CGRect(x:0.65,y:0.1,width:0.35,height:0.35)
        func result(_ level:DetailLimit.Level, pitch:CGFloat = 0.156, cell:CGFloat = 2100,
                    side:CGFloat = 6000, loss:Double = 0.85) -> CGRect {
            DetailLimit(level:level,pitch:pitch).adjusted(crop,image:CGSize(width:side,height:side),
                pixels:CGSize(width:cell,height:cell),loss:loss)
        }
        #expect(result(.off) == crop)
        #expect(result(.normal,side:2000,loss:0).width > crop.width)
        #expect(result(.normal,cell:400,side:2000,loss:0) == crop)
        let limited = DetailLimit(ceiling:.native).adjusted(crop,image:CGSize(width:4000,height:4000),
                                                           pixels:CGSize(width:2100,height:2100),loss:0)
        #expect(abs(limited.width-0.525) < 0.0001)
        #expect(limited.contains(crop))
        #expect(result(.normal,loss:0.1) == crop)
        #expect(result(.normal,cell:500) == crop)
        #expect(result(.normal,side:12000) == crop)
        #expect(result(.normal,pitch:0.09).width < result(.normal).width)
        #expect(result(.gentle).width < result(.normal).width)
        #expect(result(.normal).width < result(.strict).width)
        #expect(result(.strict).contains(crop))
        #expect(result(.strict).maxX <= 1)
    }

    @Test func nativePatchUsesStableGuardedCrop() {
        let target = CGRect(x:0.45,y:0.45,width:0.1,height:0.1)
        let crop = CGRect(x:0.4,y:0.4,width:0.2,height:0.2)
        var shot = SequenceLabPlan.Shot(url:URL(fileURLWithPath:"/test.jpg"),tags:[],focus:target,pace:1,gridNumber:1)
        shot.nativeSize = CGSize(width:10000,height:10000)
        var page = SequenceLabPlan.Beat(lead:0,panels:[0,~0],seconds:1,chapter:"",choices:[0:0],inspection:true)
        page.nativeCell = 1
        page.matched[~0] = target
        page.pageCrops[~0] = crop
        let cell = CGRect(x:0,y:0,width:2000,height:2000)
        var history = SequenceLabPlan.DetailHistory()
        history.samples[shot.url] = [(target,.init(loss:0.9,signal:.soft,patches:4))]
        history.prepare(&page,step:1,shots:[shot],slots:[cell,cell],limit:.init())
        let adjusted = page.projectedNativeCrop
        #expect(page.pageCrops[~0] == crop)
        #expect(page.matched[~0] == target)
        #expect((adjusted?.width ?? 0) > crop.width)
        history.samples.removeAll()
        history.prepare(&page,step:1,shots:[shot],slots:[cell,cell],limit:.init())
        #expect(page.projectedNativeCrop == adjusted)
    }

    @Test func zoomGuardSurvivesLegacyAndNewSettings() throws {
        let key = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName:key))
        defer { defaults.removePersistentDomain(forName:key) }
        var settings = ContextSettings.load(from:defaults)
        #expect(settings.artifactLimit == nil)
        settings.artifactLimit = .strict
        settings.zoomCeiling = .modest
        settings.save(to:defaults)
        #expect(ContextSettings.load(from:defaults).artifactLimit == .strict)
        #expect(ContextSettings.load(from:defaults).zoomCeiling == .modest)
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(ContextSettings.self,from:data).artifactLimit == .strict)
    }

    @Test func rejectsWeakInsertEvenWhenItPassesTheOldGainFloor() {
        let main = MontageTile(rect:CGRect(x:0,y:0,width:800,height:800),source:CGRect(x:0,y:0,width:1,height:1))
        let side = CGRect(x:800,y:0,width:400,height:800)
        let subject = CGRect(x:0.46,y:0.62,width:0.08,height:0.07)
        #expect(SequenceLab.redundantInsert(main:main,rect:side,crop:CGRect(x:0.35,y:0.3,width:0.31,height:0.62),target:subject))
        #expect(!SequenceLab.redundantInsert(main:main,rect:side,crop:CGRect(x:0.4,y:0.5,width:0.2,height:0.4),target:subject))
    }

    @Test func mediumFrameProtectsCutEdgesButATightInsertStaysTight() {
        let subject = CGRect(x:0.42,y:0.5,width:0.10,height:0.09)
        let group = CGRect(x:0.38,y:0.68,width:0.21,height:0.14)
        var shot = movingSeries(1).shots[0]
        shot.protectedDetails = [group]
        let medium = CGRect(x:0.25,y:0.24,width:0.5,height:0.52)
        let adjusted = shot.protect(medium,focus:subject)
        #expect(adjusted.contains(group))
        #expect(adjusted.contains(subject))
        #expect(abs(adjusted.width/adjusted.height-medium.width/medium.height) < 0.0001)
        let tight = CGRect(x:0.38,y:0.49,width:0.2,height:0.24)
        #expect(shot.protect(tight,focus:subject) == tight)
    }
}

extension SequenceLabTests {
    @Test func mediumFramingRecoversHeadAboveAnOtherwiseCleanEdge() {
        let head = CGRect(x:0.4,y:0.14,width:0.2,height:0.22)
        let subject = CGRect(x:0.45,y:0.56,width:0.1,height:0.09)
        var shot = SequenceLabPlan.Shot(url:URL(fileURLWithPath:"/a.jpg"),tags:[],focus:subject,pace:1)
        shot.faces = [CGRect(x:0.44,y:0.19,width:0.12,height:0.12)]
        shot.portraitBounds = [head]
        let medium = CGRect(x:0.25,y:0.34,width:0.5,height:0.55)
        let corrected = shot.protect(medium,focus:subject)
        #expect(corrected.contains(head))
        #expect(corrected.contains(subject))
        let close = CGRect(x:0.4,y:0.50,width:0.2,height:0.22)
        #expect(shot.protect(close,focus:subject) == close)
    }
}

extension SequenceLabTests {
    @Test func accentDoesNotTurnAnOverviewAfterAClosePairIntoAnotherDetail() {
        let target = CGRect(x:0.42,y:0.42,width:0.13,height:0.16)
        let shot = SequenceLabPlan.Shot(url:URL(fileURLWithPath:"/a.jpg"),tags:[],focus:target,pace:1)
        let plan = SequenceLabPlan(shots:[shot])
        let pair = SequenceLabPlan.Beat(lead:0,panels:[0,~0],seconds:1,chapter:"",
                                       overview:true,matched:[~0:target])
        let end = SequenceLabPlan.Beat(lead:0,panels:[0],seconds:1,chapter:"",overview:true)
        var sequence = [pair,end]
        let accent = SequenceLabPlan.Event(scene:0,role:"Accent",score:1)
        plan.directEvent(accent,at:0,steps:&sequence,limit:0,detail:.study)
        #expect(sequence[1].matched.isEmpty)
        var solo = [end]
        plan.directEvent(accent,at:0,steps:&solo,limit:0,detail:.study)
        #expect(solo[0].matched[0] == target)
    }

    @Test func weakStudyInsertReflowsBeforeRecordingTheNextComparison() {
        let small = CGRect(x:0.48,y:0.47,width:0.04,height:0.06)
        let peer = CGRect(x:0.4,y:0.4,width:0.2,height:0.2)
        let shots = [small,peer].enumerated().map { i,box in
            SequenceLabPlan.Shot(url:URL(fileURLWithPath:"/\(i).jpg"),tags:[],focus:box,pace:1,aspect:1.5)
        }
        var plan = SequenceLabPlan(shots:shots)
        plan.zoom = 1.5
        let beat = SequenceLabPlan.Beat(lead:0,panels:[0,~0,1],seconds:1,chapter:"",
                                       choices:[0:0,1:0],inspection:true,studyExtra:true)
        var steps = [beat]
        var history = SequenceLabPlan.EditMemory()
        plan.vary(&steps,memory:&history)
        #expect(steps.first?.panels == [0,1])
        #expect(history.views.last?.map(\.source) == [0,1])
        #expect(steps.first?.choices[0] == nil)
    }
}
