import LoupeCore
import Metal

/// Hierarchical block matching for a single immutable pair of presented photo surfaces.
/// The pipelines are immutable. Work is encoded into the caller's existing Metal queue,
/// and the caller owns the result for exactly one photo transition.
package final class PhotoOpticalFlow: @unchecked Sendable {
    package struct Result {
        fileprivate let textures: [MTLTexture]
        fileprivate let transfer: PhotoTransfer?
        fileprivate let width: Int
        fileprivate let height: Int
        fileprivate let options: PhotoOpticalFlowOptions
    }

    private struct Field {
        let base: MTLTexture
        let smooth: MTLTexture
        let strong: MTLTexture
    }

    private struct Parameters {
        let progress: Float
        let strength: Float
        let analysisWidth: Float
        let analysisHeight: Float
        let smoothing: Float
        let occlusion: UInt32
        let raw: UInt32
    }

    private let device: MTLDevice
    private let luma: MTLComputePipelineState
    private let down: MTLComputePipelineState
    private let search: MTLComputePipelineState
    private let filter: MTLComputePipelineState
    private let smoothing: MTLComputePipelineState
    private let adaptive: MTLComputePipelineState
    private let subpixel: MTLComputePipelineState
    private let visibility: MTLComputePipelineState
    private let render: MTLRenderPipelineState
    private let tableRender: MTLRenderPipelineState

    package init(device: MTLDevice) throws {
        self.device = device
        let library = try device.makeLibrary(source: Self.source, options: nil)
        func compute(_ name: String) throws -> MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else { throw FlowError.unavailable }
            return try device.makeComputePipelineState(function: function)
        }
        luma = try compute("prepareLuma")
        down = try compute("downsample")
        search = try compute("searchFlow")
        filter = try compute("filterFlow")
        smoothing = try compute("smoothMotion")
        adaptive = try compute("adaptiveMotion")
        subpixel = try compute("refineSubpixel")
        visibility = try compute("estimateVisibility")
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Optical Flow Smooth"
        descriptor.vertexFunction = library.makeFunction(name: "fullScreen")
        descriptor.fragmentFunction = library.makeFunction(name: "blendPhoto")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm_srgb
        render = try device.makeRenderPipelineState(descriptor: descriptor)
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        tableRender = try device.makeRenderPipelineState(descriptor: descriptor)
    }

    private enum FlowError: Error { case unavailable }

    private func texture(_ format: MTLPixelFormat, _ width: Int, _ height: Int) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = [.shaderRead, .shaderWrite]
        guard let result = device.makeTexture(descriptor: descriptor) else { throw FlowError.unavailable }
        return result
    }

    private func dispatch(_ commands: MTLCommandBuffer, _ pipeline: MTLComputePipelineState,
                          _ textures: [MTLTexture], _ output: MTLTexture, flag: UInt32? = nil,
                          blocks: Bool = false, dimensions: SIMD2<UInt32>? = nil) throws {
        guard let encoder = commands.makeComputeCommandEncoder() else { throw FlowError.unavailable }
        encoder.setComputePipelineState(pipeline)
        for (index, texture) in textures.enumerated() { encoder.setTexture(texture, index: index) }
        if var flag { encoder.setBytes(&flag, length: 4, index: 0) }
        if var dimensions { encoder.setBytes(&dimensions, length: 8, index: 0) }
        if blocks {
            encoder.dispatchThreadgroups(MTLSize(width: output.width, height: output.height, depth: 1),
                                         threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
        } else {
            encoder.dispatchThreadgroups(MTLSize(width: (output.width + 7) / 8, height: (output.height + 7) / 8, depth: 1),
                                         threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        }
        encoder.endEncoding()
    }

    private func pyramid(_ image: MTLTexture, transfer: PhotoTransfer?, width: Int, height: Int,
                         commands: MTLCommandBuffer) throws -> [MTLTexture] {
        let first = try texture(.r8Uint, width, height)
        try dispatch(commands, luma, [image, first] + (transfer.map { [$0.forward] } ?? []), first)
        var levels = [first]
        while let last = levels.last, min(last.width, last.height) >= 32, levels.count < 6 {
            let next = try texture(.r8Uint, (last.width + 1) / 2, (last.height + 1) / 2)
            try dispatch(commands, down, [last, next], next)
            levels.append(next)
        }
        return levels
    }

    private func flow(_ a: [MTLTexture], _ b: [MTLTexture], commands: MTLCommandBuffer) throws -> MTLTexture {
        var parent: MTLTexture?
        let placeholder = try texture(.rgba16Float, 1, 1)
        for level in a.indices.reversed() {
            let width = (a[level].width + 7) / 8, height = (a[level].height + 7) / 8
            let raw = try texture(.rgba16Float, width, height)
            let cleaned = try texture(.rgba16Float, width, height)
            try dispatch(commands, search, [a[level], b[level], parent ?? placeholder, raw], raw,
                         flag: parent == nil ? 0 : 1, blocks: true)
            try dispatch(commands, filter, [raw, cleaned], cleaned)
            parent = cleaned
        }
        guard let parent else { throw FlowError.unavailable }
        return parent
    }

    private func refine(_ input: MTLTexture, a: MTLTexture, b: MTLTexture, commands: MTLCommandBuffer) throws -> MTLTexture {
        let output = try texture(.rgba16Float, input.width, input.height)
        try dispatch(commands, subpixel, [a, b, input, output], output)
        return output
    }

    private func smooth(_ input: MTLTexture, guide: MTLTexture, adaptive useAdaptive: Bool,
                        commands: MTLCommandBuffer) throws -> MTLTexture {
        let output = try texture(.rgba16Float, input.width, input.height)
        if useAdaptive {
            try dispatch(commands, adaptive, [input, guide, output], output)
        } else {
            try dispatch(commands, smoothing, [input, output], output)
        }
        return output
    }

    private func field(_ base: MTLTexture, guide: MTLTexture, options: PhotoOpticalFlowOptions,
                       commands: MTLCommandBuffer) throws -> Field {
        guard options.smoothingPercent > 0 else { return Field(base: base, smooth: base, strong: base) }
        let smooth = try smooth(base, guide: guide, adaptive: options.adaptiveSmoothing, commands: commands)
        let strong = options.smoothingPercent > 100
            ? try self.smooth(smooth, guide: guide, adaptive: options.adaptiveSmoothing, commands: commands) : smooth
        return Field(base: base, smooth: smooth, strong: strong)
    }

    private func visibilityMap(_ forward: MTLTexture, _ backward: MTLTexture, width: Int, height: Int,
                               commands: MTLCommandBuffer) throws -> MTLTexture {
        let output = try texture(.r16Float, forward.width, forward.height)
        try dispatch(commands, visibility, [forward, backward, output], output,
                     dimensions: SIMD2(UInt32(width), UInt32(height)))
        return output
    }

    /// The longest analysis dimension is bounded by the selected preset and never exceeds the drawable.
    package func analyze(outgoing: MTLTexture, incoming: MTLTexture, options: PhotoOpticalFlowOptions,
                         transfer: PhotoTransfer? = nil, commands: MTLCommandBuffer) -> Result? {
        guard outgoing.width == incoming.width, outgoing.height == incoming.height,
              outgoing.pixelFormat == .bgra8Unorm_srgb, incoming.pixelFormat == outgoing.pixelFormat,
              PhotoOpticalFlowOptions.analysisWidths.contains(options.analysisWidth),
              PhotoOpticalFlowOptions.percentRange.contains(options.warpPercent),
              PhotoOpticalFlowOptions.percentRange.contains(options.smoothingPercent) else { return nil }
        let longest = max(outgoing.width, outgoing.height)
        let scale = min(1, Double(options.analysisWidth) / Double(longest))
        let width = max(1, Int((Double(outgoing.width) * scale).rounded()))
        let height = max(1, Int((Double(outgoing.height) * scale).rounded()))
        do {
            func view(_ source: MTLTexture) -> MTLTexture? {
                transfer == nil ? source : source.makeTextureView(pixelFormat: .bgra8Unorm)
            }
            guard let first = view(outgoing), let second = view(incoming) else { return nil }
            let pa = try pyramid(first, transfer: transfer, width: width, height: height, commands: commands)
            let pb = try pyramid(second, transfer: transfer, width: width, height: height, commands: commands)
            var forward = try flow(pa, pb, commands: commands)
            var backward = try flow(pb, pa, commands: commands)
            if options.subpixel {
                forward = try refine(forward, a: pa[0], b: pb[0], commands: commands)
                backward = try refine(backward, a: pb[0], b: pa[0], commands: commands)
            }
            let a = try field(forward, guide: pa[0], options: options, commands: commands)
            let b = try field(backward, guide: pb[0], options: options, commands: commands)
            let va = options.occlusion ? try visibilityMap(forward, backward, width: width, height: height, commands: commands) : forward
            let vb = options.occlusion ? try visibilityMap(backward, forward, width: width, height: height, commands: commands) : backward
            return Result(textures: [first, second, a.base, b.base, a.smooth, b.smooth, a.strong, b.strong, va, vb],
                          transfer: transfer, width: width, height: height, options: options)
        } catch { return nil }
    }

    package func encode(_ result: Result, target: MTLTexture, fraction: Float, raw: Bool = false, commands: MTLCommandBuffer) -> Bool {
        guard (0...1).contains(fraction), let input = result.textures.first,
              target.width == input.width, target.height == input.height, target.pixelFormat == .bgra8Unorm_srgb,
              !result.textures.prefix(2).contains(where: { $0 === target || $0.parent === target }) else { return false }
        let pass = MTLRenderPassDescriptor()
        guard let output = result.transfer == nil ? target : target.makeTextureView(pixelFormat: .bgra8Unorm) else { return false }
        pass.colorAttachments[0].texture = output
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.label = "Optical Flow Smooth composite"
        encoder.setRenderPipelineState(result.transfer == nil ? render : tableRender)
        result.transfer?.bind(encoder)
        for (index, texture) in result.textures.enumerated() { encoder.setFragmentTexture(texture, index: index) }
        var parameters = Parameters(progress: fraction, strength: Float(result.options.warpPercent) / 100,
                                    analysisWidth: Float(result.width), analysisHeight: Float(result.height),
                                    smoothing: Float(result.options.smoothingPercent) / 100,
                                    occlusion: result.options.occlusion ? 1 : 0, raw: raw ? 1 : 0)
        encoder.setFragmentBytes(&parameters, length: MemoryLayout<Parameters>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return true
    }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    \(PhotoTransfer.shader)
    constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);

    kernel void prepareLuma(texture2d<float, access::sample> image [[texture(0)]],
                            texture2d<uint, access::write> output [[texture(1)]],
                            texture1d<float> decode [[texture(2)]], uint2 p [[thread_position_in_grid]]) {
        if (p.x >= output.get_width() || p.y >= output.get_height()) return;
        float2 uv = (float2(p) + 0.5) / float2(output.get_width(), output.get_height());
        float3 rgb = image.sample(linearSampler, uv).rgb;
        if (!is_null_texture(decode)) rgb = photoLookup(decode, rgb);
        float luma = dot(rgb, float3(0.2126, 0.7152, 0.0722));
        output.write(uint4(uint(round(sqrt(saturate(luma)) * 255.0))), p);
    }
    kernel void downsample(texture2d<uint, access::read> source [[texture(0)]],
                           texture2d<uint, access::write> output [[texture(1)]], uint2 p [[thread_position_in_grid]]) {
        if (p.x >= output.get_width() || p.y >= output.get_height()) return;
        uint2 q = p * 2, limit = uint2(source.get_width()-1, source.get_height()-1);
        uint sum = source.read(min(q, limit)).r + source.read(min(q+uint2(1,0), limit)).r
                 + source.read(min(q+uint2(0,1), limit)).r + source.read(min(q+1, limit)).r;
        output.write(uint4((sum+2)/4), p);
    }

    // 8x8 block, one threadgroup per block. Each lane evaluates several candidates.
    // An integer reduction is deterministic, including flat-region tie breaks.
    kernel void searchFlow(texture2d<uint, access::read> a [[texture(0)]],
                           texture2d<uint, access::read> b [[texture(1)]],
                           texture2d<float, access::read> parent [[texture(2)]],
                           texture2d<float, access::write> output [[texture(3)]],
                           constant uint& hasParent [[buffer(0)]],
                           uint lane [[thread_index_in_threadgroup]], uint2 group [[threadgroup_position_in_grid]]) {
        threadgroup ushort reference[64];
        threadgroup ushort tile[24*24];
        threadgroup uint best[64];
        int2 extent = int2(a.get_width(), a.get_height());
        int2 base = int2(group)*8;
        int2 prediction = int2(0);
        if (hasParent) {
            uint2 pp = min(group/2, uint2(parent.get_width()-1,parent.get_height()-1));
            prediction = int2(round(parent.read(pp).xy * 2.0));
        }
        uint radius = hasParent ? 3 : 8;
        uint width = 8+2*radius;
        uint side = hasParent ? 7 : 16;
        reference[lane] = a.read(uint2(clamp(base+int2(lane%8,lane/8),int2(0),extent-1))).r;
        for (uint i=lane; i<width*width; i+=64) {
            int2 xy = base+prediction+int2(i%width,i/width)-int2(radius);
            tile[i] = b.read(uint2(clamp(xy,int2(0),extent-1))).r;
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        uint key=0xffffffffu;
        for (uint k=lane; k<side*side; k+=64) {
            uint dx=k%side,dy=k/side,sad=0;
            int2 offset = int2(dx,dy)-int2(radius);
            for (uint y=0;y<8;y++) for (uint x=0;x<8;x++) {
                sad += abs(int(reference[y*8+x])-int(tile[(y+dy)*width+x+dx]));
            }
            // SAD is <= 16320. A center-biased tie break avoids motion on flat blocks.
            uint rank = uint(abs(offset.x)+abs(offset.y));
            uint candidate = (sad<<16)|(rank<<8)|k;
            key=min(key,candidate);
        }
        best[lane]=key;
        threadgroup_barrier(mem_flags::mem_threadgroup);
        for (uint n=32;n>0;n/=2) {
            if(lane<n) best[lane]=min(best[lane],best[lane+n]);
            threadgroup_barrier(mem_flags::mem_threadgroup);
        }
        if (lane==0) {
            uint k=best[0]&255;
            int2 v=prediction+int2(k%side,k/side)-int2(radius);
            uint lo=255,hi=0;
            for(uint i=0;i<64;i++){lo=min(lo,uint(reference[i]));hi=max(hi,uint(reference[i]));}
            float residual=float(best[0]>>16)/(64.0*255.0);
            float contrast=float(hi-lo)/255.0;
            float confidence=smoothstep(0.025,0.18,contrast)*(1.0-smoothstep(0.035,0.16,residual));
            output.write(float4(float2(v),residual,confidence),group);
        }
    }

    kernel void filterFlow(texture2d<float, access::read> input [[texture(0)]],
                           texture2d<float, access::write> output [[texture(1)]], uint2 p [[thread_position_in_grid]]) {
        if (p.x>=output.get_width() || p.y>=output.get_height()) return;
        int2 limit=int2(input.get_width()-1,input.get_height()-1);
        float4 vectors[9];
        for (int i=0;i<9;i++) vectors[i]=input.read(uint2(clamp(int2(p)+int2(i%3-1,i/3-1),int2(0),limit)));
        float best=1e20; uint index=4;
        for (uint i=0;i<9;i++) {
            float cost=0;
            for (uint j=0;j<9;j++) cost+=length(vectors[i].xy-vectors[j].xy);
            if (cost<best || (cost==best && i==4)){best=cost;index=i;}
        }
        float4 v=vectors[index];
        float4 center=vectors[4];
        float agreement=1.0-smoothstep(2.0,10.0,length(center.xy-v.xy));
        v.w=min(v.w,center.w)*agreement;
        output.write(v,p);
    }

    // Smooth only the experimental Raw field; no confidence-dependent changes during playback.
    kernel void smoothMotion(texture2d<float, access::read> input [[texture(0)]],
                             texture2d<float, access::write> output [[texture(1)]], uint2 p [[thread_position_in_grid]]) {
        if (p.x>=output.get_width() || p.y>=output.get_height()) return;
        int2 limit=int2(input.get_width()-1,input.get_height()-1);
        float4 sum=0.0;
        float weights=0.0;
        for (int y=-1;y<=1;y++) for (int x=-1;x<=1;x++) {
            float4 v=input.read(uint2(clamp(int2(p)+int2(x,y),int2(0),limit)));
            float spatial=float((2-abs(x))*(2-abs(y)));
            // Preserve Raw's ambiguous motion while giving reliable neighbors modestly more influence.
            float weight=spatial*mix(0.65,1.0,saturate(v.w));
            sum+=v*weight;weights+=weight;
        }
        output.write(sum/weights,p);
    }

    // Refine the integer match in its local SAD neighborhood, retaining the coarse-to-fine result.
    float patchCost(texture2d<uint,access::read> a, texture2d<uint,access::read> b,
                    int2 center,int2 displacement) {
        int2 limit=int2(a.get_width()-1,a.get_height()-1);
        float cost=0.0;
        for(int y=0;y<8;y++) for(int x=0;x<8;x++) {
            int2 q=center+int2(x,y);
            uint av=a.read(uint2(clamp(q,int2(0),limit))).r;
            uint bv=b.read(uint2(clamp(q+displacement,int2(0),limit))).r;
            cost+=float(abs(int(av)-int(bv)));
        }
        return cost;
    }
    float subpixelOffset(float minus,float center,float plus) {
        float curvature=minus+plus-2.0*center;
        if(curvature<=0.5 || center>min(minus,plus)) return 0.0;
        return clamp(0.5*(minus-plus)/curvature,-0.5,0.5);
    }
    kernel void refineSubpixel(texture2d<uint,access::read> a [[texture(0)]],
                               texture2d<uint,access::read> b [[texture(1)]],
                               texture2d<float,access::read> integerFlow [[texture(2)]],
                               texture2d<float,access::write> output [[texture(3)]],uint2 p [[thread_position_in_grid]]) {
        if(p.x>=output.get_width() || p.y>=output.get_height()) return;
        float4 v=integerFlow.read(p);
        int2 base=int2(p)*8, motion=int2(round(v.xy));
        float center=patchCost(a,b,base,motion);
        int2 bestMotion=motion;
        for(int y=-1;y<=1;y++) for(int x=-1;x<=1;x++) {
            if(x==0 && y==0) continue;
            int2 candidate=motion+int2(x,y);
            float cost=patchCost(a,b,base,candidate);
            if(cost<center) { center=cost;bestMotion=candidate; }
        }
        motion=bestMotion;
        float left=patchCost(a,b,base,motion+int2(-1,0)),right=patchCost(a,b,base,motion+int2(1,0));
        float up=patchCost(a,b,base,motion+int2(0,-1)),down=patchCost(a,b,base,motion+int2(0,1));
        v.xy=float2(motion)+float2(subpixelOffset(left,center,right),subpixelOffset(up,center,down));
        output.write(v,p);
    }
    float guideLuma(texture2d<uint,access::read> luma,int2 block) {
        int2 base=block*8,limit=int2(luma.get_width()-1,luma.get_height()-1);
        float sum=0.0;
        for(int y=2;y<=6;y+=4) for(int x=2;x<=6;x+=4) sum+=float(luma.read(uint2(clamp(base+int2(x,y),int2(0),limit))).r);
        return sum/(4.0*255.0);
    }
    kernel void adaptiveMotion(texture2d<float,access::read> input [[texture(0)]],
                               texture2d<uint,access::read> luma [[texture(1)]],
                               texture2d<float,access::write> output [[texture(2)]],uint2 p [[thread_position_in_grid]]) {
        if(p.x>=output.get_width() || p.y>=output.get_height()) return;
        int2 limit=int2(input.get_width()-1,input.get_height()-1);
        float4 center=input.read(p),sum=0.0;
        float guide=guideLuma(luma,int2(p)),weights=0.0;
        for(int y=-1;y<=1;y++) for(int x=-1;x<=1;x++) {
            int2 q=clamp(int2(p)+int2(x,y),int2(0),limit);
            float4 v=input.read(uint2(q));
            float delta=guideLuma(luma,q)-guide;
            float2 motionDelta=v.xy-center.xy;
            float edgeWeight=1.0/(1.0+64.0*delta*delta);
            float motionWeight=1.0/(1.0+dot(motionDelta,motionDelta)/64.0);
            float weight=float((2-abs(x))*(2-abs(y)))*mix(0.65,1.0,saturate(v.w))*edgeWeight*motionWeight;
            sum+=v*weight;weights+=weight;
        }
        output.write(sum/weights,p);
    }
    // A fixed-domain visibility estimate from forward/backward consistency.
    // It does not change the trajectories or introduce a time-varying motion gate.
    kernel void estimateVisibility(texture2d<float,access::read> forward [[texture(0)]],
                                   texture2d<float,access::sample> backward [[texture(1)]],
                                   texture2d<float,access::write> output [[texture(2)]],
                                   constant uint2& dimensions [[buffer(0)]],uint2 p [[thread_position_in_grid]]) {
        if(p.x>=output.get_width() || p.y>=output.get_height()) return;
        float2 size=float2(dimensions),uv=min((float2(p)*8.0+4.0)/size,float2(0.9999));
        float4 f=forward.read(p);
        float2 mapped=uv+f.xy/size;
        float4 reverse=backward.sample(linearSampler,mapped);
        float error=length(f.xy+reverse.xy);
        float2 margin=min(mapped,1.0-mapped)*size;
        float inside=smoothstep(-2.0,4.0,min(margin.x,margin.y));
        float consistency=(1.0-smoothstep(1.0,12.0,error))*inside;
        output.write(float4(consistency,0,0,1),p);
    }

    struct Parameters { float progress; float strength; float analysisWidth; float analysisHeight; float smoothing; uint occlusion; uint raw; };
    vertex float4 fullScreen(uint i [[vertex_id]]) { return float4(i==1?3.0:-1.0,i==2?3.0:-1.0,0,1); }
    float4 field(texture2d<float> tex, float2 uv) { return tex.sample(linearSampler, uv); }
    float4 motionField(texture2d<float> raw, texture2d<float> smooth, texture2d<float> strong,
                       float2 uv,float amount) {
        if(amount<=0.0) return field(raw,uv);
        if(amount<=1.0) return mix(field(raw,uv),field(smooth,uv),amount);
        return mix(field(smooth,uv),field(strong,uv),amount-1.0);
    }
    float occlusionBlend(texture2d<float> visibilityA,texture2d<float> visibilityB,float2 uv,float t,uint enabled) {
        if(!enabled) return t;
        // Keep a nonzero contribution in inconsistent regions and smoothly prefer visible evidence.
        float a=(1.0-t)*mix(0.23,1.0,saturate(visibilityA.sample(linearSampler,uv).r));
        float b=t*mix(0.23,1.0,saturate(visibilityB.sample(linearSampler,uv).r));
        return b/max(a+b,0.0001);
    }
    fragment float4 blendPhoto(float4 position [[position]], texture2d<float> a [[texture(0)]],
        texture2d<float> b [[texture(1)]], texture2d<float> forward [[texture(2)]],
        texture2d<float> backward [[texture(3)]], texture2d<float> smoothForward [[texture(4)]],
        texture2d<float> smoothBackward [[texture(5)]], texture2d<float> strongForward [[texture(6)]],
        texture2d<float> strongBackward [[texture(7)]], texture2d<float> visibilityA [[texture(8)]],
        texture2d<float> visibilityB [[texture(9)]],
        texture1d<float> decode [[texture(10)]], texture1d<float> encode [[texture(11)]], constant Parameters& p [[buffer(0)]]) {
        float2 uv=position.xy/float2(a.get_width(),a.get_height());
        float t=p.progress;
        if(t<=0.0) return a.sample(linearSampler,uv);
        if(t>=1.0) return b.sample(linearSampler,uv);
        float2 resolution=float2(p.analysisWidth,p.analysisHeight);
        if (p.raw) {
            // Raw evaluates the inverse warp in each source domain. Smooth below uses
            // stable screen-space trajectories, as in the experimental viewer.
            float2 ua=uv,ub=uv;
            for (uint i=0;i<3;i++) {
                float4 f=motionField(forward,smoothForward,strongForward,ua,p.smoothing);
                float4 g=motionField(backward,smoothBackward,strongBackward,ub,p.smoothing);
                ua=uv-t*f.xy/resolution*p.strength;
                ub=uv-(1.0-t)*g.xy/resolution*p.strength;
            }
            float wa=float(all(ua>=0.0)&&all(ua<=1.0));
            float wb=float(all(ub>=0.0)&&all(ub<=1.0));
            float4 warpedA=a.sample(linearSampler,mix(uv,ua,wa));
            float4 warpedB=b.sample(linearSampler,mix(uv,ub,wb));
            return photoMix(warpedA,warpedB,occlusionBlend(visibilityA,visibilityB,uv,t,p.occlusion),decode,encode);
        }
    // Each screen position has a time-independent motion vector. Confidence and the
        // boundary guard are evaluated once in this fixed reference domain for the entire animation.
        float4 f=motionField(forward,smoothForward,strongForward,uv,p.smoothing);
        float4 g=motionField(backward,smoothBackward,strongBackward,uv,p.smoothing);
        float2 fa=f.xy/resolution*p.strength*mix(0.82,1.0,saturate(f.w));
        float2 gb=g.xy/resolution*p.strength*mix(0.82,1.0,saturate(g.w));
        float2 margin=min(uv,1.0-uv);
        float2 guardA=smoothstep(float2(0),max(abs(fa),float2(0.004)),margin);
        float2 guardB=smoothstep(float2(0),max(abs(gb),float2(0.004)),margin);
        fa*=min(guardA.x,guardA.y);
        gb*=min(guardB.x,guardB.y);
        float motionT=t*t*(3.0-2.0*t);
        float4 warpedA=a.sample(linearSampler,uv-motionT*fa);
        float4 warpedB=b.sample(linearSampler,uv-(1.0-motionT)*gb);
        return photoMix(warpedA,warpedB,occlusionBlend(visibilityA,visibilityB,uv,motionT,p.occlusion),decode,encode);
    }
    """
}
