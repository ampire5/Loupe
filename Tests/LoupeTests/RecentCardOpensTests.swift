import Foundation
import LoupeCore
import Testing
@testable import Loupe

@MainActor struct RecentCardOpensTests {
    @Test func repeatedRouteSharesPendingWorkAndCanRunAgainAfterDelivery() async {
        let opens = RecentCardOpens()
        let key = UUID()
        var started = 0, delivered = 0
        let resolve: @MainActor () async -> Int = {
            started += 1
            return started
        }
        let deliver: @MainActor (Int) -> Void = { delivered = $0 }
        let first = opens.submit(inCurrentTab: true, coalescing: key, resolve: resolve, deliver: deliver)
        let duplicate = opens.submit(inCurrentTab: true, coalescing: key, resolve: resolve, deliver: deliver)
        await first.value
        await duplicate.value
        #expect(started == 1)
        #expect(delivered == 1)

        await opens.submit(inCurrentTab: true, coalescing: key, resolve: resolve, deliver: deliver).value
        #expect(started == 2)
        #expect(delivered == 2)
    }

    @Test func delayedResultAfterNewerClickOrNavigationCannotReplaceCurrentTab() async {
        for leaveRecent in [false, true] {
            let opens = RecentCardOpens()
            var delivered: [RecentOpen.Plan] = []
            var pending: CheckedContinuation<Void, Never>?
            let slow = opens.submit(inCurrentTab: true) { () async -> RecentOpen.Plan in
                await withCheckedContinuation { pending = $0 }
                return .notAvailable(name: "slow")
            } deliver: { delivered.append($0) }
            while pending == nil { await Task.yield() }

            let separate = opens.submit(inCurrentTab: false) { RecentOpen.Plan.notAvailable(name: "separate") }
                deliver: { delivered.append($0) }
            if leaveRecent { opens.cancel() }
            else {
                await opens.submit(inCurrentTab: true) { RecentOpen.Plan.notAvailable(name: "latest") }
                    deliver: { delivered.append($0) }.value
            }
            pending?.resume()
            await slow.value
            await separate.value
            #expect(!delivered.contains(.notAvailable(name: "slow")))
            #expect(delivered.contains(.notAvailable(name: "separate")))
            #expect(delivered.contains(.notAvailable(name: "latest")) == !leaveRecent)
        }
    }
}
