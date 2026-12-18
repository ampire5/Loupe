import AppKit
import LoupeCore

/// A transient window on the current playlist. The viewer keeps its transform and full-size image.
@MainActor final class NeighborOverview {
    static let enabled = Bundle.main.object(forInfoDictionaryKey: "LoupeZoomLab") as? Bool == true
    private weak var view: ViewerView?
    private let owner = UUID()
    private let atlas = Atlas55()
    private var zoom = NeighborZoom()
    private var source: URL?
    private var offset: CGFloat?
    private var hits: [(CGRect, Int, URL)] = []
    private var resident = [URL: Data]()
    private var work: Task<Void, Never>?
    private var revision = 0
    private var pending: Task<Void, Never>?
    private var consumeUp = false
    private var rendered: GridFrame61?
    private var selection: (String, CGRect)?
    private var observer: NSObjectProtocol?
    private var visible = Set<URL>()
    private var needsRefresh = false
    private var focusedPhoto: (index: Int, url: URL)?

    var onBrowseFolder: (() -> Void)?
    var isActive: Bool { source != nil }
    private(set) var hasPresentedGrid = false
    var canZoomOut: Bool { source != nil && zoom.mode == .neighbors && !zoom.isGesturing }
    var windowRects: [String: CGRect] {
        guard let view else { return [:] }
        var rects = [String: CGRect]()
        for (rect, _, url) in hits {
            let local = view.isFlipped ? rect : CGRect(x: rect.minX, y: view.bounds.height - rect.maxY,
                                                       width: rect.width, height: rect.height)
            rects[url.path] = view.convert(local, to: nil)
        }
        return rects
    }

    init(_ view: ViewerView) { self.view = view }

    func cancel(caller: StaticString = #function) {
        if source != nil && Flight59.enabled { print("Neighbor cancelled", caller) }
        pending?.cancel()
        pending = nil
        zoom = NeighborZoom()
        guard source != nil else { return }
        revision &+= 1
        work?.cancel()
        work = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        source = nil
        offset = nil
        hits = []
        resident = [:]
        visible = []
        rendered = nil
        hasPresentedGrid = false
        selection = nil
        focusedPhoto = nil
        view?.session.neighborVisible = nil
        view?.removeGrid61(owner)
        atlas.clear()
    }

    func validate() {
        if let source, source != view?.session.playlist?.current || view?.isCovered() == true { cancel() }
    }

    func toggle() {
        zoom.toggleNeighbors()
        refresh()
    }

