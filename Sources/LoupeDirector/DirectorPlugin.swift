import Foundation

/// A bundled native plugin. The menu changes the next launch, while all
/// windows and background services share one immutable activation state.
package struct DirectorPlugin: Sendable {
    private static let preference = "plugins.director.enabled"
    package let available: Bool
    package let enabled: Bool

    package init(available: Bool, preferences: UserDefaults) {
        self.available = available
        enabled = available && preferences.bool(forKey: Self.preference)
    }

    package func requested(in preferences: UserDefaults) -> Bool {
        available && preferences.bool(forKey: Self.preference)
    }

    package func setRequested(_ enabled: Bool, in preferences: UserDefaults) {
        guard available else { return }
        preferences.set(enabled, forKey: Self.preference)
    }
}
