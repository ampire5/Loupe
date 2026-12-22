import AppKit
@testable import LoupeCore
import Testing
@testable import Loupe

@MainActor struct MontagePlaybackTests {
    let view = ViewTransform(imageSize: CGSize(width: 6000, height: 4000), viewSize: CGSize(width: 1200, height: 800))
    let url = URL(fileURLWithPath: "/example.jpg")

    @Test func nestedInsertNeedsVisibleMagnificationAfterNativeLimit() {
        var raw = Array(repeating: SIMD4<Float>.zero, count:11)
        raw[0] = SIMD4(1200,800,0,2)
        raw[1] = SIMD4(0,0,800,800)
        raw[2] = SIMD4(800,0,400,800)
        raw[6] = SIMD4(0,0,0.6,0.9)
        raw[7] = SIMD4(0.1,0,0.25,0.75)
        #expect(MontageFrame(raw,transform:view).repeatsView(in:view.viewSize))
        raw[7] = SIMD4(0.1,0,0.2,0.6)
        #expect(!MontageFrame(raw,transform:view).repeatsView(in:view.viewSize))
        let small = ViewTransform(imageSize:CGSize(width:1350,height:900),viewSize:view.viewSize)
        #expect(MontageFrame(raw,transform:small).repeatsView(in:view.viewSize))
    }

    @Test func smallerDuplicateBecomesOverviewButDistinctInsertStays() {
        var scene = MontageEdit.Scene()
        scene.body = CGRect(x:0.05,y:0.05,width:0.9,height:0.9)
        var raw = Array(repeating: SIMD4<Float>.zero, count:11)
        raw[0] = SIMD4(1200,800,0,2)
        raw[1] = SIMD4(0,0,800,800)
        raw[2] = SIMD4(800,0,400,800)
        raw[6] = SIMD4(0,0,0.4,0.6)
        raw[7] = SIMD4(0.1,0,0.2,0.6)
        let wide = MontageFrame(raw,transform:view,scene:scene)
        #expect(wide.panels[1].source.height > 0.9)
        raw[7].x = 0.7
        let other = MontageFrame(raw,transform:view,scene:scene)
        #expect(abs(other.panels[1].source.height - 0.6) < 0.001)
    }

    func make(flow: Bool) -> MontagePlayback {
        let player = MontagePlayback()
        player.configure(url: url, view: view, smart: true, options: .init(panels: 3, flow: flow),
                         camera: .init(), boxes: { nil }, analyze: { _ in .init() })
        return player
    }

