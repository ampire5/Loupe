import Foundation
import LoupeCore

/// An optional layer above folder settings. Profile files remain the base for
/// camera values that have not been edited. Never include tab position or playback.
struct ViewingProfile: Codable, Equatable {
    static let activeKey = "viewer.profile.active.v1"
    static func key(_ name: String, saved: Bool) -> String {
        "viewer.profile.v1." + (saved ? "saved." : "current.") + name
    }
    static let keys = Set(ZoomKeys.smartSaveKeys + ["photo-transition", "photo-transition-duration"])
    var values: [String: String]
    var camera: [String: [String: String]]
    var priorities: [String: [String: String]]
    var scenes: [String: CameraRecipe.Priorities]
    var visionPlayback: Bool?
    var preferredTransition: String?

    var context = ContextSettings()
    var montage = MontageOptions()

    var name: String {
        values["detector"] == "yes" ? values["detector-mode"] ?? "Vision" : "Vision"
    }

    static func load(_ name: String, from defaults: UserDefaults, saved: Bool = false) -> Self? {
        guard let data = defaults.data(forKey: key(name, saved: saved)),
              let setup = try? JSONDecoder().decode(Self.self, from: data),
              setup.name == name, keys.isSuperset(of: setup.values.keys),
              ContextSettings.widths.contains(setup.context.width),
              ContextSettings.controlOrder.contains(setup.context.mode), setup.context.stages.isEmpty,
              setup.montage.tuning.valid, (0...5).contains(setup.montage.panels),
              (0...128).contains(setup.montage.softness),
              setup.scenes.values.allSatisfy({ $0.valid }) else { return nil }
        return setup
    }

    func store(in defaults: UserDefaults, save: Bool = false) {
        var profile = self
        profile.context.stages = []
        guard let data = try? JSONEncoder().encode(profile) else { return }
        defaults.set(data, forKey: Self.key(name, saved: false))
        if save { defaults.set(data, forKey: Self.key(name, saved: true)) }
        defaults.set(name, forKey: Self.activeKey)
    }

    func replacingSetup(in tab: [String: String]) -> [String: String] {
        tab.filter { !Self.keys.contains($0.key) }.merging(values) { _, new in new }
    }
}
