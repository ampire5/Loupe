import Foundation
import Metal
let source = """
#include <metal_stdlib>
using namespace metal;
kernel void search(texture2d<uint, access::read> a [[texture(0)]], texture2d<uint, access::read> b [[texture(1)]], device int2* out [[buffer(0)]], constant uint& radius [[buffer(1)]], uint lane [[thread_index_in_threadgroup]], uint2 group [[threadgroup_position_in_grid]]) {
    threadgroup ushort reference[64];
    threadgroup ushort tile[24*24];
    threadgroup uint best[64];
    int2 extent = int2(a.get_width(), a.get_height());
    int2 base = int2(group)*8;
    uint width = 8+2*radius;
    reference[lane] = a.read(uint2(clamp(base+int2(lane%8,lane/8),int2(0),extent-1))).r;
    for(uint i=lane;i<width*width;i+=64) tile[i] = b.read(uint2(clamp(base+int2(i%width,i/width)-int2(radius),int2(0),extent-1))).r;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    uint side = 2*radius; uint key=0xffffffffu;
    for(uint k=lane;k<side*side;k+=64) {
        uint dx=k%side,dy=k/side, sad=0;
        for(uint y=0;y<8;y++) for(uint x=0;x<8;x++) sad+=abs(int(reference[y*8+x])-int(tile[(y+dy)*width+x+dx]));
        key=min(key,(sad<<8)|k);
    }
    best[lane]=key;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for(uint n=32;n>0;n/=2) { if(lane<n) best[lane]=min(best[lane],best[lane+n]); threadgroup_barrier(mem_flags::mem_threadgroup); }
    if(lane==0) { uint k=best[0]&255; out[group.y*((a.get_width()+7)/8)+group.x]=int2(k%side,k/side)-int2(radius); }
}
"""
let device = MTLCreateSystemDefaultDevice()!
let lib = try device.makeLibrary(source: source, options: nil)
let pipeline = try device.makeComputePipelineState(function:lib.makeFunction(name:"search")!)
let queue = device.makeCommandQueue()!
print("\(device.name), SIMD \(pipeline.threadExecutionWidth)")
for (w,h) in [(480,270),(960,540),(1920,1080)] {
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.r8Uint,width:w,height:h,mipmapped:false)
    desc.storageMode = .shared; desc.usage = [.shaderRead]
    let a=device.makeTexture(descriptor:desc)!, b=device.makeTexture(descriptor:desc)!
    var rng:UInt32=12345
    let input=(0..<(w*h)).map { _ -> UInt8 in rng = rng &* 1664525 &+ 1013904223; return UInt8(truncatingIfNeeded:rng>>16) }
    let shifted=(0..<(w*h)).map { i in input[max(0,i/w-1)*w+max(0,i%w-2)] }
    let region=MTLRegionMake2D(0,0,w,h)
    input.withUnsafeBytes { a.replace(region:region,mipmapLevel:0,withBytes:$0.baseAddress!,bytesPerRow:w) }
    shifted.withUnsafeBytes { b.replace(region:region,mipmapLevel:0,withBytes:$0.baseAddress!,bytesPerRow:w) }
    let gw=(w+7)/8, gh=(h+7)/8
    let output=device.makeBuffer(length:gw*gh*8,options:.storageModeShared)!
    for r:UInt32 in [8,3] {
        var times:[Double]=[]
        for i in 0..<13 {
            let cmd=queue.makeCommandBuffer()!, enc=cmd.makeComputeCommandEncoder()!
            enc.setComputePipelineState(pipeline); enc.setTexture(a,index:0); enc.setTexture(b,index:1); enc.setBuffer(output,offset:0,index:0)
            var radius=r; enc.setBytes(&radius,length:4,index:1)
            enc.dispatchThreadgroups(MTLSize(width:gw,height:gh,depth:1),threadsPerThreadgroup:MTLSize(width:64,height:1,depth:1)); enc.endEncoding(); cmd.commit(); cmd.waitUntilCompleted()
            guard cmd.status == .completed else { fatalError("\(String(describing:cmd.error))") }
            if i>=3 { times.append((cmd.gpuEndTime-cmd.gpuStartTime)*1000) }
        }
        let values=output.contents().bindMemory(to:SIMD2<Int32>.self,capacity:gw*gh)
        var correct=0, total=0
        for y in 1..<(gh-1) { for x in 1..<(gw-1) { total+=1; if values[y*gw+x] == SIMD2<Int32>(2,1) { correct+=1 } } }
        times.sort(); print("\(w)x\(h) \(2*r)x\(2*r) median \(String(format:"%.3f",times[5]))ms p90 \(String(format:"%.3f",times[8]))ms correct \(correct)/\(total)")
    }
}
