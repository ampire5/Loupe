import Foundation
import LoupeCore

extension ForegroundMap {
    // Score the continuity of the two outer edges without penalizing a
    // smooth diagonal. Disconnected bands and jumpy edges cost more.
    static func rimLoss(_ rows:[CGRect]) -> CGFloat {
        guard rows.count > 2 else { return 1 }
        var loss:CGFloat = 0
        for (a,b) in zip(rows,rows.dropFirst()) {
            let jump = max(abs(a.minX-b.minX),abs(a.maxX-b.maxX))
            loss += min(1,max(0,jump-0.045)*6)
            if b.minY > a.maxY+0.001 { loss += 2 }
        }
        return min(1,loss/CGFloat(rows.count-1))
    }

    // Width measured from the outside screen edge. A pair of passes
    // bounds the slope without ever shaving a row off the silhouette.
    static func contactWidths(_ rows:[CGRect],trim:CGRect,right:Bool) -> [CGFloat] {
        let n = 32
        var widths = [CGFloat](repeating:0.14,count:n)
        for band in rows {
            let outer = right ? trim.maxX-band.minX : band.maxX-trim.minX
            let a = max(0,Int(floor((band.minY-trim.minY)/trim.height*CGFloat(n))))
            let b = min(n,Int(ceil((band.maxY-trim.minY)/trim.height*CGFloat(n))))
            guard a < b else { continue }
            for k in a..<b { widths[k] = max(widths[k],min(1,(outer+0.014)/trim.width)) }
        }
        let slope = min(0.08,trim.height/trim.width/CGFloat(n))
        for i in 1..<n { widths[i] = max(widths[i],widths[i-1]-slope) }
        for i in (0..<(n-1)).reversed() { widths[i] = max(widths[i],widths[i+1]-slope) }
        // A straight supporting cut is calmer for almost linear contours.
        let step = (widths[n-1]-widths[0])/CGFloat(n-1)
        let offset = widths.indices.map { widths[$0]-CGFloat($0)*step }.max() ?? 1
        let line = widths.indices.map { min(1,offset+CGFloat($0)*step) }
        if zip(line,widths).allSatisfy({ $0-$1 < 0.06 }) { return line }
        return widths
    }

    static func contactMatte(_ widths:[CGFloat],right:Bool) -> ForegroundMap? {
        guard widths.count == 32 else { return nil }
        var data = Data(repeating:0,count:side*side/8)
        data.withUnsafeMutableBytes { (bytes:UnsafeMutableRawBufferPointer) in
            for y in 0..<side {
                let t = (CGFloat(y)+0.5)/5-0.5
                let k = y/5, other = max(0,min(31,k+(t < CGFloat(k) ? -1 : 1)))
                let width = max(widths[k],widths[k]+(widths[other]-widths[k])*abs(t-CGFloat(k)))
                let pixels = min(side,Int(ceil(width*CGFloat(side))))
                for i in 0..<pixels {
                    let x = right ? side-1-i : i
                    bytes[y*side/8+x/8] |= UInt8(1 << (x%8))
                }
            }
        }
        return ForegroundMap(data)
    }

    // Bridge interior gaps without growing the outer contour.
    func insetMatte() -> ForegroundMap {
        guard count == 1 else { return self }
        var data = bits
        let stride = Self.side/8
        data.withUnsafeMutableBytes { (p:UnsafeMutableRawBufferPointer) in
            for y in 0..<Self.side {
                var last = -1
                for x in 0..<Self.side {
                    guard p[y*stride+x/8] & (1 << (x%8)) != 0 else { continue }
                    if last >= 0, x-last > 1, x-last <= 5 {
                        for k in (last+1)..<x { p[y*stride+k/8] |= 1 << (k%8) }
                    }
                    last = x
                }
            }
            for i in stride..<(p.count-stride) {
                p[i] |= p[i-stride] & p[i+stride]
            }
        }
        return ForegroundMap(data) ?? self
    }
}

