import AppKit
import HomeChrome
import LoupeCore
import Testing
@testable import Loupe

@MainActor @Suite(.serialized) struct ViewerToolbarWorkflowTests {
    @Test func nativeStandaloneToolbarItemsKeepOriginalIconSize() throws {
        _ = NSApplication.shared
        let source = ViewerToolbarController(actions: .init(back: {}, step: { _ in }, zoom: { _ in },
            colour: { _ in }, setValue: { _, _ in }, stats: {}, strip: {}, info: {}, smartZoom: {}, neighbors: {}))
        for (name, symbol) in [("keepZoom", "pin"), ("smartZoom", "gearshape"), ("autoColour", "wand.and.stars"),
                               ("vibranceSwitch", "drop.halffull"), ("neighbors", "square.grid.2x2"),
                               ("strip", "rectangle.bottomthird.inset.filled"), ("stats", "rectangle.topthird.inset.filled")] {
            let item = try #require(source.toolbar(source.nsToolbar, itemForItemIdentifier: .init("viewer.\(name)"),
                                                   willBeInsertedIntoToolbar: true))
            let image = try #require((item as? NSToolbarItemGroup)?.subitems.first?.image ?? item.image)
            #expect(image.size == Icons.symbol(symbol, pointSize: 14)?.size)
        }
    }

    @Test func nativeViewerToolbarOffersBothZoomSteps() throws {
        _ = NSApplication.shared
        var zoomActions: [KeyAction] = []
        let source = ViewerToolbarController(actions: .init(back: {}, step: { _ in }, zoom: { zoomActions.append($0) },
            colour: { _ in }, setValue: { _, _ in }, stats: {}, strip: {}, info: {}, smartZoom: {}))
        let host = WindowToolbarController()
        host.show(source.nsToolbar)
        var status = ImageStatus()
        status.photo = URL(fileURLWithPath: "/Demo/photo.jpg")
        source.updateStatus(status)

        let zoom = try #require(host.toolbar.items.first { $0.itemIdentifier.rawValue == "viewer.zoom" } as? NSToolbarItemGroup)
        let action = try #require(zoom.action)
        try #require(zoom.subitems.count == 2)
        for index in zoom.subitems.indices {
            zoom.selectedIndex = index
            #expect(NSApp.sendAction(action, to: zoom.target, from: zoom))
        }
        #expect(zoomActions == [.zoomOut, .zoomIn])
    }

    @Test func zoomWorkflowSelectsManualOrSmartZoomAndShowsTheMatchingControls() throws {
        _ = NSApplication.shared
        var keys: [KeyAction] = []
        var modes: [ViewerStatusAction] = []
        let source = ViewerToolbarController(actions: .init(back: {}, step: { _ in }, zoom: { keys.append($0) },
            colour: { _ in }, setValue: { _, _ in }, stats: {}, strip: {}, info: {}, smartZoom: {},
            statusAction: { modes.append($0) }))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true
        defer { window.close() }
        window.toolbar = source.nsToolbar
        var status = ImageStatus()
        status.photo = URL(fileURLWithPath: "/Demo/photo.jpg")
        status.zoomDetails = .init(mode: .off, profile: "Vision", group: "Subject", scale: 1, keepingZoom: true)
        source.updateStatus(status, zoomMode: .fitWidth)

        func group(_ name: String) throws -> NSToolbarItemGroup {
            try #require(source.nsToolbar.items.first { $0.itemIdentifier.rawValue == name } as? NSToolbarItemGroup)
        }
        func activate(_ group: NSToolbarItemGroup, at index: Int) throws {
            let action = try #require(group.action)
            group.selectedIndex = index
            #expect(NSApp.sendAction(action, to: group.target, from: group))
        }
        let workflow = try group("viewer.zoomSet")
        let keep = try group("viewer.keepZoom")
        let manual = try group("viewer.zoomModes")
        #expect(workflow.selectedIndex == 0)
        #expect(manual.selectedIndex == 2)
        #expect(keep.isSelected(at: 0))
        try activate(manual, at: 4)
        try activate(workflow, at: 1)
        #expect(keys == [.fill])
        #expect(modes == [.workflow(.smart)])

        status.zoomDetails?.mode = .pan
        source.updateStatus(status, zoomMode: .free(1))
        let smart = try group("viewer.smartModes")
        #expect(!source.nsToolbar.items.contains { $0 === manual })
        #expect(workflow.selectedIndex == 1)
        #expect(smart.selectedIndex == 1)
        try activate(smart, at: 0)
        try activate(workflow, at: 2)
        status.zoomDetails?.cinematic = true
        source.updateStatus(status, zoomMode: .free(1))
        #expect(workflow.selectedIndex == 2)
        try activate(workflow, at: 0)
        status.zoomDetails?.mode = .off
        source.updateStatus(status, zoomMode: .fitWidth)
        #expect(workflow.selectedIndex == 0)
        #expect(modes == [.workflow(.smart), .mode(.frame), .workflow(.cinema), .workflow(.manual)])
    }

    @Test func cinemaToolbarKeepsContextualControlsAndRoutesMontageActions() throws {
        _ = NSApplication.shared
        var received = [ViewerMontageAction]()
        let source = ViewerToolbarController(actions: .init(back: {}, step: { _ in }, zoom: { _ in },
            colour: { _ in }, setValue: { _, _ in }, stats: {}, strip: {}, info: {}, smartZoom: {},
            montage: { received.append($0) }))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.toolbar = source.nsToolbar
        var status = ImageStatus()
        status.photo = URL(fileURLWithPath: "/Demo/photo.jpg")
        status.zoomDetails = .init(mode: .off, profile: "Vision", group: "Subject", scale: 1, keepingZoom: false)
        source.updateStatus(status, zoomMode: .fit)
        let layout = try #require(source.nsToolbar.items.first { $0.itemIdentifier.rawValue == "viewer.layout" })
        #expect(NSApp.sendAction(try #require(layout.action), to: layout.target, from: layout))
        status.zoomDetails?.mode = .frame
        status.zoomDetails?.cinematic = true
        source.updateStatus(status, zoomMode: .fit)
        let cinema = try #require(source.nsToolbar.items.first { $0.itemIdentifier.rawValue == "viewer.cinemaModes" } as? NSToolbarItemGroup)
        source.updateMontage(playing: true, transitions: true)
        #expect(cinema.subitems.first?.label == "Pause")
        for index in 0...1 {
            cinema.selectedIndex = index
            #expect(NSApp.sendAction(try #require(cinema.action), to: cinema.target, from: cinema))
        }
        let transitions = try #require(source.nsToolbar.items.first { $0.itemIdentifier.rawValue == "viewer.transitions" } as? NSToolbarItemGroup)
        #expect(transitions.isSelected(at: 0))
        #expect(NSApp.sendAction(try #require(transitions.action), to: transitions.target, from: transitions))
        #expect(received == [.layout, .play, .next, .transitions])
        status.zoomDetails?.cinematic = false
        for context in [2, 0, 1] {
            source.updateContext(context)
            source.updateStatus(status)
            source.updateMontage(playing: false, transitions: true)
            #expect(!source.nsToolbar.items.contains { $0 === cinema })
            #expect(source.nsToolbar.items.contains { $0.itemIdentifier.rawValue == "viewer.smartModes" })
        }
        status.zoomDetails?.cinematic = true
        source.updateStatus(status)
        #expect(source.nsToolbar.items.contains { $0 === cinema })
        #expect(cinema.subitems.first?.label == "Play")
    }

    @Test func quickTuningIsRetainedAndResetsToProfile() throws {
        _ = NSApplication.shared
        let controller = MontageQuickTuningPanel()
        var edits = [MontageTuning]()
        controller.onChange = { edits.append($0) }
        controller.update(.init())
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func slider(_ key: String) throws -> NSSlider {
            try #require(descendants(controller.view).first { $0.identifier?.rawValue == "montage.tuning." + key } as? NSSlider)
        }
        let speed = try slider("speed"), dwell = try slider("dwell"), zoom = try slider("zoom")
        #expect(speed.minValue == 0.5 && speed.maxValue == 2 && speed.doubleValue == 1)
        #expect(dwell.minValue == 0.5 && dwell.maxValue == 3 && dwell.doubleValue == 1)
        #expect(zoom.minValue == 0.6 && zoom.maxValue == 2 && zoom.doubleValue == 1)
        for (control, value) in [(speed, 1.5), (dwell, 2.0), (zoom, 0.8)] {
            control.doubleValue = value
            #expect(NSApp.sendAction(try #require(control.action), to: control.target, from: control))
        }
        #expect(edits.last == MontageTuning(speed: 1.5, dwell: 2.0, zoom: 0.8))
        #expect(edits.count == 3)
        controller.update(.init(speed: 1.7, dwell: 2.1, zoom: 1.2))
        #expect(try slider("speed") === speed)
        #expect(speed.doubleValue == 1.7 && dwell.doubleValue == 2.1 && zoom.doubleValue == 1.2)
        let reset = try #require(descendants(controller.view).first { $0.identifier?.rawValue == "montage.tuning.reset" } as? NSButton)
        reset.performClick(nil)
        #expect(edits.count == 4 && edits.last == MontageTuning())
        #expect(speed.doubleValue == 1 && dwell.doubleValue == 1 && zoom.doubleValue == 1)
        #expect(!reset.isEnabled)
    }

    @Test func quickTuningToolbarItemFollowsSmartAndCinemaWorkflow() throws {
        _ = NSApplication.shared
        let source = ViewerToolbarController(actions: .init(back: {}, step: { _ in }, zoom: { _ in },
            colour: { _ in }, setValue: { _, _ in }, stats: {}, strip: {}, info: {}, smartZoom: {}, montage: { _ in }))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.toolbar = source.nsToolbar
        let item = try #require(source.nsToolbar.items.first { $0.itemIdentifier.rawValue == "viewer.quickTuning" })
        var status = ImageStatus()
        status.photo = URL(fileURLWithPath: "/Demo/photo.jpg")
        status.zoomDetails = .init(mode: .off, profile: "Vision", group: "Subject", scale: 1, keepingZoom: false)
        source.updateStatus(status, zoomMode: .fit)
        #expect(item.isHidden)
        status.zoomDetails?.mode = .frame
        source.updateStatus(status, zoomMode: .fit)
        #expect(!item.isHidden)
        status.zoomDetails?.cinematic = true
        source.updateStatus(status, zoomMode: .fit)
        #expect(!item.isHidden)
        #expect(source.nsToolbar.items.contains { $0 === item })
        status.zoomDetails?.mode = .off
        source.updateStatus(status, zoomMode: .fit)
        #expect(item.isHidden)
    }

    @Test func independentCollagePopoverEditsLayoutWithoutChoosingZoomMode() throws {
        _ = NSApplication.shared
        let page = MontageCollagePopover()
        var options = MontageOptions()
        var regenerated = 0
        page.onChange = { options = $0 }
        page.onRegenerate = { regenerated += 1 }
        page.update(options, available: true)

        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func control(_ id: String) -> NSView? { descendants(page.view).first { $0.identifier?.rawValue == id } }
        let count = try #require(control("montage.panels") as? NSSegmentedControl)
        #expect(count.selectedSegment == 1)
        count.selectedSegment = 3
        count.sendAction(count.action, to: count.target)
        #expect(options.panels == 3)
        let keep = try #require(control("montage.keepLayout") as? NSButton)
        keep.state = .on
        keep.sendAction(keep.action, to: keep.target)
        #expect(options.keepLayout == true)
        let flip = try #require(control("montage.flipped") as? NSButton)
        flip.state = .on
        flip.sendAction(flip.action, to: flip.target)
        #expect(options.panels == 3 && options.flipped)
        let softness = try #require(control("montage.softness"))
        let slider = try #require(descendants(softness).compactMap { $0 as? NSSlider }.first)
        slider.doubleValue = 72
        slider.sendAction(slider.action, to: slider.target)
        #expect(options.softness == 72)
        let pose = try #require(control("montage.pose") as? NSButton)
        let context = try #require(control("montage.context") as? NSButton)
        pose.state = .off
        pose.sendAction(pose.action, to: pose.target)
        context.state = .off
        context.sendAction(context.action, to: context.target)
        #expect(!options.pose && !options.context)

        let regenerate = try #require(control("montage.regenerate") as? NSButton)
        regenerate.performClick(nil)
        #expect(regenerated == 1)
        options.panels = 5
        page.update(options, available: true)
        #expect(control("montage.panels") === count && count.selectedSegment == 5)
    }

    @Test func collageToolbarAccessStaysAvailableInEveryPhotoWorkflow() throws {
        _ = NSApplication.shared
        var workflows = [ViewerStatusAction]()
        let source = ViewerToolbarController(actions: .init(back: {}, step: { _ in }, zoom: { _ in },
            colour: { _ in }, setValue: { _, _ in }, stats: {}, strip: {}, info: {}, smartZoom: {},
            statusAction: { workflows.append($0) }, montage: { _ in }))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.toolbar = source.nsToolbar
        let collage = try #require(source.nsToolbar.items.first { $0.itemIdentifier.rawValue == "viewer.collage" })
        let reroll = try #require(source.nsToolbar.items.first { $0.itemIdentifier.rawValue == "viewer.layout" })
        #expect(collage !== reroll)
        #expect(collage.menuFormRepresentation?.title == "Collage…")

        var status = ImageStatus()
        status.photo = URL(fileURLWithPath: "/Demo/photo.jpg")
        status.zoomDetails = .init(mode: .off, profile: "Vision", group: "Subject", scale: 1, keepingZoom: false)
        for workflow in [ZoomWorkflow.manual, .smart, .cinema] {
            status.zoomDetails?.mode = workflow == .manual ? .off : .frame
            status.zoomDetails?.cinematic = workflow == .cinema
            source.updateStatus(status, zoomMode: .fit)
            source.updateCollage(MontageOptions(), available: true)
            #expect(collage.isEnabled && !collage.isHidden)
            #expect(source.nsToolbar.items.contains { $0 === collage })
        }
        #expect(workflows.isEmpty)
    }

    @Test func comparisonMenuKeepsActionsWhileUpdatingTheSelectedFilename() throws {
        _ = NSApplication.shared
        var first: String?
        let controller = ViewerToolbarController(actions: .init(back: {}, step: { _ in }, zoom: { _ in },
            colour: { _ in }, setValue: { _, _ in }, stats: {}, strip: {}, info: {}, smartZoom: {},
            comparisonChoices: { (first, true, first != nil) }))
        let item = try #require(controller.toolbar(controller.nsToolbar,
            itemForItemIdentifier: .init("viewer.comparison"), willBeInsertedIntoToolbar: true) as? NSMenuToolbarItem)
        let menu = try #require(item.menu)
        controller.menuNeedsUpdate(menu)
        let compare = try #require(menu.items.first)
        let select = try #require(menu.items.last)
        #expect(!compare.isEnabled)
        #expect(select.target === controller && select.action != nil)
        first = "Landscape.jpg"
        controller.menuNeedsUpdate(menu)
        #expect(menu.items.first === compare && compare.isEnabled)
        #expect(compare.title == "Compare with “Landscape.jpg”")
        #expect(compare.target === controller && compare.action != nil)
    }

    @Test func changingZoomModeKeepsTheNativeStatusAndBackItems() throws {
        _ = NSApplication.shared
        let source = ViewerToolbarController(actions: .init(back: {}, step: { _ in }, zoom: { _ in },
            colour: { _ in }, setValue: { _, _ in }, stats: {}, strip: {}, info: {}, smartZoom: {}))
        let host = WindowToolbarController()
        source.onZoomModesChange = { [weak source] old, new in
            guard let source else { return }
            host.replaceItem(old, with: new, source: source.nsToolbar)
        }
        host.show(source.nsToolbar)
        let back = try #require(host.toolbar.items.first { $0.itemIdentifier.rawValue == "viewer.back" })
        let statusItem = try #require(host.toolbar.items.first { $0.itemIdentifier.rawValue == "viewer.status" })
        let originalOrder = host.toolbar.itemIdentifiers
        var status = ImageStatus()
        status.photo = URL(fileURLWithPath: "/Demo/photo.jpg")
        status.zoomDetails = .init(mode: .frame, profile: "balanced", group: "Subject", scale: 1, keepingZoom: false)

        for mode in SmartZoomMode.allCases {
            status.zoomDetails?.mode = mode
            source.updateStatus(status, zoomMode: .fit)
            let expected = originalOrder.map { identifier in
                mode != .off && identifier.rawValue == "viewer.zoomModes" ? .init("viewer.smartModes") : identifier
            }
            #expect(host.toolbar.itemIdentifiers == expected)
            #expect(host.toolbar.items.contains { $0 === statusItem })
            #expect(host.toolbar.items.contains { $0 === back })
        }

        host.show(NSToolbar(identifier: "workflow-test.home"))
        status.zoomDetails?.mode = .off
        source.updateStatus(status, zoomMode: .fit)
        #expect(host.toolbar.items.isEmpty)
        host.show(source.nsToolbar)
        #expect(host.toolbar.itemIdentifiers == originalOrder)
        #expect(host.toolbar.items.contains { $0 === statusItem })
    }

    @Test func switchingSourcesKeepsSharedControlsAndReplacesDistinctItemsWithTheSameIdentifier() {
        _ = NSApplication.shared
        let shared = NSToolbarItem(itemIdentifier: .init("test.shared"))
        let old = NSToolbarItem(itemIdentifier: .init("test.mode"))
        let new = NSToolbarItem(itemIdentifier: old.itemIdentifier)
        let viewer = TestToolbarSource(order: [old.itemIdentifier, .flexibleSpace, shared.itemIdentifier],
                                       items: [old, shared])
        let browser = TestToolbarSource(order: [.flexibleSpace, new.itemIdentifier, .flexibleSpace, shared.itemIdentifier],
                                        items: [new, shared])
        let host = WindowToolbarController()
        host.show(viewer.toolbar)
        let removals = ToolbarRemovals()
        NotificationCenter.default.addObserver(removals, selector: #selector(ToolbarRemovals.removed(_:)),
                                               name: NSToolbar.didRemoveItemNotification, object: host.toolbar)
        defer { NotificationCenter.default.removeObserver(removals) }

        for (source, expected) in [(browser, new), (viewer, old)] {
            let spacers = host.toolbar.items.filter { $0.itemIdentifier == .flexibleSpace }
            host.show(source.toolbar)
            #expect(host.toolbar.itemIdentifiers == source.order)
            #expect(host.toolbar.items.first { $0.itemIdentifier == expected.itemIdentifier } === expected)
            #expect(host.toolbar.items.contains { item in spacers.contains { $0 === item } })
        }
        #expect(removals.items.contains { $0 === old })
        #expect(removals.items.contains { $0 === new })
        #expect(!removals.items.contains { $0 === shared })
    }
}

