import Foundation
import LoupeCore
import QuartzCore
import Testing
@testable import Loupe

@MainActor struct CinematicArrivalTests {
    @Test func finalCropChangesOnlySubjectEndings() throws {
        let fit = ViewTransform(imageSize: CGSize(width: 6000, height: 6000), viewSize: CGSize(width: 900, height: 900))
        let boxes = SubjectBoxes(faces: [], people: [], objects: [CGRect(x: 0.32, y: 0.32, width: 0.36, height: 0.36)], saliency: [])
        let plan = CinematicPath.plan(from: fit, boxes: boxes, chain: [.object], options: .init(), size: 0.7,
                                      maximumFitScale: 4, intensity: 1)
        func frame(_ percent: Int, _ ending: CinematicEnding, pan: Bool = false) throws -> ViewTransform {
            let camera = CinematicController()
            let visit = CinematicController.Visit(navigation: 1, url: URL(fileURLWithPath: "/test.jpg"),
                source: nil, image: ObjectIdentifier(camera), revision: 1, appliesOrientation: true)
            var result = fit
            camera.onTransform = { result = $0 }
            camera.begin(visit, fit: fit, configuration: .init(enabled: true, panOnly: pan, ending: ending, movementMS: 0, finalCrop: percent))
            camera.setTargets(plan, for: visit, at: CACurrentMediaTime())
            try #require(camera.appearanceForSnapshot(transition: nil)).presented(CACurrentMediaTime())
            return result
        }
        let base = try frame(0, .automatic)
        #expect(abs(try frame(30, .automatic).scale / base.scale - 1.3) < 1e-8)
        #expect(try frame(30, .original) == fit)
        #expect(try frame(30, .overview) == fit)
        #expect(try frame(30, .automatic, pan: true) == base)
    }

    @Test func renderFlightSamplesTheSameLegWithoutMainThreadTicks() throws {
        let camera = CinematicController()
        let start = ViewTransform(imageSize: CGSize(width: 2400, height: 1600),
                                  viewSize: CGSize(width: 1200, height: 800)).withMode(.fit)
        let end = start.withMode(.actual(1))
        let visit = CinematicController.Visit(navigation: 1, url: URL(fileURLWithPath: "/test.jpg"),
            source: nil, image: ObjectIdentifier(camera), revision: 1, appliesOrientation: true)
        var transforms: [ViewTransform] = []
        camera.onTransform = { transforms.append($0) }
        camera.begin(visit, fit: start, configuration: .init(enabled: true))
        camera.setTargets(.init(views: [end]), for: visit, at: CACurrentMediaTime())
        try #require(camera.appearanceForSnapshot(transition: nil)).presented(CACurrentMediaTime())
        let flight = try #require(camera.flight)
        let time = flight.started + flight.move.duration * 0.5
        let middle = flight.frame(at: time)
        #expect(flight.frame(at: flight.started - 1) == start)
        #expect(flight.frame(at: flight.started + flight.move.duration + 1) == end)
        #expect(middle.scale > start.scale && middle.scale < end.scale)
        #expect(transforms.isEmpty)
        camera.tick(at: time)
        #expect(transforms == [middle])
        camera.cancel()
        #expect(camera.flight == nil)
    }

    @Test func terminalTransformObserverCanCancelOrReplaceTheFlight() throws {
        for replace in [false, true] {
            let camera = CinematicController()
            let start = ViewTransform(imageSize: CGSize(width: 2400, height: 1600),
                                      viewSize: CGSize(width: 1200, height: 800)).withMode(.fit)
            let end = start.withMode(.actual(1))
            let visit = CinematicController.Visit(navigation: 1, url: URL(fileURLWithPath: "/test.jpg"),
                source: nil, image: ObjectIdentifier(camera), revision: 1, appliesOrientation: true)
            var rendered: CinematicFlight?
            var retired: [CinematicFlight] = []
            camera.onFrames = { flight, moving in
                if moving { rendered = flight }
                else {
                    retired.append(flight)
                    if rendered === flight { rendered = nil }
                }
            }
            func begin() throws {
                camera.begin(visit, fit: start, configuration: .init(enabled: true))
                camera.setTargets(.init(views: [end]), for: visit, at: CACurrentMediaTime())
                try #require(camera.appearanceForSnapshot(transition: nil)).presented(CACurrentMediaTime())
            }
            try begin()
            let original = try #require(camera.flight)
            camera.onTransform = { _ in
                camera.cancel()
                if replace {
                    do { try begin() }
                    catch { Issue.record("Could not start replacement camera: \(error)") }
                }
            }
            camera.tick(at: original.started + original.move.duration + 1)
            #expect(retired.count == 1)
            #expect(retired.first === original)
            #expect(rendered === camera.flight)
            #expect(camera.isMoving == replace)
            camera.onTransform = nil
            camera.cancel()
            #expect(rendered == nil)
        }
    }

