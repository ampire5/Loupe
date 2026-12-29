import Foundation

extension SequenceLabPlan {
    // Anchor ranges use zero-based playlist positions. Event keys and cold
    // visits use one-based grid numbers. A script uses local shot indices.
    struct WindowSchedule:Sendable {
        static let blockSize = 5
        static func block(gridNumber:Int) -> Int { max(0,gridNumber-1)/blockSize }

        let anchors:Range<Int>
        let metadata:Range<Int>

        init(index:Int,count:Int,width:Int) {
            let size = Self.blockSize
            let current = Self.block(gridNumber:min(max(0,index),max(0,count-1))+1)*size
            anchors = max(0,current-size)..<min(count,current+2*size)
            let padding = max(0,(width == 0 ? ContextSettings.widths.max() ?? 1 : width)-1)
            metadata = max(0,anchors.lowerBound-padding)..<min(count,anchors.upperBound+padding)
        }

        static func blocks(in anchors:Range<Int>) -> [Range<Int>] {
            guard !anchors.isEmpty else { return [] }
            let start = anchors.lowerBound/blockSize*blockSize
            return stride(from:start,to:anchors.upperBound,by:blockSize).map {
                max($0,anchors.lowerBound)..<min($0+blockSize,anchors.upperBound)
            }
        }
    }

    typealias WindowScript = [Int:[Beat]]

    // A cold visit pins the entire phrase's planning context. Only an
    // unvisited anchor can receive a new event on entry. Never publish a
    // partially assembled script after navigation cancels a request.
    @concurrent func windowScript(anchors:Range<Int>,width:Int,limit:Int,detail:ContextSettings.Detail,
                                  coldAnchors:Set<Int> = []) async throws -> WindowScript {
        var script = WindowScript()
        for block in WindowSchedule.blocks(in:anchors) {
            try Task.checkCancellation()
            var director = self
            if block.contains(where:{ coldAnchors.contains($0+1) }) { director.events = [:] }
            let pages = director.reel(anchors:block,width:width,limit:limit,detail:detail)
            script.merge(pages,uniquingKeysWith:{ _,new in new })
            await Task.yield()
        }
        try Task.checkCancellation()
        if limit == 0 {
            joinWindows(&script,boundariesOnly:true)
            // Only the final join knows which edge survived a seam trim.
            if direction != nil {
                let ordered = script.keys.sorted().flatMap { script[$0] ?? [] }
                script = Dictionary(grouping:phrases(ordered,story:false),by: \.lead)
            }
        }
        try Task.checkCancellation()
        return script
    }

    enum EditMode { case window, story }

    // Window has already finished each local series before joining the
    // phrase. Story has one continuous series. Both then use the same order.
    func editDetails(_ pages:inout [Beat],mode:EditMode,detail:ContextSettings.Detail) {
        guard detail.explores else { return }
        let story = mode == .story
        if story { finishSeries(&pages,story:true) }
        adjustCloseUps(&pages,story:story)
        editExposure(&pages,story:story,detail:detail)
        directScenes(&pages,story:story,detail:detail)
        nativeAccents(&pages,story:story,detail:detail)
        directRhymes(&pages,story:story,detail:detail)
    }
}
