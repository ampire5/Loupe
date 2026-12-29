import Foundation
import HomeScreenModel
@testable import Loupe
import Testing

@MainActor struct GridCardTextTests {
    @Test func rendersTabOwnedFactsAndMarksAcrossOcclusion() throws {
        let tab = BrowserTab()
        let listed = BrowserEntry(url: URL(fileURLWithPath: "/Media/clip.mov"), name: "clip.mov",
                                  kind: .file, facts: FileFacts(width: 1280, height: 720))
        let listing = BrowserListing(entries: [listed], complete: true)
        tab.collection.install(BrowserCollection.arrange(listing, sort: .standard, filter: .init()), selecting: listed.id)
        tab.cards.setFacts([listed.id: FileFacts(width: 1920, height: 1080)])
        tab.cards.setPhotoMarks(unseen: [listed.id], paired: [listed.id])
        tab.cards.setUnavailable(true, for: listed.id)
        tab.cards.lastOpenedID = listed.id
        tab.transition(to: .parked)
        tab.transition(to: .hidden)
        tab.transition(to: .visible)

        let entry = try #require(tab.cards.entry(listed.id, in: tab.collection))
        let marks = tab.cards.marks(listed.id, in: tab.collection)
        let item = GridCardText.make(entry: entry, isCollection: false)
        #expect(item.detail == "1920 × 1080")
        #expect(item.state == "Unavailable")
        let overlay = GridCardText.make(entry: entry, isCollection: false, includeDetail: false)
        #expect(overlay.detail.isEmpty && overlay.state == item.state)
        #expect(entry.isDimmed && marks.unavailable && marks.selected && marks.unseen && marks.paired && marks.lastOpened)

        tab.cards.resetPlace()
        #expect(tab.cards.entry(listed.id, in: tab.collection) == listed)
        #expect(tab.cards.marks(listed.id, in: tab.collection) == .init(selected: true, lastOpened: true))
    }

    @Test func folderAndCollectionCounts() {
        let folder = BrowserEntry(url: URL(fileURLWithPath: "/Media", isDirectory: true), name: "Media",
                                  kind: .folder, count: 2, subtitle: "Screenings")
        let item = GridCardText.make(entry: folder, isCollection: false)
        #expect(item.detail == "2 photos")
        let collection = GridCardText.make(entry: folder, isCollection: true)
        #expect(collection.detail == "Screenings · 2 photos")
    }
}
