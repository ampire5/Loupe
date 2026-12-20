// Experimental viewer for comparing motion-compensated transitions on local photo pairs.
import AppKit
import ImageIO
import MetalKit
import QuartzCore

private let shaders = """
#include <metal_stdlib>
using namespace metal;
constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);

kernel void prepareLuma(texture2d<float, access::sample> image [[texture(0)]],
                        texture2d<uint, access::write> output [[texture(1)]], uint2 p [[thread_position_in_grid]]) {
    if (p.x >= output.get_width() || p.y >= output.get_height()) return;
    float2 uv = (float2(p) + 0.5) / float2(output.get_width(), output.get_height());
    float luma = dot(image.sample(linearSampler, uv).rgb, float3(0.2126, 0.7152, 0.0722));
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

struct Parameters { float progress; float strength; float aspect; float analysisWidth; float analysisHeight; uint mode; float smoothing; uint occlusion; };
vertex float4 fullScreen(uint i [[vertex_id]]) { return float4(i==1?3.0:-1.0,i==2?3.0:-1.0,0,1); }
float edgeValidity(float2 uv) { return float(all(uv>=0.0)&&all(uv<=1.0)); }
float4 field(texture2d<float> tex, float2 uv) { return tex.sample(linearSampler, uv); }
float4 motionField(texture2d<float> raw, texture2d<float> smooth, texture2d<float> strong,
                   float2 uv,float amount) {
    if(amount<=0.0) return field(raw,uv);
    if(amount<=1.0) return mix(field(raw,uv),field(smooth,uv),amount);
    return mix(field(smooth,uv),field(strong,uv),amount-1.0);
}
float confidence(texture2d<float> from, texture2d<float> reverse, float2 uv, float2 resolution) {
    float4 f=field(from,uv);
    float2 end=uv+f.xy/resolution;
    float4 g=field(reverse,end);
    float error=length(f.xy+g.xy);
    return min(f.w,g.w)*(1.0-smoothstep(1.5,8.0,error))*edgeValidity(end)*edgeValidity(uv);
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
                           texture2d<float> visibilityB [[texture(9)]], constant Parameters& p [[buffer(0)]],
                           constant float2& viewSize [[buffer(1)]]) {
    float2 uv=position.xy/viewSize;
    float aspect=viewSize.x/viewSize.y;
    if(aspect>p.aspect) uv.x=(uv.x-0.5)*aspect/p.aspect+0.5;
    else uv.y=(uv.y-0.5)*p.aspect/aspect+0.5;
    if(edgeValidity(uv)==0.0) return float4(0.012,0.012,0.012,1);
    float t=p.progress;
    float4 ca=a.sample(linearSampler,uv), cb=b.sample(linearSampler,uv);
    if(t<=0) return ca;
    if(t>=1) return cb;
    if(p.mode==0) return mix(ca,cb,t);
    if(p.mode==2) {
        float2 delta=mix((ca.rg+ca.b)*0.5*2.0-1.0,(cb.rg+cb.b)*0.5*2.0-1.0,0.5)*0.1;
        return mix(a.sample(linearSampler,uv+delta*t),b.sample(linearSampler,uv-delta*(1.0-t)),t);
    }
    float2 resolution=float2(p.analysisWidth,p.analysisHeight);
    if (p.mode==4) {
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
        return mix(warpedA,warpedB,occlusionBlend(visibilityA,visibilityB,uv,motionT,p.occlusion));
    }
    float2 ua=uv,ub=uv;
    // Fixed-point inverse sampling for the intermediate image domain.
    for(uint i=0;i<3;i++) {
        float4 f=motionField(forward,smoothForward,strongForward,ua,p.smoothing);
        float4 g=motionField(backward,smoothBackward,strongBackward,ub,p.smoothing);
        ua=uv-t*f.xy/resolution*p.strength;
        ub=uv-(1.0-t)*g.xy/resolution*p.strength;
    }
    float wa=p.mode==3 ? edgeValidity(ua) : confidence(forward,backward,ua,resolution)*edgeValidity(ua);
    float wb=p.mode==3 ? edgeValidity(ub) : confidence(backward,forward,ub,resolution)*edgeValidity(ub);
    float4 warpedA=a.sample(linearSampler,mix(uv,ua,wa));
    float4 warpedB=b.sample(linearSampler,mix(uv,ub,wb));
    // Similarity suppresses spurious matches but preserves reliable motion.
    float similarity=1.0-smoothstep(0.08,0.35,length(warpedA.rgb-warpedB.rgb)/1.732);
    float reliability=p.mode==3 ? 1.0 : max(wa,wb)*similarity;
    float4 warped=mix(warpedA,warpedB,occlusionBlend(visibilityA,visibilityB,uv,t,p.occlusion));
    return mix(mix(ca,cb,t),warped,reliability);
}
"""

private struct DemoError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private struct MotionMaps {
    let base: MTLTexture
    let smooth: MTLTexture
    let strong: MTLTexture
    let adaptive: MTLTexture
    let adaptiveStrong: MTLTexture
}

private struct MotionSet {
    let forward: MotionMaps
    let backward: MotionMaps
    let visibilityA: MTLTexture
    let visibilityB: MTLTexture
}

private struct Pair {
    let a: MTLTexture
    let b: MTLTexture
    let integer: MotionSet
    let subpixel: MotionSet
    let width: Int
    let height: Int
    let gpuMS: Double
    let totalMS: Double

    func textures(adaptive: Bool,subpixel refined: Bool) -> [MTLTexture] {
        let set=refined ? subpixel : integer
        return [a,b,set.forward.base,set.backward.base,
                adaptive ? set.forward.adaptive : set.forward.smooth,
                adaptive ? set.backward.adaptive : set.backward.smooth,
                adaptive ? set.forward.adaptiveStrong : set.forward.strong,
                adaptive ? set.backward.adaptiveStrong : set.backward.strong,
                set.visibilityA,set.visibilityB]
    }
}

