import Foundation
import Testing
@testable import Loupe

/// Exercise the editor without a catalog, display or private analysis provider.
struct DirectorStabilityTests {
    private typealias Plan = SequenceLabPlan

    private func fixture(_ count:Int, reverse:Bool = false, offset:Int = 0) -> Plan {
        let shots = (0..<count).map { i -> Plan.Shot in
            let blank = i.isMultiple(of:4)
            let x = 0.06 + CGFloat(i % 5)*0.13
            let box = CGRect(x:x,y:0.2,width:0.18,height:0.26)
            let other = CGRect(x:0.72,y:0.58,width:0.11,height:0.16)
            let aspect:CGFloat = [1.5,0.65,1,2.4,0.45][i % 5]
            var shot = Plan.Shot(url:URL(fileURLWithPath:"/fixture/\(i).jpg"),
                tags:blank ? [] : [i < count/2 ? "park" : "studio"],
                focus:blank ? nil : box,pace:1,gridNumber:offset+i+1,aspect:aspect,
                nativeSize:CGSize(width:aspect*2400,height:2400))
            if !blank {
                let pairs = [("ball",box),("kite",other)]
                for (key,value) in reverse ? Array(pairs.reversed()) : pairs { shot.subjects[key] = value }
                shot.alternatives = [other]
                shot.featureKeys = ["ball","kite"]
                if i >= count/2 { shot.actionSubject = "ball"; shot.action = "throw" }
            }
            return shot
        }
        var plan = Plan(shots:shots)
        plan.screenPixels = CGSize(width:3840,height:2160)
        plan.events = plan.eventMap()
        return plan
    }

    private func validate(_ pages:[Plan.Beat], in plan:Plan) throws {
        try #require(!pages.isEmpty)
        for page in pages {
            try #require(plan.shots.indices.contains(page.lead))
            try #require(!page.panels.isEmpty)
            #expect(page.panels.allSatisfy { plan.shots.indices.contains(Plan.source($0)) })
            #expect(page.seconds.isFinite && page.seconds >= 0)
            if let cell = page.nativeCell { #expect(page.panels.indices.contains(cell)) }
            for crop in page.pageCrops.values {
                #expect(!crop.isEmpty && crop.minX.isFinite && crop.maxX.isFinite &&
                        crop.minY.isFinite && crop.maxY.isFinite)
            }
        }
    }

    @Test func protectedEdgeAndNewInformationAreIndependent() {
        let plan = fixture(2)
        var shot = plan.shots[1]
        shot.aspect = 1
        shot.nativeSize = CGSize(width:6000,height:6000)
        shot.subjects = [:]
        let cell = CGSize(width:1500,height:1500)
        let focus = CGRect(x:0.30,y:0.3,width:0.2,height:0.2)
        let close = CGRect(x:0.2,y:0.2,width:0.4,height:0.4)
        let first = plan.framing(shot,target:focus,crop:close,pixels:cell,shown:[])
        #expect(first.reason == nil)
        #expect(first.scale == .close)
        let repeated = plan.framing(shot,target:focus,crop:close,pixels:cell,shown:[close])
        #expect(repeated.novelty == 0)
        #expect(repeated.reason != nil)
        shot.faces = [CGRect(x:0.55,y:0.25,width:0.1,height:0.15)]
        let clipped = plan.framing(shot,target:focus,crop:close,pixels:cell,shown:[])
        #expect(clipped.composition < first.composition)
        #expect(clipped.reason != nil)
        #expect(clipped.novelty == first.novelty)
        var page = Plan.Beat(lead:1,panels:[1],seconds:1,chapter:"")
        page.framingScore = first
        page.skippedDetail = repeated.reason
        #expect(page.editNotes.contains(first.summary))
        #expect(page.editNotes.contains { $0.contains("Skipped") })
    }

    @Test func separatedThematicReturnsNeedAnotherView() {
        let plan = fixture(4)
        var page = Plan.Beat(lead:3,panels:[3,1],seconds:1,chapter:"")
        page.originalFrames = [3,1]
        var prior = Plan.Beat(lead:2,panels:[2,1],seconds:1,chapter:"",originalFrames:[2,1])
        let rest = Plan.Beat(lead:3,panels:[3],seconds:1,chapter:"")
        #expect(!plan.freshPartners(&page,after:[prior],reach:5))
        #expect(!plan.freshPartners(&page,after:[prior,rest],reach:5))
        prior.originalFrames = [2]
        prior.pageCrops[1] = CGRect(x:0.1,y:0.1,width:0.35,height:0.35)
        #expect(plan.freshPartners(&page,after:[prior,rest],reach:5))
        var history = Plan.CollectionHistory()
        page.theme = "ball"
        history.record([page,rest][...],reach:5,plan:plan,story:true)
        #expect(!history.allows([3,1],topic:"ball",depth:100))
        #expect(!history.allows([3,1],topic:"kite",depth:40))
        #expect(history.allows([3,1],topic:"kite",depth:100))
    }

    @Test func stableAcrossMetadataOrderAndMissingDetections() throws {
        for count in [1,2,4,5,6,11] {
            var a = fixture(count), b = fixture(count,reverse:true)
            for detail in ContextSettings.Detail.allCases {
                let screen = detail == .study ? CGSize(width:1080,height:1920) : CGSize(width:3840,height:2160)
                a.screenPixels = screen
                b.screenPixels = screen
                let movie = a.timeline(stages:[],limit:0,detail:detail,replayWidth:nil)
                try validate(movie,in:a)
                #expect(movie == b.timeline(stages:[],limit:0,detail:detail,replayWidth:nil))
                let range = 0..<min(5,count)
                let script = a.reel(anchors:range,width:0,limit:0,detail:detail)
                #expect(script == b.reel(anchors:range,width:0,limit:0,detail:detail))
                for i in range {
                    let pages = try #require(script[i])
                    try validate(pages,in:a)
                    #expect(pages.allSatisfy { $0.lead == i })
                }
            }
        }
    }
}

