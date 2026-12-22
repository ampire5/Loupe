#if DEBUG
import AppKit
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
        let cache = ImageCache(loader: MetalPyramidLoader(), reader: reader)
        let thumbs = ThumbnailStore(directory: nil, reader: reader, thumbSize: 320, limitBytes: 0)
        let folders = FolderSettings(database: nil)
        Settings.shared.folderSettings = folders
        let controller = ViewerWindowController(cache: cache, thumbnails: thumbs, thumbnailsReady: nil,
            positions: FolderPositions(database: nil), folderSettings: folders, recent: nil)
        guard let window = controller.window else { throw Failure(description: "viewer window") }
        let view = controller.viewerView, session = controller.session
        defer { window.close() }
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
            func isForeground() -> Bool { window.isKeyWindow && window.occlusionState.contains(.visible) }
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
        try await wait("mixed-profile step did not present") { visible(different, after: mixed).last?.frame.visible == true }
        try require(visible(different, after: mixed).allSatisfy { $0.frame.fraction == nil }, "mixed-profile step animated")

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
