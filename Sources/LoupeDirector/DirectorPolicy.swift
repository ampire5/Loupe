import Foundation

package struct DirectorPolicy: Codable, Equatable, Sendable {
    package enum Timing:String, Codable, CaseIterable {
        case any = "Anywhere", start = "Opening", middle = "Middle", end = "Ending", later = "Never open"
    }
    package enum Style:String, Codable, CaseIterable {
        case theme = "Series", counter = "Counterpoint", dialogue = "Dialogue", reveal = "Reveal"
        case puzzle = "Mosaic", rhyme = "Rhyme", rise = "Build-up", angles = "Angles"
        case variation = "Variation", bridge = "Bridge", contrast = "Contrast", reprise = "Reprise"
    }
    package enum Solo:String, Codable, CaseIterable, Sendable {
        case normal = "Normal", fewer = "Fewer", rare = "Rare", never = "Never"
        package var spacing:Int {
            switch self {
            case .normal: 0
            case .fewer: 2
            case .rare: 5
            case .never: .max
            }
        }
    }
    // Optional for profiles written before per-subject solo controls.
    package var solo:[String:Solo]?
    package var weights: [String:Int]
    package var order: [String:Timing]
    package var styles: [String:Int]
    package var gap: Int
    package var pairs: Bool
    package var triples: Bool
    package var wings: Bool
    package var pairedFace: Bool
    package var combinations: [[String]]
    package var portraitKinds: [String]

    package init(solo: [String:Solo]? = nil, weights: [String:Int] = [:],
                 order: [String:Timing] = [:], styles: [String:Int] = [:],
                 gap: Int = 0, pairs: Bool = false, triples: Bool = false,
                 wings: Bool = false, pairedFace: Bool = false,
                 combinations: [[String]] = [], portraitKinds: [String] = ["face","Portrait group"]) {
        self.solo = solo
        self.weights = weights
        self.order = order
        self.styles = styles
        self.gap = gap
        self.pairs = pairs
        self.triples = triples
        self.wings = wings
        self.pairedFace = pairedFace
        self.combinations = combinations
        self.portraitKinds = portraitKinds
    }

    package func soloRate(_ key:String) -> Solo { solo?[key] ?? .fewer }

    package func weight(_ style:Style) -> Int { min(200,max(0,styles[style.rawValue] ?? 100)) }
    package func timing(_ key:String, at fraction:Double) -> Double {
        switch order[key] {
        case .start: 1.64-1.04*fraction
        case .middle: 1.66-abs(fraction-0.60)*1.82
        case .end: 0.29+1.25*fraction
        case .later: fraction < 0.2 ? 0 : 1
        default: 1
        }
    }
    package func pairBonus(_ key:String, available:Set<String>) -> Double {
        guard pairs, let i = combinations.firstIndex(where: { pair in
            pair.count == 2 && pair.contains(key) && pair.allSatisfy { available.contains($0) && (weights[$0] ?? 100) >= 100 }
        }) else { return 1 }
        return 1 + 0.42*(1-Double(i)/Double(combinations.count))
    }
}
