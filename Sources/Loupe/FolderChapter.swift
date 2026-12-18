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
            // quiet interval may cross the preview stop.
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
            if grid.overview {
                grid.moveOverview(delta, ended: end, drag: horizontal && !event.phase.isEmpty)
                captured = !end && !event.phase.isEmpty
                coast = true
                return
            }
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
    private var samples: [(String, Data?)] = []
    private(set) var staged: [String: Cell55] = [:]
    private var lookup: Task<Void, Never>?
    private var retract: Task<Void, Never>?
    private var expectedSamples = 0
    private var facts = ""
    private var timeline = ChapterTravel()
    private var revealStart: CFTimeInterval?
    private var intent = ChapterIntent()
    private var direction = 0
    private var sequence = 0
    private var settle: (start: Double, from: CGFloat, to: CGFloat)?
    private(set) var progress: CGFloat = 0
    var active: Bool { source != nil }
    var sampleCount: Int { samples.count }
    var committing: URL? { settle?.to == 1 ? destination : nil }
    var canConfirm: Bool { destination != nil && intent.held && progress >= 0.54 && settle?.to != 1 }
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
        staged.removeAll()
        expectedSamples = 0
        settle = nil
        progress = 0
        direction = 0
        facts = ""
        timeline = ChapterTravel()
        revealStart = nil
    }

    func input(_ delta: CGFloat, ended: Bool, phased: Bool, page: WebFilePilot, source folder: URL,
               height: CGFloat, fresh: Bool = false, bypassEdge: Bool = false) -> Bool {
        if source != nil && source != folder { reset() }
        guard settle?.to != 1 else { return true }
        if !active {
            guard delta != 0, !ended else { return false }
            // A direct gesture is allowed to continue straight through the edge.
            // An already spinning wheel can reveal the preview but cannot leave it.
            guard phased || fresh || intent.begin(delta: delta, fresh: fresh, ended: ended, folder: folder, bypassEdge: bypassEdge)
                else { return true }
            direction = delta > 0 ? 1 : -1
            source = folder
        }
        retract?.cancel()
        retract = nil
        if ended && delta == 0 {
            settle = (CACurrentMediaTime(), progress, intent.held ? ChapterTravel.stop : 0)
            timeline.rest(held: intent.held)
            grid?.invalidateFrame()
            return true
        }
        let signed = delta * CGFloat(direction)
        let ready = canConfirm
        let value = timeline.move(signed, height: height, phased: phased, fresh: fresh, ready: ready)
        if value >= 1 && ready { return confirm() }
        if value == 0 {
            reset()
            grid?.invalidateFrame()
            return true
        }
        intent.update(progress: value)
        // Wheel notches are eased by the grid's own display link. A trackpad
        // follows the finger directly. A stop never fires a delayed navigation.
        let target = min(0.94, value)
        if phased {
            settle = nil
            progress = target
        } else if settle?.to != target {
            settle = (CACurrentMediaTime(), progress, target)
        }
        if !phased && !intent.held {
            retract = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                guard let self, active, !intent.held else { return }
                settle = (CACurrentMediaTime(), progress, 0)
                grid?.invalidateFrame()
            }
        }
        if lookup == nil {
            let ticket = sequence, step = direction
            lookup = Task { [weak self, weak page] in
                guard let page else { return }
                let candidate = await page.chapterTarget(from: folder, step: step)
                guard !Task.isCancelled, self?.sequence == ticket, page.chapterSource == folder else { return }
                guard let sibling = candidate else {
                    self?.reset()
                    self?.grid?.invalidateFrame()
                    return
                }
                let target = sibling.url
                self?.destination = target
                self?.revealStart = CACurrentMediaTime()
                let ordinal = String(sibling.ordinal) + " / " + String(sibling.total) + "   ·   " + folder.deletingLastPathComponent().lastPathComponent
                self?.facts = ordinal
                self?.grid?.invalidateFrame()
                guard let store = page.startStore else { return }
                // Catalog bytes go straight to Atlas55, using a bounded sample.
                let urls = await store.folderSamples(target, limit: 12)
                guard !Task.isCancelled, self?.sequence == ticket else { return }
                let summary = await store.chapterSummary(target)
                guard !Task.isCancelled, self?.sequence == ticket else { return }
                var details = [ordinal]
                if let photos = summary?.photos ?? sibling.photos { details.append(String(photos) + (photos == 1 ? " photo" : " photos")) }
                else if !urls.isEmpty { details.append(String(urls.count) + " cached previews") }
                if let folders = summary?.folders ?? sibling.folders, folders > 0 { details.append(String(folders) + (folders == 1 ? " folder" : " folders")) }
                if let bytes = summary?.bytes ?? sibling.bytes {
                    details.append(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                }
                self?.facts = details.joined(separator: "   ·   ")
                guard !Task.isCancelled, self?.sequence == ticket else { return }
                if urls.isEmpty {
                    // Only after a deliberate preview. A cold folder can show real
                    // names without reading full-size originals just for navigation.
                    do { try await Task.sleep(for: .milliseconds(175)) } catch { return }
                    guard self?.sequence == ticket, self?.active == true else { return }
                    let job = Task.detached(priority: .utility) { () -> [String] in
                        var first: [String] = []
                        let all = try? BrowserListingSource.names(target, archives: false, partEvery: 12,
                            partAfter: .zero) { part in
                                first = part.prefix(12).map { $0.url.path }
                                return false
                            }
                        return all?.prefix(12).map { $0.url.path } ?? first
                    }
                    let names = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
                    guard !Task.isCancelled, self?.sequence == ticket else { return }
                    self?.samples = names.map { ($0, nil) }
                    self?.expectedSamples = names.count
                    self?.grid?.invalidateFrame()
                    return
                }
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
        let sign = CGFloat(direction)
        var p = destination == nil ? min(0.10, progress) : progress
        if let start = revealStart, !reduced {
            let reveal = min(1, (CACurrentMediaTime() - start) / 0.16)
            p = min(p, 0.10 + reveal * 0.90)
            if reveal < 1 { grid?.invalidateFrame() } else { revealStart = nil }
        }
        let entrance = min(1, p / ChapterTravel.stop)
        let exit = max(0, (p - ChapterTravel.stop) / (1 - ChapterTravel.stop))
        let dy = reduced ? 0 : -sign * entrance * size.height * 0.56
        for i in cells.indices {
            cells[i].rect.origin.y += dy
            cells[i].caption.origin.y += dy
            cells[i].detailRect.origin.y += dy
            cells[i].opacity *= Float((1 - entrance) * (1 - entrance))
        }
        guard let destination else { return }
        let margin = max(16, size.width * 0.045)
        let titleY = max(8, size.height * 0.055)
        let slide = reduced ? 0 : sign * (1 - entrance) * size.height * 0.88 - exit * 50
        let title = CGRect(x: margin, y: titleY + slide, width: size.width - 2 * margin, height: 42)
        var label = Cell55(key: "chapter-title", jpeg: nil, rect: .zero, caption: title,
            title: destination.lastPathComponent, selected: false, folder: false, cover: false)
        label.overlay = true
        label.opacity = Float(min(1, entrance * 3) * (1 - exit))
        cells.append(label)
        let count = min(samples.count, 12)
        let capacity = min(4, max(2, Int(size.width / 150)))
        let columns = max(1, min(capacity, expectedSamples))
        let rows = max(1, (expectedSamples + columns - 1) / columns)
        let hintText = facts
        var hint = Cell55(key: "chapter-hint", jpeg: nil, rect: .zero,
            caption: CGRect(x: margin, y: titleY + 36 + slide, width: size.width - 2 * margin, height: 24),
            title: hintText, selected: false, folder: false, cover: false)
        hint.overlay = true
        hint.opacity = label.opacity
        cells.append(hint)
        let prompt = direction > 0 ? "Scroll down to open" : "Scroll up to open"
        cells.append(Cell55(key: "chapter-direction", jpeg: nil, rect: .zero,
            caption: CGRect(x: margin, y: size.height - 30, width: size.width - 2 * margin, height: 20),
            title: prompt + "   ·   Esc to cancel", selected: false, folder: false, cover: false,
            opacity: Float(entrance * (1 - exit)), overlay: true))
        if expectedSamples == 0 || samples.isEmpty {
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
        let height = max(1, (size.height - contentTop - 42 - CGFloat(rows - 1) * gap) / CGFloat(rows))
        staged.removeAll(keepingCapacity: true)
        for i in 0..<count {
            let phase = min(1, max(0, (entrance - 0.12 - CGFloat(i) * 0.033) * 2.0))
            let offset = reduced ? 0 : sign * (1 - phase) * size.height * 0.46 - exit * 44
            let box = CGRect(x: leading + CGFloat(i % columns) * (width + gap),
                             y: contentTop + CGFloat(i / columns) * (height + gap) + offset,
                             width: width, height: height)
            let path = samples[i].0
            let caption = CGRect(x: box.minX + 8, y: box.maxY - 23, width: max(1, box.width - 16), height: 19)
            var card = Cell55(key: "chapter-" + path, jpeg: samples[i].1, rect: box,
                              caption: caption, title: (path as NSString).lastPathComponent,
                              selected: false, folder: false, cover: true)
            card.opacity = Float(phase * phase * (3 - 2 * phase))
            card.overlay = true
            card.plain = phase < 0.8 || box.height < 36
            staged[path] = card
            cells.append(card)
        }
    }
}

/// Signed physical travel on a pinned, reversible scene. A phase-less
/// device must start a second burst after the preview is visible.
struct ChapterTravel {
    static let stop: CGFloat = 0.68
    private var offset: CGFloat = 0
    private var continuing = false
    mutating func rest(held: Bool) {
        offset = held ? Self.stop : 0
        continuing = false
    }
    mutating func move(_ delta: CGFloat, height: CGFloat, phased: Bool, fresh: Bool, ready: Bool) -> CGFloat {
        if fresh { continuing = ready && delta > 0 }
        if delta < 0 { continuing = false }
        let extent = min(820, max(480, height * 1.1))
        let gain: CGFloat = phased ? 1 : 1.6
        let limit: CGFloat = ready && (phased || continuing) ? 1 : Self.stop
        offset = min(limit, max(0, offset + delta * gain / extent))
        return offset
    }
}

/// Edge input and preview state are independent of the navigation request.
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
        held = progress >= 0.52
    }

    mutating func reset() {
        edgeFolder = nil
        edgeSide = 0
        held = false
    }
}
