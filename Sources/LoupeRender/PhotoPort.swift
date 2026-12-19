import Metal

/// Adapted from MTTransitions. See third_party/MTTransitions for authors and MIT license.
/// Both inputs have already been framed and tagged by the page renderer.
package enum PhotoPort: String, Sendable, CaseIterable {
    case morph = "Morph", dreamy = "Dreamy", crossWarp = "CrossWarp"

    package func makePipeline(device: MTLDevice) throws -> MTLRenderPipelineState {
        let library = try device.makeLibrary(source: Self.source, options: nil)
        let d = MTLRenderPipelineDescriptor()
        d.label = rawValue
        d.vertexFunction = library.makeFunction(name: "transitionVertex")
        d.fragmentFunction = library.makeFunction(name: rawValue + "Fragment")
        d.colorAttachments[0].pixelFormat = .bgra8Unorm_srgb
        d.colorAttachments[0].writeMask = .all
        return try device.makeRenderPipelineState(descriptor: d)
    }

    package static func encode(outgoing: MTLTexture, incoming: MTLTexture, target: MTLTexture,
                               fraction: Float, pipeline: MTLRenderPipelineState, commands: MTLCommandBuffer) -> Bool {
        guard (0...1).contains(fraction), target.pixelFormat == .bgra8Unorm_srgb,
              [incoming, outgoing].allSatisfy({ $0.width == target.width && $0.height == target.height &&
                  $0.pixelFormat == target.pixelFormat && $0 !== target }) else { return false }
        let pass = MTLRenderPassDescriptor()
        let attachment = pass.colorAttachments[0]!
        attachment.texture = target
        attachment.loadAction = .dontCare
        attachment.storeAction = .store
        guard let r = commands.makeRenderCommandEncoder(descriptor: pass) else { return false }
        r.setRenderPipelineState(pipeline)
        r.setFragmentTexture(outgoing, index: 0)
        r.setFragmentTexture(incoming, index: 1)
        var t = fraction
        r.setFragmentBytes(&t, length: 4, index: 0)
        r.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        r.endEncoding()
        return true
    }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    vertex float4 transitionVertex(uint i [[vertex_id]]) {
        return float4(i==1?3.f:-1.f,i==2?3.f:-1.f,0,1);
    }

    // Author: paniq
    // License: MIT

    fragment float4 MorphFragment(float4 position [[position]],
        texture2d<float> fromTexture [[texture(0)]], texture2d<float> toTexture [[texture(1)]],
        constant float &progress [[buffer(0)]]) {
        float2 uv = position.xy / float2(fromTexture.get_width(), fromTexture.get_height());
        constexpr float strength = 0.1;
        float4 ca = fromTexture.sample(s, uv);
        float4 cb = toTexture.sample(s, uv);
        float2 oa = (((ca.rg + ca.b) * 0.5) * 2.0 - 1.0);
        float2 ob = (((cb.rg + cb.b) * 0.5) * 2.0 - 1.0);
        float2 oc = mix(oa, ob, 0.5) * strength;

        float w0 = progress;
        float w1 = 1.0 - w0;
        return mix(fromTexture.sample(s, uv + oc * w0),
                   toTexture.sample(s, uv - oc * w1),
                   progress);
    }

    // Author: mikolalysenko
    // License: MIT

    float2 offset(float progress, float x, float theta) {
        float shifty = 0.03 * progress * cos(10.0*(progress + x));
        return float2(0, shifty);
    }

    fragment float4 DreamyFragment(float4 position [[position]],
        texture2d<float> fromTexture [[texture(0)]], texture2d<float> toTexture [[texture(1)]],
        constant float &progress [[buffer(0)]]) {
        float2 uv = position.xy / float2(fromTexture.get_width(), fromTexture.get_height());
        return mix(fromTexture.sample(s, uv + offset(progress, uv.x, 0.0)),
                   toTexture.sample(s, uv + offset(1.0-progress, uv.x, 3.14)),
                   progress);
    }

    // Author: Eke Péter <peterekepeter@gmail.com>
    // License: MIT

    fragment float4 CrossWarpFragment(float4 position [[position]],
        texture2d<float> fromTexture [[texture(0)]], texture2d<float> toTexture [[texture(1)]],
        constant float &progress [[buffer(0)]]) {
        float2 uv = position.xy / float2(fromTexture.get_width(), fromTexture.get_height());
        float x = progress;
        x = smoothstep(.0,1.0,(x * 2.0 + uv.x - 1.0));
        return mix(fromTexture.sample(s, (uv - 0.5) * (1.0 - x) + 0.5),
                   toTexture.sample(s, (uv - 0.5) * x + 0.5),
                   x);
    }
    """
}
