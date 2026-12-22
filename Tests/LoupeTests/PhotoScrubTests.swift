import Foundation
import Testing
@testable import Loupe

@Suite struct PhotoScrubTests {
    @Test func endpointsRemainHeldAndCanReverse() {
        let scrub = PhotoScrub(fraction: 0)
        #expect(scrub.sample(at: 10, durationMS: 600) == .init(fraction: 0, held: true))
        #expect(!scrub.sample(at: 20, durationMS: 600).finished)

        scrub.set(1)
        #expect(scrub.sample(at: 21, durationMS: 600) == .init(fraction: 1, held: true))
        #expect(!scrub.sample(at: 22, durationMS: 600).finished)
        // Holding at either endpoint does not discard the old or new photo.
        scrub.set(0.42)
        #expect(scrub.sample(at: 25, durationMS: 600).fraction == 0.42)
        scrub.set(0)
        #expect(scrub.sample(at: 30, durationMS: 600).fraction == 0)
    }

    @Test func releaseContinuesFromFractionOnPresentationClock() {
        let scrub = PhotoScrub(fraction: 0.4)
        scrub.release()
        #expect(scrub.sample(at: 100, durationMS: 1000) == .init(fraction: 0.4, held: false))
        let continuing = scrub.sample(at: 100.2, durationMS: 1000)
        #expect(abs(continuing.fraction - 0.6) < 1e-9 && !continuing.finished)
        scrub.release() // Releasing again must not restart playback.
        #expect(scrub.sample(at: 100.8, durationMS: 1000).finished)
    }

    @Test func releaseAtOneCompletesAndRecaptureRemainsContinuous() {
        let scrub = PhotoScrub(fraction: 1)
        scrub.release()
        #expect(scrub.sample(at: 10, durationMS: 600).finished)
        scrub.set(0.65)
        #expect(scrub.isHeld)
        #expect(scrub.sample(at: 45, durationMS: 600) == .init(fraction: 0.65, held: true))
        scrub.release()
        #expect(scrub.sample(at: 100, durationMS: 600).fraction == 0.65)
    }

    @Test func outOfRangeAndInvalidInputUseSafeFractionsAndIdentity() {
        let scrub = PhotoScrub(fraction: -2)
        #expect(scrub.fraction == 0)
        scrub.set(3)
        #expect(scrub.fraction == 1)
        scrub.set(.nan)
        #expect(scrub.fraction == 1)
        #expect(scrub == scrub)
        #expect(scrub != PhotoScrub(fraction: 1))
    }
}

extension PhotoScrubTests {
    @Test func aVerticalStartNeverNavigatesEvenAfterTurning() {
        var drag = PhotoScrubGesture(start:.zero,width:1000)
        #expect(drag.move(to:.init(x:2,y:2),layout:true) == .pending)
        #expect(drag.move(to:.init(x:0,y:32),layout:true) == .zoom)
        #expect(drag.move(to:.init(x:90,y:33),layout:true) == .layout(1))
        #expect(drag.move(to:.init(x:-90,y:33),layout:true) == .layout(-2))
        var normal = PhotoScrubGesture(start:.zero,width:1000)
        #expect(normal.move(to:.init(x:0,y:32),layout:false) == .zoom)
        #expect(normal.move(to:.init(x:130,y:32),layout:false) == .zoom)
    }

    @Test func shortHorizontalTravelAndDiagonalNoiseNeverStartNavigation() {
        var drag = PhotoScrubGesture(start:.zero,width:1000)
        for x: CGFloat in [5,12,-16,20,-20,0] {
            #expect(drag.move(to:.init(x:x,y:0),layout:true) == .pending)
        }
        #expect(drag.move(to:.init(x:28,y:25),layout:true) == .pending)
        #expect(drag.move(to:.init(x:21,y:0),layout:true) == .scrub(1,1.0/350))
        #expect(drag.fraction(at:.init(x:194,y:0)) < 0.5)
        #expect(drag.fraction(at:.init(x:195,y:0)) == 0.5)
        #expect(drag.fraction(at:.init(x:9,y:0)) == 0)
    }

    @Test func aHorizontalStartScrubsTheSamePairInBothDirections() {
        for sign in [-1,1] {
            var drag = PhotoScrubGesture(start:.zero,width:1000)
            #expect(drag.move(to:.init(x:CGFloat(sign)*195,y:0),layout:true) == .scrub(sign,0.5))
            #expect(drag.move(to:.init(x:CGFloat(sign)*370,y:70),layout:true) == .scrub(sign,1))
            #expect(drag.move(to:.init(x:CGFloat(sign)*90,y:75),layout:true) == .scrub(sign,0.2))
            #expect(drag.move(to:.zero,layout:true) == .scrub(sign,0))
        }
    }
}