extension SequenceLabPlan.Shot {
    var previewRegions:[CGRect] {
        var result = [CGRect]()
        for rect in faces + protectedDetails + subjects.keys.sorted().compactMap({ subjects[$0] }) + portraitBounds {
            if !rect.isEmpty && !result.contains(rect) { result.append(rect) }
            if result.count == 18 { break }
        }
        return result
    }

    mutating func setForeground(_ map:ForegroundMap?) {
        guard let map else { return }
        stored.instances = map
        stored.instanceBands = (0..<map.count).map { map.instance($0)?.occupiedRows() ?? [] }
        for i in instanceBands.indices {
            let bounds = instanceBands[i].reduce(CGRect.null) { $0.union($1) }
            guard !bounds.isEmpty else { continue }
            let keys = Set(subjects.compactMap { map.owner(of:$0.value) == i ? $0.key : nil })
            stored.participants[i] = .init(local:i,bounds:bounds,keys:keys)
        }
        let anchor = interaction ?? focus ?? faces.first
        let selected = anchor.flatMap { map.owner(of:$0) }
        // A joint action may straddle labels. Never promote an arbitrary
        // larger bystander to protagonist when ownership is ambiguous.
        if let interaction, map.count > 1 {
            let related = (faces+Array(subjects.values)).filter { $0.intersects(interaction) }
            let ids = Set(related.compactMap { map.owner(of:$0) })
            if ids.count > 1 {
                // Keep both silhouettes for seam placement without attributing
                // a shared action to a single person.
                silhouette = ids.sorted().flatMap { instanceBands[$0] }
                return
            }
        }
        guard let selected = selected ?? (map.count == 1 ? 0 : nil),
              let primary = map.instance(selected) else { return }
        let rows = instanceBands[selected]
        let area = rows.reduce(CGFloat.zero) { $0+$1.width*$1.height }
        guard area > 0.015, area < 0.94 else { return }
        stored.foreground = primary
        silhouette = rows
    }

    var foregroundBounds:CGRect? {
        guard !silhouette.isEmpty else { return nil }
        return silhouette.reduce(CGRect.null) { $0.union($1) }
    }

    // Mask bands are conservative. Only replace the exact enclosing box of
    // that instance, never a face, interaction or separately protected detail.
    func seamRegions(_ boxes:[CGRect], margin:CGFloat) -> [CGRect] {
        let unit = CGRect(x:0,y:0,width:1,height:1)
        var regions = boxes
        for strips in outlines {
            let bounds = strips.reduce(CGRect.null) { $0.union($1) }
            guard !bounds.isEmpty, boxes.contains(where:{ $0.intersects(bounds) }) else { continue }
            if bounds != interaction && !faces.contains(bounds) && !portraitBounds.contains(bounds)
                && !protectedDetails.contains(bounds) {
                regions.removeAll { $0 == bounds }
            }
            regions += strips
        }
        return regions.compactMap {
            let p = $0.insetBy(dx:-margin/max(1,aspect),dy:-margin).intersection(unit)
            return p.isEmpty ? nil : p
        }
    }

    // Pose estimates are optional. If there is no room for them the planner
    // retries with only the measured protection. Sample limbs along their
    // length so the empty corners of a tilted limb stay available.
    static func poseBands(_ poses:[[Int:CGPoint]], aspect:CGFloat) -> [CGRect] {
        let unit = CGRect(x:0,y:0,width:1,height:1)
        var result = [CGRect]()
        for pose in poses.prefix(3) {
            guard let neck = pose[1], let root = pose[8] else { continue }
            let length = hypot((neck.x-root.x)*aspect,neck.y-root.y)
            guard length > 0.06 else { continue }
            let radius = min(0.075,max(0.018,length*0.14))
            for (a,b) in [(1,8),(2,3),(9,10),(2,4),(3,5),(4,6),(5,7),(9,11),(10,12),(11,13),(12,14)] {
                guard let p = pose[a], let q = pose[b] else { continue }
                let dy = radius * (a == 1 ? 1.8 : 1)
                let dx = dy/max(0.2,aspect)
                let steps = min(6,max(1,Int(ceil(abs(q.y-p.y)/dy))))
                var start = p
                for i in 1...steps {
                    let t = CGFloat(i)/CGFloat(steps)
                    let end = CGPoint(x:p.x+(q.x-p.x)*t,y:p.y+(q.y-p.y)*t)
                    let r = CGRect(x:min(start.x,end.x),y:min(start.y,end.y),
                                   width:abs(start.x-end.x),height:abs(start.y-end.y))
                    result.append(r.insetBy(dx:-dx,dy:-dy).intersection(unit))
                    start = end
                }
            }
        }
        return result
    }

