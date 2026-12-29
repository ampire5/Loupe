import AppKit
import HomeScreenModel

/// Controls and status for the native local-folder surface.
@MainActor
final class FolderChrome67: NSObject, NSMenuDelegate {
    static func isHeader(_ view: NSView) -> Bool { (view as? Bar)?.doubleClick != nil }

    private final class Bar: NSVisualEffectView {
        var arrange: (() -> Void)?
        var doubleClick: (() -> Void)?
        var contextualClick: ((NSPoint) -> Void)?

        override var isFlipped: Bool { true }

        override func layout() {
            super.layout()
            arrange?()
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2, event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty {
                doubleClick?()
            } else {
                super.mouseDown(with: event)
            }
        }

        override func rightMouseDown(with event: NSEvent) {
            guard let contextualClick else { super.rightMouseDown(with: event); return }
            contextualClick(convert(event.locationInWindow, from: nil))
        }
    }

    private final class SizeSlider: NSSlider {
        private(set) var trackingMouse = false
        var finishedTracking: (() -> Void)?

        override func mouseDown(with event: NSEvent) {
            trackingMouse = true
            super.mouseDown(with: event)
            trackingMouse = false
            finishedTracking?()
        }
    }

    private let top = Bar()
    private let bottom = Bar()
    var header: NSView { top }
    var footer: NSView { bottom }
    private(set) var headerHeight: CGFloat = 88
    let footerHeight: CGFloat = 28
    var send: (([String: Any]) -> Void)?
    var liveSize: ((CGFloat, CGFloat, Bool) -> Void)?
    var onHeightChange: (() -> Void)?

    private static let muted = NSColor.secondaryLabelColor
    private static let accent = NSColor.controlAccentColor

