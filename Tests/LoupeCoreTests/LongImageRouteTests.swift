import Foundation
import Testing
@testable import LoupeCore

struct LongImageRouteTests {
    @Test func exactEdge() {
        #expect(LongImageRoute.step(offset: 0, extent: 230, visible: 100, overlap: 0.1, forward: true) == 90)
        #expect(LongImageRoute.step(offset: 90, extent: 230, visible: 100, overlap: 0.1, forward: true) == 130)
        #expect(LongImageRoute.step(offset: 130, extent: 230, visible: 100, overlap: 0.1, forward: true) == nil)
    }

    @Test func backwardStepStopsAtStart() {
        #expect(LongImageRoute.step(offset: 130, extent: 230, visible: 100, overlap: 0.1, forward: false) == 40)
        #expect(LongImageRoute.step(offset: 40, extent: 230, visible: 100, overlap: 0.1, forward: false) == 0)
        #expect(LongImageRoute.step(offset: 0, extent: 230, visible: 100, overlap: 0.1, forward: false) == nil)
    }

    @Test func alreadyVisibleAndInvalidGeometryDoNotPage() {
        #expect(LongImageRoute.step(offset: 0, extent: 100, visible: 100, overlap: 0.1, forward: true) == nil)
        #expect(LongImageRoute.step(offset: 0, extent: 100, visible: 300, overlap: 0.1, forward: false) == nil)
        #expect(LongImageRoute.step(offset: 0, extent: 100, visible: 0, overlap: 0.1, forward: true) == nil)
        #expect(LongImageRoute.step(offset: .nan, extent: 100, visible: 50, overlap: 0.1, forward: true) == nil)
    }

    @Test func overlapStaysWithinItsSupportedRange() {
        #expect(LongImageRoute.step(offset: 0, extent: 230, visible: 100, overlap: -1, forward: true) == 100)
        #expect(LongImageRoute.step(offset: 0, extent: 230, visible: 100, overlap: .nan, forward: true) == 90)
        let smallStep = LongImageRoute.step(offset: 0, extent: 230, visible: 100, overlap: 1, forward: true)
        #expect(abs((smallStep ?? 0) - 10) < 1e-10)
    }

    @Test func tallPhotoUsesTheCurrentVisibleRect() throws {
        let view = ViewTransform(imageSize: CGSize(width: 720, height: 3_600),
                                 viewSize: CGSize(width: 1_600, height: 1_000))
        let opening = try #require(LongImageRoute(view, rightToLeft: true)).opening(atEnd: false)
        #expect(opening.mode == .fitWidth)
        #expect(abs(opening.visibleRect.minY) < 1e-10)
        let panned = opening.pannedByViewFraction(dx: 0, dy: 0.35)
        let step = try #require(LongImageRoute(panned, rightToLeft: false)?.page(overlap: 0.1, forward: true)).transform
        #expect(step.mode == panned.mode)
        #expect(abs(step.visibleRect.minY - (panned.visibleRect.minY + panned.visibleRect.height * 0.9)) < 1e-10)
    }

    @Test func rotatedPanoramaFollowsReadingDirection() throws {
        let size = ImageOrientation.right.orientedSize(PixelSize(width: 600, height: 3_600))
        let view = ViewTransform(imageSize: CGSize(width: size.width, height: size.height),
                                 viewSize: CGSize(width: 900, height: 600))
        let opening = try #require(LongImageRoute(view, rightToLeft: true)).opening(atEnd: false)
        #expect(opening.mode == .fitHeight)
        #expect(abs(opening.visibleRect.maxX - view.imageSize.width) < 1e-10)
        let step = try #require(LongImageRoute(opening, rightToLeft: true)?.page(overlap: 0.1, forward: true)).transform
        #expect(abs(step.visibleRect.maxX - (opening.visibleRect.maxX - opening.visibleRect.width * 0.9)) < 1e-10)
        let end = try #require(LongImageRoute(view, rightToLeft: true)).opening(atEnd: true)
        #expect(abs(end.visibleRect.minX) < 1e-10)
    }

    @Test func ordinaryAndNearlyVisiblePhotosUseFileNavigation() {
        let ordinary = ViewTransform(imageSize: CGSize(width: 400, height: 600),
                                     viewSize: CGSize(width: 1_600, height: 800))
        let nearlyVisible = ViewTransform(imageSize: CGSize(width: 400, height: 1_000),
                                          viewSize: CGSize(width: 400, height: 950))
        #expect(LongImageRoute(ordinary, rightToLeft: false) == nil)
        #expect(LongImageRoute(nearlyVisible, rightToLeft: false) == nil)
    }

    @Test func subPixelRoundingDoesNotCreateAnotherEdgeStep() {
        let end = Double(130).nextDown
        #expect(LongImageRoute.step(offset: end, extent: 230, visible: 100, overlap: 0.1, forward: true) == nil)
    }

    @Test func resizingKeepsReadingEdgesAndInteriorCentre() throws {
        let view = ViewTransform(imageSize: CGSize(width: 720, height: 3_600),
                                 viewSize: CGSize(width: 1_600, height: 1_000))
        let route = try #require(LongImageRoute(view, rightToLeft: false))
        let viewport = CGSize(width: 1_600, height: 800)
        for end in [false, true] {
            let atEdge = route.opening(atEnd: end)
            let resized = try #require(LongImageRoute(atEdge, rightToLeft: false))
                .preservingEdge(in: atEdge.withViewSize(viewport))
            #expect(abs(end ? resized.visibleRect.maxY - view.imageSize.height : resized.visibleRect.minY) < 1e-10)
        }
        let panned = route.opening(atEnd: false).pannedByViewFraction(dx: 0, dy: 1)
        let resized = try #require(LongImageRoute(panned, rightToLeft: false))
            .preservingEdge(in: panned.withViewSize(viewport))
        #expect(resized.center == panned.center)
    }