private final class Engine {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let render: MTLRenderPipelineState
    private let luma: MTLComputePipelineState
    private let down: MTLComputePipelineState
    private let search: MTLComputePipelineState
    private let filter: MTLComputePipelineState
    private let smoothing: MTLComputePipelineState
    private let adaptive: MTLComputePipelineState
    private let subpixel: MTLComputePipelineState
    private let visibility: MTLComputePipelineState
    let canvasWidth = 1920
    let canvasHeight = 1080

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw DemoError(message: "Metal GPU is unavailable.")
        }
        self.device = device
        self.queue = queue
        let library = try device.makeLibrary(source: shaders, options: nil)
        func compute(_ name: String) throws -> MTLComputePipelineState {
            try device.makeComputePipelineState(function: library.makeFunction(name: name)!)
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
        descriptor.vertexFunction = library.makeFunction(name: "fullScreen")
        descriptor.fragmentFunction = library.makeFunction(name: "blendPhoto")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm_srgb
        render = try device.makeRenderPipelineState(descriptor: descriptor)
    }

    func texture(_ format: MTLPixelFormat, _ width: Int, _ height: Int,
                 shared: Bool = false, usage: MTLTextureUsage = [.shaderRead,.shaderWrite]) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        d.storageMode = shared ? .shared : .private
        d.usage = usage
        guard let tex = device.makeTexture(descriptor: d) else { throw DemoError(message: "Cannot allocate Metal texture.") }
        return tex
    }

    private func image(_ url: URL) throws -> MTLTexture {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: canvasWidth,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { throw DemoError(message: "Cannot open \(url.lastPathComponent).") }
        let w = canvasWidth, h = canvasHeight
        let tex = try texture(.rgba8Unorm_srgb,w,h,shared: true,usage: [.shaderRead])
        var pixels = [UInt8](repeating: 0, count: w*h*4)
        try pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress,width: w,height: h,bitsPerComponent: 8,bytesPerRow: w*4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else {
                throw DemoError(message: "Cannot prepare photo.")
            }
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(CGRect(x: 0,y: 0,width: w,height: h))
            let scale = min(Double(w)/Double(image.width),Double(h)/Double(image.height))
            let iw = Double(image.width)*scale, ih = Double(image.height)*scale
            context.interpolationQuality = .high
            context.draw(image,in:CGRect(x: (Double(w)-iw)/2,y: (Double(h)-ih)/2,width: iw,height: ih))
            tex.replace(region: MTLRegionMake2D(0,0,w,h),mipmapLevel: 0,withBytes: bytes.baseAddress!,bytesPerRow: w*4)
        }
        return tex
    }

    private func dispatch(_ command: MTLCommandBuffer, _ pipeline: MTLComputePipelineState,
                          _ textures: [MTLTexture], _ output: MTLTexture, flag: UInt32? = nil, blocks: Bool = false, dimensions: SIMD2<UInt32>? = nil) throws {
        guard let encoder = command.makeComputeCommandEncoder() else { throw DemoError(message: "Cannot encode Metal compute.") }
        encoder.setComputePipelineState(pipeline)
        for (index,texture) in textures.enumerated() { encoder.setTexture(texture,index: index) }
        if var flag { encoder.setBytes(&flag,length: 4,index: 0) }
        if var dimensions { encoder.setBytes(&dimensions,length: 8,index: 0) }
        if blocks {
            encoder.dispatchThreadgroups(MTLSize(width: output.width,height: output.height,depth: 1),
                                         threadsPerThreadgroup: MTLSize(width: 64,height: 1,depth: 1))
        } else {
            encoder.dispatchThreads(MTLSize(width: output.width,height: output.height,depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 8,height: 8,depth: 1))
        }
        encoder.endEncoding()
    }

    private func pyramid(_ image: MTLTexture, width: Int, height: Int, command: MTLCommandBuffer) throws -> [MTLTexture] {
        let first = try texture(.r8Uint,width,height)
        try dispatch(command,luma,[image,first],first)
        var levels = [first]
        while let last = levels.last, min(last.width,last.height) >= 32, levels.count < 6 {
            let next = try texture(.r8Uint,(last.width+1)/2,(last.height+1)/2)
            try dispatch(command,down,[last,next],next)
            levels.append(next)
        }
        return levels
    }

    private func flow(_ a: [MTLTexture],_ b: [MTLTexture], command: MTLCommandBuffer) throws -> MTLTexture {
        var parent: MTLTexture?
        let placeholder = try texture(.rgba16Float,1,1)
        for index in a.indices.reversed() {
            let width = (a[index].width+7)/8, height = (a[index].height+7)/8
            let raw = try texture(.rgba16Float,width,height)
            let cleaned = try texture(.rgba16Float,width,height)
            try dispatch(command,search,[a[index],b[index],parent ?? placeholder,raw],raw,flag: parent == nil ? 0 : 1,blocks: true)
            try dispatch(command,filter,[raw,cleaned],cleaned)
            parent = cleaned
        }
        return parent!
    }

    private func maps(_ base: MTLTexture,guide: MTLTexture,command: MTLCommandBuffer) throws -> MotionMaps {
        let smooth=try texture(.rgba16Float,base.width,base.height)
        let strong=try texture(.rgba16Float,base.width,base.height)
        let guided=try texture(.rgba16Float,base.width,base.height)
        let guidedStrong=try texture(.rgba16Float,base.width,base.height)
        try dispatch(command,smoothing,[base,smooth],smooth)
        try dispatch(command,smoothing,[smooth,strong],strong)
        try dispatch(command,adaptive,[base,guide,guided],guided)
        try dispatch(command,adaptive,[guided,guide,guidedStrong],guidedStrong)
        return MotionMaps(base:base,smooth:smooth,strong:strong,adaptive:guided,adaptiveStrong:guidedStrong)
    }

    private func motionSet(_ forward: MTLTexture,_ backward: MTLTexture,guideA: MTLTexture,guideB: MTLTexture,
                           command: MTLCommandBuffer) throws -> MotionSet {
        let a=try maps(forward,guide:guideA,command:command)
        let b=try maps(backward,guide:guideB,command:command)
        let va=try texture(.r16Float,forward.width,forward.height)
        let vb=try texture(.r16Float,backward.width,backward.height)
        let size=SIMD2<UInt32>(UInt32(guideA.width),UInt32(guideA.height))
        try dispatch(command,visibility,[forward,backward,va],va,dimensions:size)
        try dispatch(command,visibility,[backward,forward,vb],vb,dimensions:size)
        return MotionSet(forward:a,backward:b,visibilityA:va,visibilityB:vb)
    }

    func makePair(_ a: MTLTexture,_ b: MTLTexture,analysisWidth: Int,started: CFTimeInterval) throws -> Pair {
        let aw=analysisWidth,ah=max(8,analysisWidth*canvasHeight/canvasWidth)
        guard let command=queue.makeCommandBuffer() else { throw DemoError(message:"Cannot create command buffer.") }
        let pa=try pyramid(a,width:aw,height:ah,command:command)
        let pb=try pyramid(b,width:aw,height:ah,command:command)
        let forward=try flow(pa,pb,command:command),backward=try flow(pb,pa,command:command)
        let refinedForward=try texture(.rgba16Float,forward.width,forward.height)
        let refinedBackward=try texture(.rgba16Float,backward.width,backward.height)
        try dispatch(command,subpixel,[pa[0],pb[0],forward,refinedForward],refinedForward)
        try dispatch(command,subpixel,[pb[0],pa[0],backward,refinedBackward],refinedBackward)
        let integer=try motionSet(forward,backward,guideA:pa[0],guideB:pb[0],command:command)
        let refined=try motionSet(refinedForward,refinedBackward,guideA:pa[0],guideB:pb[0],command:command)
        command.commit()
        command.waitUntilCompleted() // Worker queue only.
        guard command.status == .completed else { throw command.error ?? DemoError(message:"Optical flow failed.") }
        return Pair(a:a,b:b,integer:integer,subpixel:refined,width:aw,height:ah,
                    gpuMS:(command.gpuEndTime-command.gpuStartTime)*1000,totalMS:(CACurrentMediaTime()-started)*1000)
    }

    func load(_ a: URL,_ b: URL,analysisWidth: Int) throws -> Pair {
        let started = CACurrentMediaTime()
        return try makePair(image(a),image(b),analysisWidth: analysisWidth,started: started)
    }

    func synthetic(withOcclusion: Bool = false, fractional: Bool = false) throws -> Pair {
        let started = CACurrentMediaTime()
        let w=canvasWidth,h=canvasHeight
        let a=try texture(.rgba8Unorm_srgb,w,h,shared:true,usage:[.shaderRead])
        let b=try texture(.rgba8Unorm_srgb,w,h,shared:true,usage:[.shaderRead])
        func pattern(_ x: Int,_ y: Int) -> UInt8 {
            let v = (x/12*5281 + y/12*7919 + (x/12)*(y/12)*37) & 255
            return UInt8(v)
        }
        func fill(_ tex: MTLTexture,_ dx: Int,_ dy: Int) {
            var bytes=[UInt8](repeating:255,count:w*h*4)
            for y in 0..<h { for x in 0..<w {
                let value=pattern(max(0,x-dx),max(0,y-dy)), i=(y*w+x)*4
                let objectX=500+dx*14,objectY=270+dy*7
                if withOcclusion && x>=objectX && x<objectX+370 && y>=objectY && y<objectY+330 {
                    bytes[i]=UInt8(160+Int(value)/3);bytes[i+1]=UInt8(Int(value)/2);bytes[i+2]=60
                } else { bytes[i]=value; bytes[i+1]=value; bytes[i+2]=value }
            }}
            bytes.withUnsafeBytes { tex.replace(region:MTLRegionMake2D(0,0,w,h),mipmapLevel:0,withBytes:$0.baseAddress!,bytesPerRow:w*4) }
        }
        fill(a,0,0);fill(b,(withOcclusion || fractional) ? 17 : 16,(withOcclusion || fractional) ? 9 : 8)
        return try makePair(a,b,analysisWidth:960,started:started)
    }
}

