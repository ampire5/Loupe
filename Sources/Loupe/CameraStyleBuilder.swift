import AppKit
import LoupeCore

/// User-supplied camera settings. A catalog is optional and never bundled.
struct CameraRecipe: Decodable, Sendable {
    let scene: String
    let mood: String
    let values: [String: String]
    let priorities: Priorities?

    struct Priorities: Decodable, Equatable, Sendable {
        let order: [SubjectKind]
        let weights: [String: Double]

        private func key(_ kind: SubjectKind) -> [String] { kind.parts.map(\.rawValue).sorted() }

        var valid: Bool {
            order.count <= 128 && Set(order.map(key)).count == order.count &&
                weights.allSatisfy { name, weight in
                    SubjectKind(rawValue: name)?.isCombination == false && (0.25...4).contains(weight)
                }
        }

        /// Keep every original rule. A recipe cannot introduce unknown model labels.
        func ranked(_ chain: [SubjectKind]) -> [SubjectKind] {
            let ranks = Dictionary(uniqueKeysWithValues: order.enumerated().map { (key($0.element), $0.offset) })
            return chain.map { ($0, ranks[key($0)] ?? order.count) }.sorted { $0.1 < $1.1 }.map(\.0)
        }

        func apply(to chain: inout [SubjectKind], options: inout CompositionOptions) {
            chain = ranked(chain)
            for part in Set(chain.flatMap(\.parts)) {
                if let value = weights[part.rawValue] { options.weights[part] = value }
            }
        }
    }

    static func decode(_ data: Data) -> [Self] {
        guard data.count <= 65536, let rows = try? JSONDecoder().decode([Self].self, from: data),
              !rows.isEmpty, rows.count <= 16 else { return [] }
        let scenes = Set(rows.map(\.scene)), moods = Set(rows.map(\.mood))
        guard scenes.count <= 4, moods.count <= 4, scenes.count * moods.count == rows.count,
              Set(rows.map { [$0.scene, $0.mood] }).count == rows.count,
              scenes.union(moods).allSatisfy({ (1...14).contains($0.count) && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } })
        else { return [] }
        for row in rows {
            var config = Config()
            guard row.priorities?.valid != false, Set(row.values.keys) == Config.profileCameraKeys,
                  row.values["smart-zoom"] == "frame", row.values["cinematic-motion"] == "yes",
                  row.values.allSatisfy({ config.set($0.key, $0.value) == .ok }) else { return [] }
        }
        return rows
    }

    static func load() -> [Self] {
        let url = Config.directory.appendingPathComponent("camera-styles.json")
        guard let file = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: 65537) else { return [] }
        return decode(data)
    }
}

/// A single retained view, updated only when the displayed parameters change.
@MainActor final class CameraProfileChart: NSView {
    struct Bar: Equatable {
        let name: String
        let value: String
        let fraction: Double
    }
    private(set) var bars = [Bar]()
    override var isFlipped: Bool { true }
    private var rows = [(name: String, stats: CameraSample.Stats)]()
    var expanded = false {
        didSet { updateControls(); invalidateIntrinsicContentSize(); needsDisplay = true }
    }
    var editPriority: ((SubjectKind, Bool, Double) -> Void)?
    private var subjects = [String: SubjectKind]()
    private var holds = [SubjectKind: Double]()
    private var finals = [SubjectKind: Double]()
    private var buttons = [NSButton]()
    private var editable = false
    var rowCount: Int { rows.count }
    var busy = false { didSet { if busy != oldValue { needsDisplay = true } } }

    func configure(chain: [SubjectKind], options: CompositionOptions, editable: Bool) {
        let mapping = Dictionary(chain.map { ($0.title, $0) }, uniquingKeysWith: { first, _ in first })
        guard mapping != subjects || holds != options.holdWeights || finals != options.finishWeights || editable != self.editable else { return }
        subjects = mapping
        holds = options.holdWeights
        finals = options.finishWeights
        self.editable = editable
        updateSubjects()
    }