@MainActor private final class TestToolbarSource: NSObject, NSToolbarDelegate {
    let toolbar = NSToolbar(identifier: UUID().uuidString)
    let order: [NSToolbarItem.Identifier]
    private let items: [NSToolbarItem.Identifier: NSToolbarItem]

    init(order: [NSToolbarItem.Identifier], items: [NSToolbarItem]) {
        self.order = order
        self.items = Dictionary(uniqueKeysWithValues: items.map { ($0.itemIdentifier, $0) })
        super.init()
        toolbar.delegate = self
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { order }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { order }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? { items[identifier] }
}

@MainActor private final class ToolbarRemovals: NSObject {
    private(set) var items: [NSToolbarItem] = []

    @objc func removed(_ notification: Notification) {
        if let item = notification.userInfo?[NSToolbarUserInfoKey.itemKey.rawValue] as? NSToolbarItem {
            items.append(item)
        }
    }
}

extension ViewerToolbarWorkflowTests {
    @Test func wowPrioritySurvivesEditorAndProfileRoundTrip() throws {
        _ = NSApplication.shared
        var settings = ContextSettings()
        settings.mode = 2
        settings.artifactLimit = .strict
        var applied:ContextSettings?
        let editor = DirectorEditor(settings,keys:[],chain:[],review:nil) { applied = $0 }
        editor.priority.selectItem(withTitle:"Wow")
        editor.priority.sendAction(editor.priority.action,to:editor.priority.target)
        #expect(applied == nil)
        editor.commitDraft()
        let saved = try #require(applied)
        let encoded = try JSONEncoder().encode(saved)
        let restored = try JSONDecoder().decode(ContextSettings.self,from:encoded)
        #expect(restored.activeDirection?.profile == .wow)
        #expect(restored.artifactLimit == .strict)
        #expect(settings.inheritedDirection.profile == .inherited)
    }

