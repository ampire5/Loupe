import AppKit
import LoupeCore

if CommandLine.arguments.contains("--native-folder-bench"),
   Bundle.main.object(forInfoDictionaryKey: "LoupeZoomLab") as? Bool == true {
    MainActor.assumeIsolated {
        NSApplication.shared.setActivationPolicy(CommandLine.arguments.contains("--navigation-probe") ? .accessory : .regular)
        Task { @MainActor in
            do { try await NativeFolderWindowBench.run(); exit(0) }
            catch { print("Native grid failure", error); exit(1) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) { exit(2) }
        NSApplication.shared.run()
    }
}

if let path = Bundle.main.object(forInfoDictionaryKey: "LoupeLearningBenchDirectory") as? String {
    MainActor.assumeIsolated {
        Task { @MainActor in await FramingLearningBench.run(directory: URL(fileURLWithPath: path)) }
        NSApplication.shared.run()
    }
}

if let i = CommandLine.arguments.firstIndex(of: "--framing-learning-bench"), CommandLine.arguments.count > i + 1 {
    let directory = URL(fileURLWithPath: CommandLine.arguments[i + 1])
    MainActor.assumeIsolated {
        Task { @MainActor in await FramingLearningBench.run(directory: directory) }
        NSApplication.shared.run()
    }
}

#if DEBUG
if let i = CommandLine.arguments.firstIndex(of: "--passive-bench"), CommandLine.arguments.count > i + 1 {
    MainActor.assumeIsolated {
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in
            do { try await PassiveBench.run(CommandLine.arguments[i+1]); exit(0) }
            catch { print("Passive bench failed", error); exit(1) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 230) { exit(2) }
        NSApplication.shared.run()
    }
}
if CommandLine.arguments.contains("--collection-web-bench") {
    MainActor.assumeIsolated {
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in
            do { try await CollectionWebBench.run(); exit(0) }
            catch { print("Collections web bench failed", error); exit(1) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 55) { exit(2) }
        NSApplication.shared.run()
    }
}
if CommandLine.arguments.contains("--library-bench") {
    MainActor.assumeIsolated {
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in
            do { try await LibraryBench.run(); exit(0) }
            catch { print("Library bench failed", error); exit(1) }
        }
        NSApplication.shared.run()
    }
}
if CinematicBench.wantsRun {
    MainActor.assumeIsolated {
        CinematicBench.makePhotoShowAdapter = { $0.photoShowBenchAdapter() }
        Task { @MainActor in await CinematicBench.run() }
        NSApplication.shared.run()
    }
}
if PhotoTransitionBench.wantsRun {
    MainActor.assumeIsolated {
        Task { @MainActor in await PhotoTransitionBench.run() }
        NSApplication.shared.run()
    }
}

