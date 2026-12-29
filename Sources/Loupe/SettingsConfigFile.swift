import Foundation
import LoupeCore

/// One pending change per config key. Standard stop checkboxes edit only the chosen tokens of the latest list.
struct SettingsConfigEdit: Sendable {
    enum Replacement: Sendable {
        case existing, value(String), useDefault
    }

    struct Stop: Equatable, Sendable {
        let value: ZoomStop
        let enabled: Bool
    }

    var replacement: Replacement
    var stops: [Stop] = []
    let preview: Bool
    var keepOnFailure: Bool

    init(_ replacement: Replacement, preview: Bool = true, keepOnFailure: Bool = false) {
        self.replacement = replacement
        self.preview = preview
        self.keepOnFailure = keepOnFailure
    }

    mutating func setStop(_ stop: Stop) {
        // A stop can be removed then appended again. Keep each direction's last position in the edit sequence.
        stops.removeAll { $0 == stop }
        stops.append(stop)
    }

    func apply(key: String, to config: inout Config, defaults: Config) {
        switch replacement {
        case .existing: break
        case .value(let value): _ = config.set(key, value)
        case .useDefault:
            if let value = defaults.text(forKey: key) { _ = config.set(key, value) }
        }
        for stop in stops where config.hasZoomStop(stop.value) != stop.enabled {
            config.toggleZoomStop(stop.value)
        }
    }

    func fileValue(for key: String, config: Config) -> String? {
        if !stops.isEmpty { return config.text(forKey: key) }
        switch replacement {
        case .existing, .useDefault: return nil
        case .value(let value): return value
        }
    }
}

enum SettingsConfigFile {
    struct Document: Sendable {
        var config: Config
        var warnings: [String]
    }

    /// Reads the latest file before merging, retains hand-written lines, and replaces it atomically. A user edit
    /// detected while preparing the replacement is merged again. An editor that writes in the final replace gap
    /// does not participate in Loupe's serial queue.
    static func write(_ edits: [String: SettingsConfigEdit], to url: URL, defaults: Config) throws -> Document {
        let timing = SettingsIOTiming()
        defer { timing.finish("settings-write") }
        let keys = edits.keys.sorted()
        for _ in 0..<3 {
            let original = try readText(at: url)
            let text = original ?? ""
            var (config, _) = Config.parse(text, defaults: defaults)
            var settings: [(key: String, value: String)] = []
            var resets: [String] = []
            for key in keys {
                guard let edit = edits[key] else { continue }
                edit.apply(key: key, to: &config, defaults: defaults)
                if let value = edit.fileValue(for: key, config: config) {
                    settings.append((key, value))
                } else {
                    resets.append(key)
                }
            }
            let stripped = ConfigText.removing(resets, in: text)
            let updated = settings.isEmpty ? stripped : ConfigText.setting(settings, in: stripped)
            if updated != text {
                let files = FileManager.default
                try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                guard try readText(at: url) == original else { continue }
                if original != nil, !files.isWritableFile(atPath: url.path) {
                    throw CocoaError(.fileWriteNoPermission, userInfo: [NSURLErrorKey: url])
                }
                try updated.write(to: url, atomically: true, encoding: .utf8)
            }
            let (loaded, warnings) = Config.parse(updated, defaults: defaults)
            return Document(config: loaded, warnings: warnings)
        }
        throw CocoaError(.fileWriteUnknown, userInfo: [
            NSURLErrorKey: url,
            NSLocalizedDescriptionKey: "loupe.conf kept changing while Loupe tried to save it."
        ])
    }

    private static func readText(at url: URL) throws -> String? {
        do {
            return try String(contentsOf: url, encoding: .utf8)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
    }
}
