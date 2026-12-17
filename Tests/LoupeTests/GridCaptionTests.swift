import Foundation
import Metal
import Testing
@testable import Loupe

@MainActor struct GridCaptionTests {
    @Test func parkedAtlasKeepsVisibleNames() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let atlas = Atlas55()
        var cells = [Cell55]()
        for i in 0..<32 {
            let rect = CGRect(x: (i % 8) * 120, y: (i / 8) * 100, width: 110, height: 70)
            cells.append(Cell55(key: String(i), jpeg: nil, rect: rect,
                                caption: CGRect(x: rect.minX, y: rect.maxY, width: 110, height: 18),
                                title: "Photo \(i)", selected: false, folder: false, cover: false))
        }
        func frame() async throws -> PreparedGrid60 {
            let result = await atlas.prepare(size: CGSize(width: 960, height: 400), scale: 2, cells: cells, text: true)
            return try #require(result)
        }
        var grid = try await frame()
        #expect(grid.hasDeferredText)
        for _ in cells where grid.hasDeferredText { grid = try await frame() }
        #expect(!grid.hasDeferredText)
        #expect(grid.retainedBytes > 0)
        atlas.clear(keepingCaptions: true)
        let returned = try await frame()
        #expect(!returned.hasDeferredText)
        #expect(returned.retainedBytes == grid.retainedBytes)
    }
}
