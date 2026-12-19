import AppKit
import LoupeCore

extension WindowRegistry {
    func showLogicalOverview(_ owner: ViewerWindowController) {
        guard !isQuitting, hasViewer(owner), let sessions = owner.missionSessions,
              let window = owner.window, window.contentView != nil,
              (window.tabGroup?.selectedWindow ?? window) === window else { return }
        if let active = tabOverview(in: window) {
            active.requestAnimatedCancel()
            return
        }
        dismissTabOverview(restoreFocus: true)
        let controller = overview ?? TabOverviewController()
        overview = controller
        overviewOwner = owner
        onTabOverviewVisibilityChange?(owner, true)
        guard overviewOwner === owner, owner.missionSessions === sessions,
              (window.tabGroup?.selectedWindow ?? window) === window else {
            if overviewOwner === owner { dismissTabOverview(restoreFocus: true) }
            return
        }

        observeOverviewThumbnails(for: controller, in: owner.session.thumbnails)
        controller.present(in: window, cards: logicalOverviewCards(owner, sessions), current: sessions.selected,
                           requestPreview: { [weak self, weak owner, weak sessions] card, side in
            guard let self, let owner, let sessions, owner.missionSessions === sessions else { return .init() }
            return await logicalOverviewPictures(for: card, maxPixel: side, owner: owner, sessions: sessions)
        }, isPreviewSourceCurrent: { [weak self, weak owner, weak sessions] card in
            guard let self, let owner, let sessions,
                  let live = liveLogicalOverviewCard(card.id, owner: owner, sessions: sessions) else { return false }
            return live.preview == card.preview
        }, onChoose: { [weak self, weak owner, weak sessions] id in
            guard let self, let owner, let sessions,
                  liveLogicalOverviewCard(id, owner: owner, sessions: sessions) != nil else { return }
            dismissTabOverview(restoreFocus: id == sessions.selected)
            owner.missionSelect(id)
        }, onCancel: { [weak self] in
            self?.dismissTabOverview(restoreFocus: true)
        }, onClose: { [weak self, weak owner, weak sessions] id in
            guard let self, let owner, let sessions, owner.missionSessions === sessions,
                  canCloseLogicalOverviewTab(id, owner: owner) else { return }
            if id == sessions.selected { dismissTabOverview(restoreFocus: false) }
            owner.missionClose(id)
            refreshLogicalOverview(owner)
        }, onTogglePin: { [weak self, weak owner, weak sessions] id in
            guard let self, let owner, let sessions,
                  liveLogicalOverviewCard(id, owner: owner, sessions: sessions) != nil else { return }
            sessions.pin(id)
            owner.refreshMissionTabs()
            refreshLogicalOverview(owner)
        }, onMove: { [weak self, weak owner, weak sessions] id, gap, order in
            guard let self, let owner, let sessions, ownsLogicalOverview(owner, sessions: sessions),
                  order == sessions.tabs.map(\.id), sessions.move(id, to: gap) else { return false }
            owner.refreshMissionTabs()
            refreshLogicalOverview(owner)
            return true
        }, protectsPinnedTabs: true)
        if let group = window.tabGroup {
            overviewGroupObservers = [
                group.observe(\.windows) { [weak self] _, _ in
                    MainActor.assumeIsolated { self?.scheduleTabOverviewRefresh() }
                },
                group.observe(\.selectedWindow) { [weak self] _, _ in
                    MainActor.assumeIsolated { self?.scheduleTabOverviewRefresh() }
                },
            ]
        }
    }

    func refreshLogicalOverview(_ owner: ViewerWindowController) {
        guard let sessions = owner.missionSessions, ownsLogicalOverview(owner, sessions: sessions) else { return }
        overview?.update(cards: logicalOverviewCards(owner, sessions), current: sessions.selected)
    }

    func canCloseLogicalOverviewTab(_ id: Int, owner: ViewerWindowController) -> Bool {
        guard let sessions = owner.missionSessions, ownsLogicalOverview(owner, sessions: sessions),
              let window = owner.window, window.attachedSheet == nil, NSApp.modalWindow == nil,
              (window.firstResponder as? NSTextView)?.hasMarkedText() != true,
              sessions.tabs.count > 1 else { return false }
        return sessions.tabs.contains { $0.id == id && !$0.pinned }
    }

