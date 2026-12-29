import Foundation
import Testing
@testable import Loupe

@MainActor struct GridScrollDeliveryTests {
    @MainActor private final class Hits {
        var offsets = [CGFloat]()
    }

    @Test func manualInputConsumesNewestPendingHitMapExactlyOnce() async throws {
        let delivery = GridScrollDelivery(.init(from: 0, to: 100, duration: 1))
        let hits = Hits()
        let first = try #require(delivery.motion.sample(at: 1, in: 0...100))
        let second = try #require(delivery.motion.sample(at: 1.04, in: 0...100))
        let unpresented = try #require(delivery.motion.sample(at: 1.08, in: 0...100))
        for (sample, time) in [(first, 1.01), (second, 1.05), (first, 1.02)] {
            delivery.record(sample, at: time) { _, accepted in hits.offsets.append(accepted.top) }
        }
        #expect(hits.offsets.isEmpty)
        let top = delivery.cancel()
        #expect(top == second.top)
        #expect(hits.offsets == [second.top])
        delivery.record(unpresented, at: 1.09) { _, accepted in hits.offsets.append(accepted.top) }
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        #expect(hits.offsets == [second.top])
        #expect(delivery.motion.latest?.sample == second)
    }

    @Test func siblingClickUsesLastPresentedHorizontalOffset() async {
        let slide = GridSlideDelivery(.init(start: 10, width: 800, direction: 1))
        let hits = Hits()
        let latest = slide.sample(at: 10.1)
        for time in [10.0, 10.1, 10.02] {
            slide.record(slide.sample(at: time), at: time) { _, sample in hits.offsets.append(sample.offset.x) }
        }
        slide.cancel()
        #expect(hits.offsets == [latest.offset.x])
        #expect(!slide.wantsFrame(at: 10.12))
        #expect(slide.sample(at: 11).offset == latest.offset)
        slide.record(slide.motion.sample(at: 11), at: 11) { _, sample in hits.offsets.append(sample.offset.x) }
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        #expect(hits.offsets == [latest.offset.x])
    }
}
