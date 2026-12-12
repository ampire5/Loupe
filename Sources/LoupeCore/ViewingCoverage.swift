import Foundation
import HomeScreenModel

/// Coverage of a specific ordered list. A missing history snapshot leaves coverage unknown.
public struct ViewingCoverage: Equatable, Sendable {
    public let seen: IndexSet
    public let count: Int

    public static func snapshot(order: [URL], dates: [URL: Date]?) -> Self? {
        guard let dates else { return nil }
        var seen = IndexSet()
        for (index, url) in order.enumerated() where dates[url] != nil { seen.insert(index) }
        return Self(seen: seen, count: order.count)
    }
}

/// One file listing's lookup. An explicit revisit or a different sort can retry a partial result once.
package struct ViewingHistoryLookup {
    package private(set) var generation = 0
    package private(set) var snapshot: FileViewHistory.Snapshot?
    package var result: FileViewHistory.ReadResult? { snapshot?.result }
    private var sort: BrowserSort?
    private var loading = false
    private var retryRequested = false

    package init() {}

    package mutating func begin(sort newSort: BrowserSort, returning: Bool = false) -> Bool {
        let sortChanged = sort.map { $0 != newSort } ?? false
        sort = newSort
        retryRequested = retryRequested || returning || sortChanged
        guard !loading, result == nil || (result?.completeDates == nil && retryRequested) else { return false }
        loading = true
        retryRequested = false
        return true
    }

    @discardableResult
    package mutating func finish(_ snapshot: FileViewHistory.Snapshot, for generation: Int, currentEpoch: UUID) -> Bool {
        guard self.generation == generation, snapshot.epoch == currentEpoch else { return false }
        loading = false
        self.snapshot = snapshot
        return true
    }

    package mutating func cancel() { loading = false }

    package mutating func invalidate() {
        let next = generation &+ 1
        self = Self()
        generation = next
    }
}

extension BrowserListingGate {
    /// A names or dates delivery for this listing keeps its in-flight file actions attached to the same entry.
    package func entryForInlineChange(owner: Int, old: URL, shown: BrowserEntry?) -> BrowserEntry? {
        guard isCurrent(owner), shown?.url == old else { return nil }
        return shown
    }
}
