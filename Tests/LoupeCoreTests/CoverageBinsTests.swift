import Foundation
import Testing
@testable import LoupeCore

struct CoverageBinsTests {
    @Test func includesTail() {
        #expect(CoverageBins.counts(total: 5, seen: IndexSet([0, 3, 4]), width: 2) == [1, 2])
        #expect(CoverageBins.counts(total: 0, seen: [], width: 20).isEmpty)
        #expect(CoverageBins.counts(total: 5, seen: IndexSet([0]), width: 0).isEmpty)
    }

    @Test(arguments: [1, 100, 12_000, 100_000]) func positionsCoverTheOrderedList(_ total: Int) {
        let bins = CoverageBins(total: total, width: 317)
        #expect(bins.counts.count == min(317, total))
        #expect(bins.range(for: 0).lowerBound == 0)
        #expect(bins.range(for: bins.counts.count - 1).upperBound == total)
        #expect(bins.position(at: 0) == 0)
        #expect(bins.position(at: 1) == total - 1)
        let ranges = bins.counts.indices.map { bins.range(for: $0) }
        #expect(ranges.reduce(0) { $0 + $1.count } == total)
        #expect(zip(ranges, ranges.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound })
        for position in [0, total / 3, total / 2, total - 1] {
            let x = bins.fraction(for: position)
            #expect(x.flatMap { bins.position(at: $0) } == position)
        }
    }

    @Test func selectsTheVisibleBinAtAnUnevenBoundary() {
        let bins = CoverageBins(total: 5, width: 2)
        #expect(bins.position(at: 0.499) == 1)
        #expect(bins.position(at: 0.5) == 2)
        #expect(bins.position(at: .nan) == nil)
    }

    @Test func eachPresentationChangesOnlyItsBin() {
        var forward = CoverageBins(total: 100, width: 4)
        #expect(forward.record(0) == 0)
        #expect(forward.record(31) == 1)
        #expect(forward.record(31) == nil)
        #expect(forward.record(100) == nil)
        #expect(forward.counts == [1, 1, 0, 0])
        #expect(forward.seen == 2)
        var reversed = CoverageBins(total: 100, width: 4)
        #expect(reversed.record(99) == 3)
        #expect(reversed.record(68) == 2)
        #expect(reversed.counts == [0, 0, 1, 1])
    }

    @Test func aCompleteReadReplacesDensePartialCoverageAfterRebinning() {
        let order = (0..<12_000).map { URL(fileURLWithPath: "/coverage/\($0).jpg", isDirectory: false) }
        let epoch = UUID()
        let date = Date(timeIntervalSinceReferenceDate: 1)
        let dates = Dictionary(uniqueKeysWithValues: order.dropLast().map { ($0, date) })
        let empty = CoverageReport(bins: CoverageBins(total: order.count, width: 300), epoch: epoch, complete: false)
        var partial = empty.projecting(width: 300, snapshot: .init(result: .partial(dates), epoch: epoch))
        partial.include(order[..<8_000])
        partial.include(order[8_000...])
        #expect(!partial.report.complete)
        #expect(partial.report.bins.seen == 11_999)
        #expect(partial.report.bins.counts.first == 40)
        #expect(partial.report.bins.counts.last == 39)

        var resized = partial.report.projecting(width: 600, snapshot: nil)
        resized.include(order[...])
        #expect(!resized.report.complete)
        #expect(resized.report.bins.seen == 11_999)
        #expect(resized.report.bins.counts.first == 20)
        #expect(resized.report.bins.counts.last == 19)

        let tail = order[11_999]
        var recovered = resized.report.projecting(width: 600, snapshot: .init(result: .complete([tail: date]), epoch: epoch))
        recovered.include(order[...])
        #expect(recovered.report.complete)
        #expect(recovered.report.bins.seen == 1)
        #expect(recovered.report.bins.counts.first == 0)
        #expect(recovered.report.bins.counts.last == 1)
    }

    @Test func partialReadKeepsEvidenceOnlyInItsOwnEpoch() {
        let order = [URL(fileURLWithPath: "/coverage/old.jpg"), URL(fileURLWithPath: "/coverage/new.jpg")]
        let originalEpoch = UUID()
        let date = Date(timeIntervalSinceReferenceDate: 1)
        var old = CoverageBins(total: 2, width: 2)
        old.record(0)
        let known = CoverageReport(bins: old, epoch: originalEpoch, complete: false)
        let read = FileViewHistory.ReadResult.partial([order[1]: date])
        var same = known.projecting(width: 2, snapshot: .init(result: read, epoch: originalEpoch))
        same.include(order[...])
        #expect(same.report.bins.counts == [1, 1])
        let nextEpoch = UUID()
        var replaced = known.projecting(width: 2, snapshot: .init(result: read, epoch: nextEpoch))
        replaced.include(order[...])
        #expect(replaced.report.epoch == nextEpoch)
        #expect(!replaced.report.complete)
        #expect(replaced.report.bins.counts == [0, 1])
    }

    @Test func scrubCancelsAndOnlyAValidReleaseYieldsOneDestination() {
        var scrub = CoverageScrub()
        let started = scrub.begin(current: 0, candidate: 5)
        #expect(started)
        scrub.move(to: 99)
        #expect(scrub.candidate == 99)
        #expect(scrub.end(releasing: false, current: 0) == nil)
        #expect(scrub.end(releasing: true, current: 0) == nil)
        let replaced = scrub.begin(current: 0, candidate: 99)
        #expect(replaced)
        #expect(scrub.end(releasing: true, current: 21) == nil)
        let released = scrub.begin(current: 21, candidate: 99)
        #expect(released)
        #expect(scrub.end(releasing: true, current: 21) == 99)
        #expect(scrub.end(releasing: true, current: 21) == nil)
        let original = scrub.begin(current: 99, candidate: 99)
        #expect(original)
        #expect(scrub.end(releasing: true, current: 99) == nil)
    }
}
