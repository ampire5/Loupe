import LoupeCore
import Testing
@testable import Loupe

@MainActor struct RecentCardOpensTests {
    @Test func delayedResultAfterNewerClickOrNavigationCannotReplaceCurrentTab() async {
        for leaveRecent in [false, true] {
            let opens = RecentCardOpens()
            var delivered: [RecentOpen.Plan] = []
            var pending: CheckedContinuation<Void, Never>?
            let slow = opens.submit(inCurrentTab: true) {
                await withCheckedContinuation { pending = $0 }
                return .notAvailable(name: "slow")
            } deliver: { delivered.append($0) }
            while pending == nil { await Task.yield() }

            let separate = opens.submit(inCurrentTab: false) { .notAvailable(name: "separate") }
                deliver: { delivered.append($0) }
            if leaveRecent { opens.cancel() }
            else {
                await opens.submit(inCurrentTab: true) { .notAvailable(name: "latest") }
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
