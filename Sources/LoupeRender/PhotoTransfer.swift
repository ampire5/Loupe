import Metal

/// The two pages have the same ICC tag. Sample their encoded UNORM views,
/// blend in linear light and write back through the profile's own inverse.
package struct PhotoTransfer {
    let forward: MTLTexture
    let inverse: MTLTexture

    func bind(_ encoder: MTLRenderCommandEncoder) {
        encoder.setFragmentTexture(forward, index: 10)
        encoder.setFragmentTexture(inverse, index: 11)
    }

    static let shader = """
    constexpr sampler curveSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float3 photoLookup(texture1d<float> table, float3 x) {
        float n = float(table.get_width());
        float3 u = (saturate(x) * (n - 1.0) + 0.5) / n;
        return float3(table.sample(curveSampler, u.r).r, table.sample(curveSampler, u.g).r,
                      table.sample(curveSampler, u.b).r);
    }
    float4 photoMix(float4 a, float4 b, float t, texture1d<float> decode, texture1d<float> encode) {
        if (is_null_texture(decode)) return mix(a, b, t);
        if (t <= 0) return a;
        if (t >= 1) return b;
        float3 light = mix(photoLookup(decode, a.rgb), photoLookup(decode, b.rgb), t);
        return float4(photoLookup(encode, sqrt(light)), 1.0);
    }
    """
}
