#if DEBUG
import AppKit
import HomeScreenKit
import LoupeCore
import WebKit

/// Folder-only experiment. No participation in the user's session or window registry.
@MainActor private final class LabDeck: MissionTabHost {
    weak var window: NSWindow?
    var onSwitch: ((Int) -> Void)?
    var closeObserver: NSObjectProtocol?
    var dragDomain: AnyObject? { nil }
    var tabs: [MissionTabStrip.Tab] {
        sessions.indices.map {
            MissionTabStrip.Tab(id: $0, title: sessions[$0].folder.lastPathComponent, subtitle: "",
                                symbol: "folder", picture: nil, isSelected: selected == $0, isPinned: false)
        }
    }
    func selectTab(_ id: Int) { onSwitch?(id) }
    // The lab has a fixed population. Do not mutate the window registry.
    func newTab() {}
    func closeTab(_ id: Int) {}
    func toggleTabPin(_ id: Int) {}
    func showTabOverview() {}
    func detachTab(_ id: Int, at point: NSPoint) {}
    func moveTab(_ id: Int, from source: any MissionTabHost, gap: Int) -> Bool { false }
    func acceptsTabWindow(_ window: NSWindow) -> Bool { false }
    func scheduleTabRefresh() { strip.refresh(host: self) }

    struct Session {
        var folder: URL
        var history: BrowserHistory
        var saved: SessionSnapshot.Browser?
        init(_ folder: URL) {
            self.folder = folder
            history = BrowserHistory(start: .folder(folder))
        }
    }
    var sessions: [Session]
    var policy: LabTabPool
    var slots: [Int: DirectFolderHost] = [:]
    var front: DirectFolderHost?
    var selected: Int?
    let strip = MissionTabStrip()

    init(_ folders: [URL], capacity: Int) {
        sessions = folders.map(Session.init)
        policy = LabTabPool(capacity: capacity)
    }

    func show(_ id: Int, in owner: ViewerWindowController, window: NSWindow) -> DirectFolderHost {
        if let old = front, let selected {
            let collection = old.webTab.collection
            if case .folder(let folder) = old.location { sessions[selected].folder = folder }
            sessions[selected].history = collection.history
            sessions[selected].history.remember(selection: old.webSelection, scroll: CGFloat(old.webTab.scrollOffset),
                                                 anchor: old.webAnchor)
            sessions[selected].saved = SessionSnapshot.Browser(
                selection: old.webSelection, anchor: old.webAnchor, style: nil,
                selectedItems: collection.selectionBookmark, filter: collection.filter,
                recursive: old.target.includesSubfolders)
            old.webTab.transition(to: .parked)
            old.sync()
            old.container.isHidden = true
        }
        let assignment = policy.select(id)
        let host = slots[assignment.slot] ?? owner.makeLabSlot(window)
        slots[assignment.slot] = host
        front = host
        selected = id
        let session = sessions[id]
        if !assignment.hit {
            // Replace the previous folder while the slot is still out of view.
            host.onChange = nil
            host.load(.folder(session.folder), selecting: session.saved?.selection,
                      anchor: session.saved?.anchor, restoring: session.saved)
            host.webTab.collection.history = session.history
            if let anchor = session.saved?.anchor {
                // Rebinding a hidden slot may install the cached list before
                // the page is visible. Keep the anchor until this list is live.
                host.onChange = { [weak host] in
                    guard let host, host.webTab.phase == .visible,
                          host.location == .folder(session.folder),
                          !host.webTab.collection.entries.isEmpty else { return }
                    host.onChange = nil
                    host.page.restoreLabAnchor(anchor)
                }
            }
        }
        host.container.isHidden = false
        host.webTab.transition(to: .visible)
        host.sync()
        host.onChange?()
        if strip.superview !== host.tabMount {
            strip.removeFromSuperview()
            host.tabMount.reserve(MissionTabStrip.height)
            host.tabMount.addSubview(strip)
            strip.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                strip.topAnchor.constraint(equalTo: host.tabMount.topAnchor),
                strip.bottomAnchor.constraint(equalTo: host.tabMount.bottomAnchor),
                strip.leadingAnchor.constraint(equalTo: host.tabMount.leadingAnchor),
                strip.trailingAnchor.constraint(equalTo: host.tabMount.trailingAnchor)
            ])
        }
        self.window = window
        strip.refresh(host: self)
        return host
    }

    func closeOthers() {
        guard let selected else { return }
        for id in sessions.indices where id != selected {
            if let slot = policy.close(id) { slots.removeValue(forKey: slot)?.stop() }
        }
        sessions.removeAll()
        strip.removeFromSuperview()
        front?.tabMount.reserve(0)
    }

    func stop() {
        for host in slots.values { host.stop() }
        slots.removeAll()
        front = nil
    }
}

