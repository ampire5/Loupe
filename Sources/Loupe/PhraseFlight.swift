import Foundation
import LoupeCore
import LoupeRender

extension SequenceLabPlan.Phrase {
    struct Layer {
        let tile:MontageTile
        // Indices address the concatenated old and new arrays, including aliases.
        let index:Int
    }

    // Sample the two approved arrangements directly. Clip in source space,
    // keeping the physical scale and aspect intact even for a one-pixel sliver.
    func layers(_ old:[MontageTile],_ new:[MontageTile],at fraction:Double) -> [Layer] {
        let n = old.count
        let a = old.enumerated().map { Layer(tile:$0.element,index:$0.offset) }
        let b = new.enumerated().map { Layer(tile:$0.element,index:n+$0.offset) }
        guard fraction > 0 else { return a }
        guard fraction < 1, n == before.count, new.count == after.count, !a.isEmpty, !b.isEmpty else { return b }
        func ease(_ x:Double) -> Double { let v = min(1,max(0,x)); return v*v*(3-2*v) }
        let t = ease(fraction)
        func mix(_ x:CGFloat,_ y:CGFloat) -> CGFloat { x+(y-x)*t }
        func clip(_ layer:Layer,_ rect:CGRect) -> Layer? {
            let r = layer.tile.rect, s = layer.tile.source, box = r.intersection(rect)
            guard !box.isEmpty, box.width > 0.001, box.height > 0.001 else { return nil }
            let crop = CGRect(x:s.minX+(box.minX-r.minX)*s.width/r.width,
                              y:s.minY+(box.minY-r.minY)*s.height/r.height,
                              width:box.width*s.width/r.width,height:box.height*s.height/r.height)
            return Layer(tile:MontageTile(rect:box,source:crop),index:layer.index)
        }
        func wipe(_ layer:Layer,_ progress:Double) -> Layer? {
            let r = layer.tile.rect
            return clip(layer,CGRect(x:r.minX,y:r.minY,width:r.width*progress,height:r.height))
        }
        func tween(_ x:MontageTile,_ y:MontageTile,_ index:Int) -> Layer {
            let r = CGRect(x:mix(x.rect.minX,y.rect.minX),y:mix(x.rect.minY,y.rect.minY),
                           width:mix(x.rect.width,y.rect.width),height:mix(x.rect.height,y.rect.height))
            let sx = mix(x.rect.width/x.source.width,y.rect.width/y.source.width)
            let sy = mix(x.rect.height/x.source.height,y.rect.height/y.source.height)
            let w = r.width/sx, h = r.height/sy
            let crop = CGRect(x:mix(x.source.midX,y.source.midX)-w/2,y:mix(x.source.midY,y.source.midY)-h/2,width:w,height:h)
            return Layer(tile:MontageTile(rect:r,source:crop),index:index)
        }
        switch kind {
        case .roll:
            let (ordered,band,vertical,steps) = rollGeometry(old,new)
            let strip = ordered
            // First establish the fixed part of the collage. During the
            // actual roll every pixel outside the strip stays stationary.
            if film && fraction < 0.22 {
                if n+new.count > 8 { return a }
                return a + b.indices.filter { !strip.contains($0) }.compactMap { wipe(b[$0],ease(fraction/0.22)) }
            }
            // A whole-row replacement is several moves. Keep each intermediate
            // arrangement absolutely still before the next cell enters.
            let progress = film ? (fraction-0.22)/0.78 : fraction
            let clock = progress * Double(steps*3-2)
            let step = min(steps-1,Int(clock/3))
            // Stop at real incoming boundaries, including asymmetric rows.
            let first = ordered.count-steps
            let entry = new[ordered[first]].rect
            let travel = vertical ? band.maxY-entry.minY : band.maxX-entry.minX
            let cell = new[ordered[first+step]].rect
            let u = ease(clock-Double(3*step))
            let distance = vertical ? cell.minY-entry.minY+u*cell.height : cell.minX-entry.minX+u*cell.width
            func slide(_ layer:Layer,_ by:CGFloat) -> Layer? {
                let tile = layer.tile
                // Round both sides of a shared seam to the same subpixel.
                // Opposite translations can otherwise disagree by one ULP.
                let moved = tile.rect.offsetBy(dx:vertical ? 0 : by,dy:vertical ? by : 0)
                func snap(_ value:CGFloat) -> CGFloat { (value*1024).rounded()/1024 }
                let r = CGRect(x:snap(moved.minX),y:snap(moved.minY),
                               width:snap(moved.maxX)-snap(moved.minX),height:snap(moved.maxY)-snap(moved.minY))
                return clip(Layer(tile:MontageTile(rect:r,source:tile.source),index:layer.index),band)
            }
            var layers = a.compactMap { layer -> Layer? in
                guard let part = clip(layer,band) else { return nil }
                return slide(part,-distance)
            }
            for j in b.indices {
                if !strip.contains(j) {
                    layers.append(b[j])
                } else if steps == ordered.count || ordered.suffix(steps).contains(j) {
                    if let l = slide(b[j],travel-distance) { layers.append(l) }
                }
            }
            return layers
        case .accordion:
            // Move a shared boundary even when both resting grids have
            // identical widths. Keep the settled pixel scale as the ceiling.
            var cells = new.indices.map { tween(old[$0],new[$0],n+$0) }
            let order = cells.indices.sorted { cells[$0].tile.rect.minX < cells[$1].tile.rect.minX }
            let wave = 0.20*sin(.pi*t)
            for j in 1..<order.count {
                let left = order[j-1], right = order[j]
                let shift = wave*min(cells[left].tile.rect.width,cells[right].tile.rect.width)
                for i in [left,right] {
                    let tile = cells[i].tile
                    var rect = tile.rect, crop = tile.source
                    let delta = (i == left ? shift : -shift)
                    rect.size.width += delta
                    if i == right { rect.origin.x += shift }
                    let extra = delta*crop.width/tile.rect.width
                    crop.origin.x -= extra/2
                    crop.size.width += extra
                    cells[i] = Layer(tile:MontageTile(rect:rect,source:crop),index:n+i)
                }
            }
            return cells
        case .reveal:
            let base = new[0]
            var layers = b
            for i in old.indices {
                let s = old[i].source, c = base.source, r = base.rect
                let dest = CGRect(x:r.minX+(s.minX-c.minX)*r.width/c.width,
                                  y:r.minY+(s.minY-c.minY)*r.height/c.height,
                                  width:s.width*r.width/c.width,height:s.height*r.height/c.height)
                layers.append(tween(old[i],MontageTile(rect:dest,source:s),i))
            }
            return layers
        case .promotion:
            return a + b.dropFirst().compactMap { wipe($0,t) } + [tween(old[focus],new[0],n)]
        case .match:
            // Cut on the common subject, then settle to the approved crop.
            guard let x = matchFrom, let y = matchTo else { return b }
            let r = old[0].rect, s = old[0].source, dest = new[0].rect, crop = new[0].source
            let px = r.minX+r.width*(x.midX-s.minX)/s.width
            let py = r.minY+r.height*(x.midY-s.minY)/s.height
            // Align without ever exceeding the approved destination magnification.
            let scale = max(1,min(1.25,y.width*dest.width*s.width/(crop.width*x.width*r.width)))
            let w = crop.width*scale, h = crop.height*scale
            let start = CGRect(x:min(max(0,1-w),max(min(0,1-w),y.midX-(px-dest.minX)*w/dest.width)),
                               y:min(max(0,1-h),max(min(0,1-h),y.midY-(py-dest.minY)*h/dest.height)),width:w,height:h)
            return [tween(MontageTile(rect:new[0].rect,source:start),new[0],n)] + b.dropFirst()
        case .build:
            if b.count == 1, let i = before.firstIndex(of:after[0]) {
                return a + [tween(old[i],new[0],n)]
            }
            return a + b.enumerated().compactMap { j,layer in
                let p = ease(fraction*1.7-0.7*Double(j)/Double(max(1,b.count-1)))
                let r = layer.tile.rect
                return clip(layer,r.insetBy(dx:r.width*(1-p)/2,dy:r.height*(1-p)/2))
            }
        case .anchor:
            return a + b.enumerated().compactMap { j,layer in
                if j == 0 {
                    let start = MontageTile(rect:new[0].rect,source:old[0].source)
                    return old[0].rect == new[0].rect ? tween(start,new[0],n) : layer
                }
                let r = layer.tile.rect
                return clip(layer,CGRect(x:r.minX,y:r.minY,width:r.width,height:r.height*t))
            }
        case .cascade, .callback:
            return a + b.enumerated().compactMap { j,layer in
                let order = kind == .callback ? (j == focus ? 0 : 1) : Double(j)/Double(max(1,b.count-1))
                let p = ease(2*fraction-order)
                if kind == .callback && j == focus {
                    let r = layer.tile.rect
                    return clip(layer,r.insetBy(dx:r.width*(1-p)/2,dy:r.height*(1-p)/2))
                }
                return wipe(layer,p)
            }
        }
    }

