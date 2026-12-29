import Foundation

public struct SubjectComposition: Equatable, Sendable {
    public struct Region: Equatable, Sendable {
        public var kind: SubjectKind
        public var rect: CGRect
    }
    public var frame: CGRect
    public var desiredCenter: CGPoint
    public var maxZoom: Double
    public var panOverflow = CompositionOptions.PanOverflow.fit
    public var objects: [CGRect] = []
    public var support: CGRect? = nil
    public var circles: [Region] = []
    public var protectedRegions: [Region] = []
    var directorScene: DirectorScene?
    var adaptiveContext = 0.0
    var contextRegions: [Region] = []
    var interaction: CGRect?

    /// The desired center projected onto the range preserving every selected box where it fits.
    /// An oversized axis keeps the weighted center; photo bounds always take precedence.
    public func transform(_ t: ViewTransform, autoZoom: Bool, size: Double) -> ViewTransform {
        resolve(t, autoZoom: autoZoom, size: size).transform
    }

    func proposedTransform(_ t: ViewTransform, autoZoom: Bool, size: Double) -> ViewTransform {
        guard t.imageSize.width > 0, t.imageSize.height > 0, t.viewSize.width > 0, t.viewSize.height > 0 else { return t }
        var result = t
        if autoZoom {
            let q = min(max(size, 0.2), 1)
            let s = min(t.viewSize.width * q / (frame.width * t.imageSize.width),
                        t.viewSize.height * q / (frame.height * t.imageSize.height), maxZoom)
            // Fit is the useful lower bound, even when a tiny source exceeds the native cap at Fit.
            result = s <= t.fitScale ? t.withMode(.fit) : t.withMode(.actual(s))
        }
        func project(_ target: Double, _ lo: Double, _ hi: Double, _ window: Double) -> Double {
            guard window < 1 else { return 0.5 }
            var lower = window / 2, upper = 1 - window / 2
            if hi - lo <= window + 1e-12 {
                lower = max(lower, hi - window / 2)
                upper = min(upper, lo + window / 2)
            }
            if lower > upper { return min(max(target, window / 2), 1 - window / 2) }
            return min(max(target, lower), upper)
        }
        let window = CGSize(width: result.viewSize.width / (result.scale * result.imageSize.width),
                            height: result.viewSize.height / (result.scale * result.imageSize.height))
        result.center = CGPoint(x: project(desiredCenter.x, frame.minX, frame.maxX, window.width),
                                y: project(desiredCenter.y, frame.minY, frame.maxY, window.height))
        result = result.clamped
        if !autoZoom && panOverflow == .keep && !objects.isEmpty {
            let visible = CGRect(x: result.center.x - window.width / 2, y: result.center.y - window.height / 2,
                                 width: window.width, height: window.height)
            if !objects.contains(where: { visible.intersects($0) }),
               let nearest = objects.min(by: {
                   hypot($0.midX - desiredCenter.x, $0.midY - desiredCenter.y)
                       < hypot($1.midX - desiredCenter.x, $1.midY - desiredCenter.y)
               }) {
                result.center = CGPoint(x: nearest.midX, y: nearest.midY)
            }
        }
        return result.clamped
    }
}

extension SubjectFraming {
    public static func composition(_ boxes: SubjectBoxes, kind: SubjectKind,
                                   options: CompositionOptions, imageSize: CGSize, framing: DetectorFraming? = nil) -> SubjectComposition? {
        guard imageSize.width.isFinite, imageSize.height.isFinite, imageSize.width > 0, imageSize.height > 0 else { return nil }
        let context = framing ?? detector
        var selected: [SubjectComposition.Region] = []
        for part in kind.parts {
            let rects = boxes.boxes(part, framing: context).compactMap(validRect)
            guard !rects.isEmpty else { return nil }
            selected += rects.map { .init(kind: part, rect: $0) }
        }
        return composition(boxes, selected: selected, expandHeads: kind.parts.count == 1,
                           options: options, imageSize: imageSize, framing: context)
    }

