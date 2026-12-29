import CoreGraphics
import Metal
import Foundation
import Testing
@testable import Loupe

struct SquareHoverTests {
    let tile = CGRect(x: 100, y: 100, width: 100, height: 100)
    let viewport = CGRect(x: 0, y: 0, width: 400, height: 300)

    @Test func expandShowsFullFrameAndClampsToViewport() {
        let sample = SquareHover.Sample(mode: .expand, amount: 1, animating: false)
        for (aspect, expected) in [(2.0, CGRect(x: 50, y: 100, width: 200, height: 100)),
                                   (0.5, CGRect(x: 100, y: 50, width: 100, height: 200)),
                                   (1.0, tile), (8.0, CGRect(x: 0, y: 125, width: 400, height: 50))] {
            #expect(sample.frame(in: tile, aspect: aspect, viewport: viewport) == expected)
        }
        for corner in [tile.offsetBy(dx: -100, dy: -100), tile.offsetBy(dx: 200, dy: 100)] {
            for aspect in [0.25, 0.5, 2, 6] {
                let frame = sample.frame(in: corner, aspect: aspect, viewport: viewport)
                #expect(viewport.contains(frame))
                #expect(abs(frame.width / frame.height - aspect) < 0.001)
            }
        }
    }

    @Test func fitRevealsFullImageWithinTile() {
        let fit = SquareHover.Sample(mode: .fit, amount: 1, animating: false)
        for aspect: CGFloat in [0.5, 2.0] {
            var cell = Cell55(key: "a", rect: tile, caption: .zero, title: "", selected: false, folder: false, cover: true)
            fit.apply(to: &cell, aspect: aspect, viewport: viewport)
            #expect(tile.contains(cell.rect))
            #expect(cell.rect.midX == tile.midX && cell.rect.midY == tile.midY)
            #expect(abs(cell.rect.width / cell.rect.height - aspect) < 0.0001)
        }
    }

    @Test func panShowsBothEdgesWithoutZoomAndStops() throws {
        var hover = SquareHover()
        _ = hover.move(to: "a", mode: .pan, now: 0)
        hover.begin(at: 0)
        for (time, x) in [(0.0, 0.25), (0.65, 0.0), (1.95, 0.5), (2.6, 0.25)] {
            let sample = try #require(hover.sample(for: "a", at: time))
            var cell = Cell55(key: "a", rect: tile, caption: .zero, title: "", selected: false, folder: false, cover: true)
            sample.apply(to: &cell, aspect: 2, viewport: viewport)
            #expect(cell.cropAnchor.x == 2 * x && cell.cropAnchor.y == 2 * x)
            #expect(cell.rect == tile && 1 + 0.035 * cell.hoverAmount == 1)
            #expect(sample.animating == (time < 2.6))
        }
    }

    @Test func passesAndInterruptionsDoNotRestartMotion() throws {
        var hover = SquareHover()
        _ = hover.move(to: "a", mode: .expand, now: 0)
        #expect(hover.sample(for: "a", at: 0.05) == nil)
        _ = hover.move(to: "b", mode: .expand, now: 0.1)
        #expect(hover.departing == nil)
        hover.begin(at: 0.3)
        let midway = try #require(hover.sample(for: "b", at: 0.42))
        #expect(abs(midway.amount - 0.5) < 0.001)
        #expect(hover.move(to: "b", mode: .expand, now: 0.42) == false)
        hover.leave(at: 0.42)
        #expect(hover.sample(for: "b", at: 0.42)?.amount == midway.amount)
        hover.expire(at: 0.61)
        #expect(hover.departing == nil)
        #expect(hover.id == nil)
    }

    @Test func defaultAndMetadataAreIndependent() throws {
        let suite = "grid-test-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(SquareHoverMode.read(defaults) == .expand)
        GridMetadataMode.hover.save(defaults)
        for mode in SquareHoverMode.allCases {
            mode.save(defaults)
            #expect(SquareHoverMode.read(defaults) == mode)
            #expect(GridMetadataMode.read(defaults) == .hover)
        }
        var hover = SquareHover()
        _ = hover.move(to: "a", mode: .off, now: 0)
        hover.begin(at: 0.2)
        #expect(hover.id == "a")
        #expect(hover.sample(for: "a", at: 1) == nil)
    }
}

extension SquareHoverTests {
    @MainActor @Test func rendersBothEdgesOnMetal() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let context = try #require(CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8,
            bytesPerRow: 800, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 50, height: 100))
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: 150, y: 0, width: 50, height: 100))
        let photo = try #require(context.makeImage())
        let atlas = Atlas55()
        let queue = try #require(device.makeCommandQueue())
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb,
            width: 400, height: 300, mipmapped: false)
        descriptor.usage = .renderTarget
        descriptor.storageMode = .shared
        let target = try #require(device.makeTexture(descriptor: descriptor))

        func check(_ mode: SquareHoverMode, amount: CGFloat, x: Int, channel: Int) async throws {
            var cell = Cell55(key: "edges", rect: tile, caption: .zero, title: "", selected: false,
                              folder: false, cover: true, mosaic: photo, photoStyle: true)
            SquareHover.Sample(mode: mode, amount: amount, animating: false)
                .apply(to: &cell, aspect: 2, viewport: viewport)
            let result = await atlas.prepare(size: viewport.size, scale: 1, cells: [cell], text: false)
            let frame = try #require(result)
            let buffer = try #require(queue.makeCommandBuffer())
            let encoded = frame.encode(into: buffer, target: target, viewport: viewport)
            try #require(encoded)
            await withCheckedContinuation { (completion: CheckedContinuation<Void, Never>) in
                buffer.addCompletedHandler { _ in completion.resume() }
                buffer.commit()
            }
            var pixel = [UInt8](repeating: 0, count: 4)
            target.getBytes(&pixel, bytesPerRow: 4, from: MTLRegionMake2D(x, 150, 1, 1), mipmapLevel: 0)
            #expect(pixel[channel] > 240)
            #expect(pixel[0...2].filter { $0 > 20 }.count == 1)
        }
        try await check(.expand, amount: 0, x: 110, channel: 1)
        try await check(.expand, amount: 1, x: 65, channel: 2)
        try await check(.expand, amount: 1, x: 235, channel: 0)
        try await check(.fit, amount: 1, x: 110, channel: 2)
        try await check(.fit, amount: 1, x: 190, channel: 0)
        try await check(.pan, amount: -1, x: 110, channel: 2)
        try await check(.pan, amount: 1, x: 190, channel: 0)
    }
}
