import AppKit
import LoupeCore
import os

extension NativeFolderWindowBench {
    private enum ReplayFailure: Error { case timeout(String), mismatch(String) }

    static func navigationReturnProbe(_ viewer: ViewerWindowController, grid: Native55,
                                      host: DirectFolderHost, folder: URL) async throws {
        func wait(_ label: String, _ ready: () -> Bool) async throws {
            let limit = CACurrentMediaTime() + 6
            while !ready() {
                guard CACurrentMediaTime() < limit else { throw ReplayFailure.timeout(label) }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        let other = folder.appendingPathComponent("Other", isDirectory: true)
        try await Task.detached(priority: .utility) {
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
            for index in 0..<260 {
                try FileManager.default.copyItem(at: folder.appendingPathComponent("photo\(index).jpg"),
                    to: other.appendingPathComponent("photo\(index).jpg"))
            }
        }.value
        var failures = 0
        for (label, destination) in [("same-folder", folder), ("new-folder", other), ("previous-folder", folder),
                                     ("restored-tab", other)] {
            try await wait("grid ready") { host.page.native55?.confirmed62 != nil && host.page.native55?.ready ?? 0 > 0 && viewer.isShowingHome }
            (host.page.native55 ?? grid).testPick()
            try await wait("opening") { !viewer.isShowingHome && viewer.zoomTransit.result == "presented" }
            if label == "restored-tab", let original = viewer.missionSessions?.selected {
                viewer.missionAdd(folder, start: true)
                try await wait("other tab") { viewer.isShowingHome && host.page.showsStart }
                viewer.missionSelect(original)
                try await wait("restored viewer") { !viewer.isShowingHome && viewer.session.entry?.url == viewer.session.playlist?.current }
            }
            if label != "same-folder" {
                viewer.open(destination.appendingPathComponent("photo259.jpg", isDirectory: false))
            } else {
                viewer.session.goLast()
            }
            try await wait("destination photo") {
                viewer.session.playlist?.current.deletingLastPathComponent().quicklyStandardized == destination.quicklyStandardized &&
                    viewer.session.entry?.url == viewer.session.playlist?.current && viewer.session.image != nil
            }
            guard let url = viewer.session.playlist?.current else { throw ReplayFailure.mismatch("playlist") }
            let id = BrowseTarget.location(for: url).select
            let start = CACurrentMediaTime(), cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            viewer.browseFolder(nil)
            let returnCPU = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpu) / 1e6
            try await wait("returned grid") {
                viewer.isShowingHome && !viewer.zoomTransit.hasReturn && host.browserTab.collection.hasComplete &&
                    (host.page.native55?.lastPresentation61 ?? 0) > start
            }
            try await Task.sleep(for: .milliseconds(300))
            guard let grid = host.page.native55 else { throw ReplayFailure.mismatch("missing return grid") }
            let hit = grid.valid62(id), selected = host.browserTab.collection.selection.primaryID == id
            let animated = viewer.zoomTransit.firstReturnTime != nil && viewer.zoomTransit.back == "metal"
            print("RETURN TARGET", label, "selected", selected, "visible", hit, "animated", animated,
                  "top", grid.topOffset, "back", viewer.zoomTransit.back, "returnCPU", returnCPU,
                  "firstMS", viewer.zoomTransit.firstReturnTime.map { Int(($0 - start) * 1000) } ?? -1,
                  "gridMS", Int((grid.lastPresentation61 - start) * 1000))
            fflush(nil)
            if !(hit && selected && animated) { failures += 1 }
        }
        host.load(.folder(folder))
        host.target.includesSubfolders = true
        host.reload()
        try await wait("recursive listing") { host.browserTab.collection.hasComplete && host.page.total55 >= 520 }
        let scrolled = CACurrentMediaTime()
        host.page.native55?.seek(0.2)
        try await wait("recursive grid") { host.page.native55?.ready ?? 0 > 0 && (host.page.native55?.lastPresentation61 ?? 0) > scrolled }
        host.page.native55?.testPick()
        try await wait("recursive viewer") {
            !viewer.isShowingHome && viewer.zoomTransit.result == "presented" && viewer.session.playlist?.files.count == 520
        }
        guard let playlist = viewer.session.playlist,
              let target = playlist.files.lastIndex(where: { $0.deletingLastPathComponent().quicklyStandardized == other.quicklyStandardized }) else {
            throw ReplayFailure.mismatch("recursive target")
        }
        viewer.session.go(by: target - playlist.index)
        let url = playlist.files[target], id = BrowseTarget.location(for: url).select
        try await wait("recursive destination") { viewer.session.entry?.url == url && viewer.session.image != nil }
        let began = CACurrentMediaTime()
        viewer.browseFolder(nil)
        try await wait("recursive return") {
            viewer.isShowingHome && !viewer.zoomTransit.hasReturn && (host.page.native55?.lastPresentation61 ?? 0) > began
        }
        let retainedRoot: Bool
        if case .folder(let root) = host.location { retainedRoot = root.quicklyStandardized == folder.quicklyStandardized }
        else { retainedRoot = false }
        let recursive = retainedRoot && host.target.includesSubfolders &&
            host.browserTab.collection.selection.primaryID == id && host.page.native55?.valid62(id) == true && viewer.zoomTransit.back == "metal"
        print("RETURN TARGET recursive", recursive, "back", viewer.zoomTransit.back)
        fflush(nil)
        if !recursive { failures += 1 }
        if failures > 0 { throw ReplayFailure.mismatch("return targets: \(failures)") }
    }

    static func navigationProbe(_ viewer: ViewerWindowController, grid: Native55, host: DirectFolderHost) async throws {
        let view = viewer.viewerView, transit = viewer.zoomTransit
        func wait(_ name: String, until ready: () -> Bool) async throws {
            let limit = CACurrentMediaTime() + 4
            while !ready() {
                guard CACurrentMediaTime() < limit else {
                    print("Timeout", name, viewer.isShowingHome, transit.result, transit.geometry, transit.back,
                          grid.report, grid.window?.occlusionState.rawValue as Any)
                    throw ReplayFailure.timeout(name)
                }
                try await Task.sleep(for: .milliseconds(4))
            }
        }
        func stats(_ values: [Double]) -> String {
            let v = values.sorted()
            guard !v.isEmpty else { return "none" }
            return String(format: "%.2f/%.2f", v[v.count/2], v[v.count * 95 / 100])
        }
        let receipts = OSAllocatedUnfairLock(initialState: [URL: Double]())
        view.setPhotoTransitionBenchPresentation { frame, outcome in
            guard case .presented(let time) = outcome, time > 0, frame.visible, let url = frame.owner else { return }
            receipts.withLock { if $0[url] == nil { $0[url] = time } }
        }
        defer { view.setPhotoTransitionBenchPresentation(nil) }
        var failures = 0
        for count in [0, 1, 36, 36, 36] {
            try await Task.sleep(for: .milliseconds(250))
            try await wait("ready") { grid.ready > 0 && grid.confirmed62 != nil }
            grid.testPick()
            try await wait("opening") { !viewer.isShowingHome && transit.result == "presented" }
            try await wait("playlist") { (viewer.session.playlist?.files.count ?? 0) >= 260 }
            receipts.withLock { $0.removeAll() }
            var admitted = [(URL, Double)](), costs = [Double]()
            for step in 0..<count {
                let old = viewer.session.playlist?.current
                let now = CACurrentMediaTime(), cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                view.perform(.action(.next), at: now, fresh: step == 0)
                costs.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpu) / 1e6)
                if let current = viewer.session.playlist?.current, current != old { admitted.append((current, now)) }
                try await Task.sleep(for: .milliseconds(28))
            }
            guard let url = viewer.session.playlist?.current else { throw ReplayFailure.mismatch("playlist") }
            if count > 0 {
                try await wait("final presentation") { receipts.withLock { $0[url] != nil } }
            }
            let latencies = receipts.withLock { [admitted] shown in
                admitted.compactMap { url, input in shown[url].map { ($0 - input) * 1000 } }
            }
            let id = BrowseTarget.location(for: url).select
            let start = CACurrentMediaTime(), cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            viewer.browseFolder(nil)
            let cost = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpu) / 1e6
            try await wait("grid") { viewer.isShowingHome && !transit.hasReturn && grid.lastPresentation61 > start }
            let target = grid.valid62(id) && host.browserTab.collection.selection.ids.contains(id)
            print("NAV", count, "admitted", admitted.count, "shown", latencies.count,
                  "cpu", stats(costs), "latency", stats(latencies), "returnCPU", stats([cost]),
                  "firstMS", transit.firstReturnTime.map { Int(($0-start)*1000) } ?? -1,
                  "gridMS", Int((grid.lastPresentation61-start)*1000), transit.back, "target", target)
            fflush(nil)
            if !target || transit.back != "metal" || (count > 0 && admitted.isEmpty) { failures += 1 }
        }
        try await Task.sleep(for: .milliseconds(300))
        grid.testPick()
        try await wait("mid opening") { (transit.activeProgress ?? 0) > 0.35 && !viewer.isShowingHome }
        guard let original = viewer.session.playlist?.current else { throw ReplayFailure.mismatch("missing opening") }
        viewer.browseFolder(nil)
        try await wait("mid return") {
            guard let progress = transit.activeProgress else { return false }
            return transit.returning61 && progress > 0 && progress < 0.7 && transit.firstReturnTime != nil
        }
        let reversal = transit.activeProgress ?? 0
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                  timestamp: CACurrentMediaTime(), windowNumber: viewer.window?.windowNumber ?? 0, context: nil,
                  characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36),
              grid.key(event), !viewer.isShowingHome, viewer.session.playlist?.current == original else {
            throw ReplayFailure.mismatch("reopen")
        }
        guard let resumed = transit.activeProgress, resumed > 0, resumed <= reversal else {
            throw ReplayFailure.mismatch("reverse progress")
        }
        print("REVERSE", reversal, resumed)
        view.setManualZoom(percent: 150)
        try await wait("manual zoom") { transit.result == "presented" && abs(viewer.session.transform.scale - 1.5) < 0.01 }
        let unpanned = viewer.session.transform.center
        view.perform(.action(.panRight), at: CACurrentMediaTime(), fresh: true)
        try await Task.sleep(for: .milliseconds(300))
        guard !viewer.isShowingHome, viewer.session.playlist?.current == original,
              viewer.session.transform.center != unpanned else {
            throw ReplayFailure.mismatch("late return")
        }
        viewer.browseFolder(nil)
        try await wait("settled grid") { !transit.hasReturn && viewer.isShowingHome && grid.ready > 0 }
        try await Task.sleep(for: .milliseconds(250))
        grid.testPick()
        try await wait("new opening") { transit.frames58 > 0 && !viewer.isShowingHome }
        let first = viewer.session.playlist?.current
        view.perform(.action(.next), at: CACurrentMediaTime(), fresh: true)
        try await wait("step during opening") {
            guard let url = viewer.session.playlist?.current else { return false }
            return url != first && viewer.session.entry?.url == url && transit.activeProgress == nil
        }
        viewer.browseFolder(nil)
        try await wait("retargeted reverse") { transit.returning61 && transit.firstReturnTime != nil }
        guard transit.reopen(viewer) else { throw ReplayFailure.mismatch("distant reopen") }
        try await wait("retargeted viewer") { !viewer.isShowingHome && !transit.hasReturn && transit.result == "presented" }
        viewer.browseFolder(nil)
        try await wait("return before hide") { transit.hasReturn }
        viewer.browserVisibilityChanged(false)
        guard !transit.hasReturn, transit.activeProgress == nil else { throw ReplayFailure.mismatch("hide") }
        viewer.browserVisibilityChanged(true)
        try await wait("resume") { grid.ready > 0 && viewer.isShowingHome }
        try await Task.sleep(for: .milliseconds(300))
        grid.testPick()
        try await wait("opening before switch") { !viewer.isShowingHome && transit.frames58 > 0 }
        let destination = viewer.missionAdd(original.deletingLastPathComponent(), start: true)
        try await Task.sleep(for: .milliseconds(500))
        guard destination >= 0, viewer.missionSessions?.selected == destination, viewer.isShowingHome,
              host.page.showsStart, !transit.hasReturn, transit.activeProgress == nil else {
            throw ReplayFailure.mismatch("late opening after tab change")
        }
        print("INTERRUPT PASS")
        if failures > 0 { throw ReplayFailure.mismatch("current card returns: \(failures)") }
    }

    static func checkGridTransitions(_ viewer: ViewerWindowController, grid: Native55) async throws {
        let view = viewer.viewerView
        let samples = OSAllocatedUnfairLock(initialState: [RenderLoop.PhotoBenchFrame]())
        view.setPhotoTransitionBenchPresentation { frame, outcome in
            guard case .presented(let t) = outcome, t > 0 else { return }
            samples.withLock { if $0.count < 512 { $0.append(frame) } }
        }
        defer { view.setPhotoTransitionBenchPresentation(nil) }
        grid.testPick()
        let end = CACurrentMediaTime() + 5
        while viewer.zoomTransit.result != "presented" && CACurrentMediaTime() < end {
            try await Task.sleep(for: .milliseconds(5))
        }
        guard viewer.zoomTransit.result == "presented" else { throw ReplayFailure.timeout("opening") }
        print("Effect", view.photoTransitionConfiguration.style, view.photoTransitionConfiguration.durationMS,
              "camera", view.cinematicConfiguration.enabled)
        var missing = 0
        for step in 1...4 {
            guard let window = view.window, window.isKeyWindow else { throw ReplayFailure.timeout("focus") }
            let old = viewer.session.playlist?.current
            samples.withLock { $0.removeAll() }
            let forward = step != 3
            let glyph = forward ? "\u{F703}" : "\u{F702}"
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: glyph, charactersIgnoringModifiers: glyph, isARepeat: false, keyCode: forward ? 124 : 123)
            else { throw ReplayFailure.mismatch("arrow event") }
            window.sendEvent(event)
            let target = viewer.session.playlist?.current
            try await Task.sleep(for: .milliseconds(max(1100, view.photoTransitionConfiguration.durationMS + 250)))
            let frames = samples.withLock { $0.filter { $0.owner == target && $0.visible } }
            let moving = frames.filter { ($0.fraction ?? 0) > 0 && ($0.fraction ?? 0) < 1 }
            guard window.isKeyWindow else { throw ReplayFailure.timeout("lost focus") }
            print("STEP", step, "presented", frames.count, "motion", moving.count)
            fflush(nil)
            if old == target || moving.isEmpty { missing += 1 }
        }
        if missing > 0 { throw ReplayFailure.mismatch("missing photo transition") }
        print("PHOTO TRANSITION PASS")
    }
}
