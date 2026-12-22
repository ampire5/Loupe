import Foundation
import Testing
@testable import LoupeCore

struct CinematicPathTests {
    private let fit = ViewTransform(imageSize: CGSize(width: 2400, height: 1600),
                                    viewSize: CGSize(width: 1200, height: 800))

    @Test func geometricMidpoint() {
        #expect(abs(CinematicPath.scale(from: 1, to: 4, fraction: 0.5) - 2) < 0.0001)
    }

    @Test func interpolationPreservesEndpointsAndClampsTheViewport() {
        var target = fit.withMode(.actual(1))
        target.center = CGPoint(x: 0.24, y: 0.74)
        target = target.clamped
        #expect(CinematicPath.transform(from: fit, to: target, fraction: -1) == fit)
        #expect(CinematicPath.transform(from: fit, to: target, fraction: 2) == target)
        for i in 1..<100 {
            let frame = CinematicPath.transform(from: fit, to: target, fraction: Double(i) / 100)
            #expect(frame.center == frame.clamped.center)
            #expect(frame.visibleRect.minX >= -1e-8 && frame.visibleRect.minY >= -1e-8)
            #expect(frame.visibleRect.maxX <= fit.imageSize.width + 1e-8)
            #expect(frame.visibleRect.maxY <= fit.imageSize.height + 1e-8)
            #expect((fit.scale...target.scale).contains(frame.scale))
        }
    }

    @Test func zoomKeepsSharedScreenAnchorStillInBothDirections() {
        var close = fit.withMode(.actual(1.5))
        close.center = CGPoint(x: 0.3, y: 0.7)
        for (a, b) in [(fit, close), (close, fit)] {
            for i in 1..<20 {
                let rect = CinematicPath.transform(from: a, to: b, fraction: Double(i) / 20).visibleRect
                #expect(abs(rect.minX + 0.2 * rect.width - 480) < 1e-7)
                #expect(abs(rect.minY + 0.8 * rect.height - 1280) < 1e-7)
            }
        }
    }

    @Test func groupOpensBeforeWeightedStandaloneDetails() {
        let group = SubjectKind(rawValue: "cat+ball")!
        let cat = group.parts[0], ball = group.parts[1]
        let middle = CGRect(x: 0.45, y: 0.4, width: 0.1, height: 0.12)
        let boxes = SubjectBoxes(faces: [], people: [], objects: [middle], saliency: [], detections: [
            .init(kind: cat, rect: CGRect(x: 0.08, y: 0.4, width: 0.12, height: 0.12), score: 1),
            .init(kind: ball, rect: CGRect(x: 0.8, y: 0.4, width: 0.12, height: 0.12), score: 1)
        ])
        var options = CompositionOptions()
        options.weights[ball] = 2
        func path(_ chain: [SubjectKind], limit: Double = 2) -> [ViewTransform] {
            CinematicPath.plan(from: fit, boxes: boxes, chain: chain, options: options,
                                  size: 1, maximumFitScale: limit, intensity: 1, framing: .init()).views
        }
        let stops = path([group, cat, ball])
        #expect(stops.count == 3)
        #expect((stops.dropFirst().first?.center.x ?? 0) > 0.5)
        #expect((stops.last?.center.x ?? 1) < 0.5)
        #expect(path([group, ball]) == Array(stops.prefix(2)))
        #expect(path([group]) == Array(stops.prefix(1)))
        #expect(path([group, .object]).count == 2)
        #expect(path([group, cat, ball, .object]).count == 4)
        #expect(path([group, cat, ball], limit: 1.1).count <= 1)
    }

    @Test func onlyDistinctAllowedGroupsBecomeStops() {
        let face = CGRect(x: 0.16, y: 0.32, width: 0.14, height: 0.18)
        let samePerson = CGRect(x: 0.13, y: 0.28, width: 0.24, height: 0.42)
        let object = CGRect(x: 0.7, y: 0.54, width: 0.16, height: 0.17)
        let boxes = SubjectBoxes(faces: [face], people: [samePerson], objects: [object], saliency: [])
        var options = CompositionOptions()
        options.protectionScope = .selected
        let targets = CinematicPath.plan(from: fit, boxes: boxes, chain: [.face, .person, .object],
                                            options: options, size: 0.7, maximumFitScale: 2, intensity: 1).views
        #expect(targets.count == 2)
        #expect((targets.first?.center.x ?? 1) < 0.5)
        #expect((targets.last?.center.x ?? 0) > 0.5)
        #expect(targets.allSatisfy { $0.scale <= fit.scale * 2 })
        let overlap = CinematicPath.plan(from: fit, boxes: boxes, chain: [.face, .person],
                                            options: options, size: 0.7, maximumFitScale: 2, intensity: 1).views
        #expect(overlap == Array(targets.prefix(1)))
        options.protectionScope = .all
        let protected = CinematicPath.plan(from: fit, boxes: boxes, chain: [.face, .object],
                                              options: options, size: 0.7, maximumFitScale: 2, intensity: 1).views
        let facePixels = CGRect(x: face.minX * fit.imageSize.width, y: face.minY * fit.imageSize.height,
                                width: face.width * fit.imageSize.width, height: face.height * fit.imageSize.height)
        #expect(protected.count == 2)
        #expect(protected.last?.visibleRect.insetBy(dx: -1e-8, dy: -1e-8).contains(facePixels) == true)
    }