    private func updateControls() {
        let needed = editable && hasSample ? shown * 2 : 0
        while buttons.count < needed {
            let b = NSButton(title: "", target: self, action: #selector(changePriority(_:)))
            b.tag = buttons.count
            b.identifier = .init(b.tag.isMultiple(of: 2) ? "smartzoom.hold-priority" : "smartzoom.finish-priority")
            b.controlSize = .mini
            b.bezelStyle = .rounded
            b.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
            buttons.append(b)
            addSubview(b)
        }
        for b in buttons {
            guard b.tag < needed, let kind = subjects[rows[b.tag / 2].name] else { b.isHidden = true; continue }
            b.isHidden = false
            let hold = b.tag.isMultiple(of: 2)
            let value = (hold ? holds : finals)[kind] ?? 1
            b.contentTintColor = hold ? .systemTeal : .systemOrange
            b.title = String(format: "%g× ▾", value)
            b.toolTip = hold ? "Multiply this target’s scheduled pauses. 0 skips the pause." :
                "Rank this target against available final shots. 1 keeps the default. Overview and Original stay fixed."
            b.setAccessibilityLabel((hold ? "Pause duration for " : "Final priority for ") + kind.title)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        for button in buttons where !button.isHidden {
            let right = button.tag.isMultiple(of: 2) ? bounds.width * 0.52 - 8 : bounds.width
            button.frame = CGRect(x: right - 52, y: CGFloat(154 + 51 * (button.tag / 2)), width: 52, height: 19)
        }
    }

    @objc private func changePriority(_ sender: NSButton) {
        let row = sender.tag / 2
        guard rows.indices.contains(row), let kind = subjects[rows[row].name] else { return }
        let hold = sender.tag.isMultiple(of: 2)
        let selected = (hold ? holds : finals)[kind] ?? 1
        let menu = NSMenu()
        for weight in [0.0, 0.5, 0.75, 1, 1.25, 1.5, 2, 3] {
            let suffix = weight == 1 ? "  Default" : weight == 0 ? (hold ? "  Skip pause" : "  Last choice") : ""
            let item = menu.addItem(withTitle: String(format: "%g×", weight) + suffix, action: #selector(applyPriority(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = (kind, hold, weight)
            item.state = weight == selected ? .on : .off
        }
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: sender.bounds.height), in: sender)
    }

    @objc func applyPriority(_ sender: NSMenuItem) {
        guard editable, let (kind, hold, value) = sender.representedObject as? (SubjectKind, Bool, Double) else { return }
        editPriority?(kind, hold, value)
    }

    private var shown: Int { expanded ? rows.count : min(3, rows.count) }
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: hasSample ? 140 + 51 * CGFloat(shown) : 86)
    }
    var hasSample = false {
        didSet { if oldValue != hasSample { invalidateIntrinsicContentSize(); needsDisplay = true } }
    }
    var byTime = false { didSet { updateSubjects() } }
    var summary: CameraSample.Summary? { didSet { updateSubjects() } }
    private func updateSubjects() {
        var all = summary?.subjects ?? [:]
        if summary != nil && editable {
            for name in subjects.keys where all[name] == nil { all[name] = .init() }
        }
        rows = all.map { (name: $0.key, stats: $0.value) }.sorted {
            if byTime, $0.stats.seconds != $1.stats.seconds { return $0.stats.seconds > $1.stats.seconds }
            if $0.stats.finishes != $1.stats.finishes { return $0.stats.finishes > $1.stats.finishes }
            if $0.stats.seconds != $1.stats.seconds { return $0.stats.seconds > $1.stats.seconds }
            return $0.name < $1.name
        }
        updateControls()
        let labels = rows.map { item in
            String(format: "%@ · %d holds, %.2f s average, %.1f s total · %d finishes",
                   item.name, item.stats.holds, item.stats.mean, item.stats.seconds, item.stats.finishes)
        }
        setAccessibilityValue((bars.map { $0.name + " " + $0.value } + [summary?.text].compactMap { $0 } + labels).joined(separator: ", "))
        toolTip = (["Simulated Cinema at 6144 × 3456. Wide below 1.3× Fit, Mid below 2×, Close from 2×.",
                    "Holds exclude travel and the final frame. Orange shows the share of all endings."] + labels).joined(separator: "\n")
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    func update(_ camera: CinematicController.Configuration) {
        let next = [
            Bar(name: "Zoom limit", value: String(format: "%g×", camera.maximumFitScale), fraction: (camera.maximumFitScale - 1) / 3),
            Bar(name: "Final crop", value: "+\(camera.finalCrop)%", fraction: Double(camera.finalCrop) / 100),
            Bar(name: "Strength", value: "\(Int((camera.intensity * 100).rounded()))%", fraction: camera.intensity),
            Bar(name: "Move", value: String(format: "%g s", Double(camera.movementMS) / 1000), fraction: Double(camera.movementMS) / 6000),
            Bar(name: "Pause", value: String(format: "%g s", Double(camera.pauseMS) / 1000), fraction: Double(camera.pauseMS) / 3000)
        ]
        guard bars != next else { return }
        bars = next
        setAccessibilityValue(next.map { $0.name + " " + $0.value }.joined(separator: ", "))
        needsDisplay = true
    }

    private func drawSubjects(_ summary: CameraSample.Summary) {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
        func label(_ text: String, x: CGFloat, y: CGFloat, right: Bool = false, color: NSColor = .labelColor) {
            let width = (text as NSString).size(withAttributes: attrs).width
            (text as NSString).draw(at: CGPoint(x: right ? x - width : x, y: y),
                                     withAttributes: [.font: font, .foregroundColor: color])
        }
        let half = bounds.width * 0.52
        label(byTime ? "Total hold · count" : "Holds · avg time", x: 0, y: 119, color: .systemTeal)
        label("Final frames", x: bounds.width, y: 119, right: true, color: .systemOrange)
        let maximum = max(0.01, rows.map { byTime ? $0.stats.seconds : $0.stats.mean }.max() ?? 0)
        for (index, row) in rows.prefix(shown).enumerated() {
            let y = CGFloat(138 + index * 51)
            let stats = row.stats
            let share = Double(stats.finishes) / Double(summary.total)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            (row.name as NSString).draw(in: CGRect(x: 0, y: y, width: bounds.width, height: 15),
                withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph])
            let pauseText = byTime ? String(format: "%.1f s · %d", stats.seconds, stats.holds)
                : String(format: "%d × %.2f s", stats.holds, stats.mean)
            label(stats.holds == 0 ? "—" : pauseText, x: 0, y: y + 19)
            label(String(format: "%d · %.1f%%", stats.finishes, share * 100), x: half + 9, y: y + 19)
            func bar(_ x: CGFloat, _ width: CGFloat, _ fraction: Double, _ color: NSColor) {
                var rect = CGRect(x: x, y: y + 37, width: max(0, width), height: 4)
                NSColor.white.withAlphaComponent(0.15).setFill()
                NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2).fill()
                guard fraction > 0 else { return }
                rect.size.width = max(1, rect.width * fraction)
                color.setFill()
                NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2).fill()
            }
            bar(0, half - 9, (byTime ? stats.seconds : stats.mean) / maximum, .systemTeal)
            bar(half + 9, bounds.width - half - 9, share, .systemOrange)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let colors: [NSColor] = [.systemTeal, .systemBlue, .systemIndigo, .systemOrange, .systemPink]
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
        if hasSample {
            let text = busy ? "Updating Cinema sample…" : summary?.text ?? "Calculating Cinema framing…"
            (text as NSString).draw(at: NSPoint(x: 0, y: 87), withAttributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium), .foregroundColor: NSColor.labelColor])
            if let summary, summary.total > 0 {
                drawSubjects(summary)
                var x: CGFloat = 0
                for (n, color) in zip([summary.wide, summary.medium, summary.close], [NSColor.systemTeal, .systemBlue, .systemOrange]) where n > 0 {
                    let width = bounds.width * CGFloat(n) / CGFloat(summary.total)
                    color.setFill()
                    NSBezierPath(roundedRect: CGRect(x: x, y: 105, width: max(1, width - 1), height: 7), xRadius: 2, yRadius: 2).fill()
                    x += width
                }
            }
        }
        for (i, bar) in bars.enumerated() {
            let y = CGFloat(i * 17 + 1)
            (bar.name as NSString).draw(at: NSPoint(x: 0, y: y), withAttributes: attributes)
            let text = bar.value as NSString
            text.draw(at: NSPoint(x: bounds.width - text.size(withAttributes: attributes).width, y: y), withAttributes: attributes)
            var track = NSRect(x: 76, y: y + 5, width: max(0, bounds.width - 132), height: 5)
            NSColor.white.withAlphaComponent(0.15).setFill()
            NSBezierPath(roundedRect: track, xRadius: 2.5, yRadius: 2.5).fill()
            track.size.width *= min(1, max(0, bar.fraction))
            colors[i].setFill()
            NSBezierPath(roundedRect: track, xRadius: 2.5, yRadius: 2.5).fill()
        }
    }
}