if let index = CommandLine.arguments.firstIndex(of: "--pdf-bench"), CommandLine.arguments.count > index + 1 {
    let url = URL(fileURLWithPath: CommandLine.arguments[index + 1])
    MainActor.assumeIsolated {
        Task { @MainActor in await PDFReaderBench.run(url) }
        NSApplication.shared.run()
    }
}
if let index = CommandLine.arguments.firstIndex(of: "--pdf-page-visibility-bench"),
   CommandLine.arguments.count > index + 2 {
    let original = URL(fileURLWithPath: CommandLine.arguments[index + 1])
    let replacement = URL(fileURLWithPath: CommandLine.arguments[index + 2])
    MainActor.assumeIsolated {
        Task { @MainActor in await PDFPageVisibilityBench.run(original, replacement: replacement) }
        NSApplication.shared.run()
    }
}
if let index = CommandLine.arguments.firstIndex(of: "--recent-resume-bench"), CommandLine.arguments.count > index + 3 {
    let urls = CommandLine.arguments[(index + 1)...(index + 3)].map { URL(fileURLWithPath: $0).standardizedFileURL }
    MainActor.assumeIsolated {
        Task { @MainActor in await RecentResumeBench.run(first: urls[0], last: urls[1], pdf: urls[2]) }
        NSApplication.shared.run()
    }
}
if let index = CommandLine.arguments.firstIndex(of: "--subject-pan-bench"), CommandLine.arguments.count > index + 1 {
    let photo = URL(fileURLWithPath: CommandLine.arguments[index + 1]).standardizedFileURL
    MainActor.assumeIsolated {
        Task { @MainActor in await SubjectPanBench.run(photo) }
        NSApplication.shared.run()
    }
}
if let index = CommandLine.arguments.firstIndex(of: "--long-image-bench"), CommandLine.arguments.count > index + 3 {
    let urls = CommandLine.arguments[(index + 1)...(index + 3)].map { URL(fileURLWithPath: $0).standardizedFileURL }
    MainActor.assumeIsolated {
        Task { @MainActor in
            if ProcessInfo.processInfo.environment["LOUPE_PHOTO_TRANSITION_TRACE"] == "1" {
                Settings.shared.reloadInBackground()
                await Settings.shared.waitForFileWork()
            }
            await LongImageBench.run(scan: urls[0], normal: urls[1], panorama: urls[2])
        }
        NSApplication.shared.run()
    }
}
if let index = CommandLine.arguments.firstIndex(of: "--photo-comparison-bench"),
   CommandLine.arguments.count > index + 2 {
    let first = URL(fileURLWithPath: CommandLine.arguments[index + 1])
    let second = URL(fileURLWithPath: CommandLine.arguments[index + 2])
    MainActor.assumeIsolated {
        Task { @MainActor in await PhotoComparisonBench.run(first: first, second: second) }
        NSApplication.shared.run()
    }
}
if let index = CommandLine.arguments.firstIndex(of: "--strip-coverage-bench"),
   CommandLine.arguments.count > index + 2 {
    let first = URL(fileURLWithPath: CommandLine.arguments[index + 1])
    let last = URL(fileURLWithPath: CommandLine.arguments[index + 2])
    MainActor.assumeIsolated {
        Task { @MainActor in await StripCoverageBench.run(first: first, last: last) }
        NSApplication.shared.run()
    }
}
if CommandLine.arguments.contains("--file-view-history-bench") {
    MainActor.assumeIsolated {
        Task { @MainActor in
            if CommandLine.arguments.contains("--during-photo-transition") {
                Settings.shared.reloadInBackground()
                await Settings.shared.waitForFileWork()
            }
            await FileViewHistoryBench.run()
        }
        NSApplication.shared.run()
    }
}

#endif

// `Loupe --print-input-conf`: the input.conf template (every built-in binding, commented) on stdout, before any window;
// the installer makes the user's ~/.config/loupe/input.conf from it.
if CommandLine.arguments.dropFirst().contains("--print-input-conf") {
    print(InputConfTemplate.text, terminator: InputConfTemplate.text.hasSuffix("\n") ? "" : "\n")
    exit(0)
}

if CommandLine.arguments.contains("--photos-read-bench") {
    MainActor.assumeIsolated {
        Task { @MainActor in await PhotosReadBench.run() }
        NSApplication.shared.run()
    }
}

if CommandLine.arguments.contains("--smartzoom-bench") {
    MainActor.assumeIsolated { SmartZoomBench.run() }
}

if CommandLine.arguments.contains("--folder-slots-bench") {
    MainActor.assumeIsolated { FolderSlotsBench.run() }
}

if let i = CommandLine.arguments.firstIndex(of: "--zoom-carry-bench"), CommandLine.arguments.count > i + 1 {
    let folder = URL(fileURLWithPath: CommandLine.arguments[i + 1])
    MainActor.assumeIsolated {
        Task { @MainActor in await ZoomCarryBench.run(folder: folder) }
        NSApplication.shared.run()
    }
}

if let i = CommandLine.arguments.firstIndex(of: "--local-media-bench"), CommandLine.arguments.count > i + 2 {
    let root = URL(fileURLWithPath: CommandLine.arguments[i + 1])
    let scenario = CommandLine.arguments[i + 2]
    MainActor.assumeIsolated {
        Task { @MainActor in await LocalMediaBench.run(root: root, scenario: scenario) }
        NSApplication.shared.run()
    }
}

MainActor.assumeIsolated {
    #if DEBUG
    let settingsBench = CommandLine.arguments.contains("--settings-reload-bench")
    if settingsBench {
        do { try SettingsReloadBench.prepare() }
        catch {
            print("settings benchmark setup failed: \(error)")
            exit(1)
        }
    }
    #endif
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    #if DEBUG
    if settingsBench {
        Task { @MainActor in
            do { try await SettingsReloadBench.run(delegate); exit(0) }
            catch {
                print("settings benchmark failed: \(error)")
                exit(1)
            }
        }
    }
    #endif
    app.run()
}
