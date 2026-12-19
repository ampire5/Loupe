import AppKit
import HomeScreenKit

typealias MissionTabStrip = HomeScreenKit.MissionTabStrip
typealias MissionTabMount = HomeScreenKit.MissionTabMount

@MainActor private final class LoupeTabHost: MissionTabHost {
    weak var owner: ViewerWindowController?
    weak var registry: WindowRegistry?

    var window: NSWindow? { owner?.window }
    var dragDomain: AnyObject? { owner == nil ? nil : registry }
    var tabs: [MissionTabStrip.Tab] {
        guard let owner, let registry else { return [] }
        if let sessions = owner.missionSessions {
            return sessions.tabs.map { tab in
                let live = tab.id == sessions.selected
                let folder = tab.viewer == nil && !tab.start && tab.surface == nil
                let artwork = folder ? FolderArtwork.shared.tabImage(tab.folder) : nil
                return MissionTabStrip.Tab(id: tab.id, title: tab.title, subtitle: tab.viewer == nil ? "" : tab.folder.lastPathComponent,
                    symbol: tab.viewer == nil ? "folder" : "photo", picture: artwork ?? (live ? owner.missionTabImage ?? tab.preview : tab.preview),
                    isSelected: live, isPinned: tab.pinned)
            }
        }
        return registry.missionTabs(for: owner)
    }

    func scheduleTabRefresh() { registry?.scheduleMissionTabRefresh() }
    func newTab() {
        guard let owner else { return }
        registry?.newTab(beside: owner)
    }

    func showTabOverview() {
        if let owner, owner.missionSessions != nil { owner.missionOverview(); return }
        guard let window else { return }
        registry?.showTabOverview(in: window)
    }

    func selectTab(_ id: Int) {
        guard let owner else { return }
        if owner.missionSessions != nil { owner.missionSelect(id); return }
        registry?.selectMissionTab(id, beside: owner)
    }

    func toggleTabPin(_ id: Int) {
        guard let owner else { return }
        if let sessions = owner.missionSessions { sessions.pin(id); owner.refreshMissionTabs(); return }
        registry?.toggleMissionTabPin(id, beside: owner)
    }

    func closeTab(_ id: Int) {
        guard let owner else { return }
        if owner.missionSessions != nil { owner.missionClose(id); return }
        registry?.closeMissionTab(id, beside: owner)
    }

    func moveTab(_ id: Int, from source: any MissionTabHost, gap: Int) -> Bool {
        guard let registry, let owner, let source = source as? LoupeTabHost,
              source.registry === registry, let from = source.owner else { return false }
        if let sessions = owner.missionSessions {
            if from !== owner { return registry.transferMission(id, from: from, to: owner, gap: gap) }
            guard sessions.move(id, to: gap) else { return false }
            owner.refreshMissionTabs()
            return true
        }
        return registry.moveMissionTab(id, from: from, to: owner, gap: gap)
    }

    func detachTab(_ id: Int, at point: NSPoint) {
        guard let owner else { return }
        if owner.missionSessions != nil {
            registry?.detachLogicalTab(id, from: owner, at: point)
            return
        }
        registry?.detachMissionTab(id, beside: owner, at: point)
    }

    func acceptsTabWindow(_ window: NSWindow) -> Bool { window.windowController is ViewerWindowController }
}

/// A separate native title row keeps the tabs above the toolbar and the window
/// controls beside them. AppKit owns fullscreen movement of both rows.
@MainActor private final class MissionExpandedTitleRow: NSTitlebarAccessoryViewController {
    private weak var ownerWindow: NSWindow?
    private var originalStyle: NSWindow.ToolbarStyle = .unified
    private var height = MissionTabStrip.height

    override func loadView() { view = NSView() }

