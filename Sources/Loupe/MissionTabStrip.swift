import AppKit
import HomeScreenKit

typealias MissionTabStrip = HomeScreenKit.MissionTabStrip
typealias MissionTabMount = HomeScreenKit.MissionTabMount

@MainActor private final class LoupeTabHost: MissionTabHost {
    weak var owner: ViewerWindowController?
    weak var registry: WindowRegistry?

    private var artworkTask: Task<Void, Never>?
    private var pendingFolders: [URL] = []
    private var pendingSize = CGSize.zero

    deinit { artworkTask?.cancel() }

    // The strip defers host reads during a drag. Recompose resident samples once
    // at the committed size, keeping the previous raster on screen meanwhile.
    private func updateArtwork(_ folders: [URL], size: CGSize) {
        guard folders != pendingFolders || size != pendingSize else { return }
        artworkTask?.cancel()
        pendingFolders = folders
        pendingSize = size
        guard !folders.isEmpty else { return }
        artworkTask = Task(priority: .utility) { [weak self] in
            var changed = false
            for folder in folders {
                guard !Task.isCancelled, self != nil else { return }
                if await FolderArtwork.shared.composeCachedTab(folder, size: size) != nil { changed = true }
            }
            guard !Task.isCancelled, let self else { return }
            pendingFolders = []
            artworkTask = nil
            if changed { scheduleTabRefresh() }
        }
    }

    var window: NSWindow? { owner?.window }
    var dragDomain: AnyObject? { owner == nil ? nil : registry }
    var tabs: [MissionTabStrip.Tab] {
        guard let owner, let sessions = owner.missionSessions else { return [] }
        let size = FolderArtwork.tabSize
        var stale: [URL] = []
        var seen = Set<URL>()
        let tabs = sessions.tabs.map { tab in
            let live = tab.id == sessions.selected
            let folder = tab.viewer == nil && !tab.start && tab.surface == nil && tab.gallery == nil
            let artwork = folder ? FolderArtwork.shared.tabImage(tab.folder) : nil
            if folder, FolderShell67.enabled, size.height > MissionTabStrip.cardHeightRange.lowerBound * 2,
               seen.insert(tab.folder).inserted, FolderArtwork.shared.needsTabLayout(tab.folder, size: size) {
                stale.append(tab.folder)
            }
            let photo: MissionTabStrip.PhotoContext?
            if let url = tab.stripPhoto {
                photo = live ? owner.missionPhotoContext(for: url) : .init()
            } else { photo = nil }
            let subtitle = tab.viewer != nil && photo == nil ? tab.folder.lastPathComponent : ""
            let folderPath: String?
            if folder { folderPath = tab.folder.path }
            else if let file = tab.stripPhoto, file.isFileURL { folderPath = file.deletingLastPathComponent().path }
            else { folderPath = nil }
            let current = live ? owner.missionDisplayImage(for: tab.stripPhoto) : nil
            return MissionTabStrip.Tab(id: tab.id, title: tab.stripTitle, subtitle: subtitle,
                symbol: tab.gallery != nil ? "photo.on.rectangle" : (tab.viewer == nil ? "folder" : "photo"),
                picture: artwork ?? current ?? tab.preview,
                isSelected: live, isPinned: tab.pinned, photoContext: photo, folderPath: folderPath)
        }
        updateArtwork(stale, size: size)
        return tabs
    }

    func scheduleTabRefresh() { registry?.scheduleMissionTabRefresh() }
    func newTab() {
        guard let owner else { return }
        registry?.newTab(beside: owner)
    }

    func showTabOverview() { owner?.missionOverview() }
    func selectTab(_ id: Int) { owner?.missionSelect(id) }

    func toggleTabPin(_ id: Int) {
        guard let owner, let sessions = owner.missionSessions else { return }
        sessions.pin(id)
        owner.refreshMissionTabs()
    }

    func closeTab(_ id: Int) { owner?.missionClose(id) }

