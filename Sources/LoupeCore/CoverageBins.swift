import Foundation

/// Viewing history in playlist order, projected onto equal-width visual bins.
package struct CoverageBins: Sendable {
    package let total: Int
    package private(set) var counts: [Int]
    package private(set) var seen = 0
    // Keep membership compact so that a worker can take a copy while presentation receipts still arrive.
    private var members: [UInt64] = []

    package init(total: Int, width: Int) {
        self.total = max(0, total)
        counts = Array(repeating: 0, count: max(0, min(total, width)))
    }

    package static func counts(total: Int, seen: IndexSet, width: Int) -> [Int] {
        var bins = Self(total: total, width: width)
        guard !bins.counts.isEmpty else { return [] }
        for index in seen where index < total { bins.record(index) }
        return bins.counts
    }

    /// Use full-width intermediates for exactly floor(i * total / binCount).
    package func range(for bin: Int) -> Range<Int> {
        let count = counts.count
        let lower = count.dividingFullWidth(bin.multipliedFullWidth(by: total)).quotient
        let upper = count.dividingFullWidth((bin + 1).multipliedFullWidth(by: total)).quotient
        return lower..<upper
    }

    package func bin(containing index: Int) -> Int? {
        guard index >= 0, index < total, !counts.isEmpty else { return nil }
        let (quotient, remainder) = total.dividingFullWidth((index + 1).multipliedFullWidth(by: counts.count))
        return quotient - (remainder == 0 ? 1 : 0)
    }

    package func position(at fraction: Double) -> Int? {
        guard fraction.isFinite, !counts.isEmpty else { return nil }
        if fraction <= 0 { return 0 }
        if fraction >= 1 { return total - 1 }
        let scaled = fraction * Double(counts.count)
        let bin = min(counts.count - 1, Int(scaled))
        let span = range(for: bin)
        return span.lowerBound + min(span.count - 1, Int((scaled - Double(bin)) * Double(span.count)))
    }

    package func fraction(for index: Int) -> Double? {
        guard let bin = bin(containing: index) else { return nil }
        let span = range(for: bin)
        let offset = (Double(index - span.lowerBound) + 0.5) / Double(span.count)
        return (Double(bin) + offset) / Double(counts.count)
    }

    package func contains(_ index: Int) -> Bool {
        let word = index / 64
        return index >= 0 && index < total && word < members.count && members[word] & (1 << (index % 64)) != 0
    }

    /// Returns only the bin to redraw, and nothing for a repeat presentation of the same file.
    @discardableResult
    package mutating func record(_ index: Int) -> Int? {
        guard let bin = bin(containing: index), !contains(index) else { return nil }
        if members.isEmpty { members = Array(repeating: 0, count: (total - 1) / 64 + 1) }
        members[index / 64] |= 1 << (index % 64)
        counts[bin] += 1
        seen += 1
        return bin
    }
}

/// A complete history lookup replaces the known positions. A partial lookup can only add positive
/// evidence from the same epoch. Rebinning without a lookup retains the report's current evidence.
package struct CoverageReport: Sendable {
    package var bins: CoverageBins
    package let epoch: UUID
    package let complete: Bool

    package init(bins: CoverageBins, epoch: UUID, complete: Bool) {
        self.bins = bins
        self.epoch = epoch
        self.complete = complete
    }

    package func projecting(width: Int, snapshot: FileViewHistory.Snapshot?) -> Projection {
        let nextEpoch = snapshot?.epoch ?? epoch
        let completeRead = snapshot?.result.completeDates != nil
        let previous = !completeRead && nextEpoch == epoch ? bins : nil
        let next = Self(bins: CoverageBins(total: bins.total, width: width), epoch: nextEpoch,
                        complete: snapshot == nil ? complete : completeRead)
        return Projection(report: next, dates: snapshot?.result.dates ?? [:], previous: previous)
    }

    package struct Projection {
        package private(set) var report: CoverageReport
        fileprivate let dates: [URL: Date]
        fileprivate let previous: CoverageBins?
        package var hasEvidence: Bool { !dates.isEmpty || (previous?.seen ?? 0) > 0 }

        fileprivate init(report: CoverageReport, dates: [URL: Date], previous: CoverageBins?) {
            self.report = report
            self.dates = dates
            self.previous = previous
        }

        package mutating func include(_ order: ArraySlice<URL>) {
            for index in order.indices where previous?.contains(index) == true || dates[order[index]] != nil {
                report.bins.record(index)
            }
        }
    }
}

/// The map can preview positions without advancing the viewer or recording a visit until release.
package struct CoverageScrub {
    private var drag: (origin: Int, candidate: Int)?
    package var candidate: Int? { drag?.candidate }

    package init() {}

    package mutating func begin(current: Int, candidate: Int) -> Bool {
        guard drag == nil else { return false }
        drag = (current, candidate)
        return true
    }

    package mutating func move(to candidate: Int) { drag?.candidate = candidate }

    package mutating func end(releasing: Bool, current: Int) -> Int? {
        defer { drag = nil }
        guard releasing, let drag, current == drag.origin, drag.candidate != current else { return nil }
        return drag.candidate
    }
}
