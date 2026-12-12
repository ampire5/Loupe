import AppKit
import LoupeCore

/// One utility projection lane for all windows. Yield at the same slice size as the history reader.
private actor StripCoverageProjection {
    static let shared = StripCoverageProjection()
    static let slice = 256

    func project(_ order: [URL], width: Int, snapshot: FileViewHistory.Snapshot?,
                 previous: CoverageReport) async -> CoverageReport? {
        var projection = previous.projecting(width: width, snapshot: snapshot)
        if projection.hasEvidence {
            for start in stride(from: 0, to: order.count, by: Self.slice) {
                guard !Task.isCancelled else { return nil }
                projection.include(order[start..<min(order.count, start + Self.slice)])
                await Task.yield()
            }
        }
        return projection.report
    }
}

/// The map occupies the padding below the thumbnails. It moves with the strip and shares its visibility.
@MainActor final class StripCoverageView: NSView, NSViewToolTipOwner {
    var onBegin: (() -> Bool)?
    var onCommit: ((Int) -> Void)?
    private let history: FileViewHistory
    private let reader = UUID()
    private var order: [URL] = []
    private var current = 0
    private var active = false
    private var report: CoverageReport?
    private var needsRead = true
    private var reading = false
    private var projectionTask: Task<Void, Never>?
    private var generation = 0
    // Confirmations can arrive during an asynchronous read or resize. Replay at most one slice on delivery.
    private var reportedDuringProjection: Set<Int> = []
    private var scrub = CoverageScrub()
    private var escapeMonitor: Any?

    init(history: FileViewHistory) {
        self.history = history
        super.init(frame: .zero)
        isHidden = true
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel("Viewing coverage")
        setAccessibilityHelp("Browse the current filmstrip and jump to a photo.")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        guard changed else { return }
        removeAllToolTips()
        if !bounds.isEmpty { _ = addToolTip(bounds, owner: self, userData: nil) }
        refresh()
    }

    func setOrder(_ order: [URL], current: Int, active: Bool) {
        cancelScrub()
        discardReport()
        self.order = order
        self.current = current
        self.active = active
        refresh()
    }

    func setCurrent(_ index: Int) {
        guard index != current else { return }
        cancelScrub()
        let old = current
        current = index
        invalidateMarker(at: old)
        invalidateMarker(at: index)
        if !isHidden { NSAccessibility.post(element: self, notification: .valueChanged) }
    }

    func setActive(_ active: Bool) {
        guard self.active != active else { return }
        self.active = active
        if !active {
            cancelScrub()
            cancelProjection()
        } else {
            requestIncompleteRead()
        }
        refresh()
    }

    /// A partial read gets one fresh attempt on the next reveal or explicit map action.
    private func requestIncompleteRead() {
        if !reading, report?.complete != true { needsRead = true }
    }

    private var canShow: Bool { active && !order.isEmpty && bounds.width >= 1 }

    private func refresh() {
        let shouldHide = !canShow
        if isHidden != shouldHide { isHidden = shouldHide }
        guard !shouldHide else {
            if isScrubbing { cancelScrub() }
            if projectionTask != nil { cancelProjection() }
            return
        }
        let epoch = history.currentEpoch
        let width = min(order.count, Int(bounds.width))
        if let report, report.epoch != epoch { discardReport() }
        if report == nil {
            report = CoverageReport(bins: CoverageBins(total: order.count, width: width), epoch: epoch, complete: false)
            needsDisplay = true
        }
        guard let report, projectionTask == nil, needsRead || report.bins.counts.count != width else { return }
        startProjection(width: width, previous: report)
    }

    private func startProjection(width: Int, previous: CoverageReport) {
        let order = self.order, history = self.history, reader = self.reader, generation = self.generation
        // Web results are excluded by the history writer, so their unmarked positions remain unknown.
        let read = needsRead && order.first.map { !WebImageLocation.owns($0) } == true
        needsRead = false
        guard read || previous.bins.counts.count != width else { return }
        reading = read
        projectionTask = Task.detached(priority: .utility) { [weak self] in
            let snapshot = read ? await history.readSnapshot(order, reader: reader) : nil
            guard !Task.isCancelled,
                  let projected = await StripCoverageProjection.shared.project(order, width: width, snapshot: snapshot, previous: previous),
                  !Task.isCancelled else { return }
            await self?.receive(projected, from: generation)
        }
    }

