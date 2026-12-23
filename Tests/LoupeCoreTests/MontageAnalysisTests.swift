import Foundation
import Testing
@testable import LoupeCore

struct MontageAnalysisTests {
    @Test func distinctConfiguredPairsAreRankedAndReserveIsSeparate() {
        let cat = SubjectKind(rawValue: "cat")!
        let ball = SubjectKind(rawValue: "ball")!
        let toy = SubjectKind(rawValue: "toy")!
        let flower = SubjectKind(rawValue: "flower")!
        let pair = SubjectKind(rawValue: "cat+ball")!
        let second = SubjectKind(rawValue: "cat+toy")!
        let a = CGRect(x: 0.10, y: 0.17, width: 0.10, height: 0.14)
        let b = CGRect(x: 0.20, y: 0.19, width: 0.08, height: 0.08)
        let c = CGRect(x: 0.70, y: 0.63, width: 0.12, height: 0.16)
        let d = CGRect(x: 0.80, y: 0.69, width: 0.08, height: 0.06)
        let reserve = CGRect(x: 0.2, y: 0.8, width: 0.06, height: 0.08)
        let boxes = SubjectBoxes(faces: [], people: [], objects: [], saliency: [], detections: [
            .init(kind: cat, rect: a, score: 0.95), .init(kind: ball, rect: b, score: 0.95),
            .init(kind: cat, rect: c, score: 0.90), .init(kind: toy, rect: d, score: 0.90),
            .init(kind: flower, rect: reserve, score: 0.99)
        ])
        var framing = DetectorFraming()
        framing.directorContext = [pair, second]
        framing.panelDetails = [toy]
        framing.panelReserve = [flower]
        var options = CompositionOptions()
        options.finishWeights[second] = 2
        let scene = MontageEdit.analyze(boxes: boxes, plans: [a, b, reserve], options: options,
                                        pose: false, framing: framing)
        #expect(scene.interactions.count == 2)
        #expect(scene.interactions.first?.name == pair.title)
        #expect(scene.interactions.first?.members == [a, b])
        #expect(scene.interactions.max { $0.finish < $1.finish }?.name == second.title)
        options.weights = [cat: 4, ball: 0.25, toy: 4]
        options.holdWeights = [pair: 0, second: 3]
        options.finishWeights = [pair: 0, second: 3]
        #expect(options.layoutOptions == CompositionOptions())
        let changed = MontageEdit.analyze(boxes: boxes, plans: [a, b, reserve], options: options,
                                          pose: false, framing: framing)
        #expect(changed.targets == scene.targets)
        #expect(changed.panelDetails == scene.panelDetails)
        let count = MontageEdit.autoCount(scene, aspect: 1.5)
        #expect(MontageEdit.autoCount(changed, aspect: 1.5) == count)
        func grid(_ subject: MontageEdit.Scene) -> [SIMD4<Float>] {
            MontageEdit.grid(subject,aspect:1.5,size:CGSize(width:1200,height:800),count:count,smart:true,flip:false,feather:0)
        }
        #expect(grid(changed) == grid(scene))
        #expect(scene.panelDetails == [d])
        #expect(scene.reserve == [reserve])
        #expect(scene.targets.prefix(2).allSatisfy { scene.role($0) == .link })
    }

    @Test func nestedSameClassHitsCollapseWhileDistinctObjectsAndClassesRemain() {
        let cat = SubjectKind(rawValue: "cat")!
        let ball = SubjectKind(rawValue: "ball")!
        let wide = CGRect(x: 0.20, y: 0.20, width: 0.30, height: 0.30)
        let nested = CGRect(x: 0.26, y: 0.26, width: 0.18, height: 0.18)
        let separate = CGRect(x: 0.70, y: 0.25, width: 0.22, height: 0.22)
        let hits: [SubjectBoxes.Detection] = [
            .init(kind: cat, rect: wide, score: 0.9),
            .init(kind: cat, rect: nested, score: 0.8),
            .init(kind: ball, rect: nested, score: 0.95),
            .init(kind: cat, rect: separate, score: 0.8)
        ]
        let accepted = MontageEdit.montageHits(hits, score: 0.5)
        #expect(accepted.contains(hits[0]))
        #expect(!accepted.contains(hits[1]))
        #expect(accepted.contains(hits[2]))
        #expect(accepted.contains(hits[3]))
    }

