import Foundation
import Testing
@testable import Loupe

@MainActor struct GridScrollDeliveryTests {
    @MainActor private final class Hits {
        var tops = [CGFloat]()
    }

    @Test func manualInputConsumesNewestPendingHitMapExactlyOnce() async throws {
        let delivery = GridScrollDelivery(.init(from: 0, to: 100, duration: 1))
        let hits = Hits()
        let first = try #require(delivery.motion.sample(at: 1, in: 0...100))
        let second = try #require(delivery.motion.sample(at: 1.04, in: 0...100))
        let unpresented = try #require(delivery.motion.sample(at: 1.08, in: 0...100))
        for (sample, time) in [(first, 1.01), (second, 1.05), (first, 1.02)] {
            delivery.record(sample, at: time) { _, accepted in hits.tops.append(accepted.top) }
        }
        #expect(hits.tops.isEmpty)
        let top = delivery.cancel()
        #expect(top == second.top)
        #expect(hits.tops == [second.top])
        delivery.record(unpresented, at: 1.09) { _, accepted in hits.tops.append(accepted.top) }
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        #expect(hits.tops == [second.top])
        #expect(delivery.motion.latest?.sample == second)
    }
}
