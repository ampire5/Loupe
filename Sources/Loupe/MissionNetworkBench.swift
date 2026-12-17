#if DEBUG
import AppKit
import HomeScreenKit
import WebKit

extension WebFileBench {
    static func missionNetwork(_ viewer: ViewerWindowController, root: URL, share: URL) async throws {
        let smb = await Task.detached(priority: .userInitiated) {
            var info = statfs()
            guard statfs(share.path, &info) == 0 else { return false }
            return withUnsafeBytes(of: info.f_fstypename) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) == "smbfs"
            }
        }.value
        try check(smb)
        let sessions = try require(viewer.missionSessions)
        let localID = sessions.selected
        let count = sessions.tabs.count
        let local = root.appendingPathComponent("Long", isDirectory: true)
        let host = try require(viewer.directFolder)
        let page = try require(host.page)
        let window = try require(viewer.window)

        func verify(_ id: Int, _ folder: URL) throws {
            try check(viewer.window === window && viewer.directFolder === host && host.page === page)
            try check(viewer.webFilePilot === page && viewer.isShowingHome && sessions.selected == id)
            try check(host.location == .folder(folder) && host.webTab.listingStatus.phase != .failed)
            let entries = host.webTab.collection.entries
            // Check actual rows too. Location changes before the new listing arrives.
            for entry in [entries.first, entries.last].compactMap({ $0 }) {
                try check(entry.url.deletingLastPathComponent().path == folder.path)
            }
        }

        // CPU includes polling and callbacks on the main thread. The DOM milestone
        // observes a decoded thumbnail, not the time the screen presented it.
        func visit(_ id: Int, _ folder: URL, _ label: String) async throws {
            let start = CACurrentMediaTime()
            let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            func measure(_ event: String) {
                let elapsed = (CACurrentMediaTime() - start) * 1000
                let main = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpu) / 1e6
                print("MISSION_NETWORK", label, event, String(format: "main_ms=%.2f elapsed_ms=%.2f", main, elapsed))
            }
            viewer.missionSelect(id)
            measure("dispatch")
            let deadline = ContinuousClock.now + .seconds(45)
            var sawEntries = false, sawPicture = false, sawComplete = false
            var previousPhase: BrowserListingStatus.Phase?
            var diagnostic = start + 2
            while ContinuousClock.now < deadline {
                try verify(id, folder)
                let collection = host.webTab.collection
                let total = collection.entries.count
                let status = host.webTab.listingStatus
                if status.phase != previousPhase {
                    measure("phase \(status.phase)")
                    previousPhase = status.phase
                }
                let complete = status.phase == .complete && !status.isWaiting
                if complete && total > 0 && collection.listing?.more == false && collection.listing?.isProvisional == false && !sawComplete {
                    measure("verified count=\(total)")
                    sawComplete = true
                }
                if total > 0 && page.running && page.ready {
                    if !sawEntries {
                        measure("entries")
                        sawEntries = true
                    }
                    let generation = page.generation
                    if CACurrentMediaTime() > diagnostic {
                        diagnostic += 8
                        let info = try await page.web.evaluateJavaScript("JSON.stringify([parked,layoutDirty,model.gen,model.total,pilot.report().loaded,viewport.scrollTop])")
                        print("MISSION_NETWORK grid", generation, total, complete, info as Any)
                        fflush(nil)
                    }
                    let ready = try await page.web.evaluateJavaScript("""
                        !parked && !layoutDirty && model.gen === \(generation) &&
                        model.total === \(total) && pilot.report().loaded > 0
                        """) as? Bool
                    try verify(id, folder)
                    if ready == true && generation == page.generation && total == collection.entries.count {
                        if !sawPicture {
                            measure("picture")
                            sawPicture = true
                        }
                        if complete && collection.listing?.more == false && collection.listing?.isProvisional == false {
                            if id == localID { try check(total == 10_000) }
                            return
                        }
                    }
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            print("MISSION_NETWORK timeout", label, sawEntries, sawPicture, sawComplete)
            throw Failure.failed(#line)
        }

        try verify(localID, local)
        let remoteID = viewer.missionAdd(share)
        try check(remoteID != localID && sessions.tabs.count == count + 1)
        if sessions.selected != remoteID { viewer.missionSelect(remoteID) }
        try verify(remoteID, share)
        try check(host.webTab.listings.isListing && host.webTab.listingStatus.phase != .complete)
        try await visit(localID, local, "interrupt")
        try await visit(remoteID, share, "resume")
        try await visit(localID, local, "return")
        try await Task.sleep(for: .milliseconds(500))
        try verify(localID, local)
        try check(host.webTab.collection.entries.count == 10_000 && sessions.tabs.count == count + 1)
        print("MISSION_NETWORK PASS")
    }
}
#endif
