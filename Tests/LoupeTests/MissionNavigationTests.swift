import AppKit
import EverythingCore
import Testing
@testable import Loupe

struct IndexedFolderTests {
    @Test func resolvesOnlyMappedFoldersOnConnectedShares() {
        let mapped = PathMapping(windowsRoot: "X:", shareURL: "smb://example.test/photos", mountPath: "/old")
        let nested = PathMapping(windowsRoot: "X:\\Other", shareURL: "smb://example.test/other", mountPath: "/old2")
        let folder = SearchResult(type: "folder", name: "Winter", path: "X:\\Trips")
        let source = [folder, folder, SearchResult(type: "file", name: "a.jpg", path: "X:\\Trips"),
                      SearchResult(type: "folder", name: "New", path: "X:\\Other"),
                      SearchResult(type: "folder", name: "..", path: "X:\\Trips"),
                      SearchResult(type: "folder", name: "Wrong", path: "Z:\\Trips")]
        let urls = IndexedFolderSearch.resolve(source, mappings: [mapped, nested],
                                               shares: [("/Volumes/Connected", "smb://example.test/photos")])
        #expect(urls.map(\.path) == ["/Volumes/Connected/Trips/Winter"])
        #expect(IndexedFolderSearch.resolve(source, mappings: [mapped], shares: []).isEmpty)
    }

    @Test func whitespaceDoesNotStartASearch() async throws {
        let results = try await IndexedFolderSearch.folders(matching: "   ")
        #expect(results.isEmpty)
    }
}

@MainActor struct CompactTabPreviewTests {
    @Test func keepsOnlyTheCurrentPictureAndLeavesMouseEventsToAppKit() async throws {
        _ = NSApplication.shared
        let tab = CompactTabPreview()
        let context = try #require(CGContext(data: nil, width: 140, height: 96, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let input = try #require(context.makeImage())
        tab.show(input, id: "original", symbol: "photo")
        tab.show(nil, id: "different", symbol: "folder")
        #expect(tab.picture == nil)
        tab.show(input, id: "current", symbol: "photo")
        let deadline = ContinuousClock.now + .seconds(2)
        while tab.picture == nil && .now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        if FolderShell67.enabled {
            #expect(tab.picture?.width == input.width)
            #expect(tab.picture?.height == input.height)
        } else {
            #expect(tab.picture?.width == 202)
            #expect(tab.picture?.height == 144)
        }
        #expect(tab.hitTest(.zero) == nil)
        tab.show(nil, id: "another", symbol: "photo")
        #expect(tab.picture == nil)
        tab.show(input, id: "late", symbol: "photo")
        tab.stop()
        await Task.yield()
        #expect(tab.picture == nil)
    }
}
