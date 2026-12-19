import Foundation
import Testing
@testable import Loupe

struct FolderChapterTests {
    @Test func wheelBurstCanRevealAfterScrollingInsideFolder() {
        var burst = ChapterWheelBurst()
        let fresh0 = burst.event(at: 1)
        #expect(fresh0)
        let fresh1 = burst.event(at: 1.05)
        #expect(!fresh1)
        #expect(burst.canReveal)
        burst.revealed()
        let fresh2 = burst.event(at: 1.10)
        #expect(!fresh2)
        #expect(!burst.canReveal)
        let fresh3 = burst.event(at: 1.40)
        #expect(fresh3)
        #expect(burst.canReveal)
    }

    @Test func wheelNeedsFreshTravelAfterDivider() {
        var travel = ChapterTravel()
        let first = travel.move(2000, height: 600, phased: false, fresh: true, ready: false)
        #expect(first == ChapterTravel.header)
        for _ in 0..<30 {
            let coast = travel.move(80, height: 600, phased: false, fresh: false, ready: true)
            #expect(coast == ChapterTravel.header)
        }
        let next = travel.move(80, height: 600, phased: false, fresh: true, ready: true)
        #expect(next == ChapterTravel.header + 80)
        let commit = travel.move(600, height: 600, phased: false, fresh: false, ready: true)
        #expect(commit == ChapterTravel.header + 600)
    }

    @Test func directGestureDoesNotArmWheelCoast() {
        var travel = ChapterTravel()
        _ = travel.move(100, height: 600, phased: true, fresh: true, ready: false)
        let preview = travel.move(120, height: 600, phased: true, fresh: true, ready: true)
        let coast = travel.move(800, height: 600, phased: false, fresh: false, ready: true)
        #expect(coast == preview)
    }

    @Test func directTravelTracksPointsAndReverses() {
        var travel = ChapterTravel()
        let first = travel.move(44, height: 600, phased: true, fresh: true, ready: false)
        #expect(first == 44)
        let divider = travel.move(50, height: 600, phased: true, fresh: false, ready: false)
        #expect(divider == ChapterTravel.header)
        let preview = travel.move(300, height: 600, phased: true, fresh: false, ready: true)
        #expect(preview == divider + 300)
        let reverse = travel.move(-125, height: 600, phased: true, fresh: false, ready: true)
        #expect(reverse == preview - 125)
        let back = travel.move(-500, height: 600, phased: true, fresh: true, ready: true)
        #expect(back == 0)
    }

    @Test func continuingDoesNotCommitBeforeLastRowExits() {
        for height: CGFloat in [318, 600, 1500] {
            var travel = ChapterTravel()
            _ = travel.move(1000, height: height, phased: true, fresh: true, ready: false)
            let almost = travel.move(height - 1, height: height, phased: true, fresh: false, ready: true)
            #expect(almost == height + ChapterTravel.header - 1)
            let end = travel.move(1, height: height, phased: true, fresh: false, ready: true)
            #expect(end == height + ChapterTravel.header)
        }
    }
}
