import Foundation
import HomeScreenModel

/// Moves through gaps in the current order without wrapping at either end.
package enum UnseenRoute {
    package static func next(after index: Int, count: Int, seen: IndexSet, backwards: Bool) -> Int? {
        guard count > 0 else { return nil }
        if backwards {
            guard index > 0 else { return nil }
            let start = min(index, count) - 1
            guard let run = seen.rangeView(of: 0..<(start + 1)).last, run.upperBound == start + 1 else { return start }
            return run.lowerBound > 0 ? run.lowerBound - 1 : nil
        }
        guard index < count - 1 else { return nil }
        let start = max(index, -1) + 1
        guard let run = seen.rangeView(of: start..<count).first, run.lowerBound == start else { return start }
        return run.upperBound < count ? run.upperBound : nil
    }

    package enum Decision: Equatable, Sendable {
        case unavailable
        case boundary
        case move(Int)
    }

    /// A filtered route retains the source positions so selecting a gap uses the original playlist index.
    package struct Scope: Sendable {
        fileprivate let order: [URL]
        fileprivate let excluded: IndexSet
        package let candidates: [URL]

        package init?(order: [URL], nameFilter: String? = nil) {
            self.order = order
            let filter = BrowserFilter(text: nameFilter ?? "")
            let isFiltered = filter.isActive
            var excluded = IndexSet()
            var candidates: [URL] = []
            // Prepare names in the same bounded slices as the history read.
            for start in stride(from: 0, to: order.count, by: 256) {
                guard !Task.isCancelled else { return nil }
                let batch = start..<min(start + 256, order.count)
                let matching: Set<URL>? = isFiltered ? Set(filter.apply(batch.map { i in
                    let url = order[i]
                    return BrowserEntry(url: url, name: ArchivePath.split(url)?.entry ?? url.lastPathComponent, kind: .file)
                }).map(\.url)) : nil
                for i in batch {
                    let url = order[i]
                    if PhotoProgress.includes(url), matching?.contains(url) != false {
                        candidates.append(url)
                    } else {
                        excluded.insert(i)
                    }
                }
            }
            self.excluded = excluded
            self.candidates = candidates
        }
    }

    package struct Read: Sendable {
        private let decision: Decision
        private let epoch: UUID

        package init(scope: Scope, after index: Int, backwards: Bool, snapshot: FileViewHistory.Snapshot) {
            epoch = snapshot.epoch
            guard let dates = snapshot.result.completeDates else {
                decision = .unavailable
                return
            }
            var skipped = scope.excluded
            for (i, url) in scope.order.enumerated() where dates[url] != nil { skipped.insert(i) }
            decision = UnseenRoute.next(after: index, count: scope.order.count, seen: skipped, backwards: backwards)
                .map(Decision.move) ?? .boundary
        }

        /// The owner validates its origin separately. A cancelled read never produces feedback or a move.
        package func current(at epoch: UUID, cancelled: Bool, shownSinceRead: IndexSet = []) -> Decision? {
            guard !cancelled, self.epoch == epoch else { return nil }
            if case .move(let target) = decision, shownSinceRead.contains(target) { return nil }
            return decision
        }
    }
}

/// Unique confirmed presentations within one exact list of photo IDs.
public struct PhotoProgress: Equatable, Sendable {
    public let viewed: Int
    public let total: Int
    public let isComplete: Bool
    public var fraction: Double? { isComplete && total > 0 ? Double(viewed) / Double(total) : nil }
    public var remaining: Int? { isComplete ? total - viewed : nil }
    public var done: Bool { isComplete && total > 0 && viewed == total }

    package static func includes(_ url: URL) -> Bool {
        guard !WebImageLocation.owns(url) else { return false }
        let ext = url.pathExtension.lowercased()
        if url.isFileURL { return Playlist.imageExtensions.contains(ext) }
        // Photo sources own their URLs and may have no filename extension.
        return ext != "pdf" && !PlaybackMedia.videoExtensions.contains(ext)
    }

    public static func snapshot(order: [URL]?, history: FileViewHistory.ReadResult) -> Self? {
        guard let order else { return nil }
        let distinct = Set(order.filter(includes))
        let dates = history.dates
        return Self(viewed: distinct.lazy.filter { dates[$0] != nil }.count, total: distinct.count,
                    isComplete: history.completeDates != nil)
    }
}
