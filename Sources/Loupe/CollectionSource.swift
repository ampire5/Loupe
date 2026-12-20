import AppKit
import HomeScreenKit
import LoupeCore

/// What a click on a Recent card or its menu asks for (Home spec §2.3).
enum HomeCardAction {
    case open, openNewTab, openNewWindow, showInFinder, copyPath, remove
}

/// What a session card's click or menu asks for (Home spec §2.3).
enum SessionCardAction {
    case open, rename, replaceWithCurrent, delete
}

/// Home's own sources on Loupe's data (Photos style spec §3.4, §3.6, §3.8): Recent from the recent store with the
/// unreachable dimmed, the sessions, and Stash's page. Covers (Recent) and mosaics (Sessions) are read as the cards ask;
/// clicks and menus go back to the window as actions.
@MainActor final class CollectionSource {
    weak var sourceTarget: (any BrowserSourceTarget)?
    static let libraryID = "object-library"
    var library = [String: LibraryGroup]()
    var libraryEntries = [BrowserEntry]()
    var libraryTitle = "Objects"
    var showSetOnDisk: ((URL) -> Void)?
    var libraryOpen: ((BrowserEntry, LibraryGroup) -> Void)?
    var onRecent: ((RecentEntry, HomeCardAction) -> Void)?
    var onRecentFirstUnseen: ((RecentEntry) -> Void)?
    var onSession: ((SavedSession, SessionCardAction) -> Void)?
    /// A segment of Stash's filter (Scenes, Images, Galleries).
    var onStashFilter: ((Int) -> Void)?

    private let thumbnails: ThumbnailStore
    private let recent: () -> [RecentEntry]
    private let resumeStore: RecentStore?
    private let positions: FolderPositions?
    private let sessions: () async -> [SavedSession]
    private let stashPage: () -> NSView?
    var openPhotoOrFolder: (() -> Void)?
    private lazy var emptyRecent = BrowserActionPrompt(
        title: "No Recent Items", detail: "Drop a photo, PDF or folder here to get started.",
        button: "Open Photo or Folder…") { [weak self] in self?.openPhotoOrFolder?() }
    /// What the last listings showed, by card id: clicks, menus and pictures look them up.
    private var shownRecent: [String: RecentEntry] = [:]
    private var shownSessions: [String: SavedSession] = [:]
    /// The last Recent listing's reachability check: its dimming, and what the covers wait for.
    private var reachability: RecentPass?
    private var recentTask: Task<Void, Never>?
    private var recentCards: [BrowserEntry]?
    private var recentObservers: [NSObjectProtocol] = []
    private var observedPDFRevisions: [String: PDFPageCoverage.Revision] = [:]
    private var resumeSummaries: [String: ResumeSummary] = [:]
    var onResumeSummaryChanged: (() -> Void)?
    /// Recent's and Sessions' sorts, for this run.
    private var sorts: [String: BrowserSort] = [:]
    private var pictureTask: Task<Void, Never>?
    private var currentPass: PicturePass?
    /// Cards of the pass running not started yet, in order, and those started.
    private var pendingPictures: [String] = []
    private var startedPictures: Set<String> = []
    private var requestedPictures: [String] = []
    /// How a session's card shows its photos (`folder-cover`, as folders' cards do).
    var coverLayout = HomeMosaic.Layout.hero

    init(thumbnails: ThumbnailStore, recent: @escaping () -> [RecentEntry], sessions: @escaping () async -> [SavedSession],
         stashPage: @escaping () -> NSView?, resumeStore: RecentStore? = nil, positions: FolderPositions? = nil) {
        self.thumbnails = thumbnails
        self.recent = recent
        self.resumeStore = resumeStore
        self.positions = positions
        self.sessions = sessions
        self.stashPage = stashPage
    }

    isolated deinit {
        recentTask?.cancel()
        reachability?.cancel()
        stopRecentObservation()
    }