    func moveTab(_ id: Int, from source: any MissionTabHost, gap: Int) -> Bool {
        guard let registry, let owner, let sessions = owner.missionSessions, let source = source as? LoupeTabHost,
              source.registry === registry, let from = source.owner else { return false }
        if from !== owner { return registry.transferMission(id, from: from, to: owner, gap: gap) }
        guard sessions.move(id, to: gap) else { return false }
        owner.refreshMissionTabs()
        return true
    }

    func detachTab(_ id: Int, at point: NSPoint) {
        guard let owner else { return }
        registry?.detachLogicalTab(id, from: owner, at: point)
    }

    func acceptsTabWindow(_ window: NSWindow) -> Bool { window.windowController is ViewerWindowController }
}

/// Keep AppKit's accessory attached across transitions. Only the strip changes parent.
@MainActor final class MissionWindowTabs {
    private final class TabMount: NSView {
        var reservedHeight = MissionTabStrip.height
        override var intrinsicContentSize: NSSize {
            NSSize(width: NSView.noIntrinsicMetric, height: reservedHeight)
        }
    }

    private let host = LoupeTabHost()
    private(set) var strip: MissionTabStrip?
    private var accessory: NSTitlebarAccessoryViewController?
    private weak var browser: MissionTabMount?
    private var updating = false

    func update(window: NSWindow, browser: MissionTabMount?, showingBrowser: Bool, nativeBrowserToolbar: Bool,
                registry: WindowRegistry?, owner: ViewerWindowController) {
        guard !updating else { return }
        updating = true
        defer { updating = false }
        host.owner = owner
        host.registry = registry
        self.browser = browser
        let viewer = !showingBrowser && !owner.autoPanHidesPanels && (owner.missionSessions?.tabs.count ?? 1) > 1
        let native = viewer || (showingBrowser && nativeBrowserToolbar)
        if !native, let accessory {
            if !accessory.isHidden { accessory.isHidden = true }
            if accessory.fullScreenMinHeight != 0 { accessory.fullScreenMinHeight = 0 }
        }
        browser?.isHidden = !showingBrowser || native
        let height = strip?.displayedHeight ?? MissionTabStrip.height
        browser?.reserve(showingBrowser && !native ? height : 0)
        guard viewer || showingBrowser else {
            strip?.isHidden = true
            return
        }
        let destination: NSView
        if native {
            if accessory == nil {
                let item = NSTitlebarAccessoryViewController()
                item.layoutAttribute = .bottom
                item.view = TabMount(frame: NSRect(x: 0, y: 0, width: window.frame.width, height: MissionTabStrip.height))
                item.view.autoresizingMask = [.width]
                accessory = item
                window.addTitlebarAccessoryViewController(item)
            }
            guard let accessory else { return }
            destination = accessory.view
        } else {
            guard let browser else { return }
            destination = browser
        }
        let bar: MissionTabStrip
        if let strip { bar = strip }
        else {
            bar = MissionTabStrip()
            strip = bar
            bar.autoresizingMask = [.width, .height]
            bar.onHeight = { [weak self] height in self?.resize(height) }
        }
        bar.showsCaptions = Settings.shared.config.showsTabCaptions
        // Keep the measured fullscreen frame budget during live resizing.
        bar.maximumResizeFrameRate = window.styleMask.contains(.fullScreen) ? 60 : nil
        if bar.superview !== destination {
            bar.removeFromSuperview()
            bar.frame = destination.bounds
            destination.addSubview(bar)
        }
        bar.isHidden = false
        if native, let accessory {
            if accessory.isHidden { accessory.isHidden = false }
            // AppKit may reset the accessory to the standard titlebar row on insertion.
            if destination.frame.height != bar.displayedHeight { resize(bar.displayedHeight) }
        }
        if registry != nil { bar.refresh(host: host) }
    }

    private func resize(_ height: CGFloat) {
        guard let accessory, strip?.superview === accessory.view else {
            browser?.reserve(height)
            return
        }
        let view = accessory.view
        if let mount = view as? TabMount { mount.reservedHeight = height }
        view.invalidateIntrinsicContentSize()
        view.setFrameSize(NSSize(width: view.frame.width, height: height))
        if accessory.fullScreenMinHeight > 0 { accessory.fullScreenMinHeight = height }
    }
}
