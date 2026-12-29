import LoupeCore
@testable import LoupeRender
import CoreGraphics
import Metal
import Testing

@Suite(.serialized) struct PhotoPortTests {
    private let context = MetalContext.shared

    /// Upload encoded BGRA without filtering or colour conversion, as if the two plain frames had been drawn.
    private func surface(_ pixels: [UInt8], width: Int, height: Int) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb,
            width: width, height: height, mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = [.renderTarget, .shaderRead, .pixelFormatView]
        let texture = try #require(context.device.makeTexture(descriptor: descriptor))
        let rowLength = width * 4
        let bytesPerRow = (rowLength + 255) & ~255
        var storage = [UInt8](repeating: 0, count: bytesPerRow * height)
        for row in 0..<height {
            storage.replaceSubrange((row * bytesPerRow)..<(row * bytesPerRow + rowLength),
                                    with: pixels[(row * rowLength)..<((row + 1) * rowLength)])
        }
        let buffer = try #require(storage.withUnsafeBytes { bytes in
            bytes.baseAddress.flatMap { context.device.makeBuffer(bytes: $0, length: bytes.count, options: .storageModeShared) }
        })
        let commands = try #require(context.queue.makeCommandBuffer())
        let blit = try #require(commands.makeBlitCommandEncoder())
        blit.copy(from: buffer, sourceOffset: 0, sourceBytesPerRow: bytesPerRow, sourceBytesPerImage: storage.count,
                  sourceSize: MTLSize(width: width, height: height, depth: 1), to: texture,
                  destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding()
        commands.commit()
        return texture
    }

    // An asymmetric subject moves against a dark background. Distinct details make the
    // scene suitable for both global alignment and local correspondence.
    private func photograph(offsetX: Int, offsetY: Int, width: Int, height: Int) -> [UInt8] {
        var bytes = [UInt8]()
        for y in 0..<height {
            for x in 0..<width {
                let u = x - offsetX, v = y - offsetY
                let pixels: [UInt8]
                if (u - 29) * (u - 29) * 4 + (v - 32) * (v - 32) * 3 < 2300
                    || ((28..<68).contains(u) && (25..<43).contains(v)) {
                    if (20..<31).contains(u) && (24..<35).contains(v) {
                        pixels = [20, 210, 250, 255]
                    } else if (39..<55).contains(u) && (32..<45).contains(v) {
                        pixels = [235, 70, 28, 255]
                    } else {
                        let detail = UInt8((u * u + v * v) % 35)
                        pixels = [95 + detail, 155 + detail, 210 + detail, 255]
                    }
                } else {
                    let shade = UInt8(18 + (x + y) % 9)
                    pixels = [shade, shade, shade, 255]
                }
                bytes.append(contentsOf: pixels)
            }
        }
        return bytes
    }

    @Test(arguments: PhotoPort.allCases, [false, true])
    func effectKeepsEndpointsAndChangesMidpoint(_ mode: PhotoPort, _ table: Bool) async throws {
        let width = 128, height = 96
        let old = photograph(offsetX: 10, offsetY: 9, width: width, height: height)
        let incoming = photograph(offsetX: 43, offsetY: 20, width: width, height: height)
        let history = try surface(old, width: width, height: height)
        let warp = try mode.makePipeline(device: context.device, table: table)
        let curve = ColorCurve.of(try #require(CGColorSpace(name: CGColorSpace.adobeRGB1998)))
        let transfer = try #require(context.curveTables(for: curve)?.photoTransfer)
        let pipeline = try PhotoTransitionComposite.makeDissolvePipeline(
            device: context.device, pixelFormat: .bgra8Unorm_srgb)
        let dissolve = try surface(incoming, width: width, height: height)
        let baselineCommands = try #require(context.queue.makeCommandBuffer())
        try #require(PhotoTransitionComposite.encodeDissolve(outgoing: history, target: dissolve,
                                                               fraction: 0.5, pipeline: pipeline, commands: baselineCommands))
        baselineCommands.commit()
        let baseline = try await TestImages.readTexture(dissolve, context: context)

        // The renderer supplies the plain incoming frame anew at every fraction.
        let target = try surface(incoming, width: width, height: height)
        for fraction: Float in [0, 0.25, 0.5, 0.75, 1] {
            let fresh = try surface(incoming, width: width, height: height)
            let commands = try #require(context.queue.makeCommandBuffer())
            try #require(PhotoPort.encode(outgoing: history, incoming: fresh, target: target,
                                     fraction: fraction, transfer: table ? transfer : nil, pipeline: warp, commands: commands))
            commands.commit()
            let result = try await TestImages.readTexture(target, context: context)
            try #require(result.count == old.count)
            #expect(stride(from: 3, to: result.count, by: 4).allSatisfy { result[$0] == 255 })
            if fraction == 0 {
                #expect(result == old)
            } else if fraction == 1 {
                #expect(result == incoming)
            } else if fraction == 0.5 {
                let changedPixels = stride(from: 0, to: result.count, by: 4).filter { i in
                    (i..<(i + 3)).contains { abs(Int(result[$0]) - Int(baseline[$0])) >= 12 }
                }.count
                #expect(changedPixels > width * height / 100,
                        "A visible region differs from the uniform dissolve")
            }
        }
    }

    @Test func tableDissolveUsesProfileLight() async throws {
        let curve = ColorCurve.of(try #require(CGColorSpace(name: CGColorSpace.adobeRGB1998)))
        let transfer = try #require(context.curveTables(for: curve)?.photoTransfer)
        let pipeline = try PhotoPort.makeTableDissolve(device: context.device)
        let black = try surface([0, 0, 0, 255], width: 1, height: 1)
        let white = try surface([255, 255, 255, 255], width: 1, height: 1)
        for fraction: Float in [0, 0.01, 0.5, 1] {
            let output = try surface([0, 0, 0, 255], width: 1, height: 1)
            let buffer = try #require(context.queue.makeCommandBuffer())
            try #require(PhotoPort.encode(outgoing: black, incoming: white, target: output, fraction: fraction,
                                          transfer: transfer, pipeline: pipeline, commands: buffer))
            buffer.commit()
            let bytes = try await TestImages.readTexture(output, context: context)
            let expected = Int((curve.encode(fraction) * 255).rounded())
            #expect(bytes.prefix(3).allSatisfy { abs(Int($0) - expected) <= 1 })
            #expect(bytes.last == 255)
        }
    }

    @Test(arguments: [false, true], [false, true])
    func opticalFlowUsesOnePairAndPreservesEndpoints(_ raw: Bool, _ table: Bool) async throws {
        let width = 129, height = 97
        let old = photograph(offsetX: 4, offsetY: 3, width: width, height: height)
        let incoming = photograph(offsetX: 23, offsetY: 10, width: width, height: height)
        let history = try surface(old, width: width, height: height)
        let next = try surface(incoming, width: width, height: height)
        let target = try surface(incoming, width: width, height: height)
        let flow = try PhotoOpticalFlow(device: context.device)
        let commands = try #require(context.queue.makeCommandBuffer())
        let curve = ColorCurve.of(try #require(CGColorSpace(name: CGColorSpace.adobeRGB1998)))
        let transfer = try #require(context.curveTables(for: curve)?.photoTransfer)
        let result = try #require(flow.analyze(outgoing: history, incoming: next, options: .init(),
                                               transfer: table ? transfer : nil, commands: commands))
        try #require(flow.encode(result, target: target, fraction: 0, raw: raw, commands: commands))
        commands.commit()
        #expect(try await TestImages.readTexture(target, context: context) == old)
        let middle = try #require(context.queue.makeCommandBuffer())
        try #require(flow.encode(result, target: target, fraction: 0.5, raw: raw, commands: middle))
        middle.commit()
        let warped = try await TestImages.readTexture(target, context: context)
        let dissolve = try surface(incoming, width: width, height: height)
        let pipeline = try PhotoTransitionComposite.makeDissolvePipeline(device: context.device, pixelFormat: .bgra8Unorm_srgb)
        let baseline = try #require(context.queue.makeCommandBuffer())
        try #require(PhotoTransitionComposite.encodeDissolve(outgoing: history, target: dissolve, fraction: 0.5,
                                                               pipeline: pipeline, commands: baseline))
        baseline.commit()
        let plain = try await TestImages.readTexture(dissolve, context: context)
        #expect(warped != plain)
        let final = try #require(context.queue.makeCommandBuffer())
        try #require(flow.encode(result, target: target, fraction: 1, raw: raw, commands: final))
        final.commit()
        #expect(try await TestImages.readTexture(target, context: context) == incoming)
    }

}
