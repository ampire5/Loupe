import Foundation
import Testing
@testable import Loupe

struct ShotSearchTests {
    typealias Plan = SequenceLabPlan
    let unit = CGRect(x:0,y:0,width:1,height:1)
    let screen = CGSize(width:1920,height:1080)

    @Test func trackDoesNotFollowDetectorOrderOrGuessAmbiguousCrossings() {
        func ball(_ x:CGFloat) -> Plan.Region {
            .init(kind:"ball",box:CGRect(x:x,y:0.2,width:0.1,height:0.1))
        }
        let old = [ball(0.1),ball(0.8)]
        #expect(Plan.Region.links(old,[ball(0.76),ball(0.12)]) == [0:1,1:0])
        #expect(Plan.Region.links(old,[ball(0.11),ball(0.09)]).isEmpty)
        #expect(Plan.Region.links(old,[ball(0.51)]).isEmpty)
    }

    @Test func smallTileAndWideViewDoNotSpendTheEntireDetailBudget() {
        let view = Plan.Visit(source:0,slot:CGRect(origin:.zero,size:screen),crop:unit,topic:"ball")
        let inset = Plan.Visit(source:0,slot:view.slot,crop:CGRect(x:0,y:0,width:0.25,height:0.25),topic:"ball")
        let full = Plan.Footprint(view,share:1,time:4)
        let tiny = Plan.Footprint(view,share:0.1,time:4)
        let close = Plan.Footprint(inset,share:1,time:4)
        #expect(full.fatigue(full) == 1)
        #expect(full.fatigue(tiny) < 0.1)
        #expect(close.fatigue(full) < 0.1)
        #expect(Plan.visibleChange([view],[inset],shares:[1]) > 0.9)
    }

    @Test func manualHoldsPreserveTheEdgesAndPlaybackCount() {
        let s = SequenceDirectionTests()
        let plan = s.fixture(2)
        var p = s.pages(1)[0]
        p.directedFraming = true
        let marked = plan.markHolds([p,p,p],screen:screen,story:false)
        var replay = p
        replay.replay = true
        let positions = SequenceLab.ViewPositions(marked + [replay])
        #expect(positions[0].total == 2)
        #expect(positions[1].step == 1)
        #expect(positions[2].step == 2)
        #expect(positions[3].replay && positions[3].step == 1 && positions[3].total == 1)
        #expect(marked.map(\.quietStep) == [false,true,false])
        #expect(SequenceLab.readableSteps(1,from:0,in:marked).index == 2)
        #expect(SequenceLab.readableSteps(-1,from:2,in:marked).index == 0)
        #expect(SequenceLab.readableSteps(3,from:0,in:marked).remainder == 2)
        #expect(!plan.markHolds([p,p,s.pages(2)[1]],screen:screen,story:true)[1].quietStep)
    }

    @Test func exampleReasonsStaySeparateAndLocalToMode() {
        let p = DirectorExample.Panel(source:URL(fileURLWithPath:"/sample"),crop:unit,slot:unit)
        var e = DirectorExample(panels:[p,p],layout:"Pair",theme:"ball",stage:nil,purpose:nil,mode:1,seconds:5,reasons:[.theme])
        let taste = DirectorTaste([e],mode:1)
        #expect(taste.themeMultiplier("ball") > 1)
        #expect(taste.themeMultiplier("cat") == 1)
        #expect(taste.panelBonus(2) == 0)
        #expect(DirectorTaste([e],mode:2).themeMultiplier("ball") == 1)
        e.reasons = [.composition,.framing,.rhythm]
        let style = DirectorTaste([e],mode:1)
        #expect(style.panelBonus(2) > style.panelBonus(3))
        #expect(style.framingBonus(1) > style.framingBonus(0.1))
        #expect(style.rhythm(2,seconds:3) > 1)
        #expect(style.themeMultiplier("ball") == 1)
    }

    @Test func searchActuallyReframesARepeatedWideShot() {
        let fixture = SequenceDirectionTests()
        var shots = fixture.fixture(1).shots
        shots[0].subjects = ["ball":fixture.box]
        shots[0].aspect = 4.0/3
        shots[0].nativeSize = CGSize(width:8000,height:6000)
        let plan = Plan(shots:shots,direction:fixture.options)
        var p = fixture.pages(1)[0]
        p.matched[0] = fixture.box
        p.pageCrops[0] = unit
        var opening = p
        opening.originalFrames = [0]
        let result = plan.searchShots([opening,p],screen:screen,story:true,options:fixture.options)
        #expect(result[0] == opening)
        #expect(result[1].pageCrops[0] != unit)
        #expect(result[1].framingScore != nil)
    }

    @Test func searchPreservesNativePatchesExclusionsAndSourceOrder() {
        let s = SequenceDirectionTests()
        var shots = s.fixture(3).shots
        for i in shots.indices {
            shots[i].subjects = ["ball":s.box]
            shots[i].nativeSize = CGSize(width:8000,height:6000)
            shots[i].aspect = 4.0/3
        }
        let plan = Plan(shots:shots,direction:s.options)
        var draft = s.pages(3)
        for i in draft.indices { draft[i].matched[i] = s.box }
        draft[1].nativeCell = 0
        var policy = s.options
        policy.priorities["ball"] = 0
        let blocked = plan.searchShots(draft,screen:screen,story:true,options:policy)
        #expect(blocked == draft)
        let result = plan.searchShots(draft,screen:screen,story:true,options:s.options)
        #expect(result[1] == draft[1])
        #expect(result.map(\.lead) == [0,1,2])
        #expect(result == plan.searchShots(draft,screen:screen,story:true,options:s.options))
    }
}