/// Optional offline sample. Never opens photos or runs a detector.
struct CameraSample: Sendable {
    struct Photo: Decodable, Sendable {
        let size: CGSize
        let boxes: SubjectBoxes
    }

    struct Stats: Equatable, Sendable {
        var holds = 0
        var seconds = 0.0
        var finishes = 0
        var mean: Double { holds == 0 ? 0 : seconds / Double(holds) }
    }

    struct Summary: Equatable, Sendable {
        var subjects = [String: Stats]()
        mutating func record(_ plan: CinematicPlan, stops: [ViewTransform], fit: ViewTransform,
                             camera: CinematicController.Configuration) -> ViewTransform {
            var targets = stops
            let last = stops.last ?? fit
            let namedEnding = camera.ending != .overview && camera.ending != .original
            let crop = namedEnding ? plan.finalCrop(for: last) : nil
            let end = crop?.applying(camera.finalCrop) ?? last
            let final = namedEnding && end != fit ? plan.subject(for: last)?.title : nil
            subjects[final ?? "Overview", default: Stats()].finishes += 1
            guard targets.count > 1, camera.movementMS > 0, camera.pauseMS > 0 else { return end }
            let timing = plan.timing(for: stops, from: fit, style: camera.style)
            targets[targets.count - 1] = end
            var from = fit, index = 0
            while index < targets.count - 1 {
                let (_, landed) = camera.flight(from: from, targets: targets, index: index, timing: timing)
                guard landed < targets.count - 1 else { break }
                let name = plan.subject(for: stops[landed])?.title ?? "Overview"
                let multiplier = timing.indices.contains(landed) ? timing[landed].hold : 1
                if multiplier > 0 {
                    subjects[name, default: Stats()].holds += 1
                    subjects[name, default: Stats()].seconds += Double(camera.pauseMS) * multiplier / 1000
                }
                from = targets[landed]
                index = landed + 1
            }
            return end
        }
        var wide = 0, medium = 0, close = 0
        var total: Int { wide + medium + close }
        var text: String { "Cinema ×\(total)     Wide \(wide)   Mid \(medium)   Close \(close)" }
    }