    @Test func finalPageReportsEdgeOnTheLandingStep() throws {
        let view = ViewTransform(imageSize: CGSize(width: 720, height: 3_600),
                                 viewSize: CGSize(width: 1_600, height: 1_000))
        let opening = try #require(LongImageRoute(view, rightToLeft: false)).opening(atEnd: true)
        let previous = try #require(LongImageRoute(opening, rightToLeft: false)?.page(overlap: 0.1, forward: false))
        #expect(!previous.atEdge)
        let final = try #require(LongImageRoute(previous.transform, rightToLeft: false)?.page(overlap: 0.1, forward: true))
        #expect(final.atEdge)
        #expect(LongImageRoute(final.transform, rightToLeft: false)?.page(overlap: 0.1, forward: true) == nil)
    }

    @Test func pinnedStripCanMakeAnAlmostVisibleRestoredScanQualify() throws {
        let restored = ViewTransform(imageSize: CGSize(width: 400, height: 1_000),
                                     viewSize: CGSize(width: 400, height: 900),
                                     mode: .fitWidth, center: CGPoint(x: 0.5, y: 0.42))
        #expect(!LongImageRoute.qualifies(restored, projectedHeight: 900))
        #expect(LongImageRoute.qualifies(restored, projectedHeight: 800))

        let projected = restored.withViewSize(CGSize(width: 400, height: 800))
        let route = try #require(LongImageRoute(projected, rightToLeft: false))
        #expect(projected.center == restored.center)
        #expect(route.page(overlap: 0.1, forward: true) != nil)
    }

    @Test func activePanoramaKeepsItsLastScreenAfterTheDrawableShrinks() throws {
        let start = ViewTransform(imageSize: CGSize(width: 2_000, height: 1_000),
                                  viewSize: CGSize(width: 1_000, height: 610))
        let opening = try #require(LongImageRoute(start, rightToLeft: false)).opening(atEnd: false)
        let smaller = opening.withViewSize(CGSize(width: 1_000, height: 550))
        #expect(LongImageRoute(smaller, rightToLeft: false) == nil)

        let active = try #require(LongImageRoute(smaller, rightToLeft: false, alreadyReading: true))
        let page = try #require(active.page(overlap: 0.1, forward: true))
        #expect(page.atEdge)
        #expect(abs(page.transform.visibleRect.maxX - start.imageSize.width) < 1e-10)
        #expect(LongImageRoute(page.transform, rightToLeft: false, alreadyReading: true)?
            .page(overlap: 0.1, forward: true) == nil)

        let fitted = smaller.withMode(.fit)
        #expect(LongImageRoute(fitted, rightToLeft: false, alreadyReading: true)?
            .page(overlap: 0.1, forward: true) == nil)
    }

    @Test func fingerPanOwnsTheTransformThroughItsTerminalPhysicalPhase() {
        var ownership = LongImageScrollOwnership()
        let permittedMayBegin = ownership.receives(phase: .mayBegin, momentum: [])
        let startedOnMayBegin = ownership.beganPanning(phase: .mayBegin)
        #expect(permittedMayBegin)
        #expect(!startedOnMayBegin)

        let permittedBegin = ownership.receives(phase: .began, momentum: [])
        let startedOnBegin = ownership.beganPanning(phase: .began)
        #expect(permittedBegin)
        #expect(startedOnBegin)
        #expect(ownership.hasFingerPan)

        let permittedChange = ownership.receives(phase: .changed, momentum: [])
        let restartedOnChange = ownership.beganPanning(phase: .changed)
        #expect(permittedChange)
        #expect(!restartedOnChange)
        #expect(ownership.hasFingerPan)

        let permittedCancel = ownership.receives(phase: .cancelled, momentum: [])
        #expect(permittedCancel)
        #expect(!ownership.hasFingerPan)
    }

    @Test func screenTakeoverDropsOldMomentumUntilTheTailEndsOrPanRestarts() {
        var ownership = LongImageScrollOwnership()
        ownership.takeOver()
        let permittedMayBegin = ownership.receives(phase: .mayBegin, momentum: [])
        let permittedOldBegin = ownership.receives(phase: [], momentum: .began)
        let permittedOldChange = ownership.receives(phase: [], momentum: .changed)
        let permittedOldEnd = ownership.receives(phase: [], momentum: .ended)
        #expect(permittedMayBegin)
        #expect(!permittedOldBegin)
        #expect(!permittedOldChange)
        #expect(!permittedOldEnd)

        ownership.takeOver()
        let permittedBegin = ownership.receives(phase: .began, momentum: [])
        let startedOnBegin = ownership.beganPanning(phase: .began)
        let permittedEnd = ownership.receives(phase: .ended, momentum: [])
        #expect(permittedBegin)
        #expect(startedOnBegin)
        #expect(permittedEnd)
        #expect(!ownership.hasFingerPan)

        let permittedNewBegin = ownership.receives(phase: [], momentum: .began)
        let permittedNewEnd = ownership.receives(phase: [], momentum: .ended)
        #expect(permittedNewBegin)
        #expect(permittedNewEnd)
    }
}
