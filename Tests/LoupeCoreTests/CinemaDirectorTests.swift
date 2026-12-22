import Foundation
import Testing
@testable import LoupeCore

struct CinemaDirectorTests {
    @Test func groupPausesAndFinalRankingAreIndependent() throws {
        let group = SubjectKind(rawValue: "cat+ball")!
        let cat = SubjectKind(rawValue: "cat")!
        var options = CompositionOptions()
        #expect(options.set("hold-weights", "cat+ball:1.5,cat:0") == true)
        #expect(options.set("finish-weights", "cat+ball:2") == true)
        #expect(options.set("finish-weights", "cat:4") == false)
        #expect(options.values["finish-weights"] == "cat+ball:2.0")
        let start = ViewTransform(imageSize: CGSize(width: 4000, height: 4000), viewSize: CGSize(width: 1000, height: 1000))
        let a = start.withMode(.free(1.4)), b = start.withMode(.free(2))
        var plan = CinematicPlan(views: [a, b], primary: b)
        plan.subjectsByView = [(a, group), (b, cat)]
        func stops(_ ending: CinematicEnding) -> [ViewTransform] {
            plan.stops(from: start, style: .director, ending: ending, maximumStops: 3)
        }
        let overview = stops(.overview)
        plan.holdWeights = options.holdWeights
        #expect(stops(.subject).last == b)
        let timing = plan.timing(for: [a,b,start], from: start, style: .director)
        #expect(timing.map(\.hold) == [1.5, 0, 1])
        plan.finishWeights = options.finishWeights
        #expect(stops(.subject).last == a)
        #expect(stops(.overview) == overview)
        #expect(plan.timing(for: [a,b,start], from: start, style: .director) == timing)
        #expect(options.set("finish-weights", "") == true)
        #expect(options.finishWeights.isEmpty)
    }

    @Test func contextPullsTowardNearbyPairWithoutCuttingEitherMember() throws {
        let cat = SubjectKind(rawValue: "cat")!, ball = SubjectKind(rawValue: "ball")!
        let cue = SubjectKind(rawValue: "cat+ball")!
        var framing = DetectorFraming()
        framing.directorContext = [cue]
        let a = CGRect(x: 0.50, y: 0.40, width: 0.12, height: 0.12)
        let b = CGRect(x: 0.63, y: 0.44, width: 0.08, height: 0.08)
        var boxes = SubjectBoxes(faces: [], people: [], objects: [], saliency: [], detections: [
            .init(kind: cat, rect: a, score: 1), .init(kind: ball, rect: b, score: 1)
        ])
        let base = ViewTransform(imageSize: CGSize(width: 4000, height: 4000), viewSize: CGSize(width: 1000, height: 1000), mode: .free(2))
        func make() throws -> SubjectComposition {
            try #require(SubjectFraming.composition(boxes, kind: cat, options: .init(), imageSize: base.imageSize, framing: framing))
        }
        let group = try make()
        #expect(group.interaction == a.union(b))
        let crop = FinalCrop(base: base, composition: group, limit: 1)
        #expect(crop.subjectBounds == a.union(b))
        #expect(crop.applying(0) == base)
        let end = crop.applying(100)
        #expect(end.center.x > base.center.x && end.center.x <= a.union(b).midX)
        #expect(end.scale <= base.scale * 4 / 3 + 1e-8)
        #expect(FramingEvaluation.visibility(FramingEvaluation.project(a.union(b), in: end)) > 0.999)
        let capped = FinalCrop(base: base, composition: group, limit: base.scale).applying(30)
        #expect(capped.center.x > base.center.x && capped.scale == base.scale)
        boxes.detections[1].score = 0.1
        #expect(try make().interaction == nil)
        boxes.detections[1] = .init(kind: ball, rect: b.offsetBy(dx: 0.2, dy: 0), score: 1)
        #expect(try make().interaction == nil)
    }

