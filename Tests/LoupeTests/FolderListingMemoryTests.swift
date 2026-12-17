import Foundation
import HomeScreenModel
import Testing
@testable import Loupe

@MainActor struct FolderListingMemoryTests {
    @Test func backKeepsTheMatchingIndexAndOlderFoldersKeepOnlyTheirListings() {
        var memory = FolderBrowserSource.ListingMemory()
        func keep(_ path: String, _ name: String) -> BrowserEntry {
            let entry = BrowserEntry(url: URL(fileURLWithPath: path + "/" + name), name: name, kind: .file)
            let listing = BrowserListing(entries: [entry], complete: true)
            memory.keep(listing, for: path, index: .init(listing.entries, preparePositions: true))
            return entry
        }

        let first = keep("/A", "a.jpg")
        let second = keep("/B", "b.jpg")
        #expect(memory["/A"]?.index?.positions[first.url] == 0)
        _ = keep("/C", "c.jpg")
        #expect(memory["/A"]?.listing.entries.first?.id == first.id)
        #expect(memory["/A"]?.index == nil)
        #expect(memory["/B"]?.index?.entries[second.id]?.url == second.url)

        memory.dropPreviousIndexes()
        #expect(memory["/B"]?.index == nil)
        #expect(memory["/B"]?.listing.entries.first?.id == second.id)
        #expect(memory["/C"]?.index != nil)
        let replacement = keep("/B", "new.jpg")
        #expect(memory["/B"]?.index?.positions[second.url] == nil)
        #expect(memory["/B"]?.index?.files == [replacement.url])
        memory.forget(["/B"])
        #expect(memory["/B"] == nil)
        #expect(memory["/C"]?.index != nil)
    }
}
