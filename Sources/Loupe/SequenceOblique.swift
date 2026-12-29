import Foundation

extension SequenceLabPlan {
    // The overlap of two full-height rectangles defines both endpoints
    // of a straight cut. No background layer, card corners or inset mask.
    func oblique(_ ids:[Int], aspect:CGFloat, guards:[[CGRect]],
                 crop:(Int,CGRect)->CGRect) -> CardSpread? {
        guard ids.count == 2, guards.allSatisfy({ !$0.isEmpty }) else { return nil }
        var winner:CardSpread?, best:CGFloat = -.infinity
        for center:CGFloat in [0.5,0.59,0.41,0.65,0.35] {
            for half:CGFloat in [0.08,0.16,0.24,0.32,0.40] {
                let lo = center-half, hi = center+half
                guard lo >= 0.05, hi <= 0.95 else { continue }
                for firstLeft in [true,false] {
                    let left = CGRect(x:0,y:0,width:hi,height:1)
                    let right = CGRect(x:lo,y:0,width:1-lo,height:1)
                    let boxes = firstLeft ? [left,right] : [right,left]
                    let crops = [crop(0,boxes[0]),crop(1,boxes[1])]
                    guard crops.allSatisfy({ $0.width <= 1.001 && $0.height <= 1.045 }) else { continue }
                    for mask:Int32 in [40,41] {
                        var result = [Int:CGRect]()
                        for j in 0...1 {
                            let cell = boxes[j], c = crops[j]
                            var lower:CGFloat = 0, upper = max(0,1-c.width)
                            for p in guards[j] {
                                let top = (p.minY-c.minY)/c.height
                                let bottom = (p.maxY-c.minY)/c.height
                                let a = mask == 40 ? top : 1-bottom
                                let b = mask == 40 ? bottom : 1-top
                                let minX = cell.minX == 0 ? 0 : (hi-lo)*b+0.012
                                let maxX = cell.minX == 0 ? lo+(hi-lo)*a-0.012 : cell.width
                                lower = max(lower,p.maxX-maxX*c.width/cell.width)
                                upper = min(upper,p.minX-minX*c.width/cell.width)
                            }
                            guard lower <= upper+0.00001 else { break }
                            var framed = c
                            framed.origin.x = max(lower,min(upper,c.minX))
                            result[ids[j]] = framed
                        }
                        guard result.count == 2 else { continue }
                        let share = firstLeft ? center : 1-center
                        let value = min(crops[0].width,crops[1].width) - abs(share-0.57) - half*0.2
                        if value > best {
                            best = value
                            winner = CardSpread(aspect:aspect,boxes:boxes,crops:result,mask:mask,
                                                reason:"Two views · straight seam clear of both subjects")
                        }
                    }
                }
            }
        }
        return winner
    }
}