    @Test func directorOverviewRespectsDetailAndMixWithoutCommittingOnCancel() {
        _ = NSApplication.shared
        var settings = ContextSettings()
        settings.mode = 2
        settings.direction = .init(enabled:true,depth:40,profile:.wow)
        var applied = false
        let editor = DirectorEditor(settings,keys:["ball"],chain:[],review:nil) { _ in applied = true }
        #expect(editor.priority.titleOfSelectedItem == "Wow")
        #expect(!editor.mix.isEnabled && !editor.nativeRate.isEnabled)
        editor.detail.integerValue = 41
        editor.detail.sendAction(editor.detail.action,to:editor.detail.target)
        #expect(editor.mix.isEnabled && editor.nativeRate.isEnabled)
        editor.mix.selectItem(at:0)
        editor.mix.sendAction(editor.mix.action,to:editor.mix.target)
        #expect(!editor.accent.isEnabled && !editor.nativeRate.isEnabled)
        editor.cancel()
        #expect(!applied)
    }

    @Test func directionDraftIsLocalAndRetainsIndependentWeights() throws {
        _ = NSApplication.shared
        var settings = ContextSettings()
        settings.mode = 1
        var options = settings.inheritedDirection
        options.apply(.init(weights:["ball":120]),window:false,both:false)
        options.apply(.init(weights:["ball":60]),window:true,both:false)
        settings.direction = options
        var applied:ContextSettings?
        let editor = DirectorEditor(settings,keys:["ball"],chain:[],review:nil) { applied = $0 }
        #expect(editor.section.selectedSegment == 0)
        #expect(!editor.motion.isHiddenOrHasHiddenAncestor)
        #expect(!editor.section.isEnabled(forSegment:3))
        editor.closeRate.selectedSegment = 2
        editor.closeRate.sendAction(editor.closeRate.action,to:editor.closeRate.target)
        editor.nativeRate.selectedSegment = 0
        editor.nativeRate.sendAction(editor.nativeRate.action,to:editor.nativeRate.target)
        editor.motion.selectedSegment = 1
        editor.motion.sendAction(editor.motion.action,to:editor.motion.target)
        editor.pace.selectedSegment = 2
        editor.pace.sendAction(editor.pace.action,to:editor.pace.target)
        editor.qualityGuard.selectItem(withTitle:"Strict")
        editor.zoomCeiling.selectItem(withTitle:"125%")
        editor.zoomCeiling.sendAction(editor.zoomCeiling.action,to:editor.zoomCeiling.target)
        editor.detail.integerValue = 94
        editor.creativity.integerValue = 23
        editor.priority.selectItem(at:2)
        editor.detail.sendAction(editor.detail.action,to:editor.detail.target)
        #expect(applied == nil)
        editor.section.selectedSegment = 1
        editor.selectSection()
        #expect(editor.weight.integerValue == 60)
        #expect(editor.solo.titleOfSelectedItem == "Fewer")
        editor.solo.selectItem(withTitle:"Never")
        editor.update(editor.solo)
        editor.weight.integerValue = 155
        editor.update(editor.weight)
        editor.commitDraft()
        var saved = try #require(applied)
        #expect(saved.cameraMotion == .focus && saved.hold == .long)
        #expect(saved.closeRate == .more && saved.nativeRate == .off)
        #expect(saved.activeDirection?.depth == 94 && saved.activeDirection?.creativity == 23)
        #expect(saved.activeDirection?.profile == .close)
        #expect(saved.artifactLimit == .strict && saved.zoomCeiling == .modest)
        #expect(saved.activeDirection?.policy.soloRate("ball") == .never)
        #expect(saved.activeDirection?.priorities["ball"] == 155)
        saved.mode = 2
        #expect(saved.activeDirection?.policy.soloRate("ball") == .fewer)
        #expect(saved.activeDirection?.priorities["ball"] == 120)
    }

