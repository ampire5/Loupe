import Foundation
import LoupeCore
import LoupeRender

/// Immutable metadata for the submitted composition. No detector or planning work on the UI clock.
struct DirectorCaption: Equatable {
    var arc: Int?
    var stage: String
    var layout: String
    var theme: String?
    var purpose: String?
    var panels: Int
    var reach = 0
    var seconds: Double?
    var plannedLayout: String?
    var notes = [String]()

    var short: String { [stage, layout].filter { !$0.isEmpty }.joined(separator: " · ") }
    var title: String { (arc.map { "Arc \($0) · " } ?? "") + short }
    var description: String {
        var parts = [theme, purpose].compactMap { $0 }.filter { !$0.isEmpty }
        if parts.isEmpty { parts.append(panels == 1 ? "One panel" : "\(panels) panels") }
        if let seconds { parts.append(String(format: "%.1f s total", seconds)) }
        return parts.joined(separator: " · ")
    }

    func hint(mode: String, settings: ContextSettings, tuning: MontageTuning) -> String {
        var lines = [title, description, mode + " · " + settings.planningDetail.title]
        lines += notes
        if reach > 0 { lines.append("Context · \(reach) photos") }
        lines.append("Mix · " + settings.mix.rawValue + " · " + settings.accent.rawValue)
        lines.append("Close-ups · " + settings.closeRate.rawValue + " · Native · " + settings.nativeRate.rawValue)
        lines.append("Hold · " + settings.hold.rawValue)
        if let plannedLayout { lines.append("Planned · " + plannedLayout) }
        lines.append(String(format: "Speed %.3g× · Dwell %.3g× · Zoom %.3g×", tuning.speed, tuning.dwell, tuning.zoom))
        return lines.joined(separator: "\n")
    }

    static func form(_ layout: SequenceLabPlan.Layout, tiles: [MontageTile]) -> String {
        guard tiles.count > 1 else { return "Single" }
        switch layout {
        case .standard:
            let bounds = tiles.reduce(CGRect.null) { $0.union($1.rect) }
            if tiles.allSatisfy({ $0.rect.height >= bounds.height * 0.98 }) { return tiles.count == 2 ? "Pair" : "Columns" }
            if tiles.allSatisfy({ $0.rect.width >= bounds.width * 0.98 }) { return "Rows" }
            return tiles.count == 2 ? "Pair" : "Grid"
        case .framing: return "Framing"
        case .oblique: return "Adaptive diagonal"
        case .rail: return "Side panels"
        case .filmPair: return "Film pair"
        case .filmColumn: return "Film column"
        case .filmSurround: return "Film surround"
        case .lens: return "Lens overlay"
        case .rounded: return "Rounded overlay"
        case .arc: return "Curved split"
        default: return layout.rawValue.capitalized
        }
    }

    static func context(_ beat: SequenceLabPlan.Beat, event: SequenceLabPlan.Event?,
                        layout: SequenceLabPlan.Layout, tiles: [MontageTile], seconds: Double) -> Self {
        let fallback = beat.sceneRole?.rawValue.capitalized ?? (beat.inspection ? "Detail" : "Overview")
        let phase = event.flatMap { $0.climax || $0.phase != nil ? $0.stage : nil }
        let stage = beat.replay ? "Replay" : (phase ?? beat.chapterRole ?? event?.role ?? fallback)
        var theme = beat.theme ?? beat.chapter
        if let companion = beat.companion, !theme.isEmpty { theme += " → " + companion }
        let purpose: String?
        switch beat.cut {
        case .preview(let subject): purpose = "Preview"; theme = subject
        case .arrival(let subject): purpose = "New scene"; theme = subject
        case .series(let subject):
            purpose = beat.phraseRole?.rawValue ?? "Series"
            if beat.phraseRole != .double { theme = subject }
        case nil:
            if let role = beat.phraseRole { purpose = role.rawValue }
            else if beat.settled { purpose = "Hold" }
            else if beat.inspection { purpose = "Detail" }
            else if beat.overview { purpose = "Overview" }
            else { purpose = beat.sceneRole?.rawValue.capitalized }
        }
        return .init(arc: event.map { $0.scene + 1 }, stage: stage, layout: form(layout, tiles: tiles),
                     theme: theme, purpose: purpose == stage ? nil : purpose, panels: tiles.count,
                     reach: beat.reach, seconds: seconds,
                     plannedLayout: layout == beat.layout && tiles.count == beat.panels.count ? nil :
                        "\(beat.layout.rawValue) · \(beat.panels.count) panels",
                     notes: beat.replay ? [] : (event?.notes ?? []) + (layout == beat.layout ? beat.editNotes : ["Alternate geometry in use"]))
    }
}

struct DirectorStatus: Equatable {
    let caption: DirectorCaption
    let position: String
    let compact: String
    let hint: String
}