    func rollGeometry(_ old:[MontageTile],_ new:[MontageTile]) -> ([Int],CGRect,Bool,Int) {
        let strip = rollingIndices(new)
        let band = strip.reduce(CGRect.null) { $0.union(new[$1].rect) }
        let vertical = band.height > new[strip[0]].rect.height*1.5
        let ordered = strip.sorted { vertical ? new[$0].rect.minY < new[$1].rect.minY : new[$0].rect.minX < new[$1].rect.minX }
        let oldRow = old.indices.filter { band.insetBy(dx:-0.5,dy:-0.5).contains(old[$0].rect) }
            .sorted { vertical ? old[$0].rect.minY < old[$1].rect.minY : old[$0].rect.minX < old[$1].rect.minX }
        var steps = ordered.count
        if oldRow.count == ordered.count {
            for shift in 1..<ordered.count {
                let pairs = zip(oldRow.dropFirst(shift),ordered)
                if pairs.allSatisfy({ i,j in
                    before[i] == after[j] && abs(old[i].rect.width-new[j].rect.width) < 1 &&
                    abs(old[i].rect.height-new[j].rect.height) < 1 && SequenceLabPlan.similar(old[i].source,new[j].source,threshold:0.9)
                }) { steps = shift; break }
            }
        }
        return (ordered,band,vertical,steps)
    }

