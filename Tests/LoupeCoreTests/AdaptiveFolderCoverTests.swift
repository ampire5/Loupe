import CoreGraphics
import XCTest
import LoupeCore

final class AdaptiveFolderCoverTests: XCTestCase {
    func testPortraitsFillCoverSideBySideWithoutVerticalCropping() {
        let bounds = CGRect(x: 4, y: 11, width: 150, height: 100)
        let slots = AdaptiveFolderCover.cells(aspects: [0.5, 0.5, 0.5], in: bounds)
        XCTAssertEqual(slots, (0..<3).map { CGRect(x: 4 + 50 * $0, y: 11, width: 50, height: 100) })
    }

    func testLandscapesFillCoverInRows() {
        let bounds = CGRect(x: 0, y: 0, width: 120, height: 100)
        let slots = AdaptiveFolderCover.cells(aspects: [2.4, 2.4], in: bounds)
        XCTAssertEqual(slots, [CGRect(x: 0, y: 0, width: 120, height: 50),
                               CGRect(x: 0, y: 50, width: 120, height: 50)])
    }

    func testMixedAspectsTileAllSpaceWithoutOverlap() {
        let bounds = CGRect(x: 5, y: 8, width: 157, height: 109)
        for count in 1...4 {
            let slots = AdaptiveFolderCover.cells(aspects: Array([0.52, 2.4, 1.34, 0.77].prefix(count)), in: bounds)
            XCTAssertEqual(slots.count, count)
            XCTAssertEqual(slots.reduce(0) { $0 + $1.width * $1.height }, bounds.width * bounds.height, accuracy: 0.001)
            for (i, first) in slots.enumerated() {
                XCTAssertGreaterThan(first.width, 0)
                XCTAssertGreaterThan(first.height, 0)
                for second in slots.dropFirst(i + 1) {
                    let overlap = first.intersection(second)
                    if !overlap.isNull { XCTAssertEqual(overlap.width * overlap.height, 0, accuracy: 0.001) }
                }
            }
        }
    }

    func testTabRetainsPrimaryAndOnlyAddsHelpfulImages() {
        let size = CGSize(width: 150, height: 100)
        XCTAssertEqual(AdaptiveFolderCover.tabIndices(aspects: [1.5, 0.5, 0.5], size: size), [0])
        XCTAssertEqual(AdaptiveFolderCover.tabIndices(aspects: [0.75, 1.5, 0.75], size: size), [0, 2])
        XCTAssertEqual(AdaptiveFolderCover.tabIndices(aspects: [0.5, 0.5, 0.5], size: size), [0, 1, 2])
        XCTAssertEqual(AdaptiveFolderCover.tabIndices(aspects: [0.8, 0.8, 0.8, 0.8],
                                                     size: CGSize(width: 242, height: 72)), [0, 1, 2, 3])
        XCTAssertTrue(AdaptiveFolderCover.tabIndices(aspects: [], size: size).isEmpty)
    }
}
