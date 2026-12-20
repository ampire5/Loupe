import Foundation
import Testing
@testable import LoupeCore

@Test(.enabled(if: ProcessInfo.processInfo.environment["LOUPE_DIRECTOR_REPLAY"] != nil))
func localDirectorReplay() throws {
    let dir = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["LOUPE_DIRECTOR_REPLAY"]))
    let setup = DetectorSetup.load(from: dir.appendingPathComponent("detector.conf")).0
    let context = DetectorFraming(setup)
    let profiles = setup.modes.filter { $0.composition.hasDirectorStyle }
    #expect(!profiles.isEmpty)
    struct Photo: Decodable { var size: CGSize; var boxes: SubjectBoxes }
    let photos = try JSONDecoder().decode([Photo].self, from: Data(contentsOf: dir.appendingPathComponent("photos.json")))
    var cases = 0, changed = 0, adapted = 0, revised = 0, removed = 0
    for photo in photos {
        let fit = ViewTransform(imageSize: photo.size, viewSize: CGSize(width: 6144, height: 3456))
        for profile in profiles {
            let options = profile.composition
            func view(_ options: CompositionOptions) -> ViewTransform {
                for kind in profile.chain {
                    if let c = SubjectFraming.composition(photo.boxes, kind: kind, options: options, imageSize: photo.size, framing: context) {
                        return c.transform(fit, autoZoom: true, size: profile.size)
                    }
                }
                return fit
            }
            let actual = view(options)
            #expect(actual.scale.isFinite && actual.scale >= fit.fitScale - 1e-7)
            var plain = options
            plain.directorStyle = nil
            if view(plain) != actual { changed += 1 }
            var staticStyle = options
            staticStyle.sceneContext = false
            if view(staticStyle) != actual { adapted += 1 }
            var plan = CinematicPath.plan(from: fit, boxes: photo.boxes, chain: profile.chain, options: options,
                size: profile.size, maximumFitScale: 1.9, intensity: 1, closeUps: true, attention: true, framing: context)
            let stops = plan.stops(from: fit, style: .cinematic, ending: .automatic, maximumStops: 4)
            plan.attention = nil
            let old = plan.stops(from: fit, style: .cinematic, ending: .automatic, maximumStops: 4)
            #expect(stops.last == old.last && stops.count <= old.count)
            if stops != old { revised += 1 }
            removed += old.count - stops.count
            cases += 1
        }
    }
    print("Director replay cases=\(cases) changed=\(changed) adapted=\(adapted) revised=\(revised) removed=\(removed)")
}
