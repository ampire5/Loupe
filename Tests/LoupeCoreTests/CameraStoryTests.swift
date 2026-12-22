import Foundation
import Testing
@testable import LoupeCore

struct CameraStoryTests {
    private func cue(_ genre: String = "exchange") -> CameraAction {
        let rule = CameraAction.Rule(provider:"activity",label:"play",subjects:["cat+toy"],
                                     threshold:0.6,scale:1,speed:1,dwell:1,grammar:genre)
        return CameraAction.cues(rule,score:0.95)[0]
    }

    @Test func missingScoresDoNotInventACut() {
        let base = cue()
        let unknown = base.contextualized(before:[nil],after:["play"],set:.init(),index:1)
        #expect(unknown.stage == .single)
        #expect(unknown.opening == .original)
        #expect(unknown.scale == base.scale)
        let first = base.contextualized(before:[],after:["play"],set:.init(),index:0)
        let middle = base.contextualized(before:["play"],after:["play"],set:.init(),index:1)
        let last = base.contextualized(before:["play"],after:["sleep"],set:.init(),index:2)
        #expect(first.stage == .opening && first.scale < middle.scale)
        #expect(middle.stage == .development && middle.speed > first.speed)
        #expect(last.stage == .resolution && last.dwell > middle.dwell)
        #expect(last.opening == .reveal)
        let contrast = base.contextualized(before:["sleep"],after:["sleep"],set:.init(),index:3)
        #expect(contrast.stage == .contrast && contrast.opening == .accent)
    }

    @Test func repeatedStoriesVaryButDoNotOverrideExplicitTake() {
        var set = CameraSet()
        for _ in 0..<8 { set.record("play") }
        let options = (0..<3).map { cue().contextualized(before:[],after:[],set:set,index:$0) }
        #expect(options.map(\.opening) == [.original,.reveal,.cascade])
        #expect(options[0].prevalence == .recurring)
        var other = CameraSet()
        for _ in 0..<8 { other.record("rest") }
        other.record("play")
        let rare = cue().contextualized(before:[],after:[],set:other,index:0)
        #expect(rare.prevalence == .rare && rare.dwell > cue().dwell)
        var scene = MontageEdit.Scene()
        scene.action = options[1]
        let target = CGRect(x:0.2,y:0.3,width:0.25,height:0.24)
        let edit = MontageEdit([target],imageAspect:1,screen:CGSize(width:1000,height:800),
                               limit:1,flip:false,take:.accent,scene:scene)
        #expect(edit.beats.contains { $0.kind == .punch })
    }

    @Test func grammarChoosesFeasibleSequenceAndRespectsHistory() throws {
        let a = CGRect(x:0.2,y:0.35,width:0.24,height:0.22)
        let b = CGRect(x:0.7,y:0.12,width:0.15,height:0.2)
        var scene = MontageEdit.Scene()
        scene.targets = [a,b]
        scene.roles = [.link,.face]
        scene.interactions = [.init(name:"play",frame:a,members:[a,b],rank:1,finish:1,hold:1)]
        func plan(_ name: String, _ limit: Int, history: [MontageEdit.SequenceStyle] = []) throws -> MontageEdit.SequenceStyle? {
            scene.action = cue(name)
            var edit = MontageEdit([a,b],imageAspect:1,screen:CGSize(width:1000,height:800),limit:limit,flip:false,scene:scene)
            edit.sequenceHistory = history
            let previous = try #require(edit.beats.last)
            _ = edit.sequencePlan(previous,index:0,limit:limit,layout:0,clock:1,flip:false)
            return edit.sequence
        }
        #expect(try plan("dialogue",2) == .response)
        #expect(try plan("parallel",2) == .parallel)
        #expect(try plan("parallel",1) != .parallel)
        #expect(try plan("parallel",2,history:[.parallel]) != .parallel)
        #expect(try plan("exchange",2) == .trace)
    }

    @Test func setCountsOnlyStrongestSupportedLabelOncePerFile() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:file) }
        let db = try SQLiteConnection(path:file.path,pragmas:[])
        try db.execute("""
            CREATE TABLE files(id INTEGER PRIMARY KEY,folder INTEGER,name TEXT);
            CREATE TABLE library_scores(file_id INTEGER,provider TEXT,label TEXT,score REAL);
            INSERT INTO files VALUES(1,1,'b'),(2,1,'a'),(3,2,'c'),(4,1,'x');
            INSERT INTO library_scores VALUES(1,'activity','play',0.92),(1,'activity','rest',0.7),
              (2,'activity','rest',0.78),(3,'activity','rest',0.91),(4,'other','rest',0.98),(4,'activity','play',0.5);
            """)
        let rules = ["play","rest"].map { CameraAction.Rule(provider:"activity",label:$0,subjects:["cat"],
                                                          threshold:0.6,scale:1,speed:1,dwell:1) }
        let result = try await CameraSet.read(path:file.path,seed:1,rules:rules)
        #expect(result.total == 2)
        #expect(result.counts == ["play":1,"rest":1])
    }
}