    private var collection = false
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let counts = NSTextField(labelWithString: "")
    private let phase = NSTextField(labelWithString: "")
    private let selection = NSTextField(labelWithString: "")
    private let volume = NSTextField(labelWithString: "")
    private let details = NSTextField(labelWithString: "")
    var showSiblings: ((NSButton) -> Void)?
    private let siblings = NSButton(image: NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "Sibling folders") ?? NSImage(), target: nil, action: nil)
    private let favorite = NSButton(title: "☆", target: nil, action: nil)
    private let inspector = NSButton(title: "Inspector", target: nil, action: nil)
    weak var gridHost: DirectFolderHost? { didSet { top.needsLayout = true } }
    var gridChanged: (() -> Void)?
    private let metadata = NSButton(title: "", target: nil, action: nil)
    private let captions = NSButton(title: "", target: nil, action: nil)
    private let fold = NSButton(title: "Folders", target: nil, action: nil)
    private let jump = NSButton(title: "", target: nil, action: nil)
    private let cache = NSButton(title: "", target: nil, action: nil)
    private let style = NSSegmentedControl(labels: ["Fit", "Square"], trackingMode: .selectOne,
                                           target: nil, action: nil)
    private let sort = NSSegmentedControl(labels: ["Name", "Date", "Size"], trackingMode: .selectOne,
                                          target: nil, action: nil)
    private let photoSize = SizeSlider(value: 177, minValue: 60, maxValue: 960, target: nil, action: nil)
    private let line = NSView()
    private let folderLine = NSView()
    private let footerLine = NSView()
    private var generation = -1
    private var place = -1
    private var total = 0
    private var folders = 0
    private var folded = false
    private var atPhotos = false
    private var enabledNames = "auto"
    private var sortKeys = ["name", "date", "size"]
    private var selectedSort = ""
    private var ascending = true
    private var stats: [String: Any] = [:]
    private var showStats = false

    override init() {
        super.init()
        for bar in [top, bottom] {
            bar.material = .headerView
            bar.blendingMode = .withinWindow
            bar.state = .followsWindowActiveState
        }
        for divider in [line, folderLine, footerLine] {
            divider.wantsLayer = true
            divider.layer?.backgroundColor = NSColor.separatorColor.cgColor
        }
        icon.contentTintColor = .secondaryLabelColor
        icon.imageScaling = .scaleNone
        icon.symbolConfiguration = .init(pointSize: 24, weight: .regular)
        icon.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        icon.setAccessibilityElement(false)
        title.font = .systemFont(ofSize: 28, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        title.cell?.truncatesLastVisibleLine = true
        for label in [counts, phase, selection, volume, details] {
            label.textColor = Self.muted
            label.lineBreakMode = .byTruncatingTail
        }
        details.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        volume.toolTip = "Last available disk statistics"
        volume.alignment = .right
        cache.toolTip = "JPEG thumbnails in this window. Show diagnostics"
        cache.setAccessibilityLabel("Thumbnail cache diagnostics")
        favorite.setAccessibilityLabel("Favorite folder")
        favorite.font = .systemFont(ofSize: 18, weight: .medium)
        siblings.toolTip = "Sibling folders"
        siblings.setAccessibilityLabel("Sibling folders")
        siblings.setAccessibilityRole(.menuButton)
        for button in [siblings, favorite, inspector, fold, jump, cache] {
            button.bezelStyle = .recessed
            button.isBordered = false
            button.target = self
            button.action = #selector(performChromeAction(_:))
        }
        cache.contentTintColor = Self.muted
        jump.contentTintColor = .labelColor
        fold.font = .systemFont(ofSize: 13, weight: .semibold)
        for (button, symbol, label) in [(metadata, "info.circle", "Show metadata"),
                                        (captions, "text.below.photo", "Show captions"),
                                        (inspector, "sidebar.trailing", "Inspector")] {
            button.title = ""
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?.withSymbolConfiguration(
                .init(pointSize: 14, weight: .regular))
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleProportionallyDown
            button.toolTip = label
            button.setAccessibilityLabel(label)
            button.setButtonType(.pushOnPushOff)
            button.bezelStyle = .toolbar
            button.isBordered = true
            button.target = self
            button.action = #selector(performChromeAction(_:))
            if button !== inspector {
                button.state = .on
            }
        }
        metadata.setButtonType(.momentaryPushIn)
        refreshMetadataButton()
        for control in [sort, style] {
            control.segmentStyle = .capsule
            control.target = self
            control.action = #selector(performChromeAction(_:))
        }
        sort.setAccessibilityLabel("Sort by")
        sort.toolTip = "Sort by · Select again to reverse"
        style.setAccessibilityLabel("Thumbnail shape")
        style.setToolTip("Fit the entire photo (⌥T)", forSegment: 0)
        style.setToolTip("Fill a square (⌥T)", forSegment: 1)
        captions.toolTip = "Show captions (⌥N) · Right-click for text size"
        captions.menu = GridTextMenu.shared.make()
        NotificationCenter.default.addObserver(self, selector: #selector(applyTextSize),
            name: GridTextSize.changed, object: nil)
        applyTextSize()
        photoSize.controlSize = .small
        style.selectedSegment = 0
        photoSize.setAccessibilityLabel("Thumbnail size")
        photoSize.toolTip = "Thumbnail size"
        photoSize.isContinuous = true
        photoSize.target = self
        photoSize.action = #selector(resize(_:))
        photoSize.finishedTracking = { [weak self] in self?.commitSize() }
        for view: NSView in [icon, siblings, title, favorite, counts, sort, photoSize, inspector, style,
                              metadata, captions, phase, line, fold, jump, folderLine, details] {
            top.addSubview(view)
        }
        for view: NSView in [selection, cache, volume, footerLine] { bottom.addSubview(view) }
        top.arrange = { [weak self] in self?.layoutHeader() }
        bottom.arrange = { [weak self] in self?.layoutFooter() }
        top.doubleClick = { [weak self] in self?.emit("zoomWindow") }
        top.contextualClick = { [weak self] point in
            guard let self else { return }
            MissionToolbarMenu.shared.popUp(point, in: self.top)
        }
    }

    @objc private func applyTextSize() {
        let size = GridTextSize.current.nameSize
        for text in [counts, phase] { text.font = .systemFont(ofSize: size) }
        for text in [selection, volume] { text.font = .monospacedDigitSystemFont(ofSize: size - 1, weight: .regular) }
        cache.font = .monospacedDigitSystemFont(ofSize: size - 1, weight: .regular)
        top.needsLayout = true
        bottom.needsLayout = true
    }

    private var originalHeading: (name: String, detail: String)?
    private var chapterOffset: CGFloat = 0

    func previewChapter(_ name: String?, detail: String, reveal: CGFloat, direction: Int) {
        guard reveal > 0, let name else {
            guard let old = originalHeading else { return }
            originalHeading = nil
            title.stringValue = old.name
            counts.stringValue = old.detail
            chapterOffset = 0
            title.alphaValue = 1
            counts.alphaValue = 1
            top.needsLayout = true
            return
        }
        let old = originalHeading ?? (name: title.stringValue, detail: counts.stringValue)
        originalHeading = old
        let next = reveal > 0.5
        let label = next ? name : old.name
        let line = next ? detail : old.detail
        if title.stringValue != label { title.stringValue = label }
        if counts.stringValue != line { counts.stringValue = line }
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let opacity = reduced ? 1 : 1 - 0.55 * sin(reveal * .pi)
        title.alphaValue = opacity
        counts.alphaValue = opacity
        chapterOffset = reduced ? 0 : (next ? 1 - reveal : -reveal) * CGFloat(direction) * 14
        top.needsLayout = true
    }

    func apply(snapshot: [String: Any]) {
        let nextGeneration = snapshot["gen"] as? Int ?? generation
        guard nextGeneration >= generation else { return }
        previewChapter(nil, detail: "", reveal: 0, direction: 0)
        if nextGeneration != generation && snapshot["retain"] as? Bool != true { stats.removeAll() }
        generation = nextGeneration
        let nextPlace = snapshot["place"] as? Int ?? place
        if nextPlace != place { atPhotos = false; folded = false }
        place = nextPlace
        let isCollection = (snapshot["surface"] as? String ?? "folder") != "folder"
        if collection != isCollection {
            collection = isCollection
            icon.image = NSImage(systemSymbolName: collection ? "photo.on.rectangle.angled" : "folder",
                                 accessibilityDescription: nil)
        }
        total = snapshot["total"] as? Int ?? 0
        folders = snapshot["folders"] as? Int ?? 0
        folded = folders < total && (snapshot["folded"] as? Bool ?? folded)
        title.stringValue = snapshot["title"] as? String ?? ""
        title.toolTip = title.stringValue
        let photos = total - folders
        counts.stringValue = [
            folders > 0 ? "\(folders) " + (folders == 1 ? "folder" : "folders") : "",
            photos > 0 ? "\(photos) " + (photos == 1 ? "photo" : "photos") : ""
        ].filter { !$0.isEmpty }.joined(separator: " · ")
        if collection {
            let noun = snapshot["sourceNoun"] as? String ?? "item"
            counts.stringValue = "\(total) " + noun + (total == 1 ? "" : "s")
        }
        let listingPhase = snapshot["phase"] as? String ?? ""
        phase.stringValue = snapshot["failureReason"] as? String
            ?? (snapshot["waiting"] as? Bool == true ? "Loading…" :
                (["ready", "stamped", "complete"].contains(listingPhase.lowercased()) ? "" : listingPhase))
        volume.stringValue = snapshot["volume"] as? String ?? ""
        stats["selectedCount"] = snapshot["selectedCount"] as? Int ?? 0
        if let keys = snapshot["sortKeys"] as? [String], keys != sortKeys {
            sortKeys = keys
            sort.segmentCount = keys.count
        }
        appearance(snapshot)
        updateStatus()
    }

    func appearance(_ state: [String: Any]) {
        if let sizes = state["sizes"] as? [String: Any], !photoSize.trackingMouse,
           let photo = sizes["photo"] as? Int {
            photoSize.integerValue = photo
        }
        if let options = state["options"] as? [String: Any] {
            style.selectedSegment = options["style"] as? String == "square" ? 1 : 0
            refreshMetadataButton()
            if let names = options["names"] as? String {
                if names != "off" { enabledNames = names }
                captions.state = names == "off" ? .off : .on
            }
        }
        if let enabled = state["favorite"] as? Bool {
            favorite.title = enabled ? "★" : "☆"
            favorite.contentTintColor = enabled ? NSColor(srgbRed: 231/255, green: 185/255, blue: 102/255, alpha: 1) : Self.muted
            favorite.setAccessibilityLabel(enabled ? "Remove folder from Favorites" : "Favorite folder")
        }
        if let enabled = state["inspector"] as? Bool { inspector.state = enabled ? .on : .off }
        if let sort = state["sort"] as? String { selectedSort = sort }
        if let direction = state["ascending"] as? Bool { ascending = direction }
        let selectedIndex = sortKeys.firstIndex(of: selectedSort) ?? -1
        if sort.selectedSegment != selectedIndex { sort.selectedSegment = selectedIndex }
        let direction = ascending ? "Ascending" : "Descending"
        sort.setAccessibilityValue(selectedIndex >= 0 ? selectedSort.capitalized + ", " + direction : "")
        for (index, key) in sortKeys.enumerated() {
            let help = index == selectedIndex ? ", " + direction + " · Click to reverse" : ""
            sort.setToolTip(key.capitalized + help + " (⌥" + String(index+1) + ")", forSegment: index)
            let label = key.capitalized + (key == selectedSort ? (ascending ? " ↑" : " ↓") : "")
            if sort.label(forSegment: index) != label { sort.setLabel(label, forSegment: index) }
        }
        top.needsLayout = true
    }

    func status(_ update: [String: Any]) {
        if let gen = update["gen"] as? Int, gen != generation { return }
        if let value = update["volume"] as? String { volume.stringValue = value }
        if let value = update["atPhotos"] as? Bool { atPhotos = value }
        if let value = update["folded"] as? Bool { folded = value }
        let values = update["stats"] as? [String: Any] ?? update
        for (key, value) in values where !["gen", "volume", "atPhotos", "folded"].contains(key) {
            stats[key] = value
        }
        updateStatus()
    }

    private func updateStatus() {
        let selected = stats["selectedCount"] as? Int ?? 0
        var text = selected > 0 ? "\(selected) of \(total) selected" : "\(total) " + (total == 1 ? "item" : "items")
        if let pending = stats["pendingCovers"] as? Int, pending > 0 {
            text += "  ·  Loading \(pending) " + (pending == 1 ? "cover" : "covers")
        }
        if selection.stringValue != text {
            selection.stringValue = text
            selection.toolTip = text
            bottom.needsLayout = true
        }
        volume.toolTip = volume.stringValue.isEmpty ? nil : volume.stringValue
        let cached = stats["cached"] as? Int ?? 0
        let cacheTitle = cached > 0 ? "Cache \(cached) · \(stats["jpegKB"] as? Int ?? 0) KB" : ""
        if cache.title != cacheTitle { cache.title = cacheTitle; bottom.needsLayout = true }
        let jumpTitle = atPhotos ? "To folders ↑" : "To photos ↓  \(total - folders)"
        if jump.title != jumpTitle { jump.title = jumpTitle; top.needsLayout = true }
        if showStats {
            details.stringValue = stats.keys.sorted().map { "\($0) \(stats[$0] ?? "")" }.joined(separator: "  ·  ")
        }
        bottom.needsLayout = true
        top.needsLayout = true
    }

    private func emit(_ op: String, _ fields: [String: Any] = [:]) {
        guard generation >= 0 else { return }
        var message = fields
        message["op"] = op
        message["gen"] = generation
        message["place"] = place
        send?(message)
    }

    @objc private func performChromeAction(_ sender: NSControl) {
        switch sender {
        case siblings: showSiblings?(siblings)
        case favorite: emit("favorite")
        case inspector: emit("inspector")
        case sort:
            if sortKeys.indices.contains(sort.selectedSegment) {
                emit("sort", ["key": sortKeys[sort.selectedSegment]])
            }
        case style: emit("gridOption", ["field": "style", "value": style.selectedSegment == 1 ? "square" : "aspect"])
        case metadata:
            let menu = NSMenu()
            for mode in GridMetadataMode.allCases {
                let item = menu.addItem(withTitle: mode.title, action: #selector(selectMetadata(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = mode.rawValue
                item.state = mode == GridMetadataMode.read() ? .on : .off
            }
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: "Square Photos on Hover"))
            let selected = SquareHoverMode.read()
            for mode in SquareHoverMode.allCases {
                let item = menu.addItem(withTitle: mode.title, action: #selector(selectSquareHover(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = mode.rawValue
                item.state = mode == selected ? .on : .off
            }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: metadata.bounds.maxY + 3), in: metadata)
        case captions:
            emit("gridOption", ["field": "names", "value": captions.state == .on ? enabledNames : "off"])
        case fold:
            folded.toggle()
            top.needsLayout = true
            emit("folderSection", ["folded": folded])
        case jump: emit("sceneJump")
        case cache:
            showStats.toggle()
            cache.contentTintColor = showStats ? Self.accent : Self.muted
            updateStatus()
        default: break
        }
    }

    @objc private func setNames(_ sender: NSMenuItem) {
        guard let names = sender.representedObject as? String else { return }
        emit("gridOption", ["field": "names", "value": names])
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let host = gridHost else { return }
        menu.removeAllItems()
        menu.addItem(.sectionHeader(title: "File Names"))
        for (key, label) in [("auto", "Automatic"), ("below", "Below Picture"), ("photo", "On Picture"), ("off", "Hide Names")] {
            let item = menu.addItem(withTitle: label, action: #selector(setNames(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = key
            item.state = (captions.state == .on ? enabledNames : "off") == key ? .on : .off
        }
        menu.addItem(withTitle: "Text Size", action: nil, keyEquivalent: "").submenu = GridTextMenu.shared.make()
        menu.addItem(.separator())
        func add(_ label: String, value: Any, selected: Bool) {
            let item = menu.addItem(withTitle: label, action: #selector(changePresentation(_:)), keyEquivalent: "")
            item.target = self
            item.state = selected ? .on : .off
            item.representedObject = value
        }
        menu.addItem(.sectionHeader(title: "Folder Previews"))
        for mode in [MediaPresentation.posters, .cover, .sheets, .strips] {
            add(mode.rawValue, value: mode, selected: mode == host.folderMode)
        }
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "Grid Density"))
        for d in GridDensity.allCases { add(d.rawValue, value: d, selected: host.density == d) }
        menu.addItem(.separator())
        add("Details on Hover Only", value: !host.minimalGrid, selected: host.minimalGrid)
        menu.addItem(.sectionHeader(title: "Metadata"))
        for mode in GridMetadataMode.allCases {
            let item = menu.addItem(withTitle: mode.title, action: #selector(selectMetadata(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = mode == GridMetadataMode.read() ? .on : .off
        }
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "Square Photos on Hover"))
        let selected = SquareHoverMode.read()
        for mode in SquareHoverMode.allCases {
            let item = menu.addItem(withTitle: mode.title, action: #selector(selectSquareHover(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = mode == selected ? .on : .off
        }
    }

    @objc private func changePresentation(_ item: NSMenuItem) {
        guard let host = gridHost else { return }
        switch item.representedObject {
        case let density as GridDensity:
            host.density = density
            UserDefaults.standard.set(density.rawValue, forKey: "folderGridDensity")
        case let mode as MediaPresentation:
            host.folderMode = mode
            UserDefaults.standard.set(mode.rawValue, forKey: "folderGridMode")
        case let minimal as Bool: host.minimalGrid = minimal
        default: return
        }
        top.needsLayout = true
        host.syncGridTools()
        gridChanged?()
    }

    private func refreshMetadataButton() {
        let mode = GridMetadataMode.read()
        let symbol = mode == .hover ? "cursorarrow.rays" : mode == .always ? "info.circle.fill" : "info.circle"
        metadata.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
        metadata.contentTintColor = mode == .hidden ? .secondaryLabelColor : .controlAccentColor
        metadata.toolTip = mode.title + " · Square Photos on Hover"
        metadata.setAccessibilityLabel("Metadata and Square Photos on Hover")
        metadata.setAccessibilityValue(mode.title)
    }

    @objc private func selectSquareHover(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let mode = SquareHoverMode(rawValue: raw) else { return }
        mode.save()
        NotificationCenter.default.post(name: GridMetadataMode.changed, object: nil)
    }

    @objc private func selectMetadata(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let mode = GridMetadataMode(rawValue: raw) else { return }
        mode.save()
        NotificationCenter.default.post(name: GridMetadataMode.changed, object: nil)
    }

    @objc private func resize(_ sender: SizeSlider) {
        if sender.trackingMouse {
            liveSize?(CGFloat(photoSize.integerValue), 195, true)
        } else {
            commitSize()
        }
    }

    private func commitSize() {
        emit("size", ["surface": "grid", "value": photoSize.integerValue,
                      "linked": true, "folder": 195])
    }

    private func padding(_ width: CGFloat) -> CGFloat { min(40, max(16, width * 0.025)) }

    private func layoutHeader() {
        let width = top.bounds.width
        guard width > 0 else { return }
        let pad = min(padding(width), width / 2)
        let right = width - pad
        let available = max(0, right - pad)
        let rowHeight: CGFloat = 30
        let native = gridHost?.fileToolbar != nil
        for control in [style as NSView, photoSize, metadata, captions] { control.isHidden = native }
        let controlGap: CGFloat = 8
        let smallGap: CGFloat = 3

        for button in [siblings, favorite, inspector] { button.isHidden = collection }
        counts.isHidden = counts.stringValue.isEmpty
        sort.isHidden = native || sortKeys.isEmpty
        phase.isHidden = phase.stringValue.isEmpty
        let countWidth = counts.isHidden ? 0 : ceil(counts.intrinsicContentSize.width) + 8

        title.isHidden = native
        var y: CGFloat
        if native, let tools = gridHost?.gridTools {
            icon.isHidden = true
            inspector.isHidden = true
            let end = tools.arrange(in: top, from: pad, to: right, top: 0)
            var x = end.x
            y = end.y
            func place(_ view: NSView, width: CGFloat, height: CGFloat, gap: CGFloat = 8) {
                if view.superview !== top { top.addSubview(view) }
                if x > pad && x + width > right {
                    x = pad
                    y += 44
                }
                view.frame = NSRect(x: x, y: y + floor((36-height)/2), width: width, height: height)
                x += width + gap
            }
            if !collection {
                if x + 72 > right { x = pad; y += 44 }
                place(siblings, width: 34, height: 34, gap: 4)
                place(favorite, width: 34, height: 34)
            }
            counts.isHidden = countWidth == 0 || x + countWidth > right
            if !counts.isHidden { place(counts, width: countWidth, height: 17) }
            y += 52
        } else {
            // Keep the real controls mounted. Reflow by groups so the active gesture or
            // key view never has to move to a different control when the window resizes.
            let sortWidth = CGFloat(sortKeys.count) * 62
            let styleWidth: CGFloat = 114
            let sliderWidth = min(132, max(76, width * 0.11))
            let toggles = [(metadata, CGFloat(30)), (captions, CGFloat(30))]
                + (collection ? [] : [(inspector, CGFloat(30))])
            var groups: [[(NSView, CGFloat)]] = []
            if !sort.isHidden { groups.append([(sort, sortWidth)]) }
            groups.append([(style, styleWidth)])
            groups.append(toggles.map { ($0.0 as NSView, $0.1) })
            groups.append([(photoSize, sliderWidth)])

            func groupWidth(_ group: [(NSView, CGFloat)]) -> CGFloat {
                group.reduce(0) { $0 + $1.1 } + CGFloat(max(0, group.count - 1)) * smallGap
            }
            let controlsWidth = groups.reduce(0) { $0 + groupWidth($1) }
                + CGFloat(max(0, groups.count - 1)) * controlGap
            let iconSize: CGFloat = 44
            let iconBlock = iconSize + 10
            let actionWidth = min(28, floor(available / 4))
            let folderActions: CGFloat = collection ? 0 : 2 * actionWidth + 6
            let identityMinimum = iconBlock + max(112, countWidth) + folderActions
            let paired = available >= identityMinimum + controlsWidth + 14
            let mainHeight: CGFloat = paired ? 88 : 74
            let identityRight = paired ? right - controlsWidth - 14 : right

            // Folder identity is a fixed-height two-line block. The name can truncate
            // independently, leaving room for the count and folder navigation.
            let identityRoom = max(0, identityRight - pad)
            icon.isHidden = identityRoom < iconBlock + folderActions + max(72, countWidth)
            let titleLeft = pad + (icon.isHidden ? 0 : iconBlock)
            let titleEnd = max(titleLeft, identityRight - folderActions)
            let titleWidth = max(0, titleEnd - titleLeft)
            if !icon.isHidden {
                icon.frame = NSRect(x: pad, y: (mainHeight - iconSize) / 2, width: iconSize, height: iconSize)
            }
            title.frame = NSRect(x: titleLeft, y: (mainHeight - 52) / 2 + chapterOffset,
                                 width: titleWidth, height: 34)
            counts.frame = NSRect(x: titleLeft, y: title.frame.maxY + 1,
                                  width: min(titleWidth, countWidth), height: 17)

            if !collection {
                let favoriteX = min(max(titleLeft, titleLeft + ceil(title.intrinsicContentSize.width) + 6),
                                    titleEnd + 2)
                let actionX = max(pad, min(favoriteX, identityRight - folderActions))
                siblings.frame = NSRect(x: actionX, y: title.frame.minY + 2, width: actionWidth, height: rowHeight)
                favorite.frame = siblings.frame.offsetBy(dx: actionWidth + 3, dy: 0)
                title.frame.size.width = max(0, min(titleWidth, actionX - titleLeft - 2))
            }

            var x = paired ? right - controlsWidth : pad
            y = paired ? (mainHeight - rowHeight) / 2 : mainHeight
            for group in groups {
                let desired = groupWidth(group)
                if x > pad && x + desired > right {
                    x = pad
                    y += rowHeight + 6
                }
                for (view, ideal) in group {
                    let w = min(ideal, available)
                    if x > pad && x + w > right {
                        x = pad
                        y += rowHeight + 6
                    }
                    view.frame = NSRect(x: x, y: y, width: w, height: rowHeight)
                    x += w + smallGap
                }
                x += controlGap - smallGap
            }
            y = paired ? mainHeight : y + rowHeight + 10
        }

        if !phase.isHidden {
            phase.frame = NSRect(x: pad, y: y + 2, width: available, height: 17)
            y += 24
        }
        line.frame = NSRect(x: 0, y: y - 1, width: width, height: 1)

        fold.isHidden = collection || folders == 0
        fold.isEnabled = total > folders
        jump.isHidden = fold.isHidden || folded || !fold.isEnabled
        folderLine.isHidden = fold.isHidden
        if !fold.isHidden {
            let foldTitle = (folded ? "▸" : "▾") + "  Folders  \(folders)"
            if fold.title != foldTitle { fold.title = foldTitle }
            let foldWidth = min(available, max(106, ceil(fold.intrinsicContentSize.width)))
            fold.frame = NSRect(x: pad, y: y + 5, width: foldWidth, height: rowHeight)
            if !jump.isHidden {
                let jumpWidth = min(available, max(110, ceil(jump.intrinsicContentSize.width)))
                let separateRow = foldWidth + jumpWidth + controlGap > available
                jump.frame = NSRect(x: right - jumpWidth, y: y + 5 + (separateRow ? rowHeight : 0),
                                    width: jumpWidth, height: rowHeight)
                if separateRow { y += rowHeight }
            }
            y += 40
            folderLine.frame = NSRect(x: pad, y: y - 1, width: available, height: 1)
        }
        details.isHidden = !showStats
        if showStats {
            details.frame = NSRect(x: pad, y: y + 4, width: available, height: 18)
            y += 26
        }
        if headerHeight != y {
            headerHeight = y
            DispatchQueue.main.async { [weak self] in self?.onHeightChange?() }
        }
    }

    private func layoutFooter() {
        let width = bottom.bounds.width
        let pad = min(padding(width), width / 2)
        footerLine.frame = NSRect(x: 0, y: 0, width: width, height: 1)
        let available = max(0, width - 2 * pad)
        let gap: CGFloat = 12

        // NSTextField uses a text inset even for plain, borderless labels.
        // Leave room for it and round up fractional glyph widths.
        func labelWidth(_ label: NSTextField) -> CGFloat {
            label.stringValue.isEmpty ? 0 : ceil(label.intrinsicContentSize.width) + 8
        }

        // Selection is primary, with disk availability reserved at the right.
        // The optional diagnostics control only appears when space permits.
        let first = min(labelWidth(selection), available)
        selection.frame = NSRect(x: pad, y: 5, width: first, height: 18)
        let remaining = max(0, available - first - gap)
        let volumeWidth = min(labelWidth(volume), remaining)
        volume.isHidden = volumeWidth == 0
        volume.frame = NSRect(x: width - pad - volumeWidth, y: 5, width: volumeWidth, height: 18)
        let cacheWidth = cache.title.isEmpty ? 0 : ceil(cache.intrinsicContentSize.width) + 8
        let cacheAvailable = max(0, remaining - volumeWidth - (volume.isHidden ? 0 : gap))
        cache.isHidden = cacheWidth == 0 || cacheWidth > cacheAvailable
        cache.frame = NSRect(x: pad + first + gap, y: 3, width: cache.isHidden ? 0 : cacheWidth, height: 22)
    }
}
