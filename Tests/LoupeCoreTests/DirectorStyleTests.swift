import Foundation
import Testing
@testable import LoupeCore

struct DirectorStyleTests {
    let cat = SubjectKind(rawValue: "cat")!
    let box = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)
    let fit = ViewTransform(imageSize: CGSize(width: 2000, height: 2000), viewSize: CGSize(width: 400, height: 400))
    let data = #"{"kinds":[["cat"]],"ignore":[],"scale":[0.1,1,1,1,1,1,1,1,1,1],"rows":[[1,0.9,0,0.5,0.05,0.05,0.05,0.05,1,0,0,1]]}"#
    var boxes: SubjectBoxes {
        .init(faces: [], people: [], objects: [], saliency: [], detections: [.init(kind: cat, rect: box, score: 1)])
    }

    @Test func styleRoundTripAndProtection() throws {
        var options = CompositionOptions()
        options.maxCrop = [cat: 0]
        #expect(options.set("director-style", data) == true)
        let scene = try #require(options.directorStyle?.prepare(boxes, framing: .init(), adapt: true))
        #expect(scene.frequency(of: [cat]) == 1)
        #expect(scene.frequency(of: [.person]) == nil)
        #expect(options.set("director-style", "{}") == false)
        #expect(options.set("scene-context", "perhaps") == false)
        let profile = FramingProfile(name: "test", chain: [cat], size: 0.6, composition: options)
        let restored = try JSONDecoder().decode(FramingProfile.self, from: JSONEncoder().encode(profile))
        #expect(restored == profile)
        let text = try profile.draft.writing(in: "[classes]\nCAT=cat\n", creating: true, camera: ["cinematic-attention":"yes"])
        let mode = try #require(DetectorSetup.parse(text).0.modes.first)
        #expect(mode.composition == options)
        #expect(mode.camera["cinematic-attention"] == "yes")
        func framing() throws -> SubjectComposition {
            try #require(SubjectFraming.composition(boxes, kind: cat, options: options, imageSize: fit.imageSize, framing: DetectorFraming()))
        }
        let styled = try framing()
        options.sceneContext = false
        #expect(try framing().directorScene != nil)
        options.directorStyle = nil
        let plain = try framing()
        let view = styled.transform(fit, autoZoom: true, size: 0.6)
        #expect(view.scale > plain.transform(fit, autoZoom: true, size: 0.6).scale)
        #expect(FramingEvaluation.visibility(FramingEvaluation.project(box, in: view)) > 0.999)
        #expect(styled.transform(fit, autoZoom: false, size: 0.6) == plain.transform(fit, autoZoom: false, size: 0.6))
    }

    @Test func keepEndpointAndOpeningButSkipRepeat() throws {
        let attention = try #require(CameraAttention(boxes: boxes, framing: DetectorFraming(), chain: [cat]))
        let first = fit.withMode(.actual(0.5))
        let end = fit.withMode(.actual(0.7))
        #expect(attention.refine(start: fit, stops: [end, first, end], keepOpening: false) == [end])
        #expect(attention.refine(start: fit, stops: [first, first, end], keepOpening: true) == [first, end])
        #expect(attention.refine(start: fit, stops: [first, fit], keepOpening: false) == [first, fit])
        #expect(CameraAttention(boxes: boxes, framing: DetectorFraming(), chain: [.face]) == nil)
    }
}
