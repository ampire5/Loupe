import AppKit
import SlotModel
import LoupeCore
import LoupeRender
import LoupeSettings
import SettingsKit

extension Notification.Name {
    /// Posted on the main thread after every config push (a reload, a menu toggle, a strip resize), for window state
    /// that follows a key outside the strip (`strip-loading-indicator`).
    static let detectorProfilesChanged = Notification.Name("local.loupe.detectorProfilesChanged")
    static let settingsChanged = Notification.Name("local.loupe.settingsChanged")
    /// Posted on the main thread after a folder's saved values changed (`S`, `A`, a save as default), for every window:
    /// another one may show the same folder or one below it.
    static let folderSettingsChanged = Notification.Name("local.loupe.folderSettingsChanged")
    /// Posted on the main thread when a viewer window shows a photo from another folder (`object`: its controller).
    static let viewerFolderChanged = Notification.Name("local.loupe.viewerFolderChanged")
}

/// The app's current `Config` and input layout (`input.conf`), and the Zoom and Scaling menus that edit the config. The
/// files are read at launch and again whenever the app becomes active, so an edit made in a text editor takes effect on
/// switching back. Edits are visible before persistence and merge only their own keys into the latest file
/// (`ConfigText`), so hand-added stops and comments survive. Warnings go to stderr and,
/// with `config-warnings`, into every window (`ConfigWarningsOverlay`).
@MainActor final class Settings: NSObject, NSMenuItemValidation, NSMenuDelegate {
    static let shared: Settings = {
        #if DEBUG
        // The size bench commits real preferences while recreating controllers.
        if Bundle.main.bundleIdentifier == "local.loupe.mission41" || Bundle.main.bundleIdentifier == "local.loupe.tab-lab-40" || CommandLine.arguments.contains("--web-file-bench"),
           let fixture = ProcessInfo.processInfo.environment["LOUPE_WEB_PILOT_FIXTURE"] {
            let output = URL(fileURLWithPath: fixture, isDirectory: true).deletingLastPathComponent()
            return Settings(fileURL: output.appendingPathComponent("pilot-bench.conf"))
        }
        #endif
        return Settings()
    }()
    /// Native key checks use an isolated suite for the remembered grain choice.
    static let grainPreferences: UserDefaults = {
        if let suite = ProcessInfo.processInfo.environment["LOUPE_GRAIN_PREFERENCES_SUITE"],
           let preferences = UserDefaults(suiteName: suite) { return preferences }
        return .standard
    }()
    /// Benchmarks isolate remembered detector choices from the user's application preferences.
    static let detectorPreferences: UserDefaults = {
        if let suite = ProcessInfo.processInfo.environment["LOUPE_DETECTOR_PREFERENCES_SUITE"],
           let preferences = UserDefaults(suiteName: suite) { return preferences }
        return .standard
    }()

    private(set) var config = Config()
    /// The settings window's store, told which keys a reload changed; nil until the window is first opened.
    weak var settingsStore: ConfigSettingsStore?
    /// The process-wide cache, given its `CacheLimits` on every reload that changes them.
    var cache: ImageCache<MetalPyramidLoader>? {
        didSet { pushLimits() }
    }
    private var pushedLimits: CacheLimits?
    /// `pyramid-filter` as the cache's loader reads it at each upload; set on every reload, so photos uploaded after
    /// an edit get the new filter (pyramids already built keep theirs).
    var pyramidFilter: PyramidFilterSetting?
    /// The app's thumbnail store, given `thumb-size` and `thumb-cache-size` on every reload that changes them.
    /// Set right after it was made from the current config, so the first push is the next change.
    var thumbnails: ThumbnailStore? {
        didSet { pushedThumbnailSettings = (size: config.thumbSize, limit: config.thumbCacheBytes) }
    }
    private var pushedThumbnailSettings: (size: Int, limit: Int)?
    /// The app's per-folder values; every change is announced as `.folderSettingsChanged`, on the main thread.
    var folderSettings: FolderSettings? {
        didSet {
            // `set` / `clear` call it on their caller's thread, which is the main one for the viewer's keys.
            folderSettings?.onChange = {
                guard Thread.isMainThread else {
                    DispatchQueue.main.async { NotificationCenter.default.post(name: .folderSettingsChanged, object: nil) }
                    return
                }
                NotificationCenter.default.post(name: .folderSettingsChanged, object: nil)
            }
        }
    }
    /// Every window's strip, told the strip keys on every reload.
    private let strips = NSHashTable<StripController>.weakObjects()
    /// `loupe.conf` (`Config.fileURL`, which `LOUPE_CONFIG_DIR` moves).
    let fileURL: URL
    /// `input.conf`, next to loupe.conf (so `LOUPE_CONFIG_DIR` moves both).
    var inputFileURL: URL { fileURL.deletingLastPathComponent().appendingPathComponent(InputConf.fileName) }
    /// The effective keyboard and mouse layout: the built-in one with `input.conf` on top, made again on every reload.
    /// The viewer's keys, the menus' key equivalents and the cheat sheet read it.
    private(set) var inputMap = InputMap.standard
    private(set) var inputText: String?
    private let fileQueue = DispatchQueue(label: "local.loupe.settings.files", qos: .utility)
    private let readSnapshot: @Sendable (URL, SettingsFileSnapshot.DetectorPreferences) -> SettingsFileSnapshot
    typealias ConfigWriter = @Sendable ([String: SettingsConfigEdit], URL, Config) throws -> SettingsConfigFile.Document
    private let writeConfig: ConfigWriter
    private let detectorDefaults: UserDefaults
    private var acceptedSnapshot = SettingsFileSnapshot.empty
    private var snapshotRevision: UInt64 = 0
    /// One worker operation at a time, with pending config edits coalesced by key.
    private var reloadTask: Task<Void, Never>?
    private var reloadRequested = false
    private var reading = false
    private var fileRevision: UInt64 = 0
    private var acceptsFileChanges = true
    private var pendingWrites = WriteBatch()
    private var activeWrites: [String: SettingsConfigEdit] = [:]
    private var temporaryValues: [String: String] = [:]
    private var failedQuitEdits: [String: SettingsConfigEdit] = [:]
    private var quitWriteError: Error?
    var configWriteFailed: (([String], Error) -> Void)?

    enum SaveResult: Equatable { case saved, failed, superseded }
    private struct SaveReceipt {
        let values: [String: String]
        let finish: (SaveResult) -> Void
    }

    private struct WriteBatch {
        var edits: [String: SettingsConfigEdit] = [:]
        var receipts: [[String]: SaveReceipt] = [:]
    }
    /// The `app-icon` last put in the Dock; nil until the first reload (the bundle's icon is showing).
    private var appliedIcon: String?
    private var resolvedIconChoice: IconChoice?
    private var iconCompilation: Task<Void, Never>?
    private var pendingIconPackage: (choice: String, url: URL, revision: UInt64)?
    private var iconRevision: UInt64 = 0
    /// The files' problems as of the last reload (what `Config.parse` reported, then `InputConf.parse`), for the
    /// windows' overlay; it is also what was last printed, so re-reading unchanged files on every activation stays
    /// quiet.
    private(set) var warnings: [String] = []

