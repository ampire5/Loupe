import AppKit
import HomeChrome
import LoupeCore

/// Native viewer toolbar with navigation and zoom steps beside the centred photo status.
/// Secondary controls yield to overflow first.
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
        var neighbors: (() -> Void)? = nil
    }

    let nsToolbar: NSToolbar
    private let actions: Actions
    private var items: [NSToolbarItem.Identifier: NSToolbarItem] = [:]
    private let statusView = ViewerToolbarStatusView()
    private var sliders: [String: NSSlider] = [:]
    private weak var hostWindow: NSWindow?
    private var modeItem = Item.zoomModes
    var onZoomModesChange: ((NSToolbarItem.Identifier, NSToolbarItem.Identifier) -> Void)?
    private let comparisonMenu = NSMenu(title: "Compare Photos")
    private let compareWithItem = NSMenuItem(title: "Compare with Selected Photo", action: nil, keyEquivalent: "")
    private let selectForComparisonItem = NSMenuItem(title: "Select for Comparison", action: nil, keyEquivalent: "")

    private enum Item: String, CaseIterable {
        case back, navigation, zoom, zoomSet, zoomModes, smartModes, keepZoom, smartZoom, status, comparison
        case autoColour, strength, vibranceSwitch, vibrance, neighbors, strip, stats, scaling

        var identifier: NSToolbarItem.Identifier { .init("viewer.\(rawValue)") }
        var priority: Int {
            switch self {
            case .status: 1000
            case .back: 120
            case .zoomSet: 110
            case .zoom: 100
            case .navigation: 90
            case .zoomModes, .smartModes: 80
            case .keepZoom: 70
            case .comparison: 62
            case .autoColour: 50
            case .vibranceSwitch: 49
            case .smartZoom: 40
            case .strength: 30
            case .vibrance: 29
            case .neighbors: 63
            case .strip: 20
            case .stats: 10
            case .scaling: -40
            }
        }
    }

    private static let manualPresets: [(symbol: String, label: String, mode: ZoomMode, action: KeyAction)] = [
        ("arrow.down.right.and.arrow.up.left", "Fit", .fit, .fit),
        ("1.magnifyingglass", "100%", .actual(1), .actual100),
        ("arrow.left.and.right", "Fit Width", .fitWidth, .fitWidth),
        ("arrow.up.and.down", "Fit Height", .fitHeight, .fitHeight),
        ("arrow.up.left.and.arrow.down.right", "Fill", .fill, .fill),
    ]
    private static let smartPresets: [(symbol: String, mode: SmartZoomMode)] = [
        ("viewfinder", .frame),
        ("arrow.up.and.down.and.arrow.left.and.right", .pan),
    ]

    /// The colour switches, each in front of its slider; the `tag` of a switch's item is its index here.
    private static let colourSwitches: [(item: Item, symbol: String, label: String, action: KeyAction)] = [
        (.autoColour, "wand.and.stars", "Auto Colour", .toggleAutoColor),
        (.vibranceSwitch, "drop.halffull", "Vibrance", .toggleVibrance),
    ]

    /// AppKit centres the status relative to the window when space allows;
    /// its compact layout and visibility priority handle narrower windows.
    private static let order: [NSToolbarItem.Identifier] = [
        Item.back, .navigation, .comparison, .zoom, .zoomSet, .zoomModes, .keepZoom, .smartZoom,
    ].map(\.identifier) + [Item.status.identifier, .flexibleSpace] + [
        Item.autoColour, .strength, .vibranceSwitch, .vibrance, .neighbors, .strip, .stats, .scaling,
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
        for item in Item.allCases where item != .neighbors || actions.neighbors != nil {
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
        case .zoom:
            return group(item, [("minus.magnifyingglass", "Zoom Out", "Zoom out"),
                                ("plus.magnifyingglass", "Zoom In", "Zoom in")], action: #selector(zoomClicked(_:)))
        case .zoomSet:
            let workflow = NSToolbarItemGroup(itemIdentifier: item.identifier, titles: ["Manual", "SmartZoom"],
                selectionMode: .selectOne, labels: ["Manual Zoom", "SmartZoom"], target: self,
                action: #selector(workflowClicked(_:)))
            workflow.controlRepresentation = .expanded
            workflow.label = "Zoom Mode"
            workflow.toolTip = "Switch between Manual and SmartZoom"
            return workflow
        case .zoomModes:
            let presets = group(item, Self.manualPresets.map { ($0.symbol, $0.label, $0.label) },
                                mode: .selectOne, action: #selector(manualPresetClicked(_:)))
            presets.label = "Manual Zoom Presets"
            return presets
        case .smartModes:
            let presets = group(item, Self.smartPresets.map { ($0.symbol, $0.mode.title, $0.mode.title) },
                                mode: .selectOne, action: #selector(smartPresetClicked(_:)))
            presets.label = "SmartZoom Behavior"
            return presets
        case .keepZoom:
            let keep = group(item, [("pin", "Keep Zoom", "Keep zoom and position between photos")],
                             mode: .selectAny, action: #selector(keepZoomClicked))
            keep.label = "Keep Zoom"
            return keep
        case .smartZoom:
            return button(item, symbol: "gearshape", label: "SmartZoom Settings", tip: "Open SmartZoom settings",
                          action: #selector(smartZoomClicked))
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
        case .neighbors:
            return button(item, symbol: "square.grid.2x2", label: "Nearby Photos",
                          tip: "Show or hide nearby photos", action: #selector(neighborsClicked))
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

    private var toolbarOrder: [NSToolbarItem.Identifier] {
        Self.order.filter { $0 != Item.neighbors.identifier || actions.neighbors != nil }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarOrder.map { $0 == Item.zoomModes.identifier ? modeItem.identifier : $0 }
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarOrder + [Item.smartModes.identifier]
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
        updateZoomControls(status, zoomMode: zoomMode)
        statusView.update(status, zoomMode: zoomMode)
        if let item = items[Item.status.identifier], item.maxSize.width != statusView.preferredWidth {
            updateWidthBudget()
            item.maxSize = NSSize(width: statusView.preferredWidth, height: ViewerToolbarStatusView.height)
        }
    }

    private func updateZoomControls(_ status: ImageStatus, zoomMode: ZoomMode?) {
        let smartMode = status.zoomDetails?.mode ?? .off
        let hasPhoto = status.photo != nil
        for item in [Item.zoom, .zoomSet, .zoomModes, .smartModes, .keepZoom, .smartZoom, .neighbors] {
            if let control = items[item.identifier], control.isEnabled != hasPhoto { control.isEnabled = hasPhoto }
        }
        select(smartMode == .off ? 0 : 1, in: .zoomSet)
        select(Self.manualPresets.firstIndex { $0.mode == zoomMode } ?? -1, in: .zoomModes)
        select(Self.smartPresets.firstIndex { $0.mode == smartMode } ?? -1, in: .smartModes)
        let keeping = status.zoomDetails?.keepingZoom == true
        if let keep = items[Item.keepZoom.identifier] as? NSToolbarItemGroup, keep.isSelected(at: 0) != keeping {
            keep.setSelected(keeping, at: 0)
        }
        showZoomModes(smartMode == .off ? .zoomModes : .smartModes)
    }

    private func select(_ index: Int, in item: Item) {
        if let group = items[item.identifier] as? NSToolbarItemGroup, group.selectedIndex != index {
            group.selectedIndex = index
        }
    }

    private func showZoomModes(_ item: Item) {
        guard modeItem != item else { return }
        let old = modeItem.identifier
        let new = item.identifier
        modeItem = item
        if let index = nsToolbar.items.firstIndex(where: { $0.itemIdentifier == old }) {
            nsToolbar.removeItem(at: index)
            nsToolbar.insertItem(withItemIdentifier: new, at: index)
        }
        onZoomModesChange?(old, new)
    }

    var hasPhoto: Bool { statusView.hasPhoto }
    var trackingNumbers: Bool { statusView.trackingNumbers }
    var onNumbersClosed: (() -> Void)? {
        get { statusView.onNumbersClosed }
        set { statusView.onNumbersClosed = newValue }
    }
    func dismissNumbers() { statusView.dismissPopover() }

    func panelState(config: Config, pinned: Bool, strip: Bool, stats: Bool) -> [String: Any] {
        var state = statusView.panelState
        var selected = [String]()
        for (name, on) in [("pin", pinned), ("strip", strip), ("stats", stats),
                           ("colour", config.autoColor), ("vibrance", config.vibrance)] where on {
            selected.append(name)
        }
        for (item, names) in [(Item.zoomSet, ["manual", "smart"]), (.smartModes, ["frame", "pan"]),
                              (.zoomModes, ["fit", "actual", "width", "height", "fill"]), (.keepZoom, ["keep"])] {
            guard let group = items[item.identifier] as? NSToolbarItemGroup else { continue }
            for (index, name) in names.enumerated() where group.isSelected(at: index) { selected.append(name) }
        }
        let back = items[Item.back.identifier]
        state["back"] = back?.isEnabled == true ? back?.title ?? "Back" : ""
        state["active"] = selected
        state["smart"] = modeItem == .smartModes
        state["strength"] = config.autoColorStrength
        state["amount"] = config.vibranceAmount
        return state
    }

    func performPanelCommand(_ id: String, value: Double, at point: NSPoint, in view: NSView, config: Config) {
        guard hasPhoto else { return }
        switch id {
        case "back": if items[Item.back.identifier]?.isEnabled == true { actions.back() }
        case "previous", "next": actions.step(id == "next" ? 1 : -1)
        case "plus", "minus": actions.zoom(id == "plus" ? .zoomIn : .zoomOut)
        case "manual", "smart": actions.zoom(id == "smart" ? .zoomSubject : .manualZoom)
        case "fit": actions.zoom(.fit)
        case "actual": actions.zoom(.actual100)
        case "width": actions.zoom(.fitWidth)
        case "height": actions.zoom(.fitHeight)
        case "fill": actions.zoom(.fill)
        case "frame", "pan": actions.statusAction?(.mode(id == "pan" ? .pan : .frame))
        case "keep": actions.zoom(.toggleKeepZoom)
        case "settings": actions.smartZoom()
        case "colour": actions.colour(.toggleAutoColor)
        case "vibrance": actions.colour(.toggleVibrance)
        case "strength", "amount":
            guard (0...1).contains(value), id == "strength" ? config.autoColor : config.vibrance else { return }
            actions.setValue(id == "strength" ? "auto-color-strength" : "vibrance-amount", (value * 100).rounded() / 100)
        case "stats": actions.stats()
        case "strip": actions.strip()
        case "info", "meta": actions.info()
        case "position", "zoom":
            statusView.showNumbers(id == "zoom" ? .zoom : .position, from: view,
                                   anchor: NSRect(origin: point, size: NSSize(width: 1, height: 1)))
        case "profile", "group": statusView.makeMenu(for: id).popUp(positioning: nil, at: point, in: view)
        case "filters": Settings.shared.makeScalingMenu().popUp(positioning: nil, at: point, in: view)
        case "compare": comparisonMenu.popUp(positioning: nil, at: point, in: view)
        default: break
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
    @objc private func zoomClicked(_ sender: NSToolbarItemGroup) {
        switch sender.selectedIndex {
        case 0: actions.zoom(.zoomOut)
        case 1: actions.zoom(.zoomIn)
        default: break
        }
    }
    @objc private func workflowClicked(_ sender: NSToolbarItemGroup) {
        switch sender.selectedIndex {
        case 0: actions.zoom(.manualZoom)
        case 1: actions.zoom(.zoomSubject)
        default: break
        }
    }
    @objc private func manualPresetClicked(_ sender: NSToolbarItemGroup) {
        guard Self.manualPresets.indices.contains(sender.selectedIndex) else { return }
        actions.zoom(Self.manualPresets[sender.selectedIndex].action)
    }
    @objc private func smartPresetClicked(_ sender: NSToolbarItemGroup) {
        guard Self.smartPresets.indices.contains(sender.selectedIndex) else { return }
        actions.statusAction?(.mode(Self.smartPresets[sender.selectedIndex].mode))
    }
    @objc private func keepZoomClicked() { actions.zoom(.toggleKeepZoom) }
    @objc private func smartZoomClicked() { actions.smartZoom() }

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
    @objc private func neighborsClicked() { actions.neighbors?() }
    @objc private func stripClicked() { actions.strip() }
}