    struct Input: Sendable, Equatable {
        let chain: [SubjectKind]
        let options: CompositionOptions
        let size: Double
        let framing: DetectorFraming
        let camera: CinematicController.Configuration
    }

    let photos: [Photo]

    static func load() -> Self? {
        let url = Config.directory.appendingPathComponent("camera-sample.json")
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: 1_048_577), data.count <= 1_048_576,
              let rows = try? JSONDecoder().decode([Photo].self, from: data) else { return nil }
        let photos = rows.prefix(120).filter {
            $0.size.width > 0 && $0.size.height > 0 && $0.boxes.detections.count <= 64
        }
        return photos.isEmpty ? nil : Self(photos: photos)
    }

    @concurrent func evaluate(_ input: Input) async -> Summary? {
        let c = input.camera
        var result = Summary()
        for photo in photos {
            guard !Task.isCancelled else { return nil }
            let fit = ViewTransform(imageSize: photo.size, viewSize: CGSize(width: 6144, height: 3456))
            let plan = CinematicPath.plan(from: fit, boxes: photo.boxes, chain: input.chain, options: input.options,
                size: input.size, maximumFitScale: c.maximumFitScale, intensity: c.intensity,
                closeUps: c.closeUps, attention: c.attention, director: c.style == .director, framing: input.framing)
            let stops = plan.stops(from: fit, style: c.style, ending: c.ending, maximumStops: 4)
            let end = result.record(plan, stops: stops, fit: fit, camera: c)
            switch end.scale / fit.fitScale {
            case ..<1.3: result.wide += 1
            case ..<2: result.medium += 1
            default: result.close += 1
            }
        }
        return result
    }
}