    /// `P`'s value of `pan-indicators` for this session, in every window, over loupe.conf's (M4b spec §5.4); nil:
    /// loupe.conf's. A reload keeps it; `⇧P` saves it and clears it.
    private(set) var panIndicatorsOverride: PanIndicatorMode?
    private var panIndicatorsRevision: UInt64 = 0
    /// What the windows draw the pan indicators with.
    var panIndicators: PanIndicatorMode { panIndicatorsOverride ?? config.panIndicators }

    /// The checkbox stops, by menu item tag.
    private static let menuStops: [ZoomStop] = [.fitWidth, .fitHeight, .percent(100)]

    init(fileURL: URL = Config.fileURL,
         detectorDefaults: UserDefaults? = nil,
         writeConfig: @escaping ConfigWriter = SettingsConfigFile.write,
         readSnapshot: @escaping @Sendable (URL, SettingsFileSnapshot.DetectorPreferences) -> SettingsFileSnapshot
            = SettingsFileSnapshot.read) {
        self.fileURL = fileURL
        self.detectorDefaults = detectorDefaults ?? Self.detectorPreferences
        self.readSnapshot = readSnapshot
        self.writeConfig = writeConfig
        super.init()
    }

    /// The file worker has already read/resolved this setup. Updating profiles needs no synchronous file I/O.
    func adoptDetectorProfiles(_ setup: DetectorSetup) {
        if reloadTask != nil { reloadInBackground() }
        let previous = config
        var updated = setup
        updated.model = config.detectorSetup.model
        updated.installed = config.detectorSetup.installed
        acceptedSnapshot.document.config.detectorSetup = updated
        acceptedSnapshot.defaults.detectorSetup = updated
        snapshotRevision &+= 1
        config.detectorSetup = updated
        SubjectFraming.detector = DetectorFraming(updated)
        settingsStore?.configDidReload(from: previous)
        NotificationCenter.default.post(name: .detectorProfilesChanged, object: nil)
    }

    /// `pushToStrips: false` is for a caller that is about to change the config and pushes the result itself;
    /// `applyingIcon: false` (the launch) leaves the Dock icon to a later `applyAppIcon`.
    func reload(pushToStrips: Bool = true, applyingIcon: Bool = true) {
        fileRevision &+= 1
        reloadRequested = false
        apply(readSnapshot(fileURL, detectorPreferences), pushToStrips: pushToStrips, applyingIcon: applyingIcon)
    }

    /// Re-read all three files without waiting on the main thread. An older read is never applied after a newer
    /// request or a foreground change that already loaded current settings.
    func reloadInBackground() {
        guard acceptsFileChanges else { return }
        fileRevision &+= 1
        reloadRequested = true
        startFileWork()
    }

    private func startFileWork() {
        guard reloadTask == nil else { return }
        reloadTask = Task {
            while reloadRequested || !pendingWrites.edits.isEmpty {
                if !pendingWrites.edits.isEmpty {
                    let batch = pendingWrites
                    pendingWrites = WriteBatch()
                    activeWrites = batch.edits
                    await persist(batch)
                    continue
                }
                reloadRequested = false
                reading = true
                let revision = fileRevision
                let url = fileURL, preferences = detectorPreferences, read = readSnapshot
                let previousIcon = appliedIcon
                let (snapshot, icon) = await performFileWork {
                    let snapshot = read(url, preferences)
                    let choice = snapshot.config.appIcon
                    let icon = choice == previousIcon ? nil : Self.prepareIcon(choice, restoringBundle: previousIcon != nil)
                    return (snapshot, icon)
                }
                reading = false
                guard revision == fileRevision else { continue }
                // A tab can remember a detector choice without reloading loupe.conf, and launch can set the
                // initial Dock icon while the file read is in flight.
                guard preferences == detectorPreferences,
                      previousIcon == appliedIcon || snapshot.config.appIcon == appliedIcon else {
                    reloadRequested = true
                    continue
                }
                apply(snapshot, pushToStrips: true, applyingIcon: false, preparedIcon: icon)
            }
            reloadTask = nil
        }
    }

    func waitForFileWork() async {
        await reloadTask?.value
    }

    /// The binding editor has already written this text. Update the active shortcuts in the same action.
    func adoptInputText(_ text: String) {
        fileRevision &+= 1
        if reading { reloadRequested = true }
        let parsed = InputConf.parse(text)
        inputMap = InputMap(lines: parsed.lines)
        inputText = text
        acceptedSnapshot.inputMap = inputMap
        acceptedSnapshot.inputText = text
        acceptedSnapshot.inputWarnings = parsed.warnings
        applyFileConfig(from: config, pushToStrips: true)
    }

    /// The caller commits the Settings window's active draft first. Quit waits for queued edits to reach disk.
    func stopFileWorkForQuit() -> Task<Void, Never>? {
        acceptsFileChanges = false
        reloadRequested = false
        fileRevision &+= 1
        quitWriteError = nil
        pendingWrites.edits.merge(failedQuitEdits) { current, _ in current }
        failedQuitEdits.removeAll()
        if !pendingWrites.edits.isEmpty { startFileWork() }
        return activeWrites.isEmpty && pendingWrites.edits.isEmpty ? nil : reloadTask
    }

    /// Failed quit writes stay available while AppKit waits for the user's retry or discard decision.
    func quitWriteFailure() -> (keys: [String], error: Error)? {
        guard let quitWriteError, !failedQuitEdits.isEmpty else { return nil }
        return (failedQuitEdits.keys.sorted(), quitWriteError)
    }

    private func performFileWork<T: Sendable>(_ work: @Sendable @escaping () -> T) async -> T {
        await withCheckedContinuation { completion in
            fileQueue.async { completion.resume(returning: work()) }
        }
    }

    private var detectorPreferences: SettingsFileSnapshot.DetectorPreferences {
        .init(selectedModel: detectorDefaults.string(forKey: DetectorModelCatalog.selectionKey),
              lastProfile: detectorDefaults.dictionary(forKey: ZoomKeys.lastProfileKey) as? [String: String])
    }

    private func apply(_ snapshot: SettingsFileSnapshot, pushToStrips: Bool, applyingIcon: Bool,
                       preparedIcon: PreparedIcon? = nil) {
        acceptedSnapshot = snapshot
        snapshotRevision &+= 1
        temporaryValues.removeAll()
        let stateUpdate = SettingsIOTiming()
        SubjectFraming.detector = DetectorFraming(snapshot.config.detectorSetup)
        let previous = config
        config = liveFileConfig()
        inputMap = snapshot.inputMap
        inputText = snapshot.inputText
        GrainToggle.remember(config.grain, preferences: Self.grainPreferences)
        if config.deband != .off, Self.grainPreferences.string(forKey: "deband.lastEnabledMode") != config.deband.rawValue {
            Self.grainPreferences.set(config.deband.rawValue, forKey: "deband.lastEnabledMode")
        }
        stateUpdate.finish("config-state")
        applyFileConfig(from: previous, pushToStrips: pushToStrips, applyingIcon: applyingIcon,
                        preparedIcon: preparedIcon)
        SettingsPanel.inputFileDidReload(snapshot.inputText, from: inputFileURL)
    }

