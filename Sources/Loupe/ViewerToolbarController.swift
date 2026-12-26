import AppKit
import HomeChrome
import LoupeCore

enum ViewerMontageAction: Equatable {
    case play, next, layout, transitions
}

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
        var montage: ((ViewerMontageAction) -> Void)? = nil
    }

    let nsToolbar: NSToolbar
    private let actions: Actions
    private var items: [NSToolbarItem.Identifier: NSToolbarItem] = [:]
    private let statusView = ViewerToolbarStatusView()
    #if DEBUG
    var auditPosition:String { statusView.positionButton.title }
    #endif
    private var sliders: [String: NSSlider] = [:]
    private weak var hostWindow: NSWindow?
    private var modeItem = Item.zoomModes
    var onZoomModesChange: ((NSToolbarItem.Identifier, NSToolbarItem.Identifier) -> Void)?
    var onQuickTuning: ((MontageTuning) -> Void)?
    var onQuickTuningPreview: ((MontageTuning) -> Void)?
    private var quickTuning = MontageTuning()
    private var tuningPage: MontageQuickTuningPanel?
    private var tuningPopover: NSPopover?
    private let tuningButton = NSButton()
    var onContext: ((Int) -> Void)?
    let director = DirectorToolbar()
    private let compactDirector = NSButton()
    private var directorPopover:NSPopover?
    private var compact = false

    @objc private func showDirector() {
        guard compact, compactDirector.window != nil else { return }
        if directorPopover?.isShown == true { directorPopover?.performClose(nil); return }
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = false
        let vc = NSViewController()
        vc.view = NSView()
        let row = director.row
        row.removeFromSuperview()
        vc.view.addSubview(row)
        row.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo:vc.view.leadingAnchor,constant:12),
                                     row.centerYAnchor.constraint(equalTo:vc.view.centerYAnchor)])
        pop.contentViewController = vc
        pop.contentSize = NSSize(width:row.fittingSize.width+28,height:row.fittingSize.height+28)
        directorPopover = pop
        pop.show(relativeTo:compactDirector.bounds,of:compactDirector,preferredEdge:.minY)
    }

    func updateDirector(_ settings:ContextSettings,name:String) {
        updateContext(settings.mode)
        director.update(settings,name:name)
        if let pop = directorPopover, pop.isShown {
            pop.contentSize = NSSize(width:director.row.fittingSize.width+28,height:director.row.fittingSize.height+28)
        }
    }

    @objc private func contextClicked(_ sender: NSToolbarItemGroup) {
        guard ContextSettings.controlOrder.indices.contains(sender.selectedIndex) else { return }
        onContext?(ContextSettings.controlOrder[sender.selectedIndex])
    }
    private var selectedContext = 0
    func updateContext(_ index: Int) {
        selectedContext = index
        select(ContextSettings.controlOrder.firstIndex(of:index) ?? 1, in: .context)
    }
    func updateTransport(_ sample: MontageReadout) { statusView.updateTransport(sample) }
    var onCollageChange: ((MontageOptions) -> Void)?
    private var collageOptions = MontageOptions()
    private var collageAvailable = false
    private var collagePage: MontageCollagePopover?
    private var collagePopover: NSPopover?
    private let collageButton = NSButton()
    private let comparisonMenu = NSMenu(title: "Compare Photos")
    private let compareWithItem = NSMenuItem(title: "Compare with Selected Photo", action: nil, keyEquivalent: "")
    private let selectForComparisonItem = NSMenuItem(title: "Select for Comparison", action: nil, keyEquivalent: "")

    private enum Item: String, CaseIterable {
        case back, navigation, zoom, zoomSet, zoomModes, smartModes, cinemaModes, keepZoom, smartZoom, status, comparison, layout, transitions
        case context, detail, collage, quickTuning, autoColour, strength, vibranceSwitch, vibrance, neighbors, strip, stats, scaling

        var identifier: NSToolbarItem.Identifier { .init("viewer.\(rawValue)") }
        var priority: Int {
            switch self {
            case .status: 1000
            case .back: 120
            case .zoomSet: 110
            case .zoom: 100
            case .context: 140
            case .detail: 139
            case .collage: 96
            case .navigation: 90
            case .zoomModes, .smartModes, .cinemaModes: 80
            case .keepZoom: 70
            case .quickTuning: 69
            case .comparison: 62
            case .layout: 61
            case .transitions: 60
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
        Item.back, .navigation, .context, .detail, .comparison, .zoom, .zoomSet, .zoomModes, .collage, .keepZoom, .smartZoom,
    ].map(\.identifier) + [Item.status.identifier, .flexibleSpace] + [
        Item.layout, .transitions, .quickTuning, .autoColour, .strength, .vibranceSwitch, .vibrance, .neighbors, .strip, .stats, .scaling,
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
        let narrow = hostWindow.frame.width < 1180
        let wide = hostWindow.frame.width >= 1360
        director.layout(compact:narrow,wide:wide)
        if narrow != compact, let controls = items[Item.detail.identifier] {
            compact = narrow
            directorPopover?.performClose(nil)
            directorPopover = nil
            director.row.removeFromSuperview()
            director.row.translatesAutoresizingMaskIntoConstraints = true
            controls.view = narrow ? compactDirector : director.row
        }
        let reserve:CGFloat = !narrow && actions.montage != nil && MissionWorkspace.contextEditorEnabled ? (wide ? 1270 : 1200) : 822
        let width = min(statusView.preferredWidth, 680, max(140, hostWindow.frame.width - reserve))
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
            let workflow = NSToolbarItemGroup(itemIdentifier: item.identifier, titles: ZoomWorkflow.allCases.map(\.title),
                selectionMode: .selectOne, labels: ["Manual Zoom", "SmartZoom", "Cinema"], target: self,
                action: #selector(workflowClicked(_:)))
            workflow.controlRepresentation = .expanded
            workflow.label = "Zoom Mode"
            workflow.toolTip = "Manual zoom, automatic framing or a camera route on each photo"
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
        case .cinemaModes:
            let controls = group(item, [("play.fill", "Play", "Play or pause the montage"),
                                        ("forward.end", "Next Montage", "Generate another montage of this photo")],
                                 action: #selector(cinemaClicked(_:)))
            controls.label = "Cinema controls"
            return controls
        case .context:
            let control = group(item, [("photo", "Classic", "Classic · One photo without collages. Keep Manual or SmartZoom."),
                ("rectangle.split.2x1", "Single", "Single · Explore one photo with the director"),
                ("rectangle.stack", "Sequence", "Sequence · Explore nearby photos in order"),
                ("film", "Story", "Story · One folder keeps grid order. Several folders form themed chapters. Choose themes and effects in SmartZoom → Collage.")],
                mode: .selectOne, action: #selector(contextClicked(_:)))
            control.selectedIndex = ContextSettings.controlOrder.firstIndex(of:selectedContext) ?? 1
            return control
        case .detail:
            let control = NSToolbarItem(itemIdentifier:item.identifier)
            control.label = "Director"
            control.isBordered = false
            compactDirector.image = image("slider.horizontal.3","Director")
            compactDirector.title = "Director"
            compactDirector.imagePosition = .imageLeading
            compactDirector.bezelStyle = .toolbar
            compactDirector.isBordered = false
            compactDirector.target = self
            compactDirector.action = #selector(showDirector)
            compactDirector.toolTip = "Director · Detail, creativity and profile"
            compactDirector.setAccessibilityLabel("Director")
            control.view = director.row
            return control
        case .collage:
            let name = "Collage"
            collageButton.image = image("rectangle.split.2x2", name)
            collageButton.imagePosition = .imageOnly
            collageButton.bezelStyle = .texturedRounded
            collageButton.setAccessibilityLabel(name)
            collageButton.target = self
            collageButton.action = #selector(collageClicked)
            collageButton.toolTip = "Show collage settings in the current viewing mode"
            let control = NSToolbarItem(itemIdentifier: item.identifier)
            control.label = name
            control.toolTip = collageButton.toolTip
            control.view = collageButton
            control.target = self
            control.action = #selector(collageClicked)
            // AppKit's overflow menu can open the same popover from the status
            // item if the Collage control cannot fit in a narrow toolbar.
            let overflow = NSMenuItem(title: name + "…", action: #selector(collageClicked), keyEquivalent: "")
            overflow.target = self
            control.menuFormRepresentation = overflow
            return control
        case .layout:
            return button(item, symbol: "shuffle", label: "New Layout",
                          tip: "Generate another arrangement of this photo", action: #selector(layoutClicked))
        case .transitions:
            let toggle = group(item, [("photo.on.rectangle.angled", "Photo Transitions", "Turn photo transitions on or off")],
                               mode: .selectAny, action: #selector(transitionsClicked))
            toggle.label = "Photo Transitions"
            return toggle
        case .quickTuning:
            let label = "Camera Tuning"
            tuningButton.image = image("slider.horizontal.3", label)
            tuningButton.imagePosition = .imageOnly
            tuningButton.bezelStyle = .texturedRounded
            tuningButton.setAccessibilityLabel(label)
            tuningButton.target = self
            tuningButton.action = #selector(quickTuningClicked)
            tuningButton.toolTip = "Adjust camera speed, hold time and zoom relative to the profile"
            let control = NSToolbarItem(itemIdentifier: item.identifier)
            control.label = label
            control.toolTip = tuningButton.toolTip
            control.view = tuningButton
            control.target = self
            control.action = #selector(quickTuningClicked)
            control.isHidden = true
            let overflow = NSMenuItem(title: label + "…", action: #selector(quickTuningClicked), keyEquivalent: "")
            overflow.target = self
            control.menuFormRepresentation = overflow
            return control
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
        Self.order.filter {
            (![Item.context.identifier,Item.detail.identifier].contains($0) || (MissionWorkspace.contextEditorEnabled && actions.montage != nil))
                && ($0 != Item.neighbors.identifier || actions.neighbors != nil)
                && (actions.montage != nil || ($0 != Item.layout.identifier && $0 != Item.transitions.identifier && $0 != Item.quickTuning.identifier && $0 != Item.collage.identifier))
        }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarOrder.map { $0 == Item.zoomModes.identifier ? modeItem.identifier : $0 }
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarOrder + [Item.smartModes.identifier, Item.cinemaModes.identifier]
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

    func updateStatus(_ status: ImageStatus, zoomMode: ZoomMode? = nil, director: DirectorStatus? = nil) {
        updateZoomControls(status, zoomMode: zoomMode)
        statusView.update(status, zoomMode: zoomMode, director: director)
        if let item = items[Item.status.identifier], item.maxSize.width != statusView.preferredWidth {
            updateWidthBudget()
            item.maxSize = NSSize(width: statusView.preferredWidth, height: ViewerToolbarStatusView.height)
        }
    }

    private func updateZoomControls(_ status: ImageStatus, zoomMode: ZoomMode?) {
        let smartMode = status.zoomDetails?.mode ?? .off
        let hasPhoto = status.photo != nil
        if !hasPhoto { collagePopover?.performClose(nil) }
        director.enable(hasPhoto)
        compactDirector.isEnabled = hasPhoto
        for item in [Item.zoom, .context, .zoomSet, .zoomModes, .smartModes, .cinemaModes, .keepZoom, .smartZoom, .neighbors, .layout, .transitions] {
            if let control = items[item.identifier], control.isEnabled != hasPhoto { control.isEnabled = hasPhoto }
        }
        select(ZoomWorkflow(mode: smartMode, cinematic: status.zoomDetails?.cinematic == true).rawValue, in: .zoomSet)
        select(Self.manualPresets.firstIndex { $0.mode == zoomMode } ?? -1, in: .zoomModes)
        select(Self.smartPresets.firstIndex { $0.mode == smartMode } ?? -1, in: .smartModes)
        let keeping = status.zoomDetails?.keepingZoom == true
        if let keep = items[Item.keepZoom.identifier] as? NSToolbarItemGroup, keep.isSelected(at: 0) != keeping {
            keep.setSelected(keeping, at: 0)
        }
        let workflow = ZoomWorkflow(mode: smartMode, cinematic: status.zoomDetails?.cinematic == true)
        let transport = actions.montage != nil && workflow == .cinema
        showZoomModes(transport ? .cinemaModes : workflow == .manual ? .zoomModes : .smartModes)
        if let control = items[Item.quickTuning.identifier] {
            let hidden = workflow == .manual || !hasPhoto
            if control.isHidden != hidden {
                if hidden { tuningPopover?.performClose(nil) }
                control.isHidden = hidden
            }
        }
    }

    func updateMontage(playing: Bool, transitions: Bool) {
        if let group = items[Item.cinemaModes.identifier] as? NSToolbarItemGroup,
           let button = group.subitems.first {
            let label = playing ? "Pause" : "Play"
            if button.label != label {
                button.label = label
                button.image = image(playing ? "pause.fill" : "play.fill", label)
                button.toolTip = label + " montage"
                if let segments = group.view as? NSSegmentedControl, segments.segmentCount > 0 {
                    segments.setImage(button.image, forSegment: 0)
                    segments.setToolTip(button.toolTip, forSegment: 0)
                }
            }
        }
        if let toggle = items[Item.transitions.identifier] as? NSToolbarItemGroup,
           toggle.isSelected(at: 0) != transitions {
            toggle.setSelected(transitions, at: 0)
        }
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
    var trackingNumbers: Bool {
        statusView.trackingNumbers || directorPopover?.isShown == true || tuningPopover?.isShown == true || collagePopover?.isShown == true
    }
    var onNumbersClosed: (() -> Void)? {
        get { statusView.onNumbersClosed }
        set { statusView.onNumbersClosed = newValue }
    }
    func dismissNumbers() {
        directorPopover?.performClose(nil)
        statusView.dismissPopover()
        tuningPopover?.performClose(nil)
        collagePopover?.performClose(nil)
    }

    func updateCollage(_ options: MontageOptions, available: Bool) {
        let changed = collageOptions != options || collageAvailable != available
        collageAvailable = available
        collageOptions = options
        let control = items[Item.collage.identifier]
        if control?.isEnabled != available { control?.isEnabled = available }
        if changed {
            collagePage?.update(options, available: available)
            collageButton.contentTintColor = options.panels == 1 ? nil : .systemTeal
            let count = options.panels == 0 ? "Auto" : "\(options.panels)"
            collageButton.toolTip = "Collage · \(count) · Show settings"
            control?.toolTip = collageButton.toolTip
        }
    }

    @objc private func collageClicked() {
        guard collageAvailable else { return }
        if collagePopover?.isShown == true { collagePopover?.performClose(nil); return }
        statusView.dismissPopover()
        tuningPopover?.performClose(nil)
        let anchor: NSView
        if collageButton.window != nil, !collageButton.isHiddenOrHasHiddenAncestor, !collageButton.visibleRect.isEmpty {
            anchor = collageButton
        } else { anchor = statusView }
        guard anchor.window != nil else { return }

        let page: MontageCollagePopover
        if let existing = collagePage { page = existing }
        else {
            page = MontageCollagePopover()
            page.onChange = { [weak self] in self?.onCollageChange?($0) }
            page.onRegenerate = { [weak self] in self?.actions.montage?(.layout) }
            page.onClose = { [weak self] in self?.onNumbersClosed?() }
            collagePage = page
            let popover = NSPopover()
            popover.behavior = .transient
            popover.contentViewController = page
            popover.delegate = page
            collagePopover = popover
        }
        page.update(collageOptions, available: collageAvailable)
        collagePopover?.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    }

    func updateQuickTuning(_ tuning: MontageTuning) {
        guard tuning != quickTuning else { return }
        quickTuning = tuning
        tuningPage?.update(tuning)
        tuningButton.contentTintColor = tuning == MontageTuning() ? nil : .systemTeal
    }

    @objc private func quickTuningClicked() {
        guard let control = items[Item.quickTuning.identifier], !control.isHidden else { return }
        if tuningPopover?.isShown == true { tuningPopover?.performClose(nil); return }
        statusView.dismissPopover()
        collagePopover?.performClose(nil)
        let anchor: NSView
        if tuningButton.window != nil, !tuningButton.isHiddenOrHasHiddenAncestor, !tuningButton.visibleRect.isEmpty {
            anchor = tuningButton
        } else { anchor = statusView }
        guard anchor.window != nil else { return }

        let page: MontageQuickTuningPanel
        if let existing = tuningPage { page = existing }
        else {
            page = MontageQuickTuningPanel()
            page.onPreview = { [weak self] tuning in
                guard let self else { return }
                updateQuickTuning(tuning)
                onQuickTuningPreview?(tuning)
            }
            page.onChange = { [weak self] tuning in
                guard let self else { return }
                updateQuickTuning(tuning)
                onQuickTuning?(tuning)
            }
            page.onClose = { [weak self] in self?.onNumbersClosed?() }
            tuningPage = page
            let popover = NSPopover()
            popover.behavior = .transient
            popover.contentViewController = page
            popover.delegate = page
            tuningPopover = popover
        }
        page.update(quickTuning)
        tuningPopover?.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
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
        if let workflow = ZoomWorkflow(rawValue: sender.selectedIndex) {
            actions.statusAction?(.workflow(workflow))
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
    @objc private func cinemaClicked(_ sender: NSToolbarItemGroup) {
        actions.montage?(sender.selectedIndex == 0 ? .play : .next)
    }
    @objc private func layoutClicked() { actions.montage?(.layout) }
    @objc private func transitionsClicked() { actions.montage?(.transitions) }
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


/// Native slider tracking uses the same signed-travel detent as subject panning.
/// Reads and the live camera are updated during the gesture. The committed
/// profile multipliers are persisted only at release.
@MainActor private final class QuickTuningSlider: NSSlider {
    private struct Tracking {
        var detent: PanDetent
        let unitsToPoints: Double
        var value: Double
        var lastRaw: Double
        var timestamp: TimeInterval
    }
    private var tracking: Tracking?
    var onRelease: (() -> Void)?
    var isDragging: Bool { tracking != nil }

    override func mouseDown(with event: NSEvent) {
        let unitsToPoints = max(40, Double(bounds.width) - 16) / (maxValue - minValue)
        let detent = PanDetent(landmarks: [.init(position: unitsToPoints, subject: 0)],
                              tuning: .init(captureRadius: 4, breakaway: 8, hysteresis: 2,
                                            bypassSpeed: 700, untimedTravel: 28))
        tracking = .init(detent: detent, unitsToPoints: unitsToPoints, value: doubleValue,
                         lastRaw: doubleValue, timestamp: event.timestamp)
        super.mouseDown(with: event)
        tracking = nil
        onRelease?()
    }

    func adjustedValue() -> Double {
        guard var gesture = tracking else { return doubleValue }
        let raw = doubleValue
        let timestamp = NSApp.currentEvent?.timestamp ?? gesture.timestamp
        let movement = gesture.detent.move(from: gesture.value * gesture.unitsToPoints,
            by: (raw - gesture.lastRaw) * gesture.unitsToPoints, interval: timestamp - gesture.timestamp)
        gesture.value = min(maxValue, max(minValue, gesture.value + movement.delta / gesture.unitsToPoints))
        if gesture.detent.heldLandmark != nil { gesture.value = 1 }
        gesture.lastRaw = raw
        gesture.timestamp = timestamp
        tracking = gesture
        doubleValue = gesture.value
        if movement.captured != nil { MouseHaptics.shared.detent() }
        return gesture.value
    }
}

@MainActor final class MontageQuickTuningPanel: NSViewController, NSPopoverDelegate {
    private enum Parameter: Int, CaseIterable {
        case speed, dwell, zoom
        var title: String {
            switch self {
            case .speed: "Speed"
            case .dwell: "Hold time"
            case .zoom: "Zoom"
            }
        }
        var range: ClosedRange<Double> {
            switch self {
            case .speed: 0.5...2
            case .dwell: 0.5...3
            case .zoom: 0.6...2
            }
        }
        var key: String {
            switch self {
            case .speed: "speed"
            case .dwell: "dwell"
            case .zoom: "zoom"
            }
        }
        var path: WritableKeyPath<MontageTuning, Double> {
            switch self {
            case .speed: \.speed
            case .dwell: \.dwell
            case .zoom: \.zoom
            }
        }
    }

    private var tuning = MontageTuning()
    private var committed = MontageTuning()
    private var sliders = [Parameter: QuickTuningSlider]()
    private var values = [Parameter: NSTextField]()
    private let reset = NSButton(title: "Reset to Profile", target: nil, action: nil)
    var onChange: ((MontageTuning) -> Void)?
    var onPreview: ((MontageTuning) -> Void)?
    var onClose: (() -> Void)?

    func popoverDidClose(_ notification: Notification) { onClose?() }

    override func loadView() {
        let size = NSSize(width: 288, height: 164)
        view = NSView(frame: NSRect(origin: .zero, size: size))
        preferredContentSize = size
        let column = NSStackView()
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 8
        column.translatesAutoresizingMaskIntoConstraints = false
        let header = NSTextField(labelWithString: "Camera Tuning")
        header.font = .systemFont(ofSize: 13, weight: .semibold)
        column.addArrangedSubview(header)
        for parameter in Parameter.allCases {
            let label = NSTextField(labelWithString: parameter.title)
            label.font = .systemFont(ofSize: 12)
            let slider = QuickTuningSlider(value: tuning[keyPath: parameter.path], minValue: parameter.range.lowerBound,
                                           maxValue: parameter.range.upperBound, target: self, action: #selector(sliderChanged(_:)))
            slider.identifier = .init("montage.tuning.\(parameter.key)")
            slider.setAccessibilityLabel(parameter.title + " multiplier")
            slider.toolTip = "Relative to the active profile · 1× uses the profile value"
            slider.isContinuous = true
            slider.tag = parameter.rawValue
            slider.onRelease = { [weak self] in self?.commit() }
            slider.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let value = NSTextField(labelWithString: "")
            value.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            value.alignment = .right
            value.textColor = .systemTeal
            let row = NSStackView(views: [label, slider, value])
            row.alignment = .centerY
            row.spacing = 8
            label.widthAnchor.constraint(equalToConstant: 60).isActive = true
            value.widthAnchor.constraint(equalToConstant: 49).isActive = true
            column.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            sliders[parameter] = slider; values[parameter] = value
        }
        reset.identifier = .init("montage.tuning.reset")
        reset.target = self; reset.action = #selector(resetClicked)
        reset.controlSize = .small
        column.addArrangedSubview(reset)
        view.addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
            column.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            column.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
        ])
        refreshReadout()
    }

    func update(_ next: MontageTuning) {
        loadViewIfNeeded()
        // Another window can publish during a drag. Do not move the knob out
        // from under the pointer or replace the in-progress value.
        if sliders.values.contains(where: \.isDragging) { return }
        tuning = next; committed = next
        for (parameter, slider) in sliders { slider.doubleValue = next[keyPath: parameter.path] }
        refreshReadout()
    }

    private func refreshReadout() {
        for (parameter, label) in values {
            label.stringValue = String(format: "%.2f×", tuning[keyPath: parameter.path])
        }
        reset.isEnabled = tuning != MontageTuning()
    }

    @objc private func sliderChanged(_ slider: QuickTuningSlider) {
        guard let parameter = Parameter(rawValue: slider.tag) else { return }
        let value = slider.adjustedValue()
        guard tuning[keyPath: parameter.path] != value else { return }
        tuning[keyPath: parameter.path] = value
        refreshReadout()
        if slider.isDragging { onPreview?(tuning) }
        else { commit() }
    }

    @objc private func resetClicked() {
        tuning = MontageTuning()
        for (parameter, slider) in sliders { slider.doubleValue = tuning[keyPath: parameter.path] }
        refreshReadout()
        commit()
    }

    private func commit() {
        guard tuning != committed else { return }
        committed = tuning
        onChange?(tuning)
    }
}


@MainActor final class MontageCollagePopover: NSViewController, NSPopoverDelegate {
    private lazy var controls = MontageCollageControls(frame: .zero)
    var onChange: ((MontageOptions) -> Void)?
    var onRegenerate: (() -> Void)?
    var onClose: (() -> Void)?

    func popoverDidClose(_ notification: Notification) { onClose?() }

    override func loadView() {
        let size = NSSize(width: 300, height: 510)
        view = NSView(frame: NSRect(origin: .zero, size: size))
        preferredContentSize = size
        controls.translatesAutoresizingMaskIntoConstraints = false
        controls.onChange = { [weak self] in self?.onChange?($0) }
        controls.onRegenerate = { [weak self] in self?.onRegenerate?() }
        view.addSubview(controls)
        NSLayoutConstraint.activate([
            controls.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            controls.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            controls.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
        ])
    }

    func update(_ options: MontageOptions, available: Bool) {
        loadViewIfNeeded()
        controls.update(options, available: available)
    }
}
