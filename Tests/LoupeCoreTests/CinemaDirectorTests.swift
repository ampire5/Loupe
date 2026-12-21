import Foundation
import Testing
@testable import LoupeCore

struct CinemaDirectorTests {
    @Test func highResolutionDetailUsesAvailableZoom() throws {
        let cat = SubjectKind(rawValue: "cat")!
        for size in [CGSize(width: 8000, height: 12000), CGSize(width: 12000, height: 8000)] {
            let fit = ViewTransform(imageSize: size, viewSize: CGSize(width: 1920, height: 1080))
            let boxes = SubjectBoxes(faces: [], people: [], objects: [], saliency: [], detections: [
                .init(kind: cat, rect: CGRect(x: 0.47, y: 0.47, width: 0.06, height: 0.06), score: 1)
            ])
            let plan = CinematicPath.plan(from: fit, boxes: boxes, chain: [cat], options: .init(),
                size: 1, maximumFitScale: 3, intensity: 1, closeUps: true, attention: true, director: true, framing: .init())
            let stops = plan.stops(from: fit, style: .director, ending: .automatic, maximumStops: 3)
            let final = try #require(stops.last)
            let ratio = final.scale / fit.fitScale
            #expect(ratio > 2.7 && ratio <= 3.000001)
            #expect(plan.attention?.sample(final).visibility.first ?? 0 > 0.99)
        }
    }

