import Foundation
import Testing
@testable import LoupeCore

struct UnseenRouteTests {
    private let viewed = Date(timeIntervalSince1970: 1234)

    @Test func skipsShownPhotosWithoutWrapping() {
        #expect(UnseenRoute.next(after: 0, count: 5, seen: [0, 1, 3], backwards: false) == 2)
        #expect(UnseenRoute.next(after: 4, count: 5, seen: [], backwards: false) == nil)
        #expect(UnseenRoute.next(after: 4, count: 5, seen: [0, 3, 4], backwards: true) == 2)
        #expect(UnseenRoute.next(after: 0, count: 5, seen: [], backwards: true) == nil)
    }

    @Test func startsInsideAViewedRunAndHandlesEmptyOrFullyViewedLists() {
        let seen = IndexSet([0, 1, 2, 4, 5])
        #expect(UnseenRoute.next(after: 0, count: 6, seen: seen, backwards: false) == 3)
        #expect(UnseenRoute.next(after: 5, count: 6, seen: seen, backwards: true) == 3)
        #expect(UnseenRoute.next(after: -1, count: 0, seen: [], backwards: false) == nil)
        #expect(UnseenRoute.next(after: -1, count: 3, seen: seen, backwards: false) == nil)
        #expect(UnseenRoute.next(after: 2, count: 3, seen: seen, backwards: true) == nil)
    }

    @Test func firstThenLastKeepsTheFirstGapAndTheActualCount() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = FileViewHistory(database: try StateDatabase(directory: directory))
        let photos = (1...100).map { URL(fileURLWithPath: "/fixture/\($0).jpg") }
        for photo in [photos[0], photos[99]] {
            let candidate = history.presentation(for: photo, client: UUID(), retry: {})
            let receipt = try #require(candidate)
            receipt.presented(at: viewed)
        }
        history.flush()
        let snapshot = await history.readSnapshot(photos)
        let scope = try #require(UnseenRoute.Scope(order: photos))
        let fromStart = UnseenRoute.Read(scope: scope, after: -1, backwards: false, snapshot: snapshot)
        let fromLast = UnseenRoute.Read(scope: scope, after: 99, backwards: true, snapshot: snapshot)
        #expect(fromStart.current(at: history.currentEpoch, cancelled: false) == .move(1))
        #expect(fromLast.current(at: history.currentEpoch, cancelled: false) == .move(98))

        let reversed = Array(photos.reversed())
        let reversedScope = try #require(UnseenRoute.Scope(order: reversed))
        let afterSort = UnseenRoute.Read(scope: reversedScope, after: -1, backwards: false, snapshot: snapshot)
        let gap = afterSort.current(at: history.currentEpoch, cancelled: false)
        #expect(gap == .move(1) && reversed[1] == photos[98])
        #expect(fromStart.current(at: history.currentEpoch, cancelled: true) == nil)
        #expect(fromStart.current(at: UUID(), cancelled: false) == nil)
        #expect(fromStart.current(at: history.currentEpoch, cancelled: false, shownSinceRead: [1]) == nil)
        #expect(fromStart.current(at: history.currentEpoch, cancelled: false, shownSinceRead: [10]) == .move(1))

