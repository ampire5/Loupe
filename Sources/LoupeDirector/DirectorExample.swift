import CoreGraphics
import Foundation

/// Explicit, profile-local preferences. Only aggregated features enter the frozen plan.
package struct DirectorExample: Codable, Equatable {
    package enum Reason: String, Codable, CaseIterable {
        case composition = "Composition"
        case framing = "Framing & scale"
        case theme = "Theme"
        case rhythm = "Rhythm"
    }
    package struct Panel: Codable, Equatable {
        package let source: URL
        package let crop: CGRect
        package let slot: CGRect

        package init(source: URL, crop: CGRect, slot: CGRect) {
            self.source = source
            self.crop = crop
            self.slot = slot
        }
    }
    package let panels: [Panel]
    package let layout: String
    package let theme: String?
    package let stage: String?
    package let purpose: String?
    package let mode: Int
    package let seconds: Double?
    package var reasons: [Reason] = []

    package init(panels: [Panel], layout: String, theme: String?, stage: String?, purpose: String?,
                 mode: Int, seconds: Double?, reasons: [Reason] = []) {
        self.panels = panels
        self.layout = layout
        self.theme = theme
        self.stage = stage
        self.purpose = purpose
        self.mode = mode
        self.seconds = seconds
        self.reasons = reasons
    }

    package func matches(_ other: Self) -> Bool {
        panels == other.panels && layout == other.layout && theme == other.theme &&
            mode == other.mode && stage == other.stage && purpose == other.purpose && seconds == other.seconds
    }
}

/// Positive examples are soft preferences. Mode, reason and profile stay
/// separate. Neither source URLs nor exemplars survive in the planning state.
package struct DirectorTaste:Sendable {
    private var themes = [String:Int]()
    private var counts = [Int:Int]()
    private var scales = [Double]()
    private var times = [Int:[Double]]()

    package init(_ examples:[DirectorExample] = [],mode:Int = 0) {
        for sample in examples.reversed().lazy.filter({ $0.mode == mode }).prefix(64) {
            guard let main = sample.panels.max(by:{ $0.slot.width*$0.slot.height < $1.slot.width*$1.slot.height }) else { continue }
            for reason in sample.reasons {
                switch reason {
                case .theme:
                    if let key = sample.theme?.components(separatedBy:" → ").first { themes[key,default:0] += 1 }
                case .composition: counts[sample.panels.count,default:0] += 1
                case .framing:
                    let size = main.crop.width*main.crop.height
                    if size.isFinite && size > 0 { scales.append(log(min(1,size))) }
                case .rhythm:
                    if let seconds = sample.seconds, seconds.isFinite && seconds > 0 {
                        times[sample.panels.count,default:[]].append(seconds)
                    }
                }
            }
        }
    }

    package func themeMultiplier(_ key:String) -> Double { 1+min(0.35,Double(themes[key] ?? 0)*0.12) }
    package func panelBonus(_ count:Int) -> Int { min(120,40*(counts[count] ?? 0)) }
    package func framingBonus(_ area:Double) -> Double {
        guard !scales.isEmpty else { return 0 }
        let x = log(max(0.001,min(1,area)))
        return scales.reduce(0) { $0+max(0,1-abs($1-x)) } * 16 / Double(max(2,scales.count))
    }
    package func rhythm(_ count:Int,seconds:Double) -> Double {
        guard let saved = times[count],seconds > 0 else { return 1 }
        let ratio = saved.reduce(0,+)/Double(saved.count)/seconds
        return 1+max(-0.15,min(0.15,(ratio-1)*0.3))
    }
}
