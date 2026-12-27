import Foundation
import Testing
import LoupeCore
@testable import Loupe

struct SequenceDirectionTests {
    typealias Plan = SequenceLabPlan
    let options = ContextSettings.Direction(enabled:true,depth:100,creativity:100)
    let box = CGRect(x:0.1,y:0.2,width:0.3,height:0.25)
    func fixture(_ count:Int) -> Plan {
        Plan(shots:(0..<count).map { i in
            var s = Plan.Shot(url:URL(fileURLWithPath:"/fixture/\(i).jpg"),tags:[],focus:nil,pace:1,gridNumber:i+1)
            s.closeSubjects = ["ball":4]
            return s
        },direction:options)
    }
    func pages(_ n:Int) -> [Plan.Beat] {
        (0..<n).map { Plan.Beat(lead:$0,panels:[$0],seconds:1,chapter:"Play",overview:true) }
    }

    @Test func soloLimitsAreLocalToTheSubjectAndInteractionRun() throws {
        var shots = fixture(7).shots
        let group = CGRect(x:0.05,y:0.1,width:0.8,height:0.65)
        for i in shots.indices {
            shots[i].subjects = ["ball":box,"cat":CGRect(x:0.6,y:0.1,width:0.2,height:0.3)]
            if i < 4 {
                shots[i].actionSubject = "cat+ball"
                shots[i].subjects["cat+ball"] = group
            }
        }
        let plan = Plan(shots:shots)
        var rules = options
        let policy = DirectorPolicy(solo:["ball":.never,"cat":.normal])
        rules.editing = policy
        let themes = plan.motifs(1,options:rules)
        #expect(themes == plan.motifs(1,options:options))
        let topics = plan.detailTopics(themes,shot:shots[1],policy:policy)
        #expect(!topics.contains { $0.key == "ball" })
        #expect(topics.contains { $0.key == "cat+ball" })
        #expect(topics.contains { $0.key == "cat" })
        #expect(plan.motifs(6,options:rules).contains { $0.key == "ball" })
        let draft = pages(4).flatMap { page -> [Plan.Beat] in
            var detail = page
            detail.matched[page.lead] = box
            detail.inspection = true
            return [page,detail]
        }
        #expect(plan.spaceSolos(draft,policy:policy).count == 4)
        #expect(plan.spaceSolos(draft,policy:.init()).count == 6)
        #expect(plan.spaceSolos(draft,policy:.init(solo:["ball":.rare])).count == 5)
        #expect(plan.spaceSolos(draft,policy:.init(solo:["ball":.normal])) == draft)
        let legacy = try JSONEncoder().encode(DirectorPolicy())
        #expect(try JSONDecoder().decode(DirectorPolicy.self,from:legacy).soloRate("ball") == .fewer)
        #expect(try JSONDecoder().decode(DirectorPolicy.self,from:JSONEncoder().encode(policy)) == policy)
    }

    @Test func soloRestrictionPreservesTheOtherCellAndInteractionPriority() throws {
        var shots = fixture(3).shots
        let pair = CGRect(x:0.05,y:0.1,width:0.8,height:0.65)
        for i in shots.indices {
            shots[i].actionSubject = "cat+ball"
            shots[i].subjects = ["ball":box,"cat+ball":pair]
            shots[i].attention = ["cat+ball":6]
        }
        let plan = Plan(shots:shots)
        var page = Plan.Beat(lead:1,panels:[1,~1],seconds:3,chapter:"Play")
        page.inspection = true
        page.matched = [1:pair,~1:box]
        page.pageCrops = page.matched
        page.nativeCell = 1
        page.detailCeilings = [1:1.5,~1:2]
        page.cut = .arrival("Play")
        var priorities = options
        priorities.priorities = ["cat+ball":180,"ball":150]
        let baseline = plan.motifs(1,options:priorities).first { $0.interaction }
        #expect(baseline != nil)
        for rate in DirectorPolicy.Solo.allCases {
            let policy = DirectorPolicy(solo:["ball":rate],weights:priorities.priorities)
            priorities.editing = policy
            #expect(plan.motifs(1,options:priorities).first { $0.interaction } == baseline)
            let revised = try #require(plan.spaceSolos([page],policy:policy).first)
            #expect(revised.cut == page.cut)
            #expect(revised.panels == page.panels)
            #expect(revised.matched[1] == pair)
            #expect(revised.pageCrops[1] == pair)
            #expect(revised.detailCeilings[1] == 1.5)
            #expect(revised.originalFrames.contains(~1) == (rate == .never))
            #expect((revised.nativeCell == nil) == (rate == .never))
        }
    }