    @Test func directorControlsUseExactPercentagesAndKeepSeparatePolicies() throws {
        _ = NSApplication.shared
        let toolbar = DirectorToolbar()
        var settings = ContextSettings()
        settings.mode = 2
        var direction = settings.inheritedDirection
        direction.depth = 87
        direction.creativity = 93
        direction.apply(.init(weights:["ball":135]),window:false,both:false)
        direction.apply(.init(weights:["ball":75]),window:true,both:false)
        settings.direction = direction
        toolbar.update(settings,name:"A")
        toolbar.enable(true)
        #expect(toolbar.detail.integerValue == 87)
        #expect(toolbar.creativity.integerValue == 93)
        #expect(toolbar.profile.titleOfSelectedItem == "A")
        settings.mode = 1
        toolbar.update(settings,name:"B")
        toolbar.change = { settings.adjustDirector($0,value:$1) }
        toolbar.layout(compact:true,wide:false)
        #expect(!toolbar.editor.isHiddenOrHasHiddenAncestor)
        #expect(!toolbar.priority.isHiddenOrHasHiddenAncestor)
        #expect(toolbar.detail.isHiddenOrHasHiddenAncestor)
        toolbar.priority.selectItem(withTitle:"Wow")
        toolbar.priority.sendAction(toolbar.priority.action,to:toolbar.priority.target)
        #expect(settings.activeDirection?.profile == .wow)
        toolbar.layout(compact:false,wide:true)
        #expect(!toolbar.detail.isHiddenOrHasHiddenAncestor)
        toolbar.detail.integerValue = 46
        toolbar.detail.sendAction(toolbar.detail.action,to:toolbar.detail.target)
        toolbar.creativity.integerValue = 18
        toolbar.creativity.sendAction(toolbar.creativity.action,to:toolbar.creativity.target)
        #expect(settings.activeDirection?.depth == 46)
        #expect(settings.activeDirection?.creativity == 18)
        #expect(settings.activeDirection?.priorities["ball"] == 75)
        settings.mode = 2
        #expect(settings.activeDirection?.priorities["ball"] == 135)
        settings.mode = 0
        toolbar.update(settings,name:"B")
        #expect(toolbar.detail.numberOfTickMarks == 4)
        #expect(!toolbar.creativity.isEnabled)
        settings.adjustDirector(.detail,value:3)
        #expect(settings.detail == .study)
        settings.mode = ContextSettings.classic
        toolbar.update(settings,name:"B")
        #expect(!toolbar.detail.isEnabled)
        #expect(toolbar.profile.isEnabled)
        #expect(settings.direction?.depth == 46)
    }
}

extension ViewerToolbarWorkflowTests {
    @Test func directorSubjectOpeningCPU() throws {
        guard ProcessInfo.processInfo.environment["LOUPE_EDITOR_CPU"] == "1" else { return }
        _ = NSApplication.shared
        var settings = ContextSettings()
        settings.mode = 2
        let keys = (0..<2000).map { "Subject \($0)" }
        func cpu() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID))/1e6 }
        for round in 1...4 {
            try autoreleasepool {
                let start = cpu()
                let editor = DirectorEditor(settings,keys:keys,chain:[],review:nil) { _ in }
                let content = try #require(editor.sheet.contentView)
                content.layoutSubtreeIfNeeded()
                let opened = cpu()
                editor.section.selectedSegment = 1
                editor.selectSection()
                content.layoutSubtreeIfNeeded()
                let subjects = cpu()
                editor.section.selectedSegment = 0
                editor.selectSection()
                content.layoutSubtreeIfNeeded()
                let back = cpu()
                editor.section.selectedSegment = 1
                editor.selectSection()
                content.layoutSubtreeIfNeeded()
                let returned = cpu()
                print("DIRECTOR_CPU round=\(round) items=\(editor.topic.numberOfItems) open=\(opened-start) subjects=\(subjects-opened) return=\(returned-back)")
                #expect(editor.weights.numberOfRows == keys.count)
                editor.cancel()
            }
        }
    }
}

