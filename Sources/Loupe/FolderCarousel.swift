import AppKit
import LoupeCore

/// The neighboring folders share the grid's Metal frame. Only a bounded
/// catalog window is retained, and moving it never opens a folder.
@MainActor final class FolderCarousel {
    weak var grid: Native55?
    private weak var page: WebFilePilot?
    private var source: URL?
    private var generation = 0
    private var revision = 0
    private var folders: [Int: URL] = [:]
    private var covers: [URL: [(URL, Data, CGFloat)]] = [:]
    private var counts: [URL: Int] = [:]
    private var request: Task<Void, Never>?
    private var idle: Task<Void, Never>?
    private var requestCenter = 0
    private var dragOrigin: CGFloat?
    private var lastMove = 0.0
    private var speed: CGFloat = 0
    private var requested: CGFloat?
    private var availableRange: ClosedRange<Int>?
    private var position: CGFloat = 0
    private var motion: (from: CGFloat, to: CGFloat, start: CFTimeInterval)?

    /// The original folder is represented by nil so opening it preserves the grid.
    var selected: URL? {
        let index = Int(motion?.to ?? position.rounded())
        return index == 0 ? nil : folders[index]
    }

    var neighborCount: Int { folders.keys.filter { $0 != 0 }.count }

    func start(_ page: WebFilePilot, source: URL) {
        if self.page === page, self.source == source, generation == page.generation { return }
        reset()
        self.page = page
        self.source = source
        generation = page.generation
        folders = [0: source]
        load(around: 0)
    }

    func reset() {
        revision &+= 1
        request?.cancel()
        idle?.cancel()
        request = nil
        idle = nil
        source = nil
        page = nil
        folders.removeAll()
        covers.removeAll()
        counts.removeAll()
        position = 0
        motion = nil
        requested = nil
        availableRange = nil
        dragOrigin = nil
        speed = 0
        requestCenter = 0
    }

    private func valid() -> Bool {
        guard let page, let source else { return false }
        return page.generation == generation && page.chapterSource == source
    }

    private func load(around index: Int) {
        guard let page, let source, let anchor = folders[index], valid() else { return }
        requestCenter = index
        request?.cancel()
        revision &+= 1
        let ticket = revision
        request = Task { [weak self, weak page] in
            guard let page else { return }
            let strip = await page.chapterStrip(from: source, around: anchor, radius: 3)
            guard let self, !Task.isCancelled, revision == ticket, valid() else { return }
            guard !strip.isEmpty else { return }
            guard let center = strip[0] else { return }
            availableRange = (index + 1 - center.ordinal)...(index + center.total - center.ordinal)
            let window = Dictionary(uniqueKeysWithValues: strip.map { (index + $0.key, $0.value.url) })
            folders = window
            if let goal = requested {
                let capped = min(CGFloat(window.keys.max()!), max(CGFloat(window.keys.min()!), goal))
                if capped == goal || abs(capped - CGFloat(index)) < 3 { requested = nil }
                snap(to: capped)
            }
            let allowed = Set(window.values)
            covers = covers.filter { allowed.contains($0.key) }
            counts = counts.filter { allowed.contains($0.key) }
            grid?.invalidateFrame()
            guard let store = page.startStore else { return }
            // Nearest covers first, at most 21 catalog JPEGs across the window.
            let ordered = window.keys.sorted { abs($0 - index) < abs($1 - index) }
            for offset in ordered {
                guard !Task.isCancelled, revision == ticket, valid() else { return }
                guard offset != 0, let folder = window[offset], covers[folder] == nil else { continue }
                let samples = await store.folderSamples(folder, limit: 3)
                guard !Task.isCancelled, revision == ticket, valid() else { return }
                var pictures: [(URL, Data, CGFloat)] = []
                for url in samples {
                    if let jpeg = await store.chapterJPEG(url) {
                        let aspect = await Task.detached(priority: .utility) {
                            AdaptiveFolderCover.aspect(ofJPEG: jpeg)
                        }.value
                        pictures.append((url, jpeg, aspect))
                    }
                    guard !Task.isCancelled, revision == ticket, valid() else { return }
                }
                covers[folder] = pictures
                grid?.invalidateFrame()
            }
            let known = await store.knownCounts(Array(window.values))
            guard !Task.isCancelled, revision == ticket, valid() else { return }
            counts = known
            grid?.invalidateFrame()
        }
    }

