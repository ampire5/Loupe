import Foundation
import Testing
@testable import LoupeCore

struct CinematicSubjectSelectionTests {
    private let fit = ViewTransform(imageSize: CGSize(width: 3000, height: 2000),
                                    viewSize: CGSize(width: 1200, height: 800))

    private func plan(_ boxes: SubjectBoxes, chain: [SubjectKind]) -> CinematicPlan {
        var options = CompositionOptions()
        options.protectionScope = .selected
        options.maxZoom = 3
        return CinematicPath.plan(from: fit, boxes: boxes, chain: chain, options: options,
            size: 1, maximumFitScale: 3, intensity: 1, closeUps: true, attention: true, director: true, framing: .init())
    }

    private func share(_ rect: CGRect, in view: ViewTransform) -> Double {
        FramingEvaluation.visibility(FramingEvaluation.project(rect, in: view))
    }

    @Test func isolatedHandsDoNotBecomeStops() {
        let hand = SubjectKind(rawValue: "hand")!
        let cat = SubjectKind(rawValue: "cat")!
        let ball = SubjectKind(rawValue: "ball")!
        let handRect = CGRect(x: 0.46, y: 0.48, width: 0.08, height: 0.12)
        let catRect = CGRect(x: 0.05, y: 0.4, width: 0.1, height: 0.15)
        let ballRect = CGRect(x: 0.85, y: 0.4, width: 0.1, height: 0.12)
        let boxes = SubjectBoxes(faces: [], people: [], objects: [], saliency: [], detections: [
            .init(kind: cat, rect: catRect, score: 1), .init(kind: hand, rect: handRect, score: 1),
            .init(kind: ball, rect: ballRect, score: 1)])
        let route = plan(boxes, chain: [cat, hand, ball])
        #expect(route.views.count == 2)
        for style in CinematicStyle.allCases {
            for turn in 0..<5 {
                let stops = route.stops(from: fit, style: style, ending: .automatic, maximumStops: 4, variation: turn)
                #expect(stops.allSatisfy { share(catRect, in: $0) > 0.5 || share(ballRect, in: $0) > 0.5 })
            }
        }
        #expect(plan(boxes, chain: [hand]).views.isEmpty)
    }

    @Test func handAndNearbyObjectCanShareAFrame() {
        let hand = SubjectKind(rawValue: "hand")!
        let ball = SubjectKind(rawValue: "ball")!
        let group = SubjectKind(rawValue: "hand+ball")!
        let handRect = CGRect(x: 0.54, y: 0.43, width: 0.08, height: 0.12)
        let ballRect = CGRect(x: 0.59, y: 0.41, width: 0.12, height: 0.18)
        let boxes = SubjectBoxes(faces: [], people: [], objects: [], saliency: [], detections: [
            .init(kind: hand, rect: handRect, score: 1), .init(kind: ball, rect: ballRect, score: 1)])
        let route = plan(boxes, chain: [group, hand, ball])
        #expect(!route.views.isEmpty)
        #expect(route.views.allSatisfy { share(ballRect, in: $0) > 0.5 })
    }

    @Test func smallBorderFragmentDoesNotBecomeAnIndependentCloseUp() {
        let cat = SubjectKind(rawValue: "cat")!
        let ball = SubjectKind(rawValue: "ball")!
        let group = SubjectKind(rawValue: "cat+ball")!
        let subject = CGRect(x: 0.17, y: 0.62, width: 0.11, height: 0.14)
        let fragment = CGRect(x: 0.76, y: 0.001, width: 0.11, height: 0.14)
        let boxes = SubjectBoxes(faces: [], people: [], objects: [], saliency: [], detections: [
            .init(kind: cat, rect: subject, score: 1), .init(kind: ball, rect: fragment, score: 1)])
        let route = plan(boxes, chain: [group, cat, ball])
        #expect(route.opensWithGroup)
        #expect(route.views.count == 2)
        #expect(route.views.allSatisfy { share(subject, in: $0) > 0.5 })
        for turn in 0..<5 {
            let stops = route.stops(from: fit, style: .director, ending: .automatic, maximumStops: 3, variation: turn)
            #expect(stops.allSatisfy { share(subject, in: $0) > 0.5 })
        }
    }

    @Test func anonymousBodyDetailDoesNotCompeteWithARecognizedSubject() {
        let face = CGRect(x: 0.08, y: 0.14, width: 0.1, height: 0.14)
        let person = CGRect(x: 0.02, y: 0.04, width: 0.65, height: 0.9)
        let bodyDetail = CGRect(x: 0.44, y: 0.55, width: 0.08, height: 0.12)
        let separateObject = CGRect(x: 0.83, y: 0.48, width: 0.11, height: 0.14)
        let boxes = SubjectBoxes(faces: [face], people: [person], objects: [bodyDetail, separateObject], saliency: [bodyDetail])
        let route = plan(boxes, chain: [.face, .object, .saliency])
        #expect(route.views.count == 2)
        #expect(route.views.allSatisfy { share(face, in: $0) > 0.5 || share(separateObject, in: $0) > 0.5 })
        for turn in 0..<5 {
            let path = route.stops(from: fit, style: .director, ending: .automatic, maximumStops: 3, variation: turn)
            #expect(path.last.map { share(face, in: $0) } ?? 0 > 0.5)
        }
        var detailOnly = boxes
        detailOnly.objects = [bodyDetail]
        #expect(plan(detailOnly, chain: [.object, .saliency]).views.isEmpty)
    }

