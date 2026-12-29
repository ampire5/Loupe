#if DEBUG
import AppKit
import MouseContract
import MouseClient
import LoupeCore
import LoupeRender
import os
import QuartzCore

/// Real AppKit input and actual drawable outcomes, with the same renderer and history receipts as the ordinary viewer.
@MainActor enum PhotoTransitionBench {
    private static let option = "--photo-transition-bench"
    static var wantsRun: Bool { CommandLine.arguments.contains(option) }

    static func run() async -> Never {
        let arguments = CommandLine.arguments.drop(while: { $0 != option }).dropFirst()
        let files = arguments.filter { !$0.hasPrefix("--") }.map { URL(fileURLWithPath: $0).standardizedFileURL }
        do {
            try require(files.count >= 3, "pass JPEG, JXL and alpha PNG fixtures, plus any same-profile fixtures")
            if arguments.contains("--decode-settle") {
                try await SequenceLab.measureDecodes(files)
                exit(0)
            }
            try await exercise(files, sixK: arguments.contains("--six-k"))
            print("photo transition bench passed")
            exit(0)
        } catch {
            fputs("photo transition bench failed: \(error)\n", stderr)
            exit(1)
        }
    }

    private struct Sample: Sendable {
        let frame: RenderLoop.PhotoBenchFrame
        let outcome: PhotoTransitionPresentation.Outcome
        var time: Double? {
            if case .presented(let at) = outcome { return at }
            return nil
        }
    }

