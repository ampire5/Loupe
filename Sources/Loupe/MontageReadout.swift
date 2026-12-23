import AppKit

/// A presentation sample. Missing timing means the next composition isn't ready yet.
struct MontageReadout: Equatable {
    var playing: Bool
    var panels: Int
    var elapsed: Double = 0
    var span: Double = 0
    var rate: Double = 1
    var advancing: Bool = false
    var beat: String?
    var sequence: String?

    var visible: Bool { playing || panels > 1 || (span > 0 && elapsed > 0 && elapsed < span) }
    var fraction: Double { span > 0 ? min(1, max(0, elapsed / span)) : 0 }
    var seconds: Double? {
        guard span > 0, rate > 0, !playing || advancing else { return nil }
        return max(0, span - elapsed) / rate
    }
    var label: String {
        if !playing && span == 0 && panels > 1 { return "\(panels) panels" }
        let count = panels > 1 ? " · \(panels) panels" : ""
        if let seconds, playing || (elapsed > 0 && elapsed < span) {
            return String(format: "%.1f s", ceil(seconds * 10 - 1e-8) / 10) + count
        }
        return (playing ? "Preparing" : "Paused") + count
    }
}

/// Owns only the transport readout. Clock samples never relayout the rest of the status bar.
@MainActor final class CutClockView: NSView {
    private var sample: MontageReadout?
    var monochrome = false { didSet { if oldValue != monochrome { needsDisplay = true } } }
    var fillColor: NSColor { monochrome ? .white.withAlphaComponent(0.9) : .systemTeal }
    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(_ next: MontageReadout) {
        guard next != sample else { return }
        if sample?.playing != next.playing || sample?.panels != next.panels {
            let count = next.panels > 1 ? ", \(next.panels) panels" : ""
            setAccessibilityLabel((next.playing ? "Playing" : "Paused") + count)
        }
        sample = next
        if isHidden == next.visible {
            isHidden = !next.visible
            superview?.needsLayout = true
        }
        if next.visible { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let sample else { return }
        let symbol = sample.playing ? "play.fill" : "pause.fill"
        let ink = NSColor.white.withAlphaComponent(0.9)
        let y = bounds.midY
        NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(hierarchicalColor: ink))?
            .draw(in: NSRect(x: 0, y: y - 5, width: 10, height: 10))
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
                                                          .foregroundColor: ink]
        let title = sample.label as NSString
        let width = title.size(withAttributes: attributes).width
        title.draw(at: NSPoint(x: 15, y: y - 7), withAttributes: attributes)
        let x = ceil(22 + width)
        guard sample.seconds != nil, bounds.width - x >= 12 else { return }
        let track = NSRect(x: x, y: y - 1.5, width: bounds.width - x, height: 3)
        NSColor.white.withAlphaComponent(0.22).setFill()
        NSBezierPath(roundedRect: track, xRadius: 1.5, yRadius: 1.5).fill()
        fillColor.setFill()
        NSBezierPath(roundedRect: NSRect(x: x, y: track.minY, width: track.width * sample.fraction, height: 3),
                     xRadius: 1.5, yRadius: 1.5).fill()
    }
}

/// A short, unboxed transport cue. No animation or view remains active at rest.
@MainActor final class MontageCue: NSView {
    private var playing = false
    private var generation = 0
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func show(playing: Bool) {
        generation += 1
        let token = generation
        self.playing = playing
        isHidden = false
        alphaValue = 1
        needsDisplay = true
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.38) { [weak self] in
            guard let self, generation == token else { return }
            NSAnimationContext.runAnimationGroup { animation in
                animation.duration = reduce ? 0 : 0.28
                animator().alphaValue = 0
            } completionHandler: { [weak self] in
                Task { @MainActor in if self?.generation == token { self?.isHidden = true } }
            }
        }
    }
    override func draw(_ dirtyRect: NSRect) {
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 4
        shadow.shadowColor = .black.withAlphaComponent(0.55)
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.set()
        NSColor.white.withAlphaComponent(0.82).setFill()
        let bars: [CGFloat] = playing ? [26, 22, 18, 14, 10, 6] : [24, 24, 0, 24, 24]
        for (i, h) in bars.enumerated() where h > 0 {
            let x = bounds.midX + (CGFloat(i) - CGFloat(bars.count - 1) / 2) * 4.5
            NSBezierPath(roundedRect: NSRect(x: x - 1.6, y: bounds.midY - h / 2, width: 3.2, height: h),
                         xRadius: 1.6, yRadius: 1.6).fill()
        }
    }
}