    // Recover a clipped contour locally. A tight insert must not zoom out
    // just to pull in a distant part of the same figure.
    func contourContext(_ crop:CGRect, focus:CGRect, tight:Bool) -> CGRect {
        guard !focus.isEmpty else { return .null }
        let unit = CGRect(x:0,y:0,width:1,height:1)
        let near = focus.insetBy(dx:-crop.width*0.12,dy:-crop.height*0.12)
        var keep = focus
        func consider(_ band:CGRect) {
            guard band.intersects(near), band.intersects(crop) else { return }
            let padded = band.insetBy(dx:-crop.width*0.025,dy:-crop.height*0.025).intersection(unit)
            guard !crop.contains(padded) else { return }
            let next = keep.union(padded)
            let limit:CGFloat = tight ? 1.04 : 1.12
            guard next.width <= crop.width*limit, next.height <= crop.height*limit else { return }
            keep = next
        }
        for detail in protectedDetails where detail.intersects(focus) { consider(detail) }
        // A horizontal silhouette band may include a crossing limb well
        // outside the subject of this close-up. Keep local context only.
        if tight && !silhouette.isEmpty {
            let local = focus.insetBy(dx:-crop.width*0.07,dy:-crop.height*0.07)
            for band in silhouette where band.intersects(focus) { consider(band.intersection(local)) }
            return keep
        }
        for shape in outlines { for band in shape { consider(band) } }
        if let instances, instances.count > 1 {
            if let index = instances.owner(of:focus), instanceBands.indices.contains(index) {
                for band in instanceBands[index] { consider(band) }
            } else if interaction == focus {
                for group in instanceBands {
                    for band in group where band.intersects(focus) { consider(band) }
                }
            }
        } else {
            for band in silhouette { consider(band) }
        }
        if silhouette.isEmpty { for band in poseContext { consider(band) } }
        return keep
    }
}

