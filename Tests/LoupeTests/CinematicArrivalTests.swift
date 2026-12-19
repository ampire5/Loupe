import Foundation
import LoupeCore
import QuartzCore
import Testing
@testable import Loupe

@MainActor struct CinematicArrivalTests {
    @Test func lateDetectionAndLongTransitionKeepOneCircuit() throws {
        let camera = CinematicController()
        let visit = CinematicController.Visit(navigation: 1, url: URL(fileURLWithPath: "/test.jpg"),
            source: nil, image: ObjectIdentifier(camera), revision: 1, appliesOrientation: true)
        let start = ViewTransform(imageSize: CGSize(width: 2400, height: 1600),
                                  viewSize: CGSize(width: 1200, height: 800)).withMode(.actual(1))
        var other = start
        other.center.x = 0.7
        var moves: [ViewTransform] = []
        camera.onTransform = { moves.append($0) }
        let config = CinematicController.Configuration(enabled: true, pauseMS: 0, transitionMS: 1500)
        #expect(config.presentationTimeout > 1.5)
        camera.begin(visit, fit: start, configuration: config)
        let request = try #require(camera.appearanceForSnapshot(transition: 7))
        let time = CACurrentMediaTime()
        request.presented(time)
        camera.setTargets([start, other], for: visit, at: time + 0.7)
        camera.transitionResolved(6)
        #expect(!camera.isMoving)
        camera.transitionResolved(7)
        #expect(camera.isMoving)
        camera.tick(at: time + 4)
        camera.tick(at: time + 8)
        #expect(moves == [other, start])
        #expect(camera.visit == nil)
        camera.begin(visit, fit: start, configuration: config)
        camera.cancel()
        request.presented(time + 10)
        camera.setTargets([other], for: visit, at: time + 10)
        #expect(camera.visit == nil)
    }
}