    private func applyFileConfig(from previous: Config, pushToStrips: Bool, applyingIcon: Bool = false,
                                 preparedIcon: PreparedIcon? = nil) {
        let apply = SettingsIOTiming()
        let found = acceptedSnapshot.warnings
        if found != warnings {
            warnings = found
            if !found.isEmpty {
                fileQueue.async {
                    for warning in found { FileHandle.standardError.write(Data("loupe: \(warning)\n".utf8)) }
                }
            }
        }
        pushLimits()
        pyramidFilter?.set(config.pyramidFilter)
        JXLSetting.shared.options = JXLOptions(config: config)
        pushThumbnailSettings()
        applyAppearance()
        if let preparedIcon { applyAppIcon(preparedIcon, choice: config.appIcon) }
        else if applyingIcon { applyAppIcon() }
        apply.finish("config-apply")
        let notify = SettingsIOTiming()
        if pushToStrips { pushToAllStrips() }
        settingsStore?.configDidReload(from: previous)
        notify.finish("config-notify")
    }

    private func liveFileConfig() -> Config {
        var next = acceptedSnapshot.config
        for (key, value) in temporaryValues { _ = next.set(key, value) }
        for edits in [activeWrites, pendingWrites.edits] {
            for (key, edit) in edits where edit.preview {
                edit.apply(key: key, to: &next, defaults: acceptedSnapshot.defaults)
            }
        }
        return next
    }

    private func publishFileChanges(preparedIcon: PreparedIcon? = nil) {
        let previous = config
        config = liveFileConfig()
        applyFileConfig(from: previous, pushToStrips: config != previous || warnings != acceptedSnapshot.warnings,
                        preparedIcon: preparedIcon)
    }

    private func persist(_ batch: WriteBatch) async {
        var revision = snapshotRevision
        let defaults = acceptedSnapshot.defaults
        let url = fileURL, write = writeConfig
        let oldIcon = appliedIcon
        let edits = batch.edits
        let requestedIcon = edits["app-icon"]
        let (result, hardware, icon) = await performFileWork {
            do {
                let document = try write(edits, url, defaults)
                let choice = document.config.appIcon
                let icon = choice == oldIcon ? nil : Self.prepareIcon(choice, restoringBundle: oldIcon != nil)
                return (Result<SettingsConfigFile.Document, Error>.success(document),
                        HardwareAdvice.warnings(for: document.config, on: .current), icon)
            } catch {
                let icon: PreparedIcon?
                if let requestedIcon, requestedIcon.keepOnFailure, case .value(let choice) = requestedIcon.replacement {
                    icon = Self.prepareIcon(choice, restoringBundle: oldIcon != nil)
                } else {
                    icon = nil
                }
                return (.failure(error), [], icon)
            }
        }
        switch result {
        case .success(let document):
            var publication = (document, hardware, icon)
            // Profile editor commits can update the detector defaults during the write. Parse against their latest
            // state before telling a caller it can clear its folder or session override.
            while revision != snapshotRevision {
                revision = snapshotRevision
                let defaults = acceptedSnapshot.defaults, oldIcon = appliedIcon
                publication = await performFileWork {
                    let (config, warnings) = Config.load(from: url, defaults: defaults)
                    let choice = config.appIcon
                    let icon = choice == oldIcon ? nil : Self.prepareIcon(choice, restoringBundle: oldIcon != nil)
                    return (.init(config: config, warnings: warnings),
                            HardwareAdvice.warnings(for: config, on: .current), icon)
                }
            }
            activeWrites = [:]
            temporaryValues.removeAll()
            acceptedSnapshot.document = publication.0
            acceptedSnapshot.hardwareWarnings = publication.1
            publishFileChanges(preparedIcon: publication.2)
            for receipt in batch.receipts.values {
                let current = receipt.values.allSatisfy { key, value in
                    pendingWrites.edits[key] == nil && config.text(forKey: key) == value
                }
                receipt.finish(current ? .saved : .superseded)
            }
        case .failure(let error):
            activeWrites = [:]
            if !acceptsFileChanges {
                quitWriteError = error
                for (key, edit) in batch.edits where pendingWrites.edits[key] == nil {
                    failedQuitEdits[key] = edit
                }
            }
            var unsaved = acceptedSnapshot.config
            for (key, edit) in batch.edits where edit.keepOnFailure {
                edit.apply(key: key, to: &unsaved, defaults: acceptedSnapshot.defaults)
                temporaryValues[key] = unsaved.text(forKey: key)
            }
            publishFileChanges(preparedIcon: icon)
            let keys = batch.edits.keys.sorted()
            fileQueue.async {
                FileHandle.standardError.write(Data("loupe: could not save \(url.path): \(error.localizedDescription)\n".utf8))
            }
            let reportedByReceipt = Set(batch.receipts.values.flatMap { $0.values.keys })
            if keys.contains(where: { !reportedByReceipt.contains($0) }) { configWriteFailed?(keys, error) }
            for receipt in batch.receipts.values { receipt.finish(.failed) }
        }
    }

    private func pushToAllStrips() {
        GrainToggle.remember(config.grain, preferences: Self.grainPreferences)
        if config.deband != .off, Self.grainPreferences.string(forKey: "deband.lastEnabledMode") != config.deband.rawValue {
            Self.grainPreferences.set(config.deband.rawValue, forKey: "deband.lastEnabledMode")
        }
        for strip in strips.allObjects { strip.apply(config) }
        NotificationCenter.default.post(name: .settingsChanged, object: nil)
    }

    func addStrip(_ strip: StripController) { strips.add(strip) }

    private func pushThumbnailSettings() {
        guard let thumbnails else { return }
        let settings = (size: config.thumbSize, limit: config.thumbCacheBytes)
        guard pushedThumbnailSettings.map({ $0 != settings }) ?? true else { return }
        pushedThumbnailSettings = settings
        Task { await thumbnails.setSettings(thumbSize: settings.size, limitBytes: settings.limit) }
    }

    /// `appearance`: the whole app's light or dark look (`nil`: follow macOS). Cheap when unchanged.
    func applyAppearance() {
        let appearance = config.appearance.prefersDark.flatMap { NSAppearance(named: $0 ? .darkAqua : .aqua) }
        if NSApp.appearance != appearance { NSApp.appearance = appearance }
    }

