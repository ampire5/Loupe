import Foundation
import LoupeCore
import Testing
@testable import Loupe

@MainActor struct PDFLocationBookmarkTests {
    @Test func rejectInvalidLocation() {
        #expect(!PDFLocationBookmark.valid(page: 3, count: 3, anchor: .zero))
        #expect(!PDFLocationBookmark.valid(page: -1, count: 3, anchor: .zero))
        #expect(!PDFLocationBookmark.valid(page: 2, count: 3, anchor: CGPoint(x: 0.3, y: CGFloat.nan)))
        #expect(!PDFLocationBookmark.valid(page: 2, count: 3, anchor: CGPoint(x: 1.1, y: 0.8)))
        #expect(PDFLocationBookmark.valid(page: 2, count: 3, anchor: CGPoint(x: 0.3, y: 0.8)))
    }
}

extension PDFLocationBookmarkTests {
    @Test func legacyExtrasAndNamedLocationsRoundTrip() throws {
        let legacy = Data(#"{"bookmarks":[1,3],"rotations":{"3":90},"anchor":[0.25,0.75],"night":true,"pinned":true}"#.utf8)
        var extras = try JSONDecoder().decode(PDFExtras.self, from: legacy)
        #expect(extras.bookmarks == [1, 3])
        #expect(extras.rotations == [3: 90])
        #expect(extras.anchor == CGPoint(x: 0.25, y: 0.75))
        #expect(extras.night && extras.pinned)
        #expect(extras.locationBookmarks == nil)

        extras.locationBookmarks = [
            PDFLocationBookmark(id: UUID(), name: "Place", position: firstPosition),
            PDFLocationBookmark(id: UUID(), name: "Place", position: secondPosition)
        ]
        let encoded = try JSONEncoder().encode(extras)
        #expect(try JSONDecoder().decode(PDFExtras.self, from: encoded) == extras)
        #expect(extras.locationBookmarks?.last?.position.isValid(pageCount: 1) == false)
    }

    @Test func twoPositionsWithTheSameNameHaveIndependentIdentity() throws {
        let url = URL(fileURLWithPath: "/sample.pdf")
        let bookmarks = PDFDocumentBookmarks.shared(for: url, in: nil, initial: nil)
        bookmarks.add(name: "  Place  ", position: firstPosition)
        bookmarks.add(name: "Place", position: secondPosition)
        bookmarks.add(name: " \n ", position: firstPosition)
        let entries = try #require(bookmarks.locations)
        try #require(entries.count == 2)
        #expect(entries.map(\.name) == ["Place", "Place"])
        #expect(entries.map(\.position) == [firstPosition, secondPosition])
        #expect(entries[0].id != entries[1].id)

        bookmarks.rename(entries[1].id, to: "Another place")
        bookmarks.delete(entries[0].id)
        bookmarks.rename(entries[0].id, to: "Stale edit")
        #expect(bookmarks.locations == [
            PDFLocationBookmark(id: entries[1].id, name: "Another place", position: secondPosition)
        ])
        bookmarks.delete(entries[1].id)
        #expect(bookmarks.locations == [])
    }

    @Test func bookmarkAuthorityFollowsTheStoreAndStandardizedPath() {
        let path = URL(fileURLWithPath: "/sample.pdf")
        let samePath = URL(fileURLWithPath: "/fixtures/../sample.pdf")
        let positions = FolderPositions(database: nil)
        let first = PDFDocumentBookmarks.shared(for: path, in: positions, initial: PDFExtras(bookmarks: [1]))
        let second = PDFDocumentBookmarks.shared(for: samePath, in: positions, initial: PDFExtras(bookmarks: [3]))
        let separate = PDFDocumentBookmarks.shared(for: path, in: FolderPositions(database: nil), initial: nil)
        #expect(first === second)
        #expect(second.pages == [1])
        #expect(first !== separate)
        #expect(separate.pages.isEmpty)
    }

    private var firstPosition: PDFBookmarkPosition {
        PDFBookmarkPosition(page: 1, anchor: CGPoint(x: 0.3, y: 0.6), fit: nil, scale: 3)
    }

    private var secondPosition: PDFBookmarkPosition {
        PDFBookmarkPosition(page: 1, anchor: CGPoint(x: 0.7, y: 0.4), fit: .fitWidth, scale: 1)
    }
}

