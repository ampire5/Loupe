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
    private var entering = false
    private var settle: Task<Void, Never>?
    private var wheelBurst = ChapterWheelBurst()

    func resetInput() {
        captured = false
        coast = false
        freshGesture = false
        // Retain the wheel timestamp across a listing change. A physical wheel
        // can still deliver the tail of the burst that opened the new directory.
        entering = false
        settle?.cancel(); settle = nil
    }

    override func scrollWheel(with event: NSEvent) {
        grid?.cancelAutonomousGridMotion()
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
            freshGesture = wheelBurst.event(at: event.timestamp)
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
            let delta = event.hasPreciseScrollingDeltas ? y : y * max(1, verticalLineScroll)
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
            // A continuous burst may reveal the gate. Crossing it needs a new
            // gesture that starts there, including on a precise trackpad.
            if fresh && delta != 0 {
                if event.phase.isEmpty, settle != nil {
                    settle?.cancel(); settle = nil
                    grid.settleChapter()
                }
                entering = grid.chapterAtDivider
            }
            let wheelAtFirstEdge = event.phase.isEmpty && wheelBurst.canReveal && !grid.previewingChapter
            let movement = grid.gatedChapterDelta(delta, entering: entering)
            if grid.chapterInput(movement, ended: end, phased: !event.phase.isEmpty, fresh: fresh || wheelAtFirstEdge) {
                if event.phase.isEmpty, delta != 0 { wheelBurst.revealed() }
                settle?.cancel()
                if end { grid.settleChapter() }
                else if event.phase.isEmpty && !entering && grid.previewingChapter {
                    settle = Task { [weak grid] in
                        do { try await Task.sleep(for: .milliseconds(205)) } catch { return }
                        grid?.settleChapter()
                    }
                }
                captured = !end && !event.phase.isEmpty
                coast = true
                return
            }
        }
        captured = false
        super.scrollWheel(with: event)
    }
}

/// Physical wheels have no native gesture boundaries. A burst can reveal a
/// divider after scrolling through the source, but crossing needs a new burst.
struct ChapterWheelBurst {
    private var lastEvent: TimeInterval?
    private(set) var canReveal = false

    mutating func event(at timestamp: TimeInterval) -> Bool {
        let fresh = lastEvent.map { timestamp - $0 > 0.205 } ?? true
        if fresh { canReveal = true }
        lastEvent = timestamp
        return fresh
    }

    mutating func revealed() { canReveal = false }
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
    private var cover: CGImage?
    private var coverKey: String?
    private var reversing = false
    private weak var chrome: FolderChrome67?
    private var gateRect = CGRect.zero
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
    var atDivider: Bool { active && travel.distance >= ChapterTravel.header && !finishing }
    var canConfirm: Bool { destination != nil && atDivider }
    var progress: CGFloat { min(1, distance / max(1, grid?.bounds.height ?? 1)) }
    var shift: CGFloat { -CGFloat(direction) * distance }

    func reset() {
        chrome?.previewChapter(nil, detail: "", reveal: 0, direction: 0)
        chrome = nil
        cover = nil
        coverKey = nil
        gateRect = .zero
        reversing = false
        sequence &+= 1
        lookup?.cancel(); lookup = nil
        content?.cancel(); content = nil
        source = nil; destination = nil; facts = ""
        travel = ChapterTravel()
        distance = 0; target = 0; lastTick = nil
        finishing = false; loaded = false
        cards.removeAll(); paths.removeAll(); staged.removeAll()
    }

    func gatedDelta(_ delta: CGFloat, entering: Bool) -> CGFloat {
        guard active, !entering, delta * CGFloat(direction) > 0 else { return delta }
        return CGFloat(direction) * min(abs(delta), max(0, ChapterTravel.header - travel.distance))
    }

    func settle() {
        guard active, !reversing, !finishing, target > 0, target < ChapterTravel.header else { return }
        _ = travel.move(ChapterTravel.header, height: 0, phased: false, fresh: false, ready: false)
        target = ChapterTravel.header
        grid?.invalidateFrame()
    }

    func click(_ point: CGPoint) {
        guard gateRect.contains(point) else { grid?.cancelChapter(); return }
        settle()
        _ = confirm()
    }

