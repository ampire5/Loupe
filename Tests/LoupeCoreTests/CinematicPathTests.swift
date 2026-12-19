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

    @Test func onlyDistinctAllowedGroupsBecomeStops() {
        let face = CGRect(x: 0.16, y: 0.32, width: 0.14, height: 0.18)
        let samePerson = CGRect(x: 0.13, y: 0.28, width: 0.24, height: 0.42)
        let object = CGRect(x: 0.7, y: 0.54, width: 0.16, height: 0.17)
        let boxes = SubjectBoxes(faces: [face], people: [samePerson], objects: [object], saliency: [])
        var options = CompositionOptions()
        options.protectionScope = .selected
        let targets = CinematicPath.targets(from: fit, boxes: boxes, chain: [.face, .person, .object],
                                            options: options, size: 0.7, maximumFitScale: 2, intensity: 1)
        #expect(targets.count == 2)
        #expect((targets.first?.center.x ?? 1) < 0.5)
        #expect((targets.last?.center.x ?? 0) > 0.5)
        #expect(targets.allSatisfy { $0.scale <= fit.scale * 2 })
        let overlap = CinematicPath.targets(from: fit, boxes: boxes, chain: [.face, .person],
                                            options: options, size: 0.7, maximumFitScale: 2, intensity: 1)
        #expect(overlap == Array(targets.prefix(1)))
        options.protectionScope = .all
        let protected = CinematicPath.targets(from: fit, boxes: boxes, chain: [.face, .object],
                                              options: options, size: 0.7, maximumFitScale: 2, intensity: 1)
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
        let targets = CinematicPath.targets(from: fit, boxes: boxes, chain: [.face], options: options,
                                            size: 0.7, maximumFitScale: 2, intensity: 1)
        #expect(targets.count == 2)
        #expect((targets.first?.center.x ?? 1) < 0.5)
        #expect((targets.last?.center.x ?? 0) > 0.5)
    }

    @Test func emptyDetectionAndZeroStrengthStayAtFit() {
        let boxes = SubjectBoxes(faces: [CGRect(x: 0.18, y: 0.22, width: 0.1, height: 0.2)],
                                 people: [], objects: [], saliency: [])
        #expect(CinematicPath.targets(from: fit, boxes: boxes, chain: [.object],
                                      options: CompositionOptions(), size: 0.7, maximumFitScale: 2, intensity: 1).isEmpty)
        #expect(CinematicPath.targets(from: fit, boxes: boxes, chain: [.face],
                                      options: CompositionOptions(), size: 0.7, maximumFitScale: 2, intensity: 0).isEmpty)
        let gentle = CinematicPath.targets(from: fit, boxes: boxes, chain: [.face],
                                           options: CompositionOptions(), size: 0.7, maximumFitScale: 2, intensity: 0.5)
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
        let targets = CinematicPath.targets(from: start, boxes: boxes, chain: [.face], options: options,
                                            size: 0.7, maximumFitScale: 2, intensity: 1)
        #expect(targets.count == 3)
        if let first = targets.first {
            let again = CinematicPath.targets(from: first, boxes: boxes, chain: [.face], options: options,
                                               size: 0.7, maximumFitScale: 2, intensity: 1)
            #expect(again.first == first)
            #expect(again.count == 3)
        }
        #expect(targets.allSatisfy { abs($0.scale - start.scale) < 1e-8 })
        #expect(targets.first!.center.x < start.center.x)
        #expect(targets.last!.center.x > start.center.x)
        #expect(CinematicPath.transform(from: start, to: targets.first!, fraction: 0) == start)
    }
}
