import CoreGraphics
import Testing
@testable import LoupeCore

struct PhotoComparisonTests {
    private func pair(_ second: CGSize = CGSize(width: 3000, height: 2000)) -> PhotoComparison {
        let viewport = CGSize(width: 900, height: 600)
        return PhotoComparison(
            ViewTransform(imageSize: CGSize(width: 6000, height: 4000), viewSize: viewport),
            ViewTransform(imageSize: second, viewSize: viewport)
        )
    }

    @Test func proportionalPhotosStartAtTheSameDisplayedSize() {
        let comparison = pair()
        #expect(comparison.isLinked)
        #expect(comparison[.left].scale == 0.15)
        #expect(comparison[.right].scale == 0.30)
    }

    @Test func linkedActualSizeAndFitUseEachPhotosOwnPixelsAndKeepFraming() {
        var comparison = pair()
        comparison.setZoomPreset(.actualSize, from: .left)
        #expect(comparison[.left].scale == 1)
        #expect(comparison[.right].scale == 1)
        #expect(comparison.isLinked)
        comparison.pan(from: .left, by: CGVector(dx: 120, dy: -75))
        let leftCenter = comparison[.left].center, rightCenter = comparison[.right].center

        comparison.setZoomPreset(.fit, from: .right)
        #expect(comparison[.left].scale == 0.15)
        #expect(comparison[.right].scale == 0.30)
        comparison.resize(left: .init(width: 720, height: 480), right: .init(width: 721, height: 480))
        #expect(comparison[.left].scale == 0.12)
        #expect(comparison[.right].scale == 0.24)

        comparison.setZoomPreset(.actualSize, from: .right)
        #expect(comparison[.left].center == leftCenter)
        #expect(comparison[.right].center == rightCenter)
        #expect(comparison.isLinked)
    }

    @Test func anExactZoomOnTheLonePreviewSurvivesItsCompanionsArrival() {
        let empty = ViewTransform(imageSize: .zero, viewSize: CGSize(width: 900, height: 600))
        var comparison = PhotoComparison(empty, empty)
        let first = CGSize(width: 6000, height: 4000)
        comparison.updateImages(left: first, right: nil)
        comparison.setZoomPreset(.actualSize, from: .left)
        comparison.updateImages(left: first, right: CGSize(width: 3000, height: 1000))
        #expect(comparison[.left].scale == 1)
        #expect(comparison[.right].scale == 0.30)
        #expect(!comparison.isLinked)
        comparison.setZoomPreset(.actualSize, from: .right)
        comparison.setZoomPreset(.fit, from: .left)
        #expect(comparison[.left].scale == 0.15)
        #expect(comparison[.right].scale == 1)
        #expect(!comparison.isLinked)
    }

    @Test func resizingClampsTheManualPaneWithoutMovingItsLinkedActualSizePreset() {
        var comparison = pair()
        comparison.isLinked = false
        comparison.zoom(from: .left, by: 0.0001, anchor: CGPoint(x: 450, y: 300))
        comparison.setZoomPreset(.actualSize, from: .right)
        comparison.isLinked = true
        comparison.resize(left: .init(width: 1800, height: 1200), right: .init(width: 1800, height: 1200))
        #expect(comparison[.left].scale == 0.075)
        #expect(comparison[.right].scale == 1)
        #expect(comparison.isLinked)
    }

    @Test(arguments: [false, true], PhotoComparison.Side.allCases)
    func roundedResizeSupportsAutomaticLinkingAndScaleMatching(portrait: Bool, active: PhotoComparison.Side) {
        let viewport = CGSize(width: 900, height: 900)
        let original = portrait ? CGSize(width: 4000, height: 6000) : CGSize(width: 6000, height: 4000)
        let resized = portrait ? CGSize(width: 1999, height: 3000) : CGSize(width: 3000, height: 1999)
        let empty = ViewTransform(imageSize: .zero, viewSize: viewport)
        var comparison = PhotoComparison(empty, empty)
        comparison.updateImages(left: original, right: resized)
        #expect(comparison.isLinked)

        comparison.isLinked = false
        let center = CGPoint(x: 450, y: 450)
        comparison.zoom(from: active, by: 2, anchor: center)
        #expect(comparison.canMatchScale(from: active))
        comparison.matchScale(from: active)
        let left = comparison[.left], right = comparison[.right]
        #expect(abs(left.imageSize.width * left.scale - right.imageSize.width * right.scale) < 0.001)
    }

    @Test func scaleMatchingRejectsAspectDifferencesBeyondRounding() {
        let cropped = pair(CGSize(width: 3000, height: 1998))
        #expect(!cropped.isLinked)
        #expect(cropped.matchScaleLimit(from: .left) == .differentProportions)

        let viewport = CGSize(width: 900, height: 600)
        let icons = PhotoComparison(
            ViewTransform(imageSize: CGSize(width: 16, height: 16), viewSize: viewport),
            ViewTransform(imageSize: CGSize(width: 16, height: 15), viewSize: viewport)
        )
        #expect(!icons.isLinked)
        #expect(icons.matchScaleLimit(from: .right) == .differentProportions)
    }

