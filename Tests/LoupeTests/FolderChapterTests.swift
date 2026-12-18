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
        intent.update(progress: 0.61)
        #expect(!intent.held)
        intent.update(progress: 0.62)
        #expect(intent.held)
        intent.update(progress: 1)
        #expect(intent.held)
        intent.update(progress: 0.40)
        #expect(!intent.held)
        intent.reset()
        #expect(!intent.held)
        #expect(intent.begin(delta: 10, fresh: true, ended: false, folder: folder) == false)
    }
}
