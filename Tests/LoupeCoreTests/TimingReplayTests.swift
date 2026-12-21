import Testing
import Foundation
@testable import LoupeCore

@Test(.enabled(if: ProcessInfo.processInfo.environment["LOUPE_TIMING_REPLAY"] != nil))
func timingReplay() throws {
    let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LOUPE_TIMING_REPLAY"]!)
    let setup = DetectorSetup.load(from: folder.appendingPathComponent("detector.conf")).0
    struct Photo: Decodable { var size: CGSize; var boxes: SubjectBoxes }
    let photos = try JSONDecoder().decode([Photo].self, from: Data(contentsOf: folder.appendingPathComponent("photos.json")))
    for profile in setup.modes {
        let style = CinematicStyle(rawValue: profile.camera["cinematic-style"] ?? "") ?? .cinematic
        var pauses = [Int]()
        var count = 0, tighter = 0
        let limit = Double(profile.camera["cinematic-max-zoom"] ?? "") ?? 1.9
        for photo in photos {
            let fit = ViewTransform(imageSize: photo.size, viewSize: CGSize(width: 6144, height: 3456))
            let plan = CinematicPath.plan(from: fit, boxes: photo.boxes, chain: profile.chain, options: profile.composition,
                size: profile.size, maximumFitScale: limit, intensity: 1, closeUps: true, attention: true,
                director: style == .director, framing: DetectorFraming(setup))
            let stops = plan.stops(from: fit, style: style, ending: .automatic, maximumStops: 4)
            if let end = stops.last {
                #expect(end.scale <= fit.fitScale * limit + 1e-6)
                if plan.closerEndings.contains(where: { $0.1 == end }) { tighter += 1 }
            }
            let beats = plan.timing(for: stops, from: fit, style: style)
            if !beats.isEmpty {
                #expect(beats.count == stops.count)
                #expect(beats.allSatisfy { (0.4...1.6).contains($0.hold) && (0.9...1.1).contains($0.travel) })
                count += 1
            }
            pauses += beats.dropLast().map { Int(($0.hold * 300).rounded()) }
        }
        pauses.sort()
        if !pauses.isEmpty { print("RHYTHM", profile.name, photos.count, count, pauses.count, "closer", tighter, [5,50,95].map { pauses[pauses.count * $0 / 100] }) }
    }
}
