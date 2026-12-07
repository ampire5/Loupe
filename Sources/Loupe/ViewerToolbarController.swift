import AppKit
import HomeChrome
import LoupeCore

/// The viewer's native toolbar: Back, one interactive status surface, then colour controls and secondary menus.
/// Native overflow keeps Back and the current frame and zoom available.
@MainActor final class ViewerToolbarController: NSObject, NSToolbarDelegate, NSMenuDelegate {
    struct Actions {
        let back: () -> Void
        let step: (Int) -> Void
        let zoom: (KeyAction) -> Void
        let colour: (KeyAction) -> Void
        let setValue: (String, Double) -> Void
        let stats: () -> Void
        let strip: () -> Void
        let info: () -> Void
        let smartZoom: () -> Void
        var statusAction: ((ViewerStatusAction) -> Void)? = nil
        var statusChoices: (() -> ViewerStatusChoices)? = nil
        var comparisonChoices: (() -> (first: String?, canSelect: Bool, canCompare: Bool))? = nil
        var selectForComparison: (() -> Void)? = nil
        var compareWithSelected: (() -> Void)? = nil
    }

    let nsToolbar: NSToolbar
    private let actions: Actions
    private var items: [NSToolbarItem.Identifier: NSToolbarItem] = [:]
    private let statusView = ViewerToolbarStatusView()
    private var sliders: [String: NSSlider] = [:]
    private weak var hostWindow: NSWindow?
    private let comparisonMenu = NSMenu(title: "Compare Photos")
    private let compareWithItem = NSMenuItem(title: "Compare with Selected Photo", action: nil, keyEquivalent: "")
    private let selectForComparisonItem = NSMenuItem(title: "Select for Comparison", action: nil, keyEquivalent: "")

    private enum Item: String, CaseIterable {
        case back, navigation, status, comparison, autoColour, strength, vibranceSwitch, vibrance, strip, stats, scaling

        var identifier: NSToolbarItem.Identifier { .init("viewer.\(rawValue)") }
        var priority: Int {
            switch self {
            case .status: 1000
            case .back: 120
            case .navigation: 90
            case .comparison: 62
            case .autoColour: 50
            case .vibranceSwitch: 49
            case .strength: 30
            case .vibrance: 29
            case .strip: 20
            case .stats: 10
            case .scaling: -40
            }
        }
    }

    /// The colour switches, each in front of its slider; the `tag` of a switch's item is its index here.
    private static let colourSwitches: [(item: Item, symbol: String, label: String, action: KeyAction)] = [
        (.autoColour, "wand.and.stars", "Auto Colour", .toggleAutoColor),
        (.vibranceSwitch, "drop.halffull", "Vibrance", .toggleVibrance),
    ]

    /// AppKit centres the status relative to the window when space allows;
    /// its compact layout and visibility priority handle narrower windows.
    private static let order: [NSToolbarItem.Identifier] = [
        Item.back, .navigation, .comparison,
    ].map(\.identifier) + [Item.status.identifier, .flexibleSpace] + [
        Item.autoColour, .strength, .vibranceSwitch, .vibrance, .strip, .stats, .scaling,
    ].map(\.identifier)

    init(actions: Actions) {
        self.actions = actions
        nsToolbar = NSToolbar(identifier: "viewer.photo")
        super.init()
        nsToolbar.delegate = self
        nsToolbar.displayMode = .iconOnly
        nsToolbar.allowsUserCustomization = false
        nsToolbar.autosavesConfiguration = false
        nsToolbar.centeredItemIdentifiers = [Item.status.identifier]
        comparisonMenu.delegate = self
        comparisonMenu.autoenablesItems = false
        compareWithItem.target = self
        compareWithItem.action = #selector(compareWithSelected)
        selectForComparisonItem.target = self
        selectForComparisonItem.action = #selector(selectForComparison)
        comparisonMenu.addItem(compareWithItem)
        comparisonMenu.addItem(selectForComparisonItem)
        statusView.choices = actions.statusChoices
        statusView.onAction = { action in
            switch action {
            case .info: actions.info()
            case .key(let key): actions.zoom(key)
            case .advanced: actions.smartZoom()
            default: actions.statusAction?(action)
            }
        }
        for item in Item.allCases {
            let toolbarItem = make(item)
            toolbarItem.visibilityPriority = .init(item.priority)
            items[item.identifier] = toolbarItem
        }
    }

