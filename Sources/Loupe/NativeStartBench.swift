import AppKit
import LoupeCore

extension NativeFolderWindowBench {
    private enum StartCheckError: Error { case failed(String) }

    @MainActor static func checkStart(_ viewer: ViewerWindowController, registry: WindowRegistry, folder: URL) async throws {
        func require(_ condition: Bool, _ label: String) throws {
            if !condition { throw StartCheckError.failed(label) }
        }
        func wait(_ label: String, _ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(8)
            while !condition(), .now < deadline { try await Task.sleep(for: .milliseconds(25)) }
            try require(condition(), "Timeout at \(label)")
        }
        guard let host = viewer.directFolder, let window = viewer.window,
              let sessions = viewer.missionSessions else {
            throw StartCheckError.failed("Missing Start host or sessions")
        }
        try await wait("native Start") {
            host.gridMount.startPage?.window === window && host.page.existingWeb == nil
        }
        guard let start = host.gridMount.startPage else { throw StartCheckError.failed("Missing Start page") }
        let selection = sessions.selected
        let tabIDs = sessions.tabs.map(\.id)
        let originalCategory = start.categoryIndex
        let originalRecents = host.page.recents
        let fixtures = RecentStore(database: nil)
        fixtures.entered(folder, kind: .folder, gallery: nil, title: nil, clearsGallery: true)
        fixtures.viewed(folder, file: "photo0.jpg", index: 0, count: 260)
        host.page.recents = { fixtures.shown(limit: 24) }
        defer {
            host.page.recents = originalRecents
            host.page.refreshStart(force: true)
            start.selectCategory(originalCategory)
            registry.dismissTabOverview(in: window, restoreFocus: true)
        }
        host.page.refreshStart(force: true)
        for round in 0..<4 {
            for category in [1, 2, 3, 4, 0] {
                let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                start.selectCategory(category)
                window.contentView?.layoutSubtreeIfNeeded()
                let cost = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e6
                print("Start category CPU ms", round, category, cost)
                fflush(nil)
                try require(start.categoryIndex == category && host.gridMount.startPage === start && host.page.existingWeb == nil,
                            "Start category did not switch in place")
                if category == 2 {
                    try await wait("fixture recent card") { start.visibleCardCount > 0 }
                    try await wait("fixture preview") { start.pictureCount > 0 }
                }
                try await Task.sleep(for: .milliseconds(120))
            }
        }
        start.selectCategory(4)
        let extra = viewer.missionAdd(folder, start: true)
        try require(start.categoryIndex == 0, "New Start inherited Tools")
        viewer.missionSelect(selection)
        try require(start.categoryIndex == 4, "Previous Start lost Tools")
        viewer.missionClose(extra)
        start.selectCategory(0)
        let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        registry.showTabOverview(in: window)
        window.contentView?.layoutSubtreeIfNeeded()
        print("Logical overview open CPU ms", Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e6)
        try await wait("logical overview") { registry.tabOverview(in: window)?.filteredIDs == tabIDs }
        registry.dismissTabOverview(in: window, restoreFocus: true)
        try await wait("restored Start") {
            registry.tabOverview(in: window) == nil && host.gridMount.startPage === start &&
                !start.isHiddenOrHasHiddenAncestor && host.page.existingWeb == nil
        }
        try require(sessions.selected == selection && sessions.tabs.map(\.id) == tabIDs, "Overview changed sessions")
        print("Native Start and logical overview PASS")
    }
}
