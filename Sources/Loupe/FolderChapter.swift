import AppKit
import LoupeCore
import HomeScreenModel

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
            let delta = event.hasPreciseScrollingDeltas ? y : y * verticalLineScroll
            let fresh = freshGesture
            if delta != 0 { freshGesture = false }
            if grid.overview {
                if !horizontal && event.phase.isEmpty && delta != 0 {
                    grid.stepOverview(delta > 0 ? 1 : -1)
                } else {
                    grid.moveOverview(delta, ended: end, drag: !event.phase.isEmpty)
                }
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

/// Scroll distance stays in viewport points. The initial wheel burst can
/// expose the divider but only subsequent input may enter the next listing.
struct ChapterTravel {
    static let header: CGFloat = 94
    private(set) var distance: CGFloat = 0
    private var continuing = false

    mutating func move(_ delta: CGFloat, height: CGFloat, phased: Bool, fresh: Bool, ready: Bool) -> CGFloat {
        if phased { continuing = false }
        else if fresh { continuing = ready && delta > 0 }
        if delta < 0 { continuing = false }
        let limit = ready && (phased || continuing) ? height + Self.header : max(Self.header, distance)
        distance = min(limit, max(0, distance + delta))
        return distance
    }
}

@MainActor final class FolderChapter {
    weak var grid: Native55?
    private var source: URL?
    private var destination: URL?
    private var facts = ""
    private var lookup: Task<Void, Never>?
    private var content: Task<Void, Never>?
    private var sequence = 0
    private var direction = 0
    private var travel = ChapterTravel()
    private var distance: CGFloat = 0
    private var target: CGFloat = 0
    private var lastTick: CFTimeInterval?
    private var finishing = false
    private var loaded = false
    private var cards: [Cell55] = []
    private var paths: [String] = []
    private(set) var staged: [String: Cell55] = [:]
    var active: Bool { source != nil }
    var sampleCount: Int { cards.count }
    var committing: URL? { finishing ? destination : nil }
    var canConfirm: Bool { destination != nil && travel.distance >= ChapterTravel.header && !finishing }
    var progress: CGFloat { min(1, distance / max(1, grid?.bounds.height ?? 1)) }
    var shift: CGFloat { -CGFloat(direction) * distance }

    func reset() {
        sequence &+= 1
        lookup?.cancel(); lookup = nil
        content?.cancel(); content = nil
        source = nil; destination = nil; facts = ""
        travel = ChapterTravel()
        distance = 0; target = 0; lastTick = nil
        finishing = false; loaded = false
        cards.removeAll(); paths.removeAll(); staged.removeAll()
    }

    @discardableResult func confirm() -> Bool {
        guard canConfirm, let grid, let page = grid.chapterPage else { return false }
        loadContent(page)
        target = grid.bounds.height + ChapterTravel.header
        finishing = true
        grid.invalidateFrame()
        return true
    }

    func input(_ delta: CGFloat, ended: Bool, phased: Bool, page: WebFilePilot, source folder: URL,
               height: CGFloat, fresh: Bool) -> Bool {
        if source != nil && source != folder { reset() }
        if !active {
            guard !ended, delta != 0 else { return false }
            guard phased || fresh else { return true }
            direction = delta > 0 ? 1 : -1
            source = folder
            let ticket = sequence, step = direction
            lookup = Task { [weak self, weak page] in
                guard let page else { return }
                let sibling = await page.chapterTarget(from: folder, step: step)
                guard !Task.isCancelled, let self, sequence == ticket, page.chapterSource == folder else { return }
                guard let sibling else { reset(); grid?.invalidateFrame(); return }
                destination = sibling.url
                if target > ChapterTravel.header { loadContent(page) }
                var fields = [String(sibling.ordinal) + " / " + String(sibling.total)]
                if let count = sibling.photos { fields.append(String(count) + (count == 1 ? " photo" : " photos")) }
                if let count = sibling.folders, count > 0 { fields.append(String(count) + (count == 1 ? " folder" : " folders")) }
                if let bytes = sibling.bytes { fields.append(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) }
                facts = fields.joined(separator: "   ·   ")
                grid?.invalidateFrame()
            }
        }
        if delta == 0 { return true }
        let signed = delta * CGFloat(direction)
        if finishing && signed >= 0 { return true }
        if signed < 0 { finishing = false }
        // Preserve deliberate travel during a slow parent lookup. It may reveal
        // the next rows, but the lookup itself can never commit a folder.
        let availableHeight = destination == nil ? height * 0.5 : height
        target = travel.move(signed, height: availableHeight, phased: phased, fresh: fresh,
                             ready: travel.distance >= ChapterTravel.header)
        if target == 0 { reset(); grid?.invalidateFrame(); return true }
        if target > ChapterTravel.header { loadContent(page) }
        if target >= height + ChapterTravel.header { finishing = true }
        if phased { distance = loaded ? target : min(target, ChapterTravel.header) }
        grid?.invalidateFrame()
        return true
    }

    // The catalog is enough for a warm directory. Cold enumeration and sorting
    // never run on the UI thread. Only the entering viewport crosses back.
    private func loadContent(_ page: WebFilePilot) {
        guard content == nil, let url = destination, let input = grid?.chapterPresentation else { return }
        let ticket = sequence, tail = direction < 0
        let sort = page.chapterSort(url), store = page.startStore
        content = Task { [weak self] in
            let cached = await store?.storedListing(url)
            guard !Task.isCancelled else { return }
            let job = Task.detached(priority: .utility) { () -> [(URL, Cell55)] in
                let list = cached ?? (try? BrowserListingSource.names(url, archives: true)) ?? []
                guard !Task.isCancelled else { return [] }
                let items = sort.order(list)
                let count = items.prefix { !$0.isFile }.count
                let layout = FolderGridLayout(viewportSize: input.bounds.size, totalCount: items.count,
                    folderCount: count, folded: false, preferences: input.preferences, referenceWidth: input.referenceWidth)
                let y = tail ? max(0, layout.extent - input.bounds.height) : 0
                var result: [(URL, Cell55)] = []
                let indices = tail ? stride(from: items.count-1, through: 0, by: -1) : stride(from: 0, through: items.count-1, by: 1)
                for i in indices {
                    guard !Task.isCancelled, result.count < 240 else { break }
                    let folder = i < count, m = folder ? layout.folders : layout.photos
                    let n = folder ? i : i-count
                    let rect = CGRect(x: layout.pad + CGFloat(n % m.columns) * (m.width + FolderGridLayout.gap),
                        y: layout.top + (folder ? 0 : layout.photoY) + CGFloat(n / m.columns) * m.row - y,
                        width: m.width, height: m.media)
                    if tail ? rect.maxY < -m.row : rect.minY >= input.bounds.height { break }
                    let entry = items[i]
                    let caption = CGRect(x: rect.minX, y: rect.maxY + (m.overlay ? -21 : 6), width: rect.width, height: 18)
                    let card = Cell55(key: "chapter-" + entry.url.path, jpeg: nil, rect: rect,
                        caption: input.preferences.captionPlacement == .off ? .zero : caption, title: entry.name,
                        selected: false, folder: folder, cover: folder || input.preferences.square, overlay: true)
                    result.append((entry.url,card))
                }
                return result
            }
            let rows = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
            guard let self, sequence == ticket, !Task.isCancelled else { return }
            cards = rows.map { $0.1 }
            paths = rows.map { $0.0.path }
            loaded = true
            grid?.invalidateFrame()
            guard let store else { return }
            for (i, pair) in rows.enumerated() {
                guard !Task.isCancelled, sequence == ticket else { return }
                let sample = pair.1.folder ? await store.folderSamples(pair.0, limit: 1).first : pair.0
                guard let sample else { continue }
                if let jpeg = await store.chapterJPEG(sample) {
                    guard !Task.isCancelled, sequence == ticket else { return }
                    cards[i].jpeg = jpeg
                } else if !pair.1.folder && !Task.isCancelled {
                    let made = await store.cover(sample, maxPixel: Int(max(1, pair.1.rect.width)))
                    guard !Task.isCancelled, sequence == ticket else { return }
                    cards[i].mosaic = made
                }
                grid?.invalidateFrame()
            }
        }
    }

    func advance(_ page: WebFilePilot) -> Bool {
        let now = CACurrentMediaTime()
        let dt = max(0, min(0.05, now - (lastTick ?? now - 1.0/60)))
        lastTick = now
        let goal = loaded ? target : min(target, ChapterTravel.header)
        if abs(distance-goal) > 0.5 && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            distance += (goal-distance) * (1-exp(-dt*32))
            grid?.invalidateFrame()
        } else if finishing && loaded, let source, let destination, source == page.chapterSource {
            page.openChapter(destination, from: source, fromEnd: direction < 0)
            reset()
            return true
        } else { distance = goal; lastTick = nil }
        return false
    }

    func project(_ cells: inout [Cell55], size: CGSize) {
        let dy = shift
        for i in cells.indices {
            cells[i].rect.origin.y += dy
            cells[i].caption.origin.y += dy
            cells[i].detailRect.origin.y += dy
        }
        let height = ChapterTravel.header
        let top = (direction > 0 ? size.height : -height) + dy
        let x: CGFloat = 26
        let label = destination?.lastPathComponent ?? "…"
        let detail = facts + (content == nil ? "    ·    Scroll to continue" : loaded ? "" : "    ·    Loading…")
        for (text, y, h) in [(label, top+12, CGFloat(36)), (detail, top+50, CGFloat(22))] {
            cells.append(Cell55(key: "chapter-label-" + String(Int(h)), jpeg: nil, rect: .zero,
                caption: CGRect(x:x,y:y,width:max(1,size.width-2*x),height:h), title:text,
                selected:false,folder:false,cover:false,overlay:true))
        }
        let offset = direction > 0 ? top + height : top - size.height
        staged.removeAll(keepingCapacity: true)
        for i in cards.indices {
            var card = cards[i]
            card.rect.origin.y += offset
            card.caption.origin.y += offset
            staged[paths[i]] = card
            cells.append(card)
        }
    }
}
