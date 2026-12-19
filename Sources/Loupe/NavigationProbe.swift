import AppKit
import LoupeCore
import os

extension NativeFolderWindowBench {
    private enum ReplayFailure: Error { case timeout(String), mismatch(String) }

    static func navigationProbe(_ viewer: ViewerWindowController, grid: Native55, host: DirectFolderHost) async throws {
        let view = viewer.viewerView, transit = viewer.zoomTransit
        func wait(_ name: String, until ready: () -> Bool) async throws {
            let limit = CACurrentMediaTime() + 4
            while !ready() {
                guard CACurrentMediaTime() < limit else { print("Timeout", name, viewer.isShowingHome, transit.result, transit.geometry, transit.back, grid.report, grid.window?.occlusionState.rawValue as Any); throw ReplayFailure.timeout(name) }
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
            try await wait("grid") { viewer.isShowingHome && !transit.returning61 && grid.lastPresentation61 > start }
            let target = grid.valid62(id) && host.browserTab.collection.selection.ids.contains(id)
            print("NAV", count, "admitted", admitted.count, "shown", latencies.count,
                  "cpu", stats(costs), "latency", stats(latencies), "returnCPU", stats([cost]),
                  "gridMS", Int((grid.lastPresentation61-start)*1000), transit.back, "target", target)
            fflush(nil)
            if !target || transit.back != "metal" || (count > 0 && admitted.isEmpty) { failures += 1 }
        }
        if failures > 0 { throw ReplayFailure.mismatch("current card returns: \(failures)") }
    }
}
