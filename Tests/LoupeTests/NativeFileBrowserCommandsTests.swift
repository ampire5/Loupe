import AppKit
import HomeScreenModel
import LoupeCore
import Testing
@testable import Loupe

@MainActor struct NativeFileBrowserCommandsTests {
    @Test func contextMenuKeepsASelectedRangeAndRejectsAnUnselectedRow() throws {
        let fixture = Fixture()
        #expect(fixture.commands.menu(for: fixture.second.id) == nil)
        fixture.tab.collection.select(.all)

        let menu = try #require(fixture.commands.menu(for: fixture.second.id))
        #expect(menu.items.contains { $0.title == "Copy" })
        #expect(menu.items.contains { $0.title == "Move to Trash" })
        #expect(!menu.items.contains { $0.title == "Rename…" })
        #expect(fixture.target.selectedEntries.map(\.id) == [fixture.first.id, fixture.second.id])
    }

    @Test func staleMenuCannotRenameAfterSelectionOrVisibilityChanges() throws {
        let fixture = Fixture()
        var renewals = 0
        fixture.target.onRename = { renewals += 1 }

        func renameItem(_ id: String) throws -> NSMenuItem {
            let menu = try #require(fixture.commands.menu(for: id))
            return try #require(menu.items.first { $0.title == "Rename…" })
        }

        func activate(_ item: NSMenuItem) throws {
            let action = try #require(item.action)
            fixture.commands.perform(action, with: item)
        }

        try activate(renameItem(fixture.first.id))
        #expect(renewals == 1)

        let staleSelection = try renameItem(fixture.first.id)
        fixture.tab.collection.select(.single, id: fixture.second.id)
        try activate(staleSelection)
        #expect(renewals == 1)

        let staleVisibility = try renameItem(fixture.second.id)
        fixture.tab.transition(to: .parked)
        #expect(!fixture.commands.canPerform(.copy))
        #expect(!fixture.commands.canPerform(.trash))
        #expect(fixture.commands.menu(for: fixture.second.id) == nil)
        fixture.tab.transition(to: .visible)
        try activate(staleVisibility)
        #expect(renewals == 1)
    }

    private struct Fixture {
        let first = BrowserEntry(url: URL(fileURLWithPath: "/Media/a.jpg"), name: "a.jpg", kind: .file,
                                 canRename: true, canTrash: true)
        let second = BrowserEntry(url: URL(fileURLWithPath: "/Media/b.jpg"), name: "b.jpg", kind: .file,
                                  canRename: true, canTrash: true)
        let tab: BrowserTab
        let target: BrowserTabSourceTarget
        let source: FolderBrowserSource
        let commands: NativeFileBrowserCommands

        @MainActor init() {
            tab = BrowserTab(collection: BrowserCollection(start: .folder(URL(fileURLWithPath: "/Media"))))
            let listing = BrowserListing(entries: [first, second], complete: true)
            tab.collection.install(BrowserCollection.arrange(listing, sort: .standard, filter: .init()),
                                   selecting: first.id)
            target = BrowserTabSourceTarget(tab: tab)
            let thumbnails = ThumbnailStore(directory: nil, reader: FileReader(threads: 1), thumbSize: 64,
                                            limitBytes: 0)
            source = FolderBrowserSource(thumbnails: thumbnails, places: BrowserPlaces(database: nil), settings: nil,
                                         positions: FolderPositions(database: nil), recent: nil, stores: [])
            source.sourceTarget = target
            commands = NativeFileBrowserCommands(target: target, source: source)
        }
    }
}
