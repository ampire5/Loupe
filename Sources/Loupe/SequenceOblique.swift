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