    @Test func configuredZoomLimitAppliesToStaticAndMovingCollagePanels() throws {
        var camera = CinematicController.Configuration()
        camera.enabled = true
        camera.maximumFitScale = 1.25
        let face = CGRect(x:0.22,y:0.14,width:0.06,height:0.07)
        let detail = CGRect(x:0.68,y:0.50,width:0.06,height:0.08)
        var scene = MontageEdit.Scene()
        scene.targets = [face,detail]
        scene.roles = [.face,.detail]
        scene.panelDetails = [detail]
        scene.anchor = face
        let player = MontagePlayback()
        var options = MontageOptions(panels:3,flow:false)
        options.tuning.zoom = 2
        func configure() {
            player.configure(url:url,view:view,smart:true,options:options,camera:camera,
                             boxes:{.init(faces:[],people:[],objects:[],saliency:[])},analyze:{_ in scene})
        }
        func check(_ frame: MontageFrame) {
            #expect(!frame.panels.isEmpty)
            for tile in frame.panels {
                let scale = max(tile.rect.width / view.imageSize.width / tile.source.width,
                                tile.rect.height / view.imageSize.height / tile.source.height)
                #expect(scale <= view.fitScale * camera.maximumFitScale + 0.000001)
            }
        }
        configure()
        check(try #require(player.frame))
        options.flow = true
        configure()
        player.start()
        let flight = try #require(player.flight)
        for step in 0...32 {
            check(flight.frame(at: flight.started + player.duration * Double(step) / 32))
        }
        player.pause()
        player.seek(player.duration + 0.01)
        check(try #require(player.frame))
        player.reset()
    }

    @Test func switchingFromCinemaToStillKeepsTheGridAndStopsTheClock() {
        for smart in [false, true] {
            let player = MontagePlayback()
            var camera = CinematicController.Configuration()
            camera.enabled = true
            player.configure(url: url, view: view, smart: true, options: .init(panels: 3, flow: true),
                             camera: camera, boxes: { nil }, analyze: { _ in .init() })
            player.start()
            #expect(player.playing)
            camera.enabled = !smart
            player.configure(url: url, view: view, smart: smart, options: .init(panels: 3, flow: false),
                             camera: camera, boxes: { nil }, analyze: { _ in .init() })
            #expect(!player.playing && !player.pending && !player.timeline)
            #expect(player.frame?.panels.count == 3)
        }
    }

    @Test func pauseUsesPresentationAndReleaseDoesNotRetainFlight() throws {
        let player = make(flow: true)
        player.start()
        weak var old: MontageFlight?
        do {
            let leg = try #require(player.flight)
            old = leg
            let time = leg.started + 0.6
            leg.presentation.record(leg.sample(at: time), at: time)
            player.pause()
            #expect(player.frame == leg.frame(at: time))
            #expect(!player.playing)
            player.seek(-0.2)
            #expect(player.frame != leg.frame(at: time))
        }
        #expect(old == nil)
        player.resume(velocity: -2)
        let reverse = try #require(player.flight)
        #expect(reverse.position(at: reverse.started + 0.04) < reverse.offset)
        #expect(reverse.position(at: reverse.started + 2) > reverse.offset)
        player.reset()
        #expect(player.frame == nil && !player.playing)
    }

    @Test func lateActionWaitsForNextPhraseAndPreservesHistory() throws {
        let player = make(flow: true)
        let rule = CameraAction.Rule(provider:"activity",label:"play",subjects:["cat+toy"],
                                     threshold:0.6,scale:1.1,speed:1.2,dwell:0.9)
        let cue = try #require(CameraAction.cues(rule,score:1).first)
        var scene = MontageEdit.Scene()
        scene.action = cue
        player.seek(player.duration - 0.1)
        let before = try #require(player.frame)
        player.stageScene(scene)
        #expect(player.frame == before)
        player.seek(0.2)
        player.seek(-0.2)
        #expect(player.frame == before)
        player.seek(0.2)
        player.start()
        let next = try #require(player.flight)
        #expect(next.edit.scene.action == cue)
        var original = next.edit
        original.scene.action = nil
        #expect(next.timing.duration < MontageTiming(original,tuning:.init()).duration)
        player.reset()
    }

    @Test func reenterPreviousPhraseWithoutReplanning() throws {
        let player = make(flow: true)
        let duration = player.duration
        player.seek(duration - 0.1)
        let before = try #require(player.frame)
        player.seek(0.2)
        let after = try #require(player.frame)
        player.seek(-0.2)
        #expect(player.frame == before)
        player.seek(0.2)
        #expect(player.frame == after)
    }

    @Test func stillAdjustmentIsLocalAndLayoutChanges() throws {
        let player = make(flow: false)
        let original = try #require(player.frame)
        #expect(original.panels.count == 3)
        let first = original.panels[0].rect
        player.adjust(at: CGPoint(x: first.midX, y: first.midY), factor: 0.8)
        #expect(player.frame?.panels[0] != original.panels[0])
        #expect(player.frame?.panels[1] == original.panels[1])
        player.rebuild(play: false, advance: true)
        #expect(player.frame?.panels[0].rect != first)
    }
}

extension MontagePlaybackTests {
    @Test func reflectionControlsFitAndChangeIndependentSettings() throws {
        let popover = MontageCollagePopover()
        popover.update(.init(panels:3,flipped:true),available:true)
        popover.view.layoutSubtreeIfNeeded()
        let controls = try #require(popover.view.subviews.compactMap { $0 as? MontageCollageControls }.first)
        #expect(controls.frame.height + 12 <= popover.view.bounds.height)
        let menu = try #require(controls.arrangedSubviews.first { $0.identifier?.rawValue == "montage.reflection" } as? NSPopUpButton)
        let sharp = try #require(controls.arrangedSubviews.first { $0.identifier?.rawValue == "montage.sharpReflections" } as? NSButton)
        #expect(menu.indexOfSelectedItem == MontageOptions.Reflection.allCases.count && sharp.state == .off)
        var saved: MontageOptions?
        popover.onChange = { saved = $0 }
        menu.selectItem(at: 1)
        _ = menu.sendAction(menu.action, to:menu.target)
        sharp.state = .on
        _ = sharp.sendAction(sharp.action, to:sharp.target)
        #expect(saved?.reflection == .automatic && saved?.sharpReflections == true)
        #expect(saved?.panels == 3 && saved?.flipped == true)
    }

    @Test func revisionInvalidatesSmartRequestsWithoutMovingPanels() {
        let player = make(flow: false)
        func visit(_ revision: UInt64, navigation: UInt64 = 1) -> CinematicController.Visit {
            .init(navigation: navigation, url: url, source: nil, image: ObjectIdentifier(player),
                  revision: revision, appliesOrientation: true)
        }
        #expect(visit(1).sameMontagePhoto(as: visit(2)))
        #expect(!visit(1).sameMontagePhoto(as: visit(2, navigation: 2)))
        let before = player.frame
        player.holdComposition()
        let boxes = SubjectBoxes(faces: [], people: [], objects: [], saliency: [])
        player.receive(boxes) { _ in
            var scene = MontageEdit.Scene()
            scene.body = CGRect(x:0.7,y:0.02,width:0.2,height:0.96)
            return scene
        }
        #expect(player.frame == before)
        player.rebuild(play: false, layoutDelta: 1)
        #expect(player.frame != before)
    }

    @Test func mirrorAxisProtectsSubjectsAndFollowsTheVisibleCrop() {
        var scene = MontageEdit.Scene()
        let options = MontageOptions(reflection:.automatic)
        #expect(options.fold(for:scene) == .none)
        scene.anchor = CGRect(x:0.2,y:0,width:0.12,height:1)
        #expect(options.fold(for:scene) == .subject(vertical:true,position:0.5,keepLow:true))
        scene.members = [CGRect(x:0.46,y:0,width:0.06,height:1)]
        guard case .subject(true, let axis, true) = options.fold(for:scene) else {
            Issue.record("Expected a clear vertical axis to the right of both subjects")
            return
        }
        #expect(abs(axis - 0.58) < 0.00001)
        scene.members = []
        let crop = CGRect(x:0.2,y:0,width:0.4,height:1)
        #expect(options.fold(for:scene,crop:crop) == .subject(vertical:true,position:0.4,keepLow:true))
        scene.anchor = CGRect(x:0.1,y:0.1,width:0.8,height:0.8)
        #expect(options.fold(for:scene) == .none)
    }

    @Test func reflectionChangesKeepManualCropsAndMirrorPointerMotion() throws {
        let player = make(flow:false)
        let first = try #require(player.frame?.panels.first?.rect)
        player.adjust(at:CGPoint(x:first.midX,y:first.midY),factor:0.8)
        let before = try #require(player.frame)
        player.configure(url:url,view:view,smart:true,options:.init(panels:3,sharpReflections:true,reflection:.quad),
                         camera:.init(),boxes:{nil},analyze:{_ in .init()})
        var left = try #require(player.frame)
        #expect(left.fold == .quad && left.sharpReflections)
        #expect(left.panels == before.panels)
        var right = left
        left.adjust(at:CGPoint(x:first.midX-20,y:first.midY),delta:CGPoint(x:5,y:0),factor:0.9,image:view.imageSize)
        right.adjust(at:CGPoint(x:first.midX+20,y:first.midY),delta:CGPoint(x:-5,y:0),factor:0.9,image:view.imageSize)
        #expect(left.panels == right.panels)
    }

    @Test func settingsSurviveANewPreferencesInstance() throws {
        let suite = "LoupeTests.montage." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let options = MontageOptions(tuning:.init(speed:1.8,dwell:2.2,zoom:1.4),panels:5,softness:110,
                                     curved:false,flipped:true,pose:false,context:false,flow:true,keepLayout:true,sharpReflections:true,reflection:.automatic)
        options.save(to:defaults)
        let next = try #require(UserDefaults(suiteName:suite))
        #expect(MontageOptions.load(from:next) == options)
    }

    @Test func tuningPreservesSourcePosition() {
        let a = CGRect(x:0.12,y:0.4,width:0.16,height:0.2)
        let b = CGRect(x:0.65,y:0.1,width:0.16,height:0.2)
        let edit = MontageEdit([a,b],imageAspect:1.5,screen:view.viewSize,limit:3,flip:false)
        let regular = MontageTiming(edit,tuning:.init())
        let fast = MontageTiming(edit,tuning:.init(speed:2))
        #expect(fast.duration < regular.duration)
        for i in 0...50 {
            let source = regular.duration * Double(i)/50
            #expect(abs(fast.sourceTime(fast.playbackTime(source))-source) < 0.00001)
        }
    }
}

extension MontagePlaybackTests {
    @Test func fiveCopiesResolveToDifferentViewsWithOneOverview() {
        var scene = MontageEdit.Scene()
        scene.body = CGRect(x:0.05,y:0.07,width:0.90,height:0.86)
        scene.panelDetails = [(0.12,0.16),(0.71,0.15),(0.12,0.72),(0.70,0.76)].map {
            CGRect(x:$0.0,y:$0.1,width:0.08,height:0.09)
        }
        var raw = Array(repeating: SIMD4<Float>.zero, count:11)
        raw[0] = SIMD4(1200,800,0,5)
        raw[1] = SIMD4(0,0,800,800)
        for i in 0..<4 { raw[i+2] = SIMD4(Float(800+i%2*200),Float(i/2*400),200,400) }
        for i in 6...10 { raw[i] = SIMD4(0.35,0.3,0.28,0.42) }
        var frame = MontageFrame(raw,transform:view)
        let complete = frame.distribute(scene, view:view,zoom:1)
        #expect(complete)
        for (index,tile) in frame.panels.enumerated() {
            for other in frame.panels.prefix(index) { #expect(tile.source != other.source) }
            #expect(tile.rect.width/tile.source.width <= view.imageSize.width+0.01)
        }
    }

    @Test func lockedGridSurvivesPhotoReplacementAndRefreshesSubjects() throws {
        let player = MontagePlayback()
        let boxes = SubjectBoxes(faces:[],people:[],objects:[],saliency:[])
        for n in 2...5 {
            func load(_ right: Bool) throws -> MontageFrame {
                player.reset()
                var scene = MontageEdit.Scene()
                scene.body = CGRect(x:0,y:0,width:1,height:1)
                scene.semantic = right ? CGRect(x:0.65,y:0.2,width:0.12,height:0.6)
                                       : CGRect(x:0.06,y:0.2,width:0.55,height:0.14)
                scene.targets = [scene.semantic!]
                player.configure(url:URL(fileURLWithPath:right ? "/b.jpg" : "/a.jpg"),view:view,
                                 smart:true,options:.init(panels:n,keepLayout:true),
                                 camera:.init(),boxes:{ boxes },analyze:{ _ in scene })
                return try #require(player.frame)
            }
            let a = try load(false), b = try load(true)
            #expect(a.panels.count == n)
            #expect(a.panels.map(\.rect) == b.panels.map(\.rect))
            #expect(a.panels.first?.source != b.panels.first?.source)
            player.rebuild(play:false,layoutDelta:1)
            #expect(player.frame?.panels.map(\.rect) != b.panels.map(\.rect))
        }
    }
}

extension MontagePlaybackTests {
    @Test func automaticGridKeepsOnlyUsefulInsertsOnSmallPhotos() throws {
        var scene = MontageEdit.Scene()
        scene.body = CGRect(x:0,y:0,width:1,height:1)
        scene.panelDetails = [CGRect(x:0.1,y:0.2,width:0.12,height:0.15),
                              CGRect(x:0.7,y:0.2,width:0.12,height:0.15)]
        let boxes = SubjectBoxes(faces:[],people:[],objects:[],saliency:[])
        for size in [CGSize(width:600,height:400),CGSize(width:400,height:600)] {
            let player = MontagePlayback()
            let small = ViewTransform(imageSize:size,viewSize:view.viewSize)
            player.configure(url:url,view:small,smart:true,options:.init(panels:0),
                             camera:.init(),boxes:{ boxes },analyze:{ _ in scene })
            let frame = try #require(player.frame)
            #expect(!frame.panels.isEmpty && !frame.repeatsView(in:view.viewSize))
            if size.width > size.height {
                #expect(frame.panels.count == 3)
                let scales = frame.panels.map { $0.rect.width / $0.source.width / size.width }
                #expect(scales.filter { $0 >= 1.4 * small.fitScale }.count == 2)
            } else {
                #expect(frame.panels.count < 3)
            }
        }
    }
}

extension MontagePlaybackTests {
    @Test func insetRequiresRealPixelGainOverParentAndCanOnlyAppearOnce() throws {
        let parent = try #require(SubjectKind(rawValue:"wheel"))
        let child = try #require(SubjectKind(rawValue:"hub"))
        let a = CGRect(x:0.28,y:0.32,width:0.20,height:0.20)
        let b = CGRect(x:0.50,y:0.32,width:0.20,height:0.20)
        let first = CGRect(x:0.35,y:0.39,width:0.06,height:0.06)
        let second = CGRect(x:0.57,y:0.39,width:0.06,height:0.06)
        let boxes = SubjectBoxes(faces:[],people:[],objects:[],saliency:[],detections:[
            .init(kind:parent,rect:a,score:0.96),.init(kind:parent,rect:b,score:0.97),
            .init(kind:child,rect:first,score:0.92),.init(kind:child,rect:second,score:0.85)])
        var rules = DetectorFraming()
        rules.pairedKinds = [parent]
        rules.panelDetails = [parent]
        rules.insetKinds = [child]
        let scene = MontageEdit.analyze(boxes:boxes,plans:[a,b],options:.init(),pose:false,framing:rules)
        #expect(scene.insets == [first])
        #expect(scene.inspection == [first,second])
        var rich = scene
        rich.pixelRoom = 10
        let intro = MontageEdit([a.union(b)],imageAspect:1.5,screen:view.viewSize,limit:3,
                                flip:false,take:.accent,scene:rich)
        let visits = intro.beats.filter { $0.kind == .pan && rich.inspection.contains($0.subject) }
        #expect(visits.map(\.subject) == [first,second])
        #expect(visits.first?.to.width == visits.last?.to.width)
        var flow = MontageEdit([a.union(b)],imageAspect:1.5,screen:view.viewSize,limit:3,flip:false,scene:rich)
        flow.continueFrom(try #require(flow.beats.last),index:3,regions:rich.targets,limit:3,layout:0,flip:false,profile:1)
        #expect(flow.beats.filter { $0.kind == .pan }.map(\.subject) == [first,second])
        rich.pixelRoom = 1.4
        let small = MontageEdit([a.union(b)],imageAspect:1.5,screen:view.viewSize,limit:3,
                                flip:false,take:.accent,scene:rich)
        #expect(!small.beats.contains { rich.inspection.contains($0.subject) })
        var raw = Array(repeating:SIMD4<Float>.zero,count:11)
        raw[0] = SIMD4(1200,800,0,3)
        raw[1] = SIMD4(0,0,800,800)
        raw[2] = SIMD4(800,0,400,400)
        raw[3] = SIMD4(800,400,400,400)
        raw[6] = SIMD4(0.25,0.1,0.5,0.75)
        raw[7] = SIMD4(0,0,0.5,0.75)
        raw[8] = SIMD4(0.5,0.25,0.5,0.75)
        for large in [true,false] {
            let transform = large ? view : ViewTransform(imageSize:CGSize(width:1800,height:1200),viewSize:view.viewSize)
            var frame = MontageFrame(raw,transform:transform)
            _ = frame.distribute(scene,view:transform,zoom:1,allowPatches:false)
            let inserts = frame.panels.dropFirst().filter { $0.source.contains(first) && $0.source.width < 0.16 }
            #expect(inserts.count == (large ? 1 : 0))
            #expect(frame.panels.dropFirst().allSatisfy { !$0.source.contains(second) || $0.source.width > 0.16 })
        }
    }
}

extension MontagePlaybackTests {
    @Test func lateBoxesPreservePauseAndRunningTimeline() throws {
        let player = make(flow:true)
        player.seek(player.duration/2)
        player.pause()
        let frame = try #require(player.frame)
        let duration = player.duration
        var boxes = SubjectBoxes(faces:[],people:[],objects:[],saliency:[])
        player.receive(boxes) { _ in .init() }
        #expect(player.timeline && player.duration == duration)
        #expect(player.frame == frame && !player.playing)
        player.resume()
        let flight = try #require(player.flight)
        boxes.faces = [CGRect(x:0.1,y:0.2,width:0.1,height:0.2)]
        player.receive(boxes) { _ in .init() }
        #expect(player.flight === flight)
        player.reset()
    }

    @Test func timingChangesLeaveManualFramingIntact() throws {
        for flow in [false,true] {
            let player = make(flow:flow)
            player.pause()
            let panel = try #require(player.frame?.panels.first)
            let point = CGPoint(x:panel.rect.midX,y:panel.rect.midY)
            player.adjust(at:point,factor:0.85)
            let held = try #require(player.frame)
            var options = MontageOptions(panels:3,flow:flow)
            options.tuning.speed = 1.5
            options.tuning.dwell = 1.2
            player.configure(url:url,view:view,smart:true,options:options,camera:.init(),
                             boxes:{nil},analyze:{_ in .init()})
            #expect(player.frame == held)
            #expect(!player.playing && !player.pending)
        }
    }

    @Test func automaticLayoutDoesNotChangeOpeningOnNextPhoto() throws {
        let player = MontagePlayback()
        var scene = MontageEdit.Scene()
        scene.targets = [CGRect(x:0.1,y:0.1,width:0.2,height:0.25)]
        let rule = CameraAction.Rule(provider:"activity",label:"play",subjects:["cat"],
                                     threshold:0.6,scale:1,speed:1,dwell:1,grammar:"observation")
        scene.action = CameraAction.cues(rule,score:1).first
        for i in 1...2 {
            player.configure(url:url.appendingPathExtension(String(i)),view:view,smart:true,
                             options:.init(panels:1,flow:true),camera:.init(),
                             boxes:{.init(faces:[],people:[],objects:[],saliency:[])},analyze:{_ in scene})
            player.start()
            let opening = try #require(player.flight?.edit.beats.first)
            #expect(opening.kind == .establish && opening.from.width < opening.to.width)
        }
        player.rebuild(play:true,advance:true)
        player.start()
        #expect(player.flight?.edit.beats.first?.kind == .pan)
        player.reset()
    }
}

extension MontagePlaybackTests {
    @Test func folderRegistrationKeepsOnlyLatestIncludingClose() async {
        let queue = ViewerThumbnailQueue(ready:nil)
        var registrations = [Int]()
        await withCheckedContinuation { (done:CheckedContinuation<Void,Never>) in
            queue.onDrain = { done.resume() }
            queue.submit {
                registrations.append(0)
                for index in 1...500 { queue.submit { registrations.append(index) } }
                await Task.yield()
            }
        }
        #expect(registrations == [0,500])
        #expect(!queue.busy)
        await withCheckedContinuation { (done:CheckedContinuation<Void,Never>) in
            queue.onDrain = { done.resume() }
            queue.submit { registrations.append(501) }
            queue.submit { registrations.append(-1) }
        }
        #expect(registrations == [0,500,-1])
    }

    @Test func guideDiscardsSplitAssignments() {
        let area = CGRect(x:0.2,y:0.2,width:0.35,height:0.4)
        var edit = MontageEdit([area],imageAspect:1.5,screen:view.viewSize,limit:3,flip:false)
        edit.assignments[0] = [.init(box:area,crop:area),.init(box:area,crop:area)]
        edit.guide(area,subject:area)
        #expect(edit.assignments.isEmpty)
        #expect(MontageFrame(edit:edit,time:1,view:view,options:.init(panels:0)).panels.count == 1)
    }
}

extension MontagePlaybackTests {
    @Test func enlargedLandscapeCanInspectAndKeepTwoDistinctSubjects() throws {
        let photo = CGSize(width:800,height:600)
        let screen = CGSize(width:1600,height:900)
        let transform = ViewTransform(imageSize:photo,viewSize:screen)
        #expect(transform.fitScale == 1.5)
        #expect(MontageEdit.pixelAllowance(photo,screen) >= screen.width/photo.width)
        #expect(MontageEdit.pixelAllowance(CGSize(width:3200,height:2400),screen) == 1)
        let player = MontagePlayback()
        var scene = MontageEdit.Scene()
        scene.body = CGRect(x:0,y:0,width:1,height:1)
        scene.targets = [CGRect(x:0.12,y:0.21,width:0.13,height:0.2),CGRect(x:0.74,y:0.55,width:0.15,height:0.18)]
        scene.panelDetails = scene.targets
        let boxes = SubjectBoxes(faces:[],people:[],objects:scene.targets,saliency:[])
        player.configure(url:url,view:transform,smart:true,options:.init(panels:0),camera:.init(),
                         boxes:{boxes},analyze:{_ in scene})
        let frame = try #require(player.frame)
        #expect(frame.panels.count > 1)
        #expect(!frame.repeatsView(in:screen))
        var raw = Array(repeating:SIMD4<Float>.zero,count:11)
        raw[0] = SIMD4(1600,900,0,1)
        raw[1] = SIMD4(0,0,1600,900)
        raw[6] = SIMD4(0,0,1.333333,1)
        var manual = MontageFrame(raw,transform:transform)
        manual.adjust(at:CGPoint(x:800,y:450),delta:.zero,factor:0.75,image:photo)
        #expect(abs(manual.panels[0].source.width - 1) < 0.001)
    }

    @Test func automaticExperimentalReflectionRequiresSymmetryAndNeverLands() throws {
        var scene = MontageEdit.Scene()
        scene.emphasis = .contrast
        scene.semantic = CGRect(x:0.1,y:0.1,width:0.25,height:0.6)
        let options = MontageOptions(panels:2)
        #expect(options.movingFold(for:scene) == .none)
        let left: [Int:CGPoint] = [0:.init(x:0.25,y:0.1),1:.init(x:0.25,y:0.2),
            2:.init(x:0.18,y:0.25),3:.init(x:0.32,y:0.25),8:.init(x:0.25,y:0.6)]
        scene.skeletons = [left,left.mapValues { CGPoint(x:$0.x+0.5,y:$0.y) }]
        let fold = options.movingFold(for:scene)
        #expect(fold == .subject(vertical:true,position:0.5,keepLow:true))
        #expect(options.fold(for:scene) == .none)
        let unit = CGRect(x:0,y:0,width:1,height:1)
        var edit = MontageEdit([unit],imageAspect:1.5,screen:view.viewSize,limit:2,flip:false,scene:scene)
        edit.beats = [.init(kind:.turn,start:0,duration:4,from:unit,to:unit,vertical:false,
                            reverse:false,extra:nil,subject:unit,outgoing:unit)]
        var frame = try #require(make(flow:false).frame)
        frame.panels[0] = .init(rect:frame.panels[0].rect,source:unit)
        frame.applyFold(fold,edit:edit,time:2,options:options)
        #expect(frame.fold == fold)
        frame.applyFold(fold,edit:edit,time:4,options:options)
        #expect(frame.fold == .none)
        scene.panelDetails = [CGRect(x:0.44,y:0.2,width:0.12,height:0.18)]
        #expect(options.movingFold(for:scene) == .none)
        scene.panelDetails = []
        scene.skeletons[1][1] = CGPoint(x:0.75,y:0.7)
        #expect(options.movingFold(for:scene) == .none)
    }
}