    @Test func finalCropUsesOriginalFrameAndProtectsSubjects() throws {
        let fit = ViewTransform(imageSize: CGSize(width: 4000, height: 4000), viewSize: CGSize(width: 1000, height: 1000))
        let rect = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)
        var composition = SubjectComposition(frame: rect, desiredCenter: fit.center, maxZoom: 1, objects: [rect])
        let base = fit.withMode(.free(2))
        let crop = FinalCrop(base: base, composition: composition, limit: 3 * fit.fitScale)
        #expect(crop.subjectBounds == rect)
        #expect(crop.applying(0) == base)
        #expect(abs(crop.applying(25).scale / base.scale - 1.25) < 1e-9)
        #expect(crop.applying(100).scale == 3 * fit.fitScale)
        #expect(crop.applying(0) == base)
        composition.protectedRegions = [.init(kind: .face, rect: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))]
        #expect(FinalCrop(base: base, composition: composition, limit: 1).applying(100) == base)
    }

    @Test func pairSuppressesOnlyConfiguredIsolatedDetails() throws {
        let (setup, warnings) = DetectorSetup.parse("""
        director-context = cat+ball
        director-group-only = ball
        [classes]
        cat = cat
        ball = ball
        dog = dog
        [play]
        chain = cat+ball+dog, cat+ball, ball, cat, dog
        """)
        #expect(warnings.isEmpty)
        let framing = DetectorFraming(setup)
        let chain = try #require(setup.modes.first?.chain)
        let fit = ViewTransform(imageSize: CGSize(width: 6000, height: 4000), viewSize: CGSize(width: 1200, height: 800))
        let ball = try #require(SubjectKind(rawValue: "ball"))
        var boxes = SubjectBoxes(faces: [], people: [], objects: [], saliency: [], detections: [
            .init(kind: ball, rect: CGRect(x: 0.21, y: 0.42, width: 0.1, height: 0.13), score: 1),
            .init(kind: chain[3], rect: CGRect(x: 0.36, y: 0.42, width: 0.1, height: 0.13), score: 1),
            .init(kind: chain[4], rect: CGRect(x: 0.8, y: 0.42, width: 0.1, height: 0.13), score: 1)
        ])
        var options = CompositionOptions()
        options.protectionScope = .selected
        options.weights = [ball: 4]
        func make(_ director: Bool) -> CinematicPlan {
            CinematicPath.plan(from: fit, boxes: boxes, chain: chain, options: options, size: 1,
                maximumFitScale: 3, intensity: 1, closeUps: true, attention: true, director: director, framing: framing)
        }
        let grouped = make(true)
        #expect(grouped.subjectsByView.contains { $0.1 == chain[1] })
        #expect(!grouped.subjectsByView.contains { $0.1 == ball })
        #expect(make(false).subjectsByView.contains { $0.1 == ball })
        boxes.detections[1].score = 0.1
        #expect(make(true).subjectsByView.contains { $0.1 == ball })
        boxes.faces = [boxes.detections[0].rect, boxes.detections[2].rect]
        #expect(!make(true).subjectsByView.contains { $0.1 == ball })
        boxes.detections.removeLast()
        #expect(make(true).subjectsByView.contains { $0.1 == ball })
    }

    @Test func passageMaintainsSpeedAndSlowsForInterest() throws {
        let a = ViewTransform(imageSize: CGSize(width: 3000, height: 3000), viewSize: CGSize(width: 900, height: 900),
                              mode: .free(2), center: CGPoint(x: 0.5, y: 0.3))
        var b = a, c = a
        b.center.y = 0.5
        c.center.y = 0.7
        let move = CinematicMove(from: a, to: b, style: .director, baseMS: 1000, final: false,
                                 intensity: 1, maximumFitScale: 2)
        func speed(_ interest: Double) throws -> Double {
            let flight = try #require(move.continuing(from: a, through: b, to: c, next: move, interest: interest))
            #expect(flight.duration == 2 * move.duration)
            func frame(_ t: Double) -> ViewTransform { flight.frame(from: a, to: c, fraction: t) }
            #expect(frame(0) == a && frame(0.5) == b && frame(1) == c)
            let left = b.center.y - frame(0.4999).center.y
            let right = frame(0.5001).center.y - b.center.y
            #expect(left > 0 && abs(left - right) < 1e-9)
            return right
        }
        #expect(try speed(1.6) < speed(0.4))
        #expect(move.continuing(from: a, through: b, to: a, next: move, interest: 1) == nil)
    }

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
        var rear = DetectorFraming()
        rear.directorRear = [ball]
        let contextual = CinematicPath.plan(from: fit, boxes: boxes, chain: [group,cat,ball], options: options,
            size: 1, maximumFitScale: 2, intensity: 1, attention: true, director: true, framing: rear)
        let timing = contextual.timing(for: views, from: fit, style: .director)
        #expect(timing[1].hold > timing[0].hold)
        #expect(contextual.timing(for: views, from: fit, style: .explore) == plan.timing(for: views, from: fit, style: .explore))
        let ranked = CinemaDirector(attention: try #require(contextual.attention), views: [fit] + views)
        #expect(ranked.resting[2] > ranked.resting[1])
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

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LOUPE_DIRECTOR_REPLAY"] != nil), arguments: [1.9, 3.0])
    func sampleDirector(limit: Double) throws {
        let dir = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["LOUPE_DIRECTOR_REPLAY"]))
        let setup = DetectorSetup.load(from: dir.appendingPathComponent("detector.conf")).0
        let context = DetectorFraming(setup)
        struct Photo: Decodable { var size: CGSize; var boxes: SubjectBoxes }
        let photos = try JSONDecoder().decode([Photo].self, from: Data(contentsOf: dir.appendingPathComponent("photos.json")))
        var cases = 0, changed = 0, endings = 0, wide = 0, still = 0, eligible = 0, oldWide = 0
        var times = [Double]()
        var passages = 0, rearScenes = 0
        var groupedCases = 0, oldSingles = 0, newSingles = 0, pairedStops = 0
        var closer = 0, full = 0, measured = 0, smartCloser = 0
        var defaultCases = 0, defaultBefore = 0, defaultAfter = 0
        for photo in photos {
            let fit = ViewTransform(imageSize: photo.size, viewSize: CGSize(width: 6144, height: 3456))
            for profile in setup.modes where profile.composition.hasDirectorStyle || profile.camera["cinematic-style"] == "director" {
                let clock = ContinuousClock.now
                let plan = CinematicPath.plan(from: fit, boxes: photo.boxes, chain: profile.chain, options: profile.composition,
                    size: profile.size, maximumFitScale: limit, intensity: 1, closeUps: true, attention: true, director: true, framing: context)
                let first = plan.stops(from: fit, style: .director, ending: .automatic, maximumStops: 3)
                let duration = clock.duration(to: .now).components
                if profile.name == setup.mode {
                    if let end = first.last, let crop = plan.finalCrop(for: end) {
                        let ratio = crop.applying(30).scale / end.scale
                        measured += 1
                        if ratio > 1.001 { closer += 1 }
                        if ratio > 1.299 { full += 1 }
                        #expect(ratio >= 1 && ratio <= 1.300001)
                        #expect(crop.applying(100).scale <= limit * fit.fitScale + 1e-6)
                    }
                    for kind in profile.chain {
                        if let c = SubjectFraming.composition(photo.boxes, kind: kind, options: profile.composition, imageSize: fit.imageSize, framing: context) {
                            let base = c.transform(fit, autoZoom: true, size: profile.size)
                            if FinalCrop(base: base, composition: c, limit: c.maxZoom).applying(30).scale > base.scale * 1.001 { smartCloser += 1 }
                            break
                        }
                    }
                }
                times.append(Double(duration.seconds)*1000 + Double(duration.attoseconds)/1e15)
                let grouped = CinematicSubjects.groupedDetails(photo.boxes, framing: context)
                if !grouped.isEmpty {
                    groupedCases += 1
                    var plain = context
                    plain.directorGroupOnly = []
                    let original = CinematicPath.plan(from: fit, boxes: photo.boxes, chain: profile.chain, options: profile.composition,
                        size: profile.size, maximumFitScale: limit, intensity: 1, closeUps: true, attention: true, director: true, framing: plain)
                    func singles(_ candidate: CinematicPlan, _ stops: [ViewTransform]) -> Int {
                        stops.filter { stop in candidate.subjectsByView.contains { $0.0 == stop && grouped.contains($0.1) } }.count
                    }
                    let prior = original.stops(from: fit, style: .director, ending: .automatic, maximumStops: 3)
                    let before = singles(original, prior), after = singles(plan, first)
                    oldSingles += before
                    newSingles += after
                    if profile.name == setup.mode {
                        defaultCases += 1
                        defaultBefore += before
                        defaultAfter += after
                    }
                    pairedStops += first.filter { stop in plan.subjectsByView.contains { $0.0 == stop && $0.1.isCombination } }.count
                }
                let next = plan.stops(from: fit, style: .director, ending: .automatic, maximumStops: 3, variation: 1)
                let classic = plan.stops(from: fit, style: .cinematic, ending: .automatic, maximumStops: 3)
                if plan.attention?.rear.isEmpty == false { rearScenes += 1 }
                let route = [fit] + first
                for i in route.indices.dropFirst().dropLast() {
                    let a = route[i-1], b = route[i], c = route[i+1]
                    let m = CinematicMove(from: a, to: b, style: .director, baseMS: 1400, final: false, intensity: 1, maximumFitScale: limit)
                    let n = CinematicMove(from: b, to: c, style: .director, baseMS: 1400, final: true, intensity: 1, maximumFitScale: limit)
                    if m.continuing(from: a, through: b, to: c, next: n, interest: 1) != nil { passages += 1; break }
                }
                cases += 1
                if plan.views.count > 1 { eligible += 1 }
                if first != next { changed += 1 }
                if first.last != next.last { endings += 1 }
                if first.isEmpty { still += 1 }
                if first.last == plan.views.first { wide += 1 }
                if classic.last == plan.views.first { oldWide += 1 }
                for path in [first,next] {
                    #expect(path.count <= 3)
                    #expect(path.allSatisfy { $0.scale <= fit.fitScale * limit + 1e-6 && $0.scale.isFinite })
                    #expect(zip([fit]+path,path).allSatisfy { CinematicPlan.distance($0,$1) > 1e-8 })
                }
            }
        }
        #expect(cases > 0 && changed > 0 && endings > 0)
        print("Final crop limit=\(limit) measured=\(measured) closer=\(closer) full=\(full) smartCloser=\(smartCloser)")
        print("Default profile limit=\(limit) grouped=\(defaultCases) before=\(defaultBefore) after=\(defaultAfter)")
        print("Grouped limit=\(limit) cases=\(groupedCases) isolated before=\(oldSingles) after=\(newSingles) combination stops=\(pairedStops)")
        print("Director routes limit=\(limit) passages=\(passages) rear=\(rearScenes) cases=\(cases) multi=\(eligible) changed=\(changed) endings=\(endings) classicGroup=\(oldWide) directorGroup=\(wide) empty=\(still) median=\(times.sorted()[cases/2]) p95=\(times.sorted()[cases*95/100])")
    }
}