    @discardableResult func confirm() -> Bool {
        guard canConfirm, let grid, let page = grid.chapterPage else { return false }
        loadContent(page)
        target = grid.bounds.height + ChapterTravel.header
        finishing = true
        grid.invalidateFrame()
        return true
    }

    func input(_ delta: CGFloat, ended: Bool, phased: Bool, page: NativeFolderPresentation, source folder: URL,
               height: CGFloat, fresh: Bool) -> Bool {
        if source != nil && source != folder { reset() }
        if !active {
            guard !ended, delta != 0 else { return false }
            guard phased || fresh else { return true }
            direction = delta > 0 ? 1 : -1
            source = folder
            chrome = page.chapterChrome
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
                if let store = page.startStore {
                    let image = await FolderArtwork.shared.resolve(sibling.url, store: store)
                    guard !Task.isCancelled, sequence == ticket, page.chapterSource == folder else { return }
                    cover = image
                    coverKey = image.flatMap { FolderArtwork.shared.textureKey($0, for: sibling.url) }
                    grid?.invalidateFrame()
                }
            }
        }
        if delta == 0 { return true }
        let signed = delta * CGFloat(direction)
        if finishing && signed >= 0 { return true }
        reversing = signed < 0
        if reversing { finishing = false }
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
    private func loadContent(_ page: NativeFolderPresentation) {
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
                    let rect = CGRect(x: layout.pad + CGFloat(n % m.columns) * (m.width + (!folder && input.preferences.square ? FolderGridLayout.squareGap : FolderGridLayout.gap)),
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
                if pair.1.folder {
                    let image = await FolderArtwork.shared.resolve(pair.0, store: store)
                    guard !Task.isCancelled, sequence == ticket else { return }
                    cards[i].mosaic = image
                    grid?.invalidateFrame()
                    continue
                }
                let sample = pair.0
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

    func advance(_ page: NativeFolderPresentation) -> Bool {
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
        gateRect = CGRect(x: 0, y: top, width: size.width, height: height)
        let visible = min(1, max(0, distance / height))
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let dyGate = reduce ? 0 : CGFloat(direction) * (1 - visible) * 22
        let opacity = Float(reduce ? 1 : 0.25 + 0.75 * visible)
        let reveal = loaded ? min(1, max(0, 1 - (size.height + height - distance) / max(1, size.height * 0.38))) : 0
        chrome?.previewChapter(destination?.lastPathComponent, detail: facts, reveal: reveal, direction: direction)
        let left: CGFloat = 20
        let wide = size.width >= 380
        let x: CGFloat = wide ? 115 : left
        let label = destination?.lastPathComponent ?? "…"
        let hint = content == nil ? "Scroll to continue" : loaded ? "" : "Loading…"
        let detail = [facts, hint].filter { !$0.isEmpty }.joined(separator: "   ·   ")
        if wide {
            var picture = Cell55(key: coverKey ?? "gate-\(sequence)-\(destination?.path ?? "")", jpeg: nil,
                rect: CGRect(x: left, y: top + dyGate + 20, width: 81, height: 54),
                caption: .zero, title: "", selected: false, folder: true, cover: true,
                opacity: opacity, overlay: true)
            if let cover { picture.rect = FolderArtwork.fitted(cover, in: picture.rect) }
            picture.mosaic = cover
            cells.append(picture)
        }
        for (text, y, h) in [(label, top+13, CGFloat(36)), (detail, top+51, CGFloat(22))] {
            cells.append(Cell55(key: "chapter-label-" + String(Int(h)), jpeg: nil, rect: .zero,
                caption: CGRect(x:x,y:y+dyGate,width:max(1,size.width-x-48),height:h), title:text,
                selected:false,folder:false,cover:false,opacity:opacity,overlay:true))
        }
        cells.append(Cell55(key: "chapter-arrow", jpeg: nil, rect: .zero,
            caption: CGRect(x: size.width-42,y:top+28+dyGate,width:32,height:36),
            title: direction > 0 ? "↓" : "↑", selected:false,folder:false,cover:false,opacity:opacity,overlay:true))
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