    private func ownsLogicalOverview(_ owner: ViewerWindowController, sessions: MissionTabSessions) -> Bool {
        guard overviewOwner === owner, owner.missionSessions === sessions, hasViewer(owner),
              let window = owner.window, !window.isMiniaturized else { return false }
        return overview?.stillOwnsGroup(of: window) == true
    }

    private func logicalOverviewCards(_ owner: ViewerWindowController,
                                      _ sessions: MissionTabSessions) -> [TabOverviewCard] {
        sessions.tabs.enumerated().map { index, tab in
            logicalOverviewCard(tab, number: index + 1, owner: owner, selected: sessions.selected)
        }
    }

    private func liveLogicalOverviewCard(_ id: Int, owner: ViewerWindowController,
                                         sessions: MissionTabSessions) -> TabOverviewCard? {
        guard ownsLogicalOverview(owner, sessions: sessions),
              let index = sessions.tabs.firstIndex(where: { $0.id == id }) else { return nil }
        return logicalOverviewCard(sessions.tabs[index], number: index + 1, owner: owner, selected: sessions.selected)
    }

    private func logicalOverviewCard(_ tab: MissionTabSessions.Tab, number: Int,
                                     owner: ViewerWindowController, selected: Int) -> TabOverviewCard {
        if tab.id == selected {
            let card = tabOverviewCard(for: owner, rank: activityRank(owner), number: number, pinned: tab.pinned)
            return TabOverviewCard(id: tab.id, number: number, name: card.name, folder: card.folder,
                                   kind: card.kind, rank: card.rank, preview: card.preview, pinned: tab.pinned)
        }

        let kind: TabOverviewCard.Kind
        let name: String
        let folder: String
        let preview: TabOverviewCard.Preview
        if let url = tab.viewer {
            name = ArchivePath.shortName(url)
            folder = (ArchivePath.split(url)?.archive ?? url.deletingLastPathComponent()).path
            if PDFFile.matches(url) {
                kind = .pdf
                preview = .pdfCover(url, savedView: tab.view)
            } else {
                kind = PlaybackMedia.candidate(url) == .video ? .video : .photo
                preview = .files([url], applyingOrientation: owner.session.appliesOrientation, revisions: [nil])
            }
        } else if tab.start {
            kind = .home
            name = tab.title
            folder = ""
            preview = .none
        } else {
            kind = .fileView
            name = tab.title.isEmpty ? tab.folder.path : tab.title
            folder = tab.folder.path
            preview = tab.surface == nil && FolderShell67.enabled ? .folderArtwork(tab.folder) : .none
        }
        return TabOverviewCard(id: tab.id, number: number, name: name, folder: folder,
                               kind: kind, rank: 0, preview: preview, pinned: tab.pinned)
    }

    private func logicalOverviewPictures(for card: TabOverviewCard, maxPixel: Int, owner: ViewerWindowController,
                                         sessions: MissionTabSessions) async -> TabOverviewPreviewResult {
        guard !Task.isCancelled,
              liveLogicalOverviewCard(card.id, owner: owner, sessions: sessions)?.preview == card.preview else {
            return .init()
        }
        switch card.preview {
        case .folderArtwork(let folder):
            let saved = sessions.tabs.first { $0.id == card.id }?.preview
            let image = FolderArtwork.shared.image(folder) ?? saved
            let resolved: CGImage?
            if let image { resolved = image }
            else { resolved = await FolderArtwork.shared.resolve(folder, store: owner.session.thumbnails) }
            guard !Task.isCancelled, let resolved,
                  liveLogicalOverviewCard(card.id, owner: owner, sessions: sessions)?.preview == card.preview else { return .init() }
            return .init(images: [await TabOverviewModel.resizedPreview(resolved, maxPixel: maxPixel)])
        case .liveGrid, .pdfPage:
            let nativeCard = tabOverviewCard(for: owner, rank: card.rank, number: card.number, pinned: card.pinned)
            return await tabOverviewPictures(for: nativeCard, maxPixel: maxPixel, owner: nativeCard.id)
        case .none:
            return .init()
        default:
            guard overviewThumbnailSubscriptionReady, let epoch = overviewThumbnailEpoch else { return .init() }
            return await Self.tabOverviewThumbnails(for: card.preview, maxPixel: maxPixel,
                                                     store: owner.session.thumbnails, epoch: epoch)
        }
    }
}
