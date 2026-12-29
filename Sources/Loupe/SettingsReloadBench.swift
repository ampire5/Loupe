import AppKit
import LoupeCore
import QuartzCore

/// Measures one settings phase on the thread doing the work, without sampling the asynchronous idle time as CPU.
struct SettingsIOTiming {
    #if DEBUG
    private static let enabled = CommandLine.arguments.contains("--settings-reload-bench")
        && !CommandLine.arguments.contains("--profile-settings")
    private let start = Self.enabled ? (CACurrentMediaTime(), ThreadCPU.milliseconds()) : nil
    #endif

    func finish(_ phase: String) {
        #if DEBUG
        guard let (wall, cpu) = start else { return }
        let wallTime = (CACurrentMediaTime() - wall) * 1000
        let cpuTime = ThreadCPU.milliseconds() - cpu
        print(String(format: "%@\t%@\t%.3f\t%.3f", phase, Thread.isMainThread ? "main" : "worker", wallTime, cpuTime))
        #endif
    }
}

#if DEBUG
/// Runs the application delegate and real native menu action with isolated settings and state files.
@MainActor enum SettingsReloadBench {
    private static let configText: String = {
        let defaults = Config()
        return ConfigText.header + "\n" + Config.keys.compactMap { key in
            defaults.text(forKey: key).map { "# \(key)=\($0)\n" }
        }.joined()
    }()

    nonisolated static var stateDirectory: URL? {
        guard CommandLine.arguments.contains("--settings-reload-bench") else { return nil }
        return Config.directory.appendingPathComponent("State", isDirectory: true)
    }

    static func prepare() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("loupe-settings-bench-\(getpid())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        setenv("LOUPE_CONFIG_DIR", root.path, 1)
        setenv("LOUPE_CACHE_DIR", root.appendingPathComponent("Cache").path, 1)
        setenv("LOUPE_DEBUG", "1", 1)
        setenv("LOUPE_GRAIN_PREFERENCES_SUITE", "local.loupe.settings-bench-grain", 1)
        setenv("LOUPE_DETECTOR_PREFERENCES_SUITE", "local.loupe.settings-bench-detector", 1)
        try configText.write(to: Config.fileURL, atomically: true, encoding: .utf8)
        try InputConfTemplate.text.write(to: Settings.shared.inputFileURL, atomically: true, encoding: .utf8)
        try "# Settings benchmark\ndetector=no\n".write(to: DetectorSetup.fileURL, atomically: true, encoding: .utf8)
        print("phase\tthread\twall_ms\tthread_cpu_ms")
        print("cold-launch")
    }

