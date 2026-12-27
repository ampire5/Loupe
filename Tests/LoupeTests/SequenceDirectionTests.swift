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
        s.hold = .long
        let longer = try await r.compare(old,s)
        #expect(longer.photos != result.photos)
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

extension SequenceDirectionTests {
    @Test func sharedActionCanStayCloseBeforeReturningToContext() throws {
        var shots = fixture(5).shots
        for i in shots.indices {
            shots[i].actionSubject = "cat+ball"
            shots[i].subjects = ["cat+ball":box]
        }
        let size = CGSize(width:1000,height:1000)
        let plan = Plan(shots:shots,direction:options,screenPixels:size)
        var draft = pages(5)
        for i in draft.indices { draft[i].directedFraming = true }
        let edit = plan.phrases(draft,story:true)
        #expect(edit.map(\.cameraCue) == [.push,.sustain,.pull,.rest,.rest])
        let full = CGRect(x:0,y:0,width:1,height:1)
        func path(_ i:Int) -> Plan.CameraRoute? {
            plan.cameraRoute(edit[i],from:full,pixels:size,image:CGSize(width:5000,height:5000),motion:.explore) { _ in nil }
        }
        let enter = try #require(path(0)), middle = try #require(path(1)), exit = try #require(path(2))
        #expect(enter.crop(at:0.30) == full)
        #expect(enter.crop(at:0.70) == middle.crop(at:0))
        #expect(middle.crop(at:1) == exit.crop(at:0))
        #expect(exit.crop(at:0.70) == full)
        #expect(path(3) == nil)
        #expect(plan.readingTime(edit[0],story:true) > plan.readingTime(edit[1],story:true))
        draft[1].chapterRole = "Other"
        draft[1].panels = [1,0]
        let interrupted = plan.phrases(draft,story:true)
        #expect(interrupted[0].cameraCue == .establish)
        #expect(interrupted[0].episode?.role == .opening)
        #expect(interrupted[1].panels == [1,0])
    }

    @Test func nestedViewsShareOneCameraAndNeverAddVisits() {
        let size = CGSize(width:1000,height:1000)
        let plan = Plan(shots:fixture(1).shots,direction:options,screenPixels:size)
        var wide = pages(1)[0]
        wide.directedFraming = true
        var detail = wide
        detail.inspection = true
        detail.pageCrops[0] = CGRect(x:0.1,y:0.1,width:0.5,height:0.5)
        for story in [true,false] {
            let edit = plan.phrases([wide,detail,wide],story:story)
            #expect(edit.map(\.cameraCue) == [.establish,.approach,.withdraw])
            #expect(edit.allSatisfy { $0.phrase == nil })
            #expect(plan.attentionLedger(edit,story:story)[0]?.crops.count == 2)
        }
        let route = Plan.CameraRoute(start:detail.pageCrops[0]!,focus:CGRect(x:0,y:0,width:1,height:1),finish:nil,joined:true)
        #expect(route.crop(at:0) == route.start)
        #expect(route.crop(at:0.2).width > route.start.width)
        #expect(route.crop(at:0.45) == route.focus)
        #expect(!Plan.scaleChange(box,box.offsetBy(dx:0.5,dy:0)))
    }
}

extension SequenceDirectionTests {
    @Test func cutOnRelatedDetailKeepsPhotoOrderAndRespectsSceneBoundaries() {
        var shots = fixture(2).shots
        for i in shots.indices { shots[i].subjects["ball"] = box }
        let size = CGSize(width:1000,height:1000)
        var plan = Plan(shots:shots,direction:options,screenPixels:size)
        var draft = [Plan.Beat]()
        for var page in pages(2) {
            page.directedFraming = true
            draft.append(page)
            page.inspection = true
            page.theme = "ball"
            page.pageCrops[page.lead] = CGRect(x:0,y:0,width:0.6,height:0.6)
            draft.append(page)
        }
        let edit = plan.phrases(draft,story:true)
        #expect(edit.map(\.lead) == [0,0,1,1])
        #expect(edit.map(\.inspection) == [false,true,true,false])
        #expect(edit.map(\.cameraCue) == [.establish,.approach,.detail,.withdraw])
        #expect(plan.sequenceScales(edit,story:true,screen:size) == edit)
        plan.events = [1:.init(scene:0,role:"Open",score:1),2:.init(scene:1,role:"Open",score:1)]
        #expect(plan.sequenceScales(draft,story:true,screen:size) == draft)
    }
}

