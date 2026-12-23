import Foundation

/// Explicit, local examples. Playback never reads these when ranking a page.
struct DirectorExample: Codable, Equatable {
    enum Reason: String, Codable, CaseIterable {
        case composition = "Composition"
        case framing = "Framing & scale"
        case theme = "Theme"
        case rhythm = "Rhythm"
    }
    struct Panel: Codable, Equatable {
        let source: URL
        let crop: CGRect
        let slot: CGRect
    }
    let panels: [Panel]
    let layout: String
    let theme: String?
    let stage: String?
    let purpose: String?
    let mode: Int
    let seconds: Double?
    var reasons: [Reason] = []

    func matches(_ other: Self) -> Bool {
        panels == other.panels && layout == other.layout && theme == other.theme &&
            mode == other.mode && stage == other.stage && purpose == other.purpose && seconds == other.seconds
    }

    struct Book {
        let profile: String
        let defaults: UserDefaults
        private var key: String { "director.examples.v1." + profile }
        var examples: [DirectorExample] {
            guard let data = defaults.data(forKey:key) else { return [] }
            return (try? JSONDecoder().decode([DirectorExample].self,from:data)) ?? []
        }

        @discardableResult
        func toggle(_ reason: Reason, for example: DirectorExample) -> Bool {
            var list = examples
            var entry = example
            if let i = list.firstIndex(where:{ $0.matches(example) }) { entry = list.remove(at:i) }
            let added = !entry.reasons.contains(reason)
            if added { entry.reasons.append(reason) }
            else { entry.reasons.removeAll { $0 == reason } }
            if !entry.reasons.isEmpty { list.append(entry) }
            if let data = try? JSONEncoder().encode(list) { defaults.set(data,forKey:key) }
            return added
        }
    }
}
