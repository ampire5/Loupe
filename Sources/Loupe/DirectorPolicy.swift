import Foundation
import LoupeCore

struct DirectorPolicy: Codable, Equatable, Sendable {
    enum Timing:String, Codable, CaseIterable {
        case any = "Anywhere", start = "Opening", middle = "Middle", end = "Ending", later = "Never open"
    }
    enum Style:String, Codable, CaseIterable {
        case theme = "Series", counter = "Counterpoint", dialogue = "Dialogue", reveal = "Reveal"
        case puzzle = "Mosaic", rhyme = "Rhyme", rise = "Build-up", angles = "Angles"
        case variation = "Variation", bridge = "Bridge", contrast = "Contrast", reprise = "Reprise"
    }
    enum Solo:String, Codable, CaseIterable, Sendable {
        case normal = "Normal", fewer = "Fewer", rare = "Rare", never = "Never"
        var spacing:Int {
            switch self {
            case .normal: 0
            case .fewer: 2
            case .rare: 5
            case .never: .max
            }
        }
    }
    // Optional for profiles written before per-subject solo controls.
    var solo:[String:Solo]?
    func soloRate(_ key:String) -> Solo { solo?[key] ?? .fewer }

    var weights = [String:Int]()
    var order = [String:Timing]()
    var styles = [String:Int]()
    var gap = 0
    var pairs = false
    var triples = false
    var wings = false
    var pairedFace = false
    var combinations = [[String]]()
    var portraitKinds = ["face","Portrait group"]

    func weight(_ style:Style) -> Int { min(200,max(0,styles[style.rawValue] ?? 100)) }
    func timing(_ key:String, at fraction:Double) -> Double {
        switch order[key] {
        case .start: 1.64-1.04*fraction
        case .middle: 1.66-abs(fraction-0.60)*1.82
        case .end: 0.29+1.25*fraction
        case .later: fraction < 0.2 ? 0 : 1
        default: 1
        }
    }
    func pairBonus(_ key:String, available:Set<String>) -> Double {
        guard pairs, let i = combinations.firstIndex(where: { pair in
            pair.count == 2 && pair.contains(key) && pair.allSatisfy { available.contains($0) && (weights[$0] ?? 100) >= 100 }
        }) else { return 1 }
        return 1 + 0.42*(1-Double(i)/Double(combinations.count))
    }
}

extension ContextSettings.Direction {
    var policy:DirectorPolicy { editing ?? DirectorPolicy(weights:priorities) }
    mutating func apply(_ next:DirectorPolicy, window:Bool, both:Bool) {
        let old = editing ?? DirectorPolicy(weights:priorities)
        let prior = windowEditing ?? old
        if window || both { previousWindowEditing = prior; windowEditing = next }
        else { windowEditing = prior }
        if !window || both { previousEditing = old; editing = next; priorities = next.weights }
    }
}

extension SequenceLabPlan.Beat {
    var directorStyle:DirectorPolicy.Style {
        if layout.isFilm { return .theme }
        if panels.count >= 4 { return .puzzle }
        if panels.count == 3 { return .angles }
        if layout.overlay || nativeCell != nil { return .reveal }
        switch phraseRole {
        case .rhyme: return .rhyme
        case .answer: return .dialogue
        case .echo: return .reprise
        case .double: return .counter
        case .variation: return .variation
        case .rest: return .bridge
        default: break
        }
        switch cut {
        case .series: return .theme
        case .preview: return .bridge
        case .arrival: return .rise
        default: return panels.count > 1 ? .contrast : .variation
        }
    }
}
