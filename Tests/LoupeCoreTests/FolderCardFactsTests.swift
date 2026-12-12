import Foundation
import HomeScreenModel
import Testing
@testable import LoupeCore

/// A folder card's facts as Home draws them (folder cards spec, "Loupe"): the summary, the subfolders' photos, the
/// visit, the two-page keys and the problem, put together into the kit's `CardSummary`.
@Suite struct FolderCardFactsTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 700_000_000)

    private func dir(_ path: String) -> URL { URL(fileURLWithPath: path, isDirectory: true) }

    private var full: FolderSummary {
        FolderSummary(photos: 248, folders: 3, bytes: 4_200_000_000, first: t0, last: t0 + 86_400 * 900,
                      histogram: [255, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0], folderModified: t0, datesKnown: true)
    }

    @Test func summaryMapsToCard() {
        let facts = FolderCardFacts(summary: full, inside: ChildSummaries(count: 3, photos: 1_204))
        let card = facts.cardSummary(visit: nil, config: Config())
        #expect(card == CardSummary(photos: 248, folders: 3, insidePhotos: 1_204, insideIncomplete: false,
                                    bytes: 4_200_000_000, first: t0, last: t0 + 86_400 * 900,
                                    histogram: [255, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]))
        // Nothing known yet: an empty summary, the card shows its name alone.
        #expect(FolderCardFacts().cardSummary(visit: nil, config: Config()) == CardSummary())
    }

    /// R8: the subfolders' photos are the sum of the summaries found; fewer found than the folder has subfolders is
    /// "at least"; none found shows the subfolder count instead; a folder without subfolders has none.
    @Test func insideFromChildSummaries() {
        let some = FolderCardFacts(summary: full, inside: ChildSummaries(count: 2, photos: 90))
            .cardSummary(visit: nil, config: Config())
        #expect(some.insidePhotos == 90 && some.insideIncomplete)
        let none = FolderCardFacts(summary: full, inside: ChildSummaries(count: 0, photos: 0))
            .cardSummary(visit: nil, config: Config())
        #expect(none.insidePhotos == nil && !none.insideIncomplete && none.folders == 3)
        var flat = full
        flat.folders = 0
        let leaf = FolderCardFacts(summary: flat, inside: ChildSummaries(count: 1, photos: 7))
            .cardSummary(visit: nil, config: Config())
        #expect(leaf.insidePhotos == nil && !leaf.insideIncomplete)
        let unknown = FolderCardFacts(summary: full).cardSummary(visit: nil, config: Config())
        #expect(unknown.insidePhotos == nil && !unknown.insideIncomplete)
        // More rows than subfolders: some are of subfolders that went away, so the sum is no sure count either.
        let stale = FolderCardFacts(summary: full, inside: ChildSummaries(count: 4, photos: 1_300))
            .cardSummary(visit: nil, config: Config())
        #expect(stale.insidePhotos == 1_300 && stale.insideIncomplete)
    }

    @Test func coverageCountsUniquePresentationsSeparatelyFromTheResumePosition() {
        let visit = FolderVisit(index: 247, count: 248, visited: t0 + 100)
        let order = (0..<260).map { dir("/photos").appendingPathComponent("\($0).jpg") }
        let dates = [order[0]: t0, order[259]: t0 + 100]
        let coverage = PhotoProgress.snapshot(order: order, history: .complete(dates))
        let facts = FolderCardFacts(summary: FolderSummary(photos: 260, folders: 0))
        let card = facts.cardSummary(visit: visit, config: Config(), coverage: coverage)
        #expect(card.seen == 2 && card.viewed == 2.0 / 260)
        #expect(CardSummaryText.viewed(card) == "2 / 260")
        #expect(!card.done && card.new == 12 && card.visited == visit.visited)
    }

    /// Recency: the visit's date goes to the card; a Recent stand-in brings its `opened`; no visit, no date.
    @Test func visitedDateReachesTheSummary() {
        let facts = FolderCardFacts(summary: FolderSummary(photos: 10, folders: 0, bytes: 1))
        let visit = FolderVisit(index: 3, count: 10, visited: t0 + 500)
        #expect(facts.cardSummary(visit: visit, config: Config()).visited == t0 + 500)
        let entry = RecentEntry(path: "/p/a", kind: .folder, gallery: nil, title: nil, file: "x.jpg", index: 9,
                                count: 40, opened: t0 + 7, hidden: false)
        let standIn = FolderCardFacts.visit(nil, recent: entry)
        #expect(facts.cardSummary(visit: standIn, config: Config()).visited == t0 + 7)
        #expect(facts.cardSummary(visit: nil, config: Config()).visited == nil)
    }

    /// Recent supplies a saved position and date where the folder has no visit record.
    @Test func recentStandsInForAMissingVisit() {
        let entry = RecentEntry(path: "/p/a", kind: .folder, gallery: nil, title: nil, file: "x.jpg", index: 9,
                                count: 40, opened: t0, hidden: false)
        #expect(FolderCardFacts.visit(nil, recent: entry) == FolderVisit(index: 9, count: 40, visited: t0))
        let visit = FolderVisit(index: 3, count: 40, visited: t0 + 10)
        #expect(FolderCardFacts.visit(visit, recent: entry) == visit)
        var unknown = entry
        unknown.count = nil
        #expect(FolderCardFacts.visit(nil, recent: unknown) == nil)
        #expect(FolderCardFacts.visit(nil, recent: nil) == nil)
        let card = FolderCardFacts(summary: full).cardSummary(visit: FolderCardFacts.visit(nil, recent: entry),
                                                              config: Config())
        #expect(card.seen == nil && card.viewed == nil && card.visited == t0)
    }

    /// The visit supplies the reference date for new photos.
    @Test func visitSuppliesNewPhotoReference() {
        let visit = FolderVisit(index: 136, count: 248, visited: t0 + 100)
        let dated = FolderCardFacts(summary: full, photoDates: NewPhotoDates([t0, t0 + 50, t0 + 150, t0 + 200], since: .distantPast))
            .cardSummary(visit: visit, config: Config())
        #expect(dated.viewed == nil && !dated.done && dated.new == 2)
        var grown = FolderSummary(photos: 260, folders: 0)
        grown.datesKnown = false
        let counted = FolderCardFacts(summary: grown).cardSummary(visit: visit, config: Config())
        #expect(counted.new == 12)
        // No visit: no progress, nothing new.
        let unvisited = FolderCardFacts(summary: full, photoDates: NewPhotoDates([t0 + 500], since: .distantPast)).cardSummary(visit: nil, config: Config())
        #expect(unvisited.viewed == nil && !unvisited.done && unvisited.new == 0)
        let early = FolderCardFacts().cardSummary(visit: visit, config: Config())
        #expect(early.visited == visit.visited && early.viewed == nil && early.new == 0)
    }

    /// Photos deleted since the visit are not "new", and the count never goes below zero.
    @Test func deletedFilesNeverNegative() {
        let visit = FolderVisit(index: 9, count: 50, visited: t0)
        let fewer = FolderCardFacts(summary: FolderSummary(photos: 30, folders: 0)).cardSummary(visit: visit, config: Config())
        #expect(fewer.new == 0)
        let none = FolderCardFacts(summary: FolderSummary(photos: 30, folders: 0), photoDates: NewPhotoDates([], since: .distantPast))
            .cardSummary(visit: visit, config: Config())
        #expect(none.new == 0)
    }

    @Test func completionRequiresTheEntireConfirmedMembership() {
        let visit = FolderVisit(index: 0, count: 2, visited: t0 + 100)
        let order = [dir("/photos").appendingPathComponent("a.jpg"), dir("/photos").appendingPathComponent("b.jpg")]
        let dates = [order[0]: t0, order[1]: t0 + 150]
        let facts = FolderCardFacts(summary: FolderSummary(photos: 2, folders: 0),
                                   photoDates: NewPhotoDates(Array(dates.values), since: .distantPast))
        let confirmed = PhotoProgress.snapshot(order: order, history: .complete(dates))
        let read = facts.cardSummary(visit: visit, config: Config(), coverage: confirmed)
        #expect(read.done && read.viewed == 1 && read.new == 1)
        let partial = PhotoProgress.snapshot(order: order, history: .partial(dates))
        let unknown = facts.cardSummary(visit: visit, config: Config(), coverage: partial)
        #expect(!unknown.done && unknown.viewed == nil && unknown.seen == nil)
    }

    /// ⧉ and RTL: the folder's effective `spread` and `spread-direction` (its own, inherited or loupe.conf's); RTL only
    /// with two pages on.
    @Test func spreadBadgesFromFolderKeys() {
        let settings = FolderSettings(database: nil)
        settings.set("spread", "yes", for: dir("/comics"))
        settings.set("spread-direction", "rtl", for: dir("/comics/manga"))
        settings.set("spread-direction", "rtl", for: dir("/photos"))
        func card(_ path: String, base: Config = Config()) -> CardSummary {
            FolderCardFacts().cardSummary(visit: nil,
                                          config: FolderCardFacts.config(for: dir(path), base: base, settings: settings))
        }
        #expect(card("/comics/a").twoPages && !card("/comics/a").rightToLeft)
        #expect(card("/comics/manga/vol1").twoPages && card("/comics/manga/vol1").rightToLeft)
        #expect(!card("/photos").twoPages && !card("/photos").rightToLeft)
        var spread = Config()
        spread.spread = true
        #expect(card("/other", base: spread).twoPages)
        #expect(!card("/other").twoPages)
        #expect(FolderCardFacts.config(for: dir("/x"), base: spread, settings: nil).spread)
    }

    @Test func problemMaps() {
        #expect(FolderCardFacts(problem: .broken).cardSummary(visit: nil, config: Config()).problem == .broken)
        #expect(FolderCardFacts(problem: .offline).cardSummary(visit: nil, config: Config()).problem == .offline)
        #expect(FolderCardFacts().cardSummary(visit: nil, config: Config()).problem == nil)
    }

    /// `folder-cards` is kept like `browser-sort`: a folder's own, else its nearest ancestor's, else loupe.conf's.
    @Test func cardStyleInherits() {
        let settings = FolderSettings(database: nil)
        #expect(CardStyle.forFolder(dir("/photos/a"), settings: settings, fallback: .posters) == .posters)
        #expect(CardStyle.forFolder(dir("/photos/a"), settings: settings, fallback: .list) == .list)
        settings.set(CardStyle.settingKey, "cards", for: dir("/photos"))
        #expect(CardStyle.settingKey == "folder-cards")
        #expect(CardStyle.forFolder(dir("/photos"), settings: settings, fallback: .posters) == .cards)
        #expect(CardStyle.forFolder(dir("/photos/a/b"), settings: settings, fallback: .list) == .cards)
        settings.set(CardStyle.settingKey, "list", for: dir("/photos/a"))
        #expect(CardStyle.forFolder(dir("/photos/a/b"), settings: settings, fallback: .posters) == .list)
        #expect(CardStyle.forFolder(dir("/photos"), settings: settings, fallback: .posters) == .cards)
        // Text that is no style falls back.
        settings.set(CardStyle.settingKey, "huge", for: dir("/other"))
        #expect(CardStyle.forFolder(dir("/other"), settings: settings, fallback: .cards) == .cards)
        #expect(CardStyle.forFolder(dir("/photos"), settings: nil, fallback: .list) == .list)
    }
}
