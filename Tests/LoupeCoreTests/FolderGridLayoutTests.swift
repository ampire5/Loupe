import Foundation
import XCTest
import LoupeCore

final class FolderGridLayoutTests: XCTestCase {
    func testPosterLayoutMatchesNativeGrid() {
        let layout = FolderGridLayout(viewportSize: CGSize(width: 800, height: 400),
                                      totalCount: 17, folderCount: 5, folded: false, preferences: .init())
        XCTAssertEqual(layout.pad, 20)
        XCTAssertEqual(layout.top, 10)
        XCTAssertEqual(layout.photos.columns, 4)
        XCTAssertEqual(layout.photos.width, 181)
        XCTAssertEqual(layout.photos.media, 181 / 1.5, accuracy: 0.001)
        XCTAssertEqual(layout.photos.row, 181 / 1.5 + 40, accuracy: 0.001)
        XCTAssertEqual(layout.folders.row, layout.photos.row, accuracy: 0.001)
        XCTAssertEqual(layout.photoY, 2 * layout.folders.row + 32, accuracy: 0.001)
        XCTAssertEqual(layout.extent, 865)
    }

    func testOverlayUsesSameSpaceForFoldersAndPhotos() {
        for square in [false, true] {
            for metadata in [false, true] {
                let grid = FolderGridLayout(viewportSize: CGSize(width: 1100, height: 500),
                    totalCount: 20, folderCount: 10, folded: false,
                    preferences: .init(square: square, captionPlacement: .photo, metadata: metadata))
                XCTAssertEqual(grid.folders, grid.photos)
                XCTAssertTrue(grid.folders.overlay)
                XCTAssertEqual(grid.folderGap, grid.photoGap)
            }
        }
    }

    func testNativeFolderCoverAspectDoesNotFollowPhotoSquareMode() {
        let layout = FolderGridLayout(
            viewportSize: CGSize(width: 800, height: 400), totalCount: 17, folderCount: 5, folded: false,
            preferences: .init(square: true, independentFolderCoverAspect: true)
        )
        XCTAssertEqual(layout.photos.media, layout.photos.width, accuracy: 0.001)
        XCTAssertEqual(layout.folders.media, layout.folders.width / 1.5, accuracy: 0.001)
    }

    func testFoldedFoldersDoNotAffectLayoutExtent() {
        let layout = FolderGridLayout(viewportSize: CGSize(width: 800, height: 600),
                                      totalCount: 10_003, folderCount: 10_000, folded: true, preferences: .init())
        XCTAssertEqual(layout.photoY, 32)
        XCTAssertEqual(layout.extent, 600)
    }

    func testNarrowViewportAndAutomaticCaptionPlacement() {
        let layout = FolderGridLayout(
            viewportSize: CGSize(width: 202, height: 80), totalCount: 5, folderCount: 0, folded: false,
            preferences: .init(square: true, captionPlacement: .auto, metadata: true), referenceWidth: 1400
        )
        XCTAssertEqual(layout.pad, 35)
        XCTAssertEqual(layout.photos.columns, 1)
        XCTAssertEqual(layout.photos.width, 132)
        XCTAssertEqual(layout.photos.media, 132)
        XCTAssertTrue(layout.photos.overlay)
        XCTAssertEqual(layout.photos.row, 136)
    }

    func testPhotoModeRespectsExplicitNamePlacementAndIndependentMetadata() {
        func metrics(_ square: Bool, _ names: FolderGridLayout.CaptionPlacement, _ metadata: Bool) -> FolderGridLayout.Metrics {
            FolderGridLayout(viewportSize: CGSize(width: 850, height: 500), totalCount: 20,
                folderCount: 0, folded: false, preferences: .init(square: square, captionPlacement: names, metadata: metadata)).photos
        }
        let square = metrics(true, .auto, true)
        XCTAssertTrue(square.overlay)
        XCTAssertEqual(square.row - square.media, FolderGridLayout.squareGap)
        XCTAssertEqual(square.width, square.media)
        XCTAssertGreaterThan(metrics(true, .below, true).row, square.row)
        XCTAssertFalse(metrics(false, .auto, true).overlay)
        XCTAssertFalse(metrics(true, .below, true).overlay)
        XCTAssertTrue(metrics(false, .photo, true).overlay)
        XCTAssertEqual(metrics(true, .off, true).row, metrics(true, .off, false).row)
        XCTAssertEqual(metrics(false, .off, true).row, metrics(false, .off, false).row + 17)
    }

    func testUnlinkedFolderCardsAndListResizeIndependently() {
        let viewport = CGSize(width: 1000, height: 100)
        let cards = FolderGridLayout(
            viewportSize: viewport, totalCount: 7, folderCount: 7, folded: false,
            preferences: .init(folderTarget: 310, linked: false, folderStyle: .cards, captionPlacement: .off)
        )
        let list = FolderGridLayout(
            viewportSize: viewport, totalCount: 7, folderCount: 7, folded: false,
            preferences: .init(folderTarget: 110, linked: false, folderStyle: .list, captionPlacement: .off)
        )
        XCTAssertEqual(cards.photos, list.photos)
        XCTAssertEqual(cards.folders.columns, 2)
        XCTAssertEqual(cards.folders.media, 94)
        XCTAssertEqual(cards.folders.row, 122)
        XCTAssertEqual(list.folders.columns, 1)
        XCTAssertEqual(list.folders.width, 950)
        XCTAssertEqual(list.folders.media, 24)
        XCTAssertEqual(list.folders.row, 34)
        XCTAssertEqual(list.photoY, 238)
    }

    func testVeryLongListingUsesFiniteMetrics() {
        let layout = FolderGridLayout(viewportSize: CGSize(width: 8, height: 100),
                                      totalCount: Int.max, folderCount: 2, folded: false, preferences: .init())
        XCTAssertEqual(layout.photos.columns, 1)
        XCTAssertEqual(layout.photos.width, 1)
        XCTAssertTrue(layout.extent.isFinite)
        XCTAssertGreaterThan(layout.extent, CGFloat(Int.max))
    }
}