extension ViewerToolbarWorkflowTests {
    @Test func editorRowsSelectBeforeAndAfterMenuExpansion() {
        _ = NSApplication.shared
        var settings = ContextSettings()
        settings.mode = 2
        var calls = 0
        func subjects() -> [String] {
            calls += 1
            return ["ball","cat","dog"]
        }
        let editor = DirectorEditor(settings,keys:subjects(),chain:[],review:nil) { _ in }
        defer { editor.cancel() }
        #expect(calls == 0)
        editor.section.selectedSegment = 1
        editor.selectSection()
        #expect(calls == 1)
        #expect(editor.weights.numberOfRows == 3)
        #expect(editor.topic.numberOfItems == 1)
        editor.weights.selectRowIndexes(IndexSet(integer:2),byExtendingSelection:false)
        #expect(editor.topic.titleOfSelectedItem == "dog")
        editor.weight.integerValue = 153
        editor.update(editor.weight)
        editor.section.selectedSegment = 2
        editor.selectSection()
        #expect(editor.style.numberOfItems == 1)
        #expect(editor.weights.numberOfRows > 1)
        editor.section.selectedSegment = 1
        editor.selectSection()
        #expect(editor.weights.selectedRow == 2)
        #expect(calls == 1)
        NotificationCenter.default.post(name:NSPopUpButton.willPopUpNotification,object:editor.topic)
        #expect(editor.topic.itemTitles == ["ball","cat","dog"])
        #expect(editor.topic.indexOfSelectedItem == 2)
        editor.topic.selectItem(at:1)
        editor.update(editor.topic)
        #expect(editor.weights.selectedRow == 1)
        #expect(editor.weight.integerValue == 100)
        editor.weights.selectRowIndexes(IndexSet(integer:2),byExtendingSelection:false)
        #expect(editor.weight.integerValue == 153)
    }
}

extension ViewerToolbarWorkflowTests {
    @Test func statusContentAboveGlass() throws {
        _ = NSApplication.shared
        let view = ViewerToolbarStatusView(frame:NSRect(x:0,y:0,width:600,height:40))
        let glass = try #require(view.subviews.first { $0 is NSVisualEffectView })
        let foreground = try #require(view.subviews.last)
        #expect(foreground !== glass)
        #expect(foreground.subviews.contains { $0 is NSTextField })
        #expect(foreground.subviews.contains { $0 is NSButton })
    }
}
