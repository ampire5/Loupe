import AppKit
import HomeScreenModel
import Testing
@testable import Loupe

@MainActor struct BrowserTabSourceTargetTests {
    @Test func viewportHistoryUsesListingKeysAndKeepsNewerDates() {
        let photos = (0...4).map { URL(fileURLWithPath: "/fixture/./photo-\($0).jpg", isDirectory: false) }
        let old = Date(timeIntervalSince1970: 30), recent = old.addingTimeInterval(1)
        let result = FolderBrowserSource.listedDates(Array(photos.prefix(4)),
            stored: [photos[0]: old, photos[1]: recent, photos[4]: old],
            changes: [photos[0]: recent, photos[1]: old, photos[2]: recent])
        #expect(result == [photos[0]: recent, photos[1]: recent, photos[2]: recent])
    }

    @Test func projectsSourceUpdatesAndLimitsImagesToTheActiveViewport() throws {
        let photo = BrowserEntry(url: URL(fileURLWithPath: "/Media/a.jpg"), name: "a.jpg", kind: .file)
        let other = BrowserEntry(url: URL(fileURLWithPath: "/Media/b.jpg"), name: "b.jpg", kind: .file)
        let tab = BrowserTab()
        let listing = BrowserListing(entries: [photo, other], complete: true)
        tab.collection.install(BrowserCollection.arrange(listing, sort: .standard, filter: .init()), selecting: photo.id)
        let target = BrowserTabSourceTarget(tab: tab)
        var images: [String] = []
        var patches: [String?] = []
        target.onImage = { id, _ in images.append(id) }
        target.onCardChange = { patches.append($0) }

        tab.requestImages([photo.id], visible: 1, width: 120, coverWidth: 75)
        #expect(target.visibleIDs == [photo.id])
        #expect(target.coverWidth == 75)
        target.setImage(nil, for: photo.id)
        target.setImage(nil, for: other.id)
        target.setFacts([photo.id: FileFacts(width: 720), other.id: FileFacts(width: 800)])
        let date = Date(timeIntervalSince1970: 42)
        target.setLastViewed([photo.url: date, other.url: date])
        target.setPhotoMarks(unseen: [other.id], paired: [photo.id])
        #expect(target.selectedEntry?.facts?.width == 720)
        #expect(target.selectedEntry?.lastViewedAt == date)
        #expect(tab.cards.entry(other.id, in: tab.collection)?.lastViewedAt == date)
        #expect(tab.cards.marks(photo.id, in: tab.collection).paired)
        #expect(tab.cards.marks(other.id, in: tab.collection).unseen)
        #expect(patches == [photo.id, photo.id, nil])

        tab.transition(to: .parked)
        target.setImage(nil, for: photo.id)
        target.setFacts([photo.id: FileFacts(width: 1000)])
        #expect(images == [photo.id])
        #expect(patches == [photo.id, photo.id, nil])
        #expect(target.selectedEntry?.facts?.width == 1000)
        tab.transition(to: .visible)
        tab.requestImages([photo.id], visible: 1, width: 120, coverWidth: 75)
        target.setImage(nil, for: photo.id)
        #expect(images == [photo.id, photo.id])
    }
}