    @Test func poseCacheIsOptionalAndPosePreservesSemanticAnchor() throws {
        let focus = CGRect(x: 0.32, y: 0.2, width: 0.12, height: 0.14)
        var boxes = SubjectBoxes(faces: [focus], people: [], objects: [], saliency: [])
        let plain = try JSONDecoder().decode(SubjectBoxes.self, from: JSONEncoder().encode(boxes))
        #expect(plain.poses == nil)
        boxes.poses = [[0: .init(x: 0.38, y: 0.25), 1: .init(x: 0.38, y: 0.36),
                        2: .init(x: 0.21, y: 0.40), 3: .init(x: 0.52, y: 0.40),
                        8: .init(x: 0.38, y: 0.69), 9: .init(x: 0.28, y: 0.72),
                        10: .init(x: 0.48, y: 0.72), 11: .init(x: 0.26, y: 0.9)]]
        boxes.poseAspect = 1
        let enriched = try JSONDecoder().decode(SubjectBoxes.self, from: JSONEncoder().encode(boxes))
        #expect(enriched == boxes)
        let ordinary = MontageEdit.analyze(boxes: enriched, plans: [focus], options: .init(), pose: false,
                                           framing: .init())
        let scene = MontageEdit.analyze(boxes: enriched, plans: [focus], options: .init(), pose: true,
                                        framing: .init())
        #expect(ordinary.skeletons.isEmpty)
        #expect(scene.skeletons.count == 1)
        #expect(scene.semantic == ordinary.semantic)
        #expect(scene.targets.first == ordinary.targets.first)
        #expect(scene.poseOverview?.contains(CGPoint(x: 0.26, y: 0.9)) == true)
    }

    @Test func panelPolicyLoadsWithDetectorButDoesNotAffectInferenceIdentity() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("detector.conf")
        try Data("[classes]\nCAT=cat\nBALL=ball\nTOY=toy\n".utf8).write(to: url)
        let setup = DetectorSetup.load(from: url).0
        try Data(#"{"detail":["ball"],"reserve":["toy"],"person":["cat"],"paired":["wheel"],"paired-lower-limbs":["shoe","boot"],"inset":["hub"],"contact":["ball"]}"#.utf8)
            .write(to: folder.appendingPathComponent("panel-priorities.json"))
        let configured = DetectorSetup.load(from: url).0
        let framing = DetectorFraming(configured)
        #expect(framing.panelDetails == [SubjectKind(rawValue: "ball")!])
        #expect(framing.panelReserve == [SubjectKind(rawValue: "toy")!])
        #expect(framing.panelPeople == [SubjectKind(rawValue: "cat")!])
        #expect(framing.pairedKinds == [SubjectKind(rawValue:"wheel")!,SubjectKind(rawValue:"shoe")!,SubjectKind(rawValue:"boot")!])
        #expect(framing.lowerBodyPairKinds == [SubjectKind(rawValue:"shoe")!,SubjectKind(rawValue:"boot")!])
        #expect(framing.insetKinds == [SubjectKind(rawValue:"hub")!])
        #expect(framing.contactKinds == [SubjectKind(rawValue:"ball")!])
        #expect(setup.analysisID == configured.analysisID)
    }
}

