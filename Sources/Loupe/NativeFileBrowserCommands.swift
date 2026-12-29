import AppKit
import HomeScreenModel

/// Routes native menus to the source attached to the visible logical browser.
@MainActor final class NativeFileBrowserCommands: NSObject {
    enum Command: String, CaseIterable {
        case copy = "copy-files"
        case paste = "paste-files"
        case moveHere = "move-files"
        case trash = "trash"

        var title: String {
            switch self {
            case .copy: "Copy"
            case .paste: "Paste Items"
            case .moveHere: "Move Items Here"
            case .trash: "Move to Trash"
            }
        }

        var readsClipboard: Bool { self == .paste || self == .moveHere }
    }

    private struct EntryIdentity: Equatable {
        let id: String
        let url: URL
        let kind: BrowserEntry.Kind

        init(_ entry: BrowserEntry) {
            id = entry.id
            url = entry.url
            kind = entry.kind
        }
    }

    private struct MenuAction {
        let command: String
        let location: BrowserLocation
        let tabRevision: UInt64
        let selectionRevision: Int
        let filter: BrowserFilter
        let visibleStart: Int
        let entry: EntryIdentity?
        let selection: [EntryIdentity]
        let clipboardChange: Int?
    }

    private let target: BrowserTabSourceTarget
    weak var home: LoupeHomeSource?
    private weak var source: FolderBrowserSource?

    init(target: BrowserTabSourceTarget, source: FolderBrowserSource) {
        self.target = target
        self.source = source
    }

    private var menuSource: FolderBrowserSource? {
        guard !target.isSourceHidden, let source, source.sourceTarget === target else { return nil }
        return source
    }

    private var activeSource: FolderBrowserSource? {
        guard !target.isSourceHidden, let source, source.sourceTarget === target,
              LoupeHomeSource.isLocalFileView(target.location) else { return nil }
        return source
    }

    func canPerform(_ command: Command) -> Bool {
        guard activeSource != nil else { return false }
        switch command {
        case .copy: return !FileViewCommands.files(target.selectedEntries).isEmpty
        case .paste, .moveHere:
            return FileViewCommands.destination(in: target.location) != nil && FileViewCommands.hasClipboardFiles
        case .trash: return target.selectedEntries.contains(where: \.canTrash)
        }
    }

    /// The caller forwards keyboard and Edit-menu commands only while the grid has focus.
    func perform(_ command: Command) {
        guard let source = activeSource else { return }
        switch command {
        case .copy:
            FileViewCommands.copy(FileViewCommands.files(target.selectedEntries))
        case .paste, .moveHere:
            guard let folder = FileViewCommands.destination(in: target.location),
                  FileViewCommands.hasClipboardFiles else { return }
            source.pasteFiles(into: folder, moving: command == .moveHere)
        case .trash:
            source.trashFiles(target.selectedEntries.filter(\.canTrash).map(\.url))
        }
    }

    /// The grid selects the clicked row before requesting its menu. An already selected
    /// row keeps the existing selection, allowing a context action on the entire selection.
    func menu(for entryID: String?) -> NSMenu? {
        guard let source = menuSource else { return nil }
        let tab = target.tab
        let collection = tab.collection
        let location = target.location
        let selection = target.selectedEntries
        let entry: BrowserEntry?
        let items: [HomeMenuItem]
        if let entryID {
            guard let clicked = visibleEntry(entryID),
                  selection.contains(where: { $0.id == entryID }) else { return nil }
            entry = clicked
            items = home?.menu(for: clicked, in: location) ?? source.menu(for: clicked, in: location)
        } else {
            entry = nil
            items = Command.allCases.filter { $0.readsClipboard && canPerform($0) }
                .map { HomeMenuItem(id: $0.rawValue, title: $0.title) }
        }
        guard !items.isEmpty else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let identities = selection.map(EntryIdentity.init)
        let clipboardChange = NSPasteboard.general.changeCount
        for item in items {
            let action = MenuAction(command: item.id, location: location, tabRevision: tab.revision,
                                    selectionRevision: collection.selection.revision, filter: collection.filter,
                                    visibleStart: collection.visibleStart, entry: entry.map(EntryIdentity.init),
                                    selection: identities, clipboardChange: Command(rawValue: item.id)?.readsClipboard == true
                                        ? clipboardChange : nil)
            let menuItem = menu.addItem(withTitle: item.title, action: #selector(choose(_:)), keyEquivalent: "")
            menuItem.target = self
            menuItem.representedObject = action
        }
        return menu
    }

    private func visibleEntry(_ id: String) -> BrowserEntry? {
        let tab = target.tab
        guard let index = tab.collection.index(of: id), index >= tab.collection.visibleStart else { return nil }
        return tab.cards.entry(id, in: tab.collection)
    }

    @objc private func choose(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? MenuAction, let source = menuSource else { return }
        let tab = target.tab
        let collection = tab.collection
        guard action.location == target.location, action.tabRevision == tab.revision,
              action.selectionRevision == collection.selection.revision, action.filter == collection.filter,
              action.visibleStart == collection.visibleStart,
              action.selection == target.selectedEntries.map(EntryIdentity.init) else { return }
        if let change = action.clipboardChange, change != NSPasteboard.general.changeCount { return }
        if let identity = action.entry {
            guard let entry = visibleEntry(identity.id), EntryIdentity(entry) == identity,
                  (home?.menu(for: entry, in: action.location) ?? source.menu(for: entry, in: action.location)).contains(where: { $0.id == action.command })
            else { return }
            if let home { home.perform(action.command, on: entry, in: action.location) }
            else { source.perform(action.command, on: entry, in: action.location) }
        } else if let command = Command(rawValue: action.command), command.readsClipboard {
            perform(command)
        }
    }
}
