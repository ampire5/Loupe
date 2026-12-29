import Foundation
import LoupeCore

/// File-backed settings prepared together before the app changes its live configuration or input layout.
struct SettingsFileSnapshot: Sendable {
    struct DetectorPreferences: Equatable, Sendable {
        var selectedModel: String?
        var lastProfile: [String: String]?
    }

    var document: SettingsConfigFile.Document
    var defaults: Config
    var inputMap: InputMap
    var inputText: String?
    var detectorWarnings: [String]
    var inputWarnings: [String]
    var hardwareWarnings: [String]
    var config: Config { document.config }
    var warnings: [String] { document.warnings + detectorWarnings + hardwareWarnings + inputWarnings }

    static let empty = Self(document: .init(config: Config(), warnings: []), defaults: Config(),
                            inputMap: .standard, detectorWarnings: [], inputWarnings: [], hardwareWarnings: [])

    static func read(from fileURL: URL, preferences: DetectorPreferences) -> Self {
        let configRead = SettingsIOTiming()
        let directory = fileURL.deletingLastPathComponent()
        var (detector, detectorWarnings) = DetectorSetup.load(from: directory.appendingPathComponent("detector.conf"))
        if let selected = preferences.selectedModel {
            let url = URL(fileURLWithPath: selected)
            if DetectorModelCatalog.installed(url) { detector.model = selected; detector.installed = true }
            else { detectorWarnings.append("Selected detector model is unavailable; using configured model") }
        }
        var defaults = Config()
        defaults.detectorSetup = detector
        defaults.detector = detector.on
        defaults.detectorMode = detector.mode
        for (key, value) in ZoomKeys.recalledProfile(preferences.lastProfile, setup: detector) {
            _ = defaults.set(key, value)
        }
        // Explicit saved Smart defaults in loupe.conf override detector.conf's starting profile.
        let (config, configWarnings) = Config.load(from: fileURL, defaults: defaults)
        configRead.finish("detector-and-loupe-read")
        let inputRead = SettingsIOTiming()
        let (inputText, inputWarnings) = readInput(from: directory.appendingPathComponent(InputConf.fileName))
        let parsed = InputConf.parse(inputText ?? "")
        let inputMap = InputMap(lines: parsed.lines)
        inputRead.finish("input-read")
        return Self(document: .init(config: config, warnings: configWarnings), defaults: defaults,
                    inputMap: inputMap, inputText: inputText, detectorWarnings: detectorWarnings,
                    inputWarnings: inputWarnings + parsed.warnings,
                    hardwareWarnings: HardwareAdvice.warnings(for: config, on: .current))
    }

    /// A missing input.conf is the built-in layout. Report an existing file that cannot be read.
    private static func readInput(from url: URL) -> (String?, [String]) {
        guard FileManager.default.fileExists(atPath: url.path) else { return (nil, []) }
        do {
            return (try String(contentsOf: url, encoding: .utf8), [])
        } catch {
            return (nil, ["\(url.path): \(error.localizedDescription)"])
        }
    }
}
