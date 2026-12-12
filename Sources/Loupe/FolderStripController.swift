import AppKit
import Filmstrip
import FilmstripModel
import HomeScreenModel
import HomeScreenKit
import LoupeCore

@MainActor final class FolderStripController {
    let view = FolderStripSurface()
    private let strip = FilmstripRowsView()
    private let card = FolderStripCardView()
    private var source: any FolderStripSource
    private var rowsVersion: UInt64 = 0
    private let store: ThumbnailStore
    private var state = FolderStripState()
    private var actualOpened: FolderStripID?
    private var branchRoot: FolderStripID?
    private var scroll = FilmstripScroll()
    private var rows: [FolderStripEntry] = []
    private var visible = false
    private var load: Task<Void, Never>?
    private var opening: Task<Void, Never>?
    private var pictures: Task<Void, Never>?
    private var rest: Timer?
    private static var nextCoverClient = 1 << 48
    private let coverClient: Int
    private struct CoverRequest: Equatable, Sendable {
        let folder: URL
        let token = UUID().uuidString
        let rowsVersion: UInt64
        let needsMembership: Bool
    }
    private var coverWanted: [CoverRequest] = []
    private var coverSend: Task<Void, Never>?
    private var historyObserver: NSObjectProtocol?
    private struct FolderMetadata {
        let details: [String]
        let images: [CGImage]
        let count: Int?
        let folders: Int?
        var coverage: PhotoProgress.FolderRead?

        var photoCount: Int? {
            if let coverage = coverage?.current, coverage.isComplete { return coverage.total }
            return count
        }
        var progress: Double? { coverage?.current?.fraction }
        var text: String {
            var lines: [String] = []
            if let photoCount {
                let photos = "\(photoCount) photos"
                lines.append(folders.map { "\(photos) · \($0) folders" } ?? photos)
            }
            lines += details
            if let progress = coverage?.current, progress.isComplete, progress.total > 0 {
                lines.append("Viewed: \(progress.viewed) of \(progress.total)")
            }
            return lines.joined(separator: "\n")
        }
    }
    private var metadata: [FolderStripID: FolderMetadata] = [:]
    var onPreview: ((FolderStripID?, CGImage?) -> Void)?
    var onOpen: ((FolderTarget, FolderStripID, UInt64) -> Void)?
    var onMessage: ((String) -> Void)?
    var visit: ((URL) -> FolderVisit?)?
    var fileViewHistory: FileViewHistory? { didSet { observeFileViewHistory() } }
    var photoNamesForCoverage: (@Sendable (FolderCard) -> [String]?)?

    init(source: any FolderStripSource, store: ThumbnailStore) {
        coverClient = Self.nextCoverClient; Self.nextCoverClient += 1
        self.source = source; self.store = store
        strip.frame = view.bounds; strip.autoresizingMask = [.width, .height]
        view.addSubview(strip); strip.card = card
        strip.activeLabel = "Current folder"; strip.activeMarker = "●"
        strip.selectionHint = "Click or press Return to open"
        strip.onBrowse = { [weak self] row in
            guard let self else { return }; stopMotion(); scroll.settle(); browse(row); place(animated: false)
        }
        view.setAccessibilityElement(true); view.setAccessibilityRole(.list); view.setAccessibilityLabel("Folders")
        view.onLayout = { [weak self] in self?.relayout() }
        view.onKey = { [weak self] in self?.key($0) ?? false }
        strip.onVisibleChange = { [weak self] in self?.readPictures() }
        strip.onPress = { [weak self] in self?.press($0) }
        strip.onPressBegan = { [weak self] in self?.stopMotion() }
        strip.onDrag = { [weak self] in self?.drag($0) }
        strip.onDragEnd = { [weak self] in self?.settle() }
        strip.onStripScroll = { [weak self] in self?.scrolled($0) }
    }
    func replaceSource(_ source: any FolderStripSource, opened id: FolderStripID) {
        cancelInteraction(); load?.cancel(); pictures?.cancel()
        self.source = source; rows = []; rowsVersion &+= 1
        strip.forgetAll(); metadata.removeAll(); actualOpened = id; branchRoot = id; state.synchronize(id)
        sendCovers([])
        if visible { reload() }
    }
    #if DEBUG
    func benchProgress(for folder: URL) -> PhotoProgress? { metadata[.folder(folder)]?.coverage?.current }
    #endif

