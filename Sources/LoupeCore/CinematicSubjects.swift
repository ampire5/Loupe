import Foundation

/// Camera-specific selection of independent subjects. A group can still keep
/// peripheral details in context under the profile's ordinary crop protection.
struct CinematicSubjects {
    let kinds: [SubjectKind]
    let framing: DetectorFraming
    private let regions: [SubjectKind: [CGRect]]
    private let people: [CGRect]
    let hasAnchor: Bool

    init(boxes: SubjectBoxes, chain: [SubjectKind], framing: DetectorFraming) {
        self.framing = framing
        var seen = Set<SubjectKind>()
        kinds = chain.flatMap(\.parts).filter { seen.insert($0).inserted }
        let byKind = Dictionary(uniqueKeysWithValues: kinds.map { kind in
            (kind, boxes.boxes(kind, framing: framing).compactMap(SubjectFraming.validRect))
        })
        regions = byKind
        people = boxes.people.compactMap(SubjectFraming.validRect)
        let available = chain.filter { kind in kind.parts.allSatisfy { !(byKind[$0] ?? []).isEmpty } }
        hasAnchor = available.flatMap(\.parts).contains { kind in
            !Self.handDetail(kind) && !Self.anonymous(kind) && (byKind[kind] ?? []).contains { rect in
                Self.head(kind, framing: framing) || !Self.edgeFragment(rect)
            }
        }
    }

    private static func head(_ kind: SubjectKind, framing: DetectorFraming) -> Bool {
        kind == .face || framing.heads.contains(kind)
    }

    private static func anonymous(_ kind: SubjectKind) -> Bool { kind == .object || kind == .saliency }

    private static let handNames: Set<String> = ["hand", "hands", "palm", "palms", "wrist", "wrists", "finger", "fingers", "thumb", "thumbs"]

    private static func handDetail(_ kind: SubjectKind) -> Bool {
        let words = kind.rawValue.split(separator: "-").map(String.init)
        if words.count == 1 { return handNames.contains(words[0]) }
        if words.count == 2 {
            let sides: Set<String> = ["left", "right"]
            return (sides.contains(words[0]) && handNames.contains(words[1]))
                || (handNames.contains(words[0]) && sides.contains(words[1]))
        }
        return false
    }

    /// A small region flush with the original photo's boundary can be a cut-off
    /// detail. In the example that motivated this check a 2.5% region was less
    /// than one percent of its height from the edge. Keep it in a wider group.
    private static func edgeFragment(_ rect: CGRect) -> Bool {
        rect.width * rect.height <= 0.05
            && (min(rect.minX, 1 - rect.maxX) <= 0.05 * rect.width
                || min(rect.minY, 1 - rect.maxY) <= 0.05 * rect.height)
    }

    func independentRegions(_ kind: SubjectKind) -> [CGRect] {
        guard !Self.handDetail(kind), !(kind == .saliency && hasAnchor) else { return [] }
        return (regions[kind] ?? []).filter { rect in
            if hasAnchor || Self.anonymous(kind), !Self.head(kind, framing: framing), Self.edgeFragment(rect) { return false }
            // An unlabelled foreground patch inside a much larger person may be
            // a limb. A named object still has its own profile target.
            if Self.anonymous(kind), people.contains(where: { person in
                let area = rect.width * rect.height
                let overlap = rect.intersection(person)
                return area <= 0.25 * person.width * person.height && !overlap.isEmpty
                    && overlap.width * overlap.height >= 0.8 * area
            }) { return false }
            return true
        }
    }

    func groupRegions(_ kind: SubjectKind) -> [SubjectComposition.Region] {
        guard kind.parts.contains(where: { !Self.handDetail($0) }),
              kind.parts.allSatisfy({ !(regions[$0] ?? []).isEmpty }) else { return [] }
        return kind.parts.flatMap { part in (regions[part] ?? []).map { .init(kind: part, rect: $0) } }
    }

    /// Anonymous foreground may help connect a route but a recognized subject
    /// takes precedence for its automatic resting frame.
    func preferredEnding(_ kind: SubjectKind) -> Bool {
        !hasAnchor || !Self.anonymous(kind)
    }
}
