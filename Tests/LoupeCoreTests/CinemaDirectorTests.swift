import Foundation
import Testing
@testable import LoupeCore

struct CinemaDirectorTests {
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
