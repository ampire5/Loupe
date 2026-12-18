import AppKit
import ImageIO
import LoupeCore

/// Delay only the image cache so the browser can present real thumbnails first.
struct ColdOpeningReader: FileReading {
    let base: FileReader

    func read(_ url: URL, priority: ReadPriority) async throws -> FileBytes {
        try await Task.sleep(for: .seconds(4))
        return try await base.read(url, priority: priority)
    }

    func stamp(_ url: URL, priority: Int) async throws -> FileStamp {
        try await base.stamp(url, priority: priority)
    }
}

@MainActor extension NativeFolderWindowBench {
    private enum ColdFailure: Error { case check(String) }

    static func checkColdOpening(_ viewer: ViewerWindowController, grid: Native55, host: DirectFolderHost) async throws {
        func wait(_ message: String, until condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(12)
            while !condition(), .now < deadline { try await Task.sleep(for: .milliseconds(25)) }
            guard condition() else { throw ColdFailure.check(message) }
        }
        let transition = viewer.zoomTransit
        grid.testPick()
        try await wait("Cold viewer never opened") { !viewer.isShowingHome }
        // Both old cover deadlines (850 and 1200 ms) have expired, and the image
        // cache intentionally cannot supply a decoded image yet.
        try await Task.sleep(for: .milliseconds(1500))
        guard transition.result == "awaiting", viewer.session.image?.finestResidentLevel == nil,
              host.container.coveringViewer || transition.frames58 > 0 else {
            throw ColdFailure.check("Opening lost its browser/card before the image arrived: \(transition.result)")
        }
        print("Cold opening cover retained", transition.geometry, transition.frames58, transition.live58)
        // A confirmed Metal transition frame contains the selected card. Where
        // Screen Recording is available, also sample its enlarged center.
        if transition.frames58 > 0, let window = viewer.window {
            let point = viewer.viewerView.convert(CGPoint(x: viewer.viewerView.bounds.midX,
                                                           y: viewer.viewerView.bounds.midY), to: nil)
            if let color = await centerPixel(point, windowNumber: window.windowNumber, size: window.frame.size) {
                guard color.z > color.y + 25 else { throw ColdFailure.check("Cold drawable lost the blue fixture: \(color)") }
                print("Cold opening pixel", color)
            } else {
                print("Cold opening capture unavailable; retained Metal receipt checked")
            }
        }
        try await wait("Cold photo was never presented") {
            transition.result == "presented" && viewer.session.image?.finestResidentLevel != nil
        }
        try await wait("Cover remained after presentation") { !host.container.coveringViewer }
        let firstURL = viewer.session.playlist?.current
        viewer.browseFolder(nil)
        try await wait("Could not return from cold viewer") { viewer.isShowingHome && !transition.returning61 }
        // Seek far beyond the viewer's cache neighborhood. Cancel that cold open
        // before the delayed reader finishes, and prove the folder can respond.
        guard let page = host.page else { throw ColdFailure.check("Missing folder page") }
        let frames = grid.frames
        grid.seek(0.8)
        var target: (index: Int, point: CGPoint)?
        try await wait("Could not seek to a confirmed fresh card") {
            let report = grid.report
            guard grid.frames > frames, grid.ready > 0, grid.confirmed62 != nil,
                  (report["lag"] as? Double ?? 1) < 1,
                  let first = report["first"] as? Int, first > 50,
                  let count = report["n"] as? Int, count > 0 else { return false }
            for index in first..<min(first + count, page.total55) {
                guard let id = page.id55(index), page.isAvailable(index),
                      grid.valid62(id), let cell = page.cell55(index, .zero, showName: false, meta: false, cover: false),
                      grid.borrow(cell.key) != nil,
                      let rect = grid.selectedRect(id), grid.bounds.contains(CGPoint(x: rect.midX, y: rect.midY)) else { continue }
                target = (index, grid.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil))
                return true
            }
            return false
        }
        guard let target else { throw ColdFailure.check("Missing confirmed card") }
        print("Cold cancellation picking confirmed card", target.index, grid.topOffset)
        grid.navigate(.outward, at: target.point)
        try await wait("Cold cancellation viewer never opened") {
            !viewer.isShowingHome && viewer.session.playlist?.current != firstURL
        }
        guard transition.result == "awaiting" else { throw ColdFailure.check("Cancellation did not exercise a pending visit") }
        viewer.browseFolder(nil)
        try await wait("Could not cancel pending opening") {
            viewer.isShowingHome && transition.result != "awaiting" && !transition.returning61 && !host.container.coveringViewer
        }
        print("Cold opening and cancellation PASS", transition.receiptMS)
    }

    private static func centerPixel(_ point: CGPoint, windowNumber: Int, size: CGSize) async -> SIMD3<Int>? {
        await Task.detached(priority: .utility) {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
            defer { try? FileManager.default.removeItem(at: url) }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-x", "-o", "-l", String(windowNumber), url.path]
            guard (try? process.run()) != nil else { return nil }
            process.waitUntilExit()
            guard process.terminationStatus == 0,
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  size.width > 0, size.height > 0 else { return nil }
            let x = floor(point.x * CGFloat(image.width) / size.width)
            let y = CGFloat(image.height - 1) - floor(point.y * CGFloat(image.height) / size.height)
            guard let pixel = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)),
                  let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
            var bytes = [UInt8](repeating: 0, count: 4)
            let okay = bytes.withUnsafeMutableBytes { raw -> Bool in
                guard let context = CGContext(data: raw.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                               bytesPerRow: 4, space: space,
                                               bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
                context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                return true
            }
            return okay ? SIMD3(Int(bytes[0]), Int(bytes[1]), Int(bytes[2])) : nil
        }.value
    }
}