private struct RenderParameters {
    var progress: Float
    var strength: Float
    var aspect: Float = 1920.0/1080.0
    var analysisWidth: Float
    var analysisHeight: Float
    var mode: UInt32
    var smoothing: Float = 1
    var occlusion: UInt32 = 0
}

private final class Preview: MTKView, MTKViewDelegate {
    private let engine: Engine
    var pair: Pair?
    var progress: Float = 0
    var strength: Float = 1
    var mode: UInt32 = 4
    var smoothing: Float = 1
    var adaptive = false
    var subpixel = false
    var occlusion = false
    var onKey: ((UInt16) -> Bool)?

    init(engine: Engine) {
        self.engine = engine
        super.init(frame: .zero,device: engine.device)
        colorPixelFormat = .bgra8Unorm_srgb
        clearColor = MTLClearColorMake(0.012,0.012,0.012,1)
        framebufferOnly = true
        isPaused = true
        enableSetNeedsDisplay = true
        delegate = self
    }
    required init(coder: NSCoder) { fatalError("Programmatic prototype") }
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) { if onKey?(event.keyCode) != true { super.keyDown(with: event) } }
    func refresh() { needsDisplay = true }
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let command = engine.queue.makeCommandBuffer(), let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        if let pair {
            encoder.setRenderPipelineState(engine.render)
            for (index,texture) in pair.textures(adaptive:adaptive,subpixel:subpixel).enumerated() { encoder.setFragmentTexture(texture,index:index) }
            var params = RenderParameters(progress: progress,strength: strength,analysisWidth: Float(pair.width),analysisHeight: Float(pair.height),mode: mode,smoothing: smoothing,occlusion: occlusion ? 1 : 0)
            var size = SIMD2<Float>(Float(drawable.texture.width),Float(drawable.texture.height))
            encoder.setFragmentBytes(&params,length: MemoryLayout<RenderParameters>.stride,index: 0)
            encoder.setFragmentBytes(&size,length: MemoryLayout<SIMD2<Float>>.stride,index: 1)
            encoder.drawPrimitives(type: .triangle,vertexStart: 0,vertexCount: 3)
        }
        encoder.endEncoding()
        command.present(drawable)
        command.commit()
    }
}

