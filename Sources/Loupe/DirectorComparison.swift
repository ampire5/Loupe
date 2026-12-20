import AppKit
import LoupeCore

struct DirectorComparison: Sendable, Equatable {
    static func == (a: Self, b: Self) -> Bool {
        a.config.detectorMode == b.config.detectorMode && a.config.detectorSetup == b.config.detectorSetup
            && a.config.smartZoomOptions == b.config.smartZoomOptions && a.boxes == b.boxes
            && a.view.imageSize == b.view.imageSize && a.view.viewSize == b.view.viewSize && a.browse == b.browse
    }

    var config: Config
    var boxes: SubjectBoxes?
    var view: ViewTransform
    var browse: BrowseFraming

    struct Row: Sendable {
        var name: String
        var reference: DirectorSummary
        var zoom: Double?
        var crop: CGRect?
    }

    @concurrent func results() async -> [Row] {
        var list: [Row] = []
        let framing = DetectorFraming(config.detectorSetup)
        var copy = config
        copy.detector = true
        for mode in config.detectorSetup.modes {
            if Task.isCancelled { return [] }
            guard let summary = mode.composition.directorSummary else { continue }
            var row = Row(name: mode.name, reference: summary)
            if let boxes, view.imageSize.width > 0, view.imageSize.height > 0,
               view.viewSize.width > 0, view.viewSize.height > 0 {
                copy.detectorMode = mode.name
                let rules = ZoomRules(config: copy, editingProfile: true)
                var selection = browse
                selection.useProfile(mode.name)
                for kind in selection.chain(rules.chain) {
                    guard let c = SubjectFraming.composition(boxes, kind: kind, options: rules.composition,
                        imageSize: view.imageSize, framing: framing) else { continue }
                    let target = c.transform(view.withMode(.fit), autoZoom: true, size: selection.size(of: kind, rules: rules))
                    row.zoom = target.scale / view.fitScale
                    let visible = target.visibleRect
                    row.crop = CGRect(x: visible.minX / view.imageSize.width, y: visible.minY / view.imageSize.height,
                                      width: visible.width / view.imageSize.width, height: visible.height / view.imageSize.height)
                        .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
                    break
                }
            }
            list.append(row)
        }
        return list
    }
}

@MainActor final class DirectorRow: NSButton {
    var select: ((String) -> Void)?
    private var row: DirectorComparison.Row?
    private var caption = "", metrics = "", zoom = ""
    private var selected = false
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        title = ""; isBordered = false
        heightAnchor.constraint(equalToConstant: 54).isActive = true
        target = self; action = #selector(pick)
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    @objc private func pick() { if let row { select?(row.name) } }

    func update(_ item: DirectorComparison.Row, current: String) {
        row = item
        selected = item.name == current
        caption = SmartZoomPanel.directorTitle(item.name)
        let s = item.reference
        func percent(_ x: Double) -> String { "\(Int((100 * x).rounded()))%" }
        metrics = "Face \(percent(s.faceShare))  ·  Top \(percent(s.subject.minY))  ·  Side \(percent(s.nearestSide))"
        zoom = item.zoom.map { String(format: "%.2f×", $0) } ?? "—"
        let help = "\(caption) · \(s.samples) reference close-ups. Face leads in \(percent(s.faceShare)). Average top gap \(percent(s.subject.minY)), nearest side \(percent(s.nearestSide)). Auto framing on this photo: \(zoom) Fit."
        toolTip = help
        setAccessibilityLabel(help)
        setAccessibilityValue(selected ? "Selected" : "")
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let row else { return }
        let accent: NSColor = selected ? .systemTeal : .systemIndigo
        NSColor.white.withAlphaComponent(isHighlighted ? 0.17 : 0.055).setFill()
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8)
        outline.fill()
        if selected { accent.setStroke(); outline.lineWidth = 1.5; outline.stroke() }
        func diagram(_ rect: CGRect, _ box: CGRect, _ tint: NSColor) {
            NSColor.black.withAlphaComponent(0.52).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).fill()
            let crop = CGRect(x: rect.minX + box.minX * rect.width, y: rect.minY + box.minY * rect.height,
                              width: box.width * rect.width, height: box.height * rect.height)
            tint.withAlphaComponent(0.4).setFill(); tint.setStroke()
            let region = NSBezierPath(roundedRect: crop, xRadius: 2, yRadius: 2)
            region.fill(); region.stroke()
        }
        diagram(CGRect(x: 8, y: 12, width: 49, height: 30), row.reference.subject, selected ? accent : .systemPurple)
        let width = bounds.width
        if let crop = row.crop {
            diagram(CGRect(x: width - 48, y: 8, width: 37, height: 20), crop, .systemTeal)
        }
        func text(_ s: String, _ frame: CGRect, _ font: NSFont, _ color: NSColor, right: Bool = false) {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail; style.alignment = right ? .right : .left
            (s as NSString).draw(in: frame, withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
        }
        text(caption, CGRect(x: 65, y: 9, width: width - 121, height: 18),
             .systemFont(ofSize: 12, weight: .semibold), selected ? accent : .labelColor)
        text(metrics, CGRect(x: 65, y: 29, width: width - 121, height: 17), .systemFont(ofSize: 10), .secondaryLabelColor)
        text(zoom, CGRect(x: width - 56, y: 30, width: 47, height: 16),
             .monospacedDigitSystemFont(ofSize: 11, weight: .medium), .systemTeal, right: true)
    }
}