    @Test func separatedInstancesOfTheSameKindBecomeDistinctStops() {
        let left = CGRect(x: 0.12, y: 0.30, width: 0.12, height: 0.18)
        let right = CGRect(x: 0.76, y: 0.30, width: 0.12, height: 0.18)
        let boxes = SubjectBoxes(faces: [right, left], people: [], objects: [], saliency: [])
        var options = CompositionOptions()
        options.protectionScope = .selected
        let targets = CinematicPath.plan(from: fit, boxes: boxes, chain: [.face], options: options,
                                            size: 0.7, maximumFitScale: 2, intensity: 1).views
        #expect(targets.count == 2)
        #expect((targets.first?.center.x ?? 1) < 0.5)
        #expect((targets.last?.center.x ?? 0) > 0.5)
    }

    @Test func emptyDetectionAndZeroStrengthStayAtFit() {
        let boxes = SubjectBoxes(faces: [CGRect(x: 0.18, y: 0.22, width: 0.1, height: 0.2)],
                                 people: [], objects: [], saliency: [])
        #expect(CinematicPath.plan(from: fit, boxes: boxes, chain: [.object],
                                      options: CompositionOptions(), size: 0.7, maximumFitScale: 2, intensity: 1).views.isEmpty)
        #expect(CinematicPath.plan(from: fit, boxes: boxes, chain: [.face],
                                      options: CompositionOptions(), size: 0.7, maximumFitScale: 2, intensity: 0).views.isEmpty)
        let gentle = CinematicPath.plan(from: fit, boxes: boxes, chain: [.face],
                                           options: CompositionOptions(), size: 0.7, maximumFitScale: 2, intensity: 0.5).views
        #expect(abs((gentle.first?.scale ?? 0) - sqrt(0.5)) < 0.0001)
    }
    @Test func enlargedStartingViewCanPanAcrossThreeGroups() {
        let centers = [0.12, 0.47, 0.83]
        let boxes = SubjectBoxes(faces: centers.map { CGRect(x: $0, y: 0.35, width: 0.05, height: 0.08) },
                                 people: [], objects: [], saliency: [])
        var options = CompositionOptions()
        options.protectionScope = .selected
        var start = fit.withMode(.actual(1.4))
        start.center = CGPoint(x: 0.4, y: 0.55)
        start = start.clamped
        let targets = CinematicPath.plan(from: start, boxes: boxes, chain: [.face], options: options,
                                            size: 0.7, maximumFitScale: 2, intensity: 1, mode: .pan).views
        #expect(targets.count == 3)
        if let first = targets.first {
            let again = CinematicPath.plan(from: first, boxes: boxes, chain: [.face], options: options,
                                               size: 0.7, maximumFitScale: 2, intensity: 1, mode: .pan).views
            #expect(again.first == first)
            #expect(again.count == 3)
        }
        #expect(targets.allSatisfy { abs($0.scale - start.scale) < 1e-8 })
        #expect(targets.first!.center.x < start.center.x)
        #expect(targets.last!.center.x > start.center.x)
        #expect(CinematicPath.transform(from: start, to: targets.first!, fraction: 0) == start)
    }

    @Test func autoFramingDoesNotAccumulateZoomOrPanOnReplay() throws {
        let boxes = SubjectBoxes(faces: [], people: [], objects: [
            CGRect(x: 0.65, y: 0.4, width: 0.18, height: 0.2)
        ], saliency: [])
        var options = CompositionOptions()
        options.maxZoom = 2
        options.panOverflow = .keep
        func plan(_ start: ViewTransform, mode: SmartZoomMode = .frame, close: Bool = false) -> CinematicPlan {
            CinematicPath.plan(from: start, boxes: boxes, chain: [.object], options: options,
                               size: 0.7, maximumFitScale: 2, intensity: 0.65, mode: mode, closeUps: close)
        }
        var enlarged = fit.withMode(.actual(1.6))
        enlarged.center = CGPoint(x: 0.2, y: 0.7)
        let target = try #require(plan(fit).views.first)
        #expect(plan(enlarged).views.first == target)
        #expect(target.scale < enlarged.scale)
        #expect(plan(target).views.first == target)
        let detail = try #require(plan(enlarged, close: true).views.first)
        #expect(detail.scale > target.scale && detail.scale <= fit.fitScale * 2)
        #expect(plan(detail, close: true).views.first == detail)
        let pan = try #require(plan(enlarged, mode: .pan, close: true).views.first)
        #expect(abs(pan.scale - enlarged.scale) < 1e-8)
        #expect(plan(enlarged, mode: .off).views.isEmpty)
    }
}

extension CinematicPathTests {
    @Test func enlargedLandscapeCanFillWidthWithoutLosingProtectedBounds() throws {
        let view = ViewTransform(imageSize:CGSize(width:800,height:600),viewSize:CGSize(width:1600,height:900))
        let kind = try #require(SubjectKind(rawValue:"cat"))
        var options = CompositionOptions()
        options.maxZoom = 1.5
        options.margin = 0
        options.maxCrop[kind] = 0
        func shot(_ bounds: CGRect) throws -> ViewTransform {
            let boxes = SubjectBoxes(faces:[],people:[],objects:[],saliency:[],
                                     detections:[.init(kind:kind,rect:bounds,score:1)])
            let plan = CinematicPath.plan(from:view,boxes:boxes,chain:[kind],options:options,
                size:1,maximumFitScale:3,intensity:1,director:true,framing:.init())
            return try #require(plan.views.last)
        }
        let close = try shot(CGRect(x:0.35,y:0.35,width:0.25,height:0.25))
        #expect(close.scale >= 2)
        let wide = try shot(CGRect(x:0.15,y:0.05,width:0.7,height:0.90))
        #expect(wide.scale <= 1.5 / 0.90 + 0.0001)
    }
}
