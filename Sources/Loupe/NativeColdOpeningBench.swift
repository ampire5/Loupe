import AppKit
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
}
