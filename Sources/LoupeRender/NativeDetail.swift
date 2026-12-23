import Foundation
import LoupeCore
import Metal

/// Read a few native patches, never a resampled level or a full image buffer.
/// One small blit can be outstanding across all viewers. A busy renderer wins.
package actor NativeDetail {
    package static let shared = NativeDetail()
    private var busy = false

    package func losses(_ snapshot:TiledImage, native:CGSize, targets:[CGRect]) async -> [Double]? {
        guard !busy, !targets.isEmpty, targets.count <= 8, !Task.isCancelled else { return nil }
        busy = true
        defer { busy = false }
        let context = MetalContext.shared
        await context.frames.quiet()
        guard !Task.isCancelled, context.frames.inFlight == 0 else { return nil }
        let source = snapshot.montageSource()
        let grid = source.image.grid
        let w = grid.imageSize.width, h = grid.imageSize.height
        let side = 32, stride = 256, length = side*stride
        let tile = TileGrid.tileSize
        guard native.width == CGFloat(w), native.height == CGFloat(h), w >= side, h >= side,
              !source.resident.hasAlpha, let texture = source.resident.views.first ?? nil,
              texture.pixelFormat == .bgra8Unorm_srgb || texture.pixelFormat == .bgra8Unorm else { return nil }
        let taps = [(0.5,0.5),(0.28,0.5),(0.72,0.5),(0.5,0.28),(0.5,0.72)]
        guard let buffer = context.device.makeBuffer(length:length*taps.count*targets.count,options:.storageModeShared),
              let command = context.uploadQueue.makeCommandBuffer(),
              let encoder = command.makeBlitCommandEncoder() else { return nil }
        func origin(_ fraction:Double,_ extent:Int) -> Int {
            let center = Int(min(1,max(0,fraction))*Double(extent))
            let start = min(extent-side,max(0,center-side/2))
            return min(start,(start/tile+1)*tile-side)
        }
        for (index,box) in targets.enumerated() {
            for (j,tap) in taps.enumerated() {
                let x = origin(box.minX+box.width*tap.0,w), y = origin(box.minY+box.height*tap.1,h)
                let point = MTLOrigin(x:x%tile+TileGrid.apron,y:y%tile+TileGrid.apron,z:0)
                encoder.copy(from:texture,sourceSlice:y/tile*grid.columns(0)+x/tile,sourceLevel:0,
                             sourceOrigin:point,sourceSize:MTLSize(width:side,height:side,depth:1),to:buffer,
                             destinationOffset:(index*taps.count+j)*length,destinationBytesPerRow:stride,
                             destinationBytesPerImage:length)
            }
        }
        encoder.endEncoding()
        let ok:Bool = await withCheckedContinuation { continuation in
            command.addCompletedHandler { continuation.resume(returning:$0.status == .completed) }
            command.commit()
        }
        guard ok, !Task.isCancelled else { return nil }
        return targets.indices.map { index in
            let strengths = taps.indices.map { j in
                Self.strength(buffer.contents().advanced(by:(index*taps.count+j)*length),side:side,stride:stride)
            }.sorted()
            // Two patches must agree. A lone hair or specular edge is insufficient.
            return strengths[3]
        }.map { max(0,min(1,1-$0)) }
    }

    private static func strength(_ bytes:UnsafeRawPointer,side:Int,stride:Int) -> Double {
        let p = bytes.assumingMemoryBound(to:UInt8.self)
        func luma(_ i:Int) -> Int { (Int(p[i])+2*Int(p[i+1])+Int(p[i+2]))/4 }
        var gradient = 0, curvature = 0
        for y in 1..<(side-1) {
            for x in 1..<(side-1) {
                let i = y*stride+x*4
                let l = luma(i-4), r = luma(i+4), t = luma(i-stride), b = luma(i+stride)
                let g = abs(l-r)+abs(t-b)
                guard g >= 12 else { continue }
                let c = 2*luma(i)
                gradient += g
                curvature += min(g,abs(l+r-c)+abs(t+b-c))
            }
        }
        // Weak natural texture alone is inconclusive. Never veto a shot on it.
        guard gradient > 600 else { return 0.72 }
        return min(1,Double(curvature)/Double(gradient)*2.6)
    }
}