    @Test func currentPhotoDecidesEvenBetweenTwoOppositeScenes() throws {
        var shots = fixture(5).shots
        let pair = CGRect(x:0.04,y:0.1,width:0.62,height:0.55)
        for i in shots.indices {
            shots[i].subjects = ["ball":box,"cat+ball":pair]
            shots[i].actionSubject = "cat+ball"
            shots[i].actionMembers = 2
        }
        shots[2].actionSubject = "ball"
        shots[2].actionMembers = 1
        shots[2].subjects = ["ball":box]
        var page = pages(5)[2]
        page.inspection = true
        page.matched = [2:box]
        let policy = DirectorPolicy(solo:["ball":.never])
        let plan = Plan(shots:shots)
        #expect(plan.spaceSolos([page],policy:policy) == [page])
        #expect(!plan.motifs(2,options:options).contains { $0.interaction })
        #expect(plan.detailRole(shots[2],key:"ball",target:box) == .subject)
        let onePair = Plan(shots:[shots[2],shots[2],shots[0],shots[2],shots[2]])
        #expect(onePair.spaceSolos([page],policy:policy).first?.originalFrames == [2])
        #expect(onePair.detailRole(shots[0],key:"cat+ball",target:pair) == .joint)
    }

    @Test func detailChoiceKeepsThePairAndAvoidsZoomingIntoAnExistingCloseUp() {
        var shot = fixture(1).shots[0]
        let pair = CGRect(x:0.04,y:0.1,width:0.62,height:0.55)
        let face = CGRect(x:0.45,y:0.12,width:0.12,height:0.13)
        let wide = CGRect(x:0.15,y:0.1,width:0.7,height:0.65)
        shot.faces = [face]
        shot.subjects = ["ball":box,"cat+ball":pair,"face":face,"dog":wide]
        shot.actionSubject = "cat+ball"
        shot.attention = ["ball":10,"cat+ball":3,"face":2,"dog":20]
        let plan = Plan(shots:[shot])
        let themes = plan.motifs(0,options:options)
        let details = plan.detailTopics(themes,shot:shot,policy:.init())
        #expect(details.map(\.key) == ["cat+ball","face","ball"])
        #expect(plan.detailTopics(themes,shot:shot,policy:.init(solo:["face":.never])).map(\.key) == ["cat+ball","ball"])
        shot.standalone = true
        shot.actionSubject = nil
        #expect(plan.detailTopics(themes,shot:shot,policy:.init()).isEmpty)
    }

    @Test func largeDetectionIsEvidenceWithoutBecomingACrop() throws {
        let kind = try #require(SubjectKind(rawValue:"ball"))
        var rules = ZoomRules(config:Config())
        let setup = DetectorSetup.parse("""
        [classes]
        BALL = ball
        [play]
        chain = ball
        size = 65%
        """).0
        rules.detector = try #require(setup.modes.first)
        rules.chain = [kind]
        rules.composition.weights[kind] = 5
        var boxes = SubjectBoxes(faces:[],people:[],objects:[],saliency:[])
        boxes.detections = [.init(kind:kind,rect:CGRect(x:0.1,y:0.1,width:0.8,height:0.8),score:0.93)]
        let s = Plan.plannedShot(url:URL(fileURLWithPath:"/fixture/1.jpg"),gridIndex:0,
            dimensions:CGSize(width:3000,height:2000),boxes:boxes,cues:[],rules:rules,maximum:3,
            intensity:1,viewport:CGSize(width:1400,height:900))
        #expect(s.closeSubjects["ball"] == 5)
        #expect(s.subjects["ball"] == nil)
    }

