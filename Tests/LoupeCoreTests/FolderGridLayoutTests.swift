import Foundation
import Testing
import LoupeCore

struct FolderGridLayoutTests {
    @Test func testPosterLayoutMatchesNativeGrid() {
        let layout = FolderGridLayout(viewportSize: CGSize(width: 800, height: 400),
                                      totalCount: 17, folderCount: 5, folded: false, preferences: .init())
        #expect(layout.pad == 20)
        #expect(layout.top == 10)
        #expect(layout.photos.columns == 4)
        #expect(layout.photos.width == 181)
        #expect(abs(layout.photos.media - (181 / 1.5)) <= 0.001)
        #expect(abs(layout.photos.row - (181 / 1.5 + 40)) <= 0.001)
        #expect(abs(layout.folders.row - (layout.photos.row)) <= 0.001)
        #expect(abs(layout.photoY - (2 * layout.folders.row + 32)) <= 0.001)
        #expect(layout.extent == 865)
    }

    @Test func testOverlayUsesSameSpaceForFoldersAndPhotos() {
        for square in [false, true] {
            for metadata in [false, true] {
                let grid = FolderGridLayout(viewportSize: CGSize(width: 1100, height: 500),
                    totalCount: 20, folderCount: 10, folded: false,
                    preferences: .init(square: square, captionPlacement: .photo, metadata: metadata))
                #expect(grid.folders == grid.photos)
                #expect(grid.folders.overlay)
                #expect(grid.folderGap == grid.photoGap)
            }
        }
    }

    @Test func testNativeFolderCoverAspectDoesNotFollowPhotoSquareMode() {
        let layout = FolderGridLayout(
            viewportSize: CGSize(width: 800, height: 400), totalCount: 17, folderCount: 5, folded: false,
            preferences: .init(square: true, independentFolderCoverAspect: true)
        )
        #expect(abs(layout.photos.media - (layout.photos.width)) <= 0.001)
        #expect(abs(layout.folders.media - (layout.folders.width / 1.5)) <= 0.001)
    }

    @Test func testFoldedFoldersDoNotAffectLayoutExtent() {
        let layout = FolderGridLayout(viewportSize: CGSize(width: 800, height: 600),
                                      totalCount: 10_003, folderCount: 10_000, folded: true, preferences: .init())
        #expect(layout.photoY == 32)
        #expect(layout.extent == 600)
    }

    @Test func testNarrowViewportAndAutomaticCaptionPlacement() {
        let layout = FolderGridLayout(
            viewportSize: CGSize(width: 202, height: 80), totalCount: 5, folderCount: 0, folded: false,
            preferences: .init(square: true, captionPlacement: .auto, metadata: true), referenceWidth: 1400
        )
        #expect(layout.pad == 35)
        #expect(layout.photos.columns == 1)
        #expect(layout.photos.width == 132)
        #expect(layout.photos.media == 132)
        #expect(layout.photos.overlay)
        #expect(layout.photos.row == 136)
    }

    @Test func testPhotoModeRespectsExplicitNamePlacementAndIndependentMetadata() {
        func metrics(_ square: Bool, _ names: FolderGridLayout.CaptionPlacement, _ metadata: Bool) -> FolderGridLayout.Metrics {
            FolderGridLayout(viewportSize: CGSize(width: 850, height: 500), totalCount: 20,
                folderCount: 0, folded: false, preferences: .init(square: square, captionPlacement: names, metadata: metadata)).photos
        }
        let square = metrics(true, .auto, true)
        #expect(square.overlay)
        #expect(square.row - square.media == FolderGridLayout.squareGap)
        #expect(square.width == square.media)
        #expect(metrics(true, .below, true).row > square.row)
        #expect(!metrics(false, .auto, true).overlay)
        #expect(!metrics(true, .below, true).overlay)
        #expect(metrics(false, .photo, true).overlay)
        #expect(metrics(true, .off, true).row == metrics(true, .off, false).row)
        #expect(metrics(false, .off, true).row == metrics(false, .off, false).row + 17)
    }

    @Test func testUnlinkedFolderCardsAndListResizeIndependently() {
        let viewport = CGSize(width: 1000, height: 100)
        let cards = FolderGridLayout(
            viewportSize: viewport, totalCount: 7, folderCount: 7, folded: false,
            preferences: .init(folderTarget: 310, linked: false, folderStyle: .cards, captionPlacement: .off)
        )
        let list = FolderGridLayout(
            viewportSize: viewport, totalCount: 7, folderCount: 7, folded: false,
            preferences: .init(folderTarget: 110, linked: false, folderStyle: .list, captionPlacement: .off)
        )
        #expect(cards.photos == list.photos)
        #expect(cards.folders.columns == 2)
        #expect(cards.folders.media == 94)
        #expect(cards.folders.row == 122)
        #expect(list.folders.columns == 1)
        #expect(list.folders.width == 950)
        #expect(list.folders.media == 24)
        #expect(list.folders.row == 34)
        #expect(list.photoY == 238)
    }

    @Test func testVeryLongListingUsesFiniteMetrics() {
        let layout = FolderGridLayout(viewportSize: CGSize(width: 8, height: 100),
                                      totalCount: Int.max, folderCount: 2, folded: false, preferences: .init())
        #expect(layout.photos.columns == 1)
        #expect(layout.photos.width == 1)
        #expect(layout.extent.isFinite)
        #expect(layout.extent > CGFloat(Int.max))
    }
}
