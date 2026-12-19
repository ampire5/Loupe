import AppKit
import HomeChrome
import LoupeCore
import Testing
@testable import Loupe

@MainActor @Suite(.serialized) struct ViewerToolbarWorkflowTests {
    @Test func nativeStandaloneToolbarItemsKeepOriginalIconSize() throws {
        _ = NSApplication.shared
        let source = ViewerToolbarController(actions: .init(back: {}, step: { _ in }, zoom: { _ in },
            colour: { _ in }, setValue: { _, _ in }, stats: {}, strip: {}, info: {}, smartZoom: {}, neighbors: {}))
        for (name, symbol) in [("keepZoom", "pin"), ("smartZoom", "gearshape"), ("autoColour", "wand.and.stars"),
                               ("vibranceSwitch", "drop.halffull"), ("neighbors", "square.grid.2x2"),
                               ("strip", "rectangle.bottomthird.inset.filled"), ("stats", "rectangle.topthird.inset.filled")] {
            let item = try #require(source.toolbar(source.nsToolbar, itemForItemIdentifier: .init("viewer.\(name)"),
                                                   willBeInsertedIntoToolbar: true))
            let image = try #require((item as? NSToolbarItemGroup)?.subitems.first?.image ?? item.image)
            #expect(image.size == Icons.symbol(symbol, pointSize: 14)?.size)
        }
    }

    @Test func nativeViewerToolbarOffersBothZoomSteps() throws {
        _ = NSApplication.shared
        var zoomActions: [KeyAction] = []
        let source = ViewerToolbarController(actions: .init(back: {}, step: { _ in }, zoom: { zoomActions.append($0) },
            colour: { _ in }, setValue: { _, _ in }, stats: {}, strip: {}, info: {}, smartZoom: {}))
        let host = WindowToolbarController()
        host.show(source.nsToolbar)
        var status = ImageStatus()
        status.photo = URL(fileURLWithPath: "/Demo/photo.jpg")
        source.updateStatus(status)

        let zoom = try #require(host.toolbar.items.first { $0.itemIdentifier.rawValue == "viewer.zoom" } as? NSToolbarItemGroup)
        let action = try #require(zoom.action)
        try #require(zoom.subitems.count == 2)
        for index in zoom.subitems.indices {
            zoom.selectedIndex = index
            #expect(NSApp.sendAction(action, to: zoom.target, from: zoom))
        }
        #expect(zoomActions == [.zoomOut, .zoomIn])
    }

    @Test func zoomWorkflowSelectsManualOrSmartZoomAndShowsTheMatchingControls() throws {
        _ = NSApplication.shared
        var keys: [KeyAction] = []
        var modes: [ViewerStatusAction] = []
        let source = ViewerToolbarController(actions: .init(back: {}, step: { _ in }, zoom: { keys.append($0) },
            colour: { _ in }, setValue: { _, _ in }, stats: {}, strip: {}, info: {}, smartZoom: {},
            statusAction: { modes.append($0) }))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true
        defer { window.close() }
        window.toolbar = source.nsToolbar
        var status = ImageStatus()
        status.photo = URL(fileURLWithPath: "/Demo/photo.jpg")
        status.zoomDetails = .init(mode: .off, profile: "Vision", group: "Subject", scale: 1, keepingZoom: true)
        source.updateStatus(status, zoomMode: .fitWidth)

        func group(_ name: String) throws -> NSToolbarItemGroup {
            try #require(source.nsToolbar.items.first { $0.itemIdentifier.rawValue == name } as? NSToolbarItemGroup)
        }
        func activate(_ group: NSToolbarItemGroup, at index: Int) throws {
            let action = try #require(group.action)
            group.selectedIndex = index
            #expect(NSApp.sendAction(action, to: group.target, from: group))
        }
        let workflow = try group("viewer.zoomSet")
        let keep = try group("viewer.keepZoom")
        let manual = try group("viewer.zoomModes")
        #expect(workflow.selectedIndex == 0)
        #expect(manual.selectedIndex == 2)
        #expect(keep.isSelected(at: 0))
        try activate(manual, at: 4)
        try activate(workflow, at: 1)
        #expect(keys == [.fill])
        #expect(modes == [.workflow(.smart)])

        status.zoomDetails?.mode = .pan
        source.updateStatus(status, zoomMode: .free(1))
        let smart = try group("viewer.smartModes")
        #expect(!source.nsToolbar.items.contains { $0 === manual })
        #expect(workflow.selectedIndex == 1)
        #expect(smart.selectedIndex == 1)
        try activate(smart, at: 0)
        try activate(workflow, at: 2)
        status.zoomDetails?.cinematic = true
        source.updateStatus(status, zoomMode: .free(1))
        #expect(workflow.selectedIndex == 2)
        try activate(workflow, at: 0)
        status.zoomDetails?.mode = .off
        source.updateStatus(status, zoomMode: .fitWidth)
        #expect(workflow.selectedIndex == 0)
        #expect(modes == [.workflow(.smart), .mode(.frame), .workflow(.cinema), .workflow(.manual)])
    }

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
        source.onZoomModesChange = { [weak source] old, new in
            guard let source else { return }
            host.replaceItem(old, with: new, source: source.nsToolbar)
        }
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
            let expected = originalOrder.map { identifier in
                mode != .off && identifier.rawValue == "viewer.zoomModes" ? .init("viewer.smartModes") : identifier
            }
            #expect(host.toolbar.itemIdentifiers == expected)
            #expect(host.toolbar.items.contains { $0 === statusItem })
            #expect(host.toolbar.items.contains { $0 === back })
        }

        host.show(NSToolbar(identifier: "workflow-test.home"))
        status.zoomDetails?.mode = .off
        source.updateStatus(status, zoomMode: .fit)
        #expect(host.toolbar.items.isEmpty)
        host.show(source.nsToolbar)
        #expect(host.toolbar.itemIdentifiers == originalOrder)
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