    @Test func oneStrongSubjectCanBeatManyAndAnInteractionCanWin() {
        var wide = fixture(1).shots[0]
        wide.closeSubjects = [:]
        wide.subjects = ["ball":box,"cat":box,"dog":box]
        wide.attention = ["ball":4,"cat":4,"dog":4]
        let original = fixture(1).motifs(0,options:options)[0]
        let many = Plan(shots:[wide]).motifs(0,options:options)
        #expect(original.score > many[0].score)
        wide.actionSubject = "dog+ball"
        wide.subjects["dog+ball"] = box
        wide.attention["dog+ball"] = 6
        #expect(Plan(shots:[wide]).motifs(0,options:options).first?.key == "dog+ball")
        var custom = options
        custom.priorities = ["dog+ball":0,"cat":180]
        #expect(Plan(shots:[wide]).motifs(0,options:custom).first?.key == "cat")
    }

    @Test func settingsPersistWithoutChangingLegacyPreferences() throws {
        let domain = UUID().uuidString
        let store = try #require(UserDefaults(suiteName:domain))
        defer { store.removePersistentDomain(forName:domain) }
        let legacy = ContextSettings()
        legacy.save(to:store)
        #expect(ContextSettings.load(from:store) == legacy)
        var settings = legacy
        settings.direction = options
        settings.direction?.priorities["ball"] = 170
        settings.save(to:store)
        #expect(ContextSettings.load(from:store) == settings)
        #expect(settings.activeDirection == nil)
        settings.mode = 1
        #expect(settings.planningDetail == .study)
        settings.mode = 2
        settings.direction?.enabled = false
        #expect(settings.planningDetail == legacy.detail)
    }

    @Test func returnsRequireDifferentPartnersAndRespectOrder() {
        var plan = fixture(8)
        let draft = pages(8)
        let a = plan.directed(draft,window:nil)
        #expect(a.count > draft.count)
        #expect(a.filter { $0.panels.count == 1 }.map(\.lead) == draft.map(\.lead))
        #expect(a.allSatisfy { beat in beat.panels.allSatisfy { $0 <= beat.lead } })
        #expect(a.filter { $0.panels.count > 1 }.allSatisfy { $0.originalFrames == $0.sourceSet })
        plan.direction?.creativity = 0
        #expect(plan.directed(draft,window:nil).map(\.panels) == draft.map(\.panels))
        plan.direction = options
        plan.direction?.priorities = ["ball":0]
        #expect(plan.directed(draft,window:5).map(\.panels) == draft.map(\.panels))
        plan.direction = nil
        #expect(plan.directed(draft,window:5) == draft)
    }

    @Test func closePartnerKeepsItsCompositionAndWidePartnerHasAZoomLimit() throws {
        var shots = fixture(4).shots
        shots[0].closeSubjects = [:]
        shots[0].subjects = ["ball":box]
        shots[0].attention = ["ball":5]
        let p = Plan(shots:shots,direction:options)
        let pair = try #require(p.directed(pages(4),window:nil).first { $0.lead == 1 && $0.panels.count == 2 })
        #expect(pair.originalFrames == [1])
        #expect(pair.matched[0] == box)
        #expect(pair.detailCeilings[0] == 1.4)
    }

    @Test func insertingOnePageCannotFlipLaterZoom() {
        let plan = fixture(4)
        let page = plan.directed(pages(4),window:nil)[0]
        #expect(page.directedFraming)
        #expect(page.originalFrames == [0])
        func close(_ beat:Plan.Beat,_ index:Int) -> Bool {
            beat.wantsDetail(0,cell:0,mode:2,position:index,variation:0,ids:[0])
        }
        #expect(close(page,2) == close(page,3))
        let original = pages(1)[0]
        #expect(close(original,2) != close(original,3))
    }

