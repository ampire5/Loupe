import Foundation
import Testing
import LoupeRender
@testable import Loupe

struct PhraseTests {
    typealias Plan = SequenceLabPlan
    typealias Phrase = Plan.Phrase
    let unit = CGRect(x:0,y:0,width:1,height:1)
    func row(_ n:Int) -> [MontageTile] {
        (0..<n).map { MontageTile(rect:CGRect(x:100*$0,y:0,width:100,height:100),source:unit) }
    }

    @Test func strongMotionCarriesAcrossStylesAndCalmsDown() {
        var history = Plan.MotionMemory()
        history.record(.roll,film:false,length:2)
        for _ in 0..<3 { history.advance() }
        #expect(history.penalty(.cascade,film:false) > 50)
        #expect(history.penalty(.anchor,film:false) == 0)
        #expect(history.penalty(.roll,film:true) < history.penalty(.roll,film:false))
        for _ in 0..<7 { history.advance() }
        #expect(history.penalty(.cascade,film:false) == 0)
    }

    @Test func slidingWindowsMoveOnlyOnePosition() {
        for n in 2...4 {
            let edge = Phrase(kind:.roll,before:Array(0..<n),after:Array(1...n),focus:0,stage:1,length:1,held:0,gap:0)
            let tiles = row(n)
            let layers = edge.layers(tiles,tiles,at:0.5)
            #expect(layers.count == n+1)
            #expect(layers.first?.tile.source.minX == 0.5)
            #expect(layers.last?.tile.rect.minX == CGFloat(100*n-50))
            #expect(layers.last?.tile.source.width == 0.5)
            #expect(layers[1].tile.rect.minX == 50)
            #expect(edge.layers(tiles,tiles,at:0).map(\.tile) == tiles)
            #expect(edge.layers(tiles,tiles,at:1).map(\.tile) == tiles)
        }
    }

    @Test func filmHoldsTheMainPhotograph() {
        let hero = MontageTile(rect:CGRect(x:0,y:100,width:300,height:200),source:unit)
        let tiles = [hero]+row(3)
        let edge = Phrase(kind:.roll,before:[0,1,2,3],after:[0,2,3,4],focus:0,stage:1,length:1,held:1,gap:0,film:true)
        let layers = edge.layers(tiles,tiles,at:0.61)
        #expect(layers.filter { $0.tile.rect.maxY > 100 }.map(\.tile) == [hero])
        #expect(layers.count == 5)
    }

    @Test func verticalStripMovesIndependentlyOfBothLeads() {
        let main = row(2).map { MontageTile(rect:CGRect(x:$0.rect.minX,y:0,width:100,height:300),source:unit) }
        let tiles = main + (0..<3).map { MontageTile(rect:CGRect(x:200,y:100*$0,width:100,height:100),source:unit) }
        let edge = Phrase(kind:.roll,before:[0,1,2,3,4],after:[0,1,3,4,5],focus:0,stage:1,length:1,
                          held:2,gap:0,film:true,verticalFilm:true)
        let layers = edge.layers(tiles,tiles,at:0.61)
        #expect(layers.filter { $0.tile.rect.minX < 200 }.map(\.tile) == main)
        #expect(abs((layers.last?.tile.rect.minY ?? 0)-250) < 0.01)
    }

    @Test func filmUsesItsVisibleShareAndAFullReturnUpgradesTheSameCrop() {
        let shots = (0...3).map { Plan.Shot(url:URL(fileURLWithPath:"/fixture/\($0).jpg"),tags:[],focus:nil,pace:1) }
        let plan = Plan(shots:shots)
        let film = Plan.Beat(lead:0,panels:[0,1,2,3],seconds:4,chapter:"A",layout:.film)
        let page = Plan.Beat(lead:1,panels:[1],seconds:3,chapter:"A")
        var history = Plan.CollectionHistory()
        history.record([film][...],reach:3,plan:plan,story:true)
        #expect(abs(history.exposure(0)-0.68) < 0.001)
        #expect(abs(history.exposure(1)-0.32/3) < 0.001)
        #expect(abs(history.seconds(1)-4*0.32/3) < 0.001)
        let ledger = plan.attentionLedger([film,film,page],story:true)
        #expect(ledger[1]?.equivalentViews == 1)
        #expect(abs((ledger[2]?.equivalentViews ?? 0)-0.32/3) < 0.001)
        #expect(abs((ledger[1]?.screenSeconds ?? 0)-(3+8*0.32/3)) < 0.001)
        history.record([page][...],reach:1,plan:plan,story:true)
        #expect(history.exposure(0) == 0 && history.exposure(1) == 1)
    }

