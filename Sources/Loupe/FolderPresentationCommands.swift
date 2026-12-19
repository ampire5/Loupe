import AppKit
import HomeScreenKit

enum FolderPresentationEvent {
    case rename(BrowserEntry, Int, Int), appearance, listing, restore(BrowserAnchor?)
    case reveal(String), patch(String), image(String, CGImage?), sidebar
}

enum FolderPresentationCommand {
    case navigate(BrowserLocation), up, openSelected, history(back: Bool)
    case card(BrowserCardCommand, String), sort(BrowserSort.Key), rename
    case favorite, inspector, pickFolder, revealFolder
}
