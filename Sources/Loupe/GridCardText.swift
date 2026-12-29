import Foundation
import HomeScreenModel

/// The Metal grid needs state even when inline badges replace the detail line.
enum GridCardText {
    static func make(entry: BrowserEntry, isCollection: Bool,
                            includeDetail: Bool = true) -> (detail: String, state: String) {
        var state = entry.badge ?? ""
        if entry.isDimmed { state = "Unavailable" }
        else if entry.isContainer {
            if let problem = entry.summary?.problem { state = String(describing: problem) }
            else if let n = entry.summary?.new, n > 0 { state = "+\(n)" }
        }
        guard includeDetail else { return ("", state) }
        var details = [String]()
        if isCollection, let subtitle = entry.subtitle, !subtitle.isEmpty { details.append(subtitle) }
        if entry.isContainer {
            if let count = entry.summary?.photos ?? entry.count { details.append(count == 1 ? "1 photo" : "\(count) photos") }
            if let count = entry.summary?.folders, count > 0 { details.append(count == 1 ? "1 folder" : "\(count) folders") }
            if let seen = entry.summary?.seen { details.append("\(seen) viewed") }
        } else if let width = entry.facts?.width, let height = entry.facts?.height { details.append("\(width) × \(height)") }
        if let bytes = entry.summary?.bytes ?? entry.size, bytes > 0 {
            details.append(bytes >= 1_048_576 ? String(format: "%.1f MB", Double(bytes) / 1_048_576) : "\(max(1, bytes / 1024)) KB")
        }
        return (details.joined(separator: " · "), state)
    }
}
