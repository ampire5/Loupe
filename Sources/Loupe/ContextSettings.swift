import AppKit
import LoupeCore
import LoupeRender

struct ContextSettings: Equatable, Sendable, Codable {
    enum Detail: Int, CaseIterable, Sendable, Codable {
        case quick, balanced, detailed, study

        var title: String {
            switch self {
            case .quick: "Quick"
            case .balanced: "Balanced"
            case .detailed: "Detailed"
            case .study: "Study"
            }
        }
        func windowStops(_ width: Int) -> Int {
            self == .quick || width == 3 ? 1 : 2
        }

        var explores: Bool { self == .detailed || self == .study }
    }
    // Persisted values 0...2 keep their original meanings.
    static let classic = 3
    static let controlOrder = [classic,0,1,2]
    var isClassic:Bool { mode == Self.classic }
    var usesSequence:Bool { mode == 1 || mode == 2 }
    var mode = 0
    var width = 7
    var detail = Detail.balanced
    var stages = [String]()
    var bestMoments = false
    enum Shape: String, CaseIterable, Sendable, Codable {
        case automatic = "Automatic", grid = "Grid", diagonal = "Diagonal"
        case rounded = "Rounded overlay", lens = "Circle overlay"
    }
    var shape = Shape.automatic
    enum Mix:String, CaseIterable, Sendable, Codable {
        case profile = "Profile only", balanced = "Balanced", explore = "More variety"
    }
    enum Accent:String, CaseIterable, Sendable, Codable {
        case automatic = "Automatic", portraits = "Portraits", action = "Interaction", details = "Details"
    }
    enum Hold:String, CaseIterable, Sendable, Codable {
        case short = "Brisk", normal = "Profile", long = "Linger"
        var factor:Double { self == .short ? 0.8 : self == .long ? 1.45 : 1 }
    }
    enum CloseRate:String,CaseIterable,Sendable, Codable {
        case fewer = "Fewer", normal = "Normal", more = "More"
    }
    enum NativeRate:String,CaseIterable,Sendable, Codable {
        case off = "Off", rare = "Rare", normal = "Normal", often = "Often"
    }
    // Optional so profiles saved before this experiment still decode.
    enum Coverage: Int, CaseIterable, Sendable, Codable {
        case gentle = 85, balanced = 90, dense = 95
        var floor:CGFloat { CGFloat(rawValue)/100 }
        var cellFloor:CGFloat { 2*floor-1 }
    }
    // A missing value selects the current director for existing profiles.
    var referenceDirector:Bool?
    var coverage:Coverage?
    var artifactLimit:DetailLimit.Level?
    var closeRate = CloseRate.normal
    var nativeRate = NativeRate.normal
    var mix = Mix.balanced
    var accent = Accent.automatic
    var hold = Hold.normal

    static let widths = [3,5,7,11,0]
    private static let key = "viewer.context.preferences.v1"

    // Kept separate so editing a preference during a one-off replay cannot save Story.
    static func rememberMode(_ mode:Int, in defaults:UserDefaults) {
        guard controlOrder.contains(mode) else { return }
        defaults.set(mode,forKey:key+".mode")
    }

    static func preferredMode(in defaults:UserDefaults) -> Int {
        let value = defaults.integer(forKey:key+".mode")
        return controlOrder.contains(value) ? value : 0
    }

    static func load(from defaults: UserDefaults) -> Self {
        guard let saved = defaults.dictionary(forKey:key) else { return Self() }
        var value = Self()
        if let width = saved["width"] as? Int, widths.contains(width) { value.width = width }
        if let raw = saved["detail"] as? Int, let detail = Detail(rawValue:raw) { value.detail = detail }
        value.referenceDirector = (saved["referenceDirector"] as? Bool) == true ? true : nil
        value.coverage = (saved["coverage"] as? Int).flatMap(Coverage.init(rawValue:))
        value.closeRate = CloseRate(rawValue:saved["closeRate"] as? String ?? "") ?? .normal
        value.artifactLimit = (saved["artifactLimit"] as? String).flatMap(DetailLimit.Level.init(rawValue:))
        value.nativeRate = NativeRate(rawValue:saved["nativeRate"] as? String ?? "") ?? .normal
        value.mix = Mix(rawValue:saved["mix"] as? String ?? "") ?? .balanced
        value.accent = Accent(rawValue:saved["accent"] as? String ?? "") ?? .automatic
        value.hold = Hold(rawValue:saved["hold"] as? String ?? "") ?? .normal
        value.shape = Shape(rawValue:saved["shape"] as? String ?? "") ?? .automatic
        value.bestMoments = saved["bestMoments"] as? Bool ?? false
        return value
    }

    func save(to defaults: UserDefaults) {
        defaults.set(["referenceDirector":referenceDirector == true,"coverage":coverage?.rawValue ?? 0,"width":width,"detail":detail.rawValue,"bestMoments":bestMoments,"shape":shape.rawValue,
                      "artifactLimit":artifactLimit?.rawValue ?? "","closeRate":closeRate.rawValue,"nativeRate":nativeRate.rawValue,"mix":mix.rawValue,"accent":accent.rawValue,"hold":hold.rawValue],forKey:Self.key)
    }
}

struct ContextReadout: Equatable {
    var replay = false
    var numbers = [Int]()
    var step = 0
    var total = 0
    var panels = [String]()
    var caption: DirectorCaption?
    var zoomGuard = DetailLimit.Report()

    var title: String {
        guard !numbers.isEmpty else { return "" }
        let count = numbers.count
        return "\(count) " + (count == 1 ? "photo" : "photos") + " · " + numbers.map(String.init).joined(separator:", ")
    }
}
