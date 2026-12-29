import AppKit
import Testing
@testable import Loupe

@MainActor struct CompactTabPreviewTests {
    @Test func keepsOnlyTheCurrentPicture() async throws {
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
        tab.show(nil, id: "another", symbol: "photo")
        #expect(tab.picture == nil)
        tab.show(input, id: "late", symbol: "photo")
        tab.stop()
        await Task.yield()
        #expect(tab.picture == nil)
    }
}