    func rollDuration(steps:Int,transition:Double) -> Double {
        let move = min(0.62,max(0.42,transition))
        return move * Double(3*steps-2) / (film ? 0.78 : 1)
    }

    func rollingIndices(_ tiles:[MontageTile]) -> [Int] {
        guard film else { return Array(tiles.indices) }
        let end = tiles.last!.rect
        return tiles.indices.filter { i in
            let r = tiles[i].rect
            return verticalFilm ? abs(r.minX-end.minX) < 1 && abs(r.width-end.width) < 1 :
                abs(r.minY-end.minY) < 1 && abs(r.height-end.height) < 1
        }
    }
}

// Only the two adjacent submissions are retained, never a history of textures.
// A new page cancels the flight. Replacing a proxy can refine its destination.
final class PhraseFlight: ViewerMotion {
    typealias Phrase = SequenceLabPlan.Phrase
    let owner:URL
    let from:ViewTransform
    let presentation = ViewerMotionPresentation()
    let phrase:Phrase
    let previous:RenderPages
    let start:Double
    let duration:Double
    let reverse:Bool

    init?(owner:URL,from:ViewTransform,phrase:Phrase,previous:RenderPages,next:RenderPages,
          start:Double,duration:Double,reverse:Bool) {
        guard let a = previous.montage, let b = next.montage, a.layoutMask == 0, b.layoutMask == 0,
              a.canvas == nil, b.canvas == nil, a.panels.count+b.panels.count <= 8 || (phrase.kind == .roll && phrase.film),
              a.panels.count == (reverse ? phrase.after : phrase.before).count,
              b.panels.count == (reverse ? phrase.before : phrase.after).count,
              previous.montageImages?.count == a.panels.count, next.montageImages?.count == b.panels.count,
              previous.montageColors?.count == a.panels.count, next.montageColors?.count == b.panels.count,
              previous.first.image?.colorSpace == next.first.image?.colorSpace else { return nil }
        if phrase.kind == .accordion {
            guard a.panels.indices.sorted(by:{ a.panels[$0].rect.minX < a.panels[$1].rect.minX }) ==
                  b.panels.indices.sorted(by:{ b.panels[$0].rect.minX < b.panels[$1].rect.minX }),
                  zip(a.panels,b.panels).allSatisfy({ x,y in
                      abs(x.rect.height-from.viewSize.height) < 1 && abs(y.rect.height-from.viewSize.height) < 1
                  }) else { return nil }
        }
        self.owner = owner
        self.from = from
        self.phrase = phrase
        self.previous = previous
        self.start = start
        self.duration = duration
        self.reverse = reverse
    }

    func isFinished(at time:Double) -> Bool { time >= start+duration }
    func sample(at time:Double) -> ViewerMotionSample { .init(transform:from,finished:isFinished(at:time)) }

    func pages(_ next:RenderPages,at time:Double) -> RenderPages {
        if time <= start { return previous }
        if isFinished(at:time) { return next }
        let first = reverse ? next : previous, second = reverse ? previous : next
        guard let x = first.montage, let y = second.montage, var frame = next.montage,
              let left = first.montageImages, let right = second.montageImages,
              let lc = first.montageColors, let rc = second.montageColors else { return next }
        let t = max(0,(time-start)/duration)
        let layers = phrase.layers(x.panels,y.panels,at:reverse ? 1-t : t)
        let images = left+right, colors = lc+rc
        guard !layers.isEmpty, layers.count <= 8 else { return next }
        var copy = next
        frame.panels = layers.map { layer in
            var tile = layer.tile
            let source = layer.index < left.count ? x : y
            tile.keepBackground = source.panels.count == 1 && !source.mirrorContextMargins
            return tile
        }
        frame.entry = []
        frame.layoutMask = 60
        copy.montage = frame
        copy.montageImages = layers.map { images[$0.index] }
        if first.montageOrientations != nil || second.montageOrientations != nil {
            copy.montageOrientations = layers.map { layer in
                layer.index < left.count ? first.montageOrientations?[layer.index] ?? .up
                    : second.montageOrientations?[layer.index - left.count] ?? .up
            }
        }
        copy.montageColors = layers.map { colors[$0.index] }
        copy.first.image = copy.montageImages?.first
        return copy
    }
}

struct PhraseRequest:Sendable {
    let phrase:SequenceLabPlan.Phrase
    let previous:[URL]
    let reverse:Bool
    let duration:Double
}