    @Test func compareKeepsTheVisibleEditAndWindowBlocksStayLocal() async throws {
        var plan = fixture(15)
        plan.direction?.compare = true
        let draft = pages(15)
        let comparison = plan.directed(draft,window:nil)
        #expect(comparison.map(\.panels) == draft.map(\.panels))
        #expect(comparison.first?.editorialNote?.contains("Directed") == true)
        plan.direction = options
        let script = try await plan.windowScript(anchors:0..<15,width:5,limit:0,detail:.study)
        #expect(script.count == 15)
        for (id,group) in script {
            #expect(group.allSatisfy { $0.lead == id })
        }
        let fixed = plan.reel(anchors:0..<5,width:5,limit:2,detail:.study)
        plan.direction = nil
        #expect(plan.reel(anchors:0..<5,width:5,limit:2,detail:.study) == fixed)
    }
}

extension SequenceDirectionTests {
    @Test func existingProfilesKeepTheirDetailBandAndCanOptOut() throws {
        for level in ContextSettings.Detail.allCases {
            var settings = ContextSettings(mode:1,detail:level)
            #expect(settings.activeDirection != nil)
            #expect(settings.planningDetail == level)
            settings.mode = 2
            #expect(settings.activeDirection != nil)
            settings.direction = .init(enabled:false)
            let decoded = try JSONDecoder().decode(ContextSettings.self,from:JSONEncoder().encode(settings))
            #expect(decoded.activeDirection == nil)
            settings.direction = nil
            settings.referenceDirector = true
            #expect(settings.activeDirection == nil)
        }
    }

    @Test func depthDoesNotShrinkThePartnerWindow() throws {
        let p = fixture(5)
        var history = Plan.CollectionHistory()
        let draft = pages(5)
        history.record(draft[0..<1],reach:3,plan:p,story:true)
        history.record(Array(repeating:draft[1],count:12)[...],reach:3,plan:p,story:true)
        #expect(history.leads == [0,1])
        #expect(history.pages.count == 3)
        let choice = try #require(p.collectionChoice(draft[2..<3],lower:0,story:true,
            history:history,options:options,evidence:{ p.motifs($0,options:options) }))
        #expect(choice.ids.contains(0))
    }

    @Test func proportionsFollowTheSourcesAndKeepTheLead() throws {
        var subjects = fixture(4).shots
        for i in subjects.indices { subjects[i].aspect = 2.5 }
        let p = Plan(shots:subjects,direction:options,screenPixels:CGSize(width:1200,height:1000))
        let page = try #require(p.directed(pages(4),window:nil).first { $0.lead == 1 && $0.panels.count == 2 })
        let spread = try #require(page.spread)
        #expect(spread.boxes.allSatisfy { $0.width == 1 })
        #expect(page.originalFrames == [0,1])
        #expect(page.panels.first == 1)
    }

    @Test func shiftKeepsAnAdjacentObjectWhenThereIsRoom() {
        var shot = fixture(1).shots[0]
        let target = CGRect(x:0.40,y:0.43,width:0.14,height:0.14)
        let neighbor = CGRect(x:0.65,y:0.42,width:0.14,height:0.15)
        shot.subjects = ["ball":target,"cat":neighbor]
        let cell = CGSize(width:500,height:500)
        let base = shot.detailCrop(target,in:cell,zoom:2)
        #expect(!base.contains(neighbor))
        let chosen = shot.collectionCrop(target,size:cell,ceiling:2)
        #expect(chosen.contains(target))
        #expect(chosen.insetBy(dx:-0.0001,dy:-0.0001).contains(neighbor))
        #expect(chosen.width == base.width)
    }
}