extension SequenceDirectionTests {
    @Test func wowFeaturesOneStrongViewWithoutAddingAVisit() throws {
        var shots = fixture(6).shots
        let large = CGRect(x:0.16,y:0.2,width:0.68,height:0.6)
        for i in shots.indices { shots[i].subjects = ["ball":i == 3 ? large : box] }
        let screen = CGSize(width:1000,height:1000)
        var plan = Plan(shots:shots,direction:options,screenPixels:screen)
        let pages = shots.indices.map { Plan.Beat(lead:$0,panels:[$0],seconds:3,chapter:"Play",directedFraming:true) }
        let original = plan.episodes(pages,story:true,screen:screen)
        #expect(original.allSatisfy { $0.spotlight == nil })
        plan.direction?.profile = .wow
        let wow = plan.episodes(pages,story:true,screen:screen)
        #expect(wow.map(\.panels) == original.map(\.panels))
        #expect(wow.compactMap(\.spotlight).count == 1)
        #expect(wow[3].spotlight != nil && wow[3].episode?.role == .peak)
        #expect(wow[3].editNotes.contains { $0.contains("Wow") })
        let total = wow.reduce(0.0) { $0+plan.readingTime($1,story:true) }
        #expect(abs(total-(wow[3].episode?.seconds ?? 0)) < 0.001)
        #expect((15...30).contains(total))
        let small = Plan.Visit(source:3,slot:CGRect(x:0,y:0,width:200,height:200),
                               crop:CGRect(x:0,y:0,width:1,height:1),topic:"ball")
        #expect(plan.impact(pages[3],lead:small,topics:["ball"],screen:screen) == 0)
        plan.direction?.priorities["ball"] = 0
        #expect(plan.episodes(pages,story:true,screen:screen).allSatisfy { $0.spotlight == nil })
    }

    @Test func wowHoldsTheDetailInsideTheApprovedCameraPath() {
        let full = CGRect(x:0,y:0,width:1,height:1)
        let push = Plan.CameraRoute(start:full,focus:box,finish:nil,spotlight:true)
        let pull = Plan.CameraRoute(start:box,focus:full,finish:nil,spotlight:true)
        #expect(push.crop(at:0) == full && push.crop(at:0.55) == box)
        #expect(pull.crop(at:0.45) == box && pull.crop(at:1) == full)
    }

    @Test func episodesFollowTheActionAndLeaveUnrelatedTailAlone() {
        var shots = fixture(9).shots
        for i in shots.indices {
            shots[i].subjects = [i < 7 ? "ball" : "cat":box]
        }
        let size = CGSize(width:1000,height:1000)
        var plan = Plan(shots:shots,direction:options,screenPixels:size)
        plan.events = Dictionary(uniqueKeysWithValues:shots.map {
            ($0.gridNumber,Plan.Event(scene:0,role:"Development",score:1,climax:$0.gridNumber == 4))
        })
        let draft = shots.indices.map { Plan.Beat(lead:$0,panels:[$0],seconds:3,chapter:"Play",directedFraming:true) }
        let edit = plan.episodes(draft,story:true,screen:size)
        #expect(edit.map(\.lead) == draft.map(\.lead))
        #expect(edit[0].episode?.role == .opening)
        #expect(edit[3].episode?.role == .peak)
        #expect(edit[6].episode?.role == .release)
        #expect(edit[7].episode == nil && edit[8].episode == nil)
        #expect(edit.prefix(7).allSatisfy { $0.episode?.topic == "ball" })
        let seconds = edit.prefix(7).reduce(0.0) { $0+plan.readingTime($1,story:true) }
        #expect((15...30).contains(seconds))
        #expect(abs(seconds-(edit[0].episode?.seconds ?? 0)) < 0.001)
        plan.direction?.compare = true
        #expect(plan.phrases(draft,story:true) == draft)
    }