    func setVisible(_ shown: Bool) {
        guard visible != shown else { return }
        visible = shown
        rowsVersion &+= 1
        observeFileViewHistory()
        if shown {
            reload()
            readPictures()
        } else {
            cancelInteraction()
            load?.cancel(); load = nil
            pictures?.cancel(); pictures = nil
            metadata.removeAll()
            sendCovers([])
        }
    }
    func synchronize(opened id: FolderStripID) {
        guard actualOpened != id else { return }
        cancelInteraction()
        if let row = rows.first(where: { $0.id == id }) { branchRoot = row.parent ?? id }
        else if case .folder(let folder) = id, case .folder(let root) = branchRoot,
                folder.path.hasPrefix(root.path + "/") { /* A photo-less branch opened a deeper descendant. */ }
        else { branchRoot = id }
        actualOpened = id; state.synchronize(id)
        if visible { reload() }
    }
    func isWanted(_ id: FolderStripID, generation: UInt64) -> Bool {
        visible && state.generation == generation && state.browsed == id
    }
    private var index: Int? { rows.firstIndex { $0.id == state.browsed } }
    private func reload() {
        guard visible, let opened = state.opened else { return }
        load?.cancel()
        let source = self.source, root = branchRoot ?? opened
        load = Task { [weak self] in
            do {
                var rows = try await source.rows(around: root)
                try Task.checkCancellation()
                let children = try await source.children(of: root)
                try Task.checkCancellation()
                guard let self, visible, state.opened == opened else { return }
                if let i = rows.firstIndex(where: { $0.id == root }) { rows.insert(contentsOf: children, at: i + 1) }
                if rows.isEmpty, case .folder(let folder) = opened { rows = [FolderStripEntry(id: opened, title: folder.lastPathComponent)] }
                self.rows = rows; rowsVersion &+= 1
                if !rows.contains(where: { $0.id == opened }), case .folder(let folder) = actualOpened {
                    let ancestors = rows.filter {
                        guard case .folder(let candidate) = $0.id else { return false }
                        return folder.path.hasPrefix(candidate.path + "/")
                    }
                    if let closest = ancestors.max(by: { $0.depth < $1.depth }) { state.synchronize(closest.id) }
                }
                strip.forgetAll(); metadata.removeAll()

                relayout(); readPictures()
            } catch is CancellationError {} catch { self?.onMessage?("Cannot list folders: \(error.localizedDescription)") }
        }
    }
    private func title(_ row: FolderStripEntry) -> String { row.title }
    private func relayout() {
        guard view.bounds.width > 0, view.bounds.height > 0 else { return }
        let width = max(0, Double(view.bounds.width) - 20), height = Double(view.bounds.height)
        let caption = FilmstripRowsView.currentCaptionHeight
        let cardHeight = min(Double(card.preferredHeight), max(0, height - caption - 48))
        let currentPicture = max(24, min(width - 16, (height - cardHeight - caption - 12) * 1.5))
        let layout = FilmstripRows(itemCount: rows.count, aspects: Array(repeating: 1.5, count: rows.count),
                                   length: height, width: width, rowPicture: max(16, currentPicture * 0.55),
                                   currentPicture: currentPicture, cardHeight: cardHeight,
                                   captionHeight: FilmstripRowsView.captionHeight,
                                   currentCaptionHeight: FilmstripRowsView.currentCaptionHeight)
        if let index { scroll.layoutChanged(keeping: index, layout: layout) }
        strip.layout = layout
        strip.indent = { [weak self] i in self?.rows.indices.contains(i) == true && self?.rows[i].depth == 1 ? 18 : 0 }
        place(animated: false)
    }
    private func place(animated: Bool) {
        guard let index, rows.indices.contains(index) else { return }
        let row = rows[index]
        view.setAccessibilityValue(row.id == state.opened ? "Current folder: \(row.title)" : row.title)
        let info = metadata[row.id]
        card.update(text: info?.text ?? "", images: info?.images ?? [])
        if abs(strip.layout.cardHeight - min(Double(card.preferredHeight), max(0, Double(view.bounds.height) - FilmstripRowsView.currentCaptionHeight - 48))) > 0.5 {
            relayout(); return
        }
        strip.playing = rows.firstIndex { $0.id == state.opened }
        strip.show(offset: scroll.offset ?? strip.layout.centre(of: index), current: index,
                   expansion: scroll.isMoving ? 0 : 1, animated: animated)
    }
    private func browse(_ i: Int) {
        guard rows.indices.contains(i) else { return }
        let id = rows[i].id
        if state.browsed != id { _ = state.browse(id); opening?.cancel() }
    }
    private func stopMotion() {
        rest?.invalidate(); rest = nil
        scroll.takeOver()
    }
    func cancelInteraction() {
        stopMotion(); scroll.settle(); state.cancel()
        opening?.cancel(); opening = nil
        onPreview?(nil, nil); place(animated: false)
    }
    private func press(_ i: Int) { stopMotion(); scroll.settle(); browse(i); place(animated: true); commit() }
    private func scrolled(_ event: NSEvent) {
        guard visible, let index else { return }
        if !event.hasPreciseScrollingDeltas {
            if event.scrollingDeltaY != 0 {
                scroll.settle(); browse(max(0, min(rows.count - 1, index + (event.scrollingDeltaY > 0 ? -1 : 1))))
                place(animated: true)
            }
            return
        }
        let outcome = scroll.event(fingerDelta: Double(event.scrollingDeltaY), crossDelta: Double(event.scrollingDeltaX),
                                   phase: ScrollPhase(rawValue: event.phase.rawValue), momentum: ScrollPhase(rawValue: event.momentumPhase.rawValue),
                                   layout: strip.layout, current: index, now: event.timestamp)
        apply(outcome)
        rest?.invalidate()
        if scroll.isMoving {
            rest = Timer.scheduledTimer(withTimeInterval: FilmstripScroll.restDelay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.settle() }
            }
        }
    }
    private func drag(_ dy: CGFloat) {
        guard let index else { return }
        apply(scroll.drag(by: Double(dy), layout: strip.layout, current: index))
    }
    private func apply(_ outcome: FilmstripScroll.Outcome) {
        if let i = outcome.item { browse(i) }
        place(animated: false)
        if outcome.commit { settle() }
    }
    private func settle() {
        rest?.invalidate(); rest = nil
        if let found = scroll.settled(layout: strip.layout) { browse(found.item) }
        scroll.settle(); place(animated: true)
    }
    private func commit() {
        guard visible, let id = state.settle() else { return }
        opening?.cancel()
        let token = state.generation, source = self.source
        opening = Task { [weak self] in
            do {
                let target = try await source.target(for: id)
                try Task.checkCancellation()
                guard let self, isWanted(id, generation: token) else { return }
                if let target { onOpen?(target, id, token) }
                else { onMessage?("No photos in this folder"); cancelInteraction() }
            } catch is CancellationError {} catch {
                guard let self, isWanted(id, generation: token) else { return }
                onMessage?("Cannot open folder: \(error.localizedDescription)"); cancelInteraction()
            }
        }
    }
    private func key(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        switch event.keyCode {
        case 53: cancelInteraction()
        case 36, 76: stopMotion(); commit()
        case 125, 126:
            guard let index else { return true }
            stopMotion(); scroll.settle(); browse(max(0, min(rows.count - 1, index + (event.keyCode == 125 ? 1 : -1))))
            place(animated: true)
        default: return false
        }
        return true
    }
    private func observeFileViewHistory() {
        let center = NotificationCenter.default
        if let historyObserver { center.removeObserver(historyObserver) }
        historyObserver = nil
        guard visible, let fileViewHistory else { return }
        historyObserver = center.addObserver(forName: FileViewHistory.didChange, object: fileViewHistory, queue: .main) {
            [weak self] note in
            let receipts = note.userInfo?["dates"] as? [URL: Date] ?? [:]
            let repaired = note.userInfo?["repaired"] as? Bool == true
            let invalidated = note.userInfo?["invalidated"] as? Bool == true
            let move = note.userInfo?["pathMove"] as? PathMove
            let coalescedMoves = note.userInfo?["pathMovesCoalesced"] as? Bool == true
            MainActor.assumeIsolated {
                self?.historyChanged(receipts, repaired: repaired, invalidated: invalidated, move: move,
                                     coalescedMoves: coalescedMoves)
            }
        }
    }

    func refreshCoverage(for folder: URL) {
        guard visible, let request = coverWanted.first(where: { $0.folder.path == folder.path }) else { return }
        let id = FolderStripID.folder(request.folder)
        metadata[id]?.coverage = nil
        if let i = coverRow(for: request) {
            strip.setRow(i, title: title(rows[i]), detail: metadata[id]?.photoCount.map { "\($0) photos" } ?? "", progress: nil)
        }
        sendCovers(coverWanted.map(\.folder), refreshing: [request.folder])
        place(animated: false)
    }

    private func historyChanged(_ receipts: [URL: Date], repaired: Bool, invalidated: Bool,
                                move: PathMove?, coalescedMoves: Bool) {
        guard visible, !coverWanted.isEmpty else { return }
        let parents = Set(receipts.keys.lazy.filter { $0.isFileURL && PhotoProgress.includes($0) }
            .map { $0.standardizedFileURL.deletingLastPathComponent().path })
        let moveParents = move.map { Set([($0.from as NSString).deletingLastPathComponent,
                                           ($0.to as NSString).deletingLastPathComponent]) } ?? []
        var refreshing = Set<URL>()
        for request in coverWanted {
            let path = request.folder.standardizedFileURL.path
            let moved = coalescedMoves || moveParents.contains(path) || move.map {
                $0.moved(path) != nil || path == $0.to || path.hasPrefix($0.to + "/")
            } == true
            let id = FolderStripID.folder(request.folder)
            let existing = metadata[id]?.coverage?.current
            let lostHistory = invalidated && (request.needsMembership || metadata[id] != nil)
            let repairedCoverage = repaired && (existing?.isComplete == false || (request.needsMembership && existing == nil))
            if parents.contains(path) || lostHistory || moved || repairedCoverage {
                refreshing.insert(request.folder)
            }
            if lostHistory || moved {
                metadata[id]?.coverage = nil
                if let i = coverRow(for: request) {
                    strip.setRow(i, title: title(rows[i]), detail: metadata[id]?.photoCount.map { "\($0) photos" } ?? "", progress: nil)
                }
            }
        }
        guard !refreshing.isEmpty else { return }
        sendCovers(coverWanted.map(\.folder), refreshing: refreshing)
        if invalidated || move != nil || coalescedMoves { place(animated: false) }
    }

    private func coverRow(for request: CoverRequest) -> Int? {
        guard visible, !Task.isCancelled, rowsVersion == request.rowsVersion, coverWanted.contains(request) else { return nil }
        return rows.firstIndex { $0.id == .folder(request.folder) }
    }

    /// Each row keeps its queue key until it leaves the viewport, changes generation or receives new evidence.
    /// A new key cancels that row's work, including any history read already started after its cover was ready.
    private func sendCovers(_ urls: [URL], refreshing: Set<URL> = []) {
        let previous = Dictionary(coverWanted.map { ($0.folder, $0) }, uniquingKeysWith: { first, _ in first })
        coverWanted = urls.map { folder in
            let refresh = refreshing.contains(folder)
            if let request = previous[folder], request.rowsVersion == rowsVersion, !refresh { return request }
            return CoverRequest(folder: folder, rowsVersion: rowsVersion, needsMembership: refresh || visit?(folder) != nil)
        }
        guard coverSend == nil else { return }
        coverSend = Task { [weak self] in
            guard let self else { return }
            while true {
                let wanted = coverWanted, store = self.store, client = coverClient
                let history = fileViewHistory, photoNamesForCoverage = self.photoNamesForCoverage
                let requests = Dictionary(uniqueKeysWithValues: wanted.map { ($0.token, $0) })
                let mosaicLayout = HomeMosaic.Layout(rawValue: Settings.shared.config.folderCover.rawValue) ?? .hero
                await store.coverQueue.want(wanted.map(\.token), visible: wanted.count, client: client,
                    // Conservatively share Home's measured single network lane even for local folders.
                    // Classification itself can block; resolving is done inside the admitted work below.
                    isNetwork: { _ in true }, work: { [weak self] token in
                        guard let request = requests[token] else { return true }
                        let folder = request.folder
                        let requiresMembership = history != nil && photoNamesForCoverage != nil && request.needsMembership
                        let resolved = await store.folderLocation(folder)
                        let location: ThumbnailLocation?, network: Bool
                        switch resolved {
                        case .located(let found): location = found; network = found.isNetwork
                        case .unknown(let isNetwork): location = nil; network = isNetwork
                        case .notNow: return false
                        }
                        guard !Task.isCancelled else { return true }
                        guard let made = await store.folderCard(folder, archive: ArchivePath.isArchive(folder), in: location,
                                                               network: network, maxPixel: 320,
                                                               requirePhotoNames: requiresMembership) else { return false }
                        guard !Task.isCancelled else { return true }
                        let cover = HomeMosaic.make(made.images, size: CGSize(width: 320, height: 320.0 / 1.5), layout: mosaicLayout)
                        let published = await MainActor.run { [weak self] in
                            guard let self, let i = coverRow(for: request) else { return false }
                            let id = FolderStripID.folder(folder)
                            var lines: [String] = []
                            if let first = made.summary?.first, let last = made.summary?.last {
                                lines.append(first.formatted(date: .abbreviated, time: .omitted) + " – " + last.formatted(date: .abbreviated, time: .omitted))
                            }
                            if let visit = visit?(folder) { lines.append("Last viewed: \(visit.index + 1) of \(visit.count)") }
                            let names = rows.filter { $0.parent == id }.map(\.title)
                            if !names.isEmpty { lines.append("Subfolders: " + names.joined(separator: " · ")) }
                            let info = FolderMetadata(details: lines, images: Array(made.images.prefix(5)),
                                                      count: made.summary?.photos, folders: made.summary?.folders,
                                                      coverage: made.problem == nil ? metadata[id]?.coverage : nil)
                            metadata[id] = info
                            strip.setImage(cover, forItem: i)
                            showMetadata(info, at: i)
                            return true
                        }
                        guard published, !Task.isCancelled else { return true }
                        if let history, let photoNamesForCoverage {
                            let coverage = await PhotoProgress.forFolder(folder, photoNames: photoNamesForCoverage(made), history: history)
                            await MainActor.run { [weak self] in
                                let id = FolderStripID.folder(folder)
                                guard let self, let i = coverRow(for: request), var info = metadata[id] else { return }
                                info.coverage = coverage
                                metadata[id] = info
                                showMetadata(info, at: i)
                            }
                        }
                        return !requiresMembership || !made.summaryPending
                    })
                if wanted == coverWanted { coverSend = nil; return }
            }
        }
    }

    private func showMetadata(_ info: FolderMetadata, at i: Int) {
        strip.setRow(i, title: title(rows[i]), detail: info.photoCount.map { "\($0) photos" } ?? "", progress: info.progress)
        if state.browsed == rows[i].id { place(animated: false) }
    }

    private func readPictures() {
        pictures?.cancel()
        guard visible else { return }
        let wanted = strip.visibleItems.filter { rows.indices.contains($0) }
        let ids = Set(wanted.map { rows[$0].id })
        for id in metadata.keys where !ids.contains(id) {
            if let i = rows.firstIndex(where: { $0.id == id }) { strip.setImage(nil, forItem: i) }
        }
        for i in wanted { strip.setRow(i, title: title(rows[i]), detail: metadata[rows[i].id]?.photoCount.map { "\($0) photos" } ?? "", progress: metadata[rows[i].id]?.progress) }
        sendCovers(wanted.compactMap { if case .folder(let url) = rows[$0].id { url } else { nil } })
        metadata = metadata.filter { ids.contains($0.key) }
        let snapshot = rows, version = rowsVersion
        pictures = Task { [weak self] in
            guard let self else { return }
            for i in wanted {
                guard !Task.isCancelled, visible, rowsVersion == version else { return }
                let row = snapshot[i]
                guard case .folder(let folder) = row.id else { continue }
                if metadata[row.id] != nil { continue }
                let urls = await store.folderSamples(folder, limit: 5)
                var images: [CGImage] = []
                for url in urls {
                    guard !Task.isCancelled else { return }
                    if let image = await store.catalogThumbnail(url, maxPixel: 320) { images.append(image) }
                }
                let counts = await store.knownCounts([folder])
                guard !Task.isCancelled, visible, rowsVersion == version else { return }
                if metadata[row.id] != nil { continue }
                let visit = visit?(folder), count = counts[folder]
                var lines: [String] = []
                if let visit { lines.append("Last viewed: \(visit.index + 1) of \(visit.count)") }
                let children = snapshot.filter { $0.parent == row.id }.map(\.title)
                if !children.isEmpty { lines.append("Subfolders: " + children.joined(separator: " · ")) }
                metadata[row.id] = FolderMetadata(details: lines, images: images, count: count, folders: nil)
                strip.setRow(i, title: title(row), detail: count.map { "\($0) photos" } ?? "", progress: nil)
                strip.setImage(images.first, forItem: i)
                if state.browsed == row.id { place(animated: false) }
            }
        }
    }
}

@MainActor final class FolderStripSurface: NSView {
    var onLayout: (() -> Void)?
    var onKey: ((NSEvent) -> Bool)?
    override var acceptsFirstResponder: Bool { true }
    override func layout() { super.layout(); onLayout?() }
    override func keyDown(with event: NSEvent) { if onKey?(event) != true { super.keyDown(with: event) } }
}