    func attach(to window: NSWindow) {
        if let hostWindow { NotificationCenter.default.removeObserver(self, name: NSWindow.didResizeNotification, object: hostWindow) }
        hostWindow = window
        NotificationCenter.default.addObserver(self, selector: #selector(updateWidthBudget), name: NSWindow.didResizeNotification, object: window)
        updateWidthBudget()
    }

    @objc private func updateWidthBudget() {
        guard let hostWindow, let item = items[Item.status.identifier] else { return }
        let width = min(statusView.preferredWidth, 680, max(140, hostWindow.frame.width - 800))
        if item.minSize.width != width { item.minSize = NSSize(width: width, height: ViewerToolbarStatusView.height) }
    }

    private func make(_ item: Item) -> NSToolbarItem {
        switch item {
        case .back:
            return button(item, symbol: "arrow.backward", label: "Back", tip: "Back to where the photo was opened from",
                          action: #selector(backClicked))
        case .navigation:
            return group(item, [("chevron.left", "Previous", "Previous photo"), ("chevron.right", "Next", "Next photo")], action: #selector(stepClicked(_:)))
        case .comparison:
            let compare = menuItem(item, symbol: "rectangle.split.2x1", label: "Compare Photos",
                                   tip: "Select a photo or compare it with a previously selected photo", menu: comparisonMenu)
            compare.title = "Compare"
            return compare
        case .autoColour, .vibranceSwitch:
            let index = Self.colourSwitches.firstIndex { $0.item == item } ?? 0
            let part = Self.colourSwitches[index]
            let toggle = group(item, [(part.symbol, part.label, part.label)], mode: .selectAny,
                               action: #selector(colourClicked(_:)))
            for subitem in toggle.subitems {
                subitem.tag = index; subitem.target = self; subitem.action = #selector(colourClicked(_:))
            }
            return toggle
        case .strength:
            return sliderItem(item, label: "Auto Colour Strength", tip: "How strongly Auto Colour is applied", key: "auto-color-strength")
        case .vibrance:
            return sliderItem(item, label: "Vibrance Amount", tip: "How much vibrance is added", key: "vibrance-amount")
        case .stats:
            return button(item, symbol: "rectangle.topthird.inset.filled", label: "Stats Bar",
                          tip: "Show or hide the stats bar (I)", action: #selector(statsClicked))
        case .strip:
            return button(item, symbol: "rectangle.bottomthird.inset.filled", label: "Filmstrip", tip: "Pin or hide the filmstrip", action: #selector(stripClicked))
        case .status:
            let toolbarItem = NSToolbarItem(itemIdentifier: item.identifier)
            toolbarItem.label = "Current photo"
            toolbarItem.toolTip = "Current photo and its place in the folder"
            toolbarItem.view = statusView
            toolbarItem.isBordered = false
            // Explicit bounds let NSToolbar compress this manually laid-out custom view.
            toolbarItem.minSize = NSSize(width: 140, height: ViewerToolbarStatusView.height)
            toolbarItem.maxSize = NSSize(width: statusView.preferredWidth,
                                        height: ViewerToolbarStatusView.height)
            return toolbarItem
        case .scaling:
            return menuItem(item, symbol: "slider.horizontal.3", label: "Scaling", tip: "Scaling filters", menu: Settings.shared.makeScalingMenu())
        }
    }

    private func image(_ name: String, _ description: String) -> NSImage {
        Icons.symbol(name, pointSize: 14, description: description) ?? NSImage()
    }

    private func button(_ item: Item, symbol: String, label: String, tip: String, action: Selector) -> NSToolbarItem {
        let toolbarItem = NSToolbarItem(itemIdentifier: item.identifier)
        toolbarItem.image = image(symbol, label)
        toolbarItem.label = label
        toolbarItem.toolTip = tip
        toolbarItem.isBordered = true
        toolbarItem.target = self
        toolbarItem.action = action
        return toolbarItem
    }

    private func group(_ item: Item, _ parts: [(symbol: String, label: String, tip: String)],
                       mode: NSToolbarItemGroup.SelectionMode = .momentary, action: Selector) -> NSToolbarItemGroup {
        let group = NSToolbarItemGroup(itemIdentifier: item.identifier,
                                       images: parts.map { image($0.symbol, $0.label) },
                                       selectionMode: mode, labels: parts.map(\.label),
                                       target: self, action: action)
        group.controlRepresentation = .expanded
        group.label = item.rawValue.capitalized
        group.toolTip = parts.map(\.tip).joined(separator: " / ")
        for (subitem, part) in zip(group.subitems, parts) { subitem.toolTip = part.tip }
        return group
    }

    private func menuItem(_ item: Item, symbol: String, label: String, tip: String, menu: NSMenu) -> NSMenuToolbarItem {
        let toolbarItem = NSMenuToolbarItem(itemIdentifier: item.identifier)
        toolbarItem.image = image(symbol, label)
        toolbarItem.label = label
        toolbarItem.toolTip = tip
        toolbarItem.showsIndicator = true
        toolbarItem.menu = menu
        return toolbarItem
    }

    /// A small slider, 0...1; the switch before it names it.
    private func sliderItem(_ item: Item, label: String, tip: String, key: String) -> NSToolbarItem {
        let slider = NSSlider(value: 0.5, minValue: 0, maxValue: 1, target: self, action: #selector(sliderMoved(_:)))
        slider.controlSize = .small
        slider.isContinuous = true
        slider.identifier = NSUserInterfaceItemIdentifier(key)
        slider.setAccessibilityLabel(label)
        slider.toolTip = tip
        slider.translatesAutoresizingMaskIntoConstraints = false
        sliders[key] = slider
        let box = NSView()
        box.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(slider)
        NSLayoutConstraint.activate([
            box.widthAnchor.constraint(equalToConstant: 88),
            box.heightAnchor.constraint(equalToConstant: 28),
            slider.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 4),
            slider.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -4),
            slider.centerYAnchor.constraint(equalTo: box.centerYAnchor),
        ])
        let toolbarItem = NSToolbarItem(itemIdentifier: item.identifier)
        toolbarItem.view = box
        toolbarItem.label = label
        toolbarItem.toolTip = tip
        toolbarItem.isBordered = false
        return toolbarItem
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Self.order
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Self.order
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        items[identifier]
    }

    func setBackDestination(_ destination: String?) {
        guard let item = items[Item.back.identifier] else { return }
        let title = destination ?? "Back"
        let label = destination.map { "Back to \($0)" } ?? "Back"
        // `title` is visible beside the native arrow even in icon-only toolbar
        // mode; `label` also describes the destination in the overflow menu.
        if item.title != title { item.title = title }
        if item.label != label { item.label = label }
        if item.toolTip != label { item.toolTip = label }
        if item.isEnabled != (destination != nil) { item.isEnabled = destination != nil }
    }

    /// The colour switches and their sliders follow the window's values (the folder's or loupe.conf's).
    func updateColour(_ config: Config) {
        (items[Item.autoColour.identifier] as? NSToolbarItemGroup)?.setSelected(config.autoColor, at: 0)
        (items[Item.vibranceSwitch.identifier] as? NSToolbarItemGroup)?.setSelected(config.vibrance, at: 0)
        set(sliders["auto-color-strength"], to: config.autoColorStrength, enabled: config.autoColor)
        set(sliders["vibrance-amount"], to: config.vibranceAmount, enabled: config.vibrance)
    }

    private func set(_ slider: NSSlider?, to value: Double, enabled: Bool) {
        guard let slider else { return }
        slider.isEnabled = enabled
        // Not under the pointer: a drag is the one that sets it.
        if abs(slider.doubleValue - value) > 0.004, NSApp.currentEvent?.type != .leftMouseDragged { slider.doubleValue = value }
    }

    func updateStatus(_ status: ImageStatus, zoomMode: ZoomMode? = nil) {
        statusView.update(status, zoomMode: zoomMode)
        if let item = items[Item.status.identifier], item.maxSize.width != statusView.preferredWidth {
            updateWidthBudget()
            item.maxSize = NSSize(width: statusView.preferredWidth, height: ViewerToolbarStatusView.height)
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === comparisonMenu, let selection = actions.comparisonChoices?() else { return }
        let compareTitle = selection.first.map { "Compare with “\($0)”" } ?? "Compare with Selected Photo"
        if compareWithItem.title != compareTitle { compareWithItem.title = compareTitle }
        compareWithItem.isEnabled = selection.canCompare
        selectForComparisonItem.isEnabled = selection.canSelect
    }

    @objc private func selectForComparison() { actions.selectForComparison?() }
    @objc private func compareWithSelected() { actions.compareWithSelected?() }
    @objc private func stepClicked(_ sender: NSToolbarItemGroup) { actions.step(sender.selectedIndex == 0 ? -1 : 1) }

    @objc private func backClicked() { actions.back() }
    @objc private func colourClicked(_ sender: NSToolbarItem) {
        guard Self.colourSwitches.indices.contains(sender.tag) else { return }
        actions.colour(Self.colourSwitches[sender.tag].action)
    }
    @objc private func sliderMoved(_ sender: NSSlider) {
        guard let key = sender.identifier?.rawValue else { return }
        actions.setValue(key, (sender.doubleValue * 100).rounded() / 100)
    }
    @objc private func statsClicked() { actions.stats() }
    @objc private func stripClicked() { actions.strip() }
}