extension MontageAnalysisTests {
    @Test func lowerLimbPairUsesTwoVariantsAndTheVisiblePose() throws {
        let shoe = try #require(SubjectKind(rawValue:"shoe"))
        let boot = try #require(SubjectKind(rawValue:"boot"))
        var rules = DetectorFraming()
        rules.pairedKinds = [shoe,boot]
        rules.lowerBodyPairKinds = [shoe,boot]
        rules.panelDetails = [shoe,boot]
        let left = CGRect(x:0.16,y:0.75,width:0.08,height:0.1)
        let right = CGRect(x:0.73,y:0.54,width:0.14,height:0.11)
        let person = CGRect(x:0.10,y:0.10,width:0.80,height:0.85)
        var boxes = SubjectBoxes(faces:[],people:[person],objects:[],saliency:[],detections:[
            .init(kind:shoe,rect:left,score:0.95),.init(kind:boot,rect:right,score:0.93)])
        boxes.poses = [[9:.init(x:0.40,y:0.33),10:.init(x:0.52,y:0.32),
                        11:.init(x:0.31,y:0.59),12:.init(x:0.68,y:0.44),
                        13:.init(x:0.20,y:0.80),14:.init(x:0.80,y:0.59)]]
        let paired = boxes.pairedForFraming(rules)
        #expect(paired.detections.count == 1)
        let combined = try #require(paired.detections.first?.rect)
        #expect(combined.contains(left.union(right)))
        #expect(combined.contains(CGPoint(x:0.52,y:0.32)))
        let scene = MontageEdit.analyze(boxes:boxes,plans:[left,right],options:.init(),pose:true,framing:rules)
        #expect(scene.paired == [combined])
        #expect(scene.panelDetails == [combined])
        #expect(!scene.targets.contains(left) && !scene.targets.contains(right))
        boxes.poses = nil
        boxes.people = [CGRect(x:0,y:0,width:0.45,height:1),CGRect(x:0.55,y:0,width:0.45,height:1)]
        #expect(boxes.pairedForFraming(rules).detections.count == 2)
        boxes.people = []
        #expect(boxes.pairedForFraming(rules).detections.first?.rect == left.union(right))
    }

    @Test func nearbyDetailAndSingleFaceCanShareAPortrait() {
        let ball = SubjectKind(rawValue:"ball")!
        let face = CGRect(x:0.42,y:0.12,width:0.16,height:0.14)
        let part = CGRect(x:0.39,y:0.34,width:0.21,height:0.12)
        var rules = DetectorFraming()
        rules.panelDetails = [ball]
        let boxes = SubjectBoxes(faces:[face],people:[CGRect(x:0.21,y:0.04,width:0.57,height:0.92)],
                                 objects:[],saliency:[],detections:[.init(kind:ball,rect:part,score:0.95)])
        var options = CompositionOptions()
        func scene() -> MontageEdit.Scene {
            MontageEdit.analyze(boxes:boxes,plans:[face,part],options:options,pose:false,framing:rules)
        }
        let combined = scene()
        #expect(combined.semantic?.contains(face.union(part)) == true)
        #expect(combined.interactions.isEmpty)
        options.sceneContext = false
        #expect(scene().semantic == face)
    }
}

extension MontageAnalysisTests {
    @Test func independentPairsPreserveInspectionOfTheirOwnParent() throws {
        let parent = try #require(SubjectKind(rawValue:"wheel"))
        let other = try #require(SubjectKind(rawValue:"light"))
        let child = try #require(SubjectKind(rawValue:"hub"))
        let a = CGRect(x:0.25,y:0.2,width:0.20,height:0.20)
        let b = CGRect(x:0.48,y:0.22,width:0.20,height:0.20)
        let c = CGRect(x:0.25,y:0.65,width:0.17,height:0.15)
        let d = CGRect(x:0.43,y:0.65,width:0.17,height:0.15)
        let first = CGRect(x:0.31,y:0.26,width:0.05,height:0.05)
        let second = CGRect(x:0.54,y:0.28,width:0.05,height:0.05)
        var rules = DetectorFraming()
        rules.pairedKinds = [parent, other]
        rules.insetKinds = [child]
        let boxes = SubjectBoxes(faces:[],people:[],objects:[],saliency:[],detections:[
            .init(kind:parent,rect:a,score:0.90),.init(kind:parent,rect:b,score:0.90),
            .init(kind:other,rect:c,score:0.99),.init(kind:other,rect:d,score:0.99),
            .init(kind:child,rect:first,score:0.96),.init(kind:child,rect:second,score:0.92)])
        let paired = boxes.pairedForFraming(rules)
        #expect(paired.boxes(parent,framing:rules) == [a.union(b)])
        #expect(paired.boxes(other,framing:rules) == [c.union(d)])
        var scene = MontageEdit.analyze(boxes:boxes,plans:[],options:.init(),pose:false,framing:rules)
        #expect(scene.inspection == [first,second])
        scene.pixelRoom = 6
        #expect(scene.inspectionShots(ratio:1,minimumWidth:0.10).map { $0.0 } == [first,second])
    }