extension PDFLocationBookmarkTests {
    @Test func durableEmptyBookmarksSurviveReadingRecordEviction() async throws {
        let file = URL(fileURLWithPath: "/sample.pdf")
        let positions = FolderPositions(database: nil, capacity: 1)
        let storage = BookmarkStorage(positions: positions)
        let older = PDFExtras(bookmarks: [1], locationBookmarks: [
            PDFLocationBookmark(id: UUID(), name: "Section", position: firstPosition)
        ])
        let first = PDFDocumentBookmarks.shared(for: file, in: positions, persistence: storage.persistence, initial: older)
        try await wait { first.canEdit }
        let entry = try #require(first.locations?.first)
        #expect(storage.bookmarks[file] != nil)
        #expect(first.togglePage(1))
        #expect(first.delete(entry.id))
        #expect(first.pages.isEmpty)
        #expect(first.locations == [])
        first.recordReading("pdf:1") { Issue.record("Reading used the unguarded path") }
        positions.recordPDF("pdf:0", for: URL(fileURLWithPath: "/another.pdf"))
        #expect(positions.pdfView(for: file) == nil)
        first.close()

        let reopened = PDFDocumentBookmarks.shared(for: file, in: positions, persistence: storage.persistence, initial: older)
        try await wait { reopened.canEdit }
        #expect(reopened.pages.isEmpty)
        #expect(reopened.locations == [])
        reopened.close()
    }

    @Test func aMoveAndCloseInvalidateAnInFlightLoad() async throws {
        let file = URL(fileURLWithPath: "/sample.pdf")
        let destination = URL(fileURLWithPath: "/folder/sample.pdf")
        let positions = FolderPositions(database: nil)
        let storage = BookmarkStorage(positions: positions)
        let original = PDFDocumentBookmarks.shared(for: file, in: positions, persistence: storage.persistence, initial: nil)
        try await wait { original.canEdit }
        #expect(original.add(name: "Section", position: firstPosition))
        original.recordReading("pdf:1") { Issue.record("Reading used the unguarded path") }
        original.close()

        storage.pauseReads = true
        let movingReader = PDFDocumentBookmarks.shared(for: file, in: positions, persistence: storage.persistence, initial: nil)
        try await wait { storage.pendingRead != nil }
        #expect(!movingReader.canEdit)
        #expect(!movingReader.togglePage(1))
        storage.move(from: file, to: destination)
        storage.resumeRead()
        try await wait { !movingReader.isLoading }
        #expect(!movingReader.isCurrent)
        #expect(!movingReader.add(name: "Late edit", position: secondPosition))
        movingReader.recordReading("pdf:2") { Issue.record("Moved reader wrote through its old path") }
        #expect(positions.pdfView(for: file) == nil)
        #expect(storage.bookmarks[file] == nil)
        movingReader.close()

        let moved = PDFDocumentBookmarks.shared(for: destination, in: positions,
                                                persistence: storage.persistence, initial: nil)
        try await wait { moved.canEdit }
        #expect(moved.locations?.map(\.name) == ["Section"])
        #expect(positions.pdfView(for: destination) == "pdf:1")
        storage.acceptsEdits = false
        #expect(!moved.togglePage(1))
        #expect(moved.pages.isEmpty)
        moved.close()

        storage.pauseReads = true
        let closing = PDFDocumentBookmarks.shared(for: destination, in: positions,
                                                   persistence: storage.persistence, initial: nil)
        try await wait { storage.pendingRead != nil }
        closing.close()
        storage.resumeRead()
        #expect(!closing.canEdit)
        #expect(closing.locations == nil)
        #expect(storage.closedRoutes == 4)
    }

    private func wait(until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(condition())
    }
}

@MainActor private final class BookmarkStorage {
    private let positions: FolderPositions
    private var epochs: [URL: Int] = [:]
    private(set) var bookmarks: [URL: Data] = [:]
    private(set) var closedRoutes = 0
    var pendingRead: CheckedContinuation<Void, Never>?
    var pauseReads = false
    var acceptsEdits = true

    init(positions: FolderPositions) { self.positions = positions }

    var persistence: PDFBookmarkPersistence {
        PDFBookmarkPersistence { [self] file in
            let epoch = epochs[file, default: 0]
            let isCurrent: @MainActor @Sendable () -> Bool = { [self] in epochs[file, default: 0] == epoch }
            return PDFBookmarkPersistence.Route(
                load: { await self.load(file) },
                replace: { [self] bytes in
                    guard isCurrent(), acceptsEdits else { return false }
                    bookmarks[file] = bytes
                    return true
                },
                isCurrent: isCurrent,
                recordReading: { [self] view in
                    if isCurrent() { positions.recordPDF(view, for: file) }
                },
                close: { [self] in closedRoutes += 1 }
            )
        }
    }

    func move(from file: URL, to destination: URL) {
        epochs[file, default: 0] += 1
        bookmarks[destination] = bookmarks.removeValue(forKey: file)
        positions.movePaths(from: file, to: destination)
    }

    private func load(_ file: URL) async -> Data? {
        let bytes = bookmarks[file]
        if pauseReads {
            await withCheckedContinuation { pendingRead = $0 }
        }
        return bytes
    }

    func resumeRead() {
        pauseReads = false
        let read = pendingRead
        pendingRead = nil
        read?.resume()
    }
}
