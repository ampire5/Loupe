import CoreGraphics

/// What a photo's subjects are and where (smart zoom spec §5): rects normalised to the oriented photo, origin top-left,
/// y down, as `ViewTransform.center`. Found by `SubjectDetector`, kept in memory and in `Loupe.db`; `version` voids
/// stored boxes when the detection changes.
public struct SubjectBoxes: Codable, Equatable, Sendable {
    public static let version = 8

    public var analysisID: String? = nil
    public var version: Int
    public var faces: [CGRect]
    public var people: [CGRect]
    /// Animals and the things in front (Vision's foreground instances).
    public var objects: [CGRect]
    /// Top-down occupied strips for foreground instances. Old analyses and
    /// rectangle-only detectors have no strips. No mask pixels are persisted.
    package var outlines: [[CGRect]]? = nil
    /// Where the eye goes (attention saliency), also without a subject.
    public var saliency: [CGRect]
    /// What the custom detector found (`ModelDetector`, detector.conf's model and classes), each with its
    /// confidence; empty when it was not looked for. `boxes(_:)` gives those at `SubjectFraming.detector.score` or more.
    public var detections: [Detection] = []
    /// Body landmarks in oriented photo coordinates, in MontageEdit's joint order.
    /// A missing value means pose analysis was not requested. An empty array is a completed request.
    package var poses: [[Int: CGPoint]]? = nil
    package var poseAspect: CGFloat? = nil
    /// A box of a class of the custom detector and how sure the model is of it.
    public struct Detection: Codable, Equatable, Sendable {
        public var kind: SubjectKind
        public var rect: CGRect
        public var score: Double
        public init(kind: SubjectKind, rect: CGRect, score: Double) {
            self.kind = kind
            self.rect = rect
            self.score = score
        }
    }
    /// The chain they were looked for with (`subject-target`): a kind it does not name was not looked for, so boxes
    /// found for another chain are looked for again.
    public var searched: [SubjectKind]
    /// Whether the photo was drawn with its EXIF orientation applied (`exif-orientation`): boxes of the other layout
    /// would land on a turned spot, so they are looked for again.
    public var applied: Bool
    /// The long side of the proxy they were found on: boxes from a coarse level are kept in memory only and looked for
    /// again once a finer level is in (`SubjectFinder.minimumProxy`).
    public var proxySide: Int

    public init(faces: [CGRect], people: [CGRect], objects: [CGRect], saliency: [CGRect],
                searched: [SubjectKind] = SubjectKind.vision, applied: Bool = true, proxySide: Int = 1536,
                detections: [Detection] = []) {
        version = Self.version
        self.detections = detections
        self.searched = searched
        self.applied = applied
        self.proxySide = proxySide
        self.faces = faces
        self.people = people
        self.objects = objects
        self.saliency = saliency
    }

    public var isEmpty: Bool { faces.isEmpty && people.isEmpty && objects.isEmpty && saliency.isEmpty && detections.isEmpty }

    /// The boxes of `kind`: a custom class's at the detector's score or more; a target of several classes, the ones
    /// `SubjectFraming.pick` frames (empty when they are not all found or too far apart).
    public func boxes(_ kind: SubjectKind, framing: DetectorFraming? = nil) -> [CGRect] {
        if kind.isCombination { return SubjectFraming.pick(self, kind, framing: framing) ?? [] }
        switch kind {
        case .face: return faces
        case .person: return people
        case .object: return objects
        case .saliency: return saliency
        default:
            let score = (framing ?? SubjectFraming.detector).score
            return detections.filter { $0.kind == kind && $0.score >= score }.map(\.rect)
        }
    }

    /// Replaces the boxes of `kind` (one kind, not a combination); a detection keeps its score.
    public mutating func set(_ kind: SubjectKind, _ rects: [CGRect]) {
        switch kind {
        case .face: faces = rects
        case .person: people = rects
        case .object: objects = rects; outlines = nil
        case .saliency: saliency = rects
        default: detections.removeAll { $0.kind == kind && !rects.contains($0.rect) }
        }
    }

    private enum CodingKeys: String, CodingKey {
        case version, faces, people, objects, saliency, detections, searched, applied, proxySide, analysisID, poses, poseAspect, outlines
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        analysisID = try c.decodeIfPresent(String.self, forKey: .analysisID)
        version = try c.decode(Int.self, forKey: .version)
        outlines = try c.decodeIfPresent([[CGRect]].self, forKey: .outlines)
        poses = try c.decodeIfPresent([[Int: CGPoint]].self, forKey: .poses)
        poseAspect = try c.decodeIfPresent(CGFloat.self, forKey: .poseAspect)
        faces = try c.decode([CGRect].self, forKey: .faces)
        people = try c.decode([CGRect].self, forKey: .people)
        objects = try c.decode([CGRect].self, forKey: .objects)
        saliency = try c.decode([CGRect].self, forKey: .saliency)
        detections = try c.decodeIfPresent([Detection].self, forKey: .detections) ?? []
        searched = try c.decode([SubjectKind].self, forKey: .searched)
        applied = try c.decode(Bool.self, forKey: .applied)
        proxySide = try c.decode(Int.self, forKey: .proxySide)
    }
}