    /// `app-icon`: a picture from ~/.config/loupe/icons, a bundled alternate (`AppIcons/<name>.icns`, compiled by
    /// make-app.sh from Resources/Icons/Alternates) or a file path; `owl` with no file of that name is the bundle's
    /// icon. Only the running app's Dock icon changes; Finder keeps the bundle's. A missing picture (`swift run` has
    /// no bundle) keeps the current icon and says so once.
    func applyAppIcon() {
        let choice = config.appIcon
        guard choice != appliedIcon else { return }
        applyAppIcon(Self.prepareIcon(choice, restoringBundle: appliedIcon != nil), choice: choice)
    }

    private enum PreparedIcon: Sendable {
        case file(URL, Data)
        case package(URL)
        case bundle(URL?, Data?)
        case missing
    }

    private nonisolated static func prepareIcon(_ choice: String, restoringBundle: Bool) -> PreparedIcon {
        let timing = SettingsIOTiming()
        defer { timing.finish("app-icon-read") }
        if let url = appIconURL(choice), let data = try? Data(contentsOf: url), NSImage(data: data) != nil {
            return .file(url, data)
        }
        if let package = iconPackage(choice) { return .package(package) }
        guard choice == AppIcon.bundle else { return .missing }
        let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
        // At launch the bundle's icon is already showing. Setting nil does not bring it back on macOS 26 (the Dock
        // keeps the alternate), so the bundle's icon is set explicitly, at 512 pt: NSWorkspace's image is 32 pt,
        // which the Dock and Cmd-Tab got as a pixelated bitmap.
        guard restoringBundle else { return .bundle(url, nil) }
        if let url, let data = try? Data(contentsOf: url) { return .bundle(url, data) }
        let icon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        icon.size = NSSize(width: 512, height: 512)
        return .bundle(nil, icon.tiffRepresentation)
    }

    private func applyAppIcon(_ prepared: PreparedIcon, choice: String) {
        guard choice != appliedIcon else { return }
        appliedIcon = choice
        iconRevision &+= 1
        pendingIconPackage = nil
        switch prepared {
        case .file(let url, let data):
            resolvedIconChoice = IconChoice(word: choice, file: url)
            setDockIcon(data)
        case .bundle(let url, let data):
            resolvedIconChoice = IconChoice(word: choice, file: url)
            if let data { setDockIcon(data) }
        case .package(let url):
            resolvedIconChoice = IconChoice(word: choice)
            compileAppIcon(choice, at: url)
        case .missing:
            resolvedIconChoice = IconChoice(word: choice)
            fileQueue.async {
                FileHandle.standardError.write(Data("loupe: app-icon=\(choice): no such picture (looked in \(Self.userIcons.path) and the app bundle)\n".utf8))
            }
        }
    }

    private func setDockIcon(_ data: Data) {
        let decode = SettingsIOTiming()
        let image = NSImage(data: data)
        decode.finish("app-icon-construct")
        guard let image else { return }
        let update = SettingsIOTiming()
        NSApp.applicationIconImage = image
        update.finish("app-icon-appkit")
    }

    private func compileAppIcon(_ choice: String, at url: URL) {
        pendingIconPackage = (choice, url, iconRevision)
        guard iconCompilation == nil else { return }
        iconCompilation = Task {
            while let next = pendingIconPackage {
                pendingIconPackage = nil
                let compiled = await Task.detached(priority: .utility) { await IconPackage.compile(next.url) }.value
                guard let compiled, iconRevision == next.revision, config.appIcon == next.choice else { continue }
                let data = await performFileWork { try? Data(contentsOf: compiled) }
                guard let data, iconRevision == next.revision, config.appIcon == next.choice,
                      let image = NSImage(data: data) else { continue }
                resolvedIconChoice = IconChoice(word: next.choice, file: compiled)
                NSApp.applicationIconImage = image
            }
            iconCompilation = nil
        }
    }

    /// View › App Icon… (⌃⌥⌘I): the picker window (SettingsKit) of `appIconChoices`; a click is applied at once and
    /// written to loupe.conf like a menu toggle.
    private lazy var iconPicker = IconPickerWindowController(
        choices: { Self.appIconChoices() },
        folder: Self.userIcons,
        current: { [unowned self] in config.appIcon },
        onPick: { [unowned self] word in change("app-icon") { $0.appIcon = word } })

    @objc func showIconPicker(_ sender: Any?) { iconPicker.show() }

    /// Where your own `app-icon` pictures go: ~/.config/loupe/icons/<name>.icns, .png or .icon (Icon Composer).
    nonisolated static var userIcons: URL { Config.directory.appendingPathComponent("icons", isDirectory: true) }

    /// The file for an `app-icon` value: the path itself, else the user's picture of that name, else the bundled one.
    /// A `.icon` package gives its compiled .icns, nil until it is compiled (`iconPackage`, `IconPackage.compile`).
    nonisolated static func appIconURL(_ value: String) -> URL? {
        let files = FileManager.default
        if let package = iconPackage(value) { return IconPackage.compiled(package) }
        if AppIcon.isPath(value) {
            let path = (value as NSString).expandingTildeInPath
            return files.fileExists(atPath: path) ? URL(fileURLWithPath: path) : nil
        }
        for ext in ["icns", "png"] {
            let url = userIcons.appendingPathComponent("\(value).\(ext)")
            if files.fileExists(atPath: url.path) { return url }
        }
        return Bundle.main.url(forResource: value, withExtension: "icns", subdirectory: "AppIcons")
    }

    /// The Icon Composer package an `app-icon` value names: a path to a `.icon`, or ~/.config/loupe/icons/<name>.icon
    /// when there is no <name>.icns or .png (those go first, as before).
    nonisolated static func iconPackage(_ value: String) -> URL? {
        if AppIcon.isPath(value) {
            let url = URL(fileURLWithPath: (value as NSString).expandingTildeInPath)
            return IconPackage.isPackage(url) ? url : nil
        }
        let files = FileManager.default
        guard !["icns", "png"].contains(where: { files.fileExists(atPath: userIcons.appendingPathComponent("\(value).\($0)").path) })
        else { return nil }
        let url = userIcons.appendingPathComponent("\(value).\(IconPackage.pathExtension)", isDirectory: true)
        return IconPackage.isPackage(url) ? url : nil
    }

