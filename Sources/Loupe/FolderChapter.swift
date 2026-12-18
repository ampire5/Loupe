import AppKit
import LoupeCore

/// Only a deliberate continuation at an edge can begin a chapter. Never let
/// the momentum tail from the previous listing enter a second folder.
@MainActor final class ChapterScrollView: NSScrollView {
    weak var grid: Native55?
    private var captured = false
    private var coast = false
    private var freshGesture = false
    private var lastWheelEvent: TimeInterval?

    func resetInput() {
        captured = false
        coast = false
        freshGesture = false
        lastWheelEvent = nil
    }

    override func scrollWheel(with event: NSEvent) {
        guard let grid, NeighborOverview.enabled else { super.scrollWheel(with: event); return }
        if !event.momentumPhase.isEmpty {
            if !coast && !captured { super.scrollWheel(with: event) }
            return
        }
        if event.phase.contains(.began) {
            captured = false
            coast = false
            freshGesture = true
        }
        if event.phase.isEmpty {
            // A wheel has no gesture boundaries. Only actual input following a
            // quiet interval may start a preview; it can never commit one.
            freshGesture = lastWheelEvent.map { event.timestamp - $0 > 0.25 } ?? true
            lastWheelEvent = event.timestamp
            captured = false
            coast = false
        }
        if event.phase.contains(.cancelled) {
            grid.cancelChapter()
            captured = false
            super.scrollWheel(with: event)
            return
        }
        let end = event.phase.contains(.ended)
        let horizontal = grid.overview && abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        let y = horizontal ? -event.scrollingDeltaX : -event.scrollingDeltaY
        if captured || ((horizontal || abs(y) > abs(event.scrollingDeltaX)) &&
            event.modifierFlags.intersection([.shift,.command,.option,.control]).isEmpty) {
            let delta = event.hasPreciseScrollingDeltas ? y : y * 36
            let fresh = freshGesture
            if delta != 0 { freshGesture = false }
            if grid.chapterInput(delta, ended: end, phased: !event.phase.isEmpty, fresh: fresh) {
                captured = !end && !event.phase.isEmpty
                coast = true
                return
            }
        }
        captured = false
        super.scrollWheel(with: event)
    }
}

@MainActor final class FolderChapter {
    weak var grid: Native55?
    private var source: URL?
    private var destination: URL?
    private var samples: [(String, Data)] = []
    private var lookup: Task<Void, Never>?
    private var retract: Task<Void, Never>?
    private var expectedSamples = 0
    private var intent = ChapterIntent()
    private var travel: CGFloat = 0
    private var direction = 0
    private var sequence = 0
    private var settle: (start: Double, from: CGFloat, to: CGFloat)?
    private(set) var progress: CGFloat = 0
    var active: Bool { source != nil }
    var sampleCount: Int { samples.count }
    var committing: URL? { settle?.to == 1 ? destination : nil }
    var canConfirm: Bool { destination != nil && intent.held && settle?.to != 1 }
    func disarm() { if !active { intent.reset() } }

    @discardableResult
    func confirm() -> Bool {
        guard canConfirm else { return false }
        settle = (CACurrentMediaTime(), progress, 1)
        grid?.invalidateFrame()
        return true
    }

    func reset() {
        sequence &+= 1
        lookup?.cancel(); lookup = nil
        retract?.cancel(); retract = nil
        intent.reset()
        source = nil
        destination = nil
        samples.removeAll()
        expectedSamples = 0
        settle = nil
        progress = 0
        direction = 0
        travel = 0
    }