    /// Shared geometry for an explicit set of instances. Learned selection and legacy groups use the same solver.
    public static func composition(_ boxes: SubjectBoxes, selected: [SubjectComposition.Region], expandHeads: Bool,
                                   options: CompositionOptions, imageSize: CGSize, framing: DetectorFraming) -> SubjectComposition? {
        guard imageSize.width > 0, imageSize.height > 0, imageSize.width.isFinite, imageSize.height.isFinite else { return nil }
        let context = framing
        var objects: [CGRect] = []
        var circles: [SubjectComposition.Region] = []
        var union = CGRect.null, sx = 0.0, sy = 0.0, total = 0.0
        // A second instance elsewhere must not widen a localized pair.
        let action = options.actions.first { cue in
            cue.members.count == 2 && cue.members.allSatisfy(selected.contains)
                && selected.allSatisfy { item in cue.members.contains { $0.kind == item.kind } }
        }
        let selected = action?.members ?? selected
        let byKind = Dictionary(grouping: selected, by: \.kind)
        for part in byKind.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            let rects = byKind[part]!.compactMap { validRect($0.rect) }
            guard !rects.isEmpty else { continue }
            let configured = options.weights[part] ?? 1
            let weight = (configured.isFinite && configured > 0 ? configured : 1)
                / (options.normalization == .class ? Double(rects.count) : 1)
            objects += rects
            for r in rects {
                sx += r.midX * weight; sy += r.midY * weight; total += weight
                let box = expandHeads && (part == .face || context.heads.contains(part)) ? head(r) : r
                let radius = options.radius(for: part) * min(box.width * imageSize.width, box.height * imageSize.height) / 2
                let circle = CGRect(x: box.midX - radius / imageSize.width, y: box.midY - radius / imageSize.height,
                                    width: radius * 2 / imageSize.width, height: radius * 2 / imageSize.height)
                circles.append(.init(kind: part, rect: circle))
                union = union.union(circle)
            }
        }
        let margin = options.margin.isFinite ? min(max(options.margin, 0), 1) : 0.08
        let frame = union.insetBy(dx: -union.width * margin, dy: -union.height * margin)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard total > 0, let valid = validRect(frame) else { return nil }
        var result = SubjectComposition(frame: valid, desiredCenter: CGPoint(x: sx / total, y: sy / total),
                                        maxZoom: options.maxZoom.isFinite ? min(max(options.maxZoom, 0.25), 4) : 1,
                                        panOverflow: options.panOverflow, objects: objects)
        result.directorScene = options.directorStyle?.prepare(boxes, framing: framing, adapt: options.sceneContext)
        result.support = validRect(union)
        result.circles = circles
        if let action {
            result.interaction = action.members.reduce(CGRect.null) { $0.union($1.rect) }
        } else if !context.directorContext.isEmpty {
            result.interaction = interactionBounds(boxes, selected: byKind, image: imageSize, framing: context)
        }
        let selectedOnly = options.protectionScope == .selected
        let adaptive = selectedOnly && options.adaptiveContext > 0
        if adaptive { result.adaptiveContext = options.adaptiveContext }
        func protect(_ raw: CGRect, kind: SubjectKind, optional: Bool) {
            guard let cut = options.cropLimit(for: kind, framing: context),
                  let rect = validRect(raw) else { return }
            let pad = options.protectionPadding(for: kind, framing: context)
            guard let padded = validRect(rect.insetBy(dx: -rect.width * pad, dy: -rect.height * pad)) else { return }
            let region = SubjectComposition.Region(kind: kind,
                rect: padded.insetBy(dx: padded.width * cut, dy: padded.height * cut))
            if optional { result.contextRegions.append(region) }
            else { result.protectedRegions.append(region) }
        }
        if selectedOnly {
            for region in selected { protect(region.rect, kind: region.kind, optional: false) }
            if adaptive {
                for d in boxes.detections where d.score >= context.score && byKind[d.kind] == nil {
                    protect(d.rect, kind: d.kind, optional: !context.heads.contains(d.kind))
                }
            }
        } else {
            let kinds = Set(SubjectKind.vision + boxes.detections.map(\.kind))
            for kind in kinds.sorted(by: { $0.rawValue < $1.rawValue }) {
                guard options.cropLimit(for: kind, framing: context) != nil else { continue }
                for rect in boxes.boxes(kind, framing: context) { protect(rect, kind: kind, optional: false) }
            }
        }
        return result
    }
}

extension SubjectFraming {
    /// Pair order comes from the profile. A cue must involve a selected
    /// instance. Mere co-occurrence elsewhere in the picture is insufficient.
    static func interactionBounds(_ boxes: SubjectBoxes, selected: [SubjectKind: [SubjectComposition.Region]],
                                  image: CGSize, framing: DetectorFraming) -> CGRect? {
        guard boxes.detections.count <= 64 else { return nil }
        for cue in framing.directorContext where cue.isCombination {
            let parts = cue.parts
            guard parts.count == 2, selected[parts[0]] != nil || selected[parts[1]] != nil else { continue }
            func candidates(_ part: SubjectKind) -> [CGRect] {
                if let regions = selected[part] { return regions.compactMap { validRect($0.rect) } }
                return boxes.boxes(part, framing: framing).compactMap(validRect)
            }
            let first = candidates(parts[0]), second = candidates(parts[1])
            var best: CGRect?
            var distance = Double.infinity
            for a in first {
                for b in second {
                    let dx = max(0, a.minX - b.maxX, b.minX - a.maxX) * image.width
                    let dy = max(0, a.minY - b.maxY, b.minY - a.maxY) * image.height
                    let span = min(hypot(a.width * image.width, a.height * image.height),
                                   hypot(b.width * image.width, b.height * image.height))
                    // Taper the accepted gap with the smaller object's diagonal.
                    guard hypot(dx, dy) <= span * 0.5 else { continue }
                    let separation = hypot((a.midX - b.midX) * image.width, (a.midY - b.midY) * image.height)
                    if separation < distance { distance = separation; best = a.union(b) }
                }
            }
            if let best { return best }
        }
        return nil
    }
}