    @Test func closerCropOnlyReplacesAutomaticEnding() throws {
        let fit = ViewTransform(imageSize: CGSize(width: 6000, height: 6000), viewSize: CGSize(width: 1000, height: 1000))
        let cat = SubjectKind(rawValue: "cat")!
        let rect = CGRect(x: 0.47, y: 0.47, width: 0.06, height: 0.06)
        let boxes = SubjectBoxes(faces: [], people: [], objects: [], saliency: [], detections: [
            .init(kind: cat, rect: rect, score: 1)
        ])
        let attention = try #require(CameraAttention(boxes: boxes, framing: .init(), chain: [cat]))
        let initial = fit.withMode(.free(2))
        var plan = CinematicPlan(views: [initial])
        let composition = SubjectComposition(frame: rect, desiredCenter: initial.center, maxZoom: 1, objects: [rect])
        let closer = try #require(plan.closerEnding(initial, composition: composition, attention: attention, limit: 3 * fit.fitScale))
        #expect(abs(closer.scale / initial.scale - 1.25) < 1e-8)
        var framed = boxes
        framed.people = [CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)]
        let surrounding = try #require(CameraAttention(boxes: framed, framing: .init(), chain: [cat, .person]))
        #expect(plan.closerEnding(initial, composition: composition, attention: surrounding, limit: 1) == closer)
        framed.people = [CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)]
        let intact = try #require(CameraAttention(boxes: framed, framing: .init(), chain: [cat, .person]))
        #expect(plan.closerEnding(initial, composition: composition, attention: intact, limit: 1) == nil)
        plan.closerEndings = [(initial, closer)]
        #expect(plan.stops(from: fit, style: .explore, ending: .automatic, maximumStops: 4).last == closer)
        #expect(plan.stops(from: fit, style: .explore, ending: .subject, maximumStops: 4).last == initial)
        #expect(plan.stops(from: fit, style: .explore, ending: .automatic, maximumStops: 2).last == initial)
    }

    @Test func extraZoomRequiresSourceDetail() throws {
        let fit = ViewTransform(imageSize: CGSize(width: 1920, height: 1080), viewSize: CGSize(width: 1920, height: 1080))
        let cat = SubjectKind(rawValue: "cat")!
        let boxes = SubjectBoxes(faces: [], people: [], objects: [], saliency: [], detections: [
            .init(kind: cat, rect: CGRect(x: 0.45, y: 0.45, width: 0.1, height: 0.1), score: 1)
        ])
        var options = CompositionOptions()
        options.maxZoom = 4
        let plan = CinematicPath.plan(from: fit, boxes: boxes, chain: [cat], options: options,
            size: 1, maximumFitScale: 3, intensity: 1, closeUps: true, attention: true, director: true, framing: .init())
        #expect(try #require(plan.views.first).scale <= 1.9)
    }

    @Test func fitRelativeDetail() throws {
        let cat = SubjectKind(rawValue: "cat")!
        func evaluate(_ pixels: Double) throws -> [Double] {
            let fit = ViewTransform(imageSize: CGSize(width: pixels, height: pixels),
                                    viewSize: CGSize(width: 800, height: 800))
            let boxes = SubjectBoxes(faces: [], people: [], objects: [], saliency: [], detections: [
                .init(kind: cat, rect: CGRect(x: 0.43, y: 0.43, width: 0.14, height: 0.14), score: 1)
            ])
            var options = CompositionOptions()
            options.maxZoom = 4
            let plan = CinematicPath.plan(from: fit, boxes: boxes, chain: [cat], options: options,
                size: 1, maximumFitScale: 5, intensity: 1, attention: true, director: true, framing: .init())
            let target = try #require(plan.views.first)
            let ratio = target.scale / fit.fitScale
            #expect(ratio > 1.5 && ratio < 3)
            options.maxZoom = fit.fitScale * 1.7
            let capped = CinematicPath.plan(from: fit, boxes: boxes, chain: [cat], options: options,
                size: 1, maximumFitScale: 5, intensity: 1, attention: true, director: true, framing: .init())
            let cappedTarget = try #require(capped.views.first)
            #expect(cappedTarget.scale <= max(0.25, options.maxZoom) + 1e-8)
            let moderate = fit.withMode(.free(1.5))
            let extreme = fit.withMode(.free(4))
            let attention = try #require(plan.attention)
            var director = CinemaDirector(attention: attention, views: [fit, moderate, extreme])
            #expect(director.zoomValues[1] > 0 && director.zoomValues[2] < 0)
            let a = plan.timing(for: [moderate, fit], from: fit, style: .director)
            let b = plan.timing(for: [extreme, fit], from: fit, style: .director)
            #expect(a[0].hold > b[0].hold)
            return [ratio, director.rate([1]).value, a[0].hold, b[0].hold]
        }
        let small = try evaluate(3200)
        let large = try evaluate(25600)
        for (a, b) in zip(small, large) { #expect(abs(a - b) < 1e-8, "small \(small), large \(large)") }
    }

    @Test func directorRevisitsAndExplicitEndings() throws {
        let fit = ViewTransform(imageSize: CGSize(width: 3000, height: 2000), viewSize: CGSize(width: 1200, height: 800))
        let cat = SubjectKind(rawValue: "cat")!
        let ball = SubjectKind(rawValue: "ball")!
        let group = SubjectKind(rawValue: "cat+ball")!
        let boxes = SubjectBoxes(faces: [], people: [], objects: [], saliency: [], detections: [
            .init(kind: cat, rect: CGRect(x: 0.18, y: 0.40, width: 0.14, height: 0.2), score: 1),
            .init(kind: ball, rect: CGRect(x: 0.68, y: 0.40, width: 0.14, height: 0.2), score: 1)
        ])
        var options = CompositionOptions()
        options.protectionScope = .selected
        let plan = CinematicPath.plan(from: fit, boxes: boxes, chain: [group,cat,ball], options: options,
            size: 1, maximumFitScale: 2, intensity: 1, attention: true, director: true, framing: .init())
        var weighted = plan
        weighted.weights = [cat: 4, ball: 1]
        let views = try [cat, ball].map { kind in
            try #require(plan.subjectsByView.first { $0.1 == kind && plan.views.contains($0.0) }?.0)
        }
        let beats = weighted.timing(for: views, from: fit, style: .director)
        #expect(beats[0].hold > 1 && beats[1].hold < 1)
        #expect(beats[0].travel > 1 && beats[1].travel < 1)
        #expect(beats.allSatisfy { (0.4...1.6).contains($0.hold) && (0.9...1.1).contains($0.travel) })
        #expect(weighted.timing(for: views, from: fit, style: .explore) == beats)
        weighted.skipRepeats = false
        #expect(weighted.timing(for: views, from: fit, style: .explore).isEmpty)
        #expect(weighted.timing(for: [views[0]], from: fit, style: .director).isEmpty)
        weighted.weights = [ball: 4, cat: 1]
        #expect(weighted.timing(for: views, from: fit, style: .director)[0].hold < 1)
        let auto = (0..<4).map { plan.stops(from: fit, style: .director, ending: .automatic, maximumStops: 3, variation: $0) }
        #expect(auto.contains { $0.last != auto[0].last })
        for ending in CinematicEnding.allCases {
            for turn in 0..<5 {
                let route = plan.stops(from: fit, style: .director, ending: ending, maximumStops: 2, variation: turn)
                #expect(route.count <= 2)
                #expect(zip(route, route.dropFirst()).allSatisfy { $0 != $1 })
                #expect(route.allSatisfy { $0.scale <= 2 * fit.scale + 1e-7 })
                switch ending {
                case .automatic: break
                case .group: #expect(route.last == plan.views.first)
                case .subject: #expect(route.last == plan.primary)
                case .original, .overview: #expect(route.last == fit)
                }
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LOUPE_DIRECTOR_REPLAY"] != nil))
    func sampleDirector() throws {
        let dir = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["LOUPE_DIRECTOR_REPLAY"]))
        let setup = DetectorSetup.load(from: dir.appendingPathComponent("detector.conf")).0
        let context = DetectorFraming(setup)
        struct Photo: Decodable { var size: CGSize; var boxes: SubjectBoxes }
        let photos = try JSONDecoder().decode([Photo].self, from: Data(contentsOf: dir.appendingPathComponent("photos.json")))
        var cases = 0, changed = 0, endings = 0, wide = 0, still = 0, eligible = 0, oldWide = 0
        var times = [Double]()
        for photo in photos {
            let fit = ViewTransform(imageSize: photo.size, viewSize: CGSize(width: 6144, height: 3456))
            for profile in setup.modes where profile.composition.hasDirectorStyle {
                let clock = ContinuousClock.now
                let plan = CinematicPath.plan(from: fit, boxes: photo.boxes, chain: profile.chain, options: profile.composition,
                    size: profile.size, maximumFitScale: 1.9, intensity: 1, closeUps: true, attention: true, director: true, framing: context)
                let first = plan.stops(from: fit, style: .director, ending: .automatic, maximumStops: 3)
                let duration = clock.duration(to: .now).components
                times.append(Double(duration.seconds)*1000 + Double(duration.attoseconds)/1e15)
                let next = plan.stops(from: fit, style: .director, ending: .automatic, maximumStops: 3, variation: 1)
                let classic = plan.stops(from: fit, style: .cinematic, ending: .automatic, maximumStops: 3)
                cases += 1
                if plan.views.count > 1 { eligible += 1 }
                if first != next { changed += 1 }
                if first.last != next.last { endings += 1 }
                if first.isEmpty { still += 1 }
                if first.last == plan.views.first { wide += 1 }
                if classic.last == plan.views.first { oldWide += 1 }
                for path in [first,next] {
                    #expect(path.count <= 3)
                    #expect(path.allSatisfy { $0.scale <= fit.fitScale * 1.9 + 1e-6 && $0.scale.isFinite })
                    #expect(zip([fit]+path,path).allSatisfy { CinematicPlan.distance($0,$1) > 1e-8 })
                }
            }
        }
        #expect(cases > 0 && changed > 0 && endings > 0)
        print("Director routes cases=\(cases) multi=\(eligible) changed=\(changed) endings=\(endings) classicGroup=\(oldWide) directorGroup=\(wide) empty=\(still) median=\(times.sorted()[cases/2]) p95=\(times.sorted()[cases*95/100])")
    }
}