    private func receive(_ value: CoverageReport, from generation: Int) {
        guard self.generation == generation, canShow else { return }
        projectionTask = nil
        reading = false
        guard value.epoch == history.currentEpoch else {
            reportedDuringProjection.removeAll(keepingCapacity: true)
            refresh()
            return
        }
        var bins = value.bins
        if report?.epoch == value.epoch {
            for index in reportedDuringProjection { bins.record(index) }
        }
        reportedDuringProjection.removeAll(keepingCapacity: true)
        report = CoverageReport(bins: bins, epoch: value.epoch, complete: value.complete)
        if value.complete { needsRead = false }
        needsDisplay = true
        if window?.firstResponder === self { NSAccessibility.post(element: self, notification: .valueChanged) }
        refresh()
    }

    private func cancelProjection() {
        generation &+= 1
        projectionTask?.cancel()
        projectionTask = nil
        needsRead = needsRead || reading
        reading = false
        reportedDuringProjection.removeAll(keepingCapacity: true)
    }

    private func discardReport() {
        cancelProjection()
        report = nil
        needsRead = true
    }

    func historyChanged(_ dates: [URL: Date], repaired: Bool, invalidated: Bool, moved: Bool,
                        indexOf: (URL) -> Int?) {
        // A move can change membership while both the playlist and the history epoch stay the same.
        if moved { cancelScrub() }
        if invalidated || moved { discardReport() }
        guard canShow else {
            needsRead = needsRead || repaired || !dates.isEmpty
            return
        }
        if repaired, report?.complete != true { needsRead = true }
        refresh()
        for url in dates.keys {
            guard let index = indexOf(url) else { continue }
            if projectionTask != nil { reportedDuringProjection.insert(index) }
            if let bin = report?.bins.record(index) { setNeedsDisplay(binRect(bin).insetBy(dx: -2, dy: 0)) }
        }
        if reportedDuringProjection.count >= StripCoverageProjection.slice {
            cancelProjection()
            refresh()
        }
    }

    private var bins: CoverageBins? { report?.bins }

    // MARK: Drawing and help

    private func binRect(_ bin: Int) -> NSRect {
        let width = bounds.width / CGFloat(max(1, bins?.counts.count ?? 0))
        return NSRect(x: CGFloat(bin) * width, y: 0, width: width, height: bounds.height)
    }

    private func markerRect(at index: Int) -> NSRect? {
        guard let fraction = bins?.fraction(for: index) else { return nil }
        let x = min(max(CGFloat(fraction) * bounds.width, 2), bounds.width - 2)
        return NSRect(x: x.rounded() - 2, y: 0, width: 4, height: bounds.height)
    }