extension SequenceLabPlan {
    // A matte can use a corner even when a rectangular panel would cover
    // the lead. Check the occupied rows, including the soft rim, on the page.
    func foregroundCard(_ ids:[Int],theme:String,main:CGRect,guards:[CGRect],aspect:CGFloat) -> CardSpread? {
        guard ids.count == 2, main.width <= 1.20, main.height <= 1.002 else { return nil }
        let side = shots[ids[1]]
        guard let target = side.subjects[theme], let instances = side.instances,
              let owner = instances.owner(of:target), let original = instances.instance(owner),
              side.instanceBands.indices.contains(owner) else { return nil }
        let bands = original.bands
        let rim = ForegroundMap.rimLoss(bands)
        guard rim < 0.46 else { return nil }
        let bounds = bands.reduce(CGRect.null) { $0.union($1) }
        let area = bands.reduce(CGFloat.zero) { $0+$1.width*$1.height }
        guard !bounds.isEmpty, area > 0.06, area < 0.78, bounds.height > 0.38,
              side.faces.allSatisfy({ !target.intersects($0) || instances.owner(of:$0) == owner })
        else { return nil }
        let unit = CGRect(x:0,y:0,width:1,height:1)
        // Retain a feather margin. Place the visible plane, rather than
        // reserving the entire source rectangle for transparent pixels.
        let trim = bounds.insetBy(dx:-0.025,dy:-0.025).intersection(unit)
        let primary = shots[ids[0]]
        let contact = editorial ? [false,true].map { ForegroundMap.contactWidths(bands,trim:trim,right:$0) } : []
        let contactBands = contact.enumerated().map { side, widths in
            widths.indices.map { k -> CGRect in
                let width = max(widths[k],widths[max(0,k-1)],widths[min(31,k+1)])*trim.width
                return CGRect(x:side == 1 ? trim.maxX-width : trim.minX,y:trim.minY+CGFloat(k)*trim.height/32,
                              width:width,height:trim.height/32)
            }
        }
        let subjectSample = side.quality?.sample(target)
        var best:CardSpread?, score:CGFloat = 0
        let candidates = primary.placements(main,protecting:guards)
        for main in candidates {
            if Task.isCancelled { return nil }
            evaluate(main)
        }
        if let card = best, editorial {
            let right = card.boxes[1].minX > 0
            best?.matte = ForegroundMap.contactMatte(contact[right ? 1 : 0],right:right)
            best?.matteCrop = nil
        } else if best != nil { best?.matte = original.insetMatte() }
        return best

        func evaluate(_ main:CGRect) {
            let blocked = guards.map {
                CGRect(x:($0.minX-main.minX)/main.width,y:($0.minY-main.minY)/main.height,
                       width:$0.width/main.width,height:$0.height/main.height)
            }
            let background = primary.silhouette.map {
                CGRect(x:($0.minX-main.minX)/main.width,y:($0.minY-main.minY)/main.height,
                       width:$0.width/main.width,height:$0.height/main.height)
            }
            // Full height is especially useful for a figure touching both the
            // top and bottom. Only the inner edge then needs transparent space.
            for width:CGFloat in [side.aspect/aspect,0.56,0.49,0.42,0.36] where width <= 0.92 {
                guard width*aspect/side.aspect <= 1.0001 else { continue }
                let height = min(1,width*aspect/side.aspect)
                guard (height > 0.999 || height <= 0.86), width*height*area < 0.42,
                      min(target.width*width,target.height*height) > 0.035 else { continue }
                for right in [true,false] {
                    guard right ? bounds.minX > 0.025 : bounds.maxX < 0.975 else { continue }
                    let w = width*trim.width, h = height*trim.height
                    for alignment:CGFloat in [1,0,0.5] {
                        if h >= 0.999 && alignment != 1 { continue }
                        if h < 0.999 {
                            if alignment > 0 && bounds.minY <= 0.025 { continue }
                            if alignment < 1 && bounds.maxY >= 0.975 { continue }
                        }
                        let card = CGRect(x:right ? 1-w : 0,y:(1-h)*alignment,width:w,height:h)
                        let x = card.minX-trim.minX*width, y = card.minY-trim.minY*height
                        var overlap:CGFloat = 0
                        let occupied = editorial ? contactBands[right ? 1 : 0] : bands
                        let clear = occupied.allSatisfy { band in
                            let r = CGRect(x:x+band.minX*width,y:y+band.minY*height,
                                           width:band.width*width,height:band.height*height)
                            guard !blocked.contains(where:{ $0.intersects(r.insetBy(dx:-0.012,dy:-0.02)) }) else { return false }
                            for base in background where base.intersects(r) {
                                let shared = base.intersection(r)
                                overlap += shared.width*shared.height
                            }
                            return true
                        }
                        // Keep the figure on the photograph, even with a small
                        // fit margin. A floating cutout over empty padding fails.
                        let edge = right ? (1-main.minX)/main.width : -main.minX/main.width
                        let reach = right ? edge-x-bounds.minX*width : x+bounds.maxX*width-edge
                        guard reach >= bounds.width*width*0.75 else { continue }
                        guard clear else { continue }
                        var penalty = rim*0.12
                        if let subjectSample, let quality = primary.quality {
                            let patch = CGRect(x:main.minX+card.minX*main.width,y:main.minY+card.minY*main.height,
                                               width:card.width*main.width,height:card.height*main.height).intersection(unit)
                            guard !patch.isEmpty else { continue }
                            let backdrop = quality.sample(patch)
                            let exposure = abs(subjectSample.light-backdrop.light)/255
                            let softness = subjectSample.penalty(relativeTo:backdrop)
                            penalty += CGFloat(max(0,exposure-0.30)*0.08 + softness*0.045)
                        }
                        let value = min(0.17,width*height*area)-overlap*2-0.25*max(0,main.width-1)-penalty
                        if value > score {
                            score = value
                            best = CardSpread(aspect:aspect,boxes:[unit,card],crops:[ids[0]:main,ids[1]:trim],
                                              mask:37,reason:editorial ? "Framing · contact edge" : "Framing · isolated foreground",matte:original,matteCrop:trim)
                        }
                    }
                }
            }
        }
    }

