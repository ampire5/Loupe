import AppKit

/// Controls and status for the native local-folder surface.
@MainActor
final class FolderChrome67: NSObject {
    static func isHeader(_ view: NSView) -> Bool { (view as? Bar)?.doubleClick != nil }

    private final class Bar: NSView {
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
    private(set) var headerHeight: CGFloat = 82
    let footerHeight: CGFloat = 28
    var send: (([String: Any]) -> Void)?
    var liveSize: ((CGFloat, CGFloat, Bool) -> Void)?
    var onHeightChange: (() -> Void)?

    private static let muted = NSColor(srgbRed: 166/255, green: 174/255, blue: 188/255, alpha: 1)
    private static let accent = NSColor(srgbRed: 167/255, green: 210/255, blue: 1, alpha: 1)

    private var collection = false
    private let title = NSTextField(labelWithString: "")
    private let counts = NSTextField(labelWithString: "")
    private let phase = NSTextField(labelWithString: "")
    private let selection = NSTextField(labelWithString: "")
    private let volume = NSTextField(labelWithString: "")
    private let details = NSTextField(labelWithString: "")
    private let previousFolder = NSButton(title: "‹", target: nil, action: nil)
    private let nextFolder = NSButton(title: "›", target: nil, action: nil)
    private let favorite = NSButton(title: "☆", target: nil, action: nil)
    private let inspector = NSButton(title: "Inspector", target: nil, action: nil)
    private let metadata = NSButton(title: "", target: nil, action: nil)
    private let captions = NSButton(title: "", target: nil, action: nil)
    private let fold = NSButton(title: "Folders", target: nil, action: nil)
    private let jump = NSButton(title: "", target: nil, action: nil)
    private let cache = NSButton(title: "", target: nil, action: nil)
    private let style = NSSegmentedControl(labels: ["Fit", "Square"], trackingMode: .selectOne,
                                           target: nil, action: nil)
    private let sort = NSSegmentedControl(labels: ["Name", "Date", "Size"], trackingMode: .momentary,
                                          target: nil, action: nil)
    private let photoSize = SizeSlider(value: 177, minValue: 60, maxValue: 480, target: nil, action: nil)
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
        let background = NSColor(srgbRed: 20/255, green: 21/255, blue: 25/255, alpha: 1)
        for bar in [top, bottom] {
            bar.appearance = NSAppearance(named: .darkAqua)
            bar.wantsLayer = true
            bar.layer?.backgroundColor = background.cgColor
        }
        for divider in [line, folderLine, footerLine] {
            divider.wantsLayer = true
            divider.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.1).cgColor
        }
        title.font = .systemFont(ofSize: 19, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        for label in [counts, phase, selection, volume, details] {
            label.font = .systemFont(ofSize: 12)
            label.textColor = Self.muted
            label.lineBreakMode = .byTruncatingTail
        }
        for label in [selection, volume] { label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular) }
        details.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        volume.toolTip = "Last available disk statistics"
        volume.alignment = .right
        cache.toolTip = "JPEG thumbnails in this window. Show diagnostics"
        cache.setAccessibilityLabel("Thumbnail cache diagnostics")
        favorite.setAccessibilityLabel("Favorite folder")
        for (button, label) in [(previousFolder, "Previous folder"), (nextFolder, "Next folder")] {
            button.toolTip = label
            button.setAccessibilityLabel(label)
            button.font = .systemFont(ofSize: 18, weight: .medium)
        }
        for button in [previousFolder, nextFolder, favorite, inspector, fold, jump, cache] {
            button.bezelStyle = .recessed
            button.isBordered = false
            button.target = self
            button.action = #selector(performChromeAction(_:))
        }
        cache.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        cache.contentTintColor = Self.muted
        jump.contentTintColor = Self.accent
        fold.font = .systemFont(ofSize: 13, weight: .semibold)
        for (button, symbol, label) in [(metadata, "info.circle", "Show metadata"),
                                        (captions, "text.below.photo", "Show captions"),
                                        (inspector, "sidebar.trailing", "Inspector")] {
            button.title = ""
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleProportionallyDown
            button.toolTip = label
            button.setAccessibilityLabel(label)
            button.setButtonType(button === inspector ? .momentaryPushIn : .pushOnPushOff)
            button.bezelStyle = .recessed
            button.isBordered = false
            button.target = self
            button.action = #selector(performChromeAction(_:))
            if button !== inspector {
                button.state = .on
                button.contentTintColor = Self.accent
            }
        }
        for control in [sort, style] {
            control.segmentStyle = .rounded
            control.target = self
            control.action = #selector(performChromeAction(_:))
        }
        style.selectedSegment = 0
        photoSize.setAccessibilityLabel("Thumbnail size")
        photoSize.toolTip = "Thumbnail size"
        photoSize.isContinuous = true
        photoSize.target = self
        photoSize.action = #selector(resize(_:))
        photoSize.finishedTracking = { [weak self] in self?.commitSize() }
        for view: NSView in [previousFolder, nextFolder, title, favorite, counts, sort, photoSize, inspector, style,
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

    func apply(snapshot: [String: Any]) {
        let nextGeneration = snapshot["gen"] as? Int ?? generation
        guard nextGeneration >= generation else { return }
        if nextGeneration != generation && snapshot["retain"] as? Bool != true { stats.removeAll() }
        generation = nextGeneration
        let nextPlace = snapshot["place"] as? Int ?? place
        if nextPlace != place { atPhotos = false; folded = false }
        place = nextPlace
        collection = (snapshot["surface"] as? String ?? "folder") != "folder"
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
            if let enabled = options["metadata"] as? Bool {
                metadata.state = enabled ? .on : .off
                metadata.contentTintColor = enabled ? Self.accent : Self.muted
            }
            if let names = options["names"] as? String {
                if names != "off" { enabledNames = names }
                captions.state = names == "off" ? .off : .on
                captions.contentTintColor = names == "off" ? Self.muted : Self.accent
            }
        }
        if let enabled = state["favorite"] as? Bool {
            favorite.title = enabled ? "★" : "☆"
            favorite.contentTintColor = enabled ? Self.accent : .labelColor
            favorite.setAccessibilityLabel(enabled ? "Remove folder from Favorites" : "Favorite folder")
        }
        if let enabled = state["inspector"] as? Bool { inspector.contentTintColor = enabled ? Self.accent : .labelColor }
        if let sort = state["sort"] as? String { selectedSort = sort }
        if let direction = state["ascending"] as? Bool { ascending = direction }
        for (index, key) in sortKeys.enumerated() {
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
        let text = selected > 0 ? "\(selected) of \(total) selected" : "\(total) " + (total == 1 ? "item" : "items")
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
        case previousFolder: emit("neighbor56", ["step": -1])
        case nextFolder: emit("neighbor56", ["step": 1])
        case favorite: emit("favorite")
        case inspector: emit("inspector")
        case sort:
            if sortKeys.indices.contains(sort.selectedSegment) {
                emit("sort", ["key": sortKeys[sort.selectedSegment]])
            }
        case style: emit("gridOption", ["field": "style", "value": style.selectedSegment == 1 ? "square" : "aspect"])
        case metadata:
            metadata.contentTintColor = metadata.state == .on ? Self.accent : Self.muted
            emit("gridOption", ["field": "metadata", "value": metadata.state == .on ? "true" : "false"])
        case captions:
            captions.contentTintColor = captions.state == .on ? Self.accent : Self.muted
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
        let available = right - pad
        var x = pad
        var y: CGFloat = 14
        func add(_ view: NSView, width: CGFloat? = nil, gap: CGFloat = 8) {
            let idealWidth = ceil(width ?? view.intrinsicContentSize.width)
            let w = max(0, min(idealWidth, available))
            if x > pad && x + w > right { x = pad; y += 30 }
            let height = min(26, max(16, view.intrinsicContentSize.height))
            view.frame = NSRect(x: x, y: y + (26 - height) / 2, width: w, height: height)
            x += w + gap
        }

        for button in [previousFolder, nextFolder, favorite, inspector] { button.isHidden = collection }
        if !collection {
            add(previousFolder, width: 28, gap: 2)
            add(nextFolder, width: 28)
        }
        counts.isHidden = counts.stringValue.isEmpty
        let countsWidth = counts.isHidden ? 0 : ceil(counts.intrinsicContentSize.width) + 8
        let titleWidth = min(ceil(title.intrinsicContentSize.width) + 8,
                             max(0, right - x - 33 - (counts.isHidden ? 0 : countsWidth + 8)))
        if titleWidth >= 56 {
            add(title, width: titleWidth)
            if !collection { add(favorite, width: 25) }
            if !counts.isHidden { add(counts, width: countsWidth) }
        } else {
            // Keep the count and controls intact on very narrow windows.
            add(title, width: max(56, right - x - 33))
            if !collection { add(favorite, width: 25) }
            if !counts.isHidden { add(counts, width: countsWidth) }
        }

        x = pad
        y += 33
        sort.isHidden = sortKeys.isEmpty
        if !sort.isHidden { add(sort, width: CGFloat(sortKeys.count) * 62) }
        add(style, width: 114)
        add(metadata, width: 28, gap: 4)
        add(captions, width: 28, gap: 4)
        if !collection { add(inspector, width: 28) }
        let sliderWidth = min(142, max(72, width * 0.16))
        if x + sliderWidth <= right { x = max(x, right - sliderWidth) }
        add(photoSize, width: sliderWidth)
        phase.isHidden = phase.stringValue.isEmpty
        if !phase.isHidden { add(phase, width: ceil(phase.intrinsicContentSize.width) + 8) }

        y += 35
        line.frame = NSRect(x: 0, y: y - 1, width: width, height: 1)
        fold.isHidden = collection || folders == 0
        fold.isEnabled = total > folders
        jump.isHidden = fold.isHidden || folded || !fold.isEnabled
        folderLine.isHidden = fold.isHidden
        if !fold.isHidden {
            let foldTitle = (folded ? "▸" : "▾") + "  Folders  \(folders)"
            if fold.title != foldTitle { fold.title = foldTitle }
            x = pad
            y += 8
            add(fold, width: max(106, fold.intrinsicContentSize.width))
            if !jump.isHidden {
                let jumpWidth = max(110, jump.intrinsicContentSize.width)
                x = max(x, right - jumpWidth)
                add(jump, width: jumpWidth)
            }
            y += 34
            folderLine.frame = NSRect(x: 0, y: y - 1, width: width, height: 1)
        }
        details.isHidden = !showStats
        if showStats {
            details.frame = NSRect(x: pad, y: y + 4, width: max(0, right - pad), height: 18)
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