    private func invalidateMarker(at index: Int) {
        if let rect = markerRect(at: index) { setNeedsDisplay(rect) }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let report, !report.bins.counts.isEmpty else { return }
        let bins = report.bins
        let width = bounds.width / CGFloat(bins.counts.count)
        let first = min(bins.counts.count - 1, max(0, Int(dirtyRect.minX / width)))
        let last = min(bins.counts.count - 1, Int(max(0, dirtyRect.maxX) / width))
        let track = NSRect(x: bounds.minX, y: 1, width: bounds.width, height: bounds.height - 2)
        NSColor(white: 0.06, alpha: 0.92).setFill()
        track.fill()
        let accent = NSColor.controlAccentColor
        let hatch = NSBezierPath()
        for bin in first...max(first, last) {
            let count = bins.counts[bin]
            let total = bins.range(for: bin).count
            let x = CGFloat(bin) * width
            if !report.complete, count < total {
                // Diagonal dashes retain a distinct shape under monochrome or reduced-colour viewing.
                for column in Int(ceil(x))..<Int(ceil(x + width)) where column % 4 == 0 {
                    hatch.move(to: NSPoint(x: CGFloat(column), y: 1))
                    hatch.line(to: NSPoint(x: CGFloat(column) + 2, y: track.maxY))
                }
            } else if count == 0 {
                NSColor(white: 0.56, alpha: 0.82).setFill()
                NSRect(x: x, y: track.minY, width: width, height: 1).fill()
            }
            if count > 0 {
                let share = CGFloat(count) / CGFloat(total)
                accent.withAlphaComponent(0.45 + 0.55 * share).setFill()
                NSRect(x: x, y: track.minY, width: width, height: max(1, track.height * share)).fill()
            }
        }
        NSColor(white: 0.66, alpha: 0.85).setStroke()
        hatch.lineWidth = 0.75
        hatch.stroke()
        if let rect = markerRect(at: current) {
            NSColor(white: 0.06, alpha: 1).setFill()
            rect.fill()
            NSColor(white: 0.95, alpha: 1).setFill()
            rect.insetBy(dx: 1, dy: 0).fill()
        }
        if let index = scrub.candidate, index != current, let rect = markerRect(at: index) {
            NSColor(white: 0.95, alpha: 1).setStroke()
            NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5)).stroke()
        }
    }

    private func description(at index: Int) -> String? {
        guard let report, let bin = report.bins.bin(containing: index) else { return nil }
        let span = report.bins.range(for: bin)
        let first = (span.lowerBound + 1).formatted(), last = span.upperBound.formatted()
        let range = span.count == 1 ? "Photo \(first)" : "Photos \(first)–\(last)"
        let viewed = report.bins.counts[bin]
        let count = span.count.formatted()
        if !report.complete, viewed < span.count {
            return "\(range) · \(viewed.formatted()) confirmed viewed of \(count) · Coverage unknown"
        }
        return "\(range) · \(viewed.formatted()) viewed of \(count)"
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint,
              userData: UnsafeMutableRawPointer?) -> String {
        bins?.position(at: fraction(of: point)).flatMap(description(at:)) ?? "Viewing coverage"
    }

    override func accessibilityValue() -> Any? {
        let position = (current + 1).formatted(), total = order.count.formatted()
        let coverage = description(at: current) ?? "Coverage unknown"
        return "Position \(position) of \(total). \(coverage)"
    }

    override func accessibilityPerformIncrement() -> Bool { adjust(by: 1) }
    override func accessibilityPerformDecrement() -> Bool { adjust(by: -1) }

    private func adjust(by delta: Int) -> Bool {
        let next = current + delta
        guard !isHidden, order.indices.contains(next), onBegin?() == true else { return false }
        requestIncompleteRead()
        refresh()
        onCommit?(next)
        return true
    }

    // MARK: Scrub

    var isScrubbing: Bool { scrub.candidate != nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func fraction(of point: NSPoint) -> Double { bounds.width > 0 ? point.x / bounds.width : 0 }

    @discardableResult
    func beginScrub(at fraction: Double) -> Bool {
        guard !isHidden, !isScrubbing, let index = bins?.position(at: fraction), onBegin?() == true,
              scrub.begin(current: current, candidate: index) else { return false }
        requestIncompleteRead()
        refresh()
        invalidateMarker(at: index)
        return true
    }

    func moveScrub(to fraction: Double) {
        guard let old = scrub.candidate, let next = bins?.position(at: fraction), old != next else { return }
        scrub.move(to: next)
        invalidateMarker(at: old)
        invalidateMarker(at: next)
    }

    func endScrub(commit: Bool) {
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
        guard let candidate = scrub.candidate else { return }
        let destination = scrub.end(releasing: commit, current: current)
        invalidateMarker(at: candidate)
        if let destination { onCommit?(destination) }
    }

    func cancelScrub() { endScrub(commit: false) }

    func cancelScrubIfReleased() {
        if isScrubbing, NSEvent.pressedMouseButtons & 1 == 0 { cancelScrub() }
    }

    override func mouseDown(with event: NSEvent) {
        guard beginScrub(at: fraction(of: convert(event.locationInWindow, from: nil))) else { return }
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated {
                guard let self, event.window === self.window, event.keyCode == 53,
                      event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
                self.cancelScrub()
                return true
            }
            return handled ? nil : event
        }
    }

    override func mouseDragged(with event: NSEvent) {
        moveScrub(to: fraction(of: convert(event.locationInWindow, from: nil)))
    }

    override func mouseUp(with event: NSEvent) {
        moveScrub(to: fraction(of: convert(event.locationInWindow, from: nil)))
        endScrub(commit: true)
    }

    var benchCoverage: (bins: Int, seen: Int, complete: Bool, current: Int)? {
        guard !isHidden, let report else { return nil }
        return (report.bins.counts.count, report.bins.seen, report.complete, current)
    }
}