extension DirectorStabilityTests {
    @Test func windowScheduleKeepsGlobalAnchorsAndLocalSourcesSeparate() async throws {
        typealias Schedule = SequenceLabPlan.WindowSchedule
        let first = Schedule(index:0,count:100,width:3)
        #expect(first.anchors == 0..<10)
        #expect(first.metadata == 0..<12)
        let last = Schedule(index:99,count:100,width:0)
        #expect(last.anchors == 90..<100)
        #expect(last.metadata == 80..<100)
        #expect(Schedule(index:0,count:0,width:0).metadata.isEmpty)
        let middle = Schedule(index:27,count:100,width:7)
        #expect(middle.anchors == 20..<35)
        #expect(middle.metadata == 14..<41)
        #expect(Schedule.blocks(in:3..<12) == [3..<5,5..<10,10..<12])
        let plan = fixture(middle.metadata.count,offset:middle.metadata.lowerBound)
        let script = try await plan.windowScript(anchors:middle.anchors,width:7,limit:0,detail:.detailed)
        #expect(script.keys.sorted() == Array(6..<21))
        for (i,pages) in script {
            try validate(pages,in:plan)
            #expect(pages.allSatisfy { $0.lead == i })
        }
    }

    @Test func coldVisitOnlyPinsItsOwnBlockAndManualCountsSkipAutomaticJoins() async throws {
        let plan = fixture(12)
        var cold = plan
        cold.events = [:]
        for limit in [0,2] {
            var reference = Plan.WindowScript()
            for range in [0..<5,5..<10,10..<12] {
                let local = range == 5..<10 ? cold : plan
                let block = local.reel(anchors:range,width:7,limit:limit,detail:.study)
                reference.merge(block,uniquingKeysWith:{ _,new in new })
            }
            if limit == 0 { plan.joinWindows(&reference,boundariesOnly:true) }
            let actual = try await plan.windowScript(anchors:0..<12,width:7,limit:limit,detail:.study,coldAnchors:[6])
            #expect(actual == reference)
        }
    }

    @Test func cancelledEditCannotPublishAPartialWindow() async {
        let plan = fixture(6)
        await #expect(throws:CancellationError.self) {
            try await Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await plan.windowScript(anchors:0..<6,width:3,limit:0,detail:.study)
            }.value
        }
    }
    @Test func triptychAtBlockBoundaryIgnoresLeadAndMetadataButNotAChangedCrop() {
        let plan = fixture(7)
        let solo = Plan.Beat(lead:4,panels:[4],seconds:1,chapter:"")
        let exit = Plan.Beat(lead:4,panels:[3,4,5],seconds:1,chapter:"A",inspection:true)
        var entry = Plan.Beat(lead:5,panels:[3,4,5],seconds:1,chapter:"B",theme:"ball")
        var script = [4:[solo,exit,exit],5:[entry]]
        plan.joinWindows(&script,boundariesOnly:true)
        #expect(script[4] == [solo])
        #expect(script[5] == [entry])
        entry.pageCrops[5] = CGRect(x:0.25,y:0.25,width:0.5,height:0.5)
        script = [4:[solo,exit],5:[entry]]
        plan.joinWindows(&script,boundariesOnly:true)
        #expect(script[4]?.count == 2)
    }
    @Test func repeatedLayoutNeedsAVisibleChangeEvenWhenItsThemeChanges() {
        let plan = fixture(3)
        let screen = CGSize(width:1800,height:1000)
        var a = Plan.Beat(lead:0,panels:[0,1],seconds:1,chapter:"",theme:"ball")
        a.pageCrops[1] = CGRect(x:0.2,y:0.1,width:0.4,height:0.5)
        var b = a
        b.theme = "cat"
        b.pageCrops[1] = a.pageCrops[1]!.offsetBy(dx:0.005,dy:0)
        var c = b
        c.panels = [0,2]
        c.pageCrops = [2:b.pageCrops[1]!]
        let pages = plan.refineInserts([a,b,c],screen:screen,depth:100,story:false)
        #expect(pages.map(\.panels) == [[0,1],[0,2]])
        #expect(pages.first?.skippedDetail == "Repeated layout and framing")
    }
    @Test func distinctTargetsCollapseOnlyWhenProjectedViewsCoincide() {
        var shots = fixture(2).shots
        shots[1].aspect = 1
        shots[1].nativeSize = CGSize(width:400,height:400)
        shots[1].alternatives = [CGRect(x:0.76,y:0.68,width:0.12,height:0.13)]
        var plan = Plan(shots:shots,direction:.init(enabled:true,depth:100))
        plan.screenPixels = CGSize(width:2000,height:1000)
        let a = Plan.Beat(lead:0,panels:[0,1],seconds:1,chapter:"",choices:[1:0],leadShare:0.5,inspection:true)
        var b = a
        b.choices[1] = 1
        #expect(plan.finalStops([a,b]).count == 1)
        plan.zoomGuard.level = .off
        #expect(plan.finalStops([a,b]).count == 2)
    }
}
