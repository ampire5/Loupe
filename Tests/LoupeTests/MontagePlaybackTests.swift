import AppKit
@testable import LoupeCore
import LoupeRender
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

    @Test func insertsNeedDistinctContentOrMeaningfulChangeOfScale() {
        var raw = Array(repeating: SIMD4<Float>.zero, count:11)
        raw[0] = SIMD4(1200,800,0,2)
        raw[1] = SIMD4(0,0,800,800)
        raw[2] = SIMD4(800,0,400,800)
        raw[6] = SIMD4(0,0,0.6,0.9)
        // Same image density, with only 70% of the smaller crop inside the hero.
        raw[7] = SIMD4(0.39,0.1,0.3,0.8)
        #expect(MontageFrame(raw,transform:view).repeatsView(in:view.viewSize))
        var scene = MontageEdit.Scene()
        scene.targets = [CGRect(x:0.61,y:0.25,width:0.07,height:0.4)]
        #expect(!MontageFrame(raw,transform:view).repeatsView(in:view.viewSize,scene:scene))
        let member = scene.targets[0]
        scene.targets = []
        scene.interactions = [.init(name:"group",frame:CGRect(x:0.45,y:0.24,width:0.23,height:0.42),
                                    members:[member],rank:1,finish:1,hold:1)]
        #expect(!MontageFrame(raw,transform:view).repeatsView(in:view.viewSize,scene:scene))
        // Genuine close-up and a separate region are both useful.
        raw[7] = SIMD4(0.2,0.1,0.16,0.48)
        #expect(!MontageFrame(raw,transform:view).repeatsView(in:view.viewSize))
        raw[7] = SIMD4(0.7,0.1,0.25,0.75)
        #expect(!MontageFrame(raw,transform:view).repeatsView(in:view.viewSize))
        raw[1] = SIMD4(0,0,400,800)
        raw[2] = SIMD4(400,0,400,800)
        raw[6] = SIMD4(0.30,0.1,0.30,0.90)
        raw[7] = SIMD4(0.39,0.1,0.30,0.90)
        #expect(!MontageFrame(raw,transform:view).repeatsView(in:view.viewSize,scene:scene))
        raw.swapAt(6,7)
        #expect(!MontageFrame(raw,transform:view).repeatsView(in:view.viewSize,scene:scene))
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

    @Test func manualCollageZoomUsesViewerLimitsForEveryAspect() throws {
        for image in [CGSize(width:6000,height:4000), CGSize(width:800,height:600),
                      CGSize(width:900,height:1600)] {
            let transform = ViewTransform(imageSize:image,viewSize:view.viewSize)
            for count in [2,3,5] {
                let player = MontagePlayback()
                player.configure(url:url,view:transform,smart:true,options:.init(panels:count),
                                 camera:.init(),boxes:{nil},analyze:{_ in .init()})
                let before = try #require(player.frame)
                let panel = before.panels[0]
                let point = CGPoint(x:panel.rect.midX,y:panel.rect.midY)
                func scale(_ tile: MontageTile) -> CGFloat {
                    max(tile.rect.width / image.width / tile.source.width,
                        tile.rect.height / image.height / tile.source.height)
                }
                player.adjust(at:point,factor:0.01)
                player.adjust(at:point,factor:0.01)
                let after = try #require(player.frame)
                #expect(abs(scale(after.panels[0]) - transform.scaleLimits.upperBound) < 0.001)
                #expect(after.panels.dropFirst().elementsEqual(before.panels.dropFirst()))
                player.adjust(at:point,factor:10000)
                let wide = try #require(player.frame)
                #expect(abs(scale(wide.panels[0]) - transform.scaleLimits.lowerBound) < 0.001)
            }
        }
    }

    @Test func panelReleaseKeepsItsCellAndStopsAtNativeScale() throws {
        let player = make(flow:false)
        let before = try #require(player.frame)
        let tile = before.panels[0]
        let point = CGPoint(x:tile.rect.midX,y:tile.rect.midY)
        var gesture = try #require(player.beginZoom(at:point,stops:[.percent(100)],mode:.adaptive,breakaway:0.04,timestamp:1))
        gesture.proposed = 0.9
        _ = try #require(player.applyZoom(&gesture,at:1.2))
        let coast = try #require(PanelCoast(player,at:point,motion:.zoom(gesture,ZoomCoast(velocity:2))))
        for _ in 0..<120 {
            if !coast.advance(player,dt:1.0/60) { break }
        }
        #expect(coast.landed)
        let held = try #require(player.beginZoom(at:point,stops:[.percent(100)],mode:.adaptive,breakaway:0.04,timestamp:2))
        #expect(abs(held.shown-1) < 1e-8)
        #expect(PanelCoast(player,at:point,motion:.zoom(held,ZoomCoast(velocity:2))) == nil)
        let pan = try #require(PanelCoast(player,at:point,motion:.pan(InertiaCoast(velocity:CGVector(dx:500,dy:200)))))
        #expect(pan.advance(player,dt:1.0/60))
        #expect(player.frame?.panels.dropFirst().elementsEqual(before.panels.dropFirst()) == true)
        player.adjust(at:point,factor:0.8)
        let manual = player.frame
        #expect(!pan.advance(player,dt:1.0/60))
        #expect(player.frame == manual)
    }

    @Test func cellDetentsUseItsOwnFitScalesAndHoldUntilBreakaway() throws {
        for mode in [ZoomStopMode.fixed,.adaptive,.off] {
            let player = make(flow:false)
            let before = try #require(player.frame)
            let tile = before.panels[0]
            let point = CGPoint(x:tile.rect.midX,y:tile.rect.midY)
            var gesture = try #require(player.beginZoom(at:point,stops:[.percent(100)],mode:mode,breakaway:0.04,timestamp:1))
            #expect(gesture.startScale < 1)
            gesture.proposed = 1
            let atStop = try #require(player.applyZoom(&gesture,at:1.2))
            #expect(atStop.scale == 1)
            #expect(atStop.justHit == (mode != .off))
            gesture.proposed *= 1.01
            let held = try #require(player.applyZoom(&gesture,at:1.4))
            #expect(mode == .off ? held.scale > 1 : held.scale == 1)
            gesture.proposed = 1.06
            let released = try #require(player.applyZoom(&gesture,at:1.6))
            #expect(mode == .fixed ? released.scale == 1 : released.scale > 1)
            #expect((player.frame?.panels.dropFirst())?.elementsEqual(before.panels.dropFirst()) == true)
            let fit = try #require(player.beginZoom(at:point,stops:[.fitWidth,.fitHeight],mode:.adaptive,breakaway:0.04,timestamp:2))
            #expect(fit.marks.contains { abs($0.scale-tile.rect.width/view.imageSize.width) < 1e-10 })
            #expect(fit.marks.contains { abs($0.scale-tile.rect.height/view.imageSize.height) < 1e-10 })
        }
    }

    @Test func thumbWheelRoutesNativeStopToTheSelectedCollageCell() throws {
        let player = make(flow:false)
        let before = try #require(player.frame)
        let tile = before.panels[1]
        let point = CGPoint(x:tile.rect.midX,y:tile.rect.midY)
        var gesture = try #require(player.beginZoom(at:point,stops:[.percent(100)],mode:.fixed,breakaway:0.04,timestamp:1))
        var thumb = ThumbZoom(startScale:gesture.startScale,stops:gesture.marks,limits:gesture.limits,mode:.halt,fixed:true)
        let first = thumb.turn(doublings:log2(1/gesture.startScale),at:1.2)
        #expect(first.scale == 1 && first.bump == .stop)
        #expect(player.applyZoomScale(&gesture,scale:first.scale))
        let held = thumb.turn(doublings:0.2,at:1.4)
        #expect(held.scale == 1)
        #expect(player.applyZoomScale(&gesture,scale:held.scale))
        let after = try #require(player.frame)
        #expect(after.panels[0] == before.panels[0] && after.panels[2] == before.panels[2])
        #expect(abs(after.panels[1].rect.width/view.imageSize.width/after.panels[1].source.width-1) < 1e-8)
    }

    @Test func pairedLowerDetailOccupiesAWholeCellInsteadOfTwoSeparateInserts() throws {
        let left = CGRect(x:0.20,y:0.78,width:0.10,height:0.10)
        let right = CGRect(x:0.72,y:0.68,width:0.13,height:0.12)
        let pair = CGRect(x:0.18,y:0.46,width:0.69,height:0.45)
        let face = CGRect(x:0.40,y:0.06,width:0.16,height:0.18)
        let object = CGRect(x:0.77,y:0.08,width:0.16,height:0.15)
        var scene = MontageEdit.Scene()
        scene.targets = [face,pair,object]
        scene.roles = [.face,.detail,.detail]
        scene.semantic = face
        scene.panelDetails = [pair,object]
        scene.paired = [pair]
        let boxes = SubjectBoxes(faces:[face],people:[],objects:[object],saliency:[])
        for count in [0,3] {
            let player = MontagePlayback()
            player.configure(url:url,view:view,smart:true,options:.init(panels:count),
                             camera:.init(),boxes:{boxes},analyze:{_ in scene})
            let frame = try #require(player.frame)
            #expect(frame.panels.contains { $0.source.insetBy(dx:-0.0001,dy:-0.0001).contains(pair) })
            for tile in frame.panels where tile.source.width*tile.source.height < pair.width*pair.height {
                #expect(tile.source.contains(left) == tile.source.contains(right))
            }
        }
    }

    @Test func automaticCollageKeepsAnExistingCloseUpWhenAnInsertOnlyRepeatsIt() throws {
        let source = CGSize(width:1200,height:800)
        let transform = ViewTransform(imageSize:source,viewSize:view.viewSize)
        let lead = CGRect(x:0.08,y:0.12,width:0.84,height:0.76)
        let detail = CGRect(x:0.43,y:0.33,width:0.14,height:0.17)
        var scene = MontageEdit.Scene()
        scene.semantic = lead
        scene.targets = [lead,detail]
        scene.panelDetails = [detail]
        scene.body = lead
        let player = MontagePlayback()
        let boxes = SubjectBoxes(faces:[],people:[],objects:scene.targets,saliency:[])
        player.configure(url:url,view:transform,smart:true,options:.init(panels:0),
                         camera:.init(),boxes:{boxes},analyze:{_ in scene})
        let frame = try #require(player.frame)
        #expect(frame.panels.count == 1)
        #expect(frame.panels[0].source.insetBy(dx:-0.0001,dy:-0.0001).contains(lead))
        player.configure(url:url,view:transform,smart:true,options:.init(panels:2),
                         camera:.init(),boxes:{boxes},analyze:{_ in scene})
        #expect(player.frame?.panels.count == 2)
        let large = ViewTransform(imageSize:CGSize(width:6000,height:4000),viewSize:view.viewSize)
        player.configure(url:url,view:large,smart:true,options:.init(panels:0),
                         camera:.init(),boxes:{boxes},analyze:{_ in scene})
        #expect((player.frame?.panels.count ?? 0) > 1)
        player.configure(url:url,view:large,smart:true,options:.init(panels:0,extraCloseUps:false),
                         camera:.init(),boxes:{boxes},analyze:{_ in scene})
        #expect(player.frame?.panels.count == 1)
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

    @Test func directorUsesActualCellBoundsForPageGeometry() {
        func tile(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> MontageTile {
            MontageTile(rect: CGRect(x: x, y: y, width: w, height: h), source: .zero)
        }
        let top = tile(0,0,600,200)
        #expect(DirectorCaption.form(.standard, tiles: [top, tile(0,200,600,200)]) == "Rows")
        #expect(DirectorCaption.form(.standard, tiles: [top, tile(0,200,300,200), tile(300,200,300,200)]) == "Grid")
        #expect(DirectorCaption.form(.standard, tiles: [tile(0,0,200,400), tile(200,0,200,400), tile(400,0,200,400)]) == "Columns")
    }

    @Test func captionsDescribeThePresentedLayoutAndKeepTheOriginalPlanInTheHint() {
        let rect = CGRect(x: 0, y: 0, width: 1, height: 1)
        var beat = SequenceLabPlan.Beat(lead: 0, panels: [0,1], seconds: 2, chapter: "Portrait")
        beat.layout = .lens
        beat.chapterRole = "Return"
        let event = SequenceLabPlan.Event(scene: 1, role: "Peak", score: 1)
        let caption = DirectorCaption.context(beat, event: event, layout: .standard,
            tiles: [.init(rect: rect, source: rect)], seconds: 2)
        #expect(caption.title == "Arc 2 · Return · Single")
        #expect(caption.plannedLayout == "lens · 2 panels")
        beat.replay = true
        #expect(DirectorCaption.context(beat, event: event, layout: .standard,
            tiles: [.init(rect: rect, source: rect)], seconds: 2).stage == "Replay")
    }

    @Test func splitReadoutTracksTheAuthoredBeatThroughEveryPhase() throws {
        let player = MontagePlayback()
        var scene = MontageEdit.Scene()
        scene.targets = [CGRect(x:0.12,y:0.21,width:0.13,height:0.2),CGRect(x:0.74,y:0.55,width:0.15,height:0.18)]
        scene.panelDetails = scene.targets
        let boxes = SubjectBoxes(faces:[],people:[],objects:scene.targets,saliency:[])
        player.configure(url:url,view:view,smart:true,options:.init(panels:3,flow:true),camera:.init(),
                         boxes:{boxes},analyze:{_ in scene})
        defer { player.reset() }
        var splits = 0
        for _ in 0..<6 {
            player.start()
            let leg = try #require(player.flight)
            for beat in leg.edit.beats {
                if MontageEdit.splits.contains(beat.kind) { splits += 1 }
                for fraction in [0.15, 0.5, 0.85] {
                    let offset = leg.timing.playbackTime(beat.start + fraction * beat.duration)
                    let time = leg.started + offset - leg.offset
                    try #require(time >= leg.started)
                    #expect(player.readout(at:time).beat == beat.kind.rawValue)
                }
            }
            let end = leg.started + leg.timing.duration - leg.offset + 1
            #expect(player.readout(at:end).beat == nil)
            let last = try #require(leg.edit.beats.last)
            let held = leg.started + leg.timing.playbackTime(last.start + last.duration * 0.75) - leg.offset
            leg.presentation.record(leg.sample(at:held),at:held)
            player.pause()
            #expect(player.readout(at:end).beat == last.kind.rawValue)
            player.seek(-0.001)
            #expect(player.readout(at:end).beat == last.kind.rawValue)
            player.seek(player.duration - leg.position(at:held) + 0.002)
        }
        #expect(splits > 0)
    }

    @Test func transportFollowsPresentationPauseSeekAndPending() throws {
        let player = make(flow: true)
        var changes = 0
        player.onTransportChange = { changes += 1 }
        player.start()
        let leg = try #require(player.flight)
        let start = player.readout(at: leg.started)
        let time = leg.started + start.span / 2
        let middle = player.readout(at: time)
        #expect(start.playing && start.advancing && start.span > 0)
        #expect(abs(middle.fraction - 0.5) < 0.001)
        #expect(changes > 0)
        leg.presentation.record(leg.sample(at: time), at: time)
        changes = 0
        player.pause()
        let held = player.readout(at: time + 30)
        #expect(!held.playing && !held.advancing)
        #expect(held.seconds == middle.seconds)
        #expect(changes > 0)
        changes = 0
        player.seek(-start.span / 4)
        #expect(changes > 0)
        #expect(abs(player.readout(at: time).fraction - 0.25) < 0.001)
        player.pending = true
        let waiting = player.readout(at: time)
        #expect(waiting.playing && !waiting.advancing && waiting.seconds == nil)
        player.reset()
        #expect(!player.readout(at: time).visible)
    }

    @Test func cutClockUsesWallSecondsAndNeverShowsAnIdleSinglePhoto() {
        let clock = MontageReadout(playing: true, panels: 3, elapsed: 1, span: 4, rate: 1.5, advancing: true)
        #expect(clock.seconds == 2)
        #expect(clock.fraction == 0.25)
        #expect(MontageReadout(playing: false, panels: 2).visible)
        #expect(!MontageReadout(playing: false, panels: 1).visible)
        #expect(!MontageReadout(playing:false,panels:1,elapsed:1,span:3).visible)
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
        let margins = try #require(controls.arrangedSubviews.first { $0.identifier?.rawValue == "montage.mirrorContextMargins" } as? NSButton)
        #expect(margins.state == .off)
        margins.state = .on
        _ = margins.sendAction(margins.action,to:margins.target)
        #expect(saved?.mirrorContextMargins == true && saved?.sharpReflections == nil)
        menu.selectItem(at: 1)
        _ = menu.sendAction(menu.action, to:menu.target)
        sharp.state = .on
        _ = sharp.sendAction(sharp.action, to:sharp.target)
        #expect(saved?.reflection == .automatic && saved?.sharpReflections == true)
        #expect(saved?.panels == 3 && saved?.flipped == true)
        let extra = try #require(controls.arrangedSubviews.first { $0.identifier?.rawValue == "montage.extraCloseUps" } as? NSPopUpButton)
        #expect(!extra.isEnabled)
        popover.update(.init(panels:0),available:true)
        #expect(extra.isEnabled && extra.indexOfSelectedItem == 0)
        extra.selectItem(at:2)
        _ = extra.sendAction(extra.action,to:extra.target)
        #expect(saved?.preferCloseUps == true)
        extra.selectItem(at:3)
        _ = extra.sendAction(extra.action,to:extra.target)
        #expect(saved?.extraCloseUps == false)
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
        left.adjust(at:CGPoint(x:first.midX-20,y:first.midY),delta:CGPoint(x:5,y:0),factor:0.9,view:view)
        right.adjust(at:CGPoint(x:first.midX+20,y:first.midY),delta:CGPoint(x:-5,y:0),factor:0.9,view:view)
        #expect(left.panels == right.panels)
    }

    @Test func settingsSurviveANewPreferencesInstance() throws {
        let suite = "LoupeTests.montage." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let options = MontageOptions(tuning:.init(speed:1.8,dwell:2.2,zoom:1.4),panels:5,softness:110,
                                     curved:false,flipped:true,pose:false,context:false,flow:true,keepLayout:true,sharpReflections:true,reflection:.automatic,extraCloseUps:false)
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
        manual.adjust(at:CGPoint(x:800,y:450),delta:.zero,factor:0.75,view:transform)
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

extension MontagePlaybackTests {
    @Test func nearNativeLandscapeOpensAtWidthAndAvoidsFragmentedOverviews() throws {
        let source = CGSize(width:5500,height:3668)
        let screen = CGSize(width:6144,height:3456)
        let transform = ViewTransform(imageSize:source,viewSize:screen)
        #expect(transform.fitScale < 1)
        #expect(MontageEdit.pixelAllowance(source,screen) >= screen.width/source.width)
        let face = CGRect(x:0.65,y:0.04,width:0.12,height:0.19)
        let body = CGRect(x:0.08,y:0.02,width:0.83,height:0.96)
        var scene = MontageEdit.Scene()
        scene.body = body
        scene.targets = [face, CGRect(x:0.14,y:0.61,width:0.2,height:0.15)]
        let boxes = SubjectBoxes(faces:[face],people:[body],objects:[],saliency:[])
        let player = MontagePlayback()
        player.configure(url:url,view:transform,smart:true,options:.init(panels:0,flow:true),
                         camera:.init(),boxes:{boxes},analyze:{_ in scene})
        player.start()
        let flight = try #require(player.flight)
        let first = try #require(flight.frame(at:flight.started).panels.first)
        #expect(abs(first.source.width-1) < 0.001)
        #expect(first.source.contains(face))
        player.reset()
    }

    @Test func adjoiningEqualScaleSlicesDoNotCountAsThreeViews() {
        let screen = CGSize(width:6144,height:3456)
        var panels = [MontageTile]()
        for index in 0..<3 {
            let rect = CGRect(x:CGFloat(index)*2048,y:0,width:2048,height:3456)
            let crop = CGRect(x:CGFloat(index)*0.31,y:0.015*CGFloat(index),width:0.37,height:0.94)
            panels.append(MontageTile(rect:rect,source:crop))
        }
        let sliced = MontageFrame(panels:panels,softness:85,curved:true)
        #expect(sliced.repeatsView(in:screen))
    }
}

extension MontagePlaybackTests {
    @Test func changingGuardKeepsThePageAndRestoresTheDirectorsCrop() throws {
        var scene = MontageEdit.Scene()
        scene.targets = [0.15,0.5,0.85].map { CGRect(x:$0-0.05,y:$0-0.06,width:0.1,height:0.12) }
        let boxes = SubjectBoxes(faces:[],people:[],objects:scene.targets,saliency:[])
        let player = MontagePlayback()
        let screen = ViewTransform(imageSize:CGSize(width:6000,height:4000),viewSize:CGSize(width:3072,height:1728))
        player.configure(url:url,view:screen,smart:true,options:.init(panels:0),camera:.init(),detail:.study,
                         guardLimit:.init(level:.off),nativeLosses:scene.targets.map { ($0,.init(loss:1,signal:.resampled,patches:4)) },
                         boxes:{ boxes },analyze:{ _ in scene })
        #expect(player.stepSingle(1))
        let planned = try #require(player.frame)
        let count = player.singleFrames.count
        player.updateGuard(.init(level:.strict,pitch:0.24))
        #expect(player.singlePosition == 1)
        #expect(player.singleFrames.count == count)
        #expect(player.frame?.panels.map(\.rect) == planned.panels.map(\.rect))
        #expect(player.guardReport.text.contains("→"))
        #expect(player.guardReport.text.contains("Possible upscale"))
        #expect(player.guardReport.details.contains("4/5"))
        player.updateGuard(.init(level:.off))
        #expect(player.frame?.panels == planned.panels)
    }

    @Test func singleStudyPreservesPhotographAndReversesWithinTheVisit() throws {
        let unit = CGRect(x:0,y:0,width:1,height:1)
        var scene = MontageEdit.Scene()
        scene.targets = [0.15,0.5,0.85].map { CGRect(x:$0-0.05,y:$0-0.06,width:0.1,height:0.12) }
        let boxes = SubjectBoxes(faces:[],people:[],objects:scene.targets,saliency:[])
        let player = MontagePlayback()
        for size in [CGSize(width:6000,height:4000),CGSize(width:4000,height:6000)] {
            let screen = ViewTransform(imageSize:size,viewSize:CGSize(width:3072,height:1728))
            player.configure(url:url,view:screen,smart:true,options:.init(panels:0),
                             camera:.init(),detail:.study,boxes:{ boxes },analyze:{ _ in scene })
            let first = try #require(player.frame)
            #expect(first.panels.count > 1)
            for page in player.singleFrames {
                #expect(page.panels[0].source.contains(unit))
                #expect(!page.repeatsView(in:screen.viewSize,scene:scene))
            }
            #expect(player.stepSingle(1))
            #expect(player.stepSingle(-1))
            #expect(player.frame?.panels.map(\.source) == first.panels.map(\.source))
            #expect(!player.stepSingle(-1))
            player.configure(url:url,view:screen,smart:true,options:.init(panels:0),
                             camera:.init(),detail:.quick,boxes:{ boxes },analyze:{ _ in scene })
            #expect(player.frame?.panels.count == 1)
            #expect(!player.stepSingle(1))
        }
    }
}

extension MontagePlaybackTests {
    @Test func automaticOverviewReframesWhenCenteredInsertWouldSplitAPair() throws {
        let screen = ViewTransform(imageSize:CGSize(width:12000,height:9000),viewSize:CGSize(width:6144,height:3456))
        let face = CGRect(x:0.54,y:0.20,width:0.09,height:0.12)
        let pair = CGRect(x:0.39,y:0.39,width:0.18,height:0.11)
        let boxes = SubjectBoxes(faces:[face],people:[],objects:[],saliency:[])
        var scene = MontageEdit.Scene()
        scene.paired = [pair,CGRect(x:0.2,y:0.32,width:0.51,height:0.48)]
        let unit = CGRect(x:0,y:0,width:1,height:1)
        for detail in [ContextSettings.Detail.balanced,.study] {
            let frames = SequenceLabPlan.singleFrames(url:url,view:screen,scene:scene,boxes:boxes,
                                                       options:.init(panels:0),detail:detail)
            let guarded = SequenceLabPlan.singleFrames(url:url,view:screen,scene:scene,boxes:boxes,
                options:.init(panels:0),detail:detail,guardLimit:.init(level:.strict),nativeLosses:[(face,.init(loss:1,signal:.soft,patches:3))])
            #expect(guarded.map { $0.panels.map(\.rect) } == frames.map { $0.panels.map(\.rect) })
            for (before,after) in zip(frames,guarded) {
                for (planned,shown) in zip(before.panels,after.panels) {
                    #expect(shown.source.insetBy(dx:-0.00001,dy:-0.00001).contains(planned.source))
                }
            }
            let first = try #require(frames.first)
            #expect(first.panels[0].source.contains(unit))
            #expect(first.panels.dropFirst().contains { $0.source.contains(face) })
            for tile in first.panels.dropFirst() {
                #expect(tile.rect.width/tile.source.width <= screen.imageSize.width+0.001)
                for region in scene.paired {
                    let overlap = tile.source.intersection(region)
                    #expect(overlap.isNull || overlap.width*overlap.height <= region.width*region.height*0.2 ||
                            tile.source.contains(region))
                }
            }
        }
    }
}

extension MontagePlaybackTests {
    @Test func cinemaFlowTakesPrecedenceOverStaticDetailStops() {
        let screen = ViewTransform(imageSize:CGSize(width:9000,height:6000),viewSize:CGSize(width:3072,height:1728))
        for level in [ContextSettings.Detail.detailed,.study] {
            let player = MontagePlayback()
            var options = MontageOptions(panels:0)
            options.flow = true
            player.configure(url:url,view:screen,smart:true,options:options,camera:.init(enabled:true),
                             detail:level,boxes:{ nil },analyze:{ _ in .init() })
            #expect(player.pending || player.playing)
            #expect(player.singleFrames.isEmpty)
        }
    }
}

extension MontagePlaybackTests {
    @Test func cancelledRegistrationsReleaseListsBeforeDrain() async throws {
        final class Capture {
            let list = [URL](repeating:URL(fileURLWithPath:"/example.jpg"),count:128)
        }
        let queue = ViewerThumbnailQueue(ready:nil)
        let first = UUID()
        let gate = AsyncStream<Void>.makeStream()
        let tail = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish(); tail.continuation.finish() }
        var applied = [Int]()
        queue.submit(listingID:first) {
            applied.append(0)
            for await _ in gate.stream {}
        }
        let original = try #require(queue.registration)
        for _ in 0..<1000 where applied.isEmpty { await Task.yield() }
        #expect(applied == [0])
        var released = 0
        for _ in 0..<100 {
            var capture:Capture? = Capture()
            weak var weakCapture:Capture?
            weakCapture = capture
            let waiter = Task { [capture] in
                let ready = await original.wait()
                return ready && capture?.list.isEmpty == false
            }
            capture = nil
            for _ in 0..<1000 where original.waiting == 0 { await Task.yield() }
            #expect(original.waiting == 1)
            waiter.cancel()
            for _ in 0..<1000 where weakCapture != nil { await Task.yield() }
            if weakCapture == nil { released += 1 }
        }
        #expect(released == 100)
        #expect(original.waiting == 0)
        #expect(queue.busy)
        let next = UUID()
        for i in 1...100 {
            queue.submit(listingID:UUID()) { applied.append(i) }
        }
        queue.submit(listingID:next) {
            applied.append(101)
            queue.submit(listingID:next) {
                applied.append(102)
                for await _ in tail.stream {}
            }
        }
        #expect(await original.wait() == false)
        let current = try #require(queue.registration)
        let consumer = Task { await current.wait() }
        gate.continuation.finish()
        for _ in 0..<1000 where applied.count < 3 { await Task.yield() }
        #expect(applied == [0,101,102])
        #expect(current.waiting == 0)
        #expect(queue.busy)
        tail.continuation.finish()
        #expect(await consumer.value)
    }
}