    /// The `app-icon` pictures: built-ins, loose files, one pack for each folder in ~/.config/loupe/icons, and the
    /// current path if it is outside those. The grid makes each thumbnail at its size, off the main thread.
    static func appIconChoices() -> [IconChoice] {
        var words = [AppIcon.bundle]
        words += AppIcon.alternates.filter {
            Bundle.main.url(forResource: $0, withExtension: "icns", subdirectory: "AppIcons") != nil
        }
        let files = (try? FileManager.default.contentsOfDirectory(at: userIcons, includingPropertiesForKeys: nil)) ?? []
        let extensions = ["png", "icns", "jpg", "jpeg", "heic", "tif", "tiff", IconPackage.pathExtension]
        let own = files.filter { ["png", "icns", IconPackage.pathExtension].contains($0.pathExtension.lowercased()) }
            .map { $0.deletingPathExtension().lastPathComponent.lowercased() }
            .filter { !$0.isEmpty }
        var choices = words.map {
            IconChoice(word: $0, file: iconFile($0), section: "Built-in")
        }
        for name in Set(own).sorted() where !words.contains(name) {
            choices.append(IconChoice(word: name, file: iconFile(name), section: "Yours"))
        }

        let packs = files.filter {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true && !IconPackage.isPackage($0)
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        for pack in packs {
            let contents = (try? FileManager.default.contentsOfDirectory(at: pack, includingPropertiesForKeys: nil)) ?? []
            for file in contents.filter({ extensions.contains($0.pathExtension.lowercased()) })
                .sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
                let path = file.standardizedFileURL.path
                choices.append(IconChoice(word: path, file: iconFile(path), section: pack.lastPathComponent,
                                          pack: pack.standardizedFileURL.path))
            }
        }

        let current = shared.config.appIcon
        if AppIcon.isPath(current), !choices.contains(where: { $0.word == current }) {
            choices.append(IconChoice(word: current, file: iconFile(current), section: "Other"))
        }
        return choices
    }

    /// One `app-icon` value's picture, for the settings row: its file only, without reading the folder and its packs
    /// as `appIconChoices` does (~900 files: 20–25 ms of the main thread on an M4 Max).
    static func appIconChoice(_ value: String) -> IconChoice {
        if let cached = shared.resolvedIconChoice, cached.word == value { return cached }
        return IconChoice(word: value, file: iconFile(value))
    }

    /// The picture file of an `app-icon` value: its file (`appIconURL`), or for `owl` the bundle's own icon. An Icon
    /// Composer package not compiled yet has none: it is compiled now, and shows the next time the grid reads it.
    private static func iconFile(_ value: String) -> URL? {
        if appIconURL(value) == nil, let package = iconPackage(value) {
            Task { _ = await IconPackage.compile(package) }
            return nil
        }
        return appIconURL(value)
            ?? (value == AppIcon.bundle ? Bundle.main.url(forResource: "AppIcon", withExtension: "icns") : nil)
    }

    private func pushLimits() {
        guard let cache else { return }
        let limits = CacheLimits(config: config)
        guard limits != pushedLimits else { return }
        pushedLimits = limits
        Task { await cache.setLimits(limits) }
    }

    /// The Zoom menu itself, whose Keep Zoom and Position checkmark follows the main window each time it opens.
    private final class ZoomTopMenu: NSMenu {}

