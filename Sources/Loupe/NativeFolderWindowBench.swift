import AppKit
import LoupeCore
import LoupeRender
import WebKit

/// An opt-in check on an active display. Never touch the user's library.
@MainActor enum NativeFolderWindowBench {
    private enum Failure: Error { case check(Int, String) }

    static func run() async throws {
        func require<T>(_ value: T?, line: Int = #line) throws -> T {
            guard let value else { throw Failure.check(line, "Missing value") }
            return value
        }
        func check(_ value: Bool, _ label: String = "", line: Int = #line) throws {
            if !value { throw Failure.check(line, label) }
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await Task.detached {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard let png = Data(base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=") else { throw Failure.check(#line, "PNG") }
            for index in 0..<260 { try png.write(to: folder.appendingPathComponent("photo\(index).png")) }
        }.value
        let reader = FileReader(threads: 1)
        let thumbnails = ThumbnailStore(directory: nil, reader: reader, thumbSize: 320, limitBytes: 0)
        // Match the application notification path, including images generated after demand.
        await thumbnails.setOnThumbnail { url in
            Task { @MainActor in NotificationCenter.default.post(name: .thumbnailChanged, object: url) }
        }
        let viewer = ViewerWindowController(cache: ImageCache(loader: MetalPyramidLoader(), reader: reader),
            thumbnails: thumbnails, thumbnailsReady: nil, positions: FolderPositions(database: nil),
            folderSettings: FolderSettings(database: nil), recent: nil)
        let registry = WindowRegistry()
        registry.add(viewer)
        let window = try require(viewer.window)
        defer { registry.isQuitting = true; window.close() }
        viewer.missionSessions = MissionTabSessions(folder: folder)
        viewer.webFilePilotEnabled = true
        viewer.useDirectFolders = true
        window.setContentSize(NSSize(width: 1040, height: 720))
        window.center()
        window.level = .floating
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        NSApp.activate()
        viewer.startBrowsing(folder)
        viewer.browserVisibilityChanged(true)
        let host = try require(viewer.directFolder)
        let page = try require(host.page)
        func wait(_ label: String, _ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(8)
            while !condition(), .now < deadline { try await Task.sleep(for: .milliseconds(25)) }
            if !condition() { print("Surface", page.native55?.report as Any, page.metrics) }
            try check(condition(), "Timeout at \(label), count \(page.total55), frames \(page.native55?.frames ?? 0), ready \(page.native55?.ready ?? 0), visible \(window.occlusionState.contains(.visible))")
        }
        print("Starting listing"); fflush(nil)
        try await wait("listing") { page.ready && page.total55 == 260 }
        try await wait("Metal") { page.native55?.confirmed62 != nil && (page.native55?.ready ?? 0) > 0 }
        let grid = try require(page.native55)
        _ = try await page.web.evaluateJavaScript("layout=()=>{throw Error('DOM layout')};render=()=>{};void 0")
        grid.focus()
        try check(page.hasGridFocus)
        for fraction in [0.8, 0.2, 0.95, 0.0] {
            let previous = grid.frames
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            grid.seek(fraction)
            print("Native seek CPU µs", Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1000)
            fflush(nil)
            try await wait("scroll") { grid.frames > previous && grid.ready > 0 && (grid.report["lag"] as? Double ?? 1) < 1 }
        }
        let before = grid.frames
        host.webSize = host.webSize > 180 ? 120 : 250
        try await wait("scale") { grid.frames > before && grid.ready > 0 && (grid.report["lag"] as? Double ?? 1) < 1 }
        try await Task.sleep(for: .milliseconds(100))
        grid.activate(0, double: false)
        try await wait("selection") { page.primary55 != nil }
        try check(page.peakWindow <= 240)
        let dom = try await page.web.evaluateJavaScript("cards.size") as? Int
        try check(dom == 0 && page.webFolderRanges == 0, "Unexpected web demand")
        print("Native grid PASS", "peak", page.peakWindow, "frames", grid.frames, "DOM", dom ?? -1, "web ranges", page.webFolderRanges)
    }
}