/// A kind of subject, as `subject-target` and detector.conf name it: one of Vision's (`face`, `person`, `object`,
/// `saliency`), a class of the custom detector by the name detector.conf gives it, or several of those joined by `+`,
/// framed together.
public struct SubjectKind: Hashable, Codable, Sendable, CustomStringConvertible {
    public let rawValue: String

    /// Nil for a name that is no kind: a class's name is lower-case letters, digits and `-`, starting with a letter; a
    /// combination joins distinct classes (not Vision's kinds). Whether a class is the detector's is detector.conf's to
    /// check (`DetectorSetup.parse`).
    public init?(rawValue: String) {
        let names = rawValue.split(separator: "+", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard names.allSatisfy(Self.isName) else { return nil }
        if names.count > 1 {
            guard names.allSatisfy({ n in !Self.vision.contains { $0.rawValue == n } }), Set(names).count == names.count
            else { return nil }
        }
        self.rawValue = names.joined(separator: "+")
    }

    private init(_ name: String) { rawValue = name }

    static func isName(_ s: String) -> Bool {
        guard let first = s.unicodeScalars.first, ("a"..."z").contains(first) else { return false }
        return s.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
    }

    public init(from decoder: Decoder) throws {
        let name = try decoder.singleValueContainer().decode(String.self)
        guard let kind = Self(rawValue: name) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "no kind \(name)"))
        }
        self = kind
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }

    public static let face = Self("face"), person = Self("person"), object = Self("object"), saliency = Self("saliency")

    /// Vision's kinds, found on every photo.
    public static let vision: [SubjectKind] = [.face, .person, .object, .saliency]

    /// The kinds a combination joins; one kind is itself.
    public var parts: [SubjectKind] { rawValue.split(separator: "+").map { Self(String($0)) } }
    public var isCombination: Bool { rawValue.contains("+") }
    /// A class of the custom detector, or a combination of them.
    public var isCustom: Bool { !Self.vision.contains(self) }

    /// The name the status bar and the toasts use ("Face", "Cat+Ball").
    public var title: String {
        let names: [String: String] = ["face": "Face", "person": "Person", "object": "Object", "saliency": "Eye"]
        return parts.map { names[$0.rawValue] ?? $0.rawValue.capitalized }.joined(separator: "+")
    }

    public var description: String { rawValue }
}

extension SubjectBoxes {
    /// Playback may visit two measured subregions of a single subject
    /// sequentially. Simultaneous inserts have a separate per-parent limit.
    package func inspectionRoute(_ framing: DetectorFraming) -> [Detection] {
        guard !framing.insetKinds.isEmpty, !framing.pairedKinds.isEmpty,
              detections.count <= 256, (poses?.count ?? 0) <= 1 else { return [] }
        let owners = people + detections.filter {
            framing.panelPeople.contains($0.kind) && $0.score >= framing.score
        }.map(\.rect)
        for regions in [owners, faces] {
            if let first = regions.first, regions.contains(where: { !first.intersects($0) }) { return [] }
        }
        let insets = detections.filter { framing.insetKinds.contains($0.kind) && $0.score >= framing.score }
        let parents = detections.filter { hit in
            framing.pairedKinds.contains(hit.kind) && hit.score >= framing.score && insets.contains {
                hit.rect.contains($0.rect) && $0.rect.width * $0.rect.height < 0.15 * hit.rect.width * hit.rect.height
            }
        }
        guard parents.count == 1, let parent = parents.first?.rect else { return [] }
        let candidates = insets.filter {
            parent.contains($0.rect) && $0.rect.width * $0.rect.height < 0.15 * parent.width * parent.height
        }
        let ordered = MontageEdit.montageHits(candidates,score:framing.score)
        guard let first = ordered.first else { return [] }
        guard let second = ordered.dropFirst().first(where: {
            !first.rect.intersects($0.rect) && first.kind == $0.kind
        }) else { return [first] }
        return [first,second]
    }