extension SequenceLabPlan {
    // Fit the seam to the two photographs together. At a given scale and
    // slope every protected corner contributes a linear constraint on the
    // center of the split. Intersect those intervals before positioning either crop.
    func sharedHeight(_ beat:Beat, screen:CGSize) -> CardSpread? {
        let ids = beat.panels
        guard ids.count == 2, ids.first == beat.lead, ids[1] >= 0, ids[0] != ids[1],
              [.standard,.soft,.arc,.diagonal].contains(beat.layout),
              !beat.inspection, !beat.replay, beat.nativeCell == nil, beat.destination == nil,
              screen.width > screen.height, screen.height > 0, zoom > 1,
              ids.allSatisfy({ shots[$0].aspect > 1 && !shots[$0].standalone && shots[$0].nativeSize != nil })
        else { return nil }
        let aspect = screen.width/screen.height

        var regions = [[CGRect]]()
        var peripheral = [[CGRect]]()
        for id in ids {
            let s = shots[id]
            var required = s.faces + s.portraitBounds
            let anchor = s.interaction ?? s.focus
            var outside = [CGRect]()
            for detail in s.protectedDetails {
                if beat.layout == .diagonal, !s.faces.isEmpty, let anchor,
                   !detail.intersects(anchor), !required.contains(where:{ $0.intersects(detail) }) {
                    outside.append(detail)
                } else { required.append(detail) }
            }
            peripheral.append(outside)
            if let hint = beat.matched[id] ?? s.interaction ?? s.focus {
                // A scene envelope can include unrelated empty background.
                // Keep its center as well as every localized detection.
                let broad = hint.width > 0.65 && hint.height > 0.6 && !s.faces.isEmpty && !s.protectedDetails.isEmpty
                required.append(broad ? hint.insetBy(dx:hint.width*0.39,dy:hint.height*0.30) : hint)
            }
            let boxes = s.seamRegions(required,margin:0)
            guard !boxes.isEmpty else { return nil }
            regions.append(boxes)
        }
        if beat.layout == .standard, ids.allSatisfy({ id in
            guard let c = beat.pageCrops[id] else { return false }
            return max(c.width,c.height) <= 1.08
        }) { return nil }
        let minimum = max(1,ids.map { screen.height/max(1,shots[$0].nativeSize?.height ?? 1) }.max() ?? 1)
        guard minimum <= 1.09 else { return nil }
        let unit = CGRect(x:0,y:0,width:1,height:1)
        let padded = ids.indices.map { j in
            regions[j].map { $0.insetBy(dx:-0.018/shots[ids[j]].aspect,dy:-0.018).intersection(unit) }
        }
        let context = ids.indices.map { j in
            let s = shots[ids[j]]
            let bounds = regions[j].reduce(CGRect.null) { $0.union($1) }.insetBy(dx:-0.12,dy:-0.15)
            return (s.silhouette.isEmpty ? s.poseContext : s.silhouette).filter { $0.intersects(bounds) }
        }
        for height:CGFloat in [minimum,1.045,1.09] where height >= minimum {
            if !context[0].isEmpty || !context[1].isEmpty {
                if let fit = solve(height,regions:[padded[0]+context[0],padded[1]+context[1]]) { return fit }
            }
            if let fit = solve(height,regions:padded) { return fit }
            if let fit = solve(height,regions:regions) { return fit }
        }
        return nil

        func solve(_ height:CGFloat,regions:[[CGRect]]) -> CardSpread? {
            var winner:CardSpread?, best:CGFloat = -.infinity
            let span = ids.map { aspect*height/shots[$0].aspect }
            for left in [0,1] {
                let right = 1-left
                let l = regions[left], r = regions[right]
                guard let first = l.map(\.minX).min(), let last = r.map(\.maxX).max() else { continue }
                let leftLimit = peripheral[left].filter { $0.minX >= first }.map(\.minX).min() ?? 1
                let rightLimit = peripheral[right].filter { $0.maxX <= last }.map(\.maxX).max() ?? 0
                for slope:CGFloat in [-0.26,0.26,-0.16,0.16,-0.08,0.08,-0.055,0.055] {
                    let half = abs(slope)*0.5
                    var low = max(0.34,1+half-1/span[right])
                    var high = min(0.66,1/span[left]-half)
                    func offset(_ y:CGFloat) -> CGFloat { slope*(y-0.5)/height }
                    for p in l {
                        low = max(low,(p.maxX-first)/span[left]-offset(slope > 0 ? p.minY : p.maxY)+0.012)
                    }
                    for p in r {
                        high = min(high,1-(last-p.minX)/span[right]-offset(slope > 0 ? p.maxY : p.minY)-0.012)
                    }
                    guard low <= high else { continue }
                    let center = max(low,min(high,left == 0 ? 0.54 : 0.46))
                    let hi = center+half, lo = center-half
                    let wl = hi*span[left], wr = (1-lo)*span[right]
                    let x = min(first,leftLimit-wl)
                    let z = max(last-wr,rightLimit)
                    guard x >= 0, z+wr <= 1 else { continue }
                    guard l.allSatisfy({ $0.maxX <= x+span[left]*(center+offset(slope > 0 ? $0.minY : $0.maxY)-0.011) }),
                          r.allSatisfy({ $0.minX >= z+span[right]*(half+offset(slope > 0 ? $0.maxY : $0.minY)+0.011) }),
                          min(wl,wr)*zoom >= 1 else { continue }
                    let score = 1/height-abs(center-0.5)*0.25-abs(abs(slope)-0.16)*0.1
                    guard score > best else { continue }
                    let a = CGRect(x:0,y:0,width:hi,height:1)
                    let b = CGRect(x:lo,y:0,width:1-lo,height:1)
                    let y = (1-height)/2
                    // A peripheral detection may be wholly outside an
                    // isolated view. A partially visible one is never safe.
                    let lx = CGRect(x:x,y:y,width:wl,height:height)
                    let rz = CGRect(x:z,y:y,width:wr,height:height)
                    guard peripheral[left].allSatisfy({ p in
                        !p.intersects(lx) || p.minX >= x && p.maxX <= x+span[left]*(center+offset(slope > 0 ? p.minY : p.maxY)-0.011)
                    }), peripheral[right].allSatisfy({ p in
                        !p.intersects(rz) || p.maxX <= rz.maxX && p.minX >= z+span[right]*(half+offset(slope > 0 ? p.maxY : p.minY)+0.011)
                    }) else { continue }
                    winner = CardSpread(aspect:aspect,boxes:left == 0 ? [a,b] : [b,a],crops:[ids[left]:lx,ids[right]:rz],
                                        mask:slope > 0 ? 40 : 41,reason:"Shared height · protected diagonal")
                    best = score
                }
            }
            return winner
        }
    }
}