    @Test func anIndependentSecondaryDetailDoesNotReplaceTheWeightedSubjectAtTheEnd() {
        let cat = SubjectKind(rawValue: "cat")!
        let ball = SubjectKind(rawValue: "ball")!
        let group = SubjectKind(rawValue: "cat+ball")!
        let main = CGRect(x: 0.18, y: 0.4, width: 0.14, height: 0.2)
        let support = CGRect(x: 0.68, y: 0.4, width: 0.14, height: 0.2)
        let boxes = SubjectBoxes(faces: [], people: [], objects: [], saliency: [], detections: [
            .init(kind: cat, rect: main, score: 1), .init(kind: ball, rect: support, score: 1)])
        var options = CompositionOptions()
        options.protectionScope = .selected
        options.weights[cat] = 2
        let route = CinematicPath.plan(from: fit, boxes: boxes, chain: [group, cat, ball], options: options,
            size: 1, maximumFitScale: 2, intensity: 1, attention: true, director: true, framing: .init())
        #expect(route.views.contains { share(support, in: $0) > 0.5 && share(main, in: $0) < 0.5 })
        #expect(route.preferredEndings.allSatisfy { share(main, in: $0) > 0.5 })
        for turn in 0..<5 {
            let path = route.stops(from: fit, style: .director, ending: .automatic, maximumStops: 3, variation: turn)
            #expect(path.last.map { share(main, in: $0) } ?? 0 > 0.5)
        }
    }

    @Test func anonymousCandidatesLeaveRoomForTheRecognizedSubject() {
        let face = CGRect(x: 0.46, y: 0.13, width: 0.08, height: 0.1)
        let objects = [0.06, 0.22, 0.7, 0.86].map { x in
            CGRect(x: x, y: 0.79, width: 0.06, height: 0.1)
        }
        let boxes = SubjectBoxes(faces: [face], people: [], objects: objects, saliency: [])
        let route = plan(boxes, chain: [.object, .face])
        #expect(!route.preferredEndings.isEmpty)
        for turn in 0..<5 {
            let path = route.stops(from: fit, style: .director, ending: .automatic, maximumStops: 3, variation: turn)
            #expect(path.last.map { share(face, in: $0) } ?? 0 > 0.5)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LOUPE_CINEMATIC_SUBJECT_PROBE"] != nil))
    func localProbe() throws {
        let root = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["LOUPE_CINEMATIC_SUBJECT_PROBE"]), isDirectory: true)
        struct Photo: Decodable { let size: CGSize; let boxes: SubjectBoxes }
        let photos = try JSONDecoder().decode([Photo].self, from: Data(contentsOf: root.appendingPathComponent("photos.json")))
        let setup = DetectorSetup.load(from: root.appendingPathComponent("detector.conf")).0
        let framing = DetectorFraming(setup)
        for photo in photos {
            let fit = ViewTransform(imageSize: photo.size, viewSize: CGSize(width: 6144, height: 3456))
            let index = try #require(Int(ProcessInfo.processInfo.environment["LOUPE_CINEMATIC_SUBJECT_PROFILE"] ?? "1"))
            try #require(index > 0 && index <= setup.modes.count)
            let profile = setup.modes[index - 1]
            let plan = CinematicPath.plan(from: fit, boxes: photo.boxes, chain: profile.chain, options: profile.composition,
                size: profile.size, maximumFitScale: 1.9, intensity: 1, closeUps: true, attention: true, director: true, framing: framing)
            func report(_ label: String, _ view: ViewTransform) {
                let rect = view.visibleRect
                let all = photo.boxes.detections.map(\.rect) + photo.boxes.saliency
                let coverage = all.map { FramingEvaluation.visibility(FramingEvaluation.project($0, in: view)) }
                print("PROBE", label, "scale", view.scale / fit.fitScale, "center", view.center.x, view.center.y,
                      "rect", rect.minX / photo.size.width, rect.minY / photo.size.height,
                      rect.width / photo.size.width, rect.height / photo.size.height, "coverage", coverage)
            }
            for (i, view) in plan.views.enumerated() { report("view\(i)", view) }
            for (i, view) in plan.alternatives.enumerated() { report("alternative\(i)", view) }
            if let primary = plan.primary { report("primary", primary) }
            for turn in 0..<5 {
                let path = plan.stops(from: fit, style: .director, ending: .automatic, maximumStops: 3, variation: turn)
                for (i, view) in path.enumerated() { report("route\(turn) stop\(i)", view) }
            }
        }
    }
}