        let progress = try #require(PhotoProgress.snapshot(order: photos, history: snapshot.result))
        let position = FolderVisit(index: 99, count: 100, visited: viewed)
        let card = FolderCardFacts().cardSummary(visit: position, config: Config(), coverage: progress)
        #expect(position.index + 1 == 100 && position.count == 100)
        #expect(card.seen == 2 && card.photos == 100 && card.viewed == 0.02 && !card.done)
        #expect(progress.remaining == 98)
    }

    @Test func partialAndUnknownDataCannotClaimAConfirmedGapOrCompletion() async throws {
        let history = FileViewHistory(database: nil)
        let photo = URL(fileURLWithPath: "/fixture/cat.jpg")
        let candidate = history.presentation(for: photo, client: UUID(), retry: {})
        let receipt = try #require(candidate)
        receipt.presented(at: viewed)
        history.flush()
        let snapshot = await history.readSnapshot([photo])
        let scope = try #require(UnseenRoute.Scope(order: [photo]))
        let route = UnseenRoute.Read(scope: scope, after: -1, backwards: false, snapshot: snapshot)
        #expect(route.current(at: history.currentEpoch, cancelled: false) == .unavailable)
        let progress = try #require(PhotoProgress.snapshot(order: [photo], history: snapshot.result))
        #expect(progress.viewed == 1 && progress.total == 1)
        #expect(!progress.isComplete && !progress.done && progress.fraction == nil && progress.remaining == nil)
        #expect(PhotoProgress.snapshot(order: nil, history: .complete([photo: viewed])) == nil)

        let visit = FolderVisit(index: 0, count: 1, visited: viewed)
        let offline = FolderCardFacts(summary: FolderSummary(photos: 1, folders: 0), problem: .offline)
            .cardSummary(visit: visit, config: Config(), coverage: progress)
        #expect(offline.seen == nil && offline.viewed == nil && !offline.done && offline.visited == viewed)
    }

    @Test func additionsAndDeletionsAffectOnlyTheCurrentScope() throws {
        let folder = URL(fileURLWithPath: "/fixture", isDirectory: true)
        let direct = folder.appendingPathComponent("cat.jpg")
        let added = folder.appendingPathComponent("dog.jpg")
        let child = folder.appendingPathComponent("sub/ball.jpg")
        let archive = try #require(ArchivePath.url(archive: folder.appendingPathComponent("pictures.zip"), entry: "scan/cat.jpg"))
        let history = FileViewHistory.ReadResult.complete([direct: viewed, child: viewed, archive: viewed])

        let initial = try #require(PhotoProgress.snapshot(order: [direct, direct], history: history))
        #expect(initial.viewed == 1 && initial.total == 1 && initial.done)
        let grown = try #require(PhotoProgress.snapshot(order: [direct, added], history: history))
        #expect(grown.viewed == 1 && grown.total == 2 && grown.remaining == 1 && !grown.done)
        let removed = try #require(PhotoProgress.snapshot(order: [added], history: history))
        #expect(removed.viewed == 0 && removed.total == 1 && removed.remaining == 1)
        let recursive = try #require(PhotoProgress.snapshot(order: [direct, child, added], history: history))
        #expect(recursive.viewed == 2 && recursive.total == 3)
        let filtered = try #require(PhotoProgress.snapshot(order: [child], history: history))
        #expect(filtered.viewed == 1 && filtered.total == 1 && filtered.done)
        let archiveOnly = try #require(PhotoProgress.snapshot(order: [archive], history: history))
        #expect(archiveOnly.viewed == 1 && archiveOnly.total == 1 && archiveOnly.done)
    }

    @Test func mixedSourcesSkipVideosAndKeepOriginalIndices() throws {
        let directory = URL(fileURLWithPath: "/fixture", isDirectory: true)
        let video = directory.appendingPathComponent("clip.MP4")
        let unseenVideo = directory.appendingPathComponent("other.mov")
        let photo = directory.appendingPathComponent("cat.jpg")
        let pdf = directory.appendingPathComponent("scan.pdf")
        let albumPhoto = PhotosLocation.assetURL(album: "Album", asset: "asset", revision: "1")
        let archive = try #require(ArchivePath.url(archive: directory.appendingPathComponent("pictures.zip"),
                                                   entry: "Café/cover.jpeg"))
        let web = WebImageLocation.url(for: URL(string: "https://example.com/image.jpg")!, in: UUID())
        let remotePhoto = try #require(URL(string: "https://example.com/original"))
        let order = [video, photo, pdf, albumPhoto, unseenVideo, archive, web, remotePhoto]
        let history = FileViewHistory.ReadResult.complete([video: viewed, photo: viewed, pdf: viewed, web: viewed])
        let epoch = UUID()
        let snapshot = FileViewHistory.Snapshot(result: history, epoch: epoch)

        let scope = try #require(UnseenRoute.Scope(order: order))
        #expect(scope.candidates == [photo, albumPhoto, archive, remotePhoto])
        let first = UnseenRoute.Read(scope: scope, after: -1, backwards: false, snapshot: snapshot)
        let next = UnseenRoute.Read(scope: scope, after: 3, backwards: false, snapshot: snapshot)
        let previous = UnseenRoute.Read(scope: scope, after: 7, backwards: true, snapshot: snapshot)
        #expect(first.current(at: epoch, cancelled: false) == .move(3))
        #expect(next.current(at: epoch, cancelled: false) == .move(5))
        #expect(previous.current(at: epoch, cancelled: false) == .move(5))

        let progress = try #require(PhotoProgress.snapshot(order: order, history: history))
        #expect(progress.total == 4 && progress.viewed == 1 && progress.remaining == 3)
        let named = try #require(UnseenRoute.Scope(order: order, nameFilter: " CAFE/CO "))
        #expect(named.candidates == [archive])
        let namedGap = UnseenRoute.Read(scope: named, after: -1, backwards: false, snapshot: snapshot)
        #expect(namedGap.current(at: epoch, cancelled: false) == .move(5))
    }
}
