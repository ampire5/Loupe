import AppKit
import LoupeCore
import Testing
@testable import Loupe

@MainActor @Suite(.serialized) struct ViewerToolbarWorkflowTests {
    @Test func comparisonMenuKeepsActionsWhileUpdatingTheSelectedFilename() throws {
        _ = NSApplication.shared
        var first: String?
        let controller = ViewerToolbarController(actions: .init(back: {}, step: { _ in }, zoom: { _ in },
            colour: { _ in }, setValue: { _, _ in }, stats: {}, strip: {}, info: {}, smartZoom: {},
            comparisonChoices: { (first, true, first != nil) }))
        let item = try #require(controller.toolbar(controller.nsToolbar,
            itemForItemIdentifier: .init("viewer.comparison"), willBeInsertedIntoToolbar: true) as? NSMenuToolbarItem)
        let menu = try #require(item.menu)
        controller.menuNeedsUpdate(menu)
        let compare = try #require(menu.items.first)
        let select = try #require(menu.items.last)
        #expect(!compare.isEnabled)
        #expect(select.target === controller && select.action != nil)
        first = "Landscape.jpg"
        controller.menuNeedsUpdate(menu)
        #expect(menu.items.first === compare && compare.isEnabled)
        #expect(compare.title == "Compare with “Landscape.jpg”")
        #expect(compare.target === controller && compare.action != nil)
    }

    @Test func changingZoomModeKeepsTheNativeStatusAndBackItems() throws {
        _ = NSApplication.shared
        let source = ViewerToolbarController(actions: .init(back: {}, step: { _ in }, zoom: { _ in },
            colour: { _ in }, setValue: { _, _ in }, stats: {}, strip: {}, info: {}, smartZoom: {}))
        let host = WindowToolbarController()
        host.show(source.nsToolbar)
        let back = try #require(host.toolbar.items.first { $0.itemIdentifier.rawValue == "viewer.back" })
        let statusItem = try #require(host.toolbar.items.first { $0.itemIdentifier.rawValue == "viewer.status" })
        let originalOrder = host.toolbar.itemIdentifiers
        var status = ImageStatus()
        status.photo = URL(fileURLWithPath: "/Demo/photo.jpg")
        status.zoomDetails = .init(mode: .frame, profile: "balanced", group: "Subject", scale: 1, keepingZoom: false)

        for mode in SmartZoomMode.allCases {
            status.zoomDetails?.mode = mode
            source.updateStatus(status, zoomMode: .fit)
            #expect(host.toolbar.itemIdentifiers == originalOrder)
            #expect(host.toolbar.items.contains { $0 === statusItem })
            #expect(host.toolbar.items.contains { $0 === back })
        }

        host.show(NSToolbar(identifier: "workflow-test.home"))
        #expect(host.toolbar.items.isEmpty)
        host.show(source.nsToolbar)
        #expect(host.toolbar.items.contains { $0 === statusItem })
    }

    @Test func switchingSourcesKeepsSharedControlsAndReplacesDistinctItemsWithTheSameIdentifier() {
        _ = NSApplication.shared
        let shared = NSToolbarItem(itemIdentifier: .init("test.shared"))
        let old = NSToolbarItem(itemIdentifier: .init("test.mode"))
        let new = NSToolbarItem(itemIdentifier: old.itemIdentifier)
        let viewer = TestToolbarSource(order: [old.itemIdentifier, .flexibleSpace, shared.itemIdentifier],
                                       items: [old, shared])
        let browser = TestToolbarSource(order: [.flexibleSpace, new.itemIdentifier, .flexibleSpace, shared.itemIdentifier],
                                        items: [new, shared])
        let host = WindowToolbarController()
        host.show(viewer.toolbar)
        let removals = ToolbarRemovals()
        NotificationCenter.default.addObserver(removals, selector: #selector(ToolbarRemovals.removed(_:)),
                                               name: NSToolbar.didRemoveItemNotification, object: host.toolbar)
        defer { NotificationCenter.default.removeObserver(removals) }

        for (source, expected) in [(browser, new), (viewer, old)] {
            let spacers = host.toolbar.items.filter { $0.itemIdentifier == .flexibleSpace }
            host.show(source.toolbar)
            #expect(host.toolbar.itemIdentifiers == source.order)
            #expect(host.toolbar.items.first { $0.itemIdentifier == expected.itemIdentifier } === expected)
            #expect(host.toolbar.items.contains { item in spacers.contains { $0 === item } })
        }
        #expect(removals.items.contains { $0 === old })
        #expect(removals.items.contains { $0 === new })
        #expect(!removals.items.contains { $0 === shared })
    }
}

@MainActor private final class TestToolbarSource: NSObject, NSToolbarDelegate {
    let toolbar = NSToolbar(identifier: UUID().uuidString)
    let order: [NSToolbarItem.Identifier]
    private let items: [NSToolbarItem.Identifier: NSToolbarItem]

    init(order: [NSToolbarItem.Identifier], items: [NSToolbarItem]) {
        self.order = order
        self.items = Dictionary(uniqueKeysWithValues: items.map { ($0.itemIdentifier, $0) })
        super.init()
        toolbar.delegate = self
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { order }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { order }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? { items[identifier] }
}

@MainActor private final class ToolbarRemovals: NSObject {
    private(set) var items: [NSToolbarItem] = []

    @objc func removed(_ notification: Notification) {
        if let item = notification.userInfo?[NSToolbarUserInfoKey.itemKey.rawValue] as? NSToolbarItem {
            items.append(item)
        }
    }
}