    @Test(arguments: PhotoComparison.Side.allCases)
    func firstPreviewCanBeFramedWhileTheOtherIsUnavailable(first: PhotoComparison.Side) {
        let viewport = CGSize(width: 900, height: 600)
        let empty = ViewTransform(imageSize: .zero, viewSize: viewport)
        let large = CGSize(width: 6000, height: 4000)
        let small = CGSize(width: 3000, height: 2000)
        var comparison = PhotoComparison(empty, empty)
        comparison.updateImages(left: first == .left ? large : nil, right: first == .right ? large : nil)
        #expect(!comparison.bothAvailable)
        #expect(!comparison.canMatchScale(from: first))
        let fit = comparison[first]
        comparison.zoom(from: first, by: 2, anchor: CGPoint(x: 450, y: 300))
        comparison.pan(from: first, by: CGVector(dx: 100, dy: 50))
        let framed = comparison[first]
        #expect(framed.scale == fit.scale * 2)
        #expect(framed.center != fit.center)
        comparison.updateImages(left: first == .left ? large : small, right: first == .right ? large : small)
        #expect(comparison.bothAvailable)
        #expect(!comparison.isLinked)
        #expect(comparison[first] == framed)
        #expect(comparison[first.other].mode == .fit)
    }

    @Test func untouchedPreviewLinksWhenTheSecondArrives() {
        let viewport = CGSize(width: 900, height: 600)
        var comparison = PhotoComparison(ViewTransform(imageSize: .zero, viewSize: viewport),
                                         ViewTransform(imageSize: .zero, viewSize: viewport))
        let left = CGSize(width: 6000, height: 4000)
        comparison.updateImages(left: left, right: nil)
        comparison.pan(from: .left, by: CGVector(dx: 10, dy: 10))
        comparison.zoom(from: .right, by: 2, anchor: .zero)
        comparison.updateImages(left: left, right: CGSize(width: 3000, height: 2000))
        #expect(comparison.isLinked)
        #expect(comparison[.left] == pair()[.left])
        #expect(comparison[.right] == pair()[.right])
    }

    @Test func matchingUsesTheActivePhotoAsReference() {
        var comparison = pair()
        comparison.isLinked = false
        comparison.zoom(from: .right, by: 2, anchor: CGPoint(x: 450, y: 300))
        comparison.matchScale(from: .right)
        #expect(comparison[.right].scale == 0.60)
        #expect(comparison[.left].scale == 0.30)
        #expect(!comparison.isLinked)
    }

    @Test func linkedPanStopsBothAtTheFirstEdge() {
        var comparison = pair()
        let anchor = CGPoint(x: 450, y: 300)
        comparison.zoom(from: .left, by: 2, anchor: anchor)
        comparison.isLinked = false
        comparison.pan(from: .right, by: CGVector(dx: 400, dy: 0))
        comparison.isLinked = true
        comparison.pan(from: .left, by: CGVector(dx: 100, dy: 50))
        let left = comparison[.left].viewPoint(forImage: .zero)
        let right = comparison[.right].viewPoint(forImage: .zero)
        #expect(abs(left.x + 400) < 0.001)
        #expect(abs(right.x) < 0.001)
        #expect(abs(left.y + 250) < 0.001)
        #expect(abs(right.y + 250) < 0.001)
    }

    @Test func relinkingRetainsTheManualAlignmentAndScaleRatio() {
        var comparison = pair(CGSize(width: 3000, height: 1000))
        #expect(!comparison.isLinked)
        let anchor = CGPoint(x: 450, y: 300)
        comparison.zoom(from: .left, by: 2, anchor: anchor)
        comparison.pan(from: .left, by: CGVector(dx: 100, dy: 0))
        let left = comparison[.left]
        let right = comparison[.right]
        comparison.isLinked = true
        #expect(comparison[.left] == left)
        #expect(comparison[.right] == right)
        comparison.zoom(from: .right, by: 2, anchor: anchor)
        #expect(abs(comparison[.left].scale - 0.60) < 0.001)
        #expect(abs(comparison[.right].scale - 0.60) < 0.001)
        #expect(abs(comparison[.left].center.x - left.center.x) < 0.001)
    }

    @Test func sharedZoomStopsAtTheFirstScaleLimit() {
        var comparison = pair()
        comparison.zoom(from: .left, by: 1000, anchor: CGPoint(x: 450, y: 300))
        #expect(comparison[.left].scale == 32)
        #expect(comparison[.right].scale == 64)
    }

    @Test func resizeKeepsMatchedWidthsWhenTheViewportsRoundDifferently() {
        var comparison = pair()
        comparison.resize(left: CGSize(width: 800, height: 600), right: CGSize(width: 801, height: 600))
        let left = comparison[.left], right = comparison[.right]
        #expect(abs(left.imageSize.width * left.scale - 800) < 0.001)
        #expect(abs(right.imageSize.width * right.scale - 800) < 0.001)
    }

    @Test func matchingCanEnlargeTheSmallPhotoWhenOrdinaryFitCannotReachTheOtherPhoto() {
        let viewport = CGSize(width: 900, height: 600)
        let comparison = PhotoComparison(
            ViewTransform(imageSize: CGSize(width: 6000, height: 4000), viewSize: viewport, fitUpscale: false),
            ViewTransform(imageSize: CGSize(width: 150, height: 100), viewSize: viewport, fitUpscale: false)
        )
        #expect(comparison.isLinked)
        #expect(abs(comparison[.left].scale - 0.0375) < 0.001)
        #expect(abs(comparison[.right].scale - 1.5) < 0.001)
    }

    @Test func linkedPanReversesImmediatelyAtAnEdge() {
        var comparison = pair()
        comparison.zoom(from: .left, by: 2, anchor: CGPoint(x: 450, y: 300))
        comparison.pan(from: .left, by: CGVector(dx: -1000, dy: 0))
        comparison.pan(from: .right, by: CGVector(dx: 30, dy: 0))
        #expect(abs(comparison[.left].viewPoint(forImage: .zero).x + 870) < 0.001)
        #expect(abs(comparison[.right].viewPoint(forImage: .zero).x + 870) < 0.001)
    }
}
