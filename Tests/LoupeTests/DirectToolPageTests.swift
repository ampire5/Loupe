import AppKit
import HomeScreenKit
import LoupeCore
import Testing
@testable import Loupe

@MainActor struct DirectToolPageTests {
    @Test func retainedPagesKeepFocusAndLibraryFilterAcrossVisits() throws {
        _ = NSApplication.shared
        let store = ThumbnailStore(directory: nil, reader: FileReader(threads: 1), thumbSize: 64, limitBytes: 0)
        let folders = FolderBrowserSource(thumbnails: store, places: BrowserPlaces(database: nil), settings: nil,
                                          positions: FolderPositions(database: nil), recent: nil, stores: [])
        let library = NSView()
        let collections = CollectionSource(thumbnails: store, recent: { [] }, sessions: { [] }, stashPage: { library })
        let source = LoupeHomeSource(folders: folders, collections: collections, hasStash: { true })
        let host = DirectToolPage(source: source, focusLibrary: {})
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(host)
        defer { window.close() }

        let search = FocusableView()
        var searchLookups = 0
        host.lookup = { id in
            if id == HomeCollections.everything {
                searchLookups += 1
                return HomeSourceInfo(title: "Everything", page: search)
            }
            return source.info(for: id)
        }
        let everything = BrowserLocation.source(HomeCollections.everything)
        let libraryLocation = BrowserLocation.source(HomeCollections.stash)
        #expect(host.show(everything))
        host.focusPage()
        #expect(window.firstResponder === search)
        #expect(host.show(everything))
        #expect(window.firstResponder === search)
        #expect(host.show(libraryLocation))
        #expect(search.isHiddenOrHasHiddenAncestor)
        #expect(window.firstResponder !== search)

        var selected: Int?
        collections.onStashFilter = { selected = $0 }
        let filters = try #require(library.superview?.subviews.compactMap { $0 as? NSSegmentedControl }.first)
        filters.selectedSegment = 2
        _ = filters.sendAction(filters.action, to: filters.target)
        #expect(selected == 2)

        host.park()
        #expect(library.isHiddenOrHasHiddenAncestor)
        #expect(host.show(everything))
        host.focusPage()
        #expect(window.firstResponder === search)
        #expect(searchLookups == 1)
        #expect(host.show(libraryLocation))
        #expect(filters.selectedSegment == 2)
        #expect(library.superview === filters.superview)
    }

    private final class FocusableView: NSView {
        override var acceptsFirstResponder: Bool { true }
    }
}