    @Test func pairedDetailsShareOneCloseUpAcrossLayouts() throws {
        let kind = try #require(SubjectKind(rawValue:"wheel"))
        var rules = DetectorFraming()
        rules.panelDetails = [kind]
        rules.pairedKinds = [kind]
        let a = CGRect(x:0.32,y:0.3,width:0.15,height:0.16)
        let b = CGRect(x:0.49,y:0.32,width:0.16,height:0.17)
        let pair = a.union(b)
        var boxes = SubjectBoxes(faces:[],people:[],objects:[],saliency:[],detections:[
            .init(kind:kind,rect:a,score:0.92),.init(kind:kind,rect:b,score:0.95)])
        let merged = boxes.pairedForFraming(rules)
        #expect(merged.boxes(kind,framing:rules) == [pair])
        #expect(boxes.detections.count == 2)
        var scene = MontageEdit.analyze(boxes:boxes,plans:[a,b],options:.init(),pose:false,framing:rules)
        #expect(scene.panelDetails == [pair])
        #expect(!scene.targets.contains(a) && !scene.targets.contains(b))
        scene.pixelRoom = 6
        scene.body = CGRect(x:0,y:0,width:1,height:1)
        for i in 0..<6 {
            scene.variant = i
            let grid = MontageEdit.grid(scene,aspect:1.5,size:CGSize(width:1200,height:800),
                                        count:3,smart:true,flip:false,feather:0)
            let u = grid[6]
            let crop = CGRect(x:CGFloat(u.x),y:CGFloat(u.y),width:CGFloat(u.z),height:CGFloat(u.w))
            #expect(crop.insetBy(dx:-0.0001,dy:-0.0001).contains(pair))
            #expect(crop.width < 0.55)
        }
        boxes.people = [CGRect(x:0,y:0,width:0.48,height:1),CGRect(x:0.48,y:0,width:0.52,height:1)]
        #expect(boxes.pairedForFraming(rules).detections.count == 2)
    }
}

extension MontageAnalysisTests {
    @Test func wristAndHandAreNotSeparateInsertsOrCameraStops() throws {
        let hand = try #require(SubjectKind(rawValue:"left-hand"))
        let ball = try #require(SubjectKind(rawValue:"ball"))
        let r = CGRect(x:0.48,y:0.32,width:0.08,height:0.08)
        let b = CGRect(x:0.47,y:0.28,width:0.18,height:0.16)
        var rules = DetectorFraming()
        rules.panelDetails = [hand]
        rules.contactKinds = [ball]
        var boxes = SubjectBoxes(faces:[], people:[],objects:[r],saliency:[r],
                                 detections:[.init(kind:hand,rect:r,score:0.95)])
        boxes.poses = [[6:CGPoint(x:r.midX,y:r.midY),4:CGPoint(x:0.26,y:0.62)]]
        func analyze() -> MontageEdit.Scene {
            MontageEdit.analyze(boxes:boxes,plans:[r],options:.init(),pose:true,framing:rules)
        }
        var alone = analyze()
        alone.skeletons = boxes.poses!
        #expect(alone.targets.isEmpty && alone.panelDetails.isEmpty)
        #expect(MontageEdit.interests(alone,aspect:1.5).isEmpty)
        boxes.detections.append(.init(kind:ball,rect:b,score:0.93))
        let together = analyze()
        let frame = try #require(together.contact)
        #expect(frame.contains(b))
        #expect(together.targets.first == frame)
        #expect(!together.targets.contains(r))
        #expect(together.members.isEmpty)
        #expect(!MontageEdit.interests(together,aspect:1.5).contains(r))
    }
}
