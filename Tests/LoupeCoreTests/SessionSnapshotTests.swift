import CoreGraphics
import Foundation
import Testing
import HomeScreenModel
@testable import LoupeCore

@Suite struct SessionSnapshotTests {
    static let sample = SessionSnapshot(windows: [
        .init(frame: CGRect(x: 10, y: 20, width: 800, height: 600), screen: "Studio Display", fullScreen: true,
              selected: 1, tabs: [
                .file(path: "/p/a/1.jpg", view: "fit"),
                .gallery(id: "7", list: Data(#"{"page":2}"#.utf8), index: 27, count: 812, file: "x\u{2215}3.jpg",
                         view: nil),
                .home(.stash),
              ]),
        .init(frame: CGRect(x: 0, y: 0, width: 400, height: 300), screen: nil, fullScreen: false, selected: 0,
              tabs: [.home(.recent)]),
    ])

    @Test func oldFolderStateAndNewFilterRoundTrip() throws {
        let old = try JSONDecoder().decode(SessionSnapshot.Browser.self,
            from: Data(#"{"selection":"file","style":"square"}"#.utf8))
        #expect(old.filter == nil && old.selectedItems == nil && old.recursive == nil)
        let saved = SessionSnapshot.Browser(selection: "file", anchor: nil, style: .square,
            filter: BrowserFilter(kind: .photos, text: "Lake"), recursive: true)
        let data = try JSONEncoder().encode(saved)
        #expect(try JSONDecoder().decode(SessionSnapshot.Browser.self, from: data) == saved)
    }

    @Test func roundTrip() {
        #expect(SessionSnapshot.decode(Self.sample.encoded()) == Self.sample)
        #expect(Self.sample.tabCount == 4)
        #expect(!Self.sample.isOnlyHome)
    }

    @Test func onlyHome() {
        let s = SessionSnapshot(windows: [.init(frame: .zero, screen: nil, fullScreen: false, selected: 0,
                                                tabs: [.home(.recent), .home(.stash)])])
        #expect(s.isOnlyHome)
        #expect(SessionSnapshot(windows: []).isOnlyHome)
    }

    @Test func projectingPinsKeepsTabOrderAndRemapsSelectionAndZoomMemory() throws {
        var snapshot = Self.sample
        snapshot.windows[0].pinnedTabs = [2, 1, 2, 8]
        snapshot.windows[0].zoomMemories = [0: AspectZoomMemory(), 2: AspectZoomMemory()]

        let projected = snapshot.pinnedOnly
        #expect(projected.windows.count == 1)
        let window = try #require(projected.windows.first)
        #expect(window.tabs == Array(snapshot.windows[0].tabs.dropFirst()))
        #expect(window.pinnedTabs == [0, 1])
        #expect(window.selected == 0)
        #expect(window.zoomMemories == [1: AspectZoomMemory()])

        snapshot.windows[0].selected = 2
        #expect(snapshot.pinnedOnly.windows.first?.selected == 1)
        #expect(Self.sample.pinnedOnly.windows.isEmpty)
    }

    @Test func homeKeepsWhatIsUnderIt() {
        let photo = SessionSnapshot.Tab.file(path: "/p/a/1.jpg", view: "fit")
        #expect(SessionSnapshot.Tab.homeKeeping(.recent, folder: nil, under: nil) == .home(.recent))
        let over = SessionSnapshot.Tab.homeKeeping(.folders, folder: "/p/b", under: photo)
        #expect(over == .homeOver(.folders, folder: "/p/b", under: photo, browser: nil))
        let s = SessionSnapshot(windows: [.init(frame: .zero, screen: nil, fullScreen: false, selected: 0,
                                                tabs: [over, .homeKeeping(.recent, folder: "/p/c", under: nil)])])
        #expect(SessionSnapshot.decode(s.encoded()) == s)
        #expect(!s.isOnlyHome)
        #expect(WindowTitle.text(of: over) == "Folders")
    }

    @Test func homeOfAnEarlierLoupeDecodes() {
        let json = #"{"v":1,"windows":[{"frame":[[0,0],[10,10]],"fullScreen":false,"selected":0,"tabs":[{"home":{"_0":"recent"}}]}]}"#
        let window = SessionSnapshot.decode(Data(json.utf8))?.windows.first
        #expect(window?.tabs == [.home(.recent)])
        #expect(window?.pinnedTabs == nil)
    }

    /// Home's browser in a tab: the selection, the scroll anchor and the tab's own Square / Aspect go with its folder.
    @Test func browserStateRoundTrips() {
        let browser = SessionSnapshot.Browser(selection: "/p/b/3.jpg",
                                              anchor: BrowserAnchor(id: "/p/b/9.jpg", offset: 14.5, index: 9),
                                              style: .square)
        let over = SessionSnapshot.Tab.homeKeeping(.folders, folder: "/p/b", under: nil, browser: browser)
        #expect(over == .homeOver(.folders, folder: "/p/b", under: nil, browser: browser))
        let s = SessionSnapshot(windows: [.init(frame: .zero, screen: nil, fullScreen: false, selected: 0, tabs: [over])])
        #expect(SessionSnapshot.decode(s.encoded()) == s)
        #expect(SessionSnapshot.Browser(selection: nil, anchor: nil, style: nil).isEmpty)
        #expect(!browser.isEmpty)
    }

    /// A Home tab saved before the browser's state was kept loads, without it.
    @Test func homeOverOfAnEarlierLoupeDecodes() {
        let json = #"{"v":1,"windows":[{"frame":[[0,0],[10,10]],"fullScreen":false,"selected":0,"tabs":[{"homeOver":{"_0":"folders","folder":"/p/b"}}]}]}"#
        #expect(SessionSnapshot.decode(Data(json.utf8))?.windows.first?.tabs
                == [.homeOver(.folders, folder: "/p/b", under: nil, browser: nil)])
    }

    @Test func newerVersionOrGarbageIsNil() {
        var newer = Self.sample
        newer.v = 2
        #expect(SessionSnapshot.decode(newer.encoded()) == nil)
        #expect(SessionSnapshot.decode(Data("not json".utf8)) == nil)
    }

    @Test func frameOnAScreenStays() {
        let screens = [CGRect(x: 0, y: 0, width: 1920, height: 1080), CGRect(x: 1920, y: 0, width: 2560, height: 1440)]
        let f = CGRect(x: 2000, y: 100, width: 800, height: 600)
        #expect(SessionFrames.fit(f, screens: screens, main: screens[0]) == f)
    }

    @Test func frameOffScreenGoesToMainCentred() {
        let main = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let f = CGRect(x: 5000, y: 100, width: 800, height: 600)
        #expect(SessionFrames.fit(f, screens: [main], main: main) == CGRect(x: 560, y: 240, width: 800, height: 600))
        let big = CGRect(x: 5000, y: 0, width: 3000, height: 2000)
        #expect(SessionFrames.fit(big, screens: [main], main: main) == main)
    }
}
