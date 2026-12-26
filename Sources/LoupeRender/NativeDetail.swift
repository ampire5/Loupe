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

    static func strength(_ bytes:UnsafeRawPointer,side:Int,stride:Int) -> Double {
        let p = bytes.assumingMemoryBound(to:UInt8.self)
        func luma(_ i:Int) -> Int { (Int(p[i])+2*Int(p[i+1])+Int(p[i+2]))/4 }
        var gradient = 0, curvature = 0
        // Mixed differences reject noise that would otherwise score as sharp.
        // Look for repeated 8-pixel seams in either axis, independent of phase.
        var mixed = 0, variation = 0
        var edges = 0, halos = 0
        // Paired overshoot on opposite sides of a strong edge can otherwise
        // score as fine detail. Require two smaller, reversed gradients.
        func inspect(_ before:Int,_ a:Int,_ b:Int,_ after:Int) {
            let jump = b-a, size = abs(jump)
            guard size >= 40 else { return }
            edges += 1
            let left = before-a, right = b-after
            if left*jump > 0, right*jump > 0, min(abs(left),abs(right)) >= max(6,size/12),
               max(abs(left),abs(right)) < size/2 { halos += 1 }
        }
        var columns = [Int](repeating:0,count:side), rows = columns
        for y in 1..<(side-1) {
            for x in 1..<(side-1) {
                let i = y*stride+x*4
                let l = luma(i-4), r = luma(i+4), t = luma(i-stride), b = luma(i+stride)
                let v = luma(i), dx = abs(r-v), dy = abs(b-v)
                if dx >= 40 && x+2 < side { inspect(l,v,r,luma(i+8)) }
                if dy >= 40 && y+2 < side { inspect(t,v,b,luma(i+2*stride)) }
                variation += dx+dy
                mixed += abs(v-r-b+luma(i+stride+4))
                columns[x] += dx
                rows[y] += dy
                let g = abs(l-r)+abs(t-b)
                guard g >= 12 else { continue }
                let c = 2*v
                gradient += g
                curvature += min(g,abs(l+r-c)+abs(t+b-c))
            }
        }
        // Weak natural texture alone is inconclusive. Never veto a shot on it.
        let n = Double((side-2)*(side-2))
        let residual = Double(mixed)/n
        let ratio = Double(mixed)/Double(max(1,variation))
        let noise = min(1,max(0,(ratio-0.42)/0.28))*min(1,max(0,(residual-4)/13))
        func blocking(_ lines:[Int]) -> Double {
            let total = lines.reduce(0,+)
            guard total > 0 else { return 0 }
            var worst = 0.0
            for phase in 0..<8 {
                var j = phase, sum = 0, hits = 0
                while j < side {
                    sum += lines[j]
                    if lines[j] > 4*(side-2) { hits += 1 }
                    j += 8
                }
                if hits >= 3 {
                    worst = max(worst,(Double(sum)/Double(total)-0.32)*1.6)
                }
            }
            return min(1,worst)
        }
        let ringing = min(1,Double(halos)/Double(max(8,edges))*1.5)
        let defects = max(noise,blocking(columns),blocking(rows),ringing)
        let detail = gradient > 600 ? min(1,Double(curvature)/Double(gradient)*2.6) : 0.72
        return min(detail,1-0.86*defects)
    }
}