    /// Work on a framing copy. Raw boxes remain available for overlays and cache reuse.
    package func pairedForFraming(_ framing: DetectorFraming) -> Self {
        guard !framing.pairedKinds.isEmpty, detections.count >= 2, detections.count <= 256 else { return self }
        let selected = detections.filter { framing.pairedKinds.contains($0.kind) && $0.score >= framing.score }
        guard selected.count >= 2 else { return self }
        let hits = MontageEdit.montageHits(selected, score: framing.score)
        let owners = people + detections.filter {
            framing.panelPeople.contains($0.kind) && $0.score >= framing.score
        }.map(\.rect)
        func owner(_ r: CGRect, lower: Bool) -> Int? {
            let p = CGPoint(x:r.midX,y:r.midY)
            return owners.indices.filter { index in
                let box = owners[index]
                return (lower ? box.insetBy(dx:-0.08*box.width,dy:-0.08*box.height) : box).contains(p)
            }.min {
                owners[$0].width * owners[$0].height < owners[$1].width * owners[$1].height
            }
        }
        let ids = hits.map { owner($0.rect,lower:framing.lowerBodyPairKinds.contains($0.kind)) }
        let lowerHits = hits.indices.filter { framing.lowerBodyPairKinds.contains(hits[$0].kind) }
        func matchedLegPose(_ a: CGRect, _ b: CGRect) -> [Int:CGPoint]? {
            let first = a.insetBy(dx:-0.5*a.width,dy:-0.5*a.height)
            let second = b.insetBy(dx:-0.5*b.width,dy:-0.5*b.height)
            return poses?.prefix(10).first { nodes in
                guard let left = nodes[13], let right = nodes[14] else { return false }
                return (first.contains(left) && second.contains(right)) || (first.contains(right) && second.contains(left))
            }
        }
        func legRegion(_ a: CGRect, _ b: CGRect, pose: [Int:CGPoint]?) -> CGRect {
            let pair = a.union(b)
            guard let pose else { return pair }
            let points = [9,10,11,12,13,14].compactMap { pose[$0] }
            let bounds = points.reduce(pair) { $0.union(CGRect(x:$1.x,y:$1.y,width:0.001,height:0.001)) }
            return bounds.insetBy(dx:-0.04*bounds.width,dy:-0.035*bounds.height)
                .intersection(CGRect(x:0,y:0,width:1,height:1))
        }
        func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
            let common = a.intersection(b)
            return common.isNull ? 0 : common.width*common.height/min(a.width*a.height,b.width*b.height)
        }
        var result = self
        var used = Set<Int>()
        var combined = [Detection]()
        for i in hits.indices where !used.contains(i) {
            let a = hits[i].rect
            var nearest: Int?
            var nearestPose: [Int:CGPoint]?
            var best = CGFloat.infinity
            for j in hits.indices where j > i && !used.contains(j) {
                let b = hits[j].rect
                let lower = framing.lowerBodyPairKinds.contains(hits[i].kind) && framing.lowerBodyPairKinds.contains(hits[j].kind)
                if lower {
                    let pose = matchedLegPose(a,b)
                    let sameOwner = ids[i] != nil && ids[i] == ids[j]
                    let onlyPair = owners.isEmpty && lowerHits.count == 2 && (poses?.count ?? 0) <= 1 && faces.count <= 1
                    guard overlap(a,b) < 0.45, pose != nil || sameOwner || onlyPair else { continue }
                    let cost = hypot(a.midX-b.midX,a.midY-b.midY) + (pose == nil ? 1 : 0)
                    if cost < best { best = cost; nearest = j; nearestPose = pose }
                    continue
                }
                guard hits[i].kind == hits[j].kind, ids[i] == ids[j] else { continue }
                let w = (a.width+b.width)/2, h = (a.height+b.height)/2
                let dx = abs(a.midX-b.midX)/w, dy = abs(a.midY-b.midY)/h
                guard min(a.width,b.width) >= 0.48*max(a.width,b.width),
                      min(a.height,b.height) >= 0.48*max(a.height,b.height),
                      dx >= 0.52, dx <= 2.05, dy <= min(0.88,0.75*dx),
                      ids[i] != nil || owners.isEmpty else { continue }
                let cost = hypot(dx-1,dy)
                if cost < best { best = cost; nearest = j; nearestPose = nil }
            }
            if let j = nearest {
                used.insert(j)
                let lower = framing.lowerBodyPairKinds.contains(hits[i].kind) && framing.lowerBodyPairKinds.contains(hits[j].kind)
                if lower {
                    for k in lowerHits where k > i && (overlap(hits[k].rect,a) > 0.65 || overlap(hits[k].rect,hits[j].rect) > 0.65) {
                        used.insert(k)
                    }
                }
                let region = lower ? legRegion(a,hits[j].rect,pose:nearestPose) : a.union(hits[j].rect)
                combined.append(.init(kind:hits[i].kind,rect:region,
                                      score:min(hits[i].score,hits[j].score)))
            } else {
                combined.append(hits[i])
            }
        }
        guard !used.isEmpty else { return self }
        result.detections.removeAll { framing.pairedKinds.contains($0.kind) && $0.score >= framing.score }
        result.detections.append(contentsOf:combined)
        return result
    }
}