private final class MainWindow: NSWindow {
    var onKey: ((UInt16) -> Bool)?
    override func keyDown(with event: NSEvent) { if onKey?(event.keyCode) != true { super.keyDown(with: event) } }
}

private enum NavigationStep: Equatable {
    case animate(Double)
    case load(Int,Double,Double)
}

// The two textures always keep filename order. A backward step runs the same
// transition from B to A, beginning at the actually visible fraction.
private func navigationStep(direction: Int,index: Int,count: Int,progress: Double,hasPair: Bool) -> NavigationStep? {
    guard count>=2 else { return nil }
    if direction<0 {
        if hasPair && progress>0 { return .animate(0) }
        if index>0 { return .load(index-1,1,0) }
        return nil
    }
    if hasPair && progress<1 { return .animate(1) }
    if index+2<count { return .load(index+1,0,1) }
    return nil
}

private final class DemoController: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let engine: Engine
    private let worker = DispatchQueue(label: "optical-flow.prototype",qos:.userInitiated)
    private let window: MainWindow
    private let preview: Preview
    private let directory = NSButton(title: "Choose Folder…",target:nil,action:nil)
    private let previous = NSButton(title: "‹ Previous",target:nil,action:nil)
    private let next = NSButton(title: "Next ›",target:nil,action:nil)
    private let play = NSButton(title: "▶ Replay",target:nil,action:nil)
    private let effect = NSPopUpButton()
    private let resolution = NSPopUpButton()
    private let duration = NSPopUpButton()
    private let progress = NSSlider(value: 0,minValue: 0,maxValue: 1,target:nil,action:nil)
    private let strength = NSSlider(value: 1,minValue: 0,maxValue: 2,target:nil,action:nil)
    private let smoothing = NSSlider(value: 1,minValue: 0,maxValue: 2,target:nil,action:nil)
    private let smoothingLabel = NSTextField(labelWithString: "100%")
    private var rawSmoothing: Double = 0
    private var smoothSmoothing: Double = 1
    private var normalSmoothing: Double = 0
    private let adaptiveToggle = NSButton(checkboxWithTitle:"Adaptive smoothing",target:nil,action:nil)
    private let subpixelToggle = NSButton(checkboxWithTitle:"Subpixel refinement",target:nil,action:nil)
    private let occlusionToggle = NSButton(checkboxWithTitle:"Occlusion handling",target:nil,action:nil)
    private let names = NSTextField(labelWithString: "Choose a folder containing photographs")
    private let status = NSTextField(labelWithString: "")
    private let percentage = NSTextField(labelWithString: "0%")
    private let strengthLabel = NSTextField(labelWithString: "100%")
    private let empty = NSTextField(labelWithString: "Choose a folder to begin")
    private var files: [URL] = []
    private var index = 0
    private var busy = false
    private var timer: Timer?
    private var animationStarted: CFTimeInterval = 0
    private var animationDuration: Double = 0.8
    private var lastDirection = 1

    init(engine: Engine) {
        self.engine = engine
        preview = Preview(engine: engine)
        window = MainWindow(contentRect: NSRect(x: 0,y: 0,width: 1160,height: 800),
                            styleMask: [.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        super.init()
        setup()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async { [weak self] in self?.chooseFolder() }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func windowWillClose(_ notification: Notification) { stop() }
    func windowDidMiniaturize(_ notification: Notification) { stop() }

    private func setup() {
        window.title = "Optical Flow Lab 4 · Photo Transitions"
        window.minSize = NSSize(width: 960,height: 600)
        window.delegate = self
        window.appearance = NSAppearance(named: .darkAqua)
        window.onKey = { [weak self] code in self?.handleKey(code) ?? false }
        preview.onKey = window.onKey

        for (button,action) in [(directory,#selector(chooseFolder)),(previous,#selector(previousPair)),(next,#selector(nextPair)),(play,#selector(replay))] {
            button.target = self; button.action = action; button.bezelStyle = .rounded
        }
        directory.keyEquivalent = "o"; directory.keyEquivalentModifierMask = [.command]
        effect.addItems(withTitles: ["Smooth Raw", "Optical Flow · Raw", "Optical Flow", "Dissolve", "Morph"])
        effect.target = self; effect.action = #selector(changeEffect)
        resolution.addItems(withTitles: ["480 px", "960 px", "1440 px", "1920 px"])
        resolution.selectItem(at:1); resolution.target = self; resolution.action = #selector(changeResolution)
        duration.addItems(withTitles: ["300 ms", "600 ms", "800 ms", "1200 ms", "2000 ms"])
        duration.selectItem(at:2)
        for (slider,action) in [(progress,#selector(scrub)),(strength,#selector(changeStrength)),(smoothing,#selector(changeSmoothing))] {
            slider.target = self; slider.action = action; slider.isContinuous = true
        }
        for toggle in [adaptiveToggle,subpixelToggle,occlusionToggle] {
            toggle.target=self;toggle.action=#selector(changeEnhancements)
        }
        adaptiveToggle.toolTip="Preserve image and motion edges while smoothing. Use Smoothing above 0%."
        subpixelToggle.toolTip="Refine the integer displacement using the local SAD curve."
        occlusionToggle.toolTip="Favor the more visible source using forward/backward flow consistency."
        empty.font = .systemFont(ofSize: 22,weight:.medium)
        empty.textColor = .secondaryLabelColor
        names.font = .systemFont(ofSize: 14,weight: .medium)
        names.lineBreakMode = .byTruncatingMiddle
        status.font = .monospacedDigitSystemFont(ofSize: 11,weight: .regular)
        status.textColor = .secondaryLabelColor
        percentage.font = .monospacedDigitSystemFont(ofSize: 12,weight: .medium)
        strengthLabel.font = percentage.font; smoothingLabel.font=percentage.font
        percentage.alignment = .right; strengthLabel.alignment = .right; smoothingLabel.alignment = .right
        smoothing.setAccessibilityLabel("Motion smoothing")
        smoothing.toolTip="0% original motion field · 100% one spatial smoothing pass · 200% two passes"

        let content = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false
        window.contentView = content
        let top = NSStackView(views:[directory,names,previous,next]); top.orientation = .horizontal; top.spacing = 10
        names.setContentHuggingPriority(.defaultLow,for:.horizontal)
        names.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        let settings = NSStackView(views:[play,effect,NSTextField(labelWithString:"Analysis"),resolution,
                                         NSTextField(labelWithString:"Duration"),duration])
        settings.orientation = .horizontal; settings.spacing = 10
        let adjustments = NSStackView(views:[NSTextField(labelWithString:"Warp"),strength,strengthLabel,
                                              NSTextField(labelWithString:"Smoothing"),smoothing,smoothingLabel])
        adjustments.orientation = .horizontal; adjustments.spacing = 10
        strength.widthAnchor.constraint(greaterThanOrEqualToConstant:100).isActive = true
        smoothing.widthAnchor.constraint(greaterThanOrEqualToConstant:100).isActive = true
        strength.widthAnchor.constraint(equalTo:smoothing.widthAnchor).isActive = true
        strengthLabel.widthAnchor.constraint(equalToConstant:44).isActive = true
        smoothingLabel.widthAnchor.constraint(equalToConstant:44).isActive = true
        let scrubber = NSStackView(views:[NSTextField(labelWithString:"A"),progress,NSTextField(labelWithString:"B"),percentage])
        scrubber.orientation = .horizontal; scrubber.spacing = 12
        percentage.widthAnchor.constraint(equalToConstant:50).isActive = true
        let enhancements=NSStackView(views:[adaptiveToggle,subpixelToggle,occlusionToggle])
        enhancements.orientation = .horizontal;enhancements.spacing=18
        let footer = NSStackView(views:[status]); footer.orientation = .horizontal
        let canvas = NSView(); canvas.wantsLayer = true; canvas.layer?.backgroundColor = NSColor.black.cgColor
        for v in [top,canvas,scrubber,settings,adjustments,enhancements,footer] { v.translatesAutoresizingMaskIntoConstraints=false; content.addSubview(v) }
        preview.translatesAutoresizingMaskIntoConstraints=false; canvas.addSubview(preview)
        empty.translatesAutoresizingMaskIntoConstraints=false; canvas.addSubview(empty)
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo:content.topAnchor,constant:14),top.leadingAnchor.constraint(equalTo:content.leadingAnchor,constant:16),top.trailingAnchor.constraint(equalTo:content.trailingAnchor,constant:-16),
            canvas.topAnchor.constraint(equalTo:top.bottomAnchor,constant:12),canvas.leadingAnchor.constraint(equalTo:content.leadingAnchor),canvas.trailingAnchor.constraint(equalTo:content.trailingAnchor),
            preview.leadingAnchor.constraint(equalTo:canvas.leadingAnchor),preview.trailingAnchor.constraint(equalTo:canvas.trailingAnchor),preview.topAnchor.constraint(equalTo:canvas.topAnchor),preview.bottomAnchor.constraint(equalTo:canvas.bottomAnchor),
            empty.centerXAnchor.constraint(equalTo:canvas.centerXAnchor),empty.centerYAnchor.constraint(equalTo:canvas.centerYAnchor),
            scrubber.topAnchor.constraint(equalTo:canvas.bottomAnchor,constant:12),scrubber.leadingAnchor.constraint(equalTo:content.leadingAnchor,constant:16),scrubber.trailingAnchor.constraint(equalTo:content.trailingAnchor,constant:-16),
            settings.topAnchor.constraint(equalTo:scrubber.bottomAnchor,constant:8),settings.leadingAnchor.constraint(equalTo:content.leadingAnchor,constant:16),settings.trailingAnchor.constraint(equalTo:content.trailingAnchor,constant:-16),
            adjustments.topAnchor.constraint(equalTo:settings.bottomAnchor,constant:8),adjustments.leadingAnchor.constraint(equalTo:content.leadingAnchor,constant:16),adjustments.trailingAnchor.constraint(equalTo:content.trailingAnchor,constant:-16),
            enhancements.topAnchor.constraint(equalTo:adjustments.bottomAnchor,constant:8),enhancements.leadingAnchor.constraint(equalTo:content.leadingAnchor,constant:16),enhancements.trailingAnchor.constraint(lessThanOrEqualTo:content.trailingAnchor,constant:-16),
            footer.topAnchor.constraint(equalTo:enhancements.bottomAnchor,constant:8),footer.leadingAnchor.constraint(equalTo:content.leadingAnchor,constant:16),footer.trailingAnchor.constraint(equalTo:content.trailingAnchor,constant:-16),footer.bottomAnchor.constraint(equalTo:content.bottomAnchor,constant:-12)
        ])
        updateControls()
    }

    private func updateControls() {
        directory.isEnabled = !busy
        previous.isEnabled = !busy && navigationStep(direction:-1,index:index,count:files.count,progress:progress.doubleValue,hasPair:preview.pair != nil) != nil
        next.isEnabled = !busy && navigationStep(direction:1,index:index,count:files.count,progress:progress.doubleValue,hasPair:preview.pair != nil) != nil
        play.isEnabled = !busy && preview.pair != nil
        progress.isEnabled = !busy && preview.pair != nil
        let optical=preview.mode==1 || preview.mode==3 || preview.mode==4
        smoothing.isEnabled=optical
        adaptiveToggle.isEnabled=optical
        subpixelToggle.isEnabled=optical
        occlusionToggle.isEnabled=optical
        resolution.isEnabled = !busy && files.count>=2
    }

    @objc private func chooseFolder() {
        guard !busy else { return }
        stop()
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.prompt = "Choose Folder"
        panel.beginSheetModal(for:window) { [weak self] response in
            guard response == .OK, let url=panel.url, let self else { return }
            self.scan(url)
        }
    }

    private func scan(_ folder: URL) {
        busy=true; updateControls(); status.stringValue="Scanning folder…"
        worker.async { [weak self] in
            let result = Result { () throws -> [URL] in
                let kinds: Set<String> = ["jpg","jpeg","png","heic","heif","tiff","tif","webp","bmp","gif","avif","dng","cr2","cr3","nef","arw","raf","rw2"]
                return try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:[.isRegularFileKey],options:[.skipsHiddenFiles]).filter {
                    kinds.contains($0.pathExtension.lowercased()) && (try? $0.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true
                }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.busy=false
                switch result {
                case .success(let found) where found.count>=2:
                    self.files=found;self.index=0;self.lastDirection=1;self.loadPair(initialProgress:0)
                case .success:
                    self.status.stringValue="Choose a folder with at least two supported image files.";self.updateControls()
                case .failure(let error):
                    self.status.stringValue=error.localizedDescription;self.updateControls()
                }
            }
        }
    }

    private func loadPair(initialProgress: Double, destination: Double? = nil) {
        guard !busy, index>=0, index+1<files.count else { return }
        stop(); busy=true; updateControls()
        let a=files[index],b=files[index+1]
        let widths=[480,960,1440,1920],aw=widths[max(0,resolution.indexOfSelectedItem)]
        names.stringValue="\(index+1)–\(index+2) / \(files.count)   ·   \(a.lastPathComponent) → \(b.lastPathComponent)"
        names.toolTip="\(a.lastPathComponent) → \(b.lastPathComponent)"
        status.stringValue="Preparing photo pair and bidirectional Metal flow…"
        worker.async { [weak self] in
            guard let self else { return }
            let result=Result { try self.engine.load(a,b,analysisWidth:aw) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.busy=false
                switch result {
                case .success(let pair):
                    self.preview.pair=pair;self.empty.isHidden=true;self.setProgress(initialProgress)
                    self.status.stringValue=String(format:"%@  ·  Flow %d × %d  ·  GPU %.2f ms  ·  Pair ready %.0f ms  ·  ←/→ photos, Space replay, ⌘O folder",self.engine.device.name,pair.width,pair.height,pair.gpuMS,pair.totalMS)
                    if let destination { self.animate(to:destination) }
                case .failure(let error):
                    self.preview.pair=nil;self.preview.refresh();self.empty.isHidden=false
                    self.empty.stringValue="Unable to read this pair"
                    self.status.stringValue=error.localizedDescription
                }
                self.updateControls();self.window.makeFirstResponder(self.preview)
            }
        }
    }

    private func setProgress(_ value: Double) {
        let p=max(0,min(1,value));progress.doubleValue=p;percentage.stringValue="\(Int((p*100).rounded()))%"
        preview.progress=Float(p);preview.refresh();updateControls()
    }
    private func stop() { timer?.invalidate();timer=nil }
    @objc private func scrub() { stop();setProgress(progress.doubleValue) }
    @objc private func changeStrength() { preview.strength=strength.floatValue;strengthLabel.stringValue="\(Int(strength.doubleValue*100))%";preview.refresh() }
    @objc private func changeSmoothing() {
        if preview.mode == 3 { rawSmoothing=smoothing.doubleValue }
        if preview.mode == 4 { smoothSmoothing=smoothing.doubleValue }
        if preview.mode == 1 { normalSmoothing=smoothing.doubleValue }
        preview.smoothing=smoothing.floatValue
        smoothingLabel.stringValue="\(Int((smoothing.doubleValue*100).rounded()))%"
        preview.refresh()
    }
    @objc private func changeEffect() {
        preview.mode=[UInt32(4),3,1,0,2][max(0,effect.indexOfSelectedItem)]
        smoothing.doubleValue=preview.mode==3 ? rawSmoothing : preview.mode==1 ? normalSmoothing : smoothSmoothing
        changeSmoothing();updateControls()
        window.makeFirstResponder(preview)
    }
    @objc private func changeEnhancements() {
        preview.adaptive=adaptiveToggle.state == .on
        preview.subpixel=subpixelToggle.state == .on
        preview.occlusion=occlusionToggle.state == .on
        preview.refresh()
        window.makeFirstResponder(preview)
    }
    @objc private func changeResolution() { loadPair(initialProgress:progress.doubleValue) }
    private func navigate(_ direction: Int) {
        guard !busy, let step=navigationStep(direction:direction,index:index,count:files.count,progress:progress.doubleValue,hasPair:preview.pair != nil) else { return }
        lastDirection=direction
        switch step {
        case .animate(let destination): animate(to:destination)
        case .load(let newIndex,let start,let destination):
            index=newIndex;loadPair(initialProgress:start,destination:destination)
        }
    }
    @objc private func previousPair() { navigate(-1) }
    @objc private func nextPair() { navigate(1) }
    @objc private func replay() {
        guard !busy, preview.pair != nil else { return }
        setProgress(lastDirection>0 ? 0 : 1)
        animate(to:lastDirection>0 ? 1 : 0)
    }
    private func animate(to destination: Double) {
        guard !busy,preview.pair != nil else { return }
        stop()
        let start=progress.doubleValue
        lastDirection=destination>=start ? 1 : -1
        let fullDuration=[0.3,0.6,0.8,1.2,2.0][max(0,duration.indexOfSelectedItem)]
        animationDuration=fullDuration*abs(destination-start)
        guard animationDuration>0 else { setProgress(destination);return }
        animationStarted=CACurrentMediaTime()
        let t=Timer(timeInterval:1.0/60.0,repeats:true) { [weak self] _ in
            guard let self else { return }
            let fraction=min(1,(CACurrentMediaTime()-self.animationStarted)/self.animationDuration)
            self.setProgress(fraction>=1 ? destination : start+(destination-start)*fraction)
            if fraction>=1 || self.window.isMiniaturized || !self.window.isVisible { self.stop() }
        }
        timer=t;RunLoop.main.add(t,forMode:.common)
        window.makeFirstResponder(preview)
    }
    private func handleKey(_ code: UInt16) -> Bool {
        switch code { case 123:previousPair();case 124:nextPair();case 49:replay();default:return false }
        return true
    }
}

private func verifyComposite(_ engine: Engine, _ pair: Pair, requireMotion: Bool = true, verifyEnhancements: Bool = false) throws {
    let w=pair.a.width,h=pair.a.height
    let output=try engine.texture(.bgra8Unorm_srgb,w,h,shared:true,usage:[.renderTarget,.shaderRead])
    func render(_ progress: Float,_ mode: UInt32,smoothing: Float=1,adaptive: Bool=false,subpixel: Bool=false,occlusion: Bool=false) throws -> [UInt8] {
        let pass=MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture=output
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        let command=engine.queue.makeCommandBuffer()!, encoder=command.makeRenderCommandEncoder(descriptor:pass)!
        encoder.setRenderPipelineState(engine.render)
        for (i,texture) in pair.textures(adaptive:adaptive,subpixel:subpixel).enumerated() { encoder.setFragmentTexture(texture,index:i) }
        var p=RenderParameters(progress:progress,strength:1,analysisWidth:Float(pair.width),analysisHeight:Float(pair.height),mode:mode,smoothing:smoothing,occlusion:occlusion ? 1 : 0)
        var size=SIMD2<Float>(Float(w),Float(h))
        encoder.setFragmentBytes(&p,length:MemoryLayout<RenderParameters>.stride,index:0)
        encoder.setFragmentBytes(&size,length:MemoryLayout<SIMD2<Float>>.stride,index:1)
        encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
        encoder.endEncoding();command.commit();command.waitUntilCompleted()
        guard command.status == .completed else { throw DemoError(message:"Composite GPU command did not complete.") }
        var pixels=[UInt8](repeating:0,count:w*h*4)
        pixels.withUnsafeMutableBytes { output.getBytes($0.baseAddress!,bytesPerRow:w*4,from:MTLRegionMake2D(0,0,w,h),mipmapLevel:0) }
        return pixels
    }
    let start=try render(0,4,adaptive:true,subpixel:true,occlusion:true), end=try render(1,4,adaptive:true,subpixel:true,occlusion:true), dissolve=try render(0.5,0), flow=try render(0.5,1),raw=try render(0.5,3,smoothing:0),smooth=try render(0.5,4),smoothZero=try render(0.5,4,smoothing:0),smoothStrong=try render(0.5,4,smoothing:2)
    for (frame,texture) in [(start,pair.a),(end,pair.b)] {
        var input=[UInt8](repeating:0,count:w*h*4)
        input.withUnsafeMutableBytes { texture.getBytes($0.baseAddress!,bytesPerRow:w*4,from:MTLRegionMake2D(0,0,w,h),mipmapLevel:0) }
        var mismatched=0
        for i in stride(from:0,to:input.count,by:4) {
            if abs(Int(frame[i])-Int(input[i+2]))>1 || abs(Int(frame[i+1])-Int(input[i+1]))>1 || abs(Int(frame[i+2])-Int(input[i]))>1 { mismatched+=1 }
        }
        guard mismatched==0 else { throw DemoError(message:"Endpoint mismatch at \(mismatched) pixels.") }
    }
    guard !requireMotion || smoothZero != smoothStrong else { throw DemoError(message:"Smoothing control does not change the output.") }
    let motionPixels=stride(from:0,to:dissolve.count,by:4).filter { abs(Int(flow[$0])-Int(dissolve[$0]))>4 || abs(Int(flow[$0+1])-Int(dissolve[$0+1]))>4 || abs(Int(flow[$0+2])-Int(dissolve[$0+2]))>4 }.count
    let rawPixels=stride(from:0,to:dissolve.count,by:4).filter { abs(Int(raw[$0])-Int(dissolve[$0]))>4 }.count
    let smoothPixels=stride(from:0,to:dissolve.count,by:4).filter { abs(Int(smooth[$0])-Int(dissolve[$0]))>4 }.count
    print("Exact Smooth Raw endpoints; flow differs from dissolve in \(motionPixels) pixels; raw \(rawPixels); Smooth Raw \(smoothPixels).")
    guard !requireMotion || (motionPixels>100 && rawPixels>100 && smoothPixels>100) else { throw DemoError(message:"Optical flow composite appears to be a dissolve.") }
    if verifyEnhancements {
        let adaptive=try render(0.5,4,adaptive:true), subpixel=try render(0.5,4,subpixel:true), occlusion=try render(0.5,4,occlusion:true)
        let combined=try render(0.5,4,adaptive:true,subpixel:true,occlusion:true)
        func changed(_ frame: [UInt8]) -> Int {
            stride(from:0,to:smooth.count,by:4).filter { i in (0..<3).contains { abs(Int(frame[i+$0])-Int(smooth[i+$0]))>1 } }.count
        }
        let changes=[changed(adaptive),changed(subpixel),changed(occlusion),changed(combined)]
        print("Independent changed pixels: adaptive \(changes[0]), subpixel \(changes[1]), occlusion \(changes[2]), all \(changes[3]).")
        guard changes.allSatisfy({$0>100}) else { throw DemoError(message:"One enhancement did not change the test frame.") }
    }
}

private func selfTest(_ engine: Engine) throws {
    let cases: [(Int,Int,Int,Double,NavigationStep?)] = [
        (1,0,3,0,.animate(1)),(-1,0,3,0,nil),(-1,0,3,1,.animate(0)),
        (1,0,3,1,.load(1,0,1)),(-1,1,3,0,.load(0,1,0)),
        (1,1,3,1,nil),(-1,1,3,0.5,.animate(0)),(1,1,3,0.5,.animate(1))
    ]
    for (direction,index,count,progress,expected) in cases {
        guard navigationStep(direction:direction,index:index,count:count,progress:progress,hasPair:true)==expected else {
            throw DemoError(message:"Navigation direction self-test failed.")
        }
    }
    print("Forward, backward, reversal and boundary navigation verified.")
    let pair = try engine.synthetic()
    let w=pair.integer.forward.base.width,h=pair.integer.forward.base.height
    let copy = try engine.texture(.rgba16Float,w,h,shared:true,usage:[.shaderRead])
    let command=engine.queue.makeCommandBuffer()!, blit=command.makeBlitCommandEncoder()!
    blit.copy(from:pair.integer.forward.base, to:copy);blit.endEncoding();command.commit();command.waitUntilCompleted()
    guard command.status == .completed else { throw DemoError(message:"Self-test readback failed.") }
    var values=[UInt16](repeating:0,count:w*h*4)
    values.withUnsafeMutableBytes { copy.getBytes($0.baseAddress!,bytesPerRow:w*8,from:MTLRegionMake2D(0,0,w,h),mipmapLevel:0) }
    var correct=0, total=0
    for y in 3..<(h-3) { for x in 3..<(w-3) {
        let i=(y*w+x)*4
        let dx=Float(Float16(bitPattern:values[i])),dy=Float(Float16(bitPattern:values[i+1]))
        if abs(dx-8)<=2 && abs(dy-4)<=2 { correct+=1 };total+=1
    }}
    print("\(engine.device.name) flow \(pair.width)x\(pair.height) GPU \(String(format:"%.2f",pair.gpuMS)) ms; translated blocks \(correct)/\(total)")
    guard correct*100/total>=60 else { throw DemoError(message:"Synthetic translation did not match enough blocks.") }
    try verifyComposite(engine,pair)
    let occluded=try engine.synthetic(withOcclusion:true)
    print("Fractional motion and occlusion test GPU \(String(format:"%.2f",occluded.gpuMS)) ms")
    try verifyComposite(engine,occluded,verifyEnhancements:true)
    func averageFractionalError(_ field: MTLTexture) throws -> Double {
        let width=field.width,height=field.height
        let readback=try engine.texture(.rgba16Float,width,height,shared:true,usage:[.shaderRead])
        let copyCommand=engine.queue.makeCommandBuffer()!,encoder=copyCommand.makeBlitCommandEncoder()!
        encoder.copy(from:field,to:readback);encoder.endEncoding();copyCommand.commit();copyCommand.waitUntilCompleted()
        guard copyCommand.status == .completed else { throw DemoError(message:"Fractional test readback failed.") }
        var pixels=[UInt16](repeating:0,count:width*height*4)
        pixels.withUnsafeMutableBytes { readback.getBytes($0.baseAddress!,bytesPerRow:width*8,from:MTLRegionMake2D(0,0,width,height),mipmapLevel:0) }
        var error=0.0,count=0
        for y in 4..<(height-4) { for x in 4..<(width-4) where x*8<180 || x*8>620 {
            let i=(y*width+x)*4
            let dx=Double(Float16(bitPattern:pixels[i]))-8.5,dy=Double(Float16(bitPattern:pixels[i+1]))-4.5
            error+=hypot(dx,dy);count+=1
        }}
        return error/Double(count)
    }
    let fractional=try engine.synthetic(fractional:true)
    let integerError=try averageFractionalError(fractional.integer.forward.base)
    let subpixelError=try averageFractionalError(fractional.subpixel.forward.base)
    print(String(format:"Fractional background mean endpoint error: integer %.3f, refined %.3f analysis pixels.",integerError,subpixelError))
    guard subpixelError<integerError else { throw DemoError(message:"Subpixel refinement did not improve fractional background motion.") }
}

if let index=CommandLine.arguments.firstIndex(of:"--test-pair"), index+2<CommandLine.arguments.count {
    do {
        let engine=try Engine()
        let pair=try engine.load(URL(fileURLWithPath:CommandLine.arguments[index+1]),URL(fileURLWithPath:CommandLine.arguments[index+2]),analysisWidth:960)
        print("Loaded real files; GPU \(pair.gpuMS) ms, pair ready \(pair.totalMS) ms")
        try verifyComposite(engine,pair,requireMotion:false)
    } catch { fputs("\(error.localizedDescription)\n",stderr);exit(1) }
    exit(0)
}
if CommandLine.arguments.contains("--self-test") {
    do { try selfTest(Engine()) } catch { fputs("\(error.localizedDescription)\n",stderr);exit(1) }
    exit(0)
}
let application=NSApplication.shared
application.setActivationPolicy(.regular)
let appMenu=NSMenu(), appItem=NSMenuItem(), menu=NSMenu()
menu.addItem(NSMenuItem(title:"Quit Optical Flow Lab",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q"))
appItem.submenu=menu;appMenu.addItem(appItem);application.mainMenu=appMenu
do {
    let controller=DemoController(engine:try Engine())
    application.delegate=controller
    withExtendedLifetime(controller) { application.run() }
} catch {
    let alert=NSAlert();alert.messageText="Optical Flow Lab could not start";alert.informativeText=error.localizedDescription;alert.runModal();exit(1)
}
