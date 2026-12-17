import CoreGraphics
import Foundation
import HomeScreenModel

/// The windows and tabs of a session (Home spec §2.6), as kept in `Loupe.db` (`sessions.json`).
public struct SessionSnapshot: Codable, Equatable, Sendable {
    public static let version = 1

    public var v = SessionSnapshot.version
    /// Front to back.
    public var windows: [Window]

    public struct Window: Codable, Equatable, Sendable {
        public var frame: CGRect
        /// `NSScreen.localizedName` of the screen it was on.
        public var screen: String?
        public var fullScreen: Bool
        /// Index into `tabs` of the tab on screen.
        public var selected: Int
        public var tabs: [Tab]
        public var zoomMemories: [Int: AspectZoomMemory]?
        /// Indexes into tabs, in native tab order. Earlier snapshots omit this field.
        public var pinnedTabs: [Int]?

        public init(frame: CGRect, screen: String?, fullScreen: Bool, selected: Int, tabs: [Tab],
                    zoomMemories: [Int: AspectZoomMemory]? = nil, pinnedTabs: [Int]? = nil) {
            self.frame = frame
            self.screen = screen
            self.fullScreen = fullScreen
            self.selected = selected
            self.tabs = tabs
            self.zoomMemories = zoomMemories
            self.pinnedTabs = pinnedTabs
        }
    }

    public enum Tab: Codable, Equatable, Sendable {
        /// A photo and its view (`SavedView.text`).
        case file(path: String, view: String?)
        /// A Stash gallery, its list (`StashGalleryListContext`) and the photo on screen in it.
        case gallery(id: String, list: Data?, index: Int?, count: Int?, file: String?, view: String?)
        case home(HomeTab)
        /// Home over what the tab had: the photo under it (‹ goes back to it) and the browser's folder, at least one
        /// of them (`homeKeeping` makes a plain `home` otherwise); `browser`: what the browser showed besides its
        /// folder (none in sessions of an earlier Loupe).
        indirect case homeOver(HomeTab, folder: String?, under: Tab?, browser: Browser? = nil)

        /// Home on `tab`; a plain `home` when there is nothing under it to keep.
        public static func homeKeeping(_ tab: HomeTab, folder: String?, under: Tab?, browser: Browser? = nil) -> Tab {
            folder == nil && under == nil ? .home(tab)
                : .homeOver(tab, folder: folder, under: under, browser: browser?.isEmpty == true ? nil : browser)
        }
    }

    /// Home's browser in a tab beyond its folder: the selected entry and the scroll (on the folder), and the tab's own
    /// Square / Aspect (`TabGridStyle.own`, given back only under `grid-style-memory=tab`). The view mode, the sort,
    /// the card size and the names are the folder's or loupe.conf's, not the tab's: not kept here.
    public struct Browser: Codable, Equatable, Sendable {
        public var selection: String?
        public var anchor: BrowserAnchor?
        public var style: GridStyle?
        public var selectedItems: BrowserSelection.Bookmark?
        public var filter: BrowserFilter?
        public var recursive: Bool?

        public init(selection: String?, anchor: BrowserAnchor?, style: GridStyle?,
                    selectedItems: BrowserSelection.Bookmark? = nil, filter: BrowserFilter? = nil,
                    recursive: Bool = false) {
            self.selectedItems = selectedItems
            self.filter = filter?.isActive == true ? filter : nil
            self.recursive = recursive ? true : nil
            self.selection = selection
            self.anchor = anchor
            self.style = style
        }

        public var isEmpty: Bool { selection == nil && anchor == nil && style == nil && selectedItems == nil && filter == nil && recursive != true }
    }

    public init(windows: [Window]) {
        self.windows = windows
    }

    public var tabCount: Int { windows.reduce(0) { $0 + $1.tabs.count } }

    /// Only unpinned Home tabs with nothing under them can be omitted from Last Session.
    public var isOnlyHome: Bool {
        windows.allSatisfy { window in
            window.zoomMemories?.isEmpty != false
                && window.pinnedTabs?.contains(where: window.tabs.indices.contains) != true
                && window.tabs.allSatisfy { if case .home = $0 { true } else { false } }
        }
    }

    /// The saved pins used on startup when automatic full-session restoration is disabled.
    public var pinnedOnly: SessionSnapshot {
        SessionSnapshot(windows: windows.compactMap { window in
            let pins = Set(window.pinnedTabs ?? [])
            let savedIndexes = window.tabs.indices.filter(pins.contains)
            guard !savedIndexes.isEmpty else { return nil }

            var kept = window
            kept.tabs = savedIndexes.map { window.tabs[$0] }
            kept.pinnedTabs = Array(kept.tabs.indices)
            kept.selected = savedIndexes.firstIndex(of: window.selected) ?? 0
            let memories = Dictionary(uniqueKeysWithValues: savedIndexes.enumerated().compactMap { index, savedIndex in
                window.zoomMemories?[savedIndex].map { (index, $0) }
            })
            kept.zoomMemories = memories.isEmpty ? nil : memories
            return kept
        })
    }

    /// Nil for JSON that does not decode or a newer version than this Loupe's.
    public static func decode(_ data: Data) -> SessionSnapshot? {
        guard let s = try? JSONDecoder().decode(SessionSnapshot.self, from: data), s.v <= version else { return nil }
        return s
    }

    public func encoded() -> Data {
        (try? JSONEncoder().encode(self)) ?? Data()
    }
}

/// Where a restored window goes (Home spec §2.6).
public enum SessionFrames {
    /// `frame` as it was when some screen shows its centre; else centred on `main` at its size (no larger than `main`).
    public static func fit(_ frame: CGRect, screens: [CGRect], main: CGRect) -> CGRect {
        if screens.contains(where: { $0.contains(CGPoint(x: frame.midX, y: frame.midY)) }) { return frame }
        let size = CGSize(width: min(frame.width, main.width), height: min(frame.height, main.height))
        return CGRect(x: main.midX - size.width / 2, y: main.midY - size.height / 2, width: size.width,
                      height: size.height)
    }
}
