import AppKit
import Testing
import LoupeCore
import LoupeRender
@testable import Loupe

@Suite(.serialized) @MainActor struct DetectorFramingEditorTests {
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    func field(_ column: String, row: Int, table: NSTableView) throws -> NSTextField {
        let i = try #require(table.tableColumns.firstIndex { $0.identifier.rawValue == column })
        return try #require(table.view(atColumn: i, row: row, makeIfNecessary: true) as? NSTextField)
    }
    func edit(_ field: NSTextField, _ text: String) {
        field.stringValue = text
        field.delegate?.controlTextDidEndEditing?(Notification(name: NSControl.textDidEndEditingNotification, object: field))
    }

    @Test func classControlsSaveRadiusCutAndPaddingInTheDraft() throws {
        _ = NSApplication.shared
        let editor = DetectorProfileEditor(draft: .init(name: "portrait", chain: [.face]), categories: [.face, .object], creating: true)
        let root = try #require(editor.window?.contentView)
        root.layoutSubtreeIfNeeded()
        let table = try #require(descendants(root).first { $0.identifier?.rawValue == "profile.categories" } as? NSTableView)
        #expect(try #require(table.tableColumns.first { $0.identifier.rawValue == "crop" }).width >= 70)
        let cropColumn = try #require(table.tableColumns.firstIndex { $0.identifier.rawValue == "crop" })
        #expect(table.rect(ofColumn: cropColumn).maxX <= table.enclosingScrollView!.contentSize.width + 1)
        edit(try field("radius", row: 0, table: table), "125")
        edit(try field("crop", row: 0, table: table), "5")
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        let padding = try #require(descendants(root).first { $0.identifier?.rawValue == "profile.protection-padding" } as? NSTextField)
        edit(padding, "8")
        if let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
            root.cacheDisplay(in: root.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "/tmp/loupe-circle-editor.png"))
        }
        var saved: DetectorProfileDraft?
        editor.save = { draft, done in saved = draft; done(.success(())) }
        let button = try #require(descendants(root).compactMap { $0 as? NSButton }.first { $0.title == "Create profile" })
        button.performClick(nil)
        let draft = try #require(saved)
        #expect(draft.composition.circleRadii[.face] == 1.25)
        #expect(draft.composition.maxCrop[.face] == 0.05)
        #expect(draft.composition.protectionMargins[.face] == 0.08)
    }

    @Test func invalidClassCutKeepsTheLastValidValueAndOffSurvivesSave() throws {
        _ = NSApplication.shared
        let editor = DetectorProfileEditor(draft: .init(name: "portrait", chain: [.face]), categories: [.face], creating: true)
        let root = try #require(editor.window?.contentView)
        let table = try #require(descendants(root).first { $0.identifier?.rawValue == "profile.categories" } as? NSTableView)
        let cut = try field("crop", row: 0, table: table)
        edit(cut, "off"); edit(cut, "50")
        #expect(cut.stringValue.lowercased() == "off")
        var saved: DetectorProfileDraft?
        editor.save = { draft, done in saved = draft; done(.success(())) }
        try #require(descendants(root).compactMap { $0 as? NSButton }.first { $0.title == "Create profile" }).performClick(nil)
        #expect(saved?.composition.maxCrop[.face] == 1)
    }

    @Test func smartZoomFinalCropIsStableAndPanKeepsScale() throws {
        let thumbnails = ThumbnailStore(directory: nil, reader: FileReader(threads: 1), thumbSize: 320, limitBytes: 0)
        let session = ViewerSession(cache: ImageCache(loader: MetalPyramidLoader()), thumbnails: thumbnails,
                                    positions: FolderPositions(database: nil))
        defer { session.close() }
        let url = URL(fileURLWithPath: "/test.jpg")
        let fit = ViewTransform(imageSize: CGSize(width: 6000, height: 6000), viewSize: CGSize(width: 900, height: 900))
        let boxes = SubjectBoxes(faces: [], people: [], objects: [CGRect(x: 0.32, y: 0.32, width: 0.36, height: 0.36)], saliency: [])
        func frame(_ input: ViewTransform, _ percent: Int) throws -> ViewTransform {
            var config = Config()
            config.cinematicFinalCrop = percent
            var rules = ZoomRules(config: config)
            rules.chain = [.object]
            rules.subjectSize = 0.7
            session.zoomRules = { _ in rules }
            return try #require(session.smartFraming(url, shown: input, boxes: boxes))
        }
        session.smartZoom.select(.frame)
        let base = try frame(fit, 0)
        let tight = try frame(base, 30)
        #expect(abs(tight.scale / base.scale - 1.3) < 1e-8)
        #expect(try frame(tight, 30) == tight)
        #expect(try frame(tight, 0) == base)
        session.smartZoom.select(.pan)
        #expect(try frame(base, 30).scale == base.scale)
    }

    @Test func sceneRanksExistingGroupsAndPersistsTheirOrder() throws {
        let source = """
        [classes]
        cat = cat
        dog = dog
        ball = ball
        [play]
        chain = dog, ball, cat+ball, cat
        """
        let mode = try #require(DetectorSetup.parse(source).0.modes.first)
        let pair = try #require(SubjectKind(rawValue: "ball+cat"))
        let cat = try #require(SubjectKind(rawValue: "cat"))
        let priorities = CameraRecipe.Priorities(order: [.person, pair, cat], weights: ["cat": 3, "person": 2])
        #expect(priorities.valid)
        #expect(!CameraRecipe.Priorities(order: [pair, mode.chain[2]], weights: [:]).valid)
        #expect(!CameraRecipe.Priorities(order: [], weights: ["cat": 5]).valid)
        var draft = DetectorProfileDraft(name: "test", chain: mode.chain)
        priorities.apply(to: &draft.chain, options: &draft.composition)
        #expect(draft.chain == [mode.chain[2], cat, mode.chain[0], mode.chain[1]])
        #expect(draft.composition.weights == [cat: 3])
        draft.composition.holdWeights[mode.chain[2]] = 0.75
        draft.composition.finishWeights[cat] = 2
        let saved = try draft.writing(in: source, creating: true)
        let copy = try #require(DetectorSetup.parse(saved).0.modes.last)
        #expect(copy.chain == draft.chain)
        #expect(copy.composition.weights == [cat: 3])
        #expect(copy.composition.holdWeights == [mode.chain[2]: 0.75])
        #expect(copy.composition.finishWeights == [cat: 2])
        draft.composition.holdWeights = [:]
        let reset = try draft.writing(in: saved, creating: false)
        let restored = try #require(DetectorSetup.parse(reset).0.modes.last)
        #expect(restored.composition.holdWeights.isEmpty)
        #expect(restored.composition.finishWeights == [cat: 2])
    }

    @Test func chartEditsTargetTheSelectedGroupAndColumn() throws {
        _ = NSApplication.shared
        let group = SubjectKind(rawValue: "cat+ball")!
        let chart = CameraProfileChart()
        chart.hasSample = true
        chart.configure(chain: [group], options: .init(), editable: true)
        chart.summary = .init()
        #expect(chart.subviews.compactMap { $0 as? NSButton }.count == 2)
        var options = CompositionOptions()
        chart.editPriority = { kind, hold, value in
            if hold { options.holdWeights[kind] = value } else { options.finishWeights[kind] = value }
        }
        let item = NSMenuItem()
        item.representedObject = (group, true, 0.5)
        chart.applyPriority(item)
        item.representedObject = (group, false, 2.0)
        chart.applyPriority(item)
        #expect(options.holdWeights == [group: 0.5])
        #expect(options.finishWeights == [group: 2])
    }

    @Test func subjectStatisticsSeparatePausesFromFinals() throws {
        let fit = ViewTransform(imageSize: CGSize(width: 5000, height: 4000), viewSize: CGSize(width: 1200, height: 800))
        let boxes = SubjectBoxes(faces: [], people: [], objects: [CGRect(x: 0.3, y: 0.3, width: 0.2, height: 0.2)], saliency: [])
        let plan = CinematicPath.plan(from: fit, boxes: boxes, chain: [.object], options: .init(),
                                      size: 0.8, maximumFitScale: 3, intensity: 1)
        let object = try #require(plan.views.first)
        #expect(plan.subject(for: object) == .object)
        var report = CameraSample.Summary()
        _ = report.record(plan, stops: [object, fit], fit: fit, camera: .init(ending: .overview, pauseMS: 1250))
        _ = report.record(plan, stops: [object], fit: fit, camera: .init(pauseMS: 1250))
        _ = report.record(plan, stops: [object, fit], fit: fit, camera: .init(movementMS: 0))
        _ = report.record(plan, stops: [object, fit], fit: fit, camera: .init(pauseMS: 0))
        let stats = try #require(report.subjects[SubjectKind.object.title])
        #expect(stats.holds == 1 && stats.mean == 1.25 && stats.finishes == 1)
        #expect(report.subjects["Overview"]?.finishes == 3)
        for multiplier in [0.0, 1.5] {
            var options = CompositionOptions()
            options.holdWeights[.object] = multiplier
            let updated = CinematicPath.plan(from: fit, boxes: boxes, chain: [.object], options: options,
                                             size: 0.8, maximumFitScale: 3, intensity: 1)
            var next = CameraSample.Summary()
            _ = next.record(updated, stops: [object, fit], fit: fit, camera: .init(ending: .overview, pauseMS: 1000))
            #expect((next.subjects[SubjectKind.object.title]?.seconds ?? 0) == multiplier)
            #expect(next.subjects["Overview"]?.finishes == 1)
        }
    }

    @Test func continuousPassageSkipsTheMidpointHold() {
        let start = ViewTransform(imageSize: CGSize(width: 3000, height: 3000), viewSize: CGSize(width: 900, height: 900),
                                  mode: .free(2), center: CGPoint(x: 0.5, y: 0.3))
        var b = start, c = start
        b.center.y = 0.5
        c.center.y = 0.7
        let configuration = CinematicController.Configuration(style: .director)
        let (_, index) = configuration.flight(from: start, targets: [b, c], index: 0, timing: [.init(), .init()])
        #expect(index == 1)
        let (_, reverse) = configuration.flight(from: start, targets: [b, start], index: 0, timing: [.init(), .init()])
        #expect(reverse == 0)
    }

    @Test func cameraSampleCountsAllFramesAndRespectsZoomLimit() async throws {
        let photo = CameraSample.Photo(size: CGSize(width: 8000, height: 5000),
            boxes: SubjectBoxes(faces: [CGRect(x: 0.45, y: 0.4, width: 0.1, height: 0.12)],
                                people: [], objects: [], saliency: []))
        let sample = CameraSample(photos: [photo, photo])
        let input = CameraSample.Input(chain: [.face], options: .init(), size: 0.8, framing: .init(),
                                       camera: .init(maximumFitScale: 1))
        let summary = await sample.evaluate(input)
        #expect(summary?.total == 2)
        #expect(summary?.wide == 2)
        #expect(summary?.close == 0)
    }

    @Test func cameraRecipesStayLocalAndRefreshTheChart() throws {
        _ = NSApplication.shared
        var config = Config()
        config.smartZoomMode = .frame
        config.cinematicMotion = true
        let values = config.profileCameraValues
        func catalog(_ list: [[String: String]]) throws -> [CameraRecipe] {
            let entries = list.map { ["scene": "Pets", "mood": "Soft", "values": $0] as [String: Any] }
            return CameraRecipe.decode(try JSONSerialization.data(withJSONObject: entries))
        }
        #expect(try catalog([values, values]).isEmpty)
        #expect(try catalog([values.merging(["cinematic-final-crop": "200"]) { $1 }]).isEmpty)
        #expect(try catalog([values.merging(["spread": "yes"]) { $1 }]).isEmpty)
        let rows = try catalog([values])
        #expect(rows.count == 1)
        let panel = SmartZoomPanel()
        var state = SmartZoomPanel.Snapshot(mode: .frame, profile: "first", profiles: ["first", "second"],
            groups: [], selected: nil, kinds: [], options: .init(), size: 0.7, note: "", showsBoxes: false, canEditProfile: true)
        panel.source = { state }
        func control(_ key: String) -> NSView? { descendants(panel.view).first { $0.identifier?.rawValue == key } }
        let builder = try #require(control("smartzoom.builder") as? NSButton)
        #expect(builder.isHidden)
        panel.installRecipes(rows)
        panel.setVisible(true)
        #expect(!builder.isHidden)
        builder.sendAction(builder.action, to: builder.target)
        var edits = [Bool]()
        panel.applyRecipe = { recipe, create in
            #expect(recipe.values == values)
            edits.append(create)
        }
        for key in ["smartzoom.try-style", "smartzoom.copy-style"] {
            let button = try #require(control(key) as? NSButton)
            #expect(button.isEnabled)
            button.sendAction(button.action, to: button.target)
        }
        #expect(edits == [false, true])
        let chart = try #require(control("smartzoom.chart") as? CameraProfileChart)
        #expect(chart.bars.count == 5)
        state.profile = "second"
        state.camera.finalCrop = 40
        state.camera.pauseMS = 1500
        panel.refresh()
        #expect(chart.bars[1].fraction == 0.4)
        #expect(chart.bars[4].fraction == 0.5)
    }

    @Test func cameraControlsShareSettingsAndExplicitPreviewCanStop() throws {
        _ = NSApplication.shared
        let panel = SmartZoomPanel()
        var state = SmartZoomPanel.Snapshot(mode: .frame, profile: "Vision", profiles: ["Vision"], groups: [.object],
            selected: .object, kinds: [.object], options: .init(), size: 0.7, note: "", showsBoxes: false, canPreview: true)
        panel.source = { state }
        var writes: [String: String] = [:]
        panel.editCamera = { writes[$0] = $1 }
        panel.preview = { state.playing = true }
        panel.stop = { state.playing = false }
        panel.setVisible(true)
        func control(_ key: String) -> NSView? {
            descendants(panel.view).first { $0.identifier?.rawValue == key }
        }
        var chosen: SubjectKind?
        panel.chooseGroup = { chosen = $0 }
        let next = try #require(control("smartzoom.next-group") as? NSButton)
        let previous = try #require(control("smartzoom.previous-group") as? NSButton)
        #expect(!next.isEnabled && !previous.isEnabled)
        state.groups = [.face, .person, .object]
        state.canEditProfile = true
        panel.refresh()
        next.performClick(nil)
        #expect(chosen == .face)
        previous.performClick(nil)
        #expect(chosen == .person)
        let crop = try #require(control("cinematic-final-crop"))
        let slider = try #require(descendants(crop).compactMap { $0 as? NSSlider }.first)
        #expect(slider.doubleValue == 0 && slider.maxValue == 100)
        slider.doubleValue = 30
        slider.sendAction(slider.action, to: slider.target)
        #expect(writes["cinematic-final-crop"] == "30")
        state.camera.finalCrop = 30
        state.effectiveCrop = 12
        panel.refresh()
        #expect(descendants(panel.view).compactMap { $0 as? NSTextField }.contains { $0.stringValue.contains("+12% of +30%") })
        let timing = try #require(control("smartzoom.timing") as? NSButton)
        timing.performClick(nil)
        let movement = try #require(control("cinematic-move-duration"))
        #expect(!movement.isHiddenOrHasHiddenAncestor)
        timing.performClick(nil)
        #expect(movement.isHiddenOrHasHiddenAncestor)
        let style = try #require(control("cinematic-style") as? NSSegmentedControl)
        #expect(style.selectedSegment == 1)
        style.selectedSegment = 2
        style.sendAction(style.action, to: style.target)
        #expect(writes["cinematic-style"] == "explore")
        let ending = try #require(control("cinematic-ending") as? NSPopUpButton)
        panel.menuNeedsUpdate(try #require(ending.menu))
        ending.selectItem(at: 1)
        ending.sendAction(ending.action, to: ending.target)
        #expect(writes["cinematic-ending"] == "subject")
        let attention = try #require(control("cinematic-attention") as? NSButton)
        attention.performClick(nil)
        #expect(writes["cinematic-attention"] == "yes")
        let detail = try #require(control("cinematic-close-ups") as? NSButton)
        detail.performClick(nil)
        #expect(writes["cinematic-close-ups"] == "yes")
        let play = try #require(control("smartzoom.preview") as? NSButton)
        play.performClick(nil)
        panel.refresh()
        #expect(state.playing && play.title == "Stop")
        play.performClick(nil)
        #expect(!state.playing)
        state.mode = .pan
        state.camera.style = .subtle
        panel.refresh()
        #expect(!detail.isEnabled && style.selectedSegment == 0)
        let section = try #require(control("smartzoom.section") as? NSSegmentedControl)
        for index in [1, 2, 0] {
            section.selectedSegment = index
            section.sendAction(section.action, to: section.target)
        }
        #expect(control("cinematic-style") === style)
    }

    @Test func montageControlsKeepTheirPagesAndShareTransitionSettings() throws {
        _ = NSApplication.shared
        let panel = SmartZoomPanel()
        var state = SmartZoomPanel.Snapshot(mode: .off, profile: "Vision", profiles: ["Vision"],
            groups: [], selected: nil, kinds: [], options: .init(), size: 0.7, note: "", showsBoxes: false)
        state.montageAvailable = true
        state.transitionsAvailable = true
        panel.source = { state }
        panel.applyMontage = { state.montage = $0 }
        panel.chooseTransition = {
            state.transition = $0
            if $0 != .off { state.preferredTransition = $0 }
        }
        panel.setVisible(true)
        func control(_ name: String) -> NSView? {
            descendants(panel.view).first { $0.identifier?.rawValue == name }
        }
        let section = try #require(control("smartzoom.section") as? NSSegmentedControl)
        func selectPage(_ index: Int) {
            section.selectedSegment = index
            section.sendAction(section.action, to: section.target)
        }
        selectPage(3)
        let count = try #require(control("montage.panels") as? NSSegmentedControl)
        #expect(count.selectedSegment == 1)
        count.selectedSegment = 5
        count.sendAction(count.action, to: count.target)
        #expect(state.montage.panels == 5)
        let flip = try #require(control("montage.flipped") as? NSButton)
        flip.state = .on
        flip.sendAction(flip.action, to: flip.target)
        #expect(state.montage.flipped && state.montage.panels == 5)
        let pose = try #require(control("montage.pose") as? NSButton)
        #expect(pose.state == .on)
        selectPage(4)
        let transition = try #require(control("montage.transition-style") as? NSPopUpButton)
        panel.menuNeedsUpdate(try #require(transition.menu))
        transition.selectItem(withTitle: "Optical Flow Raw")
        transition.sendAction(transition.action, to: transition.target)
        #expect(state.transition == .opticalFlowRaw)
        let enabled = try #require(control("montage.transitions") as? NSButton)
        panel.refresh()
        enabled.state = .off
        enabled.sendAction(enabled.action, to: enabled.target)
        #expect(state.transition == .off)
        panel.refresh()
        enabled.state = .on
        enabled.sendAction(enabled.action, to: enabled.target)
        #expect(state.transition == .opticalFlowRaw)
        selectPage(3)
        #expect(control("montage.panels") === count)
        selectPage(4)
        #expect(control("montage.transition-style") === transition)
        panel.setVisible(false)
    }

    @Test func quickRadiusControlUsesTheExistingEditRouteAndStaysQuietWhenHidden() throws {
        _ = NSApplication.shared
        let panel = SmartZoomPanel()
        var calls = 0
        panel.source = {
            calls += 1
            return .init(mode: .frame, profile: "Vision", profiles: ["Vision"], groups: [.face], selected: .face,
                         kinds: [.face], options: .init(), size: 0.7, note: "", showsBoxes: false)
        }
        panel.refresh(); #expect(calls == 0)
        panel.setVisible(true)
        let selector = try #require(descendants(panel.view).first { $0.identifier?.rawValue == "smartzoom.section" } as? NSSegmentedControl)
        selector.selectedSegment = 1
        selector.sendAction(selector.action, to: selector.target)
        let row = try #require(descendants(panel.view).first { $0.identifier?.rawValue == "smartzoom.circle-radius" })
        let slider = try #require(descendants(row).compactMap { $0 as? NSSlider }.first)
        var edited: (String, String)?
        panel.edit = { edited = ($0, $1) }
        slider.doubleValue = 75
        slider.sendAction(slider.action, to: slider.target)
        let change = try #require(edited)
        var options = CompositionOptions()
        #expect(change.0 == "circle-radius")
        #expect(options.set(change.0, change.1) == true && options.circleRadius == 0.75)
        panel.setVisible(false)
        let before = calls; panel.refresh(); #expect(calls == before)
    }

    @Test func visionClassPoliciesAreEditableWithoutInstallingAModel() throws {
        _ = NSApplication.shared
        let preferences = Settings.detectorPreferences
        let previousMode = preferences.object(forKey: SmartZoomState.preferenceKey)
        let previousProfile = preferences.object(forKey: ZoomKeys.lastProfileKey)
        defer {
            if let previousMode { preferences.set(previousMode, forKey: SmartZoomState.preferenceKey) }
            else { preferences.removeObject(forKey: SmartZoomState.preferenceKey) }
            if let previousProfile { preferences.set(previousProfile, forKey: ZoomKeys.lastProfileKey) }
            else { preferences.removeObject(forKey: ZoomKeys.lastProfileKey) }
        }
        let thumbnails = ThumbnailStore(directory: nil, reader: FileReader(threads: 1), thumbSize: 320, limitBytes: 0)
        let controller = ViewerWindowController(cache: ImageCache(loader: MetalPyramidLoader()), thumbnails: thumbnails,
            thumbnailsReady: nil, positions: FolderPositions(database: nil), folderSettings: FolderSettings(database: nil), recent: nil)
        defer { controller.window?.close() }
        controller.session.smartZoom.select(.off)
        controller.turnDetectorOff(nil)
        controller.session.smartZoom.select(.off)
        #expect(controller.session.zoomRules(URL(fileURLWithPath: "/Demo/photo.jpg")).detector == nil)
        #expect(!Settings.shared.config.detectorSetup.detects)
        let window = try #require(controller.window)
        // Test the editor wiring with the real panel, independently of window occlusion.
        let panel = controller.makeSmartZoomPanel()
        panel.setVisible(true)
        panel.view.layoutSubtreeIfNeeded()
        let editButton = try #require(descendants(panel.view).compactMap { $0 as? NSButton }.first {
            $0.title == "Edit profile…" || $0.title == "Edit Vision settings…"
        })
        #expect(editButton.isEnabled)
        editButton.performClick(nil)
        controller.session.smartZoom.select(.off)
        let sheet = try #require(window.attachedSheet?.contentView)
        sheet.layoutSubtreeIfNeeded()
        let table = try #require(descendants(sheet).first { $0.identifier?.rawValue == "profile.categories" } as? NSTableView)
        edit(try field("crop", row: 0, table: table), "off")
        edit(try field("radius", row: 0, table: table), "125")
        try #require(descendants(sheet).compactMap { $0 as? NSButton }.first { $0.title == "Apply to tab" }).performClick(nil)
        let rules = controller.session.zoomRules(URL(fileURLWithPath: "/Demo/photo.jpg"))
        #expect(rules.detector == nil)
        #expect(rules.composition.cropLimit(for: .face) == nil)
        #expect(rules.composition.circleRadii[.face] == 1.25)
        #expect(controller.session.smartZoom.mode == .off)
    }
}
