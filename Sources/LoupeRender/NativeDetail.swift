import Foundation
import LoupeCore
import Metal

/// Read small patches. A large preview may establish softness, never native sharpness.
/// One small blit can be outstanding across all viewers. A busy renderer wins.
package actor NativeDetail {
    package static let shared = NativeDetail()
    private var busy = false

    package struct Reading: Equatable, Sendable {
        package enum Signal: Sendable {
            case clear, sparse, soft, resampled, noise, blocks, halos
        }
        package let loss:Double
        package let signal:Signal
        package let patches:Int
        package let sampleScale:Double

        package let focus:Double, cleanliness:Double
        package let focusConfidence:Double, cleanConfidence:Double
        package let sampleCount:Int

        package init(loss:Double,signal:Signal,patches:Int,sampleScale:Double = 1,
                     focus:Double? = nil, cleanliness:Double? = nil, focusConfidence:Double? = nil,
                     cleanConfidence:Double? = nil, sampleCount:Int = 5) {
            self.focus = focus ?? (signal == .soft ? 1-loss : 1)
            self.cleanliness = cleanliness ?? (signal == .soft ? 1 : 1-loss)
            self.focusConfidence = focusConfidence ?? (signal == .sparse ? 0 : 1)
            self.cleanConfidence = sampleScale < 1 ? 0 : cleanConfidence ?? (signal == .sparse ? 0 : 1)
            self.sampleCount = sampleCount
            self.loss = loss
            self.signal = signal
            self.patches = patches
            self.sampleScale = sampleScale
        }
    }

    package func losses(_ snapshot:TiledImage, native:CGSize, targets:[CGRect],allowReduced:Bool = false) async -> [Reading]? {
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
        let original = native.width == CGFloat(w) && native.height == CGFloat(h)
        let scale = Double(max(w,h))/max(native.width,native.height)
        guard original || (allowReduced && scale >= 0.5 && scale < 1 &&
                            abs(min(native.width,native.height)*scale-Double(min(w,h))) <= 1),
              w >= side, h >= side,
              !source.resident.hasAlpha, let texture = source.resident.views.first ?? nil,
              texture.pixelFormat == .bgra8Unorm_srgb || texture.pixelFormat == .bgra8Unorm else { return nil }
        let taps = [(0.5,0.5),(0.28,0.5),(0.72,0.5),(0.5,0.28),(0.5,0.72),
                    (0.28,0.28),(0.72,0.28),(0.28,0.72),(0.72,0.72),
                    (0.14,0.5),(0.86,0.5),(0.5,0.14),(0.5,0.86)]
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
        var results = [Reading]()
        for index in targets.indices {
            guard !Task.isCancelled, context.frames.inFlight == 0 else { return nil }
            let base = buffer.contents().advanced(by:index*taps.count*length)
            results.append(Self.measure(base,length:length,stride:stride,scale:original ? 1 : scale))
        }
        return results
    }

    static func measure(_ base:UnsafeRawPointer,length:Int,stride:Int,scale:Double) -> Reading {
        func sample(_ j:Int) -> Patch? { strength(base.advanced(by:j*length),side:32,stride:stride) }
        var samples = (0..<5).map(sample)
        // Stop early only when the central cross agrees on clean edges.
        if samples.compactMap({ $0 }).filter({ $0.strength >= 0.8 && $0.support >= 1 }).count < 4 {
            samples += (5..<13).map(sample)
        }
        let result = consensus(samples)
        guard scale < 1 else { return result }
        // The preview's interpolation grid and grain do not describe the source.
        // A broad edge on the reduced grid spans still more source pixels.
        // Avoid extrapolating this correction into high-frequency detail.
        let soft = result.focus < 0.65 && result.focusConfidence > 0
        let focus = result.focus*(1-(1-scale)*max(0,1-result.focus/0.65))
        return Reading(loss:soft ? 1-focus : 0,signal:soft ? .soft : .sparse,
                       patches:result.patches,sampleScale:scale,focus:focus,
                       focusConfidence:soft ? result.focusConfidence : 0,sampleCount:samples.count)
    }

    struct Patch {
        let strength:Double
        let signal:Reading.Signal
        var edge:Double? = nil
        var defect:Double = 0
        var support:Double = 1
    }

    static func consensus(_ samples:[Patch?]) -> Reading {
        let measured = samples.compactMap { $0 }
        let n = measured.count
        guard n >= 3 else { return Reading(loss:0.28,signal:.sparse,patches:n,sampleCount:samples.count) }
        // Two supported edges can establish focus amid smooth surroundings.
        // A defect must recur independently, even if sharp patches exist.
        let sorted = measured.sorted { ($0.edge ?? $0.strength) < ($1.edge ?? $1.strength) }
        let subject = sorted[n-2]
        let focus = subject.edge ?? subject.strength
        let strongest = sorted[n-1]
        let disagreement = max(0,(strongest.edge ?? strongest.strength)-focus)
        let artifact = measured.sorted { $0.defect > $1.defect }[max(1,n/3)]
        let clean = 1-artifact.defect
        let confidence = min(1,measured.reduce(0) { $0+$1.support }/3)
        let signal:Reading.Signal = min(focus,clean) >= 0.70 ? .clear : clean < focus ? artifact.signal : .soft
        return Reading(loss:1-min(focus,clean),signal:signal,patches:n,focus:focus,cleanliness:clean,
                       focusConfidence:confidence*(1-0.31*disagreement),cleanConfidence:min(1,Double(n)/5),sampleCount:samples.count)
    }

    static func strength(_ bytes:UnsafeRawPointer,side:Int,stride:Int) -> Patch? {
        let p = bytes.assumingMemoryBound(to:UInt8.self)
        func luma(_ i:Int) -> Int { (Int(p[i])+2*Int(p[i+1])+Int(p[i+2]))/4 }
        var gradient = 0, curvature = 0
        // Mixed differences reject noise that would otherwise score as sharp.
        // Look for repeated 8-pixel seams in either axis, independent of phase.
        var mixed = 0, variation = 0, chroma = 0
        var transitions = 0, peaks = 0
        func contour(_ i:Int,_ d:Int,_ jump:Int) {
            guard jump >= 7 else { return }
            let a = luma(i-3*d), b = luma(i+4*d)
            let span = abs(a-b)
            guard span >= 25, jump >= abs(luma(i)-luma(i-d)), jump > abs(luma(i+d)-luma(i+2*d)) else { return }
            transitions += 1
            if jump*3 >= span { peaks += 1 }
        }
        // Interpolation spreads one transition over adjacent pixels.
        // Track signed gradient correlation and repeated linear segments.
        var energy = 0, correlation = 0, linear = 0
        func transition(_ a:Int,_ b:Int) {
            let power = a*a+b*b
            energy += power
            correlation += 2*a*b
            if abs(a-b) <= 1 && power >= 32 { linear += power }
        }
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
                if x >= 3 && x+4 < side { contour(i,4,dx) }
                if y >= 3 && y+4 < side { contour(i,stride,dy) }
                let cross = v-r-b+luma(i+stride+4)
                for k in [i,i+2] {
                    let channel = Int(p[k])-Int(p[k+4])-Int(p[k+stride])+Int(p[k+stride+4])
                    chroma += abs(channel-cross)
                }
                if dx >= 40 && x+2 < side { inspect(l,v,r,luma(i+8)) }
                if dy >= 40 && y+2 < side { inspect(t,v,b,luma(i+2*stride)) }
                transition(v-l,r-v)
                transition(v-t,b-v)
                variation += dx+dy
                mixed += abs(cross)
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
        let grain = min(1,max(0,(ratio-0.42)/0.28))*min(1,max(0,(residual-4)/13))
        let noise = max(grain,min(1,max(0,(Double(chroma)/(2*n)-6)/15)))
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
        // Resampling leaves alternating strong and weak grid lines in both
        // directions. A single sharp contour must not trigger this check.
        func replicated(_ lines:[Int], period:Int) -> Double {
            var low = Double.infinity, high = 0.0
            for phase in 1...period {
                var sum = 0, count = 0, hits = 0
                for j in Swift.stride(from:phase,to:side-1,by:period) {
                    sum += lines[j]
                    count += 1
                    if lines[j] > side-2 { hits += 1 }
                }
                let mean = Double(sum)/Double(max(1,count))
                low = min(low,mean)
                if hits >= 3 { high = max(high,mean) }
            }
            guard high > 0 else { return 0 }
            return min(1,max(0,(0.62-low/high)*5))
        }
        var enlargement = 0.0
        if gradient > 600 {
            let smooth = (Double(correlation)/Double(energy)-0.58)*4
            let ramps = (Double(linear)/Double(energy)-0.25)*5
            enlargement = min(1,max(0,smooth,ramps))
            for period in 2...4 {
                enlargement = max(enlargement,min(replicated(columns,period:period),replicated(rows,period:period)))
            }
        }
        let ringing = min(1,Double(halos)/Double(max(8,edges))*1.5)
        let blocks = max(blocking(columns),blocking(rows))
        let defects = max(enlargement,noise,blocks,ringing)
        if gradient <= 600 && defects <= 0.35 {
            // A broad, low-contrast transition can miss every 12-code
            // threshold. Test whether variation builds over 4 and 8 pixels.
            // Flat fields and fine grain have no such sustained rise.
            guard side > 8 else { return nil }
            var near = 0, middle = 0, far = 0
            func span(_ i:Int,_ d:Int) {
                let a = luma(i)
                near += abs(luma(i+d)-a)
                middle += abs(luma(i+4*d)-a)
                far += abs(luma(i+8*d)-a)
            }
            for y in 0..<side {
                for x in 0..<(side-8) {
                    span(y*stride+x*4,4)
                    span(x*stride+y*4,stride)
                }
            }
            let pairs = 2*side*(side-8)
            guard far*2 >= pairs*3, near < 3*pairs, middle*5 >= 9*near,
                  far*20 > 23*middle else { return nil }
            return Patch(strength:max(0.08,0.55-Double(middle)/Double(max(1,near))*0.15),signal:.soft,support:0.40)
        }
        let detail = gradient > 600 ? min(1,Double(curvature)/Double(gradient)*2.6) : 1
        let edge = transitions >= 6 ? min(1,Double(peaks)/Double(transitions)*1.6) : 0
        // Fine residuals can inflate curvature without producing an edge.
        let focus = max(detail*min(1,0.25+Double(gradient)/14000),edge)
        let strength = min(focus,1-0.86*defects)
        let signal:Reading.Signal
        if defects <= 0.34 { signal = focus >= 0.7 ? .clear : .soft }
        else if defects == enlargement { signal = .resampled }
        else if defects == noise { signal = .noise }
        else if defects == blocks { signal = .blocks }
        else { signal = .halos }
        return Patch(strength:strength,signal:signal,edge:focus,defect:0.86*defects,
                     support:transitions >= 6 || gradient > 3000 ? 1 : 0.45)
    }
}