    func handle(_ event: NSEvent) -> Bool {
        if consumeUp && event.type == .leftMouseUp { consumeUp = false; return true }
        guard let view, let list = view.session.playlist, !list.isSourceOrdered,
              view.session.image != nil, !view.isCovered() else { cancel(); return false }
        let flags = event.modifierFlags.intersection([.command,.control,.option,.shift])
        if event.type == .flagsChanged {
            pending?.cancel()
            if flags == .option && zoom.mode == .photo && !zoom.isGesturing {
                pending = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(140))
                    guard !Task.isCancelled, let self, self.view?.window?.isKeyWindow == true else { return }
                    self.zoom.setOptionHeld(true)
                    self.refresh()
                }
            } else if zoom.mode == .preview { cancel() }
            return false
        }
        if event.type == .keyDown || event.type == .leftMouseDown || event.type == .scrollWheel { pending?.cancel() }
        if event.type == .leftMouseDown { consumeUp = false }
        if event.type == .keyDown && event.keyCode == 53 && source != nil { cancel(); return true }
        if event.type == .keyDown && event.keyCode == 49 && zoom.mode == .preview {
            if !event.isARepeat { toggle() }
            return true
        }
        if source != nil, event.type == .keyDown {
            if event.keyCode == 126 && flags == .command, let onBrowseFolder {
                if !event.isARepeat { onBrowseFolder() }
                return true
            }
            // Option can still be held during temporary preview; other
            // modifiers and unrelated keyboard commands belong to the viewer.
            if flags.isEmpty || (zoom.mode == .preview && flags == .option) {
                switch event.keyCode {
                case 123...126:
                    moveFocus(key: event.keyCode, list: list, size: view.bounds.size)
                    return true
                case 36, 76:
                    let index = focusIndex(in: list)
                    if !event.isARepeat, list.files.indices.contains(index) {
                        open(index: index, url: list.files[index], list: list, view: view)
                    }
                    return true
                default: break
                }
            }
        }
        let local = view.convert(event.locationInWindow, from: nil)
        let point = CGPoint(x: local.x, y: view.isFlipped ? local.y : view.bounds.height - local.y)
        if event.type == .magnify && zoom.mode != .preview {
            let t = view.session.transform
            guard zoom.isGesturing || source != nil ||
                    (view.bounds.contains(local) && abs(t.scale - t.fitScale) < 0.00001 && event.magnification < 0)
            else { return false }
            zoom.updateGesture(by: log2(max(0.01, 1 + event.magnification)), at: event.timestamp)
            if event.phase == .ended || event.phase == .cancelled {
                zoom.endGesture(commit: event.phase != .cancelled)
            }
            if zoom.progress == 0 && zoom.isGesturing && rendered != nil {
                view.removeGrid61(owner)
            }
            if zoom.progress > 0 {
                if rendered != nil { present() } else if source == nil { refresh() }
            } else if !zoom.isGesturing { cancel() }
            return true
        }
        guard source != nil, view.bounds.contains(local) else { return false }
        switch event.type {
        case .scrollWheel:
            offset = max(0, (offset ?? 0) - event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 32))
            refresh()
        case .leftMouseDown:
            consumeUp = true
            guard let hit = hits.first(where: { $0.0.contains(point) }) else { return true }
            open(index: hit.1, url: hit.2, list: list, view: view)
        default: return false
        }
        return true
    }

    func resized() { if source != nil { refresh() } }

    private func open(index: Int, url: URL, list: Playlist, view: ViewerView) {
        cancel()
        if url != list.current, list.files.indices.contains(index), list.files[index] == url {
            view.session.scrub(to: index)
            view.session.endScrub()
        }
    }

    private func focusIndex(in list: Playlist) -> Int {
        if let focusedPhoto, list.files.indices.contains(focusedPhoto.index),
           list.files[focusedPhoto.index] == focusedPhoto.url {
            return focusedPhoto.index
        }
        return list.index
    }

    private func gridGeometry(for size: CGSize) -> (columns: Int, width: CGFloat, row: CGFloat) {
        // Keep the visible window within the grid's texture budget, even on large displays.
        let columns = min(10, max(1, Int(size.width / 192)))
        let width = (size.width - 12) / CGFloat(columns)
        return (columns, width, max(width * 0.75 + 24, size.height / 6))
    }

    private func moveFocus(key: UInt16, list: Playlist, size: CGSize) {
        guard !list.files.isEmpty else { return }
        let (columns, _, row) = gridGeometry(for: size)
        let current = focusIndex(in: list)
        let firstInRow = current / columns * columns
        let lastInRow = min(list.files.count - 1, firstInRow + columns - 1)
        let next: Int
        switch key {
        case 123: next = max(firstInRow, current - 1)
        case 124: next = min(lastInRow, current + 1)
        case 125:
            next = firstInRow + columns < list.files.count ? min(list.files.count - 1, current + columns) : current
        case 126: next = max(current % columns, current - columns)
        default: return
        }
        guard list.files.indices.contains(next) else { return }
        focusedPhoto = (next, list.files[next])

        // Include the card and its caption, using exactly the rendered geometry.
        let rowTop = 12 + CGFloat(next / columns) * row
        let rowBottom = rowTop + row - 14
        let top = offset ?? 0
        if rowTop < top { offset = max(0, rowTop - 12) }
        else if rowBottom > top + size.height {
            offset = max(0, rowBottom + 12 - size.height)
        }
        if next != current || offset != top { refresh() }
    }

    private func refresh() {
        guard zoom.progress > 0, let view, let window = view.window, window.isKeyWindow,
              window.occlusionState.contains(.visible), !view.isCovered(),
              let list = view.session.playlist, !list.isSourceOrdered else { cancel(); return }
        if source == nil {
            source = list.current
            observer = NotificationCenter.default.addObserver(forName: .thumbnailChanged, object: nil,
                                                               queue: .main) { [weak self] note in
                guard let url = note.object as? URL else { return }
                MainActor.assumeIsolated {
                    guard let self, self.visible.contains(url) else { return }
                    if self.work == nil { self.refresh() } else { self.needsRefresh = true }
                }
            }
        }
        let size = view.bounds.size, scale = window.backingScaleFactor
        guard size.width > 24, size.height > 24 else { cancel(); return }
        let (columns, width, row) = gridGeometry(for: size)
        let focusedIndex = focusIndex(in: list)
        let height = CGFloat((list.files.count + columns - 1) / columns) * row + 12
        let center = (CGFloat(list.index / columns) + 0.5) * row - size.height / 2
        let top = min(max(0, height - size.height), max(0, offset ?? center))
        offset = top
        let indices = (Int(top / row) * columns)..<min(list.files.count, Int(ceil((top + size.height) / row)) * columns)
        let urls = indices.map { list.files[$0] }
        visible = Set(urls)
        resident = resident.filter { visible.contains($0.key) }
        let cached = resident
        view.session.neighborVisible = Array(indices)
        revision &+= 1
        let ticket = revision, store = view.session.thumbnails
        work?.cancel()
        needsRefresh = false
        work = Task { [weak self, atlas] in
            var cells = [Cell55]()
            for (index,url) in zip(indices, urls) {
                guard !Task.isCancelled else { return }
                let rect = CGRect(x: 12 + CGFloat(index % columns) * width,
                                  y: 12 + CGFloat(index / columns) * row - top,
                                  width: width - 12, height: row - 36)
                let caption = CGRect(x: rect.minX, y: rect.maxY + 2, width: rect.width, height: 20)
                var jpeg = cached[url]
                if jpeg == nil {
                    jpeg = await store.neighborJPEG(url)
                    guard !Task.isCancelled else { return }
                    self?.resident[url] = jpeg
                }
                cells.append(Cell55(key: url.path, jpeg: jpeg,
                                    rect: rect, caption: caption, title: url.lastPathComponent,
                                    selected: index == focusedIndex, folder: false, cover: false))
            }
            let count = cells.filter { $0.jpeg != nil && $0.rect.intersects(CGRect(origin: .zero, size: size)) }.count
            for attempt in 0...cells.count {
                guard !Task.isCancelled, let grid = await atlas.prepare(size: size, scale: scale, cells: cells, text: true),
                      let self, self.revision == ticket, self.view?.window?.isKeyWindow == true else { return }
                let done = attempt == cells.count || (!grid.hasDeferredText && grid.readyCount >= count)
                if done || !grid.hasDeferredText {
                    let viewport = CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale)
                    self.rendered = GridFrame61(owner: self.owner, prepared: grid, viewport: viewport,
                                                presented: { [weak self] time in
                        guard let self, time > 0, self.source == list.current else { return }
                        self.hasPresentedGrid = true
                    }, gpu: { _ in })
                    // The borrowed transition texture always belongs to the current viewer photo.
                    self.selection = cells.first(where: { $0.key == list.current.path }).map {
                        ($0.key, $0.rect.applying(CGAffineTransform(scaleX: scale, y: scale)))
                    }
                    self.hits = zip(cells,indices).map { ($0.rect.union($0.caption), $1, list.files[$1]) }
                    self.present()
                }
                if done || self.needsRefresh { break }
                try? await Task.sleep(for: .milliseconds(16))
            }
            guard let self, self.revision == ticket else { return }
            self.work = nil
            if self.needsRefresh { self.refresh() }
        }
    }

    private func present() {
        guard let view, var frame = rendered else { return }
        if zoom.progress < 1, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
           let (key,rect) = selection, let card = frame.prepared.borrow(key) {
            let aspect = CGFloat(card.texture.width) / CGFloat(card.texture.height)
            func fit(_ bounds: CGRect) -> CGRect {
                let width = min(bounds.width, bounds.height * aspect)
                return CGRect(x: bounds.midX - width / 2, y: bounds.midY - width / aspect / 2,
                              width: width, height: width / aspect)
            }
            let a = fit(frame.viewport), b = fit(rect), p = zoom.progress
            frame.focus = (card, CGRect(x: a.minX + (b.minX-a.minX)*p, y: a.minY + (b.minY-a.minY)*p,
                                       width: a.width + (b.width-a.width)*p, height: a.height + (b.height-a.height)*p), 1-p)
        }
        view.neighborFrame(frame)
    }
}
