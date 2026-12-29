import Foundation
import Testing
@testable import LoupeCore

struct CinematicRouteTests {
    let fit = ViewTransform(imageSize: CGSize(width: 3000, height: 2000),
                            viewSize: CGSize(width: 1200, height: 800))

    func shot(_ x: Double, scale: Double = 1.2) -> ViewTransform {
        var result = fit.withMode(.actual(scale))
        result.center = CGPoint(x: x, y: 0.5)
        return result.clamped
    }

    @Test func stylesReserveTheEndingAndRespectTheirLimits() {
        let group = shot(0.5, scale: 0.5)
        let hero = shot(0.8)
        let plan = CinematicPlan(views: [group, hero, shot(0.2), shot(0.5)],
                                 opensWithGroup: true, primary: hero)
        func stops(_ style: CinematicStyle, _ ending: CinematicEnding = .automatic,
                   limit: Int = 4) -> [ViewTransform] {
            plan.stops(from: fit, style: style, ending: ending, maximumStops: limit)
        }
        #expect(stops(.subtle) == [group])
        #expect(stops(.subtle, .subject) == [group, hero])
        #expect(stops(.cinematic).count == 3)
        #expect(stops(.explore) == [group, shot(0.2), shot(0.5), hero])
        #expect(stops(.explore, limit: 2) == [group, hero])
        for style in CinematicStyle.allCases {
            for ending in CinematicEnding.allCases {
                let path = stops(style, ending)
                #expect(path.count <= style.limit)
                #expect(zip(path, path.dropFirst()).allSatisfy { $0 != $1 })
                switch ending {
                case .automatic: #expect(path.last == (style == .subtle ? group : hero))
                case .subject: #expect(path.last == hero)
                case .group: #expect(path.last == group)
                case .overview, .original: #expect(path.last == fit)
                }
            }
        }
    }

    @Test func weightedGroupAndTiesUseRealProfileGeometry() throws {
        let group = SubjectKind(rawValue: "cat+ball")!
        let cat = group.parts[0], ball = group.parts[1]
        let boxes = SubjectBoxes(faces: [], people: [], objects: [], saliency: [], detections: [
            .init(kind: cat, rect: CGRect(x: 0.08, y: 0.4, width: 0.1, height: 0.1), score: 1),
            .init(kind: ball, rect: CGRect(x: 0.8, y: 0.4, width: 0.1, height: 0.1), score: 1)
        ])
        var options = CompositionOptions()
        func plan() -> CinematicPlan {
            CinematicPath.plan(from: fit, boxes: boxes, chain: [group, cat, ball],
                               options: options, size: 1, maximumFitScale: 2, intensity: 1, framing: .init())
        }
        let tied = plan()
        #expect(tied.ambiguous)
        #expect(tied.stops(from: fit, style: .cinematic, ending: .automatic, maximumStops: 4).last == tied.views.first)
        #expect(tied.stops(from: fit, style: .cinematic, ending: .subject, maximumStops: 4).last == tied.primary)
        options.weights[ball] = 3
        let weighted = plan()
        let hero = try #require(weighted.primary)
        #expect(hero.center.x > 0.5)
        #expect(weighted.stops(from: fit, style: .cinematic, ending: .automatic, maximumStops: 4).last == hero)
    }

    @Test func overviewAndOriginalDifferWithCarriedZoom() {
        let start = shot(0.7)
        let plan = CinematicPlan(views: [shot(0.2)])
        #expect(plan.stops(from: start, style: .explore, ending: .original, maximumStops: 4).last == start)
        #expect(plan.stops(from: start, style: .explore, ending: .overview, maximumStops: 4).last == fit)
        #expect(CinematicPlan(views: []).stops(from: start, style: .explore, ending: .overview, maximumStops: 4).isEmpty)
    }

    @Test func longCrossingWidensSmoothlyAndRespectsTiming() {
        let left = shot(0.2), right = shot(0.8)
        func move(_ to: ViewTransform, _ style: CinematicStyle = .cinematic,
                  final: Bool = false, baseMS: Int = 1400) -> CinematicMove {
            CinematicMove(from: left, to: to, style: style, baseMS: baseMS, final: final,
                          intensity: 1, maximumFitScale: 3)
        }
        let crossing = move(right)
        #expect(crossing.duration > move(shot(0.3)).duration)
        #expect(move(right, final: true).duration > crossing.duration)
        #expect(move(right, baseMS: 6000).duration <= 6)
        #expect(move(right, .subtle).pullback == 0)
        #expect(move(shot(0.3)).pullback == 0)
        #expect(crossing.frame(from: left, to: right, fraction: 0) == left)
        #expect(crossing.frame(from: left, to: right, fraction: 1) == right)
        #expect(crossing.frame(from: left, to: right, fraction: 0.5).scale < left.scale)
        for i in 1..<100 {
            let frame = crossing.frame(from: left, to: right, fraction: Double(i) / 100)
            #expect(frame.scale >= fit.fitScale && frame.scale <= left.scale)
            #expect(frame == frame.clamped)
        }
    }
}
