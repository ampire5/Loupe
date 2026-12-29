import AppKit
import QuartzCore
import Slots
import SlotModel
import LoupeCore

/// Actual Slot host and production controls; use a disposable config directory.
@MainActor enum SmartZoomBench {
    static func run() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory); app.finishLaunching()
        let setup = DetectorSetup.load(from: DetectorSetup.fileURL).0
        let recipes = CameraRecipe.load()
        let directors = setup.modes.filter { $0.composition.hasDirectorStyle }
        print("Director profiles: \(directors.count)")
        print("round\taction\tmain-thread-ms")
        for round in 1...5 {
            let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 1100, height: 850),
                styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.autorecalculatesKeyViewLoop = true
            let content = window.contentView!, photo = NSView(frame: content.bounds)
            content.addSubview(photo)
            let host = SlotsController(container: content, above: photo)
            var panel: SmartZoomPanel?
            let kinds = ["face", "person", "object", "saliency", "portrait-face", "cup", "apple", "cat", "dog", "book", "plant"].compactMap(SubjectKind.init(rawValue:))
            let custom = kinds.filter(\.isCustom)
            var groups = custom
            for i in custom.indices { for j in custom.indices where j > i {
                if groups.count < 20, let pair = SubjectKind(rawValue: custom[i].rawValue + "+" + custom[j].rawValue) { groups.append(pair) }
            } }
            groups += SubjectKind.vision
            var state = SmartZoomPanel.Snapshot(mode: .frame, profile: "balanced", profiles: ["balanced", "portrait", "scene"],
                groups: groups, selected: groups.first, kinds: kinds, options: .init(), size: 0.85,
                note: "Group: Face · All selected objects retained", showsBoxes: false, canEditProfile: true, camera: .init(enabled: true), canPreview: true)
            if let director = directors.first {
                state.options = director.composition
                state.directorProfiles = Set(directors.map(\.name))
                state.profiles += directors.map(\.name)
            }
            host.register(SlotTabDescriptor(id: FolderSlotSettings.smartzoom, title: "SmartZoom", singleton: true) { _ in
                let page = panel ?? SmartZoomPanel(); panel = page
                page.source = { state }
                page.directorInput = {
                    var config = Config()
                    config.detectorSetup = setup
                    config.detectorMode = state.profile
                    let input = ViewTransform(imageSize: CGSize(width: 6000, height: 4000), viewSize: CGSize(width: 1600, height: 900))
                    let objects = setup.modes.first(where: { $0.composition.hasDirectorStyle })?.chain.first?.parts ?? []
                    let boxes = SubjectBoxes(faces: [], people: [], objects: [], saliency: [],
                        detections: objects.enumerated().map { index, kind in
                            .init(kind: kind, rect: CGRect(x: 0.3 + 0.04 * Double(index), y: 0.25 + 0.02 * Double(index), width: 0.15, height: 0.16), score: 1)
                        })
                    return .init(config: config, boxes: boxes, view: input, browse: .init())
                }
                page.editCamera = { key, value in
                    if key == "cinematic-style", let style = CinematicStyle(rawValue: value) { state.camera.style = style }
                    panel?.refresh()
                }
                page.chooseWorkflow = { workflow in
                    state.mode = workflow == .manual ? .off : .frame
                    state.camera.enabled = workflow == .cinema
                    panel?.refresh()
                }
                page.chooseMode = { state.mode = $0; page.refresh() }
                page.edit = { key, value in _ = state.options.set(key, value); page.refresh() }
                return SlotPage(view: page.view, visibilityChanged: { page.setVisible($0) })
            })
            let other = SlotTabID(rawValue: "other")
            host.register(SlotTabDescriptor(id: other, title: "Other") { _ in SlotPage(view: NSView()) })
            host.configure(.init(tabs: [FolderSlotSettings.smartzoom, other], size: round == 1 ? 340 : 440), edge: .right)
            host.start(); window.orderFront(nil)
            func flush() { content.layoutSubtreeIfNeeded(); CATransaction.flush() }
            measure(round, "first-show") { host.show(.right); flush() }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
            for _ in 0..<5 {
                measure(round, "return") { host.select(other, edge: .right); host.select(FolderSlotSettings.smartzoom, edge: .right); flush() }
                measure(round, "profile") { state.profile = state.profile == "balanced" ? "portrait" : "balanced"; panel?.refresh(); flush() }
                measure(round, "group") { state.selected = kinds.randomElement(); panel?.refresh(); flush() }
                measure(round, "margin") { state.options.margin = state.options.margin == 0.1 ? 0.08 : 0.1; panel?.refresh(); flush() }
            }
            if !recipes.isEmpty, let selected = setup.mode(setup.mode) {
                var config = Config()
                for (key, value) in selected.camera { _ = config.set(key, value) }
                state.camera = ViewerWindowController.cinematicConfiguration(config)
                state.profile = selected.name
                state.profileChain = selected.chain
                state.profileFraming = DetectorFraming(setup)
                state.size = selected.size
                state.options = selected.composition
                if !state.profiles.contains(selected.name) { state.profiles.append(selected.name) }
                panel?.refresh()
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.4))
            }
            if let panel {
                let controls = descendants(panel.view)
                func segment(_ key: String) -> NSSegmentedControl {
                    controls.first { $0.identifier?.rawValue == key } as! NSSegmentedControl
                }
                if !recipes.isEmpty, let button = controls.first(where: { $0.identifier?.rawValue == "smartzoom.builder" }) as? NSButton {
                    for i in 0..<4 {
                        measure(round, "builder-\(i)") { button.sendAction(button.action, to: button.target); flush() }
                        if i == 0 && round == 1 {
                            let rect = panel.view.convert(panel.view.bounds, to: content)
                            if let image = content.bitmapImageRepForCachingDisplay(in: rect) {
                                content.cacheDisplay(in: rect, to: image)
                                try? image.representation(using: .png, properties: [:])?.write(to: Config.directory.appendingPathComponent("builder.png"))
                            }
                        }
                    }
                }
                if let sort = controls.first(where: { $0.identifier?.rawValue == "smartzoom.subject-sort" }) as? NSSegmentedControl, !sort.isHidden {
                    for index in [1, 0] {
                        measure(round, "subject-sort") {
                            sort.selectedSegment = index
                            sort.sendAction(sort.action, to: sort.target)
                            flush()
                        }
                        if round == 1 && index == 1 {
                            let rect = panel.view.convert(panel.view.bounds, to: content)
                            if let image = content.bitmapImageRepForCachingDisplay(in: rect) {
                                content.cacheDisplay(in: rect, to: image)
                                try? image.representation(using: .png, properties: [:])?.write(to: Config.directory.appendingPathComponent("holds.png"))
                            }
                        }
                    }
                }
                let workflow = segment("smartzoom.workflow")
                for i in [0, 1, 2, 0, 2] {
                    measure(round, "workflow") {
                        workflow.selectedSegment = i
                        workflow.sendAction(workflow.action, to: workflow.target)
                        flush()
                        precondition(workflow.selectedSegment == i && segment("smartzoom.mode").isEnabled == (i != 0))
                    }
                }
                let sections = segment("smartzoom.section")
                let styles = segment("cinematic-style")
                for i in [0, 2, 1, 3] {
                    measure(round, "style") {
                        styles.selectedSegment = i
                        styles.sendAction(styles.action, to: styles.target)
                        flush()
                    }
                }
                state.camera.closeUps = true
                state.camera.style = .director
                state.camera.maximumFitScale = 2.5
                state.camera.intensity = 0.85
                state.camera.ending = .automatic
                state.profile = directors.first?.name ?? "balanced"
                state.camera.attention = true
                state.selected = .face
                panel.refresh()
                for i in [0, 1, 2, 0] {
                    measure(round, "section-\(i)") {
                        sections.selectedSegment = i
                        sections.sendAction(sections.action, to: sections.target)
                        flush()
                    }
                    let rect = panel.view.convert(panel.view.bounds, to: content)
                    if round == 1, let bitmap = content.bitmapImageRepForCachingDisplay(in: rect) {
                        content.cacheDisplay(in: rect, to: bitmap)
                        try? bitmap.representation(using: .png, properties: [:])?.write(
                            to: Config.directory.appendingPathComponent("smartzoom-\(i).png"))
                    }
                }
                if !directors.isEmpty, let button = controls.first(where: { $0.identifier?.rawValue == "smartzoom.compare" }) as? NSButton {
                    for pass in 0...1 {
                        measure(round, "compare-\(pass)") {
                            button.sendAction(button.action, to: button.target)
                            flush()
                        }
                        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
                        flush()
                        let rows = descendants(panel.view).compactMap { $0 as? DirectorRow }
                        precondition(rows.count == directors.count)
                        let rect = panel.view.convert(panel.view.bounds, to: content)
                        if round == 1, pass == 0, let bitmap = content.bitmapImageRepForCachingDisplay(in: rect) {
                            content.cacheDisplay(in: rect, to: bitmap)
                            try? bitmap.representation(using: .png, properties: [:])?.write(
                                to: Config.directory.appendingPathComponent("compare.png"))
                        }
                        button.sendAction(button.action, to: button.target)
                        flush()
                    }
                }
            }
            host.cancelInteraction(); host.hide(.right)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2)); window.close()
        }
        print("Intel performance requires a separate Intel run.")
        exit(0)
    }
    private static func descendants(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + descendants($0) } }
    private static func measure(_ round: Int, _ action: String, _ body: () -> Void) {
        func cpu() -> Double {
            var t = timespec(); clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t)
            return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9
        }
        let start = cpu(); body()
        print("\(round)\t\(action)\t\(String(format: "%.3f", (cpu() - start) * 1000))")
    }
}