    func info(for id: String) -> HomeSourceInfo {
        switch id {
        case Self.libraryID:
            HomeSourceInfo(title: libraryTitle, sortKeys: [.name], noun: "result",
                           emptyHint: "Choose File › Search Objects… to search the catalog.")
        case HomeCollections.sessions:
            HomeSourceInfo(title: "Sessions", sortKeys: [.date, .name], noun: "session",
                           emptyHint: "To keep your open tabs, choose File › Save Session As…")
        case HomeCollections.stash:
            HomeSourceInfo(title: "Stash", page: stashPage(), pageFilters: ["Scenes", "Images", "Galleries"])
        default:
            HomeSourceInfo(title: "Recent", sortKeys: [.date, .name], groupsByDate: true, noun: "item",
                           page: recent().isEmpty ? emptyRecent : nil)
        }
    }

    // MARK: Listings

    /// Recent read afresh from the store (dimmed after the reachability check), or the sessions; a page has none.
    func list(_ id: String) -> AsyncThrowingStream<BrowserListing, Error> {
        switch id {
        case Self.libraryID:
            let listing = BrowserListing(entries: libraryEntries, complete: true)
            return AsyncThrowingStream { $0.yield(listing); $0.finish() }
        case HomeCollections.recent:
            return listRecent()
        case HomeCollections.sessions:
            return AsyncThrowingStream { continuation in
                let task = Task { @MainActor [weak self] in
                    defer { continuation.finish() }
                    guard let self, !Task.isCancelled else { return }
                    let saved = await sessions()
                    guard !Task.isCancelled else { return }
                    shownSessions = Dictionary(saved.map { ("session:\($0.id)", $0) }, uniquingKeysWith: { a, _ in a })
                    let entries = HomeCollections.sessionEntries(saved)
                    continuation.yield(BrowserListing(entries: entries, complete: true))
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        default:
            return AsyncThrowingStream { $0.finish() }
        }
    }

    private struct RecentCandidate {
        let entry: RecentEntry
        let token: UUID?

        func state(in store: RecentStore?) -> RecentStore.ResumeState? {
            token.flatMap { store?.resumeState(path: entry.path, onCard: $0) }
        }
    }

    private struct ResumeUpdate {
        let version: UUID
        let summary: ResumeSummary
        var historyEpoch: UUID?

        func matches(_ state: RecentStore.ResumeState, historyEpoch epoch: UUID?) -> Bool {
            version == state.version && (historyEpoch == nil || historyEpoch == epoch)
        }
    }

    private final class RecentPass: Sendable {
        private let paths: [String]
        private let task: Task<[String: RecentAvailability.Outcome], Never>

        init(_ requests: [RecentAvailability.Request]) {
            paths = requests.map(\.path)
            task = Task(priority: .utility) { await RecentAvailability.shared.check(requests, timeout: .seconds(1)) }
        }

        var answers: [String: RecentAvailability.Outcome] { get async { await task.value } }

        var unreachable: Set<String> {
            get async {
                let answers = await answers
                return Set(paths.filter { answers[$0]?.isAvailable != true })
            }
        }

        func cancel() { task.cancel() }
    }

    private func listRecent() -> AsyncThrowingStream<BrowserListing, Error> {
        recentTask?.cancel()
        reachability?.cancel()
        stopRecentObservation()
        recentCards = nil
        let store = resumeStore, positions = self.positions
        let candidates = recent().map { RecentCandidate(entry: $0, token: store?.resumeState(for: $0)?.cardToken) }
        let changes = candidates.isEmpty || positions == nil ? nil : store?.resumeChanges()
        let reachability = RecentPass(candidates.map { candidate in
            let entry = candidate.entry
            return RecentAvailability.Request(path: entry.path, needsPDFRevision: entry.kind == .pdf)
        })
        self.reachability = reachability
        if let store, let positions, changes != nil {
            observeRecentProgress(candidates, pass: reachability, store: store, positions: positions)
        }
        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task(priority: .utility) { @MainActor [weak self] in
                defer {
                    if self?.reachability === reachability { self?.stopRecentObservation() }
                    continuation.finish()
                }
                guard !Task.isCancelled, self?.reachability === reachability else { return }
                self?.publishRecent(candidates, to: continuation)
                let answers = await reachability.answers
                guard !Task.isCancelled, self?.reachability === reachability else { return }
                if candidates.contains(where: { answers[$0.entry.path]?.isAvailable != true }) {
                    self?.publishRecent(candidates, answers: answers, to: continuation)
                }
                guard let store, let positions, let changes else { return }
                let reader = UUID()
                var events = changes.makeAsyncIterator()
                var updates: [String: ResumeUpdate] = [:]
                repeat {
                    for candidate in candidates {
                        guard !Task.isCancelled, self?.reachability === reachability else { return }
                        let path = candidate.entry.path
                        let observedPDF = self?.observedPDFRevisions[path]
                        guard answers[path]?.isAvailable == true || observedPDF != nil,
                              let state = candidate.state(in: store),
                              state.entry.gallery == nil else {
                            updates[path] = nil
                            continue
                        }
                        guard updates[path]?.matches(state, historyEpoch: positions.fileViews.currentEpoch) != true else { continue }
                        let entry = state.entry
                        if entry.kind == .pdf {
                            let probedPDF: PDFPageCoverage.Revision? = if case .available(let revision)? = answers[path] { revision } else { nil }
                            let coverage = (observedPDF ?? probedPDF).flatMap {
                                positions.pdfPageCoverage(for: entry.url, revision: $0)
                            }
                            updates[path] = ResumeUpdate(version: state.version, summary: .pdf(entry, coverage: coverage))
                        } else if let result = await ResumeSummary.photos(state, history: positions.fileViews, reader: reader) {
                            updates[path] = ResumeUpdate(version: state.version, summary: result.summary, historyEpoch: result.epoch)
                        } else {
                            updates[path] = ResumeUpdate(version: state.version, summary: ResumeSummary(entry),
                                                         historyEpoch: positions.fileViews.currentEpoch)
                        }
                    }
                    guard !Task.isCancelled, self?.reachability === reachability else { return }
                    self?.publishRecent(candidates, answers: answers, updates: updates, to: continuation)
                } while await events.next() != nil
            }
            recentTask = task
            continuation.onTermination = { reason in
                if case .cancelled = reason { task.cancel(); reachability.cancel() }
            }
        }
    }

    private func observeRecentProgress(_ candidates: [RecentCandidate], pass: RecentPass,
                                       store: RecentStore, positions: FolderPositions) {
        let photoPaths = Set(candidates.lazy.filter { $0.entry.kind != .pdf && $0.entry.gallery == nil }.map(\.entry.path))
        let pdfPaths = Set(candidates.lazy.filter { $0.entry.kind == .pdf }.map(\.entry.path))
        let center = NotificationCenter.default
        if !photoPaths.isEmpty {
            recentObservers.append(center.addObserver(forName: FileViewHistory.didChange,
                object: positions.fileViews, queue: .main) { [weak self, weak store] note in
                    let paths: Set<String>
                    if note.userInfo?["invalidated"] as? Bool == true || note.userInfo?["repaired"] as? Bool == true ||
                        note.userInfo?["pathMove"] != nil || note.userInfo?["pathMovesCoalesced"] as? Bool == true {
                        paths = photoPaths
                    } else {
                        let dates = note.userInfo?["dates"] as? [URL: Date] ?? [:]
                        paths = Set(dates.keys.lazy.filter { $0.isFileURL && PhotoProgress.includes($0) }
                            .map { $0.deletingLastPathComponent().standardizedFileURL.path }).intersection(photoPaths)
                    }
                    MainActor.assumeIsolated {
                        if self?.reachability === pass, !paths.isEmpty { store?.invalidateResumeCoverage(paths: paths) }
                    }
                })
        }
        if !pdfPaths.isEmpty {
            recentObservers.append(center.addObserver(forName: FolderPositions.pdfPageCoverageDidChange,
                object: positions, queue: .main) { [weak self, weak store] note in
                    guard let path = note.userInfo?["path"] as? String, pdfPaths.contains(path),
                          let revision = note.userInfo?["revision"] as? PDFPageCoverage.Revision else { return }
                    MainActor.assumeIsolated {
                        guard let self, self.reachability === pass else { return }
                        self.observedPDFRevisions[path] = revision
                        store?.invalidateResumeCoverage(paths: [path], pdf: true)
                    }
                })
        }
    }

    private func stopRecentObservation() {
        for observer in recentObservers { NotificationCenter.default.removeObserver(observer) }
        recentObservers = []
        observedPDFRevisions = [:]
    }

    private func publishRecent(_ candidates: [RecentCandidate], answers: [String: RecentAvailability.Outcome]? = nil,
                               updates: [String: ResumeUpdate] = [:],
                               to continuation: AsyncThrowingStream<BrowserListing, Error>.Continuation) {
        let active = candidates.compactMap { candidate -> (entry: RecentEntry, state: RecentStore.ResumeState?, opened: Date)? in
            guard let resumeStore else { return (candidate.entry, nil, candidate.entry.opened) }
            guard let state = candidate.state(in: resumeStore) else { return nil }
            return (state.entry, state, candidate.entry.opened)
        }
        let entries = active.map(\.entry)
        let gone = Set(entries.lazy.filter { answers?[$0.path] == .missing && self.observedPDFRevisions[$0.path] == nil }.map(\.path))
        var cards = HomeCollections.recentEntries(entries, dimmed: gone, now: Date())
        var summaries: [String: ResumeSummary] = [:]
        for i in entries.indices {
            cards[i].date = active[i].opened
            let entry = entries[i]
            guard entry.gallery == nil else { continue }
            let summary: ResumeSummary
            if let state = active[i].state, let update = updates[entry.path], resumeStore?.isCurrent(state) == true,
               update.matches(state, historyEpoch: positions?.fileViews.currentEpoch) {
                summary = update.summary
            } else {
                let unconfirmed = answers.map { $0[entry.path]?.isAvailable != true } ?? false
                summary = ResumeSummary(entry, stale: unconfirmed && observedPDFRevisions[entry.path] == nil)
            }
            summaries[cards[i].id] = summary
            FolderCardFacts.applyResume(summary, to: &cards[i])
        }
        let nextRecent = Dictionary(zip(cards.map(\.id), entries), uniquingKeysWith: { first, _ in first })
        let changedCovers = Set(nextRecent.compactMap { id, entry -> String? in
            guard let before = shownRecent[id], entry.kind != .pdf, before.file != entry.file else { return nil }
            return id
        })
        shownRecent = nextRecent
        refreshRecentCovers(changedCovers)
        let changed = resumeSummaries != summaries
        resumeSummaries = summaries
        if cards != recentCards {
            recentCards = cards
            continuation.yield(BrowserListing(entries: cards, complete: true))
        }
        if changed { onResumeSummaryChanged?() }
    }

    func resumeSummary(for entryID: String) -> ResumeSummary? { resumeSummaries[entryID] }

    /// The Recent view was hidden, left or closed. A later visit gets a fresh pass.
    func stopRecent() {
        if reachability != nil { stopPictures() }
        recentTask?.cancel()
        recentTask = nil
        recentCards = nil
        reachability?.cancel()
        reachability = nil
        stopRecentObservation()
        shownRecent = [:]
        if !resumeSummaries.isEmpty {
            resumeSummaries = [:]
            onResumeSummaryChanged?()
        }
    }

    /// Home left Recent or Sessions: no more covers or mosaics for it.
    func stopPictures() {
        pictureTask?.cancel()
        pictureTask = nil
        startedPictures = []
        pendingPictures = []
        requestedPictures = []
    }

    func sort(for id: String) -> BrowserSort {
        sorts[id] ?? (id == Self.libraryID ? BrowserSort(key: .name, ascending: true) : BrowserSort(key: .date, ascending: false))
    }
    func setSort(_ sort: BrowserSort, for id: String) { sorts[id] = sort }

    // MARK: Pictures

    /// The cards' pictures, in the order asked (those in view first): a recent folder's last photo, a session's first
    /// four photos two by two. An unreachable share is never read.
    func wantImages(_ ids: [String], width: CGFloat) {
        requestedPictures = ids
        requestPictures(ids, width: width)
    }

    /// HomeScreenKit keeps the image and deduplicates requests by card ID. Refresh the existing image's slot
    /// when its photo changes, ahead of the requested margin, on the same one-at-a-time cover worker.
    private func refreshRecentCovers(_ changed: Set<String>) {
        guard !changed.isEmpty, let view = sourceTarget, view.location == .source(HomeCollections.recent),
              !view.isSourceHidden else { return }
        let live = Set(view.liveIDs)
        for id in changed.intersection(live) { view.setImage(nil, for: id) }
        let visible = view.visibleIDs, visibleSet = Set(visible)
        let order = visible + requestedPictures.filter { !visibleSet.contains($0) }
        let refresh = Set(order.filter { changed.contains($0) && live.contains($0) && shownRecent[$0]?.file != nil })
        guard !refresh.isEmpty else { return }
        startedPictures.subtract(refresh)
        let pending = refresh.union(pendingPictures)
        requestPictures(order.filter { pending.contains($0) && live.contains($0) }, width: view.slotWidth)
    }

    private func requestPictures(_ ids: [String], width: CGFloat) {
        let scale = sourceTarget?.window?.backingScaleFactor ?? 2
        let pass = PicturePass(width: width, scale: scale, layout: coverLayout)
        // The same ask again with a margin added (the browser sends the view first, its margin a moment later): the
        // pass running goes on with the covers in progress, and takes the new ones after them.
        if let running = pictureTask, !running.isCancelled, pass == currentPass {
            pendingPictures = ids.filter { !startedPictures.contains($0) }
            return
        }
        pictureTask?.cancel()
        currentPass = pass
        startedPictures = []
        pendingPictures = ids
        let thumbnails = self.thumbnails
        let reachability = self.reachability
        let wanted = ids
        pictureTask = Task { @MainActor [weak self] in
            // Recent's covers wait for its reachability check (a second at most): a gone share is never read.
            let gone = wanted.contains { $0.hasPrefix("recent:") } ? await reachability?.unreachable ?? [] : []
            while let self, !Task.isCancelled, !self.pendingPictures.isEmpty {
                let id = self.pendingPictures.removeFirst()
                guard self.startedPictures.insert(id).inserted else { continue }
                await self.makePicture(id, pass: pass, gone: gone, thumbnails: thumbnails)
            }
            guard let self, !Task.isCancelled else { return }
            // Done: a later ask starts afresh (Home may have dropped the pictures meanwhile).
            self.pictureTask = nil
            self.startedPictures = []
        }
    }

    /// The width, screen scale and layout the covers in progress are made for.
    private struct PicturePass: Equatable {
        var width: CGFloat
        var scale: CGFloat
        var layout: HomeMosaic.Layout
    }

    private func makePicture(_ id: String, pass: PicturePass, gone: Set<String>, thumbnails: ThumbnailStore) async {
        let maxPixel = Int((pass.width * pass.scale).rounded())
        let cellPixels = pass.layout.cellPixels(width: pass.width, scale: pass.scale)
        if let url = library[id]?.files.first {
            let image = await thumbnails.cover(url, maxPixel: maxPixel)
            guard !Task.isCancelled, library[id]?.files.first == url else { return }
            sourceTarget?.setImage(image, for: id)
        } else if let e = shownRecent[id] {
            guard !gone.contains(e.path) else { return }
            if FolderShell67.enabled, e.kind == .folder,
               let cover = await FolderArtwork.shared.resolve(e.url, store: thumbnails) {
                guard !Task.isCancelled, shownRecent[id]?.path == e.path else { return }
                sourceTarget?.setImage(cover, for: id)
                return
            }
            guard let file = e.coverURL else { return }
            let image = await thumbnails.cover(file, maxPixel: maxPixel)
            guard !Task.isCancelled, shownRecent[id]?.coverURL == file else { return }
            if let image { sourceTarget?.setImage(image, for: id) }
        } else if let s = shownSessions[id] {
            let files = s.snapshot.windows.flatMap(\.tabs).compactMap { tab -> URL? in
                if case .file(let path, _) = tab, path.hasPrefix("/") { return URL(fileURLWithPath: path, isDirectory: false) }
                return nil
            }.prefix(4)
            var pictures: [CGImage] = []
            for url in files {
                if let image = await thumbnails.cover(url, maxPixel: cellPixels) { pictures.append(image) }
            }
            guard !Task.isCancelled else { return }
            let (width, scale, layout) = (pass.width, pass.scale, pass.layout)
            // Drawn off the main thread.
            let made = await Task.detached(priority: .utility) { [pictures] in
                HomeMosaic.make(pictures, size: CGSize(width: width, height: width), layout: layout, scale: scale)
            }.value
            guard !Task.isCancelled else { return }
            if let mosaic = made { sourceTarget?.setImage(mosaic, for: id) }
        }
    }

    // MARK: Clicks and menus

    func recentFolder(for entry: BrowserEntry) -> URL? {
        guard let recent = shownRecent[entry.id], recent.kind == .folder, recent.gallery == nil else { return nil }
        return URL(fileURLWithPath: recent.path, isDirectory: true)
    }

    func menu(for entry: BrowserEntry) -> [HomeMenuItem] {
        if library[entry.id] != nil { return [HomeMenuItem(id: "set-on-disk", title: "Go to Set on Disk")] }
        switch HomeCollections.target(entry.id) {
        case .recent:
            let standard = HomeCollections.recentMenu()
            guard showsFirstUnseen(for: entry.id) else { return standard }
            return [HomeMenuItem(id: "first-unseen", title: "Continue from First Unviewed Photo")] + standard
        case .session: return HomeCollections.sessionMenu(isLast: entry.leads)
        case nil: return []
        }
    }

    private func showsFirstUnseen(for id: String) -> Bool {
        guard onRecentFirstUnseen != nil, let entry = shownRecent[id], entry.gallery == nil,
              entry.kind != .pdf else { return false }
        return true
    }

    func open(_ entry: BrowserEntry, how: HomeClick) {
        if let group = library[entry.id] {
            libraryOpen?(entry, group)
            return
        }
        if let e = shownRecent[entry.id] {
            switch how {
            case .open: onRecent?(e, .open)
            case .openNewTab: onRecent?(e, .openNewTab)
            case .openNewWindow: onRecent?(e, .openNewWindow)
            }
        } else if let s = shownSessions[entry.id] {
            onSession?(s, .open)
        }
    }

    func perform(_ item: String, on entry: BrowserEntry) {
        if item == "set-on-disk", let url = library[entry.id]?.files.first {
            showSetOnDisk?(url)
            return
        }
        if let e = shownRecent[entry.id] {
            if item == "first-unseen", showsFirstUnseen(for: entry.id) {
                onRecentFirstUnseen?(e)
                return
            }
            let action: HomeCardAction? = switch item {
            case "tab": .openNewTab
            case "window": .openNewWindow
            case "finder": .showInFinder
            case "copy": .copyPath
            case "remove": .remove
            default: nil
            }
            if let action { onRecent?(e, action) }
        } else if let s = shownSessions[entry.id] {
            let action: SessionCardAction? = switch item {
            case "open": .open
            case "rename": .rename
            case "replace": .replaceWithCurrent
            case "delete": .delete
            default: nil
            }
            if let action { onSession?(s, action) }
        }
    }
}
