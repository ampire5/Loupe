import Foundation
import LoupeCore
import LoupeRender

/// Four tabs in one playlist. Warm each at 100%, then return in reverse and forward order.
enum TabReturnReplay {
    static func run(files: [URL], options: ReplayOptions) async {
        guard files.count >= 25 else { fail("tabreturn needs at least 25 images") }
        let order = [0, 1, 2, 3]
        let clock = ContinuousClock()
        let limits = Replay.limits(options)
        let reader = TracingReader(log: TraceLog(), noCache: options.noCache)
        let cache = ImageCache(loader: MetalPyramidLoader(), reader: reader, limits: limits)
        let ids = order.map { CacheSessionID($0 + 1) }
        for id in ids { await cache.register(id) { _ in } }
        var previous: Int?
        var times: [Double] = []
        var hits = 0
        var missTimes: [Double] = []
        var maxFootprint = 0
        for (step, index) in (order + order.reversed() + order).enumerated() {
            let file = files[index * 8]
            let start = clock.now
            if let previous, previous != index { await cache.setVisibility(ids[previous], visible: false) }
            let activation = await cache.setActivity(ids[index], active: true, visible: true)
            if step < order.count {
                let focus = CacheFocus(count: files.count, current: index * 8, direction: 1, dwelling: true,
                                       needsFull: true, screen: options.screen)
                await cache.setFocus(ids[index], files: files, focus: focus)
            } else if activation?.current == .full {
                hits += 1
            }
            let deadline = start + .seconds(30)
            while true {
                let entry = await cache.entry(file)
                if let error = entry?.failure { fail("tabreturn step \(step + 1) failed: \(error)") }
                if entry?.pyramid?.finestResidentLevel == 0 { break }
                guard clock.now < deadline else { fail("tabreturn step \(step + 1) timed out waiting for level 0") }
                try? await Task.sleep(for: .milliseconds(5))
            }
            await cache.setPinned(ids[index], file)
            if step >= order.count {
                let ms = msSince(start)
                times.append(ms)
                if activation?.current != .full { missTimes.append(ms) }
            }
            try? await Task.sleep(for: .milliseconds(400))
            maxFootprint = max(maxFootprint, ProcessMemory.footprint())
            previous = index
        }
        let sorted = times.sorted()
        let median = (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
        print(String(format: "%.0f MiB limit, %d/%d sharp on activation, %.1f ms median, %.1f ms max, %d MiB sampled peak footprint",
                     Double(limits.memory) / 1048576, hits, sorted.count, median, sorted.last ?? 0, maxFootprint >> 20))
        if !missTimes.isEmpty {
            let mean = missTimes.reduce(0, +) / Double(missTimes.count)
            print(String(format: "Misses: %d, %.1f ms mean", missTimes.count, mean))
        }
        if files.count > 25 {
            // Leave the other three tabs open to expose the cost of retaining their sharp images.
            let driver = ReplayDriver(cache: cache, files: files, zoom: .actual, screen: options.screen,
                                      box: FrameBox(), showBlurry: limits.showBlurry, session: ids[3])
            await cache.register(ids[3]) { url in Task { await driver.update(url) } }
            _ = await driver.begin(number: 0, index: 24, move: 0, burst: false)
            await driver.endStep()
            for target in 25..<min(32, files.count) {
                let start = await driver.begin(number: target - 24, index: target, move: 1, burst: false)
                try? await Task.sleep(until: start + .milliseconds(2500), clock: .continuous)
                await driver.endStep()
            }
            let steps = await driver.records.dropFirst()
            let onArrival = steps.filter(\.hit).count
            let sharp = steps.compactMap(\.sharpMs).sorted()
            print("Four-tab forward: \(onArrival)/\(steps.count) sharp on arrival, \(sharp.count)/\(steps.count) before next step")
            if !sharp.isEmpty {
                print(String(format: "Completed forward steps: %.1f ms mean, %.1f ms max",
                             sharp.reduce(0, +) / Double(sharp.count), sharp.last ?? 0))
            }
            await driver.close()
        }
        for id in ids { await cache.setActivity(id, active: false, visible: false) }
        for id in ids { await cache.unregister(id) }
        let deadline = clock.now + .seconds(60)
        while !(await cache.isIdle) {
            guard clock.now < deadline else { fail("tabreturn timed out draining outstanding jobs after unregister") }
            try? await Task.sleep(for: .milliseconds(20))
        }
        try? await Task.sleep(for: .seconds(3))
        let stats = await cache.stats()
        let retained = stats.usedBytes + (stats.graphicsLimitBytes == nil ? 0 : stats.graphicsUsedBytes)
        print("After unregister: \(retained) cache bytes, \(ProcessMemory.footprint() >> 20) MiB footprint")
    }
}