    @Test func episodeNeverCrossesAChapterOrSplitsAJoinedMove() {
        var shots = fixture(6).shots
        for i in shots.indices { shots[i].subjects = ["ball":box] }
        let plan = Plan(shots:shots,direction:options)
        let draft = shots.indices.map { Plan.Beat(lead:$0,panels:[$0],seconds:5,chapter:$0 < 3 ? "A" : "B",directedFraming:true) }
        #expect(plan.episodes(draft,story:true,screen:plan.viewport).allSatisfy { $0.episode == nil })
    }

    @Test func themeRequiresDevelopmentAndTempoProtectsThePeak() throws {
        var shots = fixture(18).shots
        for i in shots.indices {
            shots[i].subjects = [(6..<12).contains(i) ? "cat" : "ball":i >= 12 ? box.offsetBy(dx:0.25,dy:0) : box]
        }
        let plan = Plan(shots:shots,direction:options)
        let pages = shots.indices.map { Plan.Beat(lead:$0,panels:[$0],seconds:3.5,chapter:"Play",directedFraming:true) }
        let edit = plan.episodes(pages,story:true,screen:plan.viewport)
        let starts = edit.filter { $0.episode?.role == .opening }
        #expect(starts.count == 3)
        #expect(starts.last?.episode?.returnGap == 1)
        #expect(starts.first?.episode?.rhythm != starts.dropFirst().first?.episode?.rhythm)
        let first = try #require(edit.first?.episode)
        #expect(first.horizon(direction:1,minimum:2) == 5)
        #expect(first.horizon(direction:-1,minimum:2) == 2)
        #expect(edit[5].episode?.horizon(direction:-1,minimum:2) == 5)
        for j in stride(from:0,to:18,by:6) {
            let group = edit[j..<(j+6)]
            let time = group.reduce(0.0) { $0+plan.readingTime($1,story:true) }
            #expect(abs(time-(edit[j].episode?.seconds ?? 0)) < 0.001)
            #expect((15...30).contains(time))
        }
        for i in 12..<18 { shots[i].subjects = ["ball":box] }
        let same = Plan(shots:shots,direction:options).episodes(pages,story:true,screen:plan.viewport)
        #expect(same[12].episode?.returnGap == nil)
    }

    @Test func matchUsesVisiblePoseAndActualScreenPosition() throws {
        var shots = fixture(2).shots
        let nose = CGPoint(x:box.midX,y:box.midY)
        let forward = try #require(Plan.Gesture([0:nose,1:CGPoint(x:nose.x,y:0.55),15:CGPoint(x:0.17,y:nose.y)]))
        let reverse = try #require(Plan.Gesture([0:nose,15:CGPoint(x:0.33,y:nose.y)]))
        for i in shots.indices { shots[i].subjects = ["ball":box]; shots[i].gestures = [forward] }
        let size = CGSize(width:1000,height:1000)
        func visit(_ source:Int,_ x:CGFloat) -> Plan.Visit {
            .init(source:source,slot:CGRect(x:x,y:0,width:500,height:1000),crop:CGRect(x:0,y:0,width:1,height:1),topic:"ball")
        }
        let plan = Plan(shots:shots,direction:options)
        #expect((plan.matchCut(visit(0,0),visit(1,0),screen:size)?.score ?? 0) > 121)
        #expect(plan.matchCut(visit(0,0),visit(1,500),screen:size) == nil)
        shots[1].gestures = [reverse]
        #expect(Plan(shots:shots).matchCut(visit(0,0),visit(1,0),screen:size) == nil)
    }

    @Test func deferredStepsKeepNetDisplacementAcrossWindows() {
        let forward = SequenceLab.resolveSteps(3,from:0,count:2)
        #expect(forward.index == 1 && forward.remainder == 2)
        let next = SequenceLab.resolveSteps(forward.remainder-1,from:0,count:3)
        #expect(next.index == 1 && next.remainder == 0)
        let back = SequenceLab.resolveSteps(-3,from:1,count:4)
        #expect(back.index == 0 && back.remainder == -2)
        #expect(SequenceLab.resolveSteps(0,from:1,count:4).index == 1)
    }
}
