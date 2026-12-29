import Foundation
@testable import Loupe

extension ContextReplayTests {
    /// Local review only. The report stores geometry and grid numbers, never images or paths.
    func writeSheet(_ plan:SequenceLabPlan, anchor:Int, width:Int, limit:Int,
                    detail:ContextSettings.Detail, output:URL) async throws {
        let template = URL(fileURLWithPath:#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("scripts/director-sheet.html")
        let screen = plan.screenPixels ?? plan.viewport
        func numbers(_ r:CGRect) -> [CGFloat] { [r.minX,r.minY,r.width,r.height] }
        func pass(_ editorial:Bool) async throws -> [[String:Any]] {
            var p = plan
            p.editorial = editorial
            var result = [[String:Any]]()
            let size = SequenceLabPlan.WindowSchedule.blockSize
            for anchors in SequenceLabPlan.WindowSchedule.blocks(in:(anchor/size*size)..<p.shots.count) {
                let end = min(anchors.upperBound+size,p.shots.count)
                let script = try await p.windowScript(anchors:anchors.lowerBound..<end,width:width,limit:limit,detail:detail)
                for i in anchors where i >= anchor {
                    var steps = script[i] ?? []
                    if let event = p.events[i+1] { p.directEvent(event,at:i,steps:&steps,limit:limit,detail:detail) }
                    for (step,b) in steps.enumerated() {
                        let ids = b.panels
                        let layout = b.layout.styled(.automatic,count:ids.count)
                        let slots = b.spread?.slots(screen) ?? layout.slots(ids,size:screen) ??
                            SequenceLab.slots(count:ids.count,size:screen,share:b.leadShare,fraction:1,nested:false,columns:b.columns)
                        guard slots.count == ids.count else { continue }
                        var cells = [[String:Any]]()
                        for (j,key) in ids.enumerated() {
                            let id = SequenceLabPlan.source(key), shot = p.shots[id]
                            let r = slots[j], ratio = r.width/r.height/max(0.01,shot.aspect)
                            let w = max(1,ratio), h = max(1,1/ratio)
                            let crop = b.pageCrops[key] ?? b.matched[key].map {
                                shot.detailCrop($0,in:r.size,zoom:b.detailCeilings[key] ?? p.zoom)
                            } ?? CGRect(x:(1-w)/2,y:(1-h)/2,width:w,height:h)
                            let box = CGRect(x:r.minX/screen.width,y:1-r.maxY/screen.height,
                                             width:r.width/screen.width,height:r.height/screen.height)
                            var cell:[String:Any] = ["id":id+1,"box":numbers(box),"crop":numbers(crop),
                                                   "estimated":b.pageCrops[key] == nil]
                            if j == 1, let spread = b.spread, let matte = spread.matte {
                                let trim = spread.matteCrop ?? CGRect(x:0,y:0,width:1,height:1)
                                cell["bands"] = matte.bands.map { band in
                                    numbers(CGRect(x:(band.minX-trim.minX)/trim.width,y:(band.minY-trim.minY)/trim.height,
                                                   width:band.width/trim.width,height:band.height/trim.height))
                                }
                            }
                            if j == 1, layout == .lens, let lens = b.lensBox { cell["box"] = numbers(lens) }
                            cells.append(cell)
                        }
                        result.append(["id":i+1,"step":step+1,"layout":b.spread?.reason ?? String(describing:b.layout),
                                       "mask":b.spread?.mask ?? 0,"cells":cells,"time":p.readingTime(b,story:false),
                                       "role":b.sceneRole.map { String(describing:$0) } ?? "–"])
                        if result.count == 24 { return result }
                    }
                }
            }
            return result
        }
        let data = try await JSONSerialization.data(withJSONObject:[pass(false),pass(true)])
        let html = try String(contentsOf:template,encoding:.utf8)
            .replacingOccurrences(of:"/*REELS*/[]",with:String(decoding:data,as:UTF8.self).replacingOccurrences(of:"<",with:"\\u003c"))
        try html.write(to:output,atomically:true,encoding:.utf8)
    }
}
