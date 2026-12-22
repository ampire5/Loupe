import AppKit
import LoupeCore
import LoupeRender
import Metal

/// Private disposable-config regression driver; uses actual panel/sheet actions and independent launch phases.
@MainActor enum SmartZoomProfileBench {
    private static func descendants(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + descendants($0) } }
    private static func cpu() -> Double { var t = timespec(); clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t); return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9 }
    static func remember(_ phase: String, controller: ViewerWindowController, folderSettings: FolderSettings, folder: URL) async -> Bool {
        let preferences = Settings.detectorPreferences, session = controller.session
        guard ProcessInfo.processInfo.environment["LOUPE_DETECTOR_PREFERENCES_SUITE"] != nil else { fatalError("Use an isolated preferences suite") }
        if phase.hasPrefix("write") {
            guard let profile = Settings.shared.config.detectorSetup.modes.last else { fatalError("Configure a profile") }
            let item = NSMenuItem(); item.identifier = .init("detector-mode|" + profile.name)
            controller.chooseDetectorMode(item)
            if phase == "write-manual-pan" {
                showPanel(controller)
                guard let root = controller.window?.contentView,
                      let mode = descendants(root).first(where: { $0.identifier?.rawValue == "smartzoom.mode" }) as? NSSegmentedControl else { fatalError("Mode control missing") }
                mode.selectedSegment = 1; mode.sendAction(mode.action, to: mode.target)
                controller.viewerView.debugPerform(.toggleSmartZoom)
            } else { controller.viewerView.debugPerform(.zoomSubject) }
            folderSettings.flush(); preferences.synchronize()
            print("REMEMBER write mode=\(session.smartZoom.mode) last=\(session.smartZoom.lastEnabled)")
            return true
        }
        let manual = phase == "read-manual-pan"
        let expected = preferences.dictionary(forKey: ZoomKeys.lastProfileKey)?["detector-mode"] as? String
        let profileOK = expected != nil && session.zoomRules(session.entry!.url).detector?.name == expected
        let modeOK = session.smartZoom.mode == (manual ? .off : .frame)
            && session.smartZoom.lastEnabled == (manual ? .pan : .frame)
        var resume = true
        if manual {
            controller.viewerView.debugPerform(.toggleSmartZoom); resume = session.smartZoom.mode == .pan
            controller.viewerView.debugPerform(.toggleSmartZoom)
        }
        print("REMEMBER read profileOK=\(profileOK) modeOK=\(modeOK) resumeOK=\(resume)")
        return profileOK && modeOK && resume
    }
    private static func showPanel(_ controller: ViewerWindowController) {
        guard let item = controller.window?.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == "viewer.smartZoom" }), let action = item.action else { fatalError("Panel item missing") }
        NSApp.sendAction(action, to: item.target, from: item)
        controller.window?.contentView?.layoutSubtreeIfNeeded()
    }
    private static func click(_ title: String, in view: NSView) {
        guard let button = descendants(view).first(where: { ($0 as? NSButton)?.title == title }) as? NSButton else { fatalError("Missing action: \(title)") }
        button.performClick(nil)
    }
    private static func table(_ id: String, in view: NSView) -> NSTableView {
        guard let table = descendants(view).first(where: { $0.identifier?.rawValue == id }) as? NSTableView else { fatalError("Missing table") }; return table
    }
    private static func checkbox(_ row: Int, in table: NSTableView) {
        guard let view = table.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSButton else { fatalError("Missing category") }; view.performClick(nil)
    }
    private static func radius(_ value: String, in table: NSTableView) {
        guard let field = table.view(atColumn: 1, row: 0, makeIfNecessary: true) as? NSTextField else { fatalError("Missing radius") }
        field.stringValue = value
        field.delegate?.controlTextDidEndEditing?(Notification(name: NSControl.textDidEndEditingNotification, object: field))
    }
    static func scrub(controller: ViewerWindowController) async -> Bool {
        let view = controller.viewerView
        let session = controller.session
        guard let window = controller.window, let original = session.entry?.url else { return false }
        func foreground() async -> Bool {
            for _ in 0..<2 where !window.isKeyWindow || !window.occlusionState.contains(.visible) {
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
                window.makeFirstResponder(view)
                CATransaction.flush()
                try? await Task.sleep(for: .milliseconds(150))
            }
            guard window.isKeyWindow, window.occlusionState.contains(.visible) else {
                print("SCRUB unavailable", NSApp.isActive, window.isKeyWindow, window.occlusionState.rawValue)
                return false
            }
            return true
        }
        func mouse(_ type: NSEvent.EventType, _ x: Double, _ y: Double = 0) -> NSEvent {
            let p = view.convert(CGPoint(x: view.bounds.midX + x, y: view.bounds.midY + y), to: nil)
            return NSEvent.mouseEvent(with:type, location:p, modifierFlags:[],
                timestamp:ProcessInfo.processInfo.systemUptime, windowNumber:window.windowNumber,
                context:nil,eventNumber:1,clickCount:1,pressure:1)!
        }
        func settle() async {
            for _ in 0..<200 {
                if session.entry?.url == session.playlist?.current && !session.hasPhotoTransition { break }
                try? await Task.sleep(for: .milliseconds(20))
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        for mode in [SmartZoomMode.off, .frame] {
            session.smartZoom.select(mode)
            view.cinematicConfiguration.enabled = false
            view.montageOptions = MontageOptions(panels: 3, flow: true)
            await settle()
            print("SCRUB still",mode.rawValue,view.benchPanelRects.count,!view.montagePlaying)
            guard view.benchPanelRects.count == 3, !view.montagePlaying else { return false }
            if mode == .off { view.montageOptions.panels = 1 }
            await settle()
            guard await foreground() else { return false }
            if mode == .frame {
                let rects = view.benchPanelRects
                view.mouseDown(with:mouse(.leftMouseDown,0))
                view.mouseDragged(with:mouse(.leftMouseDragged,17))
                view.mouseUp(with:mouse(.leftMouseUp,17))
                await settle()
                print("SCRUB pan stable",rects.count,view.benchPanelRects == rects)
                guard rects.count == 3, view.benchPanelRects == rects else { return false }
                view.rightMouseDown(with:mouse(.rightMouseDown,0))
                view.rightMouseDragged(with:mouse(.rightMouseDragged,0,-35))
                view.rightMouseDragged(with:mouse(.rightMouseDragged,95,-35))
                view.rightMouseUp(with:mouse(.rightMouseUp,95,-35))
                print("SCRUB layout",view.benchPanelRects != rects)
                guard view.benchPanelRects != rects, session.playlist?.current == original else { return false }
            }
            for dx in [8.0,-15.0,20.0] {
                view.rightMouseDown(with:mouse(.rightMouseDown,0))
                view.rightMouseDragged(with:mouse(.rightMouseDragged,dx))
                view.rightMouseUp(with:mouse(.rightMouseUp,dx))
                guard session.playlist?.current == original, !session.hasPhotoTransition else { return false }
            }
            view.rightMouseDown(with:mouse(.rightMouseDown,0))
            view.rightMouseDragged(with:mouse(.rightMouseDragged,80))
            guard session.hasPhotoTransition else { return false }
            session.cancelPhotoTransition()
            view.rightMouseUp(with:mouse(.rightMouseUp,80))
            try? await Task.sleep(for:.milliseconds(60))
            await settle()
            print("SCRUB interrupted",mode.rawValue,session.playlist?.current == original)
            guard session.playlist?.current == original else { return false }
            for step in [1.0, -1.0] {
                let before = session.entry?.url
                for commit in [false,true] {
                    guard await foreground() else { return false }
                    view.rightMouseDown(with:mouse(.rightMouseDown,0))
                    view.rightMouseDragged(with:mouse(.rightMouseDragged,150*step))
                    try? await Task.sleep(for:.milliseconds(750))
                    let held = session.hasPhotoTransition
                    if !held { print("SCRUB lost", NSApp.isActive, window.isKeyWindow, window.occlusionState.rawValue) }
                    view.rightMouseDragged(with:mouse(.rightMouseDragged,50*step))
                    let distance = (commit ? 420.0 : 50.0)*step
                    view.rightMouseDragged(with:mouse(.rightMouseDragged,distance))
                    view.rightMouseUp(with:mouse(.rightMouseUp,distance))
                    await settle()
                    print("SCRUB",mode.rawValue,step,commit,held,session.entry?.url != before,session.hasPhotoTransition)
                    guard held, !session.hasPhotoTransition, (session.entry?.url != before) == commit else { return false }
                }
            }
        }
        view.cinematicConfiguration.enabled = true
        view.montageOptions.panels = 2
        await settle()
        print("SCRUB cinema",view.montagePlaying)
        guard view.montagePlaying else { return false }
        #if DEBUG
        view.photoTransitionReduceMotionForBench = true
        view.rightMouseDown(with:mouse(.rightMouseDown,0))
        view.rightMouseDragged(with:mouse(.rightMouseDragged,60))
        guard !session.hasPhotoTransition, session.playlist?.current == original else { return false }
        view.rightMouseUp(with:mouse(.rightMouseUp,60))
        guard !view.montagePlaying else { return false }
        view.photoTransitionReduceMotionForBench = nil
        #endif
        view.montageOptions = MontageOptions(panels:1,flow:false)
        await settle()
        guard await foreground(), !view.usesMontage else { return false }
        view.rightMouseDown(with:mouse(.rightMouseDown,0))
        view.rightMouseDragged(with:mouse(.rightMouseDragged,150))
        guard view.usesMontage, !view.montagePlaying, !session.hasPhotoTransition,
              session.playlist?.current == original else { return false }
        view.rightMouseDragged(with:mouse(.rightMouseDragged,-60))
        guard !session.hasPhotoTransition, session.playlist?.current == original else { return false }
        view.rightMouseUp(with:mouse(.rightMouseUp,-60))
        await settle()
        guard view.usesMontage && view.montagePlaying else { return false }
        view.cinematicConfiguration.enabled = false
        view.sessionDidChange()
        await settle()
        print("SCRUB single exit",!view.usesMontage,!view.montagePlaying,view.benchPanelRects.count)
        guard !view.usesMontage, !view.montagePlaying, view.benchPanelRects.isEmpty else { return false }
        view.montageOptions.panels = 3
        await settle()
        return session.entry?.url == original && !view.montagePlaying && view.benchPanelRects.count == 3
    }

    static func montage(controller: ViewerWindowController) async -> Bool {
        let start = cpu()
        showPanel(controller)
        guard let root = controller.window?.contentView else { return false }
        func control(_ id: String) -> NSView? { descendants(root).first { $0.identifier?.rawValue == id } }
        guard let section = control("smartzoom.section") as? NSSegmentedControl,
              let count = control("montage.panels") as? NSSegmentedControl else { return false }
        print("MONTAGE open-ms", (cpu()-start)*1000)
        func select(_ item: NSSegmentedControl, _ i: Int) {
            let t = cpu()
            item.selectedSegment = i
            item.sendAction(item.action, to: item.target)
            root.layoutSubtreeIfNeeded()
            print("MONTAGE", item === section ? "page" : "count", i, (cpu()-t)*1000)
        }
        func memory(_ phase: String) async {
            try? await Task.sleep(for: .milliseconds(450))
            print("MEMORY", phase, ProcessMemory.footprint(), MetalContext.shared.device.currentAllocatedSize)
        }
        await memory("base")
        select(section, 3)
        guard let pose = control("montage.pose") as? NSButton else { return false }
        pose.state = .off
        pose.sendAction(pose.action, to: pose.target)
        select(count, 2)
        await memory("two")
        select(count, 5)
        await memory("five")
        pose.state = .on
        pose.sendAction(pose.action, to: pose.target)
        await memory("pose")
        for _ in 0..<3 {
            select(section, 3)
            for i in [2, 3, 5, 0] { select(count, i) }
            select(section, 4)
            select(section, 0)
            try? await Task.sleep(for: .milliseconds(200))
        }
        let view = controller.viewerView
        view.nextMontage()
        try? await Task.sleep(for: .milliseconds(600))
        guard view.montagePlaying else { return false }
        view.toggleMontagePlayback()
        print("MONTAGE paused", !view.montagePlaying)
        await memory("paused")
        if ProcessInfo.processInfo.environment["LOUPE_BENCH_MONTAGE_SOAK"] == "1" {
            for round in 1...4 {
                for _ in 0..<15 {
                    view.nextMontage()
                    try? await Task.sleep(for:.milliseconds(240))
                    guard view.montagePlaying else { return false }
                    view.toggleMontagePlayback()
                }
                await memory("round-\(round)")
            }
            try? await Task.sleep(for:.seconds(3))
            await memory("rest")
        }
        select(section, 3)
        select(count, 1)
        await memory("single")
        return !view.montagePlaying && count === control("montage.panels")
    }

    static func editor(controller: ViewerWindowController) async -> Bool {
        controller.viewerView.debugPerform(.manualZoom)
        showPanel(controller)
        guard let parent = controller.window, let root = parent.contentView else { fatalError("No window") }
        var start = cpu(); click("New profile…", in: root)
        guard let sheet = parent.attachedSheet, let body = sheet.contentView else { fatalError("Editor sheet missing") }
        body.layoutSubtreeIfNeeded(); print("PROFILE new-mainCPUms=\((cpu() - start) * 1000)")
        if let bitmap = body.bitmapImageRepForCachingDisplay(in: body.bounds) {
            body.cacheDisplay(in: body.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "/tmp/loupe-profile-editor.png"))
        }
        guard let name = descendants(body).first(where: { $0.identifier?.rawValue == "profile.name" }) as? NSTextField else { fatalError("Name missing") }
        if let form = descendants(body).first(where: { $0 is NSScrollView }) as? NSScrollView, let document = form.documentView {
            print("PROFILE form=\(form.frame) doc=\(document.frame) clip=\(form.contentView.bounds) flipped=\(document.isFlipped) name=\(name.convert(name.bounds, to: document))")
        }
        name.stringValue = "bench-custom"
        let categories = table("profile.categories", in: body)
        checkbox(0, in: categories); radius("175", in: categories); click("Add", in: body)
        click("Create profile", in: body)
        await wait { parent.attachedSheet == nil }
        let initial = Settings.shared.config.detectorSetup.modes.first { $0.name == "bench-custom" }
        let created = initial?.chain.count == 1 && initial?.composition.circleRadii.values.contains(1.75) == true
            && controller.session.smartZoom.mode == .off
        print("PROFILE created-and-selected ok=\(created)")
        // A floating slot may have hidden while the sheet owned the window.
        showPanel(controller)
        start = cpu(); click("Edit profile…", in: root)
        guard let edit = parent.attachedSheet?.contentView else { fatalError("Edit sheet missing") }
        edit.layoutSubtreeIfNeeded(); print("PROFILE edit-mainCPUms=\((cpu() - start) * 1000)")
        let types = table("profile.categories", in: edit)
        let visionRow = Settings.shared.config.detectorSetup.kinds.count
        checkbox(visionRow, in: types); click("Add", in: edit)
        let rules = table("profile.rules", in: edit)
        rules.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false); click("↑", in: edit)
        radius("150", in: types); click("Save profile", in: edit)
        await wait { parent.attachedSheet == nil }
        let saved = Settings.shared.config.detectorSetup.modes.first { $0.name == "bench-custom" }
        let edited = saved?.chain.first == .face && saved?.chain.count == 2 && saved?.composition.circleRadii.values.contains(1.5) == true
        print("PROFILE edited-order-and-radius ok=\(edited)")
        // A floating slot may have hidden while the sheet owned the window.
        showPanel(controller)
        start = cpu(); click("Edit profile…", in: root)
        guard let again = parent.attachedSheet?.contentView else { fatalError("Reopen sheet missing") }
        again.layoutSubtreeIfNeeded(); print("PROFILE return-mainCPUms=\((cpu() - start) * 1000)")
        radius("125", in: table("profile.categories", in: again)); click("Cancel", in: again)
        await wait { parent.attachedSheet == nil }
        let cancelled = Settings.shared.config.detectorSetup.modes.first { $0.name == "bench-custom" } == saved
        print("PROFILE cancel-keeps-profile ok=\(cancelled)")
        showPanel(controller)
        let panel = controller.makeSmartZoomPanel()
        panel.setVisible(true)
        defer { panel.setVisible(false) }
        let defaults = Settings.shared.config.cinematicStyle
        let nextStyle: CinematicStyle = defaults == .explore ? .subtle : .explore
        guard let style = descendants(panel.view).first(where: { $0.identifier?.rawValue == "cinematic-style" }) as? NSSegmentedControl,
              let save = descendants(panel.view).first(where: { $0.identifier?.rawValue == "smartzoom.save-camera" }) as? NSButton,
              let index = CinematicStyle.allCases.firstIndex(of: nextStyle) else { return false }
        style.selectedSegment = index
        style.sendAction(style.action, to: style.target)
        let preview = controller.viewerView.cinematicConfiguration.style == nextStyle
            && Settings.shared.config.cinematicStyle == defaults
        panel.revertCamera?()
        let reverted = controller.viewerView.cinematicConfiguration.style == defaults
        style.selectedSegment = index
        style.sendAction(style.action, to: style.target)
        save.performClick(nil)
        await wait {
            Settings.shared.config.detectorSetup.mode("bench-custom")?.camera["cinematic-style"] == nextStyle.rawValue
        }
        panel.chooseProfile?("Vision")
        let inherited = controller.viewerView.cinematicConfiguration.style == defaults
        panel.chooseProfile?("bench-custom")
        let restored = controller.viewerView.cinematicConfiguration.style == nextStyle
        print("PROFILE camera preview=\(preview) reverted=\(reverted) inherited=\(inherited) restored=\(restored)")
        return created && edited && cancelled && preview && reverted && inherited && restored
    }
    private static func wait(_ condition: () -> Bool) async {
        for _ in 0..<1500 { if condition() { return }; try? await Task.sleep(for: .milliseconds(10)) }
        fatalError("Profile benchmark action did not complete")
    }
}
