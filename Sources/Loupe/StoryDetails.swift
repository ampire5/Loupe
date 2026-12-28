import Foundation
import LoupeCore
import os

// Story has cross-chapter editing passes and may revisit nonconsecutive
// sources. Keep one catalog batch of recently used rasters across chapter
// boundaries, plus a separate pinned page for the main-thread renderer.
final class StoryDetails:Sendable {
    typealias Shot = SequenceLabPlan.Shot
    typealias Page = [Int:Shot.Details]
    static let capacity = SubjectIndex.batchSize
    private let read:@Sendable (URL) -> (ForegroundMap?,CropQuality?)
    private let visible = OSAllocatedUnfairLock(initialState:Page())
    private struct WorkingSet:Sendable {
        var page = Page()
        var order = [Int]()
    }
    private let recent = OSAllocatedUnfairLock(initialState:WorkingSet())

    init(read:@escaping @Sendable (URL) -> (ForegroundMap?,CropQuality?)) { self.read = read }

    var count:Int { recent.withLock { $0.page.count } }
    func contains(_ shots:[Shot]) -> Bool {
        visible.withLock { page in
            shots.allSatisfy { ($0.maskFingerprint == nil && $0.qualityFingerprint == nil) || page[$0.gridNumber] != nil }
        }
    }

    @concurrent func load(_ shots:[Shot]) async -> Page {
        var page = Page()
        for shot in shots {
            if Task.isCancelled { break }
            page[shot.gridNumber] = details(for:shot)
        }
        return page
    }

    func pin(_ page:Page) { visible.withLock { $0 = page } }

    func details(for shot:Shot) -> Shot.Details {
        let key = shot.gridNumber
        if Thread.isMainThread { return visible.withLock { $0[key] ?? shot.stored } }
        guard shot.maskFingerprint != nil || shot.qualityFingerprint != nil else { return shot.stored }
        if let saved = recent.withLock({ $0.page[key] }) { return saved }
        guard !Task.isCancelled else { return shot.stored }
        let (mask,quality) = read(shot.url)
        let value = shot.restored(mask,quality)
        recent.withLock { state in
            guard state.page[key] == nil else { return }
            if state.order.count == Self.capacity { state.page[state.order.removeFirst()] = nil }
            state.order.append(key)
            state.page[key] = value
        }
        return value
    }
}
