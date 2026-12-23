@testable import LoupeRender
import LoupeCore
import CoreGraphics
import Metal
import simd
import Testing

@Suite(.serialized) struct PhotoTransitionCompositeTests {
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

    @Test func differentICCProfilesConvertThePreviousPhotoInLinearLight() async throws {
        let srgb = try #require(CGColorSpace(name:CGColorSpace.sRGB))
        let p3 = try #require(CGColorSpace(name:CGColorSpace.displayP3))
        let adobe = try #require(CGColorSpace(name:CGColorSpace.adobeRGB1998))
        let code: [UInt8] = [45,120,200,255, 190,30,80,255, 128,128,128,255]
        let converter = try PhotoTransitionComposite.ColorConversion(device:context.device)
        for (from,to) in [(srgb,p3),(p3,srgb),(srgb,adobe),(adobe,p3)] {
            let sourceCurve = ColorCurve.of(from), targetCurve = ColorCurve.of(to)
            let sourceTables = try #require(CurveTables(curve:sourceCurve,device:context.device))
            let targetTables = try #require(CurveTables(curve:targetCurve,device:context.device))
            let a = try surface(code,width:3,height:1)
            let b = try surface(Array(repeating:0,count:12),width:3,height:1)
            let matrix = try #require(PairColorSpace.matrix(from:from,to:to))
            let commands = try #require(context.queue.makeCommandBuffer())
            try #require(converter.encode(source:a,target:b,matrix:matrix,from:sourceTables.photoTransfer,
                                         to:targetTables.photoTransfer,commands:commands))
            commands.commit()
            let bytes = try await TestImages.readTexture(b,context:context)
            for i in stride(from:0,to:code.count,by:4) {
                let light = matrix * SIMD3(sourceCurve.decode(Float(code[i+2])/255),
                                           sourceCurve.decode(Float(code[i+1])/255),
                                           sourceCurve.decode(Float(code[i])/255))
                let expected = [light.z,light.y,light.x].map { Int((targetCurve.encode($0)*255).rounded()) }
                #expect(bytes[i+3] == 255)
                for j in 0..<3 { #expect(abs(Int(bytes[i+j])-expected[j]) <= 2) }
            }
        }
    }

    @Test func dissolveIsLinearAndKeepsBothEndpoints() async throws {
        let old: [UInt8] = [
            255, 255, 255, 255, 255, 0, 0, 255, 0, 0, 0, 255,
            0, 255, 0, 255, 0, 0, 255, 255, 255, 0, 0, 255,
        ]
        let incoming: [UInt8] = [
            0, 0, 0, 255, 0, 255, 0, 255, 255, 255, 255, 255,
            0, 255, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255,
        ]
        // Linear-light midpoint maps to 188 in encoded sRGB. Alpha stays opaque, including on the background.
        let midpoint: [UInt8] = [
            188, 188, 188, 255, 188, 188, 0, 255, 188, 188, 188, 255,
            0, 255, 0, 255, 188, 0, 188, 255, 255, 0, 0, 255,
        ]
        let history = try surface(old, width: 3, height: 2)
        let pipeline = try PhotoTransitionComposite.makeDissolvePipeline(device: context.device, pixelFormat: .bgra8Unorm_srgb)
        let cases: [(Float, [UInt8])] = [(0, old), (0.5, midpoint), (1, incoming)]
        for (fraction, expected) in cases {
            let target = try surface(incoming, width: 3, height: 2)
            let commands = try #require(context.queue.makeCommandBuffer())
            try #require(PhotoTransitionComposite.encodeDissolve(outgoing: history, target: target,
                                                                 fraction: fraction, pipeline: pipeline, commands: commands))
            commands.commit()
            let bytes = try await TestImages.readTexture(target, context: context)
            if fraction == 0.5 {
                #expect(bytes.count == expected.count)
                #expect(zip(bytes, expected).allSatisfy { pair in abs(Int(pair.0) - Int(pair.1)) <= 1 })
            } else {
                #expect(bytes == expected)
            }
        }
    }

    @Test func ordinaryDissolveIsUniformAcrossLinearAndICCFrames() async throws {
        let w = 96, h = 48
        let history = try surface(Array(repeating:255,count:w*h*4),width:w,height:h)
        let pipeline = try PhotoTransitionComposite.makeDissolvePipeline(device:context.device,pixelFormat:.bgra8Unorm_srgb)
        let dark = Array(repeating:[UInt8](arrayLiteral:0,0,0,255),count:w*h).flatMap { $0 }
        let ordinary = try surface(dark,width:w,height:h)
        let blend = try #require(context.queue.makeCommandBuffer())
        try #require(PhotoTransitionComposite.encodeDissolve(outgoing:history,target:ordinary,
            fraction:0.5,pipeline:pipeline,commands:blend))
        blend.commit()
        let linear = try await TestImages.readTexture(ordinary,context:context)
        #expect((180...195).contains(linear[0]))
        #expect(stride(from:0,to:linear.count,by:4).allSatisfy { linear[$0] == linear[0] })
        let adobe = try #require(CGColorSpace(name:CGColorSpace.adobeRGB1998))
        let tables = try #require(CurveTables(curve:ColorCurve.of(adobe),device:context.device))
        let transfer = try #require(tables.photoTransfer)
        let icc = try PhotoPort.makeTableDissolve(device:context.device)
        let target = try surface(dark,width:w,height:h)
        let incoming = try surface(dark,width:w,height:h)
        let commands = try #require(context.queue.makeCommandBuffer())
        try #require(PhotoPort.encode(outgoing:history,incoming:incoming,target:target,
            fraction:0.5,transfer:transfer,pipeline:icc,commands:commands))
        commands.commit()
        let pixels = try await TestImages.readTexture(target,context:context)
        #expect((180...195).contains(pixels[0]))
        #expect(stride(from:0,to:pixels.count,by:4).allSatisfy { pixels[$0] == pixels[0] })
    }

    @Test func slideReplacesOnlyTheOutgoingSideInBothDirections() async throws {
        let width = 6, height = 2
        let old: [[UInt8]] = (0..<(width * height)).map { [UInt8($0 * 13), 90, 60, 255] }
        let shiftedIncoming: [[UInt8]] = (0..<(width * height)).map { [17, UInt8($0 * 17), 220, 255] }
        let history = try surface(old.flatMap { $0 }, width: width, height: height)
        for shift in [-width, -2, 0, 2, width] {
            let target = try surface(shiftedIncoming.flatMap { $0 }, width: width, height: height)
            let commands = try #require(context.queue.makeCommandBuffer())
            try #require(PhotoTransitionComposite.encodeSlide(outgoing: history, target: target, shift: shift, commands: commands))
            commands.commit()
            let bytes = try await TestImages.readTexture(target, context: context)
            let expected = (0..<(width * height)).flatMap { index in
                let column = index % width
                if shift > 0 && column < shift { return old[index + width - shift] }
                if shift < 0 && column >= width + shift { return old[index - width - shift] }
                return shiftedIncoming[index]
            }
            #expect(bytes == expected, "shift \(shift)")
        }
    }

    @Test func incompatibleSurfaceLeavesTheIncomingFrameUntouched() async throws {
        let history = try surface([255, 255, 255, 255], width: 1, height: 1)
        let incoming: [UInt8] = [31, 63, 24, 255, 95, 10, 78, 255]
        let target = try surface(incoming, width: 2, height: 1)
        let commands = try #require(context.queue.makeCommandBuffer())
        let pipeline = try PhotoTransitionComposite.makeDissolvePipeline(device: context.device, pixelFormat: .bgra8Unorm_srgb)
        #expect(!PhotoTransitionComposite.encodeDissolve(outgoing: history, target: target,
                                                         fraction: 0.5, pipeline: pipeline, commands: commands))
        #expect(!PhotoTransitionComposite.encodeSlide(outgoing: history, target: target, shift: 1, commands: commands))
        commands.commit()
        let bytes = try await TestImages.readTexture(target, context: context)
        #expect(bytes == incoming)
    }
}