    static func run(_ delegate: AppDelegate) async throws {
        let quitProbe = CommandLine.arguments.contains("--quit-settings")
        defer { if !quitProbe { try? FileManager.default.removeItem(at: Config.directory) } }
        try await waitFor { delegate.sessions != nil && NSApp.windows.contains(where: \.isVisible) }
        try await Task.sleep(for: .milliseconds(500))
        guard let item = NSApp.mainMenu?.item(withTitle: "Zoom")?.submenu?.item(withTitle: "Enlarge Small Images in Fit"),
              let action = item.action else { throw Failure.missingMenu }
        let activation = Notification(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        if CommandLine.arguments.contains("--profile-settings") {
            for _ in 0..<350 {
                delegate.applicationDidBecomeActive(activation)
                guard NSApp.sendAction(action, to: item.target, from: item) else { throw Failure.missingMenu }
                try await Task.sleep(for: .milliseconds(18))
            }
            return
        }

        print("unchanged-return")
        delegate.applicationDidBecomeActive(activation)
        await Settings.shared.waitForFileWork()
        try await Task.sleep(for: .milliseconds(100))
        let replacementInput = InputConfTemplate.text + "\nf fit-height\n"
        let inputURL = Settings.shared.inputFileURL
        let replacementConfig = configText + "\nshow-blurry=no # external edit\n"
        try await Task.detached(priority: .utility) {
            try replacementConfig.write(to: Config.fileURL, atomically: true, encoding: .utf8)
            try replacementInput.write(to: inputURL, atomically: true, encoding: .utf8)
        }.value
        print("external-edit-return")
        delegate.applicationDidBecomeActive(activation)
        let expectedInput = InputMap(lines: InputConf.parse(replacementInput).lines)
        try await waitFor { Settings.shared.config.showBlurry == .no && Settings.shared.inputMap == expectedInput }

        print("five-rapid-menu-toggles")
        let initialValue = Settings.shared.config.fitUpscale
        for _ in 0..<5 {
            let timing = SettingsIOTiming()
            guard NSApp.sendAction(action, to: item.target, from: item) else { throw Failure.missingMenu }
            timing.finish("menu-handler")
        }
        try await waitFor { Settings.shared.config.fitUpscale != initialValue }
        await Settings.shared.waitForFileWork()
        let text = try String(contentsOf: Config.fileURL, encoding: .utf8)
        guard Config.parse(text).0.fitUpscale != initialValue, text.contains("show-blurry=no # external edit")
        else { throw Failure.unsaved }
        print("verified fit-upscale, manual comment and input.conf")

        let iconSize = NSSize(width: 12, height: 10)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 12, pixelsHigh: 10, bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let pixels = bitmap.bitmapData else { throw Failure.icon }
        memset(pixels, 255, bitmap.bytesPerRow * bitmap.pixelsHigh)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw Failure.icon }
        let iconDirectory = Settings.userIcons
        let iconName = "settings-bench"
        try await Task.detached(priority: .utility) {
            try FileManager.default.createDirectory(at: iconDirectory, withIntermediateDirectories: true)
            try png.write(to: iconDirectory.appendingPathComponent("\(iconName).png"))
            try (text + "\napp-icon=\(iconName)\n").write(to: Config.fileURL, atomically: true, encoding: .utf8)
        }.value
        print("external-icon-return")
        delegate.applicationDidBecomeActive(activation)
        await Settings.shared.waitForFileWork()
        guard Settings.shared.config.appIcon == iconName, NSApp.applicationIconImage?.size == iconSize,
              Settings.appIconChoice(iconName).file?.lastPathComponent == "\(iconName).png"
        else { throw Failure.icon }

        try await Task.detached(priority: .utility) {
            try text.write(to: Config.fileURL, atomically: true, encoding: .utf8)
        }.value
        print("external-bundle-icon-return")
        delegate.applicationDidBecomeActive(activation)
        await Settings.shared.waitForFileWork()
        guard Settings.shared.config.appIcon == AppIcon.bundle, let icon = NSApp.applicationIconImage,
              icon.size != iconSize else { throw Failure.icon }
        print("verified custom Dock icon and restored bundle icon")

        if quitProbe {
            let driver = QuitProbe()
            let denyFirstWrite = CommandLine.arguments.contains("--quit-settings-read-only")
            defer { withExtendedLifetime(driver) {} }
            guard let quit = NSApp.mainMenu?.items.first?.submenu?.item(withTitle: "Quit Loupe"),
                  let viewer = NSApp.windows.first(where: { $0.isVisible && $0.windowController is ViewerWindowController })
            else { throw Failure.missingMenu }
            quit.target = driver
            quit.action = #selector(QuitProbe.quitAfterEditing(_:))
            let configURL = Config.fileURL
            let originalStripHeight = Settings.shared.config.stripHeight
            if denyFirstWrite {
                try await Task.detached(priority: .utility) {
                    try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: configURL.path)
                }.value
            }
            try postQuitKey()
            if denyFirstWrite {
                try await waitFor { viewer.attachedSheet?.isVisible == true }
                let unchanged = await Task.detached(priority: .utility) {
                    Config.load(from: configURL).0.stripHeight == originalStripHeight
                }.value
                guard unchanged, let alert = viewer.attachedSheet else { throw Failure.unsaved }
                print("verified quit is waiting for the visible save-failure alert")
                try await Task.detached(priority: .utility) {
                    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: configURL.path)
                }.value
                viewer.endSheet(alert, returnCode: .alertFirstButtonReturn)
            }
            try await Task.sleep(for: .seconds(5))
            throw Failure.timedOut
        }
    }

    private static func postQuitKey() throws {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                           timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: NSApp.keyWindow?.windowNumber ?? 0, context: nil,
                                           characters: "q", charactersIgnoringModifiers: "q",
                                           isARepeat: false, keyCode: 12) else { throw Failure.missingMenu }
        NSApp.postEvent(event, atStart: true)
    }

    private static func waitFor(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !predicate() {
            guard ContinuousClock.now < deadline else { throw Failure.timedOut }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private enum Failure: Error { case missingMenu, timedOut, unsaved, icon }

    @MainActor private final class QuitProbe: NSObject {
        private var queued = false

        @objc func quitAfterEditing(_ sender: Any?) {
            if !queued {
                queued = true
                Settings.shared.setStripHeight(164)
                Settings.shared.setStripHeight(184)
                FileHandle.standardOutput.write(Data("quit-fixture\t\(Config.fileURL.path)\n".utf8))
            }
            NSApp.terminate(sender)
        }
    }
}
#endif
