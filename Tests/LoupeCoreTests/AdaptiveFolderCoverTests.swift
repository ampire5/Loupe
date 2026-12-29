import CoreGraphics
import Testing
import LoupeCore

struct AdaptiveFolderCoverTests {
    @Test func testPortraitsFillCoverSideBySideWithoutVerticalCropping() {
        let bounds = CGRect(x: 4, y: 11, width: 150, height: 100)
        let slots = AdaptiveFolderCover.cells(aspects: [0.5, 0.5, 0.5], in: bounds)
        let expected = (0..<3).map { CGRect(x: 4 + 50 * $0, y: 11, width: 50, height: 100) }
        #expect(slots == expected)
    }

    @Test func testLandscapesFillCoverInRows() {
        let bounds = CGRect(x: 0, y: 0, width: 120, height: 100)
        let slots = AdaptiveFolderCover.cells(aspects: [2.4, 2.4], in: bounds)
        #expect(slots == [CGRect(x: 0, y: 0, width: 120, height: 50),
                               CGRect(x: 0, y: 50, width: 120, height: 50)])
    }

    @Test func testMixedAspectsTileAllSpaceWithoutOverlap() {
        let bounds = CGRect(x: 5, y: 8, width: 157, height: 109)
        for count in 1...4 {
            let slots = AdaptiveFolderCover.cells(aspects: Array([0.52, 2.4, 1.34, 0.77].prefix(count)), in: bounds)
            #expect(slots.count == count)
            let area = slots.reduce(CGFloat.zero) { $0 + $1.width * $1.height }
            #expect(abs(area - bounds.width * bounds.height) <= 0.001)
            for (i, first) in slots.enumerated() {
                #expect(first.width > 0)
                #expect(first.height > 0)
                for second in slots.dropFirst(i + 1) {
                    let overlap = first.intersection(second)
                    if !overlap.isNull { #expect(abs(overlap.width * overlap.height) <= 0.001) }
                }
            }
        }
    }

    @Test func testTabRetainsPrimaryAndOnlyAddsHelpfulImages() {
        let size = CGSize(width: 150, height: 100)
        #expect(AdaptiveFolderCover.tabIndices(aspects: [1.5, 0.5, 0.5], size: size) == [0])
        #expect(AdaptiveFolderCover.tabIndices(aspects: [0.75, 1.5, 0.75], size: size) == [0, 2])
        #expect(AdaptiveFolderCover.tabIndices(aspects: [0.5, 0.5, 0.5], size: size) == [0, 1, 2])
        #expect(AdaptiveFolderCover.tabIndices(aspects: [0.8, 0.8, 0.8, 0.8],
                                                     size: CGSize(width: 242, height: 72)) == [0, 1, 2, 3])
        #expect(AdaptiveFolderCover.tabIndices(aspects: [], size: size).isEmpty)
    }
}