    func input(_ delta: CGFloat, ended: Bool, phased: Bool, page: WebFilePilot, source folder: URL,
               height: CGFloat, fresh: Bool = false, bypassEdge: Bool = false) -> Bool {
        if source != nil && source != folder { reset() }
        guard settle?.to != 1 else { return true }
        if !active {
            guard intent.begin(delta: delta, fresh: fresh, ended: ended, folder: folder, bypassEdge: bypassEdge) else { return delta != 0 }
            direction = delta > 0 ? 1 : -1
            source = folder
        }
        retract?.cancel()
        retract = nil
        let distance = min(320, max(180, height * 0.36))
        if ended {
            settle = (CACurrentMediaTime(), progress, intent.held ? 0.90 : 0)
            grid?.invalidateFrame()
            return true
        }
        if delta == 0 { return true }
        if intent.held && delta * CGFloat(direction) > 0 && (settle?.to == 0.90 || progress >= 0.90) {
            return true
        }
        if settle != nil {
            settle = nil
            travel = progress * distance + 12
        }
        travel = max(0, travel + delta * CGFloat(direction))
        travel = min(distance + 12, travel)
        progress = min(1, max(0, travel - 12) / distance)
        intent.update(progress: progress)
        if !phased && progress >= 0.62 && delta * CGFloat(direction) > 0 {
            settle = (CACurrentMediaTime(), progress, 0.90)
        }
        if !phased && !intent.held && travel > 0 {
            // A phase-less wheel has no end event. Only retract an unfinished
            // gesture after silence. A held preview waits for explicit confirmation.
            retract = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                guard let self, active, !intent.held else { return }
                settle = (CACurrentMediaTime(), progress, 0)
                grid?.invalidateFrame()
            }
        }
        if travel == 0 {
            reset()
            grid?.invalidateFrame()
            return true
        }
        if progress > 0 && lookup == nil {
            let ticket = sequence, step = direction
            lookup = Task { [weak self, weak page] in
                guard let page else { return }
                let target = await page.chapterTarget(from: folder, step: step)
                guard !Task.isCancelled, self?.sequence == ticket, page.chapterSource == folder else { return }
                guard let target else {
                    self?.reset()
                    self?.grid?.invalidateFrame()
                    return
                }
                self?.destination = target
                self?.grid?.invalidateFrame()
                guard let store = page.startStore else { return }
                // Catalog bytes go straight to Atlas55, using a bounded sample.
                let urls = await store.folderSamples(target, limit: 12)
                guard !Task.isCancelled, self?.sequence == ticket else { return }
                self?.expectedSamples = urls.count
                self?.grid?.invalidateFrame()
                for url in urls {
                    guard !Task.isCancelled, self?.sequence == ticket else { return }
                    guard let data = await store.chapterJPEG(url), !Task.isCancelled,
                          self?.sequence == ticket else { continue }
                    self?.samples.append((url.path, data))
                    self?.grid?.invalidateFrame()
                }
            }
        }
        grid?.invalidateFrame()
        return true
    }

    /// Called on the grid display link, which stops when idle.
    func advance(_ page: WebFilePilot) -> Bool {
        guard let settle else { return false }
        // Avoid waiting for an animation that has no distance left to travel.
        let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : max(0.10, 0.20 * abs(settle.to - settle.from))
        let t = duration > 0 ? min(1, (CACurrentMediaTime() - settle.start) / duration) : 1
        progress = settle.from + (settle.to - settle.from) * t * (2 - t)
        guard t >= 1 else { grid?.invalidateFrame(); return false }
        if settle.to == 1, let source, let destination, source == page.chapterSource {
            page.openChapter(destination, from: source)
            reset()
            return true
        }
        if settle.to == 0 { reset() }
        else { self.settle = nil }
        return false
    }

    func project(_ cells: inout [Cell55], size: CGSize) {
        guard progress > 0 else { return }
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let p = destination == nil ? min(0.12, progress) : progress, sign = CGFloat(direction)
        let dy = reduced ? 0 : -sign * p * size.height * 0.64
        for i in cells.indices {
            cells[i].rect.origin.y += dy
            cells[i].caption.origin.y += dy
            cells[i].detailRect.origin.y += dy
            cells[i].opacity *= Float(max(0, 1 - p / 0.82))
        }
        guard let destination else { return }
        let margin = max(16, size.width * 0.045)
        let titleY = size.height * 0.075
        let slide = reduced ? 0 : sign * max(0, 0.90 - p) * size.height * 0.80
        let title = CGRect(x: margin, y: titleY + slide, width: size.width - 2 * margin, height: 42)
        var label = Cell55(key: "chapter-title", jpeg: nil, rect: .zero, caption: title,
            title: destination.lastPathComponent, selected: false, folder: false, cover: false)
        label.overlay = true
        label.opacity = Float(min(1, p * 3))
        cells.append(label)
        let count = min(samples.count, 12)
        let capacity = min(4, max(2, Int(size.width / 150)))
        let columns = max(1, min(capacity, expectedSamples))
        let rows = max(1, (expectedSamples + columns - 1) / columns)
        let hintText = intent.held ? "Click or Return to open   ·   Esc to cancel" : "Continue scrolling to preview"
        var hint = Cell55(key: "chapter-hint", jpeg: nil, rect: .zero,
            caption: CGRect(x: margin, y: titleY + 36 + slide, width: size.width - 2 * margin, height: 24),
            title: hintText, selected: false, folder: false, cover: false)
        hint.overlay = true
        hint.opacity = label.opacity
        cells.append(hint)
        if expectedSamples == 0 {
            let side = min(150, size.height * 0.32)
            var fallback = Cell55(key: "chapter-folder", jpeg: nil,
                rect: CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2 + slide, width: side, height: side),
                caption: .zero, title: "", selected: false, folder: true, cover: false)
            fallback.opacity = label.opacity
            fallback.overlay = true
            cells.append(fallback)
        }
        let gap: CGFloat = 12
        let contentTop = titleY + 76
        let width = max(1, (size.width - 2 * margin - CGFloat(capacity - 1) * gap) / CGFloat(capacity))
        let contentWidth = CGFloat(columns) * width + CGFloat(columns - 1) * gap
        let leading = (size.width - contentWidth) / 2
        let height = max(1, (size.height - contentTop - margin - CGFloat(rows - 1) * gap) / CGFloat(rows))
        for i in 0..<count {
            let phase = min(1, max(0, (p - 0.08 - CGFloat(i) * 0.035) * 2.4))
            let offset = reduced ? 0 : sign * (1 - phase) * size.height * 0.30
            let box = CGRect(x: leading + CGFloat(i % columns) * (width + gap),
                             y: contentTop + CGFloat(i / columns) * (height + gap) + offset,
                             width: width, height: height)
            var card = Cell55(key: "chapter-" + samples[i].0, jpeg: samples[i].1, rect: box,
                              caption: .zero, title: "", selected: false, folder: false, cover: true)
            card.opacity = Float(phase)
            card.overlay = true
            card.plain = true
            cells.append(card)
        }
    }
}

/// The first edge contact arms the direction. A separate input gesture must
/// sustain it before a chapter can be displayed. Scrolling never commits.
struct ChapterIntent {
    private var edgeFolder: URL?
    private var edgeSide = 0
    private(set) var held = false

    mutating func begin(delta: CGFloat, fresh: Bool, ended: Bool, folder: URL, bypassEdge: Bool = false) -> Bool {
        guard delta != 0, !ended else { return false }
        let side = delta > 0 ? 1 : -1
        let start = fresh && (bypassEdge || (edgeFolder == folder && edgeSide == side))
        edgeFolder = folder
        edgeSide = side
        return start
    }

    mutating func update(progress: CGFloat) {
        held = progress >= 0.62
    }

    mutating func reset() {
        edgeFolder = nil
        edgeSide = 0
        held = false
    }
}