extension WebFileBench {
    static func twenty(_ registry: WindowRegistry, root: URL, pooled: Bool) async throws {
        let folders = (0..<20).map { root.appendingPathComponent(String(format: "Roll %03d", $0), isDirectory: true) }
        let capacity = ProcessInfo.processInfo.environment["LOUPE_STRESS"] == "single" ? 1 : 3
        let deck = pooled ? LabDeck(folders, capacity: capacity) : nil
        var windows: [ViewerWindowController] = []
        defer {
            deck?.stop()
            registry.isQuitting = true
            registry.controllers.reversed().forEach { $0.window?.close() }
        }
        func make() throws -> ViewerWindowController {
            let viewer = try require(registry.makeController?())
            let window = try require(viewer.window)
            viewer.webFilePilotEnabled = true
            viewer.useDirectFolders = true
            window.level = .floating
            window.tabbingMode = pooled ? .disallowed : .preferred
            if let base = windows.first?.window {
                base.addTabbedWindow(window, ordered: .above)
            } else {
                window.setContentSize(NSSize(width: 1100, height: 720))
                window.orderFrontRegardless()
                if ProcessInfo.processInfo.environment["LOUPE_LAB_VISIBLE"] == "1" {
                    window.makeKeyAndOrderFront(nil)
                    NSApplication.shared.activate()
                }
            }
            windows.append(viewer)
            return viewer
        }
        let owner = try make()
        let base = try require(owner.window)
        var current: Int?
        var order = LabTabPool(capacity: 3)
        var seen = Set<ObjectIdentifier>()
        func wait(_ name: String, _ condition: @MainActor () async throws -> Bool) async throws {
            let end = ContinuousClock.now + .seconds(12)
            while !(try await condition()) {
                if ContinuousClock.now >= end {
                    print("LAB20 timeout", name, "visible", base.occlusionState.contains(.visible))
                    throw Failure.failed(#line)
                }
                try await Task.sleep(for: .milliseconds(4))
            }
        }
        @discardableResult
        func visit(_ id: Int, opening: Bool = false) async throws -> DirectFolderHost {
            let hit = order.select(id).hit
            let start = CACurrentMediaTime()
            let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            let host: DirectFolderHost
            let window: NSWindow
            if let deck {
                window = base
                host = deck.show(id, in: owner, window: base)
            } else {
                if let current { windows[current].browserVisibilityChanged(false) }
                let next = opening && id > 0 ? try make() : windows[id]
                window = try require(next.window)
                base.tabGroup?.selectedWindow = window
                if opening { next.startBrowsing(folders[id]) }
                next.browserVisibilityChanged(true)
                host = try require(next.directFolder)
            }
            current = id
            window.contentView?.layoutSubtreeIfNeeded()
            seen.insert(ObjectIdentifier(host.page.web))
            let folder = folders[id]
            let dispatch = (CACurrentMediaTime() - start) * 1000
            try await wait("folder \(id)") {
                let page = host.page!
                guard page.ready, page.running, host.location == .folder(folder),
                      host.webTab.collection.hasComplete, !host.webTab.images.visibleIDs.isEmpty,
                      let entry = host.webTab.collection.entries.first,
                      entry.url.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL else { return false }
                return try await page.web.evaluateJavaScript("""
                    !!window.pilot && !parked && !layoutDirty && model.gen === \(page.generation) &&
                    model.title === '\(folder.lastPathComponent)' && model.total === \(host.webTab.collection.entries.count) &&
                    [...cards.values()].some(v => v.img.naturalWidth > 0 && !v.img.hidden &&
                        v.card.getBoundingClientRect().bottom > viewport.getBoundingClientRect().top &&
                        v.card.getBoundingClientRect().top < viewport.getBoundingClientRect().bottom)
                    """) as? Bool == true
            }
            let elapsed = (CACurrentMediaTime() - start) * 1000
            let main = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpu) / 1e6
            print("LAB20", opening ? "open" : hit ? "hot" : "cold", id,
                  String(format: "%.2f %.2f %.2f", dispatch, main, elapsed),
                  window.occlusionState.contains(.visible), Int(host.page.web.bounds.width), Int(host.page.web.bounds.height))
            fflush(nil)
            return host
        }
        for id in folders.indices { try await visit(id, opening: true) }
        try check(seen.count == (pooled ? capacity : 20))
        try check(pooled ? windows.count == 1 && base.tabGroup == nil : base.tabGroup?.windows.count == 20)
        if ProcessInfo.processInfo.environment["LOUPE_STRESS"] == "state", let deck {
            let host = try await visit(0)
            let filter = BrowserFilter(kind: .photos, text: "Frame")
            host.filter(filter)
            try await wait("filter") {
                host.webTab.collection.filter == filter && host.webTab.collection.entries.count == 100 &&
                    !host.webTab.images.visibleIDs.isEmpty
            }
            let collection = host.webTab.collection
            let extra = collection.entries[4].id
            collection.select(.toggle, id: extra)
            let group = collection.selection.ids
            try check(group.count == 2)
            _ = try await host.page.web.evaluateJavaScript("pilot.scrollTo(.55)")
            try await wait("anchor") { (host.webAnchor?.index ?? 0) > 10 }
            let anchor = try require(host.webAnchor)
            let y = try require(try await host.page.web.evaluateJavaScript("viewport.scrollTop") as? Double)
            for id in 1...3 {
                let other = try await visit(id)
                try check(!other.webTab.collection.filter.isActive && other.webTab.collection.selection.ids.count == 1)
            }
            try check(deck.sessions[0].saved?.anchor?.id == anchor.id && host.location != .folder(folders[0]))
            let returned = try await visit(0)
            print("RESTORE", returned.webTab.collection.filter == filter, returned.webTab.collection.selection.ids == group,
                  returned.webTab.collection.selection.ids.count, anchor.index, returned.webAnchor?.index ?? -1,
                  y, try await returned.page.web.evaluateJavaScript("viewport.scrollTop") as Any)
            try await wait("restored state") {
                guard returned.webTab.collection.filter == filter,
                      returned.webTab.collection.selection.ids == group else { return false }
                let actual = try await returned.page.web.evaluateJavaScript("viewport.scrollTop") as? Double
                return abs((actual ?? -100) - y) < 2
            }
            print("LAB20 state PASS", group.count, anchor.index, y)
            return
        }
        if Bundle.main.bundleIdentifier == "local.loupe.tab-lab-40", let deck {
            base.title = "Loupe · 20 tabs / 3 WebKit views"
            base.level = .normal
            base.makeKeyAndOrderFront(nil)
            NSApp.activate()
            deck.onSwitch = { [weak deck, weak owner, weak base] id in
                guard let deck, let owner, let base, deck.sessions.indices.contains(id),
                      deck.selected != id else { return }
                let host = deck.show(id, in: owner, window: base)
                base.makeFirstResponder(host.page.web)
            }
            if CommandLine.arguments.contains("--lab-smoke") {
                for id in [18, 0, 5, 19, 5] {
                    deck.selectTab(id)
                    try await wait("interactive switch") {
                        guard let host = deck.front, host.location == .folder(folders[id]),
                              host.page.running, host.page.ready else { return false }
                        return try await host.page.web.evaluateJavaScript(
                            "model.title === '\(folders[id].lastPathComponent)' && !parked && pilot.report().loaded > 0") as? Bool == true
                    }
                }
                try check(deck.slots.count == 3 && base.tabGroup == nil)
                print("LAB20 interactive PASS")
                return
            }
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                let observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                    object: base, queue: .main) { _ in done.resume() }
                deck.closeObserver = observer
            }
            if let observer = deck.closeObserver { NotificationCenter.default.removeObserver(observer) }
            return
        }
        print("LAB20 ready", windows.count, seen.count)
        fflush(nil)
        try await Task.sleep(for: .seconds(3))
        for id in [18,17,19,18,17,19,0,1,2,0,1,2,6,10,14,18,3,7,11,15,19,0] {
            try await visit(id)
        }
        try check(seen.count == (pooled ? capacity : 20))
        print("LAB20 switched")
        fflush(nil)
        try await Task.sleep(for: .seconds(3))
        if let deck {
            deck.closeOthers()
        } else {
            while windows.count > 1 {
                windows.removeLast().window?.close()
                try await Task.sleep(for: .milliseconds(30))
            }
        }
        print("LAB20 closed")
        fflush(nil)
        try await Task.sleep(for: .seconds(1))
        print("MEMORY direct pid", ProcessInfo.processInfo.processIdentifier)
        fflush(nil)
        if ProcessInfo.processInfo.environment["LOUPE_COMPARE_MEMORY"] == "1" { try await Task.sleep(for: .seconds(11)) }
    }
}
#endif
