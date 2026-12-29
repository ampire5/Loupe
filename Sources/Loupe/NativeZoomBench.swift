import AppKit
import LoupeCore

extension NativeFolderWindowBench {
    private enum NeighborCheckError: Error { case failed(String) }

    @MainActor static func checkZoom(_ viewer: ViewerWindowController, folder: URL) async throws {
        func require(_ condition: Bool, _ label: String) throws {
            if !condition { throw NeighborCheckError.failed(label) }
        }
        func wait(_ label: String, _ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(8)
            while !condition(), .now < deadline { try await Task.sleep(for: .milliseconds(25)) }
            if !condition() {
                print("Neighbor state", viewer.viewerView.neighbors.isActive,
                      viewer.window?.isKeyWindow as Any, viewer.session.neighborVisible?.count as Any,
                      viewer.isShowingHome, viewer.session.image != nil)
            }
            try require(condition(), "Timeout at \(label)")
        }
        guard let host = viewer.directFolder, let grid = host.page.native55 else {
            throw NeighborCheckError.failed("Missing folder grid")
        }
        let transit = viewer.zoomTransit
        let neighbors = viewer.viewerView.neighbors
        try await wait("folder ready to open") { grid.confirmed62 != nil && grid.ready > 0 }
        grid.testPick()
        try await wait("photo loaded") {
            !viewer.isShowingHome && viewer.session.image != nil && transit.result == "presented"
        }
        guard let photo = viewer.session.playlist?.current else {
            throw NeighborCheckError.failed("Missing displayed photo")
        }
        let destination = BrowseTarget.location(for: photo)
        try require(photo.deletingLastPathComponent().quicklyStandardized == folder.quicklyStandardized,
                    "Viewer opened outside fixture folder")
        NSApp.activate()
        viewer.window?.makeKeyAndOrderFront(nil)
        try await wait("viewer foreground") {
            viewer.window?.isKeyWindow == true && viewer.window?.occlusionState.contains(.visible) == true
        }
        print("Neighbor input", viewer.session.playlist?.files.count ?? -1,
              viewer.session.playlist?.isSourceOrdered as Any, viewer.viewerView.bounds.size)
        neighbors.toggle()
        try require(neighbors.isActive, "Neighbor activation rejected")
        try await wait("neighbor grid presented") { neighbors.hasPresentedGrid }
        try require(neighbors.isActive && !viewer.isShowingHome && viewer.session.playlist?.current == photo,
                    "Neighbor view altered the viewer's selection")
        guard let browse = neighbors.onBrowseFolder else {
            throw NeighborCheckError.failed("Missing neighbor Browse Folder action")
        }
        let frames = grid.frames
        let began = CACurrentMediaTime()
        browse()
        try await wait("neighbor to folder") {
            viewer.isShowingHome && !transit.returning61 && grid.frames > frames &&
                host.page.native55 === grid && grid.confirmed62 != nil && grid.ready > 0 &&
                host.location == destination.location && host.browserSelection == destination.select &&
                !neighbors.isActive && viewer.filmstripHidden
        }
        try require(!neighbors.hasPresentedGrid && host.page.total55 == 260,
                    "Neighbor grid or wrong listing remained after returning to folder")
        print("Neighbor to folder PASS", "round trip ms", Int((CACurrentMediaTime() - began) * 1000))
        fflush(nil)
    }
}
