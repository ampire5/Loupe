import Foundation
import Testing
@testable import LoupeCore

struct AdaptiveFramingTests {
    let cat = SubjectKind(rawValue: "cat")!
    let ball = SubjectKind(rawValue: "ball")!
    let image = CGSize(width: 1000, height: 1000)
    let main = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)
    var view: ViewTransform { .init(imageSize: image, viewSize: .init(width: 300, height: 300)) }

    func scene(_ x: Double, allowance: Double = 0.25, score: Double = 1, head: Bool = false,
               copies: Int = 1) throws -> SubjectComposition {
        var options = CompositionOptions()
        options.maxZoom = 4
        options.margin = 0
        options.protectionScope = .selected
        options.maxCrop = [cat: 0, ball: 0]
        options.adaptiveContext = allowance
        var context = DetectorFraming()
        if head { context.heads = [ball] }
        let extra = SubjectBoxes.Detection(kind: ball, rect: CGRect(x: x, y: 0.45, width: 0.05, height: 0.05), score: score)
        let boxes = SubjectBoxes(faces: [], people: [], objects: [], saliency: [],
                                 detections: [.init(kind: cat, rect: main, score: 1)] + Array(repeating: extra, count: copies))
        return try #require(SubjectFraming.composition(boxes, kind: cat, options: options, imageSize: image, framing: context))
    }

    @Test func contextOnlyWhenWorthTheZoomCost() throws {
        let tight = try scene(0.61, allowance: 0).transform(view, autoZoom: true, size: 1)
        let near = try scene(0.61).transform(view, autoZoom: true, size: 1)
        #expect(near.scale < tight.scale)
        #expect(near.visibleRect.maxX >= 660 - 1e-6)
        #expect(near.visibleRect.minX <= 400 + 1e-6)
        #expect(try scene(0.85).transform(view, autoZoom: true, size: 1) == tight)
        #expect(try scene(0.85, copies: 10).transform(view, autoZoom: true, size: 1) == tight)
        #expect(try scene(0.61, score: 0.1).transform(view, autoZoom: true, size: 1) == tight)
        #expect(try scene(0.85, head: true).transform(view, autoZoom: true, size: 1).visibleRect.maxX >= 900 - 1e-6)
    }

    @Test func contextAdaptsToWindowAndLeavesPanAlone() throws {
        let wide = ViewTransform(imageSize: image, viewSize: .init(width: 800, height: 300))
        let frame = try scene(0.85)
        let t = frame.transform(wide, autoZoom: true, size: 1)
        #expect(t.visibleRect.maxX >= 900 - 1e-6)
        let pan = view.withMode(.actual(1.5))
        let fixed = try scene(0.85, allowance: 0)
        #expect(frame.transform(pan, autoZoom: false, size: 1) == fixed.transform(pan, autoZoom: false, size: 1))
    }

    @Test func profileOptionRoundTripsWithoutChangingOldProfiles() {
        var o = CompositionOptions()
        #expect(o.values["adaptive-context"] == nil)
        #expect(o.set("adaptive-context", "20%") == true)
        #expect(o.adaptiveContext == 0.2)
        #expect(o.set("adaptive-context", "101%") == false)
        var copy = CompositionOptions()
        for (key, value) in o.values { #expect(copy.set(key, value) == true) }
        #expect(copy == o)
    }

    @Test func adaptiveCameraOpensOnBothSubjectsAndCanStillVisitEach() {
        let boxes = SubjectBoxes(faces: [], people: [], objects: [], saliency: [], detections: [
            .init(kind: cat, rect: CGRect(x: 0.1, y: 0.4, width: 0.1, height: 0.1), score: 1),
            .init(kind: cat, rect: CGRect(x: 0.8, y: 0.4, width: 0.1, height: 0.1), score: 1)
        ])
        var options = CompositionOptions()
        options.protectionScope = .selected
        options.adaptiveContext = 0.2
        let plan = CinematicPath.plan(from: view, boxes: boxes, chain: [cat], options: options,
                                      size: 1, maximumFitScale: 4, intensity: 1, framing: .init())
        #expect(plan.opensWithGroup && plan.ambiguous)
        #expect(plan.views.count == 3)
        #expect(plan.views.first?.center.x == 0.5)
        let stops = plan.stops(from: view, style: .cinematic, ending: .automatic, maximumStops: 3)
        #expect(stops.last == plan.views.first)
    }
}