    /// Only bend inside the overlap of an already viable pair. Project
    /// constraints onto both endpoints of every touched segment, then
    /// smooth within those intervals. A straight cut remains the fallback.
    func shaped(_ spread:CardSpread,beat:Beat) -> CardSpread {
        let ids = beat.panels
        guard ids.count == 2, spread.boxes.count == 2, ids.allSatisfy({ $0 >= 0 }) else { return spread }
        guard spread.layout == .oblique, ids.contains(where:{ !shots[$0].silhouette.isEmpty }) else { return spread }
        let lo = max(spread.boxes[0].minX,spread.boxes[1].minX)
        let hi = min(spread.boxes[0].maxX,spread.boxes[1].maxX)
        guard hi-lo > 0.075 else { return spread }
        let n = 32
        let original = (0...n).map { i in
            lo+(hi-lo)*CGFloat(spread.mask == 40 ? i : n-i)/CGFloat(n)
        }
        var lower = Array(repeating:lo,count:n+1), upper = Array(repeating:hi,count:n+1)
        var push = Array(repeating:CGFloat.zero,count:n+1), pull = push
        for j in ids.indices {
            let id = ids[j], shot = shots[id], slot = spread.boxes[j]
            guard let crop = spread.crops[id] else { return spread }
            let left = slot.minX == 0
            func constrain(_ region:CGRect, hard:Bool) {
                let r = region.intersection(crop)
                guard !r.isEmpty else { return }
                let a = max(0,Int(floor((r.minY-crop.minY)/crop.height*CGFloat(n))))
                let b = min(n,Int(ceil((r.maxY-crop.minY)/crop.height*CGFloat(n))))
                let x = slot.minX+((left ? r.maxX : r.minX)-crop.minX)/crop.width*slot.width
                guard a <= b else { return }
                for k in a...b {
                    if hard {
                        if left { lower[k] = max(lower[k],x+0.012) }
                        else { upper[k] = min(upper[k],x-0.012) }
                    } else {
                        let shift = left ? max(0,x+0.018-original[k]) : min(0,x-0.018-original[k])
                        if left { push[k] = max(push[k],min(shift,0.11)) }
                        else { pull[k] = min(pull[k],max(shift,-0.11)) }
                    }
                }
            }
            var guards = shot.faces+shot.portraitBounds+shot.protectedDetails
            if let target = beat.matched[id] ?? shot.interaction ?? shot.focus { guards.append(target) }
            for region in shot.seamRegions(guards,margin:0) { constrain(region,hard:true) }
            for band in shot.silhouette { constrain(band,hard:false) }
        }
        guard (0...n).allSatisfy({ lower[$0] <= upper[$0] }) else { return spread }
        var path = (0...n).map { original[$0]+push[$0]+pull[$0] }
        for _ in 0..<6 {
            let old = path
            for i in 0...n {
                let smooth = (old[max(i-1,0)]+2*old[i]+old[min(n,i+1)])/4
                path[i] = min(upper[i],max(lower[i],smooth))
            }
        }
        guard (0...n).contains(where:{ abs(path[$0]-original[$0]) > 0.025 }),
              (1...n).allSatisfy({ abs(path[$0]-path[$0-1]) < 0.036 }) else { return spread }
        return CardSpread(aspect:spread.aspect,boxes:spread.boxes,crops:spread.crops,mask:42,
                          reason:"Shared height · foreground curve",curve:path.map(Float.init))
    }
}
