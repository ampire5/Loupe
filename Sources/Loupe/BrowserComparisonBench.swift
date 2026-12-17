#if DEBUG
import AppKit
import LoupeCore
import HomeScreenKit
import WebKit

extension WebFileBench {
    // Includes main-thread callbacks and polling, excludes WebContent and GPU.
    // Elapsed milestones are state observations, not presentation timestamps.
    private struct Sample {
        let wall = CACurrentMediaTime()
        let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)

        func report(_ label: String) {
            let elapsed = (CACurrentMediaTime() - wall) * 1000
            let main = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpu) / 1e6
            print("COMPARE", label, String(format: "main_ms=%.2f elapsed_ms=%.2f", main, elapsed))
        }
    }

    static func compareBrowsers(_ registry: WindowRegistry, root: URL) async throws {
        defer {
            registry.isQuitting = true
            registry.controllers.reversed().forEach { $0.window?.close() }
        }
        let only = ProcessInfo.processInfo.environment["LOUPE_COMPARE_ONLY"]
        let modes: [String] = ["native", "direct"].filter { only == nil || only == $0 }
        try check(!modes.isEmpty)
        for mode in modes {
            let direct = mode == "direct"
            let creation = Sample()
            let viewer = try require(registry.makeController?())
            let window = try require(viewer.window)
            viewer.webFilePilotEnabled = direct
            viewer.useDirectFolders = direct
            window.tabbingMode = .disallowed
            let stress = ProcessInfo.processInfo.environment["LOUPE_STRESS"]
            window.setContentSize(stress == "small" ? NSSize(width: 640, height: 480) : NSSize(width: 1100, height: 720))
            viewer.benchReplayKeys(true)
            // Keep the measured viewport exposed without activating the application.
            window.level = .floating
            window.orderFrontRegardless()
            viewer.browserVisibilityChanged(true)
            creation.report("\(mode) window")
            try await Task.sleep(for: .milliseconds(200))

            func wait(_ label: String, pollMS: Int = 10, timeout: Duration = .seconds(8), until test: @MainActor () async throws -> Bool) async throws {
                let deadline = ContinuousClock.now + timeout
                while !(try await test()) {
                    guard ContinuousClock.now < deadline else {
                        print("COMPARE timeout", label, "visible", window.occlusionState.contains(.visible))
                        throw Failure.failed(#line)
                    }
                    try await Task.sleep(for: .milliseconds(pollMS))
                }
            }

            for round in 0...3 {
                if round > 0 {
                    let roll = root.appendingPathComponent("Roll 001", isDirectory: true)
                    viewer.startBrowsing(roll)
                    viewer.browserVisibilityChanged(true)
                    try await wait("away") {
                        let collection = viewer.directFolder?.webTab.collection ?? viewer.browserView?.tab.collection
                        return collection?.location == .folder(roll) && collection?.hasComplete == true
                    }
                    try await Task.sleep(for: .milliseconds(250))
                }
                let label = "\(mode) \(round == 0 ? "first" : "return") round=\(round)"
                let folder = root.appendingPathComponent("Long", isDirectory: true)
                let open = Sample()
                viewer.startBrowsing(folder)
                if stress == "unpainted", round == 0, let web = viewer.directFolder?.page.web {
                    let script = WKUserScript(source: "const style = document.createElement('style'); style.textContent = '.card img {visibility:hidden !important}'; document.head.append(style)", injectionTime: .atDocumentEnd, forMainFrameOnly: true)
                    web.configuration.userContentController.addUserScript(script)
                }
                viewer.browserVisibilityChanged(true)
                window.contentView?.layoutSubtreeIfNeeded()
                open.report(label + " dispatch")
                let host = viewer.directFolder
                let native = viewer.browserView
                try check(direct ? host != nil && native == nil : native != nil && host == nil)
                let tab = try require(host?.webTab ?? native?.tab)
                let collection = tab.collection
                try await wait(label + " listing") {
                    guard collection.location == .folder(folder), collection.hasComplete,
                          collection.entries.count == 10_000 else { return false }
                    if let host { return host.page.running && !tab.images.visibleIDs.isEmpty }
                    return native?.visibleIDs.isEmpty == false
                }
                open.report(label + " listing+visible")
                if let host {
                    try await wait(label + " DOM") {
                        try await host.page.web.evaluateJavaScript("""
                            !parked && !layoutDirty && model.gen === \(host.page.generation) &&
                            model.total === 10000 && pilot.report().loaded > 0
                            """) as? Bool == true
                    }
                }
                try await wait(label + " selected thumbnail") {
                    guard let selected = collection.selection.primaryID, let index = collection.index(of: selected) else { return false }
                    if let host {
                        return try await host.page.web.evaluateJavaScript(
                            "document.querySelector('.card[data-i=\"\(index)\"] img')?.naturalWidth > 0") as? Bool == true
                    }
                    return native?.selectedCardPicture != nil
                }
                open.report(label + " thumbnail")
                try await Task.sleep(for: .milliseconds(300))
                let previous = collection.selection.primaryID
                try check(previous == collection.entries.first?.id)
                let move = Sample()
                if let host {
                    window.makeFirstResponder(host.page.web)
                    _ = try await host.page.web.evaluateJavaScript("""
                        pilot.focusGrid();
                        document.getElementById('viewport').dispatchEvent(
                          new KeyboardEvent('keydown',{key:'ArrowRight',bubbles:true}))
                        """)
                } else if let native {
                    let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero,
                        modifierFlags: [.function, .numericPad], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, characters: "\u{f703}",
                        charactersIgnoringModifiers: "\u{f703}", isARepeat: false, keyCode: 124))
                    try check(native.handleKey(event))
                }
                try await wait(label + " selection", pollMS: 1) {
                    collection.selection.primaryID != nil && collection.selection.primaryID != previous
                }
                move.report(label + " right")
                let id = try require(collection.selection.primaryID)
                let index = try require(collection.index(of: id))
                try await wait(label + " picture", pollMS: 1) {
                    if let host {
                        return try await host.page.web.evaluateJavaScript(
                            "document.querySelector('.card[data-i=\"\(index)\"] img')?.naturalWidth > 0") as? Bool == true
                    }
                    return native?.selectedCardPicture != nil
                }
                move.report(label + " right+picture index=\(index) visible=\(window.occlusionState.contains(.visible))")
                // Return both implementations to the same selected ID. Measure
                // viewport demand separately from image decode and presentation.
                if let host {
                    _ = try await host.page.web.evaluateJavaScript(
                        "viewport.dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowLeft',bubbles:true}))")
                } else if let native {
                    let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero,
                        modifierFlags: [.function, .numericPad], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, characters: "\u{f702}",
                        charactersIgnoringModifiers: "\u{f702}", isARepeat: false, keyCode: 123))
                    try check(native.handleKey(event))
                }
                try await wait(label + " reset") { collection.selection.primaryID == previous }
                for bottom in [true, false] {
                    let expected = bottom ? collection.entries.last!.id : collection.entries[0].id
                    let scroll = Sample()
                    if let host {
                        _ = try await host.page.web.evaluateJavaScript(bottom ? "pilot.scrollTo(1)" : "pilot.scrollTo(0)")
                    } else if let native {
                        let scroller = try require(native.subviews.compactMap { $0 as? NSScrollView }.first)
                        let document = try require(scroller.documentView)
                        document.scroll(NSPoint(x: 0, y: bottom ? max(0, document.bounds.height - scroller.contentSize.height) : 0))
                    }
                    try await wait(label + " jump", pollMS: 1) {
                        if host != nil { return tab.images.visibleIDs.contains(expected) }
                        return native?.visibleIDs.contains(expected) == true
                    }
                    scroll.report(label + (bottom ? " bottom" : " top"))
                    if let host {
                        let index = bottom ? collection.entries.count - 1 : 0
                        try await wait(label + " endpoint image", pollMS: 3) {
                            try await host.page.web.evaluateJavaScript(
                                "document.querySelector('.card[data-i=\"\(index)\"] img')?.naturalWidth > 0") as? Bool == true
                        }
                        scroll.report(label + (bottom ? " bottom+picture" : " top+picture"))
                    }
                    try await Task.sleep(for: .milliseconds(240))
                }
            }
            if direct, stress == "scroll" {
                let page = try require(viewer.directFolder?.page)
                for pass in 0..<3 {
                    let sample = Sample()
                    let result = try await page.web.callAsyncJavaScript("""
                        if (document.hidden || parked) return null;
                        const tick = () => new Promise(resolve => requestAnimationFrame(() => resolve()));
                        let peak = 0, worst = 0;
                        for (let i = 0; i < 100; ++i) {
                            if (document.hidden || parked) return null;
                            let start = performance.now();
                            pilot.scrollTo(((i * 37) % 100) / 100);
                            await tick(); await tick();
                            peak = Math.max(peak, cards.size);
                            worst = Math.max(worst, performance.now() - start);
                            if (cards.size > maxRange || items.size > maxRange) return null;
                        }
                        return [peak, Math.round(worst)];
                        """, arguments: [:], in: nil, contentWorld: .page)
                    let values = try require(result as? [Int])
                    sample.report("sweep \(pass) peakDOM/worstTwoFramesMS=\(values)")
                }
                _ = try await page.web.evaluateJavaScript("pilot.scrollTo(0)")
                try await wait("scroll recovery") {
                    try await page.web.evaluateJavaScript("cards.get(0)?.img.naturalWidth > 0") as? Bool == true
                }
                print("RECOVERY", page.metrics)
            }
            if direct, stress == "tabs" || stress == "covers" {
                let covers = stress == "covers"
                var loadedCoverBytes = 0
                window.tabbingMode = .preferred
                var tabs = [viewer]
                var front = viewer
                for index in 1..<10 {
                    let peer = try require(registry.makeController?())
                    peer.webFilePilotEnabled = true
                    peer.useDirectFolders = true
                    let other = try require(peer.window)
                    other.level = window.level
                    other.tabbingMode = .preferred
                    window.addTabbedWindow(other, ordered: .above)
                    front.browserVisibilityChanged(false)
                    window.tabGroup?.selectedWindow = other
                    let folder = covers ? root : root.appendingPathComponent(String(format: "Roll %03d", index), isDirectory: true)
                    peer.startBrowsing(folder)
                    peer.browserVisibilityChanged(true)
                    other.contentView?.layoutSubtreeIfNeeded()
                    try await wait("tab load") {
                        guard let host = peer.directFolder, host.webTab.collection.hasComplete,
                              host.webTab.collection.location == .folder(folder), host.page.running, host.page.ready else { return false }
                        return try await host.page.web.evaluateJavaScript("pilot.report().loaded > 0") as? Bool == true
                    }
                    if covers {
                        try await wait("folder mosaic") { (peer.directFolder?.folders.retainedCoverBytes ?? 0) > 0 }
                        loadedCoverBytes += peer.directFolder?.folders.retainedCoverBytes ?? 0
                    }
                    tabs.append(peer)
                    front = peer
                }
                try check(window.tabGroup?.windows.count == 10)
                if covers {
                    let bytes = tabs.map { $0.directFolder?.folders.retainedCoverBytes ?? 0 }
                    print("COVERS", loadedCoverBytes, bytes)
                    try check(bytes.dropLast(2).allSatisfy { $0 == 0 })
                }
                for pass in 0..<2 {
                    for index in (0..<10).reversed() where tabs[index] !== front {
                        let next = tabs[index]
                        let sample = Sample()
                        front.browserVisibilityChanged(false)
                        window.tabGroup?.selectedWindow = try require(next.window)
                        next.browserVisibilityChanged(true)
                        try await wait("tab resume", pollMS: 2) {
                            guard window.tabGroup?.selectedWindow === next.window,
                                  let page = next.directFolder?.page, page.running, page.ready else { return false }
                            return try await page.web.evaluateJavaScript("window.pilot && !parked && pilot.report().loaded > 0") as? Bool == true
                        }
                        sample.report("tabs pass=\(pass) index=\(index)")
                        front = next
                    }
                }
                print("TEN_TABS", ProcessMemory.footprint())
                fflush(nil)
                try await Task.sleep(for: .seconds(2))
                let closed = tabs.dropFirst().map { peer in
                    { @MainActor [weak peer] in peer != nil }
                }
                for peer in tabs.dropFirst() { peer.window?.close() }
                tabs.removeAll()
                try await wait("tab cleanup") { (window.tabGroup?.windows.count ?? 1) == 1 }
                try await Task.sleep(for: .milliseconds(500))
                print("CLOSED_TABS", "controllersRemaining", closed.filter { $0() }.count)
                fflush(nil)
            }
            if direct, let path = ProcessInfo.processInfo.environment["LOUPE_COMPARE_SHARE"], !path.isEmpty {
                let folder = URL(fileURLWithPath: path, isDirectory: true)
                let sample = Sample()
                viewer.startBrowsing(folder)
                viewer.browserVisibilityChanged(true)
                let host = try require(viewer.directFolder)
                try await wait("network entries") {
                    host.webTab.collection.location == .folder(folder) && !host.webTab.collection.entries.isEmpty
                }
                sample.report("share entries")
                try await wait("network picture") {
                    guard host.page.running else { return false }
                    return try await host.page.web.evaluateJavaScript(
                        "model.total === \(host.webTab.collection.entries.count) && pilot.report().loaded > 0") as? Bool == true
                }
                sample.report("share picture")
                try await wait("network listing", timeout: .seconds(45)) {
                    let listing = host.webTab.collection.listing
                    return listing?.complete == true && listing?.isProvisional == false && listing?.more == false
                }
                sample.report("share complete count=\(host.webTab.collection.entries.count)")
            }
            if ProcessInfo.processInfo.environment["LOUPE_COMPARE_MEMORY"] == "1" {
                try await Task.sleep(for: .seconds(1))
                print("MEMORY", mode, "pid", ProcessInfo.processInfo.processIdentifier,
                      "host_bytes", ProcessMemory.footprint(), "visible", window.occlusionState.contains(.visible))
                fflush(nil)
                try await Task.sleep(for: .seconds(12))
            }
            viewer.browserVisibilityChanged(false)
            viewer.benchReplayKeys(false)
            window.orderOut(nil)
            try await Task.sleep(for: .milliseconds(250))
        }
    }
}
#endif
