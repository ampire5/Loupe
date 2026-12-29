import AppKit
import LoupeCore
import LoupeRender

// The one-source case keeps the viewer's native pyramid and orientation.
// A page is just geometry. No new decode is required to inspect another lens.
extension SequenceLabPlan {
    static func singleFrames(url: URL, view: ViewTransform, scene: MontageEdit.Scene,
                             boxes: SubjectBoxes?, options: MontageOptions,
                             detail: ContextSettings.Detail, coverage:ContextSettings.Coverage? = nil, guardLimit:DetailLimit = .init(), offset: Int = 0, quality:CropQuality? = nil, foreground:ForegroundMap? = nil, nativeLosses:[(CGRect,NativeDetail.Reading)] = [],
                             record:(Int,Int,CGRect,CGRect,Double?,NativeDetail.Reading?) -> Void = { _,_,_,_,_,_ in }) -> [MontageFrame] {
        let screen = view.viewSize, image = view.imageSize
        let aspect = image.width/image.height
        let unit = CGRect(x:0,y:0,width:1,height:1)
        let full = CGRect(origin:.zero,size:screen)
        let portrait = aspect < 1 && screen.width > screen.height
        let faces = Array((boxes?.faces ?? []).prefix(8))
        var shot = Shot(url:url,tags:[],focus:nil,pace:1,faces:faces,
                        portraitBounds:faces.map { Shot.portrait($0,poses:boxes?.poses ?? []) },aspect:aspect,
                        actionSubject:scene.eventTarget == nil ? nil : "event",nativeSize:image,
                        subjects:scene.eventTarget.map { ["event":$0] } ?? [:])
        shot.setForeground(foreground)
        shot.outlines = boxes?.outlines ?? []
        shot.poseContext = Shot.poseBands(boxes?.poses ?? [],aspect:aspect)
        shot.protectedDetails = Array((scene.paired+scene.protectedDetails).prefix(12))
        let ceiling = MontageEdit.pixelAllowance(image,screen)
        func overview(_ slot: CGRect) -> MontageTile {
            let w = max(1,slot.width/slot.height/aspect)
            let h = max(1,slot.height*aspect/slot.width)
            return MontageTile(rect:slot,source:CGRect(x:(1-w)/2,y:(1-h)/2,width:w,height:h))
        }
        func frame(_ tiles: [MontageTile]) -> MontageFrame {
            var f = MontageFrame(panels:tiles,softness:options.softness,curved:options.curved)
            f.mirrorContextMargins = options.mirrorContextMargins == true
            f.sharpReflections = options.sharpReflections == true
            f.fold = options.fold(for:scene,crop:tiles.first?.source)
            return f
        }
        var lead = overview(full)
        if let coverage {
            let filled = shot.fillOverview(lead.source,screen:screen,goal:coverage,zoom:1.55)
            lead = MontageTile(rect:full,source:filled)
        }
        let whole = frame([lead])
        guard detail != .quick, options.addsCloseUps, options.panels != 1 || detail.explores else { return [whole] }
        let groups = scene.interactions.map(\.frame) + scene.paired
        var candidates = faces + groups + scene.targets + scene.panelDetails + scene.reserve
        if let region = scene.eventTarget {
            candidates.insert(region,at:0)
            candidates.removeAll { box in
                box != region && faces.contains(box) && !region.intersects(box)
            }
        }
        if detail == .study { candidates += scene.insets + (boxes?.objects ?? []) }
        var targets = candidates.prefix(32).filter {
            !$0.isEmpty && max($0.width,$0.height) < 0.7 && !scene.isIsolatedHand($0)
        }
        guard !targets.isEmpty else { return [whole] }
        if quality != nil || !nativeLosses.isEmpty {
            shot.planningLimit = guardLimit
            shot.planningSamples = nativeLosses
            shot.setQuality(quality,candidates:targets)
            let cell = CGSize(width:screen.width*0.5,height:screen.height)
            targets = shot.ranked(targets,in:cell,zoom:3.8*options.tuning.zoom,pixels:cell).map { targets[$0] }
        }
        let shift = offset % targets.count
        targets = Array(targets.dropFirst(shift) + targets.prefix(shift))
        let maxPages = detail == .study ? 6 : detail == .detailed ? 3 : 1
        let single = options.panels == 1
        var pages = single ? [whole] : []
        var seen = [MontageTile]()
        // Changing the slot height alone does not reveal a new subject.
        func repeatsInsert(_ crop: CGRect, scale: CGFloat) -> Bool {
            seen.contains { prior in
                let projected = prior.rect.width/prior.source.width
                let overlap = prior.source.intersection(crop)
                let common = overlap.isNull ? 0 : overlap.width*overlap.height
                return similar(prior.source,crop,threshold:0.62) ||
                    (max(projected,scale) < MontageFrame.minimumDetailGain * min(projected,scale)
                     && common > 0.72 * min(prior.source.width*prior.source.height,crop.width*crop.height))
            }
        }
        let width = min(screen.width*0.72,screen.height*aspect)
        let side = screen.width-width
        guard side > 0 else { return [whole] }
        func layout(_ count: Int, prominent:Bool) -> [CGRect] {
            if single { return [full] }
            if portrait && count == 2 {
                return [CGRect(x:side/2,y:0,width:width,height:screen.height),
                        CGRect(x:0,y:0,width:side/2,height:screen.height),
                        CGRect(x:width+side/2,y:0,width:side/2,height:screen.height)]
            }
            let mainWidth = prominent ? screen.width*0.36 : portrait ? screen.width*0.48 : width
            let main = CGRect(x:0,y:0,width:mainWidth,height:screen.height)
            let height = screen.height/CGFloat(count)
            return [main] + (0..<count).map {
                CGRect(x:mainWidth,y:CGFloat($0)*height,width:screen.width-mainWidth,height:height)
            }
        }
        // A centered detail can graze a nearby pair. Before abandoning
        // the whole layout, reframe within the same native pixel budget.
        func splits(_ pair: CGRect, _ crop: CGRect) -> Bool {
            let overlap = pair.intersection(crop)
            return !overlap.isNull && overlap.width*overlap.height > pair.width*pair.height*0.2
                && !crop.insetBy(dx:-0.001,dy:-0.001).contains(pair)
        }
        func reframe(_ crop: CGRect, target: CGRect) -> CGRect {
            guard let pair = scene.paired.first(where:{ splits($0,crop) }) else { return crop }
            let margin = min(crop.width,crop.height)*0.03
            let required = target.insetBy(dx:-margin,dy:-margin).intersection(unit)
            var best = crop
            var distance = CGFloat.infinity
            for origin in [CGPoint(x:pair.minX-crop.width,y:crop.minY), CGPoint(x:pair.maxX,y:crop.minY),
                           CGPoint(x:crop.minX,y:pair.minY-crop.height), CGPoint(x:crop.minX,y:pair.maxY),
                           CGPoint(x:pair.midX-crop.width/2,y:pair.midY-crop.height/2)] {
                let rect = CGRect(x:max(0,min(1-crop.width,origin.x)),y:max(0,min(1-crop.height,origin.y)),
                                  width:crop.width,height:crop.height)
                let d = hypot((rect.midX-crop.midX)/crop.width,(rect.midY-crop.midY)/crop.height)
                guard d < distance, rect.contains(required),
                      !scene.paired.contains(where:{ splits($0,rect) }),
                      faces.allSatisfy({ !rect.intersects($0) || rect.contains($0.intersection(unit)) }) else { continue }
                distance = d
                best = rect
            }
            return best
        }
        for _ in 0..<maxPages {
            var accepted = false
            let prominent = detail.explores && !single && (options.prefersDetail(scene.emphasis) || !pages.isEmpty || targets.count == 1)
            let counts = single || prominent ? [1] : [2,1]
            let retry = !single && pages.isEmpty && !scene.paired.isEmpty
            var blockedByPair = false
            for (attempt,count) in (retry ? counts+counts+counts : counts).enumerated() {
                let rescue = attempt >= counts.count
                if rescue && !blockedByPair { break }
                let cells = layout(count,prominent:prominent)
                var tiles = single ? [] : [overview(cells[0])]
                let reference = cells[0].width/overview(cells[0]).source.width
                var proposed = [CGRect]()
                var selected = [CGRect]()
                for slot in cells.suffix(count) {
                    let fit = min(slot.width/image.width,slot.height/image.height)
                    // Try a translation first, then at most one extra doubling.
                    let factor = attempt >= 2*counts.count ? 2.0 : 1.0
                    let zoom = min(ceiling/fit, max(1,3.8*factor*options.tuning.zoom))
                    for target in targets {
                        let centered = shot.detailCrop(target,in:slot.size,zoom:zoom)
                        let crop = rescue ? reframe(centered,target:target) : centered
                        let visible = crop.intersection(unit)
                        let gain = slot.width/crop.width/reference
                        guard gain >= MontageFrame.minimumDetailGain,
                              visible.width*visible.height < 0.6,
                              visible.width*visible.height >= crop.width*crop.height*0.7,
                              min(target.width/crop.width,target.height/crop.height) >= 0.12,
                              !repeatsInsert(crop,scale:slot.width/crop.width),
                              !proposed.contains(where:{ similar($0,crop,threshold:0.50) }) else { continue }
                        if scene.paired.contains(where:{ splits($0,visible) }) {
                            blockedByPair = true
                            continue
                        }
                        selected.append(target)
                        proposed.append(crop)
                        tiles.append(MontageTile(rect:slot,source:crop))
                        break
                    }
                }
                guard proposed.count == count else { continue }
                if options.flipped {
                    tiles = tiles.map { tile in
                        var rect = tile.rect
                        rect.origin.x = screen.width-rect.maxX
                        return MontageTile(rect:rect,source:tile.source)
                    }
                }
                let composition = frame(tiles)
                guard !composition.repeatsView(in:screen,scene:scene) else { continue }
                // Keep all editorial decisions, including subsequent repeat
                // checks, independent of how far the display can zoom.
                seen += tiles.suffix(count)
                var output = composition
                for (j,target) in selected.enumerated() {
                    let i = tiles.count-count+j, tile = tiles[i]
                    let sample = nativeLosses.first { similar($0.0,target,threshold:0.76) }?.1
                    let loss = shot.zoomLoss(target,native:sample?.loss)
                    record(pages.count,i,tile.source,target,loss,sample)
                    let crop = guardLimit.adjusted(tile.source,image:image,pixels:tile.rect.size,loss:loss ?? 0,target:target,reading:sample)
                    output.panels[i] = MontageTile(rect:tile.rect,source:crop)
                }
                pages.append(output)
                accepted = true
                break
            }
            if !accepted { break }
        }
        return pages.isEmpty ? [whole] : pages
    }
}
