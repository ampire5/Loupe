#if DEBUG
import AppKit
import HomeScreenKit
import HomeScreenWeb
import LoupeCore
import LoupeRender
import WebKit

@MainActor enum WebFileBench {
    enum Failure: Error { case failed(Int) }
    static func require<T>(_ value: T?, line: Int = #line) throws -> T {
        guard let value else { throw Failure.failed(line) }
        return value
    }
    static func check(_ value: Bool, line: Int = #line) throws {
        if !value { throw Failure.failed(line) }
    }
    static func run() async throws {
        guard let path = ProcessInfo.processInfo.environment["LOUPE_WEB_PILOT_FIXTURE"] else { return }
        let sizePass = ProcessInfo.processInfo.environment["LOUPE_SIZE_PASS"]
        if sizePass != nil {
            Settings.shared.reloadInBackground()
            await Settings.shared.waitForFileWork()
        }
        let app = NSApplication.shared
        let root = URL(fileURLWithPath: path, isDirectory: true)
        let output = root.deletingLastPathComponent()
        let catalog = output.appendingPathComponent(ProcessInfo.processInfo.environment["LOUPE_WEB_NEW_CATALOG"] == "1" ? "pilot-windowed" : "pilot-catalog", isDirectory: true)
        try FileManager.default.createDirectory(at: catalog, withIntermediateDirectories: true)
        let registry = WindowRegistry()
        let reader = FileReader(threads: 2)
        let thumbs = ThumbnailStore(directory: catalog, reader: reader, thumbSize: 384, limitBytes: 128 << 20)
        @MainActor final class Counter { var made = 0 }
        let counter = Counter()
        await thumbs.setOnThumbnail { url in
            Task { @MainActor in counter.made += 1; NotificationCenter.default.post(name: .thumbnailChanged, object: url) }
        }
        if ProcessInfo.processInfo.environment["LOUPE_INDEPENDENT_PROBE"] == "1" {
            try await WebFolderProbe(store: thumbs, root: root).run(root: root)
            return
        }
        let cache = ImageCache(loader: MetalPyramidLoader(), reader: reader)
        let settings = FolderSettings(database: nil)
        let positions = FolderPositions(database: nil)
        registry.onTabOverviewVisibilityChange = { $0.setTabOverviewVisible($1) }
        let recent = RecentStore(database: nil)
        if ProcessInfo.processInfo.environment["LOUPE_WEB_PROBE_PATH"] == nil {
            for i in 1...14 {
                let folder = root.appendingPathComponent(String(format: "Roll %03d", i), isDirectory: true)
                recent.entered(folder, kind: .folder, gallery: nil, title: nil, clearsGallery: true)
                recent.viewed(folder, file: "Frame 00000.jpg", index: 0, count: 100)
            }
        }
        registry.makeController = { [unowned registry] in
            let v = ViewerWindowController(cache: cache, thumbnails: thumbs, thumbnailsReady: nil,
                positions: positions, folderSettings: settings, recent: recent)
            registry.add(v)
            return v
        }
        if ProcessInfo.processInfo.environment["LOUPE_STRESS"] == "mission" {
            try await missionBench(registry, root: root)
            return
        }
        if ProcessInfo.processInfo.environment["LOUPE_COMPARE_PROBE"] == "1" {
            if let mode = ProcessInfo.processInfo.environment["LOUPE_STRESS"], ["classic", "pool", "single", "state"].contains(mode) {
                try await twenty(registry, root: root, pooled: mode != "classic")
                return
            }
            try await compareBrowsers(registry, root: root)
            return
        }
        if ProcessInfo.processInfo.environment["LOUPE_TAB_TRACE"] == nil { TabOverviewBench.verifyWideLayout() }
        let viewer = try require(registry.makeController?())
        let w = try require(viewer.window)
        defer { registry.isQuitting = true; registry.controllers.reversed().forEach { $0.window?.close() } }
        w.tabbingMode = .disallowed
        w.setContentSize(NSSize(width: 1100, height: 720))
        w.level = .floating
        viewer.showWindow(nil)
        w.orderFrontRegardless()
        w.makeKeyAndOrderFront(nil)
        app.activate()
        viewer.browserVisibilityChanged(true)
        viewer.webFilePilotEnabled = true
        let start = CACurrentMediaTime()
        if ProcessInfo.processInfo.environment["LOUPE_DIRECT_PROBE"] == "1" {
            viewer.useDirectFolders = true
            try await exerciseDirect(viewer, root: root)
            return
        }
        if ProcessInfo.processInfo.environment["LOUPE_PIN_PROBE"] == "1" {
            let item = try await Task.detached {
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                let file = folder.appendingPathComponent("Sample.jpg", isDirectory: false)
                try FileManager.default.copyItem(at: root.appendingPathComponent("Frame 00000.jpg"), to: file)
                return file
            }.value
            do {
                let restored = try require(registry.makeController?())
                restored.setTabPinned(true)
                let file = SessionSnapshot.Tab.file(path: item.path, view: nil)
                restored.restore(.lazy(file))
                await restored.preparePendingCover()
                let deadline = ContinuousClock.now + .seconds(5)
                while restored.missionTabImage == nil && .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
                let image = try require(restored.missionTabImage)
                try check(restored.pending == file && restored.browserView == nil && restored.webFilePilot == nil)
                print("PIN PASS", image.width, image.height)
            } catch {
                await Task.detached { try? FileManager.default.removeItem(at: item.deletingLastPathComponent()) }.value
                throw error
            }
            try await Task.detached { try FileManager.default.removeItem(at: item.deletingLastPathComponent()) }.value
            return
        }
        if let label = ProcessInfo.processInfo.environment["LOUPE_TAB_TRACE"] {
            viewer.startBrowsing(root)
            try await Task.sleep(for: .seconds(1))
            w.tabbingMode = .preferred
            let origin = CACurrentMediaTime()
            let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            registry.newTab(beside: viewer)
            let next = try require(registry.controllers.last)
            print("TRACE new CPU",Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)-cpu)/1e6)
            let win = try require(next.window)
            var last = ""
            var selectedReady = false
            for step in 0..<55 {
                let ms = Int((CACurrentMediaTime()-origin)*1000)
                let pilot = next.webFilePilot
                let selected = win.tabGroup?.selectedWindow === win
                let phase = "\(selected) \(pilot?.running == true) \(pilot?.ready == true) \(pilot?.images.served ?? -1)"
                if phase != last || step == 54 {
                    last = phase
                    print("TRACE",ms,phase,win.isVisible,win.occlusionState.rawValue)
                    if selected && !selectedReady {
                        try check(pilot?.showsStart == true && pilot?.ready == true)
                        selectedReady = true
                    }
                    if let pilot, selected && !pilot.web.isHidden && pilot.web.bounds.width > 0 {
                        let name = "tab-" + label + "-" + String(ms) + ".png"
                        if let shot = try? await pilot.web.takeSnapshot(configuration: nil),
                           let data = shot.tiffRepresentation.flatMap({ NSBitmapImageRep(data: $0) })?.representation(using: .png, properties: [:]) {
                            try data.write(to: output.appendingPathComponent(name))
                        }
                    }
                }
                try await Task.sleep(for: .milliseconds(16))
            }
            try check(selectedReady && win.tabGroup?.selectedWindow === win)
            if win.occlusionState.contains(.visible) {
                try check(next.webFilePilot?.showsStart == true)
            } else {
                print("TRACE verifying resume after occlusion")
                next.browserVisibilityChanged(true)
                try await Task.sleep(for: .milliseconds(120))
                try check(next.webFilePilot?.showsStart == true)
            }
            return
        }
        if let probe = ProcessInfo.processInfo.environment["LOUPE_WEB_PROBE_PATH"] {
            viewer.startEmpty()
            try await Task.sleep(for: .milliseconds(650))
            let time = CACurrentMediaTime()
            viewer.startBrowsing(URL(fileURLWithPath: probe, isDirectory: true))
            var tick = time, longest = 0.0, due = time
            while CACurrentMediaTime() - time < 10 {
                try await Task.sleep(for: .milliseconds(16))
                let now = CACurrentMediaTime()
                longest = max(longest, now - tick)
                tick = now
                if now >= due {
                    print("PROBE", Int((now-time)*1000), viewer.browserView?.pilotEntries.count ?? -1,
                          viewer.browserView?.pilotPhase ?? "-", viewer.webFilePilot?.ranges ?? -1,
                          viewer.webFilePilot?.images.served ?? -1, viewer.webFilePilot?.ready == true, viewer.webFilePilot?.running == true, viewer.webFilePilot?.rejected ?? -1, "worst ms",Int(longest*1000))
                    if let p = viewer.webFilePilot, p.ready, p.ranges == 0 {
                        let diag = try await p.web.evaluateJavaScript("JSON.stringify([document.visibilityState,window.err,window.pilot?.report(),window.innerWidth,window.innerHeight,frameRequest,inFlight])")
                        print("DIAG", w.occlusionState.rawValue, p.web.isHiddenOrHasHiddenAncestor, diag as? String ?? "")
                    }
                    fflush(stdout)
                    due = now + 0.8
                }
            }
            try check((viewer.webFilePilot?.images.served ?? 0) > 0)
            return
        }
        let startCPU = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        viewer.startEmpty()
        print("PILOT new tab CPU", Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - startCPU) / 1e6)
        let p = try require(viewer.webFilePilot)
        let browser = try require(viewer.browserView)
        func wait(_ label: String, _ condition: () -> Bool) async throws {
            let deadline = CACurrentMediaTime() + 10
            while !condition() && CACurrentMediaTime() < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            print("PILOT", label, Int((CACurrentMediaTime()-start)*1000), "made",counter.made, p.ready, p.running, p.phases, p.metrics)
            if !condition() { print("PILOT mismatch", viewer.browserView?.location == .folder(root),viewer.browserView?.selectedEntry?.name == "Long",p.ranges,try await js("JSON.stringify([window.err,pilot.report()])")) }
            try check(condition())
        }
        func js(_ script: String) async throws -> String {
            try await p.web.evaluateJavaScript(script) as? String ?? ""
        }
        func waitForPage(_ condition: String) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while ContinuousClock.now < deadline {
                if try await js("String(" + condition + ")") == "true" { return }
                try await Task.sleep(for: .milliseconds(40))
            }
            print("PILOT missed", condition, try await js("JSON.stringify([model.phase,model.total,model.waiting,byID('empty').textContent])"))
            try check(false)
        }
        func focusGrid() async throws {
            app.activate()
            w.makeKeyAndOrderFront(nil)
            try await wait("key window") { app.isActive && w.isKeyWindow && w.attachedSheet == nil }
            let deadline = ContinuousClock.now + .seconds(3)
            while !viewer.routesGridEditing && ContinuousClock.now < deadline {
                if p.running, w.isKeyWindow, w.attachedSheet == nil {
                    if !p.ownsInput { w.makeFirstResponder(p.web) }
                    _ = try await js("if (!parked && model.gen === \(p.generation)) pilot.focusGrid()")
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            try check(viewer.routesGridEditing)
        }
        func capture(_ name: String) async throws {
            let shot = try await p.web.takeSnapshot(configuration: nil)
            let data = try require(shot.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?.representation(using: .png, properties: [:]))
            try data.write(to: output.appendingPathComponent("pilot-" + name + ".png"))
        }
        try await wait("start ready") { p.ready && p.showsStart && p.images.served > 0 }
        try await Task.sleep(for: .milliseconds(500))
        let foldProbe = ProcessInfo.processInfo.environment["LOUPE_FOLD_PROBE"] == "1"
        if foldProbe || ProcessInfo.processInfo.environment["LOUPE_EDIT_PROBE"] == "1" {
            // Operate only on a fresh copy. The fixture and user's clipboard remain untouched.
            let folder = try await Task.detached {
                let fm = FileManager.default
                let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try fm.createDirectory(at: base, withIntermediateDirectories: false)
                for i in 1...5 { try fm.createDirectory(at: base.appendingPathComponent("Set \(i)"), withIntermediateDirectories: false) }
                for i in 1...7 {
                    try fm.copyItem(at: root.appendingPathComponent("Frame 00000.jpg"), to: base.appendingPathComponent("Photo \(i).jpg"))
                }
                return base
            }.value
            do {
                viewer.startBrowsing(folder)
                try await wait("edit listing") { browser.pilotEntries.count == 12 && p.ranges > 0 }
                if foldProbe {
                    browser.selectAll(nil)
                    try check(browser.selectedEntries.count == 12)
                    _ = try await js("byID('fold').click()")
                    try await wait("folded native actions") { browser.pilotFoldersFolded }
                    try check(browser.selectedEntries.count == 7 && browser.selectedEntries.allSatisfy { !$0.isContainer })
                    browser.selectAll(nil)
                    _ = try await js("byID('fold').click()")
                    try await wait("expanded native actions") { !browser.pilotFoldersFolded }
                    try check(browser.selectedEntries.count == 7 && browser.pilotSelectionCount == 7)
                    print("PILOT fold PASS 12 -> 7 -> 7")
                    browser.filterText = "No matching fixture"
                    try await wait("filtered empty") { browser.pilotEntries.isEmpty && browser.pilotPhase == "complete" }
                    try await waitForPage("model.total === 0 && byID('empty').textContent === 'No matching items'")
                    browser.filterText = ""
                    try await wait("filter cleared") { browser.pilotEntries.count == 12 }
                    browser.show(.folder(folder.appendingPathComponent("Missing", isDirectory: true)), selecting: nil)
                    try await wait("missing folder") { browser.pilotPhase == "error" }
                    try await waitForPage("model.phase === 'error' && !!model.failureReason && !byID('empty').hidden && byID('empty').textContent === model.failureReason")
                    print("PILOT feedback PASS")
                    try await Task.detached { try FileManager.default.removeItem(at: folder) }.value
                    return
                }
                try await focusGrid()
                print("EDIT focus", app.isActive, w.isKeyWindow, p.ownsInput, p.hasGridFocus,
                      try await js("JSON.stringify([document.activeElement.id,document.hasFocus(),model.gen,parked])"))
                try await wait("edit focus") { viewer.routesGridEditing }
                func key(_ name: String, shift: Bool = false) async throws {
                    _ = try await js("document.activeElement.dispatchEvent(new KeyboardEvent('keydown',{key:'\(name)',bubbles:true,cancelable:true,shiftKey:\(shift)}));void 0")
                }
                try await key("P")
                try await key("h")
                try await key("o")
                try await key("t")
                try await wait("prefix") { browser.selectedEntry?.name.hasPrefix("Photo") == true }
                try await key("Home")
                try await wait("first folder") { browser.selectedEntry?.name == "Set 1" }
                try await key("ArrowDown")
                try await key("ArrowDown")
                try await wait("mixed rows") { browser.selectedEntry?.name.hasPrefix("Photo") == true }
                try await key("ArrowUp")
                try await wait("reverse row") { browser.selectedEntry?.name.hasPrefix("Set") == true }
                try await key("End")
                try await wait("end") { browser.selectedEntry?.name == "Photo 7.jpg" }
                try await key("ArrowLeft", shift: true)
                try await wait("range selected") { browser.pilotSelectionCount == 2 }
                try await key("Home")
                try await wait("home") { browser.selectedEntry?.name == "Set 1" && browser.pilotSelectionCount == 1 }
                _ = try await js("byID('fold').click()")
                try await key("Home")
                try await wait("folded home") { browser.selectedEntry?.name == "Photo 1.jpg" }
                try await key("F2")
                try await Task.sleep(for: .milliseconds(200))
                let selectedText = try await js("document.activeElement.value.slice(0,document.activeElement.selectionEnd)")
                try check(selectedText == "Photo 1" && !viewer.routesGridEditing)
                try await key("Escape")
                try await wait("cancel rename") { viewer.routesGridEditing }
                browser.beginRename()
                try await Task.sleep(for: .milliseconds(160))
                _ = try await js("byID('renameBox').querySelector('input').value='Photo 2.jpg'")
                try await key("Enter")
                try await Task.sleep(for: .milliseconds(250))
                let error = try await js("byID('renameError')?.textContent")
                try check(!error.isEmpty)
                _ = try await js("byID('renameBox').querySelector('input').value='New name.jpg'")
                try await key("Enter")
                try await wait("renamed") { browser.pilotEntries.contains { $0.name == "New name.jpg" } }
                let valid = try await Task.detached {
                    let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
                    return files.contains("Photo 2.jpg") && files.contains("New name.jpg") && !files.contains("Photo 1.jpg")
                }.value
                try check(valid)
                print("EDIT PASS")
            } catch {
                await Task.detached { try? FileManager.default.removeItem(at: folder) }.value
                throw error
            }
            try await Task.detached { try FileManager.default.removeItem(at: folder) }.value
            return
        }
        if let sizePass, let suite = ProcessInfo.processInfo.environment["LOUPE_SIZE_SUITE"] {
            let prefs = try require(UserDefaults(suiteName: "Loupe.PilotBench." + suite))
            let overview = TabOverviewController(defaults: prefs)
            if sizePass == "write" {
                overview.resizeThumbnailsForBench(to: 329)
                _ = try await js("document.getElementById('startSize').value=204;document.getElementById('startSize').dispatchEvent(new Event('change'))")
                try await wait("Start width") { prefs.integer(forKey: "StartThumbnailWidth") == 204 }
            } else {
                let startWidth = try await js("document.getElementById('startSize').value")
                try check(startWidth == "204" && overview.savedWidthForBench == 329)
            }
            viewer.startBrowsing(root)
            try await wait("size grid") { p.ranges > 0 }
            if sizePass == "write" {
                _ = try await js("byID('size').value=212;byID('size').dispatchEvent(new Event('change'));byID('linkSize').click();byID('folderSize').value=195;byID('folderSize').dispatchEvent(new Event('input'));byID('folderSize').dispatchEvent(new Event('change'))")
                try await wait("size save") { browser.cardSize == 212 && prefs.integer(forKey: "FolderThumbnailWidth") == 195 }
                await Settings.shared.waitForFileWork()
            } else {
                let state = try await js("JSON.stringify([byID('size').value,byID('folderSize').value,byID('linkSize').getAttribute('aria-pressed'),byID('folderSize').dataset.edited])")
                print("RESTART",state)
                try check(state == #"["212","195","false","true"]"#)
                let remembered = try await js("syncSizes({photo:177,folder:195,linked:true});delete byID('folderSize').dataset.edited;syncSizes({photo:177,folder:195,linked:true});byID('folderSize').dataset.edited")
                try check(remembered == "true")
            }
            print("SIZE PASS",sizePass)
            return
        }
        let report = try await js("""
            (() => {
                const root = document.getElementById('startPage');
                const tabs = [...root.querySelectorAll('[role=tab]')];
                const cards = root.querySelectorAll('[role=tabpanel]:not([hidden]) button img');
                const first = cards[0];
                const times = [];
                for (let n=0;n<3;n++) for (const tab of [...tabs.slice(1),tabs[0]]) {
                    const t = performance.now();
                    tab.click(); void root.offsetHeight;
                    times.push(+(performance.now()-t).toFixed(2));
                }
                return JSON.stringify([tabs.length, cards.length, first?.isConnected, times, window.err]);
            })()
            """)
        print("PILOT start UI",report)
        try check(report.hasPrefix("[5,") && report.contains("true"))
        try await capture("start")
        let more = try await js("""
            (() => {
                const c = document.querySelector('#startPanel-continue .startCard');
                c.dispatchEvent(new MouseEvent('click',{bubbles:true,detail:1}));
                const selected = c.getAttribute('aria-pressed');
                document.querySelector('#startPanel-continue .startLink').click();
                const n = document.querySelectorAll('#startPanel-recent .startCard').length;
                document.getElementById('startCategory-continue').click();
                return JSON.stringify([selected,n,c.isConnected]);
            })()
            """)
        print("PILOT recent", more)
        try check(more.hasPrefix("[\"true\",") && p.showsStart)
        w.setContentSize(NSSize(width: 1920, height: 850))
        try await Task.sleep(for: .milliseconds(200))
        try await capture("start-wide")
        w.setContentSize(NSSize(width: 1100, height: 720))
        _ = try await js("""
            (()=>{const s=document.getElementById('startSize');s.value=202;
              for(const e of ['input','change']) s.dispatchEvent(new Event(e));
              document.getElementById('startCategory-recent').click();
              document.querySelector('#startPanel-recent .startLink').click()})()
            """)
        try await wait("full recent") { browser.location == .source(HomeCollections.recent) && browser.pilotEntries.count == 14 && p.ranges > 0 }
        try await Task.sleep(for: .milliseconds(500))
        let full = try await js("JSON.stringify([model.surface,model.total,model.sections,pilot.report(),window.err])")
        print("PILOT Full Recent",full)
        try check(full.hasPrefix("[\"recent\",14,") && p.images.count > 0)
        try await capture("recent")
        browser.show(.source(HomeFavorites.sourceID), selecting: nil)
        try await Task.sleep(for: .milliseconds(300))
        let fav = try await js("model.surface")
        try check(fav == "favorites")
        print("PILOT favorites",fav)
        for (destination, surface) in [(BrowserLocation.source(HomeCollections.sessions), "sessions"), (.places, "places")] {
            browser.show(destination, selecting: nil)
            try await wait(surface) { p.running && browser.location == destination && browser.pilotPhase == "complete" }
            let limit = ContinuousClock.now + .seconds(5)
            var found = false
            while ContinuousClock.now < limit {
                let current = try await js("model.surface + ':' + model.phase")
                if current == surface + ":complete" { found = true; break }
                try await Task.sleep(for: .milliseconds(50))
            }
            try check(found && viewer.webFilePilot === p)
            print("PILOT source PASS", surface, browser.pilotEntries.count)
        }
        browser.show(MissionStartPage.location, selecting: nil)
        try await Task.sleep(for: .milliseconds(300))
        let size = try await js("document.getElementById('startSize').value")
        try check(size == "202")
        let startResponses = p.images.served
        viewer.startBrowsing(root)
        try check(p === viewer.webFilePilot)
        try await wait("range") { p.ranges > 0 && !browser.liveIDs.isEmpty }
        try await wait("first cover") { p.images.served > startResponses }
        try await wait("folder tab preview") { viewer.missionTabImage != nil }
        if ProcessInfo.processInfo.environment["LOUPE_SORT_PROBE"] != nil {
            let sleeping = try require(registry.makeController?())
            let restoredFolder = SessionSnapshot.Tab.homeOver(.folders, folder: root.path, under: nil)
            sleeping.restore(.lazy(restoredFolder))
            await sleeping.preparePendingCover()
            try await wait("sleeping cover") { sleeping.missionTabImage != nil }
            try check(sleeping.pending == restoredFolder && sleeping.browserView == nil && sleeping.webFilePilot == nil)
            sleeping.window?.close()
        }
        print("PILOT diag",w.occlusionState.rawValue,w.isVisible,p.web.isHiddenOrHasHiddenAncestor,p.web.visibleRect,p.web.frame,try await js("JSON.stringify([document.visibilityState,window.err,window.pilot?.report(),window.innerWidth,window.innerHeight,typeof bridge,typeof window.webkit?.messageHandlers?.[document.body.dataset.bridgeName],document.querySelectorAll('[data-side-index]').length])"))

        try await Task.sleep(for: .milliseconds(650))
        print("PILOT initial", try await js("JSON.stringify([pilot.report(),document.querySelectorAll('[data-side-index]').length])"))
        try await capture("folders")
        let treeCheck = try await js("""
            (() => {
                const btn = document.getElementById('sideParent');
                if (btn.closest('[hidden]') || !btn.dataset.ancestor) return 'no ancestor';
                btn.click();
                return String(sideFocused === Number(btn.dataset.ancestor));
            })()
            """)
        print("PILOT ancestor", treeCheck)
        try check(browser.location == .folder(root))
        _ = try await js("document.getElementById('sideLocate').click()")
        let linked = try await js("""
            (() => {
                const before = folderLayout.width;
                if (folderLayout !== photoLayout) return "mismatch";
                const size = document.getElementById('size');
                const old = size.value;
                size.value='280'; size.dispatchEvent(new Event('input')); pilot.scrollTo(0);
                const after = folderLayout.width;
                if (folderLayout !== photoLayout) return "mismatch";
                size.value=old; size.dispatchEvent(new Event('input')); pilot.scrollTo(0);
                return JSON.stringify([before,after]);
            })()
            """)
        try check(linked != "mismatch")
        print("PILOT linked", linked)
        _ = try await js("""
            (()=>{const s=document.getElementById('size');s.value=201;
            for(const e of ['input','change']) s.dispatchEvent(new Event(e));})()
            """)
        try await wait("size committed") { browser.cardSize == 201 }
        await Settings.shared.waitForFileWork()
        try check(Settings.shared.config.browserCardSize == 201)
        _ = try await js("""
            (()=>{document.getElementById('linkSize').click();
            const f=document.getElementById('folderSize'); f.value=231;
            for(const e of ['input','change']) f.dispatchEvent(new Event(e));})()
            """)
        try await Task.sleep(for: .milliseconds(150))
        // Recreate the document and controller, not just the JS category.
        let checkTab = try require(registry.makeController?())
        let checkWindow = try require(checkTab.window)
        checkWindow.tabbingMode = .disallowed
        checkTab.webFilePilotEnabled = true
        checkTab.startEmpty()
        checkTab.showWindow(nil)
        checkTab.browserVisibilityChanged(true)
        let checkPage = try require(checkTab.webFilePilot)
        try await wait("new start preference") { checkPage.ready && checkPage.showsStart && checkPage.images.served > 0 }
        let startWidth = try await checkPage.web.evaluateJavaScript("document.getElementById('startSize').value") as? String
        checkTab.startBrowsing(root)
        try await wait("new grid preferences") { checkPage.ranges > 0 }
        let restored = try await checkPage.web.evaluateJavaScript("""
            JSON.stringify(['size','folderSize'].map(id=>document.getElementById(id).value)
               .concat(document.getElementById('linkSize').getAttribute('aria-pressed')))
            """) as? String
        print("PILOT new controller sizes",startWidth ?? "",restored ?? "")
        try check(startWidth == "202" && restored == #"["201","231","false"]"#)
        checkWindow.close()
        viewer.bringToFront()
        viewer.browserVisibilityChanged(true)
        try await wait("back after sizing") { p.running && p.images.count > 0 }
        _ = try await js("document.getElementById('linkSize').click()")
        _ = try await js("""
            (()=>{const s=document.getElementById('size');s.value=177;
            for(const e of ['input','change']) s.dispatchEvent(new Event(e));})()
            """)
        try await wait("size restored") { browser.cardSize == 177 }
        _ = try await js("document.getElementById('fold').click()")
        try await wait("first photo") { p.images.raw > 0 }
        try await Task.sleep(for: .milliseconds(550))
        try await capture("grid")
        _ = try await js("document.getElementById('square').click();document.getElementById('metadata').click();document.getElementById('debug').click()")
        try await Task.sleep(for: .milliseconds(200))
        let squareSize = try await js("String(folderLayout === photoLayout && folderLayout.width === folderLayout.media)")
        try check(squareSize == "true")
        try await capture("square")
        w.setContentSize(NSSize(width: 720, height: 680))
        try await Task.sleep(for: .milliseconds(200))
        _ = try await js("document.getElementById('debug').click()")
        try await Task.sleep(for: .milliseconds(100))
        try await capture("narrow")
        _ = try await js("document.getElementById('debug').click()")
        w.setContentSize(NSSize(width: 1100, height: 720))
        try await Task.sleep(for: .milliseconds(200))
        _ = try await js("document.getElementById('fit').click();document.getElementById('metadata').click();document.getElementById('debug').click()")
        print("PILOT files", try await js("JSON.stringify(pilot.report())"))
        let long = root.appendingPathComponent("Long", isDirectory: true)
        _ = try await js("document.getElementById('fold').click()")
        try await Task.sleep(for: .milliseconds(150))
        _ = try await js("document.querySelector('.card.folder').click()")
        try await Task.sleep(for: .milliseconds(100))
        try check(browser.location == .folder(root) && browser.selectedEntry?.name == "Long")
        _ = try await js("document.querySelector('.card.folder').dispatchEvent(new MouseEvent('dblclick',{bubbles:true}))")
        try await wait("10k") { browser.pilotEntries.count >= 10000 && !browser.liveIDs.isEmpty && p.images.count > 0 }
        // A DOM .click() sends detail 0. Exercise the physical mouse path (detail 1)
        // and ensure the enclosing row navigates without a second click.
        let parentName = root.lastPathComponent
        var openedParent = false
        for _ in 0..<50 {
            let hit = try await p.web.callAsyncJavaScript("""
                const label = [...document.querySelectorAll('#sidePane .sideName')]
                    .find(node => node.textContent === parent && !node.closest('.current'));
                if (!label) return false;
                label.dispatchEvent(new MouseEvent('click',{bubbles:true,detail:1,button:0}));
                return true;
                """, arguments: ["parent":parentName], in: nil, contentWorld: .page) as? Bool
            if hit == true { openedParent = true; break }
            try await Task.sleep(for: .milliseconds(40))
        }
        try check(openedParent)
        try await wait("sidebar single click") { browser.location == .folder(root) && !browser.liveIDs.isEmpty }
        browser.show(.folder(long), selecting: nil)
        try await wait("return after sidebar") { browser.pilotEntries.count >= 10000 && !browser.liveIDs.isEmpty }
        _ = try await js("document.dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowUp',metaKey:true,bubbles:true}))")
        try await wait("cmd up") { browser.location == .folder(root) && browser.selectedEntry?.name == "Long" && !browser.liveIDs.isEmpty }
        _ = try await js("document.dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowDown',metaKey:true,bubbles:true}))")
        try await wait("cmd down") { browser.location == .folder(long) && browser.pilotEntries.count >= 10000 && !browser.liveIDs.isEmpty }
        let sweep = try await p.web.callAsyncJavaScript("""
            if (document.hidden) return "skipped: hidden WebKit document";
            const tick=()=>new Promise(r=>requestAnimationFrame(r));
            const runs=[];
            for(const x of [0,.5,1,.1,.9,.3,.2,0,.9,.5,1,0]) {
                const t=performance.now();
                pilot.scrollTo(x);
                await tick(); await tick();
                const r=pilot.report();
                runs.push([r.first,r.dom,r.loaded,r.frame,Math.round(performance.now()-t)]);
            }
            return JSON.stringify(runs)
        """, arguments: [:], in: nil, contentWorld: .page) as? String
        print("PILOT sweep", sweep ?? "")
        try await Task.sleep(for: .milliseconds(450))
        print("PILOT settled", try await js("JSON.stringify(pilot.report())"), p.metrics, p.images.peakPendingBytes, p.images.peakImageBytes)
        if ProcessInfo.processInfo.environment["LOUPE_WEB_STRESS"] == "1" {
            let study = try await p.web.callAsyncJavaScript("""
                if (document.hidden) return "skipped: hidden WebKit document";
            const tick=()=>new Promise(r=>requestAnimationFrame(r));
                const phases=[];
                for(let pass=0;pass<3;pass++) {
                    let dom=0,ms=0;
                    for(let n=0;n<100;n++) {
                        const t=performance.now();
                        pilot.scrollTo(((n*37)%100)/100);
                        await tick(); await tick();
                        const r=pilot.report();
                        dom=Math.max(dom,r.dom);
                        ms=Math.max(ms,performance.now()-t);
                    }
                    phases.push([dom,ms]);
                }
                pilot.scrollTo(0);await tick();await tick();
                return JSON.stringify(phases)
            """, arguments: [:], in: nil, contentWorld: .page) as? String
            print("PILOT stress",study ?? "",p.metrics)
            try await Task.sleep(for: .seconds(1))
        }
        try check(p.images.peakBytes <= p.images.budget)
        try check(p.peakWindow <= BrowserImageStore.maxItems)
        try check(p.peakDOM <= BrowserImageStore.maxItems)
        try check(p.ranges >= 4)
        let readiness = try await p.web.callAsyncJavaScript("""
            if (document.hidden) return "skipped: hidden WebKit document";
            const tick=()=>new Promise(r=>requestAnimationFrame(r));
            const runs=[];
            const viewport=document.getElementById('viewport');
            for(let repeat=0;repeat<3;repeat++) {
                for(const x of [.5,1,.1,.9,.3,.2,0]) {
                    const t=performance.now();
                    pilot.scrollTo(x);
                    await tick();
                    let first=null, all=null, loaded=0, total=0;
                    const pane=viewport.getBoundingClientRect();
                    for(let n=0;n<75;n++){
                        const cells=[...viewport.querySelectorAll('.card .media')].filter(el=>{
                            const rect=el.getBoundingClientRect();
                            return rect.top<pane.bottom && rect.bottom>pane.top;
                        });
                        loaded=cells.filter(el=>el.querySelector('img')?.naturalWidth>0).length;
                        total=cells.length;
                        const elapsed=Math.round(performance.now()-t);
                        if(loaded && first===null) first=elapsed;
                        if(loaded && loaded===total) { all=elapsed; break; }
                        await tick();
                    }
                    runs.push([repeat,x,first,all,loaded,total]);
                }
            }
            return JSON.stringify(runs)
        """, arguments: [:], in: nil, contentWorld: .page) as? String
        print("PILOT ready", readiness ?? "")
        try await Task.sleep(for: .milliseconds(100))
        let settled = try await js("JSON.stringify(pilot.report())")
        print("PILOT final grid",settled,p.metrics)
        _ = try await js("document.querySelector('[data-i=\"0\"]').click()")
        try await wait("selection") { browser.selectedEntry?.name == "Frame 00000.jpg" }
        _ = try await js("document.querySelector('[data-i=\"0\"]').dispatchEvent(new MouseEvent('dblclick',{bubbles:true}))")
        try await wait("viewer") { !viewer.isShowingHome }
        try await wait("viewer tab preview") { viewer.missionTabImage != nil }
        try check(!p.running && p.images.bytes == 0)
        try check(browser.tab.phase == .hidden && browser.tab.images.request.ids.isEmpty)
        viewer.showHome(tab: .folders)
        viewer.browserVisibilityChanged(true)
        try await wait("return") { p.running && p.images.count > 0 }
        try check(viewer.webFilePilot === p)
        _ = try await js("pilot.scrollTo(.45)")
        try await wait("middle") { browser.anchor.map { $0.index > 3500 } == true }
        let original = try require(browser.anchor)
        if ProcessInfo.processInfo.environment["LOUPE_SORT_PROBE"] != nil {
            viewer.browserVisibilityChanged(false)
            try check(browser.tab.phase == .parked && browser.tab.images.request.ids.isEmpty)
            try check(browser.anchor?.id == original.id && !p.running)
            viewer.browserVisibilityChanged(true)
            try await wait("resume demand") { p.running && !browser.tab.images.visibleIDs.isEmpty }
            try check(browser.anchor?.id == original.id)
            _ = try await js("pilot.focusSearch(false);const field=document.getElementById('sideSearch');field.value='Long';field.dispatchEvent(new Event('input'))")
            try await Task.sleep(for: .milliseconds(350))
            var requests: [String] = []
            p.indexedSearch = { _, sort in
                requests.append(sort.field + (sort.ascending ? "+" : "-"))
                return [long]
            }
            _ = try await js("document.querySelector('[data-order=path]').click();byID('scopeAll').click()")
            try await wait("indexed name") { requests.last == "name+" }
            _ = try await js("document.querySelector('[data-order=date]').click()")
            try await wait("indexed newest") { requests.last == "date_modified-" }
            _ = try await js("document.querySelector('[data-order=date]').click()")
            try await wait("indexed oldest") { requests.last == "date_modified+" }
            _ = try await js("byID('scopeHere').click()")
            try await Task.sleep(for: .milliseconds(250))
            let localOrder = try await js("document.querySelector('#folderOrder [aria-pressed=true]').dataset.order")
            try check(localOrder == "path" && browser.location == .folder(long))
            try check(browser.anchor?.id == original.id)
            print("PILOT search ordering passed")
            return
        }
        do {
            try await focusGrid()
        } catch {
            print("PILOT focus", w.isKeyWindow, p.ownsInput, p.hasGridFocus, p.generation,
                  try await js("JSON.stringify([document.activeElement.id,document.hasFocus(),model.gen,model.place,parked])"))
            throw error
        }
        let main = MainMenu()
        let edit = NSMenu(title: "Edit")
        main.editMenu = edit
        let copy = edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        let paste = edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        let select = edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.updateEditTargets()
        try check(copy.target === viewer && paste.target === viewer && select.target === viewer)
        var staleAction = false
        p.withGridFocus { staleAction = true }
        p.cancelPendingEdits()
        _ = try await js("pilot.focusSearch(false); const field=document.getElementById('sideSearch');field.value='Long';field.dispatchEvent(new Event('input'))")
        try await Task.sleep(for: .milliseconds(320))
        let search = try await js("JSON.stringify([document.querySelectorAll('[data-side-index]').length,document.getElementById('sideSearch').value])")
        print("PILOT search",search)
        try check(!staleAction && !viewer.routesGridEditing)
        main.updateEditTargets()
        try check(copy.target == nil && paste.target == nil && select.target == nil)
        try check(select.action == #selector(NSText.selectAll(_:)))
        let beforeSelection = browser.pilotSelectionCount
        viewer.selectGridFiles(nil)
        try check(browser.pilotSelectionCount == beforeSelection)
        try check(browser.location == .folder(long))
        try check(browser.anchor?.id == original.id)
        _ = try await js("pilot.focusGrid();document.getElementById('viewport').dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true}))")
        try await Task.sleep(for: .milliseconds(100))
        try check(p.running && viewer.webFilePilot === p && browser.pilotActive)
        try await wait("grid edit return") { viewer.routesGridEditing }
        main.updateEditTargets()
        let selectionAction = try require(select.action)
        try check(NSApp.sendAction(selectionAction, to: select.target, from: select))
        try await wait("select all") { browser.pilotSelectionCount == browser.pilotEntries.count }
        let cached = try await js("JSON.stringify([...document.querySelectorAll('.card img')].filter(i=>i.naturalWidth).map(i=>i.src))")
        try check(cached != "[]")
        _ = try await js("window.returnCard = [...document.querySelectorAll('.card img')].find(i=>i.naturalWidth);void 0")
        let servedBefore = p.images.served
        w.tabbingMode = .preferred
        registry.browseInNewTab(root.appendingPathComponent("Roll 001", isDirectory:true), beside: viewer)
        let other = try require(registry.controllers.last)
        // Match the explicit initial visibility signal in an occluded bench session.
        viewer.browserVisibilityChanged(false)
        other.browserVisibilityChanged(true)
        try await wait("tab2") { other.webFilePilot?.images.served ?? 0 > 0 && !p.running }
        try check(other.webFilePilot !== p)
        try check(p.images.bytes > 0 && !p.running)
        let otherFilter = try await other.webFilePilot?.web.evaluateJavaScript("document.getElementById('sideSearch').value") as? String
        try check(otherFilter == "")
        let second = try require(other.window)
        _ = try await other.webFilePilot?.web.evaluateJavaScript("document.dispatchEvent(new KeyboardEvent('keydown',{key:'t',bubbles:true}))")
        try await wait("overview") { registry.tabOverview(in: second) != nil }
        registry.dismissTabOverview(in: second, restoreFocus: true)
        viewer.bringToFront()
        other.browserVisibilityChanged(false)
        viewer.browserVisibilityChanged(true)
        try await wait("restored") { p.running && p.images.served > 0 && p.images.count > 0 }
        try await Task.sleep(for: .milliseconds(220))
        let query = try await js("document.getElementById('sideSearch').value")
        print("PILOT restored",query,original.index,browser.anchor?.index ?? -1,try await js("JSON.stringify(pilot.report())"))
        let kept = try await js("String(window.returnCard.isConnected && window.returnCard.naturalWidth > 0 && JSON.parse(" + cached.debugDescription + ").every(src=>[...document.images].some(i=>i.src===src && i.naturalWidth)))")
        print("PILOT retained", kept, "additional responses", p.images.served - servedBefore)
        try check(kept == "true")
        try check(query == "Long")
        try check(browser.anchor?.id == original.id)
        other.window?.close()
        browser.filterText = "00001"
        try await wait("filter") { browser.pilotEntries.count == 1 }
        let beforeIdle = counter.made
        try await Task.sleep(for: .milliseconds(500))
        print("PILOT before native", counter.made, "idle delta", counter.made - beforeIdle)
        try check(counter.made - beforeIdle < 100)
        viewer.toggleWebFilePilot()
        try check(viewer.browserView === browser)
        try check(browser.filterText == "00001")
        try check(!browser.pilotActive)
        try await Task.sleep(for: .milliseconds(100))
        try check(!browser.liveIDs.isEmpty)
        print("PILOT native return",browser.liveIDs.count, "made", counter.made)
    }
}

#endif