    private struct Failure: Error, CustomStringConvertible { let description: String }

    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(description: message) }
    }

    private static func wait(_ message: String, until: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(12)
        while !until() {
            try require(ContinuousClock.now < deadline, message)
            try await Task.sleep(for: .milliseconds(3))
        }
    }

    private static func value(_ sample: [Double], at fraction: Double) -> String {
        guard !sample.isEmpty else { return "—" }
        return String(format: "%.2f", sample.sorted()[Int(ceil(Double(sample.count) * fraction)) - 1])
    }

    private static func exercise(_ files: [URL], sixK: Bool) async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        Settings.shared.reloadInBackground()
        await Settings.shared.waitForFileWork()
        let reader = FileReader(threads: 1)
        let audit = CommandLine.arguments.contains("--context-audit")
        var limits = CacheLimits(config:Config())
        if audit {
            limits.memory = 5 << 30
            limits.files = 40
            limits.previews = 20
            if CommandLine.arguments.contains("--small-cache") {
                limits.memory = 512 << 20
                limits.files = 4
                limits.previews = 2
            }
        }
        let cache = ImageCache(loader: MetalPyramidLoader(), reader: reader, limits:limits)
        let listed = audit && CommandLine.arguments.contains("--listed-colour")
        let thumbs = ThumbnailStore(directory:nil,reader:reader,thumbSize:320,limitBytes:0,
                                    cachedBytes:{ await cache.cachedBytes($0,stamp:$1) })
        if listed {
            await thumbs.setOnThumbnail { url in
                Task { @MainActor in NotificationCenter.default.post(name:.thumbnailChanged,object:url) }
            }
        }
        let folders = FolderSettings(database: nil)
        Settings.shared.folderSettings = folders
        let controller = ViewerWindowController(cache: cache, thumbnails: thumbs, thumbnailsReady: nil,
            positions: FolderPositions(database: nil), folderSettings: folders, recent: nil)
        guard let window = controller.window else { throw Failure(description: "viewer window") }
        let view = controller.viewerView, session = controller.session
        defer { window.close() }
        if CommandLine.arguments.contains("--context-fullscreen") {
            window.makeKeyAndOrderFront(nil)
            app.activate(ignoringOtherApps:true)
            session.setActivity(active:true,visible:true,lastActive:1)
            session.openSource(files,current:files[0])
            try await wait("initial image") { session.entry?.pyramid?.finestResidentLevel != nil }
            window.toggleFullScreen(nil)
            try await wait("6K fullscreen") {
                window.styleMask.contains(.fullScreen) && window.frame == window.screen?.frame &&
                session.transform.viewSize == CGSize(width:6144,height:3456)
            }
            view.photoTransitionReduceMotionForBench = false
            view.photoTransitionConfiguration = .init(style:.dissolve,durationMS:450)
            view.montageOptions.panels = 0
            for mode in [1,2] {
                var settings = ContextSettings(mode:mode,width:0,detail:.study)
                settings.direction = .init(enabled:true,depth:100,creativity:90)
                view.configureContext(settings,remember:false)
                guard let canvas = view.subviews.compactMap({ $0 as? SequenceLab }).first else {
                    throw Failure(description:"context not installed")
                }
                canvas.pause()
                for i in 0..<min(5,files.count) {
                    if i > 0 { canvas.step(1,manual:true) }
                    try await wait("context ready") { canvas.auditReady && canvas.auditFrame != nil }
                    try require(canvas.auditPending == 0,"early submission")
                    print("READY",mode,i,canvas.auditFrame?.panels.count ?? 0,session.transform.viewSize)
                    fflush(nil)
                    try await Task.sleep(for:.milliseconds(1550))
                }
            }
            return
        }
        if audit {
            // Offscreen replay measures readiness for submission. Presentation
            // and wheel latency are measured separately in a visible window.
            window.setContentSize(NSSize(width:3072,height:1728))
            window.contentView?.layoutSubtreeIfNeeded()
            session.resizeViewport(to:CGSize(width:6144,height:3456))
            session.setActivity(active:true,visible:true,lastActive:1)
            if listed {
                session.open(files[0])
                try await wait("stamped folder") {
                    session.playlist?.files == files && session.playlist?.stamps.count == files.count
                }
            } else { session.openSource(files,current:files[0]) }
            try await wait("playlist") { session.playlist?.current == files[0] }
            if CommandLine.arguments.contains("--director-steps") {
                view.montageOptions.panels = 0
                let burst = CommandLine.arguments.contains("--director-burst")
                for mode in burst ? [2] : [1,2] {
                    if session.playlist?.index != 0 { session.go(by:-(session.playlist?.index ?? 0)) }
                    var settings = ContextSettings(mode:mode,width:0,detail:.study)
                    settings.direction = .init(enabled:true,depth:100,creativity:90)
                    view.configureContext(settings,remember:false)
                    guard let canvas = view.subviews.compactMap({ $0 as? SequenceLab }).first else {
                        throw Failure(description:"no canvas")
                    }
                    canvas.pause()
                    if burst {
                        for delta in [1,1,1,-1,1] { canvas.step(delta) }
                        try await wait("deferred steps") { canvas.auditReady && canvas.auditFrame != nil }
                        try require(view.contextReport?.step == 4,"net three steps must reach step four")
                        print("BURST",view.contextReport?.step ?? -1)
                        for _ in 0..<3 { canvas.step(1) }
                        try await wait("three steps while staging") { canvas.auditReady && canvas.auditFrame != nil }
                        try require(view.contextReport?.step == 7,"rapid steps must reach step seven")
                        print("STAGING",view.contextReport?.step ?? -1)
                        continue
                    }
                    let pace = Int(ProcessInfo.processInfo.environment["LOUPE_STEP_MS"] ?? "") ?? 60
                    let count = Int(ProcessInfo.processInfo.environment["LOUPE_STEP_COUNT"] ?? "") ?? 120
                    for i in 0..<max(1,count) {
                        let start = CACurrentMediaTime()
                        if i > 0 { canvas.step(1) }
                        do { try await wait("step ready") { canvas.auditReady && canvas.auditFrame != nil } }
                        catch { throw Failure(description:canvas.auditStepState) }
                        let report = view.contextReport
                        print("MB",ProcessMemory.footprint() >> 20,MetalContext.shared.device.currentAllocatedSize >> 20)
                        print("STEP",mode,i,session.playlist?.index ?? -1,report?.step ?? -1,
                              Int((CACurrentMediaTime()-start)*1000),report?.numbers ?? [],
                              canvas.auditFrame?.panels.map { tile in
                                  [tile.rect,tile.source].flatMap { [$0.minX,$0.minY,$0.width,$0.height] }
                                      .map { Int(($0*1000).rounded()) }
                              } ?? [])
                        fflush(nil)
                        if canvas.auditAtEnd && (mode == 2 || session.playlist?.index == files.count-1) { break }
                        try await Task.sleep(for:.milliseconds(max(0,pace)))
                    }
                }
                return
            }
            for i in [0,1,2,1,0] {
                if let current = session.playlist?.index, current != i { session.go(by:i-current) }
                let start = CACurrentMediaTime()
                try await wait("single") { session.entry?.url == files[i] && session.entry?.pyramid?.finestResidentLevel != nil }
                print("audit single",i,"ms",Int((CACurrentMediaTime()-start)*1000),"level",session.entry?.pyramid?.finestResidentLevel ?? -1)
                try await Task.sleep(for:.milliseconds(240))
            }
            view.montageOptions.panels = 2
            view.configureContext(.init(mode:1,width:5,detail:.quick))
            guard let canvas = view.subviews.compactMap({ $0 as? SequenceLab }).first else {
                throw Failure(description:"no canvas")
            }
            if CommandLine.arguments.contains("--manual-scroll") {
                view.photoTransitionReduceMotionForBench = false
                view.photoTransitionConfiguration = .init(style:.dissolve,durationMS:240)
                for mode in [1,2] {
                    view.configureContext(.init(mode:mode,width:5,detail:.quick))
                    guard let current = view.subviews.compactMap({ $0 as? SequenceLab }).first else { throw Failure(description:"canvas") }
                    try await wait("initial frame") { current.auditReady }
                    let initial = view.auditContextGeneration
                    for delta in [1,-1,1,-1] {
                        current.step(delta,manual:true)
                        try await wait("wheel frame") { current.auditReady }
                        try await Task.sleep(for:.milliseconds(35))
                        guard let i = view.contextReport?.leadIndex, files.indices.contains(i) else {
                            throw Failure(description:"missing displayed lead")
                        }
                        let (status,position) = controller.auditLeadStatus
                        try require(status.photo == files[i] && status.index == i && position == status.value(.position),
                                    "lead status mismatch at \(i): \(position)")
                    }
                    let wheel = view.auditContextGeneration
                    for delta in [60.0,300,-300,-60] {
                        current.travel(delta,began:true)
                        try await wait("trackpad frame") { current.auditReady }
                    }
                    print("manual transitions",mode,initial &- wheel,wheel &- view.auditContextGeneration,current.playing)
                    try require(initial != wheel && wheel == view.auditContextGeneration && !current.playing,"incorrect wheel or continuous gesture transition")
                }
                return
            }
            var settled = [Int:Int]()
            var misses = 0
            for i in [0,1,2,1,0] {
                if session.playlist?.index != i { canvas.step(i > (session.playlist?.index ?? 0) ? 1 : -1) }
                try await wait("missing pair") { canvas.auditReady && view.contextReport?.numbers.first == i+1 }
                let start = CACurrentMediaTime()
                canvas.setZoom(.actual(1))
                let initialFrame = canvas.auditFrame
                let first = canvas.displayedLeadWidth
                let cold = canvas.auditPending > 0
                try await wait("pair did not settle") { canvas.auditPending == 0 }
                let settledMS = Int((CACurrentMediaTime()-start)*1000)
                try require(canvas.auditFrame == initialFrame,"quality completion changed an existing page")
                if CommandLine.arguments.contains("--context-paced"), let image = session.entry?.pyramid, image.finestResidentLevel == 0 {
                    let dim = image.grid.imageSize
                    let targets = (0..<8).map { CGRect(x:0.10+Double($0)*0.08,y:0.30,width:0.15,height:0.25) }
                    let t = CACurrentMediaTime()
                    let losses = await NativeDetail.shared.losses(image,native:CGSize(width:dim.width,height:dim.height),targets:targets)
                    print("native probe",losses?.count ?? 0,Int((CACurrentMediaTime()-t)*1000))
                }
                print("audit pair",i,"initial",first,"final",canvas.displayedLeadWidth,
                      "ms",settledMS,"MiB",canvas.auditRetained >> 20)
                if let before = settled[i], first < before || cold { misses += 1 }
                settled[i] = canvas.displayedLeadWidth
            }
            if CommandLine.arguments.contains("--panel-colour") {
                var profile = ColorSettings.off
                profile.autoColor = true
                profile.vibrance = true
                session.setColor(profile,reach:1)
                let visible = Set((view.contextReport?.numbers ?? []).map { files[$0-1] })
                try require(visible.count >= 2,"missing colour pair")
                try await wait("visible cubes") { Set(view.auditCorrectedURLs) == visible }
                try require(visible.allSatisfy { session.colorStatus(for:$0) != .analysing },"panel analysis")
                session.setColor(.off,reach:1)
                try await wait("fading out") { view.auditCorrectedURLs.isEmpty }
                print("panel colour passed",visible.count)
                view.photoTransitionReduceMotionForBench = false
                view.photoTransitionConfiguration = .init(style:.dissolve,durationMS:240)
            }
            let study = CommandLine.arguments.contains("--context-study")
            if study { view.montageOptions.panels = 0 }
            for mode in [1,2] {
                view.configureContext(.init(mode:mode,width:study ? 0 : 11,detail:study ? .study : .quick))
                guard let active = view.subviews.compactMap({ $0 as? SequenceLab }).first else { throw Failure(description:"canvas") }
                try await wait("ready") { active.auditReady }
                var ready = 0
                for step in 1...min(7,files.count-1) {
                    let generation = view.auditContextGeneration
                    let before = view.contextReport?.step
                    let slow = CommandLine.arguments.contains("--context-paced")
                    if slow { try await Task.sleep(for:.milliseconds(960)) }
                    let startCPU = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                    active.step(1)
                    let cpu = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)-startCPU)/1e6
                    let frame = active.auditReady ? active.auditFrame : nil
                    if study { print("study CPU ms",mode,step,cpu,active.auditReady) }
                    if slow { print("at cut",mode,step,active.auditReady,active.auditPending,active.auditNative) }
                    try await Task.sleep(for:.milliseconds(240))
                    if study, let frame {
                        try require(active.auditFrame == frame,"refinement changed a Study frame")
                    }
                    if mode == 2, CommandLine.arguments.contains("--panel-colour"), before != view.contextReport?.step {
                        try require(generation != view.auditContextGeneration,"Story transition missing")
                    }
                    if active.auditReady && active.auditPending == 0 { ready += 1 }
                    print("audit cadence",mode,step,active.auditReady,active.auditPending,active.auditRetained >> 20)
                }
                if ready == 0 { misses += 1 }
                try await Task.sleep(for:.milliseconds(600))
            }
            if CommandLine.arguments.contains("--event-map") {
                guard let story = view.subviews.compactMap({ $0 as? SequenceLab }).first,
                      let lead = story.displayedURL, let prior = view.eventIndex.snapshot else {
                    throw Failure(description:"missing event map")
                }
                let builds = view.eventIndex.builds
                view.setPhotoContext(1)
                try await wait("Window lost the Story lead") { session.playlist?.current == lead && view.contextReport != nil }
                view.setPhotoContext(2)
                try await wait("Story lost the Window lead") {
                    view.subviews.compactMap({ $0 as? SequenceLab }).first?.displayedURL == lead
                }
                try require(view.eventIndex.builds == builds && view.eventIndex.snapshot?.offsets == prior.offsets,"map mismatch")
                view.playBestMoments()
                try await wait("Best Moments did not open") { view.contextReport?.replay == true }
                let count = view.contextReport?.total ?? 0
                try require(count > 0 && count <= 11 && view.contextReport?.step == 1,"bad highlights")
                guard let recap = view.subviews.compactMap({ $0 as? SequenceLab }).first else { throw Failure(description:"no replay") }
                recap.step(-1)
                try await wait("lost main story") { view.contextReport?.replay == false }
                recap.step(1)
                try await wait("lost replay on reversal") { view.contextReport?.replay == true }
                let last = recap.displayedURL
                view.setPhotoContext(0)
                try require(session.playlist?.current == last,"Single lost replay lead")
                try require(view.eventIndex.builds == builds,"mode switch reindexed the set")
                print("events, mode switches and replay passed",count)
                if !MissionWorkspace.usesReleaseProfile, CommandLine.arguments.contains("--panel-colour") {
                    view.setPhotoContext(1)
                    defer { view.setPhotoContext(0) }
                    view.playBestMoments()
                    try await wait("one-off replay") { view.contextReport?.replay == true }
                    let other = ViewerWindowController(cache:cache,thumbnails:thumbs,thumbnailsReady:nil,
                        positions:FolderPositions(database:nil),folderSettings:folders,recent:nil)
                    guard let next = other.window else { throw Failure(description:"second window") }
                    defer { next.close() }
                    next.setContentSize(NSSize(width:1000,height:700))
                    next.contentView?.layoutSubtreeIfNeeded()
                    other.session.resizeViewport(to:CGSize(width:1000,height:700))
                    other.session.setActivity(active:true,visible:true,lastActive:2)
                    other.session.openSource(files,current:files[0])
                    try await wait("remember Window after replay") {
                        other.viewerView.contextSettings.mode == 1 && other.viewerView.contextReport != nil
                    }
                    try require(!other.viewerView.cameraPlaying,"restored playback")
                    print("paused context restore passed")
                }
            }
            try require(misses == 0,"warm reversal or cadence failure count \(misses)")
            return
        }
        if CommandLine.arguments.contains("--director-toolbar") {
            window.setContentSize(NSSize(width:1440,height:850))
            window.makeKeyAndOrderFront(nil)
            controller.benchViewerPresentation(fullScreen:false,pinned:true)
            window.contentView?.layoutSubtreeIfNeeded()
            CATransaction.flush()
            session.setActivity(active:true,visible:true,lastActive:1)
            session.openSource(files,current:files[0])
            try await wait("toolbar photo") { session.entry != nil }
            var settings = view.contextSettings
            settings.mode = 2
            settings.direction = .init(enabled:true,depth:88,creativity:92)
            view.configureContext(settings,remember:false)
            guard let bar = window.toolbar else { throw Failure(description:"no toolbar") }
            bar.isVisible = true
            for w in [1440,850,1200] {
                window.setContentSize(NSSize(width:w,height:850))
                try await Task.sleep(for:.milliseconds(300))
                guard let item = bar.items.first(where:{$0.itemIdentifier.rawValue == "viewer.detail"}),let root = item.view else { throw Failure(description:"no director toolbar") }
                print("director width",w,root.frame,bar.visibleItems?.contains(item) == true)
                func find(_ root:NSView,_ key:String)->NSView? {
                    if root.identifier?.rawValue == "context.toolbar."+key { return root }
                    for v in root.subviews { if let hit = find(v,key) { return hit } }
                    return nil
                }
                guard let button = find(root,"editor") as? NSButton,
                      let priority = find(root,"priority") as? NSPopUpButton else { throw Failure(description:"director shortcuts missing") }
                try require(bar.visibleItems?.contains(item) == true && !button.isHiddenOrHasHiddenAncestor,"director hidden")
                priority.selectItem(withTitle:"Wow")
                priority.sendAction(priority.action,to:priority.target)
                try require(view.contextSettings.activeDirection?.profile == .wow,"priority lost")
                priority.selectItem(at:0)
                priority.sendAction(priority.action,to:priority.target)
                if w == 850 {
                    if let rep = root.bitmapImageRepForCachingDisplay(in:root.bounds) {
                        root.cacheDisplay(in:root.bounds,to:rep)
                        try rep.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:".build/director-row-850.png"))
                    }
                    button.performClick(nil)
                    try await wait("compact sheet") { window.attachedSheet != nil }
                    if let sheet = window.attachedSheet { window.endSheet(sheet) }
                    try await Task.sleep(for:.milliseconds(300))
                    continue
                }
                guard let detail = find(root,"detail") as? NSSlider, let creativity = find(root,"creativity") as? NSSlider,
                      let menu = find(root,"profile") as? NSPopUpButton else {
                    throw Failure(description:"incomplete toolbar")
                }
                print("director frames",detail.frame,creativity.frame,menu.frame,button.frame)
                try require(detail.frame.height >= 18 && creativity.frame.height >= 18 &&
                            bar.visibleItems?.contains(item) == true,"toolbar size and visibility")
                if let rep = root.bitmapImageRepForCachingDisplay(in:root.bounds) {
                    root.cacheDisplay(in:root.bounds,to:rep)
                    try rep.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:".build/director-row-\(w).png"))
                }
                for round in 1...3 {
                    let t = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                    detail.integerValue = 80+round
                    detail.sendAction(detail.action,to:detail.target)
                    let mid = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                    creativity.integerValue = 90+round
                    creativity.sendAction(creativity.action,to:creativity.target)
                    print("director controls ms",round,Double(mid-t)/1e6,Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)-mid)/1e6)
                    try require(view.contextSettings.activeDirection?.depth == 80+round && view.contextSettings.activeDirection?.creativity == 90+round,"toolbar lost value")
                }
                if w == 1440 {
                    button.performClick(nil)
                    try await wait("profile sheet") { window.attachedSheet != nil }
                    if let sheet = window.attachedSheet { window.endSheet(sheet) }
                    try await Task.sleep(for:.milliseconds(300))
                }
            }
            return
        }
        if CommandLine.arguments.contains("--context-sidebar") {
            session.openSource(files, current: files[0])
            view.setPhotoContext(1)
            if CommandLine.arguments.contains("--direction-controls") {
                var initial = view.contextSettings
                initial.direction = .init(enabled:false)
                view.configureContext(initial,remember:false)
            }
            let panel = controller.makeSmartZoomPanel()
            panel.contextViewer = view
            panel.changeContext = { [weak view] in view?.configureContext($0) }
            let host = NSWindow(contentRect: NSRect(x: 50, y: 50, width: 340, height: 780),
                                styleMask: [.titled], backing: .buffered, defer: false)
            host.isReleasedWhenClosed = false
            host.appearance = NSAppearance(named: .darkAqua)
            host.contentView = panel.view
            host.orderFront(nil)
            panel.setVisible(true)
            defer { panel.setVisible(false); host.close() }
            func find(_ root: NSView, _ name: String) -> NSView? {
                if root.identifier?.rawValue == name { return root }
                for child in root.subviews {
                    if let hit = find(child, name) { return hit }
                }
                return nil
            }
            guard let tabs = find(panel.view, "smartzoom.section") as? NSSegmentedControl else {
                throw Failure(description: "missing section tabs")
            }
            func measure(_ control: NSControl) -> Double {
                let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                control.sendAction(control.action, to: control.target)
                panel.view.layoutSubtreeIfNeeded()
                return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)-start)/1e6
            }
            panel.view.layoutSubtreeIfNeeded()
            for round in 1...3 {
                tabs.selectedSegment = 3
                let enter = measure(tabs)
                guard let depth = find(panel.view,"context.detail") as? NSSlider, !depth.isHiddenOrHasHiddenAncestor else {
                    throw Failure(description: "missing context detail")
                }
                depth.integerValue = round == 2 ? 0 : 2
                let adjust = measure(depth)
                try require((view.contextSettings.activeDirection?.depth ?? view.contextSettings.detail.rawValue) == depth.integerValue, "depth change")
                guard let shape = find(panel.view,"context.two-panels") as? NSPopUpButton else {
                    throw Failure(description:"missing static shape selector")
                }
                let choice: ContextSettings.Shape = round == 1 ? .rounded : round == 2 ? .diagonal : .automatic
                let priorTransition = view.photoTransitionConfiguration
                shape.selectItem(withTitle:choice.rawValue)
                let shapeCPU = measure(shape)
                try require(view.contextSettings.shape == choice && view.photoTransitionConfiguration == priorTransition,
                            "static shape must not change transition")
                print("shape CPU ms",round,shapeCPU)
                for name in ["mix","focus","close-ups","extreme","hold"] {
                    guard let menu = find(panel.view,"context."+name) as? NSPopUpButton else {
                        throw Failure(description:"missing editor menu "+name)
                    }
                    guard menu.isEnabled else { continue }
                    menu.selectItem(at:round == 1 ? 2 : 1)
                    let cost = measure(menu)
                    let settings = view.contextSettings
                    let current = ["close-ups":settings.closeRate.rawValue,"extreme":settings.nativeRate.rawValue,
                                   "mix":settings.mix.rawValue,"focus":settings.accent.rawValue,"hold":settings.hold.rawValue]
                    try require(menu.titleOfSelectedItem == current[name], "editor setting "+name)
                    print("editor CPU ms",round,name,cost)
                }
                try require(find(panel.view,"context.director-effects") == nil,"obsolete director control")
                if CommandLine.arguments.contains("--direction-controls") {
                    guard let director = find(panel.view,"context.director") as? NSPopUpButton,
                          let creativity = find(panel.view,"context.creativity") as? NSSlider else {
                        throw Failure(description:"missing direction controls")
                    }
                    director.selectItem(withTitle:"Directed")
                    let enable = measure(director)
                    depth.integerValue = 61+round
                    let change = measure(depth)
                    creativity.integerValue = 91-round
                    let mix = measure(creativity)
                    let options = view.contextSettings.activeDirection
                    try require(options?.depth == 61+round && options?.creativity == 91-round,"independent controls")
                    guard let edit = find(panel.view,"context.policy") as? NSButton else { throw Failure(description:"missing policy") }
                    let open = measure(edit)
                    guard let editor = panel.directorEditor else { throw Failure(description:"missing editor") }
                    editor.sheet.contentView?.layoutSubtreeIfNeeded()
                    if round == 1, let root = editor.sheet.contentView,
                       let rep = root.bitmapImageRepForCachingDisplay(in:root.bounds) {
                        root.cacheDisplay(in:root.bounds,to:rep)
                        try rep.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:".build/director-subjects.png"))
                    }
                    try require(editor.detail.integerValue == 61+round && editor.creativity.integerValue == 91-round,"draft values")
                    editor.detail.integerValue = 100
                    _ = measure(editor.detail)
                    try require(view.contextSettings.activeDirection?.depth == 61+round,"draft isolated")
                    editor.section.selectedSegment = 1
                    _ = measure(editor.section)
                    editor.weight.integerValue = 130+round
                    let priority = measure(editor.weight)
                    try require(editor.weightLabel.stringValue == "\(130+round)%","subject preview")
                    editor.section.selectedSegment = 2
                    let switchCost = measure(editor.section)
                    editor.sheet.contentView?.layoutSubtreeIfNeeded()
                    try require(editor.topic.isHiddenOrHasHiddenAncestor && !editor.style.isHiddenOrHasHiddenAncestor,"editor section")
                    editor.strength.integerValue = 150
                    let adjust = measure(editor.strength)
                    try require(editor.strengthLabel.stringValue == "150%","style preview")
                    editor.section.selectedSegment = 0
                    let cameraCost = measure(editor.section)
                    editor.sheet.contentView?.layoutSubtreeIfNeeded()
                    try require(!editor.motion.isHiddenOrHasHiddenAncestor && editor.motion.selectedSegment == 2,"camera controls")
                    editor.motion.selectedSegment = 1
                    print("camera CPU ms",round,cameraCost,measure(editor.motion))
                    editor.cancel()
                    try await wait("close policy") { panel.directorEditor == nil }
                    print("policy CPU ms",round,open,switchCost,adjust)
                    director.selectItem(withTitle:"Editorial")
                    print("direction CPU ms",round,enable,change,mix,priority,measure(director))
                } else if round == 1, let rep = panel.view.bitmapImageRepForCachingDisplay(in: panel.view.bounds) {
                    panel.view.cacheDisplay(in: panel.view.bounds, to: rep)
                    try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: ".build/sidebar.png"))
                }
                tabs.selectedSegment = 0
                print("sidebar CPU ms", round, "collage", enter, "detail", adjust, "camera", measure(tabs))
            }
            return
        }
        let scale = window.backingScaleFactor
        let contentSize = sixK ? NSSize(width: 6144 / scale, height: 3456 / scale) : NSSize(width: 940, height: 660)
        window.setContentSize(contentSize)
        window.level = .floating
        window.collectionBehavior.insert(.canJoinAllSpaces)
        window.center()
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        window.contentView?.layoutSubtreeIfNeeded()
        CATransaction.flush()
        session.setActivity(active: true, visible: true, lastActive: 1)
        _ = window.makeFirstResponder(view)
        let configured = CommandLine.arguments.contains("--configured-step")
        if !configured {
            view.photoTransitionConfiguration = .init()
            view.photoTransitionReduceMotionForBench = false
        }
        let samples = OSAllocatedUnfairLock(initialState: [Sample]())
        view.setPhotoTransitionBenchPresentation { frame, outcome in
            samples.withLock {
                if $0.count == 512 { $0.removeFirst() }
                $0.append(Sample(frame: frame, outcome: outcome))
            }
        }
        let focusEpoch = OSAllocatedUnfairLock(initialState: 0)
        let notifications = NotificationCenter.default
        let resign = notifications.addObserver(forName: NSWindow.didResignKeyNotification, object: window,
                                                queue: .main) { _ in focusEpoch.withLock { $0 += 1 } }
        let occlude = notifications.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window,
                                                 queue: .main) { [weak window] _ in
            MainActor.assumeIsolated {
                if window?.occlusionState.contains(.visible) == false { focusEpoch.withLock { $0 += 1 } }
            }
        }
        defer { notifications.removeObserver(resign); notifications.removeObserver(occlude) }
        var finishes: [UInt64] = [], abandoned: [UInt64] = []
        view.onPhotoTransitionResolved = { generation, presented in
            if presented { finishes.append(generation) } else { abandoned.append(generation) }
        }
        func ensureForeground() async throws {
            func isForeground() -> Bool { app.isActive && window.isKeyWindow && window.occlusionState.contains(.visible) }
            for _ in 0..<2 where !isForeground() {
                app.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
                _ = window.makeFirstResponder(view)
                CATransaction.flush()
                try await Task.sleep(for: .milliseconds(100))
            }
            do { try await wait("window did not become visible and key", until: isForeground) }
            catch {
                throw Failure(description: "viewer window foreground: active=\(app.isActive) key=\(window.isKeyWindow)"
                    + " visible=\(window.isVisible) occlusion=\(window.occlusionState.rawValue)"
                    + " screen=\(window.screen != nil)")
            }
        }
        func visible(_ owner: URL, after time: Double = 0) -> [Sample] {
            samples.withLock { $0.filter { $0.frame.owner == owner && ($0.time ?? 0) > time } }
                .sorted { ($0.time ?? 0) < ($1.time ?? 0) }
        }
        func captured(_ owner: URL, after time: Double) -> Bool {
            visible(owner, after: time).contains { $0.frame.captured }
        }
        func style(_ style: PhotoTransitionIntent.Style, duration: Int = 300) -> Double {
            let time = CACurrentMediaTime()
            view.photoTransitionConfiguration = .init(style: style, durationMS: duration)
            return time
        }
        func key(_ direction: Int, repeatKey: Bool = false) throws -> Double {
            let time = CACurrentMediaTime()
            let glyph = direction > 0 ? "\u{F703}" : "\u{F702}"
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: glyph, charactersIgnoringModifiers: glyph, isARepeat: repeatKey,
                keyCode: direction > 0 ? 124 : 123)!
            try require(view.handleKey(event), "Left/Right must be photo step bindings in the benchmark config")
            return time
        }
        func open(_ ordered: [URL], current: URL? = nil) async throws {
            try await ensureForeground()
            let source = current ?? ordered[0]
            let alreadyVisible = session.entry?.url == source && visible(source).last?.frame.sharp == true
            let time = alreadyVisible ? 0 : CACurrentMediaTime()
            session.openSource(ordered, current: source)
            try await wait("photo source did not present") {
                session.entry?.url == source && visible(source, after: time).last?.frame.sharp == true
            }
        }
        try await ensureForeground()
        if CommandLine.arguments.contains("--director-navigation") {
            try await open(files)
            _ = style(.dissolve,duration:500)
            view.photoTransitionReduceMotionForBench = false
            view.configureContext(ContextSettings(mode:2,detail:.quick),remember:false)
            guard let canvas = view.subviews.compactMap({ $0 as? SequenceLab }).first else {
                throw Failure(description:"missing Story")
            }
            try await wait("Story did not open") { canvas.auditReady && canvas.displayedURL == files[0] }
            for (i,target) in [1,2,1,0,1,2,1,0].enumerated() {
                let direction = target > canvas.auditPosition ? 1 : -1
                let start = CACurrentMediaTime()
                if i < 4 { view.wheelStep(down:direction > 0,at:ProcessInfo.processInfo.systemUptime) }
                else { _ = try key(direction,repeatKey:i == 5) }
                try await wait("missing manual step \(i)") {
                    visible(files[target],after:start).contains {
                        $0.frame.encodedAt >= start && $0.frame.visible && $0.frame.montagePanels > 0
                    }
                }
                try require(!canvas.playing && canvas.auditPosition == target,"wrong stop or resumed playback")
                print("Director step",i,"target",target,"effect ms",canvas.stepDurationMS ?? -1,
                      "first frame ms",Int(((visible(files[target],after:start).first?.time ?? start)-start)*1000))
                try await Task.sleep(for:.milliseconds(i.isMultiple(of:2) ? 60 : 260))
            }
            for round in 1...3 {
                let start = CACurrentMediaTime()
                view.debugPerform(.toggleDirector)
                try await wait("Classic did not fit one photo") {
                    session.plainPhoto && session.transform.mode == .fit &&
                    visible(files[0],after:start).contains { $0.frame.montagePanels == 0 && $0.frame.visible }
                }
                let next = CACurrentMediaTime()
                view.performMouse(.action(.toggleDirector),steps:1,fresh:true,at:next)
                try await wait("Story did not return") {
                    !session.plainPhoto && view.contextSettings.mode == 2 &&
                    visible(files[0],after:next).contains { $0.frame.montagePanels > 0 && $0.frame.visible }
                }
                print("Director round",round,"Classic ms",Int((next-start)*1000),
                      "Story ms",Int((CACurrentMediaTime()-next)*1000))
            }
            _ = session.smartZoom.select(.frame)
            view.configureContext(.init(mode:0,detail:.detailed),remember:false)
            view.montageOptions = .init(panels:1,flow:true)
            view.cinematicConfiguration.enabled = true
            view.sessionDidChange()
            func single(_ index:Int, playing:Bool) async throws {
                try await wait("Single photo \(index), expected playback \(playing)") {
                    session.entry?.url == files[index] && !session.hasPhotoTransition &&
                    view.montageReadout(at:CACurrentMediaTime()).advancing == playing &&
                    view.cameraPlaying == playing && !view.benchPanelRects.isEmpty
                }
            }
            try await single(0,playing:true)
            view.wheelStep(down:true,at:ProcessInfo.processInfo.systemUptime)
            try await single(1,playing:true)
            let point = view.convert(CGPoint(x:view.bounds.midX,y:view.bounds.midY),to:nil)
            for type in [NSEvent.EventType.rightMouseDown,.rightMouseUp] {
                let event = NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
                    context:nil,eventNumber:1,clickCount:1,pressure:1)!
                if type == .rightMouseDown { view.rightMouseDown(with:event) }
                else { view.rightMouseUp(with:event) }
            }
            try require(!view.cameraPlaying,"Single right click did not pause")
            _ = try key(-1)
            try await single(0,playing:false)
            view.toggleMontagePlayback()
            try await single(0,playing:true)
            view.ringStep(down:true,at:ProcessInfo.processInfo.systemUptime)
            try await single(1,playing:true)
            print("Single wheel, right-click pause, arrow, resume and ring passed")
            return
        }
        if CommandLine.arguments.contains("--director-motion") {
            try await open(files)
            _ = session.smartZoom.select(.frame)
            view.photoTransitionReduceMotionForBench = false
            view.cinematicConfiguration.enabled = true
            view.montageOptions.flow = false
            for mode in [1,2] {
                view.configureContext(.init(mode:mode,detail:.detailed),remember:false)
                guard let canvas = view.subviews.compactMap({ $0 as? SequenceLab }).first else {
                    throw Failure(description:"missing director")
                }
                try await wait("ready") { canvas.auditReady }
                canvas.auditCameraSetup()
                try await wait("solo") { canvas.auditReady && canvas.auditFrame?.panels.count == 1 }
                let start = canvas.auditFrame!.panels[0].source
                canvas.resume()
                try await wait("push in") { (canvas.auditFrame?.panels.first?.source.width ?? 100) < 0.95*start.width }
                canvas.pause()
                let held = canvas.auditFrame!.panels[0].source
                canvas.refreshReport()
                try await Task.sleep(for:.milliseconds(90))
                try require(canvas.auditFrame?.panels.first?.source == held,"pause jumped")
                canvas.resume()
                try await wait("continue") { (canvas.auditFrame?.panels.first?.source.width ?? 100) < 0.95*held.width }
                canvas.pause()
                print("camera widths",mode,start.width,held.width,canvas.auditFrame!.panels[0].source.width)
            }
            return
        }
        if CommandLine.arguments.contains("--context-cinema") {
            try await open(files)
            _ = session.smartZoom.select(.frame)
            view.cinematicConfiguration.enabled = true
            view.montageOptions.panels = 0
            view.montageOptions.flow = true
            view.configureContext(.init(mode:1,width:0,detail:.detailed))
            try await wait("initial cinema composition") { view.contextReport?.numbers.first == 1 }
            guard let canvas = view.subviews.compactMap({ $0 as? SequenceLab }).first else {
                throw Failure(description:"missing context canvas")
            }
            func mouse(_ type:NSEvent.EventType,_ x:Double) -> NSEvent {
                let p = view.convert(CGPoint(x:view.bounds.midX+x,y:view.bounds.midY),to:nil)
                return NSEvent.mouseEvent(with:type,location:p,modifierFlags:[],
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
                    context:nil,eventNumber:1,clickCount:1,pressure:1)!
            }
            func rightClick() {
                view.rightMouseDown(with:mouse(.rightMouseDown,0))
                view.rightMouseUp(with:mouse(.rightMouseUp,0))
            }
            try require(view.cameraPlaying,"flow did not start")
            rightClick()
            try require(!view.cameraPlaying,"right click must pause Window")
            rightClick()
            try require(view.cameraPlaying,"right click must restart Window")
            view.rightMouseDown(with:mouse(.rightMouseDown,0))
            let initial = canvas.auditElapsed
            view.rightMouseDragged(with:mouse(.rightMouseDragged,40))
            try require(!view.cameraPlaying && canvas.auditElapsed > initial && !canvas.displayedTiles.isEmpty && view.contextReport?.step == 1,
                        "short drag must scrub within composition")
            view.rightMouseUp(with:mouse(.rightMouseUp,40))
            try require(view.cameraPlaying,"release did not resume")
            if CommandLine.arguments.contains("--click-only") {
                view.montageOptions.flow = false
                view.cinematicConfiguration.enabled = false
                view.configureContext(.init(mode:2,detail:.detailed))
                try await wait("timeline ready") { view.contextReport != nil }
                try require(!view.cameraPlaying,"timeline starts paused")
                rightClick()
                try require(view.cameraPlaying,"click starts timeline without Cinema")
                rightClick()
                try require(!view.cameraPlaying,"click pauses timeline")
                view.configureContext(.init(mode:0,detail:.detailed))
                view.cinematicConfiguration.enabled = true
                try await wait("Single ready") { view.canPreviewCinematicRoute }
                rightClick()
                try require(view.cameraPlaying,"click starts Single")
                rightClick()
                try require(!view.cameraPlaying,"click pauses Single")
                print("Single, Window and timeline clicks passed")
                return
            }
            let count = view.contextReport?.total ?? 0
            try require(count > 1,"pass a multi-step fixture")
            for step in Array(2...count)+[1] {
                do { try await wait("flow stopped before step \(step)") { view.contextReport?.step == step } }
                catch {
                    print("flow diagnostics",canvas.playing,canvas.auditElapsed,canvas.auditReady,view.contextReport?.step ?? -1,count,window.isKeyWindow,window.occlusionState.rawValue,view.montageOptions.tuning)
                    throw error
                }
                try require(view.cameraPlaying && session.playlist?.index == 0,"lost flow or anchor")
            }
            view.toggleMontagePlayback()
            try require(!view.cameraPlaying,"pause")
            view.toggleMontagePlayback()
            try require(view.cameraPlaying,"restart")
            view.rightMouseDown(with:mouse(.rightMouseDown,0))
            view.rightMouseDragged(with:mouse(.rightMouseDragged,-50))
            try await wait("backward scrub across start") { view.contextReport?.step == count }
            view.rightMouseUp(with:mouse(.rightMouseUp,-50))
            try require(view.cameraPlaying,"backward release")
            view.montageOptions.flow = false
            try require(!view.cameraPlaying,"flow disabled")
            view.toggleMontagePlayback()
            try await wait("one-shot preview did not stop") { !view.cameraPlaying }
            view.toggleMontagePlayback()
            try require(view.cameraPlaying,"replay after end")
            view.cinematicConfiguration.enabled = false
            view.configureContext(.init(mode:2,detail:.detailed))
            try await wait("story ready") { view.contextReport != nil }
            try require(!view.cameraPlaying,"story starts paused")
            rightClick()
            try require(view.cameraPlaying,"right click must play Story without Cinema")
            try await wait("story stopped after first shot") { view.contextReport?.step == 2 }
            try require(view.cameraPlaying,"story lost playback at second shot")
            rightClick()
            try require(!view.cameraPlaying,"right click must pause Story")
            rightClick()
            view.photoTransitionReduceMotionForBench = true
            try await wait("reduce motion") { !view.cameraPlaying }
            print("cinema scrub, release, loop, restart passed",count)
            return
        }
        if CommandLine.arguments.contains("--context-resolution") {
            try await open(files)
            view.configureContext(.init(mode:1,width:0,detail:.detailed))
            try await wait("initial composition") { view.contextReport?.numbers.first == 1 }
            guard let canvas = view.subviews.compactMap({ $0 as? SequenceLab }).first else {
                try require(false,"missing context canvas")
                return
            }
            try await wait("preview") { canvas.displayedLeadWidth >= 1920 }
            canvas.setZoom(.actual(1))
            let tiles = canvas.displayedTiles
            print("preview",canvas.displayedLeadWidth)
            try await wait("preview never reached source resolution") { canvas.displayedLeadWidth >= 5500 }
            print("settled",canvas.displayedLeadWidth)
            try require(canvas.displayedTiles == tiles,"refinement changed composition")
            return
        }
        if CommandLine.arguments.contains("--ring-cadence") {
            try require(!controller.effectiveConfig.trackballRingZoom, "use ring browsing")
            for device in ["keys", "ring", "uneven"] {
                try await open(files)
                view.photoTransitionReduceMotionForBench = false
                _ = style(.opticalFlowRaw, duration:600)
                _ = try key(1)
                try await Task.sleep(for:.milliseconds(900))
                _ = try key(-1)
                try await Task.sleep(for:.milliseconds(1100))
                try await ensureForeground()
                let start = CACurrentMediaTime()
                var inputs = [(Double, Double, URL)]()
                var first = [Int](), middle = [Int](), effects = [Int]()
                func sleepUntil(_ deadline: Double) async throws {
                    let delay = deadline - CACurrentMediaTime()
                    if delay > 0 { try await Task.sleep(for:.seconds(delay)) }
                }
                for i in 0..<8 {
                    try await ensureForeground()
                    let direction = i % 4 < 2 ? 1 : -1
                    let target = files[[1,2,1,0][i % 4]]
                    let slot = start + Double(i) * 0.34
                    let jitter = device == "uneven" && i % 2 == 1 ? -0.045 : 0
                    try await sleepUntil(slot + jitter)
                    let input = CACurrentMediaTime()
                    if device == "keys" {
                        _ = try key(direction)
                    } else {
                        do {
                            let event = CGEvent(scrollWheelEvent2Source:nil, units:.line, wheelCount:1,
                                                wheel1:Int32(direction), wheel2:0, wheel3:0)!
                            event.flags = []
                            event.timestamp = DispatchTime.now().uptimeNanoseconds
                            event.setIntegerValueField(.eventSourceUserData, value:NativeWheel.marker(reportsPerStep:1))
                            view.scrollWheel(with:NSEvent(cgEvent:event)!)
                        }
                    }
                    try await sleepUntil(slot + 0.28)
                    try require(session.playlist?.current == target, "cadence destination at \(device) \(i), key=\(window.isKeyWindow), index=\(session.playlist?.index ?? -1)")
                    inputs.append((slot,input,target))
                }
                try await Task.sleep(for:.milliseconds(500))
                for (i, (slot,input,target)) in inputs.enumerated() {
                    let end = i+1 < inputs.count ? inputs[i+1].1 : CACurrentMediaTime()
                    let frames = visible(target, after:input).filter { $0.frame.visible && $0.frame.encodedAt < end }
                    guard let initial = frames.first?.time else { print("missing",device,i); continue }
                    let mid = frames.first { ($0.frame.fraction ?? 1) >= 0.5 }?.time
                    first.append(Int(((initial - slot)*1000).rounded()))
                    middle.append(mid.map { Int((($0-slot)*1000).rounded()) } ?? -1)
                    effects.append(frames.filter { ($0.frame.fraction ?? 0) > 0 }.count)
                }
                print(device, "first ms", first, "mid ms", middle, "effect frames", effects)
                try require(first.count == inputs.count, "missing presentation during cadence comparison")
            }
            return
        }
        let video = CommandLine.arguments.contains("--trackball-video")
        if video || CommandLine.arguments.contains("--wheel-transitions") {
            try await open(files)
            if !video {
                view.photoTransitionReduceMotionForBench = false
                let flow = CommandLine.arguments.contains("--raw-flow")
                _ = style(flow ? .opticalFlowRaw : .dissolve, duration: 300)
                try await wait("initial transition capture") { captured(files[0], after: 0) }
            }

            let ringZoom = controller.effectiveConfig.trackballRingZoom
            func report(ring: Bool, forward: Bool, complete: Bool = true) {
                if ring {
                    let event = CGEvent(scrollWheelEvent2Source:nil, units:.line, wheelCount:1,
                                        wheel1:forward ? -1 : 1, wheel2:0, wheel3:0)!
                    event.flags = []
                    // Constructed CGEvents start at zero until posted to the system.
                    event.timestamp = DispatchTime.now().uptimeNanoseconds
                    event.setIntegerValueField(.eventSourceUserData, value: NativeWheel.marker(reportsPerStep:3) | (complete ? 0 : 0x100))
                    let scroll = NSEvent(cgEvent:event)!
                    if video && session.playlist?.current == files[1] {
                        window.sendEvent(scroll)
                    } else {
                        view.scrollWheel(with:scroll)
                        if !ringZoom && CommandLine.arguments.contains("--replay-ring") {
                            view.scrollWheel(with:scroll)
                        }
                    }
                } else {
                    controller.pointingCommand(forward ? "zoomIn" : "zoomOut")
                }
            }
            func browse(forward: Bool) {
                report(ring: !ringZoom, forward: ringZoom ? forward : !forward)
            }
            try await ensureForeground()
            if video {
                try require(PlaybackMedia.candidate(files[1]) == .video, "pass photo, video, photo")
                for forward in [true, false] {
                    try await ensureForeground()
                    browse(forward:forward)
                    try await wait("video selection") { session.playlist?.current == files[1] && session.entry == nil }
                    try await Task.sleep(for:.milliseconds(400))
                    try await ensureForeground()
                    if CommandLine.arguments.contains("--video-scrub") {
                        func move(_ x: Double) {
                            controller.trackballMotion(.init(x:x, y:0, time:CACurrentMediaTime()))
                        }
                        func position() async throws -> Double {
                            try await wait("scrub delivery") {
                                controller.benchPlayback?.hasRemotePicture == true &&
                                controller.benchPlayback?.hasPendingFrameSteps == false
                            }
                            let result = OSAllocatedUnfairLock(initialState: -2.0)
                            controller.benchPlayback?.readPresentedTime { time in result.withLock { $0 = time } }
                            try await wait("presented time") { result.withLock { $0 >= 0 } }
                            return result.withLock { $0 }
                        }
                        if forward {
                            controller.pointingCommand("cinema")
                            try await wait("playing video") { controller.benchPlayback?.hasRemotePicture == true }
                            try await Task.sleep(for:.milliseconds(350))
                        }
                        try await ensureForeground()
                        for _ in 0..<100 { move(9.6) }
                        let later = try await position()
                        for _ in 0..<50 { move(-9.6) }
                        let earlier = try await position()
                        try require(later > 0.85 && abs(later-earlier-0.5) < 0.1, "incorrect video scrub travel")
                        print("ball scrub seconds", later, earlier)
                        try await ensureForeground()
                    } else if forward {
                        controller.pointingCommand("cinema")
                        try require(controller.benchPlayback?.playbackRequested == true, "Cinema did not request playback")
                        if CommandLine.arguments.contains("--video-provider") {
                            try await wait("provider picture") { controller.benchPlayback?.hasRemotePicture == true }
                            for (index, playing) in [true, false, true].enumerated() {
                                try await Task.sleep(for:.milliseconds(250))
                                let result = OSAllocatedUnfairLock(initialState: "")
                                controller.benchPlayback?.readPlaybackStatus { text in result.withLock { $0 = text } }
                                try await wait("provider status") { !result.withLock { $0.isEmpty } }
                                try require(result.withLock { $0.contains("playing=\(playing)") }, "unexpected playback state")
                                print("provider playing", playing)
                                if index < 2 {
                                    try await ensureForeground()
                                    controller.pointingCommand("cinema")
                                }
                            }
                        }
                    }
                    browse(forward:forward)
                    let target = files[forward ? 2 : 0]
                    try await wait("trackball could not leave video") { session.entry?.url == target }
                    try require(controller.benchPlayback?.playbackRequested == false, "player retained after navigation")
                    print("video navigation", forward, ringZoom ? "roller" : "ring", "passed")
                    try await Task.sleep(for:.milliseconds(400))
                }
                return
            }
            for (step, index) in [(1,1),(-1,0)] {
                try await ensureForeground()
                let input = CACurrentMediaTime()
                browse(forward: step > 0)
                try await wait("single photo destination") { session.entry?.url == files[index] }
                try await Task.sleep(for:.milliseconds(500))
                let count = visible(files[index],after:input).filter { ($0.frame.fraction ?? 0) > 0 && $0.frame.visible }.count
                print("single transition",step,count)
                try require(count > 0, "missing single photo transition")
            }
            try await ensureForeground()
            if !ringZoom {
                // No display refresh or decoder callback can run between these reports.
                for _ in 0..<2 {
                    report(ring:true, forward:false, complete:false)
                    try require(session.playlist?.current == files[0], "partial ring step moved")
                }
                report(ring:true, forward:false)
                try require(session.playlist?.current == files[1], "complete ring step dropped")
                browse(forward:false)
                try require(session.playlist?.current == files[0], "ring reversal dropped")
                browse(forward:true)
                browse(forward:true)
                try require(session.playlist?.current == files[2], "ring burst lost a step")
                browse(forward:false)
                browse(forward:false)
                try require(session.playlist?.current == files[0], "ring burst did not reverse")
                try await Task.sleep(for:.milliseconds(500))
                try require(session.playlist?.current == files[0] && session.entry?.url == files[0], "late ring step")
                print("ring burst and reversal passed")
                try await ensureForeground()
            }
            let initialScale = session.transform.scale
            let expectedMark = ZoomStops.scales(of: controller.effectiveConfig.zoomStops, for: session.transform)
                .first { $0.scale > initialScale * 1.000001 }
            for _ in 0..<4 { report(ring: ringZoom, forward: true) }
            try await wait("trackball zoom in") { session.transform.scale > initialScale }
            try await Task.sleep(for:.milliseconds(150))
            let enlarged = session.transform.scale
            let travel = 4 * controller.effectiveConfig.trackballZoomSpeed / 52
            if view.zoomStopMode == .fixed, let expectedMark, expectedMark.scale <= initialScale * pow(2, travel) {
                try require(abs(enlarged - expectedMark.scale) < 1e-8, "trackball passed a fixed zoom stop")
            }
            try await ensureForeground()
            for _ in 0..<4 { report(ring: ringZoom, forward: false) }
            try await wait("trackball zoom out") { session.transform.scale < enlarged }
            try await Task.sleep(for:.milliseconds(150))
            try require(session.entry?.url == files[0], "zoom changed photo")
            print("trackball zoom", ringZoom ? "ring" : "right roller", initialScale, enlarged, session.transform.scale)
            for mode in [1,2] {
                view.configureContext(.init(mode:mode,width:5,detail:.quick),remember:false)
                try await wait("initial context") { view.contextReport?.numbers.first == 1 }
                try await Task.sleep(for:.milliseconds(500))
                try await ensureForeground()
                let before = view.auditContextGeneration
                let wheel = CGEvent(scrollWheelEvent2Source:nil,units:.line,wheelCount:1,
                                    wheel1:-1,wheel2:0,wheel3:0)!
                wheel.flags = []
                let input = CACurrentMediaTime()
                view.scrollWheel(with:NSEvent(cgEvent:wheel)!)
                try await wait("wheel destination") { view.contextReport?.numbers.first == 2 }
                try await Task.sleep(for:.milliseconds(450))
                try require(view.auditContextGeneration != before, "wheel cut without transition in mode \(mode)")
                let count = visible(files[1],after:input).filter { ($0.frame.fraction ?? 0) > 0 && $0.frame.visible }.count
                print("wheel transition",mode,count)
                try require(count > 0, "missing intermediate frames")
                try require(!view.cameraPlaying, "wheel started playback")
                try await ensureForeground()
                let reverse = CACurrentMediaTime()
                browse(forward: false)
                try await wait("trackball destination") { view.contextReport?.numbers.first == 1 }
                try await Task.sleep(for:.milliseconds(450))
                let back = visible(files[0],after:reverse).filter { ($0.frame.fraction ?? 0) > 0 && $0.frame.visible }.count
                print("trackball transition",mode,back)
                try require(back > 0 && !view.cameraPlaying, "trackball cut or started playback")
                if !ringZoom {
                    try await ensureForeground()
                    browse(forward:true)
                    browse(forward:false)
                    try await Task.sleep(for:.milliseconds(550))
                    try require(view.contextReport?.numbers.first == 1, "late context step after reversal")
                }
                view.configureContext(.init(mode:0),remember:false)
            }
            return
        }
        if CommandLine.arguments.contains("--wheel-latency") {
            try require(files.count >= 8, "pass eight local images")
            _ = style(.dissolve, duration:180)
            try await open(files)
            let wide = CommandLine.arguments.contains("--wide-window")
            for mode in (wide ? [1] : [0,1,2]) {
                var shown = [Int:[MontageTile]]()
                if mode > 0 {
                    view.configureContext(.init(mode:mode,width:wide ? 11 : 5,detail:.quick))
                    try await wait("initial composition") { view.contextReport?.numbers.first == 1 }
                }
                try await Task.sleep(for:.milliseconds(400))
                var times = [Double]()
                for index in Array(1...7) + Array((0...6).reversed()) {
                    let wheel = CGEvent(scrollWheelEvent2Source:nil,units:.line,wheelCount:1,
                        wheel1:times.count < 7 ? -1 : 1,wheel2:0,wheel3:0)!
                    wheel.flags = []
                    let event = NSEvent(cgEvent:wheel)!
                    let start = CACurrentMediaTime()
                    let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                    view.scrollWheel(with:event)
                    let cost = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)-cpu)/1e6
                    func receipt() -> Double? {
                        visible(files[index],after:start).first {
                            $0.frame.visible && $0.frame.encodedAt >= start &&
                            (mode == 0 ? $0.frame.montagePanels == 0 : $0.frame.montagePanels > 0)
                        }?.time
                    }
                    try await wait("wheel mode \(mode) missing \(index)") { receipt() != nil }
                    let ms = (receipt()!-start)*1000
                    times.append(ms)
                    if mode == 1, let canvas = view.subviews.compactMap({ $0 as? SequenceLab }).first {
                        let tiles = canvas.displayedTiles
                        if let prior = shown[index] { try require(tiles == prior,"different composition on reverse at \(index)") }
                        shown[index] = tiles
                        print("tiles",index,tiles.count)
                    }
                    print("wheel",mode,index,"ms",ms,"CPU",cost)
                    try await Task.sleep(for:.milliseconds(240))
                }
                let ordered = times.sorted()
                if wide { try require(shown.values.contains { $0.count == 8 },"missing eight-cell recap") }
                print("wheel median",mode,(ordered[6]+ordered[7])/2,"max",ordered.last!)
            }
            return
        }
        if CommandLine.arguments.contains("--context-check") {
            try require(files.count >= 5, "pass five local images")
            _ = style(.dissolve, duration:180)
            try await open(files)
            func checkCellZoom() throws {
                let size = session.transform.viewSize
                let point = CGPoint(x:size.width*0.25,y:size.height*0.5)
                guard let canvas = view.subviews.compactMap({ $0 as? SequenceLab }).first else {
                    try require(false,"missing context canvas")
                    return
                }
                func begin() -> MontageZoomGesture? {
                    canvas.beginZoom(at:point,stops:[.percent(100),.fitWidth,.fitHeight],
                                     mode:.adaptive,breakaway:0.04,timestamp:1)
                }
                guard var gesture = begin() else { try require(false,"missing zoom cell"); return }
                try require(gesture.marks.contains { $0.scale == 1 },"native stop missing")
                let target = abs(gesture.startScale-1) < 0.01 ? 1.5 : 1.0
                let initial = canvas.auditFrame
                try require(canvas.applyZoomScale(&gesture,scale:target),"cell zoom rejected")
                let moved = canvas.auditFrame
                try require(initial?.layoutMask == moved?.layoutMask &&
                            initial?.panels.map(\.rect) == moved?.panels.map(\.rect),"manual zoom changed geometry")
                try require(initial?.panels.filter { $0.rect != gesture.panel } ==
                            moved?.panels.filter { $0.rect != gesture.panel },"manual zoom changed another source")
                try require(abs((begin()?.startScale ?? 0)-target) < 1e-8,"cell scale drift")
                try require(canvas.applyZoomScale(&gesture,scale:gesture.startScale),"cell zoom return failed")
            }
            func presented(_ index: Int, _ panels: Int, after time: Double) async throws {
                try await wait("missing context frame at index \(index), expected \(panels) panels") {
                    visible(files[index],after:time).contains {
                        $0.frame.encodedAt >= time && $0.frame.visible && $0.frame.montagePanels == panels
                    }
                }
            }
            for round in 1...3 {
                func cpu() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID))/1e6 }
                var time = CACurrentMediaTime()
                var start = cpu()
                view.setPhotoContext(1)
                let windowCPU = cpu()-start
                try await presented(0,3,after:time)
                let firstMS = (CACurrentMediaTime()-time)*1000
                view.contextDebug = true
                try require(view.contextReport?.numbers == [1,2,3] && view.contextReport?.panels.filter({ $0.contains("   #") }).count == 3,
                            "wrong grid numbers or missing shot details")
                view.contextDebug = false
                try checkCellZoom()
                time = try key(1)
                try await presented(0,2,after:time)
                try require(session.playlist?.current == files[0],"premature grid step")
                guard let canvas = view.subviews.compactMap({ $0 as? SequenceLab }).first else {
                    throw Failure(description:"missing overlay canvas")
                }
                func mouse(_ type:NSEvent.EventType,_ dy:CGFloat) -> NSEvent {
                    let point = view.convert(CGPoint(x:view.bounds.midX,y:view.bounds.midY+dy),to:nil)
                    return NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],
                        timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
                        context:nil,eventNumber:1,clickCount:1,pressure:1)!
                }
                let stable = canvas.auditOverlayDrag {
                    view.rightMouseDown(with:mouse(.rightMouseDown,0))
                    view.rightMouseDragged(with:mouse(.rightMouseDragged,55))
                    view.rightMouseUp(with:mouse(.rightMouseUp,55))
                }
                try require(stable,"right drag changed overlay shape, neighbor or aspect")
                time = try key(1)
                try await presented(1,3,after:time)
                time = try key(-1)
                try await presented(0,2,after:time)
                time = CACurrentMediaTime()
                start = cpu()
                view.setPhotoContext(2)
                let compilationCPU = cpu()-start
                try await presented(0,1,after:time)
                try checkCellZoom()
                let wheel = CGEvent(scrollWheelEvent2Source:nil,units:.line,wheelCount:1,wheel1:-1,wheel2:0,wheel3:0)!
                wheel.flags = []
                time = CACurrentMediaTime()
                view.scrollWheel(with:NSEvent(cgEvent:wheel)!)
                try await presented(1,2,after:time)
                try require(session.playlist?.current == files[0],"compilation moved grid")
                try require(view.contextReport?.numbers == [2,1],"compilation numbers")
                time = try key(1)
                try await presented(2,3,after:time)
                var settings = view.contextSettings
                settings.detail = .quick
                view.configureContext(settings)
                try await wait("detail change lost compilation lead") {
                    view.contextReport?.step == 3 && view.contextReport?.numbers == [3]
                }
                settings.detail = .balanced
                view.configureContext(settings)
                time = CACurrentMediaTime()
                view.setPhotoContext(0)
                try await wait("Single did not follow Story") { session.playlist?.index == 2 && session.entry?.url == files[2] }
                try require(view.contextReport == nil, "stale context report in Single")
                let options = view.montageOptions
                let zoomMode = session.smartZoom.mode
                view.setPhotoContext(ContextSettings.classic,remember:false)
                try require(!view.usesMontage && view.contextReport == nil && !view.cameraPlaying &&
                            !view.montageReadout(at:CACurrentMediaTime()).visible, "Classic retained montage controls")
                try require(view.montageOptions == options && session.smartZoom.mode == zoomMode,
                            "Classic overwrote collage preferences or zoom mode")
                view.setPhotoContext(0,remember:false)
                time = CACurrentMediaTime()
                session.go(by:-2)
                try await presented(0,0,after:time)
                print("context round",round,"window CPU ms",windowCPU,"compilation CPU ms",compilationCPU,"window presentation ms",firstMS)
            }
            return
        }
        if configured {
            let config = view.photoTransitionConfiguration
            try require(!view.cinematicConfiguration.enabled && config.style != .instant && config.durationMS > 0,
                        "expected an on-disk transition with Cinematic Motion disabled")
            view.setFrameStatsEnabled(true)
            try await open(Array(files.prefix(2)))
            if CommandLine.arguments.contains("--transition-defaults") {
                let env = ProcessInfo.processInfo.environment
                try require(env["LOUPE_CONFIG_DIR"]?.isEmpty == false && env["LOUPE_GRAIN_PREFERENCES_SUITE"]?.isEmpty == false,
                            "use an isolated configuration and preferences suite")
                let folder = files[0].deletingLastPathComponent()
                func pressY(shift: Bool) throws {
                    let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? .shift : [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                        characters: shift ? "Y" : "y", charactersIgnoringModifiers: shift ? "Y" : "y",
                        isARepeat: false, keyCode: 16)!
                    try require(view.handleKey(event), "transition binding")
                }
                folders.setEffectMode("photo-transition", "dreamy", remembering: nil, for: folder)
                folders.set("photo-transition-debounce", "95", for: folder)
                folders.set("photo-transition-resume", "315", for: folder)
                folders.set("photo-flow-warp", "65", for: folder)
                try await wait("folder effect") { view.photoTransitionConfiguration.style == .dreamy }
                for enabled in [false, true] {
                    try pressY(shift: false)
                    try await wait("toggle") { view.photoTransitionConfiguration.style == (enabled ? .dreamy : .instant) }
                    let expected = controller.effectiveConfig
                    try require(Settings.shared.config.photoTransition != expected.photoTransition, "toggle changed defaults")
                    try pressY(shift: true)
                    await Settings.shared.waitForFileWork()
                    let saved = await Task.detached { Config.load(from: Config.fileURL).0 }.value
                    for key in Config.transitionFolderKeys {
                        try require(saved.text(forKey: key) == expected.text(forKey: key), "default mismatch " + key)
                    }
                    try require(Settings.effectPreferences.string(forKey: Settings.transitionMemory) == "dreamy", "lost effect")
                }
                print("transition keys and defaults passed")
                return
            }
            let size = session.transform.viewSize
            print("configured", config.style, config.durationMS, "camera off", size)
            try await wait("no configured outgoing frame") { captured(files[0], after: 0) }
            if CommandLine.arguments.contains("--paused-step") {
                try await Task.sleep(for: .seconds(1))
                try await ensureForeground()
            }
            func step(_ direction: Int) throws -> Double {
                guard CommandLine.arguments.contains("--wheel-step") else { return try key(direction) }
                guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .line,
                                      wheelCount: 1, wheel1: Int32(-direction), wheel2: 0, wheel3: 0) else {
                    throw Failure(description: "missing wheel event")
                }
                cg.flags = []
                guard let event = NSEvent(cgEvent: cg) else { throw Failure(description: "missing AppKit wheel") }
                let input = CACurrentMediaTime()
                view.scrollWheel(with: event)
                return input
            }
            if CommandLine.arguments.contains("--collage-check") {
                let changed = CACurrentMediaTime()
                _ = session.smartZoom.select(.frame)
                view.montageOptions = .init(panels:3)
                view.sessionDidChange()
                try await wait("collage outgoing frame did not present") { captured(files[0],after:changed) }
                for index in 0..<6 {
                    try await Task.sleep(for:.seconds(1.2))
                    try await ensureForeground()
                    let target = files[1-index%2], source = files[index%2]
                    let outgoingRects = view.benchPanelRects
                    try require(outgoingRects.count > 1, "missing outgoing collage at index \(index)")
                    let input = try step(index.isMultiple(of:2) ? 1 : -1)
                    try require(session.entry?.url == source && session.playlist?.current == target,
                                "step did not enter the waiting phase at index \(index)")
                    try require(view.benchPanelRects == outgoingRects,
                                "outgoing collage reset while awaiting replacement at index \(index)")
                    try await wait("collage transition did not finish") {
                        visible(target,after:input).contains { $0.frame.visible && $0.frame.fraction == nil }
                    }
                    try require(!visible(source,after:input).contains { $0.frame.visible && $0.frame.montagePanels < 2 },
                                "outgoing photo flashed without its collage at index \(index)")
                    let presented = visible(target,after:input)
                    guard let firstEffect = presented.firstIndex(where:{ ($0.frame.fraction ?? 0) > 0 && $0.frame.visible }) else {
                        throw Failure(description:"collage step presented no effect at index \(index)")
                    }
                    try require(!presented[..<firstEffect].contains { $0.frame.visible && $0.frame.fraction == nil },
                                "incoming collage flashed before its effect at index \(index)")
                }
                print("six paused collage transitions passed")
                return
            }
            if CommandLine.arguments.contains("--cadence-check") {
                var presented: [Bool] = []
                for i in 0..<6 {
                    try await ensureForeground()
                    let target = files[1 - i % 2]
                    let input = try step(i.isMultiple(of: 2) ? 1 : -1)
                    try await Task.sleep(for: .milliseconds(340))
                    let frames = visible(target, after: input)
                    try require(session.entry?.url == target && !frames.isEmpty, "missing admitted step")
                    let progress = frames.compactMap { $0.frame.fraction }
                    print("step",i,"frames",frames.count,"effect",progress.count,"last",progress.last ?? -1)
                    presented.append(frames.contains { ($0.frame.fraction ?? 0) > 0 && $0.frame.visible })
                }
                print("cadence at 340 ms", presented)
                try require(presented.suffix(4).allSatisfy { $0 }, "unstable cadence after settling")
                return
            }
            let input = try step(1)
            try await wait("configured photo step did not resolve") {
                visible(files[1], after: input).contains { $0.frame.sharp && $0.frame.fraction == nil }
            }
            let frames = visible(files[1], after: input)
            let intermediate = frames.filter { ($0.frame.fraction ?? 0) > 0 && $0.frame.visible }
            try require(!intermediate.isEmpty, "no presented intermediate frame with camera disabled")
            let stats = view.frameStats()
            print("intermediate frames", intermediate.count, "last fraction", intermediate.last?.frame.fraction ?? 0,
                  "first visible ms", ((intermediate.first?.time ?? input) - input) * 1000,
                  "GPU p50/p90 ms", stats.gpuP50 ?? 0, stats.gpuP90 ?? 0)

            return
        }
        if CommandLine.arguments.contains("--cold-pair"), files.count >= 2 {
            // Two previously unseen photos with matching profiles. Navigate immediately
            // once the source is presented, before the destination can warm up.
            try await open(Array(files.prefix(2)))
            let enabled = style(.dissolve, duration: 700)
            try await wait("cold source capture") { captured(files[0], after: enabled) }
            let input = try key(1)
            try await wait("cold transition did not resolve") {
                visible(files[1], after: input).contains { $0.frame.sharp && $0.frame.fraction == nil }
            }
            try require(visible(files[1], after: input).contains { ($0.frame.fraction ?? 0) > 0 && $0.frame.visible },
                        "cold transition presented no intermediate frame")
            print("first visit dissolve passed")
            _ = style(.instant)
        }
        var spaces: [(file: URL, space: CGColorSpace)] = []
        for file in files {
            try await open([file])
            if let space = session.image?.colorSpace { spaces.append((file, space)) }
        }
        let actualSize = session.transform.viewSize
        print("drawable \(Int(actualSize.width))x\(Int(actualSize.height)), backing \(scale), \(MetalContext.shared.device.name)")
        try require(!sixK || actualSize.width >= 6016, "6K drawable unavailable in this window configuration")
        print(spaces.map { "\($0.file.lastPathComponent) \(EmbeddedColorSpace.displayName(of: $0.space))" }.joined(separator: ", "))
        guard let pair = spaces.lazy.compactMap({ first -> [URL]? in
            guard ColorCurve.of(first.space) == .srgb,
                  let second = spaces.first(where: { $0.file != first.file && $0.space == first.space }) else { return nil }
            return [first.file, second.file]
        }).first, let common = spaces.first(where: { $0.file == pair[0] })?.space,
              let different = spaces.first(where: { $0.space != common })?.file else {
            throw Failure(description: "supply two matching sRGB or Display P3 inputs and a different-profile input")
        }

        try await open(pair)
        print("style\tfirst-visible ms p50/p90\tfirst-detail ms p50/p90\tmain CPU ms p50/p90\tGPU ms p50/p90\tskipped\tGPU delta MiB")
        let unloadedGPU = MetalContext.shared.device.currentAllocatedSize
        for effect in [PhotoTransitionIntent.Style.instant, .dissolve, .slide, .opticalFlowSmooth, .opticalFlowRaw] {
            view.setFrameStatsEnabled(false)
            view.setFrameStatsEnabled(true)
            samples.withLock { $0.removeAll(keepingCapacity: true) }
            try await ensureForeground()
            let enabled = style(effect)
            if effect != .instant {
                try await wait("no eligible previous output for \(effect)") { captured(pair[0], after: enabled) }
            }
            var first: [Double] = [], detailed: [Double] = [], mainCPU: [Double] = []
            for round in 0..<8 {
                if round == 4 { _ = session.smartZoom.select(.frame) }
                let direction = round.isMultiple(of: 2) ? 1 : -1
                let source = pair[direction > 0 ? 0 : 1], target = pair[direction > 0 ? 1 : 0]
                for attempt in 0..<3 {
                    try await ensureForeground()
                    if attempt > 0 {
                        _ = style(.instant)
                        try await open(pair, current: source)
                        let enabled = style(effect)
                        if effect != .instant {
                            try await wait("no eligible previous output after restoring foreground") {
                                captured(source, after: enabled)
                            }
                        }
                    }
                    let focus = focusEpoch.withLock { $0 }
                    let completions = finishes.count, priorAbandonments = abandoned.count
                    let cpu = ThreadCPU.milliseconds()
                    let input = try key(direction)
                    let inputCPU = ThreadCPU.milliseconds() - cpu
                    let began = session.hasPhotoTransition
                    try await wait("\(effect) did not present a detailed terminal frame and resolve") {
                        if focusEpoch.withLock({ $0 }) != focus { return true }
                        let resolved = effect == .instant || finishes.count > completions || abandoned.count > priorAbandonments
                        return resolved && visible(target, after: input).contains { $0.frame.sharp && $0.frame.fraction == nil }
                    }
                    if focusEpoch.withLock({ $0 }) != focus {
                        if began, finishes.count == completions {
                            try require(abandoned.count == priorAbandonments + 1,
                                        "losing foreground did not abandon the interrupted generation")
                        }
                        try require(attempt < 2, "window repeatedly lost foreground during \(effect)")
                        print("replaying \(effect) input after AppKit reported loss of key or visibility")
                        continue
                    }
                    let shown = visible(target, after: input)
                    if let at = shown.first(where: { $0.frame.visible })?.time { first.append((at - input) * 1000) }
                    if let at = shown.first(where: { $0.frame.sharp })?.time { detailed.append((at - input) * 1000) }
                    mainCPU.append(inputCPU)
                    if effect != .instant {
                        try require(shown.contains { ($0.frame.fraction ?? 0) > 0 && $0.frame.visible },
                                    "\(effect) submitted no visible intermediate frame")
                        try require(finishes.count == completions + 1 && abandoned.count == priorAbandonments,
                                    "\(effect) did not signal one presented completion")
                        if effect == .slide {
                            try require(shown.contains { $0.frame.shift.signum() == direction && $0.frame.visible },
                                        "slide direction did not follow input")
                        }
                    }
                    try await Task.sleep(for: .milliseconds(280))
                    break
                }
            }
            let stats = view.frameStats()
            let gpu = [stats.gpuP50, stats.gpuP90].map { $0.map { String(format: "%.2f", $0) } ?? "—" }
            let skipped = samples.withLock { $0.filter { $0.outcome == .skipped }.count }
            let gpuDelta = (Int64(MetalContext.shared.device.currentAllocatedSize) - Int64(unloadedGPU)) >> 20
            print("\(effect)\t\(value(first, at: 0.5))/\(value(first, at: 0.9))\t"
                + "\(value(detailed, at: 0.5))/\(value(detailed, at: 0.9))\t"
                + "\(value(mainCPU, at: 0.5))/\(value(mainCPU, at: 0.9))\t\(gpu.joined(separator: "/"))"
                + "\t\(skipped)\t\(gpuDelta)")
            try await wait("render loop did not pause after \(effect)") { view.isPausedForPhotoTransitionBench }
            let quietSince = CACurrentMediaTime()
            try await Task.sleep(for: .milliseconds(400))
            try require(view.isPausedForPhotoTransitionBench && samples.withLock {
                !$0.contains { $0.frame.encodedAt > quietSince }
            }, "frames were encoded after the render loop paused for \(effect)")
            _ = session.smartZoom.select(.off)
        }

        try await open([pair[0], different])
        let mixed = try key(1)
        try await wait("mixed-profile step did not finish") {
            visible(different, after: mixed).contains { $0.frame.visible && $0.frame.fraction == nil }
        }
        if PairColorSpace.matrix(from:common,to:spaces.first(where:{ $0.file == different })!.space) != nil {
            try require(visible(different, after: mixed).contains { ($0.frame.fraction ?? 0) > 0 && $0.frame.visible },
                        "compatible mixed-profile step presented no effect")
        }

        try await open(pair)
        let direct = CACurrentMediaTime()
        try require(session.go(by: 1), "direct navigation moved nowhere")
        try await wait("direct navigation did not present") { visible(pair[1], after: direct).last?.frame.visible == true }
        try require(visible(pair[1], after: direct).allSatisfy { $0.frame.fraction == nil }, "direct navigation animated")

        try await ensureForeground()
        let rapid = CACurrentMediaTime(), initialFootprint = ProcessMemory.footprint()
        for step in 0..<50 {
            if !window.isKeyWindow { try await ensureForeground() }
            _ = try key(step.isMultiple(of: 2) ? -1 : 1, repeatKey: true)
            try await Task.sleep(for: .milliseconds(16))
        }
        try await Task.sleep(for: .milliseconds(50))
        try require(samples.withLock { $0.allSatisfy { ($0.time ?? 0) <= rapid || $0.frame.fraction == nil } },
                    "rapid reversal enqueued a transition")
        print("50 repeated and reversed steps, footprint delta \((ProcessMemory.footprint() - initialFootprint) >> 20) MiB")
        try await Task.sleep(for: .milliseconds(280))

        view.photoTransitionReduceMotionForBench = true
        try await open(pair)
        let reduced = try key(1)
        try await wait("Reduce Motion step did not present") { visible(pair[1], after: reduced).last?.frame.visible == true }
        try require(visible(pair[1], after: reduced).allSatisfy { $0.frame.fraction == nil && !$0.frame.captured },
                    "Reduce Motion used transition resources")
        view.photoTransitionReduceMotionForBench = false
        try await Task.sleep(for: .milliseconds(280))

        for interruption in ["resize", "pressure", "Reduce Motion", "rapid reverse"] {
            _ = style(.instant)
            try await open(pair)
            let enabled = style(.slide, duration: 180)
            try await wait("no outgoing capture before \(interruption)") { captured(pair[0], after: enabled) }
            let input = try key(1)
            try await wait("slide did not start before \(interruption)") {
                visible(pair[1], after: input).contains { $0.frame.fraction != nil }
            }
            let completionCount = finishes.count, priorAbandonments = abandoned.count
            let at = CACurrentMediaTime()
            switch interruption {
            case "resize": window.setContentSize(NSSize(width: 912, height: 624))
            case "pressure": RenderLoop.setPhotoTransitionPressure(.warning)
            case "Reduce Motion": view.photoTransitionReduceMotionForBench = true
            default: _ = try key(-1, repeatKey: true)
            }
            let target = interruption == "rapid reverse" ? pair[0] : pair[1]
            try await wait("interrupted step did not reach an ordinary frame") {
                visible(target, after: at).contains { $0.frame.fraction == nil && $0.frame.visible }
            }
            let cut = visible(target, after: at).first(where: { $0.frame.fraction == nil })?.time ?? at
            try await Task.sleep(for: .milliseconds(280))
            try require(visible(target, after: cut).allSatisfy { $0.frame.fraction == nil },
                        "\(interruption) restarted the previous animation")
            try require(finishes.count == completionCount && abandoned.count == priorAbandonments + 1,
                        "\(interruption) did not abandon exactly one generation")
            if interruption == "pressure" {
                let blockedInput = try key(-1)
                try await wait("photo did not change under pressure") {
                    visible(pair[0], after: blockedInput).contains { $0.frame.visible }
                }
                try require(!session.hasPhotoTransition && visible(pair[0], after: blockedInput).allSatisfy {
                    $0.frame.fraction == nil && !$0.frame.captured
                }, "a photo step queued a transition under pressure")
            }
            RenderLoop.setPhotoTransitionPressure(.normal)
            view.photoTransitionReduceMotionForBench = false
            _ = style(.instant)
            if interruption == "resize" { window.setContentSize(contentSize) }
        }
    }
}
#endif