    private func updatePosition(_ target: CGFloat) {
        guard let low = folders.keys.min(), let high = folders.keys.max() else { return }
        position = max(CGFloat(low), min(CGFloat(high), target))
        let nearest = Int(position.rounded())
        if abs(nearest - requestCenter) >= 2 { load(around: nearest) }
    }

    // Discrete wheel events retarget a single animation, including during a flight.
    func step(_ sign: Int) {
        guard valid(), sign != 0 else { return }
        idle?.cancel()
        dragOrigin = nil
        let raw = (requested ?? motion?.to ?? position.rounded()) + CGFloat(sign)
        let goal = availableRange.map { max(CGFloat($0.lowerBound), min(CGFloat($0.upperBound), raw)) } ?? raw
        guard let low = folders.keys.min(), let high = folders.keys.max() else { return }
        let target = min(CGFloat(high), max(CGFloat(low), goal))
        requested = target != goal ? goal : nil
        snap(to: target)
        if abs(Int(target) - requestCenter) >= 2 { load(around: Int(target)) }
    }

    func move(_ delta: CGFloat, width: CGFloat, ended: Bool, drag: Bool) {
        guard valid() else { return }
        idle?.cancel()
        requested = nil
        let now = CACurrentMediaTime()
        let pitch = max(1, width * 0.54)
        if delta != 0 {
            motion = nil
            if dragOrigin == nil { dragOrigin = position.rounded() }
            let dt = now - lastMove
            speed = dt > 0 && dt < 0.1 ? 0.4 * speed + 0.6 * delta / dt / pitch : 0
            lastMove = now
            updatePosition(position + delta / pitch)
            grid?.invalidateFrame()
        }
        if ended {
            let projected = now - lastMove < 0.085 ? min(1.4, max(-1.4, speed * 0.14)) : 0
            var target = (position + projected).rounded()
            if let origin = dragOrigin, target == origin, abs(position-origin)*pitch > 80 {
                target += position > origin ? 1 : -1
            }
            dragOrigin = nil
            speed = 0
            snap(to: target)
        } else if !drag {
            idle = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
                guard let self, valid() else { return }
                dragOrigin = nil
                snap(to: position.rounded())
            }
        }
    }

    private func snap(to value: CGFloat) {
        guard let low = folders.keys.min(), let high = folders.keys.max() else { return }
        let destination = max(CGFloat(low), min(CGFloat(high), value))
        if abs(destination - position) < 0.001 || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            updatePosition(destination)
            motion = nil
        } else {
            motion = (position, destination, CACurrentMediaTime())
        }
        grid?.invalidateFrame()
    }

    private func hit(_ point: CGPoint, size: CGSize) -> Int? {
        guard valid(), size.width > 0 else { return nil }
        let target = Int((position + (point.x - size.width / 2) / (size.width * 0.54)).rounded())
        let distance = CGFloat(target) - position
        let scale = 1 - 0.15 * min(1, abs(distance))
        let frame = CGRect(x: size.width * (0.5 + 0.54 * distance - 0.25 * scale),
                           y: size.height * (0.5 - 0.25 * scale),
                           width: size.width * 0.5 * scale, height: size.height * 0.5 * scale + 44)
        return frame.contains(point) && folders[target] != nil ? target : nil
    }

    func folder(at point: CGPoint, size: CGSize) -> URL? {
        hit(point, size: size).flatMap { folders[$0] }
    }

    func click(_ point: CGPoint, size: CGSize) -> Bool {
        guard let target = hit(point, size: size) else { return false }
        requested = nil
        idle?.cancel()
        if abs(CGFloat(target) - position) < 0.20 { return true }
        snap(to: CGFloat(target))
        return false
    }

    func project(_ cells: inout [Cell55], size: CGSize, depth: CGFloat) {
        guard valid(), depth > 0, size.width > 0, size.height > 0, let source else { return }
        if let motion {
            let t = min(1, (CACurrentMediaTime() - motion.start) / 0.22)
            position = motion.from + (motion.to - motion.from) * (1 - pow(1 - t, 3))
            if t < 1 { grid?.invalidateFrame() }
            else { self.motion = nil; updatePosition(motion.to) }
        }
        let p = min(1, max(0, depth))
        let fade = min(1, max(0, 2 - depth))
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let geometryProgress: CGFloat = reduced ? (p >= 0.5 ? 1 : 0) : p
        let viewport = CGRect(origin: .zero, size: size)
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let step = size.width * 0.54
        let homeDistance = min(1, abs(position))
        let factor = 1 - geometryProgress * (0.50 + 0.075 * homeDistance)
        let homeShift = -position * step * geometryProgress
        func transform(_ rect: CGRect) -> CGRect {
            guard !rect.isEmpty else { return rect }
            return CGRect(x: center.x + (rect.minX - center.x) * factor + homeShift,
                          y: center.y + (rect.minY - center.y) * factor,
                          width: rect.width * factor, height: rect.height * factor)
        }
        // Incoming prefetch rows do not belong to the current folder's screenshot.
        cells.removeAll { !$0.rect.intersects(viewport) }
        for i in cells.indices {
            cells[i].rect = transform(cells[i].rect)
            cells[i].caption = transform(cells[i].caption)
            cells[i].detailRect = transform(cells[i].detailRect)
            cells[i].opacity *= Float(fade * (1 - p * 0.36 * homeDistance))
            if p > 0.12 { cells[i].plain = true }
        }
        let nearest = Int(position.rounded())
        let visible = folders.keys.filter { abs(CGFloat($0) - position) < 1.6 }
            .sorted { abs(CGFloat($0) - position) > abs(CGFloat($1) - position) }
        for index in visible {
            guard let folder = folders[index] else { continue }
            let offset = CGFloat(index) - position
            let distance = min(1, abs(offset))
            let scale = 1 - 0.15 * distance
            let baseWidth = size.width * 0.50
            let baseHeight = size.height * 0.50
            let width = baseWidth * scale
            let height = baseHeight * scale
            let box = CGRect(x: center.x + offset * step - width / 2,
                             y: center.y - height / 2, width: width, height: height)
            let opacity = Float(p * fade * (1 - 0.36 * distance))
            if index != 0 {
                var backdrop = Cell55(key: "carousel-folder-\(folder.path)", jpeg: nil, rect: box,
                    caption: .zero, title: "", selected: index == nearest, folder: true, cover: false)
                backdrop.opacity = opacity
                backdrop.overlay = true
                backdrop.plain = !(covers[folder]?.isEmpty ?? true)
                cells.append(backdrop)
                let pictures = covers[folder] ?? []
                let rects = AdaptiveFolderCover.cells(aspects: pictures.map { $0.2 }, in: box)
                for (i, rect) in rects.enumerated() where i < pictures.count {
                    var photo = Cell55(key: "carousel-\(pictures[i].0.path)", jpeg: pictures[i].1, rect: rect,
                        caption: .zero, title: "", selected: false, folder: false, cover: true)
                    photo.opacity = opacity
                    photo.overlay = true
                    photo.plain = true
                    cells.append(photo)
                }
            }
            let name = folder.lastPathComponent
            let title = counts[folder].map { "\(name) · \($0)" } ?? name
            var caption = Cell55(key: "carousel-caption-\(folder.path)", jpeg: nil, rect: .zero,
                caption: CGRect(x: max(8, box.minX), y: box.maxY + 10,
                                width: max(1, min(size.width - 8, box.maxX) - max(8, box.minX)), height: 34),
                title: title, selected: false, folder: false, cover: false)
            caption.overlay = true
            caption.opacity = opacity
            cells.append(caption)
        }
        var hint = Cell55(key: "carousel-hint-\(source.path)", jpeg: nil, rect: .zero,
            caption: CGRect(x: size.width * 0.2, y: size.height - 36, width: size.width * 0.6, height: 24),
            title: "Scroll or drag to browse   ·   Click or right-drag up to open", selected: false, folder: false, cover: false)
        hint.overlay = true
        hint.opacity = Float(p * fade)
        cells.append(hint)
    }
}
