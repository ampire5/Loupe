import Foundation
import HomeScreenModel

/// Position and confirmed presentations describe different things, even when both use the same denominator.
package struct ResumeSummary: Equatable, Sendable {
    package let kind: RecentKind
    package let current: Int?
    package let positionTotal: Int?
    package let viewed: Int?
    package let coverageTotal: Int?
    package let newPhotos: Int?
    package let isStale: Bool

    package var remaining: Int? {
        guard let viewed, let coverageTotal else { return nil }
        return Self.remaining(total: coverageTotal, viewed: viewed, complete: true)
    }

    package var fraction: Double? {
        guard let viewed, let coverageTotal, coverageTotal > 0 else { return nil }
        return Double(viewed) / Double(coverageTotal)
    }

    package static func remaining(total: Int, viewed: Int, complete: Bool) -> Int? {
        guard complete, total >= 0, (0...total).contains(viewed) else { return nil }
        return total - viewed
    }

    package init(_ entry: RecentEntry, positionIndex: Int? = nil, positionTotal: Int? = nil,
                 viewed: Int? = nil, coverageTotal: Int? = nil, newPhotos: Int? = nil, stale: Bool = false) {
        kind = entry.kind
        let index = positionIndex ?? entry.index
        let current = index.flatMap { (0..<Int.max).contains($0) ? $0 + 1 : nil }
        self.current = current
        let count = positionTotal ?? entry.count
        self.positionTotal = count.flatMap { $0 > 0 && $0 >= (current ?? 1) ? $0 : nil }
        let complete = coverageTotal.flatMap { total in
            viewed.flatMap { Self.remaining(total: total, viewed: $0, complete: true) }
        } != nil
        self.viewed = complete ? viewed : nil
        self.coverageTotal = complete ? coverageTotal : nil
        self.newPhotos = newPhotos
        isStale = stale
    }

    /// The listing is already active or was captured during a visit. This makes no filesystem requests.
    @concurrent package static func photos(_ state: RecentStore.ResumeState, history: FileViewHistory,
                                            reader: UUID) async -> (summary: Self, epoch: UUID)? {
        guard let membership = await MembershipAnalysis.shared.prepare(state) else { return nil }
        guard let photos = membership.photos else {
            return (Self(state.entry), history.currentEpoch)
        }
        let snapshot = await history.readSnapshot(photos, reader: reader)
        let viewed = await MembershipAnalysis.shared.viewed(photos, snapshot: snapshot)
        guard !Task.isCancelled, snapshot.epoch == history.currentEpoch else { return nil }
        let summary = Self(state.entry, positionIndex: membership.index, positionTotal: membership.count,
                           viewed: viewed, coverageTotal: photos.count, newPhotos: membership.arrivals,
                           stale: membership.savedFileMissing)
        return (summary, snapshot.epoch)
    }

    package static func pdf(_ entry: RecentEntry, coverage: PDFPageCoverage?) -> Self {
        let matching = coverage.flatMap { $0.count == entry.count ? $0 : nil }
        return Self(entry, viewed: matching?.pages.count, coverageTotal: matching?.count)
    }

    package var cardLine: String? {
        let number = BrowserSummary.number
        var parts: [String] = []
        if let current {
            let label = kind == .pdf ? "Page" : "Current"
            parts.append("\(label) \(number(current))" + (positionTotal.map { "/\(number($0))" } ?? ""))
        }
        if let viewed, let coverageTotal { parts.append("\(number(viewed))/\(number(coverageTotal)) viewed") }
        if let remaining { parts.append("\(number(remaining)) left") }
        if isStale { parts.append("Stale") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    package var detailLine: String? {
        let arrivals = newPhotos.flatMap { $0 > 0 ? "\(BrowserSummary.number($0)) new" : nil }
        let parts = [cardLine, arrivals].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Serialize Recent's in-memory list analysis across windows. FileViewHistory and the reachability checks own
/// their separate bounded I/O, so this actor never holds a work slot across a database or filesystem wait.
private actor MembershipAnalysis {
    static let shared = MembershipAnalysis()

    struct Membership: Sendable {
        let photos: [URL]?
        let index: Int?
        let count: Int?
        let arrivals: Int?
        let savedFileMissing: Bool
    }

    func prepare(_ state: RecentStore.ResumeState) -> Membership? {
        guard let files = state.files, !Task.isCancelled else { return nil }
        let (photos, paths) = photoMembership(in: files)
        guard !Task.isCancelled else { return nil }
        let saved = state.entry.coverURL
        let savedPath = saved.map(fileIdentity)
        let current = state.isViewerOrder ? savedPath.flatMap { path in files.firstIndex { fileIdentity($0) == path } } : nil
        let baseline = state.previousVisit.map { photoMembership(in: $0).paths }
        if !state.isViewerOrder {
            // A known hidden photo can belong to the viewer scope while File View excludes it. Missing ordinary
            // photos are consistent with an authoritative relist after deletion.
            let omittedHidden = baseline?.contains { hasHiddenName($0) && !paths.contains($0) } == true
            let savedHiddenIsMissing = savedPath.map { hasHiddenName($0) && !paths.contains($0) }
                == true && saved.map(PhotoProgress.includes) == true
            if omittedHidden || savedHiddenIsMissing {
                return Membership(photos: nil, index: nil, count: nil, arrivals: nil, savedFileMissing: false)
            }
        }
        // A changed set of explicitly opened hidden extras cannot establish arrivals across listing scopes.
        let arrivals = baseline.flatMap { old -> Int? in
            guard paths.filter(hasHiddenName) == old.filter(hasHiddenName) else { return nil }
            return paths.subtracting(old).count
        }
        return Membership(photos: photos, index: current, count: current == nil ? nil : files.count,
                          arrivals: arrivals, savedFileMissing: state.isViewerOrder && saved != nil && current == nil)
    }

    func viewed(_ photos: [URL], snapshot: FileViewHistory.Snapshot) -> Int? {
        guard !Task.isCancelled, let dates = snapshot.result.completeDates else { return nil }
        return photos.lazy.filter { dates[$0] != nil }.count
    }

    private func photoMembership(in files: [URL]) -> (photos: [URL], paths: Set<String>) {
        var paths = Set<String>()
        let photos = files.filter { $0.isFileURL && PhotoProgress.includes($0) && paths.insert(fileIdentity($0)).inserted }
        return (photos, paths)
    }

    /// File View can return a relative Foundation URL, while the viewer keeps an absolute one. Match the
    /// standardized path used by FileViewHistory and retain the original URL for its addressed read.
    private func fileIdentity(_ url: URL) -> String { url.quicklyStandardized.path }

    private func hasHiddenName(_ path: String) -> Bool {
        (path as NSString).lastPathComponent.hasPrefix(".")
    }
}