extension SequenceDirectionTests {
    @Test func modesRoundTripAndUndo() throws {
        var settings = ContextSettings()
        settings.mode = 1
        var d = options
        var policy = DirectorPolicy(weights:["ball":140],order:["ball":.later],styles:["Rhyme":0],gap:2,pairs:true,triples:true,wings:true)
        policy.combinations = [["cat","ball"]]
        d.apply(policy,window:false,both:false)
        settings.direction = d
        #expect(settings.activeDirection?.priorities.isEmpty == true)
        settings.mode = 2
        #expect(settings.activeDirection?.policy == policy)
        #expect(d.previousEditing == DirectorPolicy())
        #expect(fixture(6).motifs(0,options:d).isEmpty)
        #expect(!fixture(6).motifs(4,options:d).isEmpty)
        #expect(policy.pairBonus("ball",available:["ball","cat"]) > 1)
        policy.weights["cat"] = 80
        #expect(policy.pairBonus("ball",available:["ball","cat"]) == 1)
        d.apply(policy,window:true,both:true)
        settings.direction = d
        let data = try JSONEncoder().encode(settings)
        var restored = try JSONDecoder().decode(ContextSettings.self,from:data)
        restored.mode = 1
        #expect(restored.activeDirection?.policy == policy)
        #expect(restored.activeDirection?.policy.weight(.rhyme) == 0)
    }
    @Test func editorReviewDoesNotChangeTheBaseline() async throws {
        let plan = fixture(8)
        var s = ContextSettings()
        s.mode = 2
        s.direction = options
        let r = DirectorReview(plan:plan,stages:[],limit:0,replay:nil,anchors:nil,cold:[])
        let old = try await r.render(s)
        s.direction?.priorities["ball"] = 0
        let result = try await r.compare(old,s)
        #expect(!result.photos.isEmpty)
        #expect(r.plan.direction == options)
    }
    @Test func studyShowsEachLeadAndDistinctDetailEvenAfterCollages() {
        var shots = fixture(2).shots
        shots[0].subjects = ["cat":box,"dog":box]
        shots[0].closeSubjects = [:]
        shots[0].attention = ["cat":4,"dog":3]
        var plan = Plan(shots:shots,direction:options)
        plan.screenPixels = CGSize(width:1600,height:900)
        plan.closeRate = .more
        var draft = pages(2)
        draft[0].panels = [0,1]
        draft[1].panels = [1,0]
        for window:Int? in [nil,5] {
            let edit = plan.directed(draft,window:window)
            #expect(edit.contains { $0.originalFrames.contains(0) && $0.panels == [0] })
            #expect(edit.contains { $0.originalFrames.contains(1) && $0.panels == [1] })
            #expect(edit.filter { $0.panels == [0] && $0.inspection }.count == 1)
            #expect(!edit.contains { $0.panels == [1] && $0.inspection })
        }
        plan.direction?.priorities = ["cat":0,"dog":0]
        #expect(!plan.directed(draft,window:nil).contains { $0.inspection })
    }
}

extension SequenceDirectionTests {
    @Test func cinemaFollowsOnlyEligibleSubjects() throws {
        var shot = fixture(1).shots[0]
        shot.subjects = ["ball":box,"cat":CGRect(x:0.55,y:0.2,width:0.18,height:0.22)]
        var plan = Plan(shots:[shot],direction:options)
        var beat = pages(1)[0]
        beat.directedFraming = true
        beat.originalFrames = [0]
        let full = CGRect(x:0,y:0,width:1,height:1)
        func path(_ mode:ContextSettings.CameraMotion = .explore, edge:CGFloat = 4000) -> Plan.CameraRoute? {
            plan.cameraRoute(beat,from:full,pixels:CGSize(width:1024,height:1024),
                             image:CGSize(width:edge,height:edge),motion:mode) { _ in nil }
        }
        let route = try #require(path())
        #expect(route.crop(at:0.08) == full)
        #expect(route.crop(at:0.5).contains(box))
        #expect(route.crop(at:0.5).width < 0.8)
        #expect(route.crop(at:1) == route.finish)
        #expect(route.crop(at:1).midX > route.focus.midX)
        for i in 0...100 {
            let frame = route.crop(at:Double(i)/100)
            #expect(abs(frame.width-frame.height) < 0.0001)
            #expect(full.insetBy(dx:-0.001,dy:-0.001).contains(frame))
        }
        #expect(path(.focus)?.finish == nil)
        #expect(path(.still) == nil)
        #expect(path(.explore,edge:320) == nil)
        beat.panels = [0,-1]
        #expect(path() == nil)
        beat.panels = [0]
        plan.direction?.priorities = ["ball":0,"cat":0]
        #expect(path() == nil)
    }
}
