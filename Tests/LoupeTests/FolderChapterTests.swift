import Foundation
import Testing
@testable import Loupe

struct FolderChapterTests {
    private let folder = URL(fileURLWithPath: "/tmp/chapter-current")

    @Test func continuousEdgeTravelCannotStartPreview() {
        var intent = ChapterIntent()
        #expect(intent.begin(delta: 100, fresh: true, ended: false, folder: folder) == false)
        for _ in 0..<20 {
            #expect(intent.begin(delta: 120, fresh: false, ended: false, folder: folder) == false)
        }
        #expect(intent.begin(delta: 0, fresh: false, ended: true, folder: folder) == false)
        #expect(intent.begin(delta: 30, fresh: true, ended: false, folder: folder) == true)
    }

    @Test func directionAndFolderChangesRequireFreshEdgeContact() {
        var intent = ChapterIntent()
        #expect(intent.begin(delta: 10, fresh: true, ended: false, folder: folder) == false)
        #expect(intent.begin(delta: -10, fresh: true, ended: false, folder: folder) == false)
        #expect(intent.begin(delta: -10, fresh: true, ended: false, folder: folder) == true)
        let other = URL(fileURLWithPath: "/tmp/chapter-other")
        #expect(intent.begin(delta: -10, fresh: true, ended: false, folder: other) == false)
    }

    @Test func overviewStartsOnlyOnExplicitFreshInput() {
        var intent = ChapterIntent()
        #expect(intent.begin(delta: 10, fresh: false, ended: false, folder: folder, bypassEdge: true) == false)
        intent.reset()
        #expect(intent.begin(delta: 10, fresh: true, ended: false, folder: folder, bypassEdge: true) == true)
    }

    @Test func previewHoldsAndReversesWithSignedTravel() {
        var intent = ChapterIntent()
        intent.update(progress: 0.51)
        #expect(!intent.held)
        intent.update(progress: 0.52)
        #expect(intent.held)
        intent.update(progress: 1)
        #expect(intent.held)
        intent.update(progress: 0.40)
        #expect(!intent.held)
        intent.reset()
        #expect(!intent.held)
        #expect(intent.begin(delta: 10, fresh: true, ended: false, folder: folder) == false)
    }

    @Test func spinningWheelStaysAtPreviewUntilNewBurst() {
        var travel = ChapterTravel()
        let first = travel.move(2000, height: 600, phased: false, fresh: true, ready: false)
        #expect(first == ChapterTravel.stop)
        for _ in 0..<30 {
            let coast = travel.move(80, height: 600, phased: false, fresh: false, ready: true)
            #expect(coast == ChapterTravel.stop)
        }
        let next = travel.move(80, height: 600, phased: false, fresh: true, ready: true)
        #expect(next > ChapterTravel.stop && next < 1)
        let commit = travel.move(80, height: 600, phased: false, fresh: false, ready: true)
        #expect(commit == 1)
    }

    @Test func directTravelCanContinueOrReverse() {
        var travel = ChapterTravel()
        let preview = travel.move(400, height: 600, phased: true, fresh: true, ready: false)
        #expect(preview > 0.54 && preview < ChapterTravel.stop)
        let commit = travel.move(300, height: 600, phased: true, fresh: false, ready: true)
        #expect(commit == 1)
        travel.rest(held: true)
        let back = travel.move(-500, height: 600, phased: true, fresh: true, ready: true)
        #expect(back == 0)
    }
}
