import Foundation
import HomeScreenKit
import LoupeCore
import Testing
@testable import Loupe

@MainActor struct MissionTabImportTests {
    @Test func legacyWindowPreservesSelectedIdentityAcrossPinGrouping() throws {
        let folder = "/Volumes/Folders/Travel"
        let photo = folder + "/one.jpg"
        let pdf = "/Volumes/Books/Book.pdf"
        let anchor = BrowserAnchor(id: photo, offset: 19, index: 7)
        let browser = SessionSnapshot.Browser(selection: photo, anchor: anchor, style: nil,
                                              filter: BrowserFilter(kind: .photos, text: "one"), recursive: true)
        let legacy = SessionSnapshot.Window(frame: .zero, screen: nil, fullScreen: false, selected: 1,
            tabs: [.file(path: photo, view: "photo view"),
                   .homeOver(.folders, folder: folder, under: .file(path: photo, view: nil), browser: browser),
                   .file(path: pdf, view: "PDF view"),
                   .home(.recent)], pinnedTabs: [2, 0, 2, 88])
        let snapshot = try #require(MissionTabSessions.importing(legacy))
        #expect(snapshot.tabs.map(\.id) == [1, 3, 2, 4])
        #expect(snapshot.tabs.map(\.pinned) == [true, true, false, false])
        #expect(snapshot.selected == 2)
        #expect(snapshot.nextID == 5)
        #expect(snapshot.tabs[0].viewer?.path == photo)
        #expect(snapshot.tabs[0].view == "photo view")
        #expect(snapshot.tabs[1].viewer?.path == pdf)
        #expect(snapshot.tabs[1].view == "PDF view")
        #expect(snapshot.tabs[2].folder.path == folder)
        #expect(snapshot.tabs[2].viewer == nil)
        #expect(snapshot.tabs[2].saved == browser)
        #expect(snapshot.tabs[3].source == HomeCollections.recent)

        let sessions = MissionTabSessions(folder: URL(fileURLWithPath: "/", isDirectory: true))
        #expect(sessions.restore(snapshot))
        #expect(sessions.current.saved == browser)
        #expect(sessions.current.history.anchor(for: .folder(sessions.current.folder)) == anchor)
    }

    @Test func legacySourcesAndArchivedPathsHaveUsableDestinations() throws {
        let member = "/Unpreloaded/Book.cbz/chapter∕0001.jpg"
        let legacy = SessionSnapshot.Window(frame: .zero, screen: nil, fullScreen: false, selected: 99,
            tabs: [.home(.folders), .home(.sessions), .home(.everything), .home(.webImages),
                   .gallery(id: "gallery", list: nil, index: nil, count: nil, file: nil, view: nil),
                   .file(path: member, view: nil), .file(path: "relative", view: nil)], pinnedTabs: [3])
        let snapshot = try #require(MissionTabSessions.importing(legacy))
        let entries = Dictionary(uniqueKeysWithValues: snapshot.tabs.map { ($0.id, $0) })
        #expect(snapshot.selected == 4)
        #expect(entries[1]?.places == true)
        #expect(entries[2]?.source == HomeCollections.sessions)
        #expect(entries[3]?.source == HomeCollections.everything)
        #expect(entries[4]?.source == HomeCollections.webImages)
        #expect(entries[5]?.source == HomeCollections.stash)
        #expect(entries[6]?.viewer?.path == member)
        #expect(entries[6]?.folder.path == "/Unpreloaded/Book.cbz")
        #expect(entries[7]?.start == true)
    }

    @Test func externalViewersAndZoomMemorySurviveNamedAndLogicalSnapshots() throws {
        let gallery = SessionSnapshot.Tab.gallery(id: "g", list: Data([1, 2]), index: 4, count: 20,
                                                   file: "photo.jpg", view: "gallery view")
        let asset = PhotosLocation.assetURL(album: "album", asset: "asset", revision: "revision", filename: "photo.jpg")
        let photos = SessionSnapshot.Tab.file(path: asset.absoluteString, view: "photos view")
        var zoom = AspectZoomMemory()
        zoom.enabledOverride = true
        let named = SessionSnapshot.Window(frame: .zero, screen: nil, fullScreen: false,
            selected: 0, tabs: [gallery, photos], zoomMemories: [1: zoom], pinnedTabs: [1])
        let snapshot = try #require(MissionTabSessions.importing(named))
        let sessions = MissionTabSessions(folder: URL(fileURLWithPath: "/", isDirectory: true))
        #expect(sessions.restore(try JSONDecoder().decode(MissionTabSessions.Snapshot.self,
            from: JSONEncoder().encode(snapshot))))
        #expect(sessions.current.gallery == gallery)
        #expect(sessions.tabs.first?.viewer == asset)
        #expect(sessions.tabs.first?.zoomMemory == zoom)
        let exported = sessions.namedWindow(frame: .zero, screen: nil, fullScreen: false)
        #expect(exported.tabs == [photos, gallery])
        #expect(exported.selected == 1)
        #expect(exported.pinnedTabs == [0])
        #expect(exported.zoomMemories == [0: zoom])
    }

    @Test func emptyLegacyWindowDoesNotInventATab() {
        let window = SessionSnapshot.Window(frame: .zero, screen: nil, fullScreen: false, selected: 0, tabs: [])
        #expect(MissionTabSessions.importing(window) == nil)
    }
}
