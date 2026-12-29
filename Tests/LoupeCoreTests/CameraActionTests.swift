import Foundation
import Testing
@testable import LoupeCore

struct CameraActionTests {
    let rule = CameraAction.Rule(provider:"activity-v1",label:"play",subjects:["cat+toy"],threshold:0.65,
                                 scale:1.12,speed:1.2,dwell:0.85)
    let cat = SubjectKind(rawValue:"cat")!
    let toy = SubjectKind(rawValue:"toy")!
    let ball = SubjectKind(rawValue:"ball")!
    let catBall = SubjectKind(rawValue:"cat+ball")!
    let toyCat = SubjectKind(rawValue:"toy+cat")!
    let left = CGRect(x:0.1,y:0.1,width:0.12,height:0.12)
    let right = CGRect(x:0.65,y:0.6,width:0.14,height:0.13)
    let target = CGRect(x:0.78,y:0.6,width:0.1,height:0.1)

    func subjects(near: Bool) -> SubjectBoxes {
        var boxes = SubjectBoxes(faces:[],people:[],objects:[],saliency:[],detections:[
            .init(kind:cat,rect:left,score:0.97),
            .init(kind:ball,rect:left.offsetBy(dx:0.12,dy:0),score:0.96),
            .init(kind:toy,rect:target,score:0.91)
        ])
        if near { boxes.detections.append(.init(kind:cat,rect:right,score:0.93)) }
        return boxes
    }

    @Test func groundedActionSelectsTheLocalPairForBothCameras() throws {
        var framing = DetectorFraming()
        framing.directorContext = [catBall, toyCat]
        var rules = ZoomRules(config:Config())
        rules.chain = [catBall,toyCat]
        rules.subjectSize = 0.7
        let boxes = subjects(near:true)
        let original = MontageEdit.analyze(boxes:boxes,plans:[],options:rules.composition,pose:false,framing:framing)
        #expect(original.interactions.first?.name == catBall.title)
        rules.applyActions(CameraAction.cues(rule,score:0.95),boxes:boxes,framing:framing)
        #expect(rules.chain == [toyCat,catBall])
        #expect(rules.subjectSize > 0.7)
        let size = CGSize(width:6000,height:4000)
        let shot = try #require(SubjectFraming.composition(boxes,kind:toyCat,options:rules.composition,imageSize:size,framing:framing))
        #expect(shot.objects.count == 2)
        #expect(!shot.objects.contains(left))
        #expect(shot.desiredCenter.x > 0.65)
        let scene = MontageEdit.analyze(boxes:boxes,plans:[],options:rules.composition.layoutOptions,pose:false,framing:framing)
        #expect(scene.action?.label == "play")
        #expect(scene.interactions.first?.members == [right,target])
        #expect(scene.interactions.count == 2)
        let view = ViewTransform(imageSize:size,viewSize:CGSize(width:1600,height:900))
        let plan = CinematicPath.plan(from:view,boxes:boxes,chain:rules.chain,options:rules.composition,
                                      size:rules.subjectSize,maximumFitScale:5,intensity:1,director:true,framing:framing)
        #expect(plan.action == scene.action)
        #expect(!plan.views.isEmpty)
        #expect((plan.views.first?.center.x ?? 0) > 0.55)
    }

    @Test func missingGeometryAndWeakEvidenceKeepProfile() {
        var rules = ZoomRules(config:Config())
        rules.chain = [catBall,toyCat]
        let original = rules
        let framing = DetectorFraming()
        #expect(CameraAction.cues(rule,score:0.64).isEmpty)
        rules.applyActions(CameraAction.cues(rule,score:1),boxes:subjects(near:false),framing:framing)
        #expect(rules == original)
        rules.composition.sceneContext = false
        rules.applyActions(CameraAction.cues(rule,score:1),boxes:subjects(near:true),framing:framing)
        #expect(rules.composition.actions.isEmpty)
        #expect(rules.chain == original.chain)
    }

    @Test func broadActionRequiresOneDistinctSubject() {
        let wide = CameraAction.Rule(provider:"activity-v1",label:"rest",subjects:["cat"],threshold:0.8,
                                     scale:0.85,speed:0.9,dwell:1.1)
        let hints = CameraAction.cues(wide,score:0.9)
        var rules = ZoomRules(config:Config())
        rules.chain = [catBall,cat]
        rules.subjectSize = 0.9
        let framing = DetectorFraming()
        rules.applyActions(hints,boxes:subjects(near:true),framing:framing)
        #expect(rules.composition.actions.isEmpty)
        rules.applyActions(hints,boxes:subjects(near:false),framing:framing)
        #expect(rules.chain.first == cat)
        #expect(rules.subjectSize < 0.9)
        #expect(rules.composition.margin >= 0.22)
    }

    @Test func lookupChecksProviderAndFileStamp() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let url = dir.appendingPathComponent("Set/photo.jpg")
        let store = ThumbnailStore(directory:dir,reader:FileReader(threads:1),thumbSize:320,
                                   limitBytes:8_000_000,locate:{ ThumbnailLocation(volume:"test",folder:"/Set",name:$0.lastPathComponent) })
        let stamp = FileStamp(modified:Date(timeIntervalSinceReferenceDate:100),size:100)
        await store.setViewerActivity(.current)
        let request = ThumbnailRequest(files:[url],current:0,visible:[],isKey:true,isHome:true,visibleOnly:true)
        await store.setRequest(window:1,request,stamps:[url:stamp])
        let data = try #require(try await store.classifierInput(url))
        let row = try #require(try JSONSerialization.jsonObject(with:data) as? [String:Any])
        let id = try #require(row["file"] as? Int64)
        let catalog = try #require(row["catalog"] as? String)
        let scores = ["other","activity-v1"].map { provider in
            LibraryScores(catalog:catalog,file:id,size:100,modified:100,provider:provider,scores:["play":0.91])
        }
        _ = try await store.libraryScores(scores)
        let result = await store.cameraActions([url:stamp],rules:[rule])
        #expect(result[url]?.count == 1)
        let stale = FileStamp(modified:stamp.modified,size:101)
        let miss = await store.cameraActions([url:stale],rules:[rule])
        #expect(miss.isEmpty)
    }
}

extension CameraActionTests {
    @Test func pairSurvivesThreeHigherScoringSingleCandidates() {
        var boxes = subjects(near:false)
        boxes.detections.append(.init(kind:cat,rect:right,score:0.96))
        boxes.detections.removeFirst()
        let singles = [cat,ball,toy].flatMap { kind in
            CameraAction.cues(.init(provider:"activity-v1",label:"solo",subjects:[kind.rawValue],
                                    threshold:0.6,scale:1,speed:1,dwell:1),score:0.99)
        }
        var zoom = ZoomRules(config:Config())
        zoom.chain = [cat,ball,toy,toyCat]
        zoom.applyActions(singles + CameraAction.cues(rule,score:0.9),boxes:boxes,framing:.init())
        #expect(zoom.chain.first == toyCat)
        #expect(zoom.composition.actions.count == 3)
        var limited = ZoomRules(config:Config())
        limited.chain = [toyCat]
        limited.applyActions(singles,boxes:boxes,framing:.init())
        #expect(limited.composition.actions.isEmpty)
    }
}