    @Test func unrelatedDetailCannotTakeOverJustBecauseItSharesTheFile() {
        let shot = Plan.Shot(url:URL(fileURLWithPath:"/fixture/test.jpg"),tags:[],focus:nil,pace:1)
        var policy = DirectorPolicy()
        for kind in Phrase.Kind.allCases where kind != .promotion { policy.styles[kind.rawValue] = 0 }
        let plan = Plan(shots:[shot],direction:.init(enabled:true,depth:100,editing:policy),screenPixels:CGSize(width:2000,height:1000))
        let detail = CGRect(x:0.1,y:0.1,width:0.3,height:0.3)
        let first = Plan.Beat(lead:0,panels:[0,~0],seconds:3,chapter:"A",pageCrops:[~0:detail])
        var next = Plan.Beat(lead:0,panels:[0],seconds:3,chapter:"A",pageCrops:[0:detail])
        #expect(plan.phrases([first,next],story:true).last?.phrase?.kind == .promotion)
        next.pageCrops[0] = detail.offsetBy(dx:0.55,dy:0)
        #expect(plan.phrases([first,next],story:true).last?.phrase == nil)
    }

    @Test func phrasesSpendTheExistingBudgetAndRespectOptOut() throws {
        let shots = (0...3).map { Plan.Shot(url:URL(fileURLWithPath:"/fixture/\($0).jpg"),tags:[],focus:nil,pace:1) }
        var plan = Plan(shots:shots,direction:.init(enabled:true,depth:100))
        plan.screenPixels = CGSize(width:2400,height:1200)
        let first = Plan.Beat(lead:0,panels:[0,1],seconds:3,chapter:"A",layout:.strip)
        let next = Plan.Beat(lead:1,panels:[1,2],seconds:3,chapter:"A",layout:.strip)
        let third = Plan.Beat(lead:2,panels:[2,3],seconds:3,chapter:"A",layout:.strip)
        let run = plan.phrases([first,next,third],story:true)
        #expect(run[1].phrase?.length == 2)
        #expect(run[2].phrase?.stage == 2)
        let pages = [first,next]
        let cut = plan.phrases(pages,story:true)
        #expect(cut.last?.phrase?.kind == .roll)
        #expect(cut.map(\.panels) == pages.map(\.panels))
        let ledger = plan.attentionLedger(cut,story:true)
        #expect(ledger[1]?.crops.count == 1)
        #expect(ledger[1]?.holds == 1)
        #expect(ledger[1]?.screenSeconds == 3)
        #expect(ledger.values.reduce(0.0) { $0+$1.screenSeconds } == 6)
        var policy = DirectorPolicy()
        for kind in Phrase.Kind.allCases { policy.styles[kind.rawValue] = 0 }
        plan.direction?.editing = policy
        #expect(plan.phrases(pages,story:true) == pages)
    }
}

extension PhraseTests {
    @Test func aReplacementStopsAfterEveryCellInBothDirections() {
        for film in [false,true] {
            let hero = MontageTile(rect:CGRect(x:0,y:100,width:300,height:200),source:unit)
            let tiles = (film ? [hero] : []) + row(3)
            let prefix = film ? [9] : []
            let edge = Phrase(kind:.roll,before:prefix+[0,1,2],after:prefix+[3,4,5],
                              focus:0,stage:1,length:1,held:prefix.count,gap:0,film:film)
            let steps = edge.rollGeometry(tiles,tiles).3
            #expect(steps == 3)
            let span = edge.rollDuration(steps:steps,transition:0.3)
            #expect(span*(film ? 0.78 : 1)*2/7 >= 0.8)
            func state(_ tick:Double) -> [Phrase.Layer] {
                edge.layers(tiles,tiles,at:(film ? 0.22 : 0)+(film ? 0.78 : 1)*tick/7)
            }
            for tick in [1.1,4.1] {
                let start = state(tick), end = state(tick+1.8)
                #expect(start.map(\.tile) == end.map(\.tile))
                #expect(start.map(\.index) == end.map(\.index))
                #expect(start.count == tiles.count)
                #expect(start.map(\.index) != state(tick+2.5).map(\.index))
            }
        }
    }
}

extension PhraseTests {
    @Test func rollingPauseSplitsTimeWithoutAddingVisits() {
        let shots = (0...5).map { Plan.Shot(url:URL(fileURLWithPath:"/fixture/\($0).jpg"),tags:[],focus:nil,pace:1) }
        let plan = Plan(shots:shots,direction:.init(enabled:true,depth:100),screenPixels:CGSize(width:3000,height:1000))
        let first = Plan.Beat(lead:0,panels:[0,1,2],seconds:3,chapter:"A",layout:.strip)
        let last = Plan.Beat(lead:3,panels:[3,4,5],seconds:3,chapter:"A",layout:.strip)
        let edit = plan.phrases([first,last],story:true)
        #expect(edit[1].phrase?.rollSteps == 3)
        let ledger = plan.attentionLedger(edit,story:true)
        #expect(ledger.values.allSatisfy { $0.steps == 1 && $0.crops.count == 1 })
        let oldTime = (0...2).reduce(0.0) { $0+(ledger[$1]?.screenSeconds ?? 0) }
        #expect(oldTime > 3)
        let total = ledger.values.reduce(0.0) { $0+$1.screenSeconds }
        #expect(abs(total-3-plan.readingTime(edit[1],story:true)) < 0.001)
    }
}
