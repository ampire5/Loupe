import Metal
import simd

/// Dissolve blends in the tagged surface's linear RGB. Slide copies exact, already tagged output pixels.
package enum PhotoTransitionComposite {
    package struct ColorConversion {
        let srgb: MTLRenderPipelineState
        let table: MTLRenderPipelineState

        package init(device: MTLDevice) throws {
            let source = """
                #include <metal_stdlib>
                using namespace metal;
                \(PhotoTransfer.shader)
                vertex float4 convertVertex(uint i [[vertex_id]]) {
                    return float4(i == 1 ? 3.0f : -1.0f, i == 2 ? 3.0f : -1.0f, 0.0f, 1.0f);
                }
                fragment float4 convertPhoto(float4 position [[position]],
                    texture2d<float, access::read> image [[texture(0)]],
                    texture1d<float> decode [[texture(10)]], texture1d<float> encode [[texture(11)]],
                    constant float3x3& matrix [[buffer(0)]]) {
                    float3 light = image.read(uint2(position.xy)).rgb;
                    if (!is_null_texture(decode)) light = photoLookup(decode, light);
                    light = saturate(matrix * light);
                    if (!is_null_texture(encode)) light = photoLookup(encode, sqrt(light));
                    return float4(light, 1.0f);
                }
                """
            let library = try device.makeLibrary(source: source, options: nil)
            func pipeline(_ format: MTLPixelFormat) throws -> MTLRenderPipelineState {
                let descriptor = MTLRenderPipelineDescriptor()
                descriptor.label = "Photo transition colour conversion"
                descriptor.vertexFunction = library.makeFunction(name: "convertVertex")
                descriptor.fragmentFunction = library.makeFunction(name: "convertPhoto")
                descriptor.colorAttachments[0]!.pixelFormat = format
                return try device.makeRenderPipelineState(descriptor: descriptor)
            }
            srgb = try pipeline(.bgra8Unorm_srgb)
            table = try pipeline(.bgra8Unorm)
        }

        package func encode(source: MTLTexture, target: MTLTexture, matrix: simd_float3x3,
                            from: PhotoTransfer?, to: PhotoTransfer?, commands: MTLCommandBuffer) -> Bool {
            guard PhotoTransitionComposite.matches(source,target),
                  let input = from == nil ? source : source.makeTextureView(pixelFormat:.bgra8Unorm),
                  let output = to == nil ? target : target.makeTextureView(pixelFormat:.bgra8Unorm) else { return false }
            let descriptor = MTLRenderPassDescriptor()
            descriptor.colorAttachments[0].texture = output
            descriptor.colorAttachments[0].loadAction = .dontCare
            descriptor.colorAttachments[0].storeAction = .store
            guard let render = commands.makeRenderCommandEncoder(descriptor: descriptor) else { return false }
            render.label = "Convert previous photo to incoming ICC space"
            render.setRenderPipelineState(to == nil ? srgb : table)
            render.setFragmentTexture(input,index:0)
            render.setFragmentTexture(from?.forward,index:10)
            render.setFragmentTexture(to?.inverse,index:11)
            var matrix = matrix
            render.setFragmentBytes(&matrix,length:MemoryLayout<simd_float3x3>.stride,index:0)
            render.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
            render.endEncoding()
            return true
        }
    }

    package static func makeDissolvePipeline(device: MTLDevice, pixelFormat: MTLPixelFormat) throws -> MTLRenderPipelineState {
        let source = """
            #include <metal_stdlib>
            using namespace metal;
            vertex float4 photoTransitionVertex(uint index [[vertex_id]]) {
                return float4(index == 1 ? 3.0f : -1.0f, index == 2 ? 3.0f : -1.0f, 0.0f, 1.0f);
            }
            fragment float4 photoTransitionDissolve(float4 position [[position]],
                                                    texture2d<float, access::read> outgoing [[texture(0)]],
                                                    constant float& opacity [[buffer(0)]]) {
                return float4(outgoing.read(uint2(position.xy)).rgb, opacity);
            }
            """
        let library = try device.makeLibrary(source: source, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Linear photo dissolve"
        descriptor.vertexFunction = library.makeFunction(name: "photoTransitionVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "photoTransitionDissolve")
        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = pixelFormat
        attachment.isBlendingEnabled = true
        attachment.sourceRGBBlendFactor = .sourceAlpha
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.writeMask = [.red, .green, .blue]    // keep the already opaque target alpha
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }

    package static func encodeDissolve(outgoing: MTLTexture, target: MTLTexture, fraction: Float,
                               pipeline: MTLRenderPipelineState, commands: MTLCommandBuffer) -> Bool {
        guard fraction.isFinite, (0...1).contains(fraction), matches(outgoing, target) else { return false }
        if fraction == 1 { return true }
        if fraction == 0 { return encodeSlide(outgoing: outgoing, target: target, shift: target.width, commands: commands) }
        let descriptor = MTLRenderPassDescriptor()
        let attachment = descriptor.colorAttachments[0]!
        attachment.texture = target
        attachment.loadAction = .load
        attachment.storeAction = .store
        guard let render = commands.makeRenderCommandEncoder(descriptor: descriptor) else { return false }
        render.label = "Dissolve previous photo"
        render.setRenderPipelineState(pipeline)
        render.setFragmentTexture(outgoing, index: 0)
        var opacity = 1 - fraction
        render.setFragmentBytes(&opacity, length: MemoryLayout<Float>.size, index: 0)
        render.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        render.endEncoding()
        return true
    }

    /// A positive shift moves the incoming photo right and the outgoing photo left.
    package static func encodeSlide(outgoing: MTLTexture, target: MTLTexture, shift: Int, commands: MTLCommandBuffer) -> Bool {
        guard matches(outgoing, target), (-target.width...target.width).contains(shift) else { return false }
        if shift == 0 { return true }
        guard let blit = commands.makeBlitCommandEncoder() else { return false }
        blit.label = "Slide previous photo"
        blit.copy(from: outgoing, sourceSlice: 0, sourceLevel: 0,
                  sourceOrigin: MTLOrigin(x: shift > 0 ? outgoing.width - shift : 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: abs(shift), height: target.height, depth: 1),
                  to: target, destinationSlice: 0, destinationLevel: 0,
                  destinationOrigin: MTLOrigin(x: shift > 0 ? 0 : target.width + shift, y: 0, z: 0))
        blit.endEncoding()
        return true
    }

    private static func matches(_ outgoing: MTLTexture, _ target: MTLTexture) -> Bool {
        outgoing.width == target.width && outgoing.height == target.height && outgoing.pixelFormat == target.pixelFormat
    }
}
