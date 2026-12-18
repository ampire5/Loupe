import AppKit
import LoupeCore

/// Only a deliberate continuation at an edge can begin a chapter. Never let
/// the momentum tail from the previous listing enter a second folder.
@MainActor final class ChapterScrollView: NSScrollView {
    weak var grid: Native55?
    private var captured = false
    private var coast = false

    func resetInput() {
        captured = false
        coast = false
    }

    override func scrollWheel(with event: NSEvent) {
        guard let grid, NeighborOverview.enabled else { super.scrollWheel(with: event); return }
        if !event.momentumPhase.isEmpty {
            if !coast && !captured { super.scrollWheel(with: event) }
            return
        }
        if event.phase.contains(.began) || event.phase.isEmpty { resetInput() }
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
            if grid.chapterInput(delta, ended: end, phased: !event.phase.isEmpty) {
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
    private var idle: Task<Void, Never>?
    private var awaitingTarget = false
    private var travel: CGFloat = 0
    private var direction = 0
    private var sequence = 0
    private var settle: (start: Double, from: CGFloat, to: CGFloat)?
    private(set) var progress: CGFloat = 0
    var active: Bool { source != nil }
    var sampleCount: Int { samples.count }
    var committing: URL? { settle?.to == 1 ? destination : nil }

    func reset() {
        sequence &+= 1
        lookup?.cancel(); lookup = nil
        idle?.cancel(); idle = nil
        source = nil
        destination = nil
        samples.removeAll()
        awaitingTarget = false
        settle = nil
        progress = 0
        direction = 0
        travel = 0
    }

    func input(_ delta: CGFloat, ended: Bool, phased: Bool, page: WebFilePilot, source folder: URL,
               height: CGFloat) -> Bool {
        if source != nil && source != folder { reset() }
        if !active {
            guard delta != 0, !ended else { return false }
            direction = delta > 0 ? 1 : -1
            source = folder
        }
        awaitingTarget = false
        settle = nil
        travel = max(0, travel + delta * CGFloat(direction))
        // Design distances in points. A reversal unwinds the same trajectory.
        let distance = min(320, max(180, height * 0.36))
        travel = min(distance + 12, travel)
        progress = min(1, max(0, travel - 12) / distance)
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
                    self?.finish(commit: false)
                    return
                }
                self?.destination = target
                if self?.awaitingTarget == true { self?.finish(commit: true) }
                self?.grid?.invalidateFrame()
                guard let store = page.startStore else { return }
                // Reuse catalog bytes directly in Atlas55. No file opens, no
                // speculative thumbnail production and no second texture cache.
                let urls = await store.folderSamples(target, limit: 6)
                for url in urls {
                    guard !Task.isCancelled, self?.sequence == ticket else { return }
                    guard let data = await store.chapterJPEG(url), !Task.isCancelled,
                          self?.sequence == ticket else { continue }
                    self?.samples.append((url.path, data))
                    self?.grid?.invalidateFrame()
                }
            }
        }
        idle?.cancel()
        if ended {
            finish(commit: progress >= 0.62)
        } else {
            if phased { grid?.invalidateFrame(); return true }
            idle = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(185)) } catch { return }
                guard let self else { return }
                finish(commit: progress >= 0.62)
            }
            grid?.invalidateFrame()
        }
        return true
    }

    private func finish(commit: Bool) {
        idle?.cancel()
        idle = nil
        awaitingTarget = false
        // Fast releases can beat a cold parent listing. Wait briefly without
        // polling, and never navigate after the preview has been dismissed.
        if commit && destination == nil {
            awaitingTarget = true
            idle = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
                self?.finish(commit: false)
            }
            return
        }
        guard progress > 0 else { reset(); grid?.invalidateFrame(); return }
        settle = (CACurrentMediaTime(), progress, commit && destination != nil ? 1 : 0)
        grid?.invalidateFrame()
    }

    /// Called on the grid display link, which stops when idle.
    func advance(_ page: WebFilePilot) -> Bool {
        guard let settle else { return false }
        // Avoid waiting for an animation that has no distance left to travel.
        let duration = 0.18 * abs(settle.to - settle.from)
        let t = duration > 0 ? min(1, (CACurrentMediaTime() - settle.start) / duration) : 1
        progress = settle.from + (settle.to - settle.from) * t * (2 - t)
        guard t >= 1 else { grid?.invalidateFrame(); return false }
        if settle.to == 1, let source, let destination, source == page.chapterSource {
            page.openChapter(destination, from: source)
            reset()
            return true
        }
        reset()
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
            cells[i].opacity *= Float(1 - p * p)
        }
        guard let destination else { return }
        let margin = max(16, size.width * 0.045)
        let y = reduced ? size.height * 0.27 :
            (sign > 0 ? size.height - (size.height * 0.78) * p : -size.height * 0.42 + size.height * 0.64 * p)
        let title = CGRect(x: margin, y: y, width: size.width - 2 * margin, height: 38)
        var label = Cell55(key: "chapter-title", jpeg: nil, rect: .zero, caption: title,
            title: destination.lastPathComponent, selected: false, folder: false, cover: false)
        label.overlay = true
        label.opacity = Float(min(1, p * 3))
        cells.append(label)
        let count = min(samples.count, max(1, Int(size.width / 155)))
        guard count > 0 else { return }
        let width = (size.width - 2 * margin - CGFloat(count - 1) * 12) / CGFloat(count)
        for i in 0..<count {
            let phase = min(1, max(0, (p - 0.12 - CGFloat(i) * 0.045) * 2))
            let box = CGRect(x: margin + CGFloat(i) * (width + 12),
                             y: y + 54 + (reduced ? 0 : (1 - phase) * 44),
                             width: width, height: min(size.height * 0.42, width))
            var card = Cell55(key: "chapter-" + samples[i].0, jpeg: samples[i].1, rect: box,
                              caption: .zero, title: "", selected: false, folder: false, cover: true)
            card.opacity = Float(phase)
            card.overlay = true
            card.plain = true
            cells.append(card)
        }
    }
}