    func install(in window: NSWindow) {
        guard ownerWindow !== window else { return }
        ownerWindow = window
        originalStyle = window.toolbarStyle
        window.toolbarStyle = .expanded
        layoutAttribute = .trailing
        updateGeometry()
        window.addTitlebarAccessoryViewController(self)
        for notification in [NSWindow.didResizeNotification, NSWindow.didEnterFullScreenNotification,
                             NSWindow.didExitFullScreenNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(windowGeometryChanged),
                                                   name: notification, object: window)
        }
    }

    func resize(_ height: CGFloat) {
        self.height = height
        updateGeometry()
    }

    @objc private func windowGeometryChanged(_ notification: Notification) { updateGeometry() }

    private func updateGeometry() {
        guard let window = ownerWindow else { return }
        // Measured expanded title row on macOS 27: traffic lights end at 69 pt;
        // leave their normal 9 pt edge inset on the other side as well.
        let width = max(0, window.frame.width - 78)
        let size = NSSize(width: width, height: height)
        if view.frame.size != size { view.setFrameSize(size) }
        WindowToolbarController.setExpandedTitleRowHeight(height, in: window)
    }

    func uninstall() {
        guard let window = ownerWindow else { return }
        ownerWindow = nil
        NotificationCenter.default.removeObserver(self)
        removeFromParent()
        // -1 restores AppKit's automatic titlebar height, including subsequent
        // fullscreen changes. A height of zero places the traffic lights too high.
        WindowToolbarController.setExpandedTitleRowHeight(-1, in: window)
        window.toolbarStyle = originalStyle
    }
}

/// Keep AppKit's accessory attached across transitions. Only the strip changes parent.
@MainActor final class MissionWindowTabs {
    private final class ViewerMount: NSView {
        override var intrinsicContentSize: NSSize {
            NSSize(width: NSView.noIntrinsicMetric, height: MissionTabStrip.height)
        }
    }

    private let host = LoupeTabHost()
    private(set) var strip: MissionTabStrip?
    private var accessory: NSTitlebarAccessoryViewController?
    private var expandedTitleRow: MissionExpandedTitleRow?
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
        for item in window.titlebarAccessoryViewControllers where item.layoutAttribute == .bottom
                && item !== accessory && !item.isHidden {
            item.isHidden = true
        }
        let viewer = !showingBrowser && (owner.missionSessions?.tabs.count ?? window.tabGroup?.windows.count ?? 1) > 1
        let expanded = WindowToolbarController.supportsExpandedTitleRow(in: window)
            && (viewer || (showingBrowser && nativeBrowserToolbar))
        if !expanded, let expandedTitleRow {
            expandedTitleRow.uninstall()
            self.expandedTitleRow = nil
        }
        if !viewer || expanded, let accessory {
            if !accessory.isHidden { accessory.isHidden = true }
            if accessory.fullScreenMinHeight != 0 { accessory.fullScreenMinHeight = 0 }
        }
        browser?.isHidden = !showingBrowser || expanded
        browser?.reserve(showingBrowser && !expanded ? MissionTabStrip.height : 0)
        guard viewer || showingBrowser else {
            strip?.isHidden = true
            return
        }
        let destination: NSView
        if expanded {
            if expandedTitleRow == nil {
                let row = MissionExpandedTitleRow()
                expandedTitleRow = row
                row.install(in: window)
            }
            guard let expandedTitleRow else { return }
            destination = expandedTitleRow.view
        } else if viewer {
            if accessory == nil {
                let item = NSTitlebarAccessoryViewController()
                item.layoutAttribute = .bottom
                item.view = ViewerMount(frame: NSRect(x: 0, y: 0, width: window.frame.width, height: MissionTabStrip.height))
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
        if bar.superview !== destination {
            bar.removeFromSuperview()
            bar.frame = destination.bounds
            destination.addSubview(bar)
        }
        bar.isHidden = false
        if viewer, !expanded, let accessory {
            if accessory.isHidden { accessory.isHidden = false }
            // AppKit may reset the accessory to the standard titlebar row on insertion.
            if destination.frame.height != MissionTabStrip.height { resize(MissionTabStrip.height) }
        }
        if registry != nil { bar.refresh(host: host) }
    }

    private func resize(_ height: CGFloat) {
        if let expandedTitleRow { expandedTitleRow.resize(height); return }
        browser?.reserve(height)
        guard let accessory else { return }
        let view = accessory.view
        view.invalidateIntrinsicContentSize()
        view.setFrameSize(NSSize(width: view.frame.width, height: height))
        if accessory.fullScreenMinHeight > 0 { accessory.fullScreenMinHeight = height }
    }
}
