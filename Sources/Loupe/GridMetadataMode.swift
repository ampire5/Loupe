import Foundation

enum GridMetadataMode: String, CaseIterable {
    case always, hover, hidden

    var title: String {
        switch self {
        case .always: "Always Show Metadata"
        case .hover: "Show Metadata on Hover"
        case .hidden: "Hide Metadata"
        }
    }

    static let key = "MissionGridMetadata"
    static let changed = Notification.Name("Loupe.gridMetadataChanged")

    static func read(_ defaults: UserDefaults = .standard) -> Self {
        if let enabled = defaults.object(forKey: key) as? Bool { return enabled ? .always : .hidden }
        return defaults.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .hover
    }

    func save(_ defaults: UserDefaults = .standard) {
        if self == .hover { defaults.set(rawValue, forKey: Self.key) }
        else { defaults.set(self == .always, forKey: Self.key) }
    }
}