    /// Zoom: the viewer's zoom keys; Keep Zoom and Position (`L`, the main window's folder value) and its ⇧L, and
    /// Enlarge Small Images in Fit (M4b spec §4.4); then the Zoom Stops section (Fit Width, Fit Height, 100 %, Haptic
    /// Feedback). The checkboxes without a key write loupe.conf.
    func makeZoomMenu() -> NSMenu {
        let menu = ZoomTopMenu(title: "Zoom")
        menu.delegate = self   // `menuHasKeyEquivalent`
        let keys: [(String, KeyAction)] = [
            ("Fit", .fit), ("Actual Size", .actual100), ("200 %", .actual200), ("400 %", .actual400),
            ("Fit Width", .fitWidth), ("Fit Height", .fitHeight), ("Fill", .fill), ("Fit ↔ 100 %", .toggleFitActual),
            ("Zoom In", .zoomIn), ("Zoom Out", .zoomOut), ("Apply SmartZoom Auto", .zoomSubject),
            ("Fill on Subject", .fillSubject),
        ]
        for (title, action) in keys { menu.addItem(.viewerKey(title, action)) }
        menu.addItem(.viewerKey("Neural Upscale", .toggleNeuralUpscale))
        menu.addItem(.viewerKey("Show Original", .toggleUpscaleOriginal))
        menu.addItem(.viewerKey("Save Neural Upscale as Default", .saveNeuralUpscale))
        menu.addItem(.separator())
        menu.addItem(.viewerKey("Cycle Zoom Stop Mode", .cycleZoomStops))
        menu.addItem(.viewerKey("Save Zoom Stops as Default", .saveZoomStops))
        menu.addItem(.viewerKey("Keep Manual Zoom and Position", .toggleKeepZoom))
        menu.addItem(.viewerKey("Save Manual Zoom Keeping as Default", .saveKeepZoom))
        menu.addItem(.viewerKey("Manual Zoom Carry (Share, Scale, Screen)", .toggleZoomCarry))
        menu.addItem(.viewerKey("Save Zoom Keeping as Default", .saveZoomCarry))
        // Smart zoom (spec §3.2): each group a folder value, ticked in `menuNeedsUpdate`; the main window writes it.
        for group in SmartZoomMenu.groups {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: group.title))
            for choice in group.choices {
                let item = NSMenuItem(title: choice.title, action: #selector(ViewerWindowController.chooseSmartZoom(_:)),
                                      keyEquivalent: "")
                item.identifier = NSUserInterfaceItemIdentifier("smart-zoom|\(group.key)|\(choice.value)")
                menu.addItem(item)
            }
        }
        // The custom detector (docs/detector.md): on or off, and detector.conf's modes, put in by `menuNeedsUpdate`
        // after the switch (the file is read again with the settings); its header says why it cannot be used.
        menu.addItem(.separator())
        let detector = NSMenuItem.sectionHeader(title: "Custom Detector")
        detector.tag = Self.detectorHeaderTag
        menu.addItem(detector)
        menu.addItem(.viewerKey("Detector On / Next Mode", .cycleDetectorMode))
        // The modes go here.
        let off = NSMenuItem(title: "Detector Off", action: #selector(ViewerWindowController.turnDetectorOff(_:)),
                             keyEquivalent: "")
        menu.addItem(off)
        menu.addItem(.viewerKey("Save Size for This Mode", .saveDetectorSize))
        menu.addItem(.viewerKey("Next Target", .nextTarget))
        for (title, selector, key, advance) in [
            ("Confirm Comfortable Detail View", #selector(ViewerWindowController.saveDetailCrop(_:)), "1", false),
            ("Confirm Overview Composition", #selector(ViewerWindowController.saveOverviewCrop(_:)), "2", false),
            ("Confirm Detail and Next Photo", #selector(ViewerWindowController.saveDetailCropAndNext(_:)), "1", true),
            ("Confirm Overview and Next Photo", #selector(ViewerWindowController.saveOverviewCropAndNext(_:)), "2", true)
        ] {
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
            item.identifier = .init("framing.save")
            item.keyEquivalentModifierMask = advance ? [.option, .shift] : [.option]
            menu.addItem(item)
        }
        menu.addItem(NSMenuItem(title: "Undo Last Framing Feedback", action: #selector(ViewerWindowController.undoFramingFeedback(_:)), keyEquivalent: ""))
        menu.addItem(.viewerKey("Object Feedback under Pointer…", .showFramingFeedback))
        menu.addItem(.viewerKey("Switch Detail / Overview", .toggleFramingIntent))
        menu.addItem(NSMenuItem(title: "Save Reference Crop", action: #selector(ViewerWindowController.saveFramingReference(_:)), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Learn from Reference Crops…", action: #selector(ViewerWindowController.showFramingLearning(_:)), keyEquivalent: ""))
        // The keys and these choices are the tab's (`ViewerWindowController.tabZoomValues`): ⌥L keeps them for the
        // folder, the item below for every folder.
        menu.addItem(.viewerKey("Save Active Zoom Settings for This Folder", .rememberZoom))
        for (title, selector) in [
            ("Save Manual Zoom for This Folder", #selector(ViewerWindowController.saveManualZoomFolder(_:))),
            ("Save SmartZoom for This Folder", #selector(ViewerWindowController.saveSmartZoomFolder(_:))),
            ("Save Manual Zoom as Default", #selector(ViewerWindowController.saveManualZoomDefaults(_:))),
            ("Save SmartZoom as Default", #selector(ViewerWindowController.saveSmartZoomDefaults(_:)))
        ] { menu.addItem(NSMenuItem(title: title, action: selector, keyEquivalent: "")) }
        menu.addItem(.separator())
        let upscale = menu.addItem(withTitle: "Enlarge Small Images in Fit", action: #selector(toggleFitUpscale(_:)),
                                   keyEquivalent: "")
        upscale.target = self
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "Zoom Stops"))
        for (tag, title) in ["Fit Width", "Fit Height", "100 %"].enumerated() {
            let item = menu.addItem(withTitle: title, action: #selector(toggleZoomStop(_:)), keyEquivalent: "")
            item.target = self
            item.tag = tag
        }
        let haptics = menu.addItem(withTitle: "Haptic Feedback", action: #selector(toggleHaptics(_:)), keyEquivalent: "")
        haptics.target = self
        return menu
    }

    /// Plain viewer keys remain display-only here, so other windows keep their typing keys.
    /// Explicit modified crop commands use the key viewer only, never a viewer behind a sheet/window.
    func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>,
                              action: UnsafeMutablePointer<Selector?>) -> Bool {
        guard let viewer = NSApp.keyWindow?.windowController as? ViewerWindowController,
              NSApp.keyWindow?.attachedSheet == nil,
              !(NSApp.keyWindow?.firstResponder is NSTextInputClient),
              let item = Self.framingShortcut(in: menu, event: event), viewer.validateMenuItem(item) else { return false }
        target.pointee = viewer; action.pointee = item.action
        return true
    }
    static func framingShortcut(in menu: NSMenu, event: NSEvent) -> NSMenuItem? {
        guard event.type == .keyDown, !event.isARepeat else { return nil }
        // Match physical digits regardless of Option/Shift symbols or the active keyboard layout.
        let key: String
        switch event.keyCode { case 18: key = "1"; case 19: key = "2"; default: return nil }
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        return menu.items.first { $0.identifier?.rawValue == "framing.save"
            && $0.keyEquivalent == key && $0.keyEquivalentModifierMask == flags }
    }

    /// The tags of the Zoom menu's Custom Detector header and of its mode items, made again each time it opens.
    private static let detectorHeaderTag = 2, detectorModeTag = 3

    /// The Custom Detector section: its header (`DetectorMenu.header`), a radio per mode of detector.conf after the `M`
    /// item with the window's mode ticked while the detector frames; the modes are disabled while it cannot frame.
    private func updateDetectorItems(_ menu: NSMenu, _ effective: Config) {
        for item in menu.items where item.tag == Self.detectorModeTag { menu.removeItem(item) }
        menu.items.first { $0.tag == Self.detectorHeaderTag }?.title = DetectorMenu.header(effective.detectorSetup)
        guard let toggle = menu.items.firstIndex(where: { ($0.representedObject as? String) == KeyAction.cycleDetectorMode.rawValue })
        else { return }
        let active = ZoomRules(config: effective).detector
        for (i, mode) in effective.detectorSetup.modes.enumerated() {
            let item = NSMenuItem(title: mode.name, action: #selector(ViewerWindowController.chooseDetectorMode(_:)),
                                  keyEquivalent: "")
            // An identifier, not `representedObject`: a mode named as a key action would read as one (`refreshShownKeys`).
            item.identifier = NSUserInterfaceItemIdentifier("detector-mode|\(mode.name)")
            item.tag = Self.detectorModeTag
            item.indentationLevel = 1
            item.toolTip = DetectorMenu.tip(mode)
            item.state = active?.name == mode.name ? .on : .off
            menu.insertItem(item, at: toggle + 1 + i)
        }
    }

    /// The Scaling menu itself, whose radio sections are made again each time it opens.
    private final class ScalingTopMenu: NSMenu {}

    /// A Scaling submenu: its `key` is what its items write and what its radio follows.
    private final class ScalingMenu: NSMenu {
        var key = ""
    }

    /// The radio sections of the Scaling menu: header title, key.
    private static let scalingSections = [("Downscale", "downscale"), ("Upscale", "upscale"), ("Strong Upscale", "upscale-high")]
    /// The tag of the Scaling menu's section items, removed and made again by `menuNeedsUpdate`.
    private static let scalingSectionTag = 1

    /// Scaling (folder settings spec §6): the viewer's scaling keys; the Downscale, Upscale and Strong Upscale filters as
    /// radio sections and Anti-ringing; the thresholds and the pyramid filter as submenus; Reset Folder Scaling. A pick
    /// writes loupe.conf, like Zoom Stops; the sections and submenus are filled by `menuNeedsUpdate`, which also names
    /// the main window's folder value.
    func makeScalingMenu() -> NSMenu {
        let menu = ScalingTopMenu(title: "Scaling")
        menu.delegate = self
        let keys: [(String, KeyAction)] = [
            ("Next Filter", .cycleFilter), ("Save Filters as Default", .saveFilters),
            ("Debanding", .toggleDeband), ("Save Debanding as Default", .saveDeband),
            ("Anti-ringing for This Folder", .toggleAntiring), ("Save Anti-ringing as Default", .saveAntiring),
        ]
        for (title, action) in keys { menu.addItem(.viewerKey(title, action)) }
        menu.addItem(.separator())
        // The sections go here (`menuNeedsUpdate`), after the first separator.
        menu.addItem(.separator())
        let antiring = menu.addItem(withTitle: "Lanczos Anti-ringing", action: #selector(toggleAntiring(_:)), keyEquivalent: "")
        antiring.target = self
        menu.addItem(.separator())
        func submenu(_ title: String, key: String) {
            let sub = ScalingMenu(title: title)
            sub.key = key
            sub.delegate = self
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = sub
            menu.addItem(item)
        }
        submenu("Strong Upscale From", key: "upscale-high-from")
        submenu("Pixel Art", key: "pixel-art")
        submenu("Pyramid Filter", key: "pyramid-filter")
        menu.addItem(.separator())
        // No target: the key window's controller answers and validates it (none, no item).
        menu.addItem(withTitle: "Reset Folder Scaling", action: #selector(ViewerWindowController.resetFolderScaling(_:)),
                     keyEquivalent: "")
        menuNeedsUpdate(menu)
        return menu
    }

    /// The Colour menu itself, whose checkmarks follow the main window each time it opens.
    private final class ColourTopMenu: NSMenu {}

    /// Colour (M3c spec §2.1): the viewer's colour keys with their checkmarks, the Method radios (the folder's
    /// `auto-color-method`, picked by `ViewerWindowController.pickColourMethod`) and Reset Folder Colour. Like the
    /// Scaling menu's Reset, the Method and Reset items have no target: the key window's controller answers and
    /// validates them (none, no item).
    func makeColourMenu() -> NSMenu {
        let menu = ColourTopMenu(title: "Colour")
        menu.delegate = self
        menu.addItem(.viewerKey("Auto Colour", .toggleAutoColor))
        let method = NSMenu(title: "Method")
        for (kind, title) in ColourKeys.menuMethods {
            let item = method.addItem(withTitle: title, action: #selector(ViewerWindowController.pickColourMethod(_:)),
                                      keyEquivalent: "")
            item.representedObject = kind.rawValue
        }
        let methodItem = NSMenuItem(title: "Method", action: nil, keyEquivalent: "")
        methodItem.submenu = method
        menu.addItem(methodItem)
        menu.addItem(.viewerKey("Vibrance", .toggleVibrance))
        menu.addItem(.viewerKey("Grain", .toggleGrain))
        menu.addItem(.viewerKey("Save Grain as Default", .saveGrain))
        menu.addItem(.separator())
        menu.addItem(.viewerKey("Save Auto Colour as Default", .saveAutoColor))
        menu.addItem(.viewerKey("Save Vibrance as Default", .saveVibrance))
        menu.addItem(.separator())
        menu.addItem(withTitle: "Reset Folder Colour", action: #selector(ViewerWindowController.resetFolderColour(_:)),
                     keyEquivalent: "")
        menuNeedsUpdate(menu)
        return menu
    }

    /// The radios follow loupe.conf, not the main window's folder values. Those show where the window's value for the
    /// key comes from a folder: in a section's header (`Upscale — this folder: ewa-lanczos`), as a submenu's inactive
    /// last line `This folder: <value>`.
    func menuNeedsUpdate(_ menu: NSMenu) {
        let viewer = NSApp.mainWindow?.windowController as? ViewerWindowController
        if menu is ZoomTopMenu {
            // The main window's folder value over loupe.conf's, like the Colour menu.
            let effective = viewer?.effectiveConfig ?? config
            let keyWindow = NSApp.keyWindow
            let comparisonViewer = keyWindow?.attachedSheet == nil ? keyWindow?.windowController as? ViewerWindowController : nil
            for item in menu.items {
                if let preset = PhotoComparison.ZoomPreset(menuItem: item) {
                    item.title = comparisonViewer?.comparisonZoomMenuTitle(preset) ?? preset.viewerMenuTitle
                    if comparisonViewer?.isShowingComparison == true {
                        PhotoComparisonView.showZoomKey(of: preset.keyAction, on: item, using: inputMap.keys)
                    } else {
                        item.showKey(of: preset.keyAction, using: inputMap.keys)
                    }
                }
                switch item.representedObject as? String {
                case KeyAction.cycleZoomStops.rawValue: item.title = "Zoom Stops: \(effective.zoomStopMode.title)"
                case KeyAction.toggleKeepZoom.rawValue: item.state = effective.keepZoomPosition ? .on : .off
                case KeyAction.toggleNeuralUpscale.rawValue:
                    item.state = viewer?.viewerView.neuralUpscale.isEnabled == true ? .on : .off
                case KeyAction.toggleUpscaleOriginal.rawValue:
                    item.state = viewer?.viewerView.neuralUpscale.showsOriginal == true ? .on : .off
                default: break
                }
                if let id = item.identifier?.rawValue, id.hasPrefix("smart-zoom|") {
                    let parts = id.split(separator: "|", maxSplits: 2).map(String.init)
                    item.state = effective.text(forKey: parts[1]) == parts[2] ? .on : .off
                }
            }
            updateDetectorItems(menu, effective)
            return
        }
        if menu is ColourTopMenu {
            // What the main window draws with (its folder's values on loupe.conf's), unlike the Scaling radios.
            let config = viewer?.colourConfig ?? self.config
            for item in menu.items {
                switch (item.representedObject as? String).flatMap(KeyAction.init(rawValue:)) {
                case .toggleAutoColor: item.state = config.autoColor ? .on : .off
                case .toggleVibrance: item.state = config.vibrance ? .on : .off
                case .toggleGrain: item.state = config.grain != .off ? .on : .off
                default: break
                }
            }
            return
        }
        if menu is ScalingTopMenu {
            for item in menu.items where item.representedObject as? String == KeyAction.toggleDeband.rawValue {
                item.state = (viewer?.effectiveConfig ?? config).deband != .off ? .on : .off
            }
            for item in menu.items where item.tag == Self.scalingSectionTag { menu.removeItem(item) }
            guard var index = menu.items.firstIndex(where: \.isSeparatorItem) else { return }
            index += 1
            for (title, key) in Self.scalingSections {
                let header = NSMenuItem.sectionHeader(title: viewer?.folderValueText(forKey: key)
                    .map { "\(title) — this folder: \($0)" } ?? title)
                for item in [header] + choiceItems(for: key) {
                    item.tag = Self.scalingSectionTag
                    menu.insertItem(item, at: index)
                    index += 1
                }
            }
            return
        }
        guard let menu = menu as? ScalingMenu else { return }
        menu.removeAllItems()
        for item in choiceItems(for: menu.key) { menu.addItem(item) }
        if let value = viewer?.folderValueText(forKey: menu.key) {
            menu.addItem(.separator())
            menu.addItem(withTitle: "This folder: \(value)", action: nil, keyEquivalent: "")
        }
    }

    /// `key`'s choices (`ScalingKeys.menuChoices`) as radio items on loupe.conf's value, picked by `pickScaling`.
    private func choiceItems(for key: String) -> [NSMenuItem] {
        let current = config.text(forKey: key) ?? ""
        return ScalingKeys.menuChoices(for: key, current: current).map { value in
            let item = NSMenuItem(title: ScalingKeys.menuTitle(key: key, value: value), action: #selector(pickScaling(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.representedObject = [key, value]
            item.state = value == current ? .on : .off
            return item
        }
    }

    @objc private func pickScaling(_ sender: NSMenuItem) {
        guard let pick = sender.representedObject as? [String], pick.count == 2 else { return }
        change(pick[0]) { _ = $0.set(pick[0], pick[1]) }
    }

    @objc private func toggleAntiring(_ sender: NSMenuItem) {
        change(ScalingKeys.antiringKey) { $0.lanczosAntiring.toggle() }
    }

    /// Checkmarks follow the config each time the menu opens.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleZoomStop(_:)):
            item.state = Self.menuStops.indices.contains(item.tag) && config.hasZoomStop(Self.menuStops[item.tag]) ? .on : .off
        case #selector(toggleHaptics(_:)):
            item.state = config.zoomStopHaptics ? .on : .off
        case #selector(toggleFitUpscale(_:)):
            item.state = config.fitUpscale ? .on : .off
        case #selector(pickPanIndicators(_:)):
            item.state = (item.representedObject as? String) == panIndicators.rawValue ? .on : .off
        case #selector(toggleAntiring(_:)):
            item.state = config.lanczosAntiring ? .on : .off
            // The checkmark is loupe.conf's; the main window's folder value, when it has one, is named in the title.
            let viewer = NSApp.mainWindow?.windowController as? ViewerWindowController
            item.title = viewer?.folderValueText(forKey: ScalingKeys.antiringKey)
                .map { "Lanczos Anti-ringing (this folder: \($0))" } ?? "Lanczos Anti-ringing"
        default: break
        }
        return true
    }

    @objc private func toggleZoomStop(_ sender: NSMenuItem) {
        guard Self.menuStops.indices.contains(sender.tag) else { return }
        let stop = Self.menuStops[sender.tag]
        setZoomStop(stop, enabled: !config.hasZoomStop(stop), keepOnFailure: true)
    }

    @objc private func toggleHaptics(_ sender: NSMenuItem) {
        change("zoom-stop-haptics") { $0.zoomStopHaptics.toggle() }
    }

    /// Zoom › Enlarge Small Images in Fit: `fit-upscale` in loupe.conf, in every window at once (`.settingsChanged`).
    @objc private func toggleFitUpscale(_ sender: NSMenuItem) {
        change("fit-upscale") { $0.fitUpscale.toggle() }
    }

    // MARK: Pan indicators (M4b spec §5.4)

    /// `P`: the next mode (`auto → always → no`) for the session.
    func cyclePanIndicators() { setPanIndicators(panIndicators.next) }

    /// View › Pan Indicators: `mode` for the session, in every window.
    func setPanIndicators(_ mode: PanIndicatorMode) {
        panIndicatorsOverride = mode
        panIndicatorsRevision &+= 1
        NotificationCenter.default.post(name: .settingsChanged, object: nil)
    }

    /// `⇧P`: save the session's mode. A later session change keeps its override.
    func savePanIndicators(then finish: @escaping (SaveResult) -> Void) {
        let revision = panIndicatorsRevision
        saveAsDefault(["pan-indicators": panIndicators.rawValue]) { [weak self] result in
            if result == .saved, let self, revision == panIndicatorsRevision {
                panIndicatorsOverride = nil
                NotificationCenter.default.post(name: .settingsChanged, object: nil)
            }
            finish(result)
        }
    }

    /// View › Pan Indicators: Auto / Always / Off, checked at the session's mode, then the item that shows `P`.
    func makePanIndicatorsMenu() -> NSMenu {
        let menu = NSMenu(title: "Pan Indicators")
        let modes: [(PanIndicatorMode, String)] = [(.auto, "Auto"), (.always, "Always"), (.no, "Off")]
        for (mode, title) in modes {
            let item = menu.addItem(withTitle: title, action: #selector(pickPanIndicators(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
        }
        menu.addItem(.separator())
        menu.addItem(.viewerKey("Next Mode", .cyclePanIndicators))
        return menu
    }

    @objc private func pickPanIndicators(_ sender: NSMenuItem) {
        guard let mode = (sender.representedObject as? String).flatMap(PanIndicatorMode.init(rawValue:)) else { return }
        setPanIndicators(mode)
    }

    /// The strip was resized by dragging its top edge: writes `strip-height` (and only it) and tells every
    /// strip, the dragged one included (it already has this height).
    func setSlot(_ edge: SlotEdge, _ setting: SlotConfiguration) {
        change(edge.key) { $0.slots[edge] = setting }
    }

    func setStripHeight(_ pt: Int) {
        change("strip-height") { $0.stripHeight = Config.clampedStripHeight(Double(pt)) }
    }

    /// `⇧T`, View › Strip Beside the Photo and the strip's "where" button: writes `strip-window` (and only it, in the
    /// new spelling) and tells every strip, as the other View toggles do.
    func setStripWindow(_ mode: StripWindowMode) {
        change("strip-window") { $0.stripWindow = mode }
    }

    /// Explicit saves acknowledge the actual file result before the viewer clears any more specific overrides.
    func saveAsDefault(_ values: [String: String], then finish: ((SaveResult) -> Void)? = nil) {
        let edits = values.mapValues { SettingsConfigEdit(.value($0), preview: finish == nil) }
        enqueue(edits, receipt: finish.map { SaveReceipt(values: values, finish: $0) })
    }

    func editConfigFile(_ edit: ConfigSettingsStore.FileEdit) {
        switch edit {
        case .set(let key, let value):
            enqueue([key: SettingsConfigEdit(.value(value), preview: key != "app-icon")])
        case .reset(let keys):
            enqueue(Dictionary(keys.map { ($0, SettingsConfigEdit(.useDefault, preview: $0 != "app-icon")) },
                               uniquingKeysWith: { first, _ in first }))
        case .setZoomStop(let stop, let enabled):
            setZoomStop(stop, enabled: enabled, keepOnFailure: false)
        }
    }

    private func setZoomStop(_ stop: ZoomStop, enabled: Bool, keepOnFailure: Bool) {
        var edit = pendingWrites.edits["zoom-stops"] ?? SettingsConfigEdit(.existing, keepOnFailure: keepOnFailure)
        edit.keepOnFailure = keepOnFailure
        edit.setStop(.init(value: stop, enabled: enabled))
        enqueue(["zoom-stops": edit])
    }

    /// Menu changes stay in this session if the file is unwritable. A later reload uses the file again.
    private func change(_ key: String, _ edit: (inout Config) -> Void) {
        var next = config
        edit(&next)
        guard let value = next.text(forKey: key) else { return }
        enqueue([key: SettingsConfigEdit(.value(value), preview: key != "app-icon", keepOnFailure: true)])
    }

    private func enqueue(_ edits: [String: SettingsConfigEdit], receipt: SaveReceipt? = nil) {
        guard acceptsFileChanges else { receipt?.finish(.superseded); return }
        let edits = edits.filter { Config.keys.contains($0.key) }
        guard !edits.isEmpty else { receipt?.finish(.saved); return }
        fileRevision &+= 1
        if reading { reloadRequested = true }
        pendingWrites.edits.merge(edits) { _, latest in latest }
        let superseded = receipt.flatMap { pendingWrites.receipts.updateValue($0, forKey: $0.values.keys.sorted()) }
        publishFileChanges()
        startFileWork()
        superseded?.finish(.superseded)
    }
}