    @Test func missedAppearanceRetriesOnceAndRetainsTransitionAndTargets() throws {
        let camera = CinematicController()
        let start = ViewTransform(imageSize: CGSize(width: 1600, height: 900),
                                  viewSize: CGSize(width: 800, height: 450)).withMode(.fit)
        let end = start.withMode(.actual(1))
        let visit = CinematicController.Visit(navigation: 1, url: URL(fileURLWithPath: "/test.png"),
            source: nil, image: ObjectIdentifier(camera), revision: 1, appliesOrientation: true)
        var retries = 0
        var moves: [ViewTransform] = []
        camera.onRetryAppearance = { retries += 1 }
        camera.onTransform = { moves.append($0) }
        for success in [true, false] {
            camera.begin(visit, fit: start, configuration: .init(enabled: true))
            camera.setTargets(.init(views: [end]), for: visit, at: CACurrentMediaTime())
            let first = try #require(camera.appearanceForSnapshot(transition: 7))
            first.presented(nil)
            let retry = try #require(camera.appearanceForSnapshot(transition: nil))
            #expect(first !== retry)
            first.presented(CACurrentMediaTime())
            retry.presented(success ? CACurrentMediaTime() : nil)
            #expect(!camera.isMoving)
            if success {
                camera.transitionResolved(7)
                #expect(camera.isMoving)
                camera.tick(at: CACurrentMediaTime() + 10)
            }
            #expect(camera.visit == nil)
            #expect(moves == [end])
            moves.removeAll()
        }
        #expect(retries == 2)
    }

    @Test func burstWaitsForLastPhotoAndRespectsCancellation() async throws {
        let camera = CinematicController()
        let start = ViewTransform(imageSize: CGSize(width: 1600, height: 900),
                                  viewSize: CGSize(width: 800, height: 450)).withMode(.fit)
        let end = start.withMode(.actual(1))
        let visit = CinematicController.Visit(navigation: 1, url: URL(fileURLWithPath: "/test.png"),
            source: nil, image: ObjectIdentifier(camera), revision: 1, appliesOrientation: true)
        var moved = 0
        camera.onTransform = { _ in moved += 1 }
        for cancel in [true, false] {
            camera.begin(visit, fit: start, configuration: .init(enabled: true, afterBurst: true, movementMS: 0))
            let request = try #require(camera.appearanceForSnapshot(transition: nil))
            camera.setTargets(.init(views: [end]), for: visit, at: CACurrentMediaTime())
            request.presented(CACurrentMediaTime())
            #expect(moved == 0)
            if cancel { camera.cancel() }
            try await Task.sleep(for: .milliseconds(350))
            #expect(moved == (cancel ? 0 : 1))
            #expect(camera.visit == nil)
        }
    }

    @Test func onlyTimedOutAutomaticVisitsHandBackToSmartZoom() throws {
        let camera = CinematicController()
        let visit = CinematicController.Visit(navigation: 1, url: URL(fileURLWithPath: "/test.png"),
            source: nil, image: ObjectIdentifier(camera), revision: 1, appliesOrientation: true)
        let start = ViewTransform(imageSize: CGSize(width: 1600, height: 900),
                                  viewSize: CGSize(width: 800, height: 450)).withMode(.fit)
        var released: [CinematicController.Visit] = []
        camera.onDetectionTimeout = { released.append($0) }
        for config in [CinematicController.Configuration(enabled: true), .init(enabled: true, preview: true),
                       .init(enabled: true, maximumStops: 2)] {
            camera.begin(visit, fit: start, configuration: config)
            let request = try #require(camera.appearanceForSnapshot(transition: nil))
            let time = CACurrentMediaTime()
            request.presented(time)
            camera.setTargets(.init(views: [start.withMode(.actual(1))]), for: visit, at: time + 3)
            #expect(camera.visit == nil)
        }
        #expect(released == [visit])
    }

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
        camera.setTargets(.init(views: [start, other]), for: visit, at: time + 0.7)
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
        camera.setTargets(.init(views: [other]), for: visit, at: time + 10)
        #expect(camera.visit == nil)
    }

    @Test func slideshowAdoptionAndStaticFramingPreserveTheChosenEnding() throws {
        let camera = CinematicController()
        let visit = CinematicController.Visit(navigation: 1, url: URL(fileURLWithPath: "/test.jpg"),
            source: nil, image: ObjectIdentifier(camera), revision: 1, appliesOrientation: true)
        let start = ViewTransform(imageSize: CGSize(width: 2400, height: 1600),
                                  viewSize: CGSize(width: 1200, height: 800))
        let group = start.withMode(.actual(0.6))
        var hero = start.withMode(.actual(1.2))
        hero.center.x = 0.75
        var other = hero
        other.center.x = 0.25
        let plan = CinematicPlan(views: [group, hero, other], opensWithGroup: true, primary: hero)
        for duration in [1400, 0] {
            var moves: [ViewTransform] = []
            camera.onTransform = { moves.append($0) }
            camera.begin(visit, fit: start, configuration: .init(enabled: true, style: .explore,
                                                                 movementMS: duration, pauseMS: 0))
            let request = try #require(camera.appearanceForSnapshot(transition: nil))
            let time = CACurrentMediaTime()
            camera.setTargets(plan, for: visit, at: time)
            request.presented(time)
            camera.limitToSlideshow()
            camera.tick(at: time + 7)
            camera.tick(at: time + 14)
            #expect(moves == (duration == 0 ? [hero] : [group, hero]))
            #expect(camera.visit == nil)
        }
    }
}
