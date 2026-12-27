import AppKit
import LoupeCore
import LoupeRender
import Testing
import MouseClient
import MouseContract
@testable import Loupe

@MainActor struct TrackballTests {
    let view = ViewTransform(imageSize:CGSize(width:4000,height:3000), viewSize:CGSize(width:2000,height:1000), mode:.actual(0.4))

    @Test func easingRetargetsAndEndsExactly() {
        var zoom = TrackballZoom(view:view, stops:[], fixed:false, breakaway:0.1, time:1)
        _ = zoom.turn(0.25, at:1)
        zoom.advance(to:1.02, immediate:false)
        #expect(zoom.shown > 0.4 && zoom.shown < zoom.target)
        let before = zoom.shown
        _ = zoom.turn(-0.5, at:1.02)
        #expect(zoom.shown == before)
        zoom.advance(to:1.1, immediate:false)
        #expect(!zoom.moving && zoom.shown == zoom.target && zoom.shown < 0.4)
    }

    @Test func fixedStopsSettleThenReleaseDuringContinuousTravel() {
        var zoom = TrackballZoom(view:view, stops:[.fitWidth], fixed:true, breakaway:0.1, time:1)
        #expect(zoom.turn(0.34, at:1) == .stop)
        for i in 1...14 {
            let time = 1 + Double(i) / 100
            #expect(zoom.turn(0.05, at:time) == nil)
            zoom.advance(to:time, immediate:false)
            #expect(zoom.target == 0.5)
            if i >= 8 { #expect(zoom.shown == 0.5) }
        }
        _ = zoom.turn(0.05, at:1.16)
        #expect(zoom.target > 0.5)
        #expect(zoom.turn(-0.06, at:1.17) == .stop)
        _ = zoom.turn(-0.05, at:1.22)
        #expect(zoom.target == 0.5)
        _ = zoom.turn(-0.05, at:1.33)
        zoom.advance(to:1.42, immediate:false)
        #expect(zoom.shown < 0.5 && !zoom.moving)
    }

    @Test func fixedAllowsImmediateReversalAndOverridesTick() {
        var zoom = TrackballZoom(view:view, stops:[.fitWidth], fixed:true, breakaway:0.1, time:1, mode:.tick)
        #expect(zoom.turn(0.34, at:1) == .stop)
        #expect(zoom.target == 0.5)
        _ = zoom.turn(-0.05, at:1.01)
        #expect(zoom.target < 0.5)
    }

    @Test func tickCrossesAndOffSkipsMarks() {
        var tick = TrackballZoom(view:view, stops:[.fitWidth], fixed:false, breakaway:0.1, time:1, mode:.tick)
        var off = TrackballZoom(view:view, stops:[], fixed:false, breakaway:0.1, time:1)
        #expect(tick.turn(0.34, at:1) == .stop)
        #expect(off.turn(0.34, at:1) == nil)
        #expect(tick.target > 0.5 && tick.target == off.target)
    }

    @Test func rawTravelOwnsCaptureAndBreakaway() {
        var zoom = TrackballZoom(view:view, stops:[.fitWidth], fixed:false, breakaway:0.1, time:1)
        #expect(zoom.turn(0.34, at:1) == .stop)
        zoom.advance(to:1.09, immediate:false)
        #expect(zoom.shown == 0.5)
        _ = zoom.turn(0.05, at:1.12)
        _ = zoom.turn(-0.02, at:1.2)
        #expect(zoom.target == 0.5)
        _ = zoom.turn(0.08, at:1.3)
        zoom.advance(to:1.31, immediate:true)
        #expect(zoom.shown > 0.5 && zoom.shown < 0.52)
    }

    @Test func linkedZoomMovesTheSeamWithoutRecroppingEitherCell() throws {
        let tiles = [0,1].map { i in
            MontageTile(rect:CGRect(x:i*1000,y:0,width:1000,height:1000),
                        source:CGRect(x:0.1+Double(i)*0.4,y:0.2,width:0.4,height:0.5))
        }
        var frame = MontageFrame(panels:tiles,softness:0,curved:false)
        let canvas = try #require(frame.canvasView(size:view.viewSize))
        let seam = CGPoint(x:1000,y:500)
        let moved = canvas.zoomed(toScale:2,anchor:seam).panned(by:CGVector(dx:120.25,dy:-70))
        frame.canvas = moved
        #expect(frame.panels == tiles)
        #expect(moved.viewPoint(forImage:seam) == CGPoint(x:1120.25,y:430))
        let pointer = CGPoint(x:1100,y:500)
        #expect(tiles[0].rect.contains(moved.imagePoint(forView:pointer)))
        #expect(frame.canvasView(size:CGSize(width:400,height:300))?.scale == 1)
        frame.panels.removeLast()
        #expect(frame.canvasView(size:view.viewSize) == nil)
    }

    @Test func ringRequiresCompleteStepsAfterReversalAndIdle() {
        var ring = TrackballRingSteps()
        let events: [(Int, Double)] = [(1,1), (1,1.02), (1,1.04), (-1,1.05), (1,1.06), (1,2.5), (1,2.51)]
        let steps = events.map { ring.accepts($0.0, reportsPerStep: 2, at: $0.1) }
        #expect(steps == [false,true,false,false,false,false,true])
    }

    @Test func untimestampedReportsHaveNoReplayIdentity() {
        var ring = TrackballRingSteps()
        let steps = (0..<4).map { _ in ring.accepts(1, reportsPerStep: 2, at: 0) }
        #expect(steps == [false, true, false, true])
    }

    @Test func replayCannotCompleteOrRestartARingStep() {
        for stride in 1...8 {
            var ring = TrackballRingSteps()
            for i in 1...32 {
                let time = Double(i) / 1000
                #expect(ring.accepts(1, reportsPerStep: stride, at: time) == (i % stride == 0))
                #expect(ring.accepts(1, reportsPerStep: stride, at: time) == false)
                #expect(ring.accepts(-1, reportsPerStep: stride, at: time - 0.0005) == false)
            }
        }
    }

    @Test func ringCountsRawReportsEvenWithinOneFrame() {
        for stride in 1...8 {
            var ring = TrackballRingSteps()
            for i in 0..<64 {
                let accepted = ring.accepts(1, reportsPerStep: stride, at: 1 + Double(i) / 1000)
                #expect(accepted == ((i + 1) % stride == 0))
            }
        }
    }

    @Test func fiveReportsAreRequiredAfterEveryTurn() {
        var ring = TrackballRingSteps()
        var time = 0.0
        func send(_ sign: Int, _ count: Int) -> Int {
            var total = 0
            for _ in 0..<count {
                time += 0.35
                if ring.accepts(sign, reportsPerStep:5, at:time) { total += 1 }
            }
            return total
        }
        #expect(send(1,4) == 0)
        #expect(send(-1,4) == 0)
        #expect(send(1,4) == 0)
        time += 2
        #expect(send(1,4) == 0)
        #expect(send(1,1) == 1)
        #expect(send(1,10) == 2)
    }

    @Test func horizontalBallScrubUsesFrameRateAndSignedFractions() {
        var scrub = TrackballVideoScrub()
        func move(_ x: Double, fps: Double = 25, speed: Double = 1) -> Int {
            let sample = PointingMotionSample(x:x, y:100, time:1, calibration:.init(strokeUnits:1200))
            return scrub.frames(sample, fps:fps, speed:speed)
        }
        #expect(move(0) == 0)
        #expect(move(47) == 0)
        #expect(move(-4) == 0)
        #expect(move(5) == 1)
        #expect(move(-96) == -2)
        #expect(move(20,fps:60) == 1)
        #expect(move(40,fps:60,speed:0.5) == 1)
    }

    @Test func sensitivityDefaults() {
        let config = Config()
        #expect(!config.trackballRingZoom)
        #expect(config.trackballPanSpeed == 0.6)
        #expect(config.trackballRollerStep == 2)
        #expect(config.trackballZoomSpeed == 3.6)
    }
}
