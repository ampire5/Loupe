import Foundation
import Testing
@testable import LoupeCore
@testable import Loupe

/// Optional local metadata replay. No image decoding, catalog writes or exported coordinates.
@MainActor struct MontageReplayTests {
    @Test func replay() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["LOUPE_REPLAY_CATALOG"], let name = env["LOUPE_REPLAY_PROFILE"] else { return }
        let (setup, warnings) = DetectorSetup.load()
        #expect(warnings.isEmpty)
        let profile = try #require(setup.modes.first { $0.name == name })
        var config = Config()
        for (key,value) in profile.camera { _ = config.set(key,value) }
        let settings = ViewerWindowController.cinematicConfiguration(config)
        let framing = DetectorFraming(setup)
        let rules = await CameraAction.rules.value
        let db = try SQLiteConnection(path:path,pragmas:[],readOnly:true)
        var total = 0
        let size = CGSize(width:1600,height:900)
        var groups = [Int64:[(Int64,CGSize,SubjectBoxes)]]()
        try db.query("""
            SELECT f.folder,f.id,f.width,f.height,s.boxes FROM files f JOIN file_subjects s ON f.id=s.file_id
            WHERE f.width>0 AND f.height>0 AND EXISTS(SELECT 1 FROM library_scores WHERE file_id=f.id)
            ORDER BY f.folder,f.name LIMIT 300
            """,[]) { row in
            if let boxes = try? JSONDecoder().decode(SubjectBoxes.self,from:row.blob(4)) {
                groups[row.int(0),default:[]].append((row.int(1),CGSize(width:row.double(2),height:row.double(3)),boxes))
            }
        }
        var stats = [String:Int]()
        for key in groups.keys.sorted() {
            let rows = groups[key]!
            let set = try await CameraSet.read(path:path,seed:rows[0].0,rules:rules)
            var cues = [[CameraAction]]()
            for row in rows {
                var found = [CameraAction]()
                try db.query("SELECT provider,label,score FROM library_scores WHERE file_id=? AND score>=0.5 ORDER BY score DESC,label", [.int(row.0)]) { score in
                    if let r = rules.first(where:{ $0.provider == score.text(0) && $0.label == score.text(1) }) {
                        found += CameraAction.cues(r,score:score.double(2))
                    }
                }
                cues.append(found)
            }
            let players = (0..<4).map { _ in MontagePlayback() }
            for (i,row) in rows.enumerated() {
                let (id,image,boxes) = row
                let view = ViewTransform(imageSize:image,viewSize:size)
                let url = URL(fileURLWithPath:"/test/\(id).jpg")
                func neighbors(_ step:Int) -> [String?] {
                    (1...2).map { i+step*$0 }.filter { rows.indices.contains($0) }.map { cues[$0].first?.label }
                }
                let hints = cues[i].map { $0.contextualized(before:neighbors(-1),after:neighbors(1),set:set,index:i) }
                    .sorted { $0.preference > $1.preference }
                total += 1
                for enabled in [false,true] {
                    var zoom = ZoomRules(config:Config())
                    zoom.chain = profile.chain
                    zoom.composition = profile.composition
                    zoom.subjectSize = profile.size
                    if enabled { zoom.applyActions(hints,boxes:boxes,framing:framing) }
                    let plan = CinematicPath.plan(from:view,boxes:boxes,chain:zoom.chain,options:zoom.composition.layoutOptions,
                        size:zoom.subjectSize,maximumFitScale:settings.maximumFitScale,intensity:settings.intensity,director:true,framing:framing)
                    let targets = plan.views.map { plan.finalCrop(for:$0)?.subjectBounds ?? $0.visibleRect.applying(
                        CGAffineTransform(scaleX:1/image.width,y:1/image.height)) }
                    let scene = MontageEdit.analyze(boxes:boxes,plans:targets,options:zoom.composition,
                                                    pose:true,aspect:image.width/image.height,framing:framing)
                    if scene.action != nil { stats["action",default:0] += 1 }
                    for flow in [false,true] {
                        let p = players[(enabled ? 2 : 0) + (flow ? 1 : 0)]
                        let tag = (enabled ? "on" : "off") + (flow ? "-flow" : "-smart")
                        func assess(_ frame: MontageFrame) {
                            let tiles = frame.panels.filter { $0.rect.width*$0.rect.height >= size.width*size.height*0.06 }
                            guard !tiles.isEmpty else { return }
                            stats[tag+"-samples",default:0] += 1
                            if tiles.count > 1 { stats[tag+"-split",default:0] += 1 }
                            if tiles.count > 1, let first = frame.panels.first {
                                if case let .subject(vertical,position,_) = frame.fold {
                                    let crop = first.source
                                    let fraction = vertical ? (position-crop.minX)/crop.width : (position-crop.minY)/crop.height
                                    if (0.05...0.95).contains(fraction) { stats[tag+"-fold",default:0] += 1 }
                                }
                            }
                            if frame.repeatsView(in:size,scene:scene) { stats[tag+"-dup",default:0] += 1 }
                            let fit = min(size.width/image.width,size.height/image.height)
                            if let first = tiles.first {
                                let scale = first.rect.width/first.source.width/image.width/fit
                                stats[tag+"-leadPercent",default:0] += Int(scale*100)
                            }
                            if tiles.contains(where: { $0.rect.width/$0.source.width/image.width > fit*1.5 }) {
                                stats[tag+"-close",default:0] += 1
                            }
                            for tile in tiles {
                                let visible = tile.source.intersection(CGRect(x:0,y:0,width:1,height:1))
                                if tiles.count > 1 && (visible.isNull || visible.width*visible.height < tile.source.width*tile.source.height*0.75) {
                                    stats[tag+"-outside",default:0] += 1
                                }
                                #expect(tile.source.width.isFinite && tile.source.width>0 && tile.source.height>0)
                            }
                        }
                        var camera = settings
                        camera.enabled = flow
                        camera.style = .director
                        p.configure(url:url,view:view,smart:true,options:.init(panels:0,flow:flow),
                                    camera:camera,boxes:{boxes},analyze:{_ in scene})
                        if !flow { if let frame = p.frame { assess(frame) }; continue }
                        for _ in 0..<6 {
                            p.start()
                            let leg = try #require(p.flight)
                            stats[tag+"-ms",default:0] += Int(leg.timing.duration * 1000)
                            if let last = leg.edit.beats.last {
                                let scene = leg.edit.scene
                                if last.subject == scene.body { stats[tag+"-body",default:0] += 1 }
                                if scene.panelDetails.contains(last.subject) { stats[tag+"-detail",default:0] += 1 }
                                if scene.role(last.subject) == .link { stats[tag+"-link",default:0] += 1 }
                            }
                            for beat in leg.edit.beats {
                                let time = leg.timing.playbackTime(beat.start+beat.duration*0.5)
                                assess(leg.frame(at:leg.started+time))
                            }
                            p.pause()
                            p.seek(p.duration+0.001)
                        }
                    }
                }
            }
            for p in players { p.reset() }
        }
        print("REPLAY",total,groups.count,stats.sorted { $0.key<$1.key }.map { "\($0.key)=\($0.value)" }.joined(separator:" "))
        #expect(total>0)
    }
}
