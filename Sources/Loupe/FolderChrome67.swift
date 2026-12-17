import AppKit

/// Controls and status for the native local-folder surface.
@MainActor
final class FolderChrome67: NSObject {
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

    private let title = NSTextField(labelWithString: "")
    private let counts = NSTextField(labelWithString: "")
    private let phase = NSTextField(labelWithString: "")
    private let selection = NSTextField(labelWithString: "")
    private let volume = NSTextField(labelWithString: "")
    private let details = NSTextField(labelWithString: "")
    private let folderLabel = NSTextField(labelWithString: "Folders")
    private let previousFolder = NSButton(title: "‹", target: nil, action: nil)
    private let nextFolder = NSButton(title: "›", target: nil, action: nil)
    private let favorite = NSButton(title: "☆", target: nil, action: nil)
    private let inspector = NSButton(title: "Inspector", target: nil, action: nil)
    private let link = NSButton(checkboxWithTitle: "Link sizes", target: nil, action: nil)
    private let metadata = NSButton(checkboxWithTitle: "Metadata", target: nil, action: nil)
    private let captions = NSButton(checkboxWithTitle: "Captions", target: nil, action: nil)
    private let fold = NSButton(title: "Folders", target: nil, action: nil)
    private let jump = NSButton(title: "", target: nil, action: nil)
    private let cache = NSButton(title: "", target: nil, action: nil)
    private let style = NSSegmentedControl(labels: ["Fit", "Square"], trackingMode: .selectOne,
                                           target: nil, action: nil)
    private let sort = NSSegmentedControl(labels: ["Name", "Date", "Size"], trackingMode: .momentary,
                                          target: nil, action: nil)
    private let photoSize = SizeSlider(value: 177, minValue: 60, maxValue: 480, target: nil, action: nil)
    private let folderSize = SizeSlider(value: 195, minValue: 110, maxValue: 310, target: nil, action: nil)
    private let line = NSView()
    private let folderLine = NSView()
    private let footerLine = NSView()
    private var generation = -1
    private var place = -1
    private var total = 0
    private var folders = 0
    private var folded = false
    private var atPhotos = false
    private var hasFolderSize = false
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
        for label in [counts, phase, selection, volume, details, folderLabel] {
            label.font = .systemFont(ofSize: 12)
            label.textColor = Self.muted
            label.lineBreakMode = .byTruncatingTail
        }
        for label in [selection, volume] { label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular) }
        details.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        volume.toolTip = "Last available disk statistics"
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
        for button in [link, metadata, captions] {
            button.target = self
            button.action = #selector(performChromeAction(_:))
            button.state = .on
        }
        for control in [sort, style] {
            control.segmentStyle = .rounded
            control.target = self
            control.action = #selector(performChromeAction(_:))
        }
        style.selectedSegment = 0
        photoSize.setAccessibilityLabel("Thumbnail size")
        folderSize.setAccessibilityLabel("Folder size")
        for slider in [photoSize, folderSize] {
            slider.isContinuous = true
            slider.target = self
            slider.action = #selector(resize(_:))
            slider.finishedTracking = { [weak self] in self?.commitSize() }
        }
        for view: NSView in [previousFolder, nextFolder, title, favorite, counts, sort, photoSize, inspector, style, link,
                              folderLabel, folderSize, metadata, captions, phase, line, fold, jump, folderLine, details] {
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
        if let sizes = state["sizes"] as? [String: Any], !photoSize.trackingMouse, !folderSize.trackingMouse {
            if let photo = sizes["photo"] as? Int { photoSize.integerValue = photo }
            if let linked = sizes["linked"] as? Bool { link.state = linked ? .on : .off }
            if let folder = sizes["folder"] as? Int {
                hasFolderSize = folder > 0
                folderSize.integerValue = hasFolderSize ? folder : 195
            }
        }
        if let options = state["options"] as? [String: Any] {
            style.selectedSegment = options["style"] as? String == "square" ? 1 : 0
            if let enabled = options["metadata"] as? Bool { metadata.state = enabled ? .on : .off }
            if let names = options["names"] as? String {
                if names != "off" { enabledNames = names }
                captions.state = names == "off" ? .off : .on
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
        if selection.stringValue != text { selection.stringValue = text; bottom.needsLayout = true }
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
        case metadata: emit("gridOption", ["field": "metadata", "value": metadata.state == .on ? "true" : "false"])
        case captions: emit("gridOption", ["field": "names", "value": captions.state == .on ? enabledNames : "off"])
        case link:
            if link.state == .off && !hasFolderSize {
                folderSize.integerValue = min(310, max(110, photoSize.integerValue))
                hasFolderSize = true
            }
            top.needsLayout = true
            commitSize()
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
        if sender === folderSize { hasFolderSize = true }
        if sender.trackingMouse {
            liveSize?(CGFloat(photoSize.integerValue), CGFloat(folderSize.integerValue), link.state == .on)
        } else {
            commitSize()
        }
    }

    private func commitSize() {
        emit("size", ["surface": "grid", "value": photoSize.integerValue,
                      "linked": link.state == .on, "folder": hasFolderSize ? folderSize.integerValue : 0])
    }

    private func padding(_ width: CGFloat) -> CGFloat { min(40, max(16, width * 0.025)) }

    private func layoutHeader() {
        let width = top.bounds.width
        guard width > 0 else { return }
        let pad = padding(width)
        let right = width - pad
        var x = pad
        var y: CGFloat = 14
        func add(_ view: NSView, width: CGFloat? = nil, gap: CGFloat = 8) {
            let idealWidth = ceil(width ?? view.intrinsicContentSize.width)
            let w = max(0, min(idealWidth, right - pad))
            if x > pad && x + w > right { x = pad; y += 30 }
            let height = min(26, max(16, view.intrinsicContentSize.height))
            view.frame = NSRect(x: x, y: y + (26 - height) / 2, width: w, height: height)
            x += w + gap
        }

        add(previousFolder, width: 28, gap: 2)
        add(nextFolder, width: 28)
        let titleWidth = min(title.intrinsicContentSize.width, max(85, (right - pad) * 0.36))
        add(title, width: titleWidth)
        add(favorite, width: 25)
        counts.isHidden = counts.stringValue.isEmpty
        if !counts.isHidden { add(counts) }
        sort.isHidden = sortKeys.isEmpty
        if !sort.isHidden { add(sort, width: CGFloat(sortKeys.count) * 62) }
        let sliderWidth = min(142, max(72, width * 0.16))
        let trailingWidth = sliderWidth + 8 + max(72, inspector.intrinsicContentSize.width)
        if x + trailingWidth <= right { x = max(x, right - trailingWidth) }
        add(photoSize, width: sliderWidth)
        add(inspector, width: max(72, inspector.intrinsicContentSize.width))

        x = pad
        y += 33
        add(style, width: 114)
        add(link)
        let linked = link.state == .on
        folderLabel.isHidden = linked
        folderSize.isHidden = linked
        if !linked {
            if x + folderLabel.intrinsicContentSize.width + 82 > right { x = pad; y += 30 }
            add(folderLabel)
            add(folderSize, width: 74)
        }
        add(metadata)
        add(captions)
        phase.isHidden = phase.stringValue.isEmpty
        if !phase.isHidden { add(phase) }

        y += 35
        line.frame = NSRect(x: 0, y: y - 1, width: width, height: 1)
        fold.isHidden = folders == 0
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
        let pad = padding(width)
        footerLine.frame = NSRect(x: 0, y: 0, width: width, height: 1)
        let available = max(0, width - 2 * pad)
        let first = min(selection.intrinsicContentSize.width, available)
        selection.frame = NSRect(x: pad, y: 5, width: first, height: 18)
        let remaining = max(0, available - first - 14)
        let cacheWidth = min(cache.intrinsicContentSize.width, remaining)
        cache.isHidden = cache.title.isEmpty
        cache.frame = NSRect(x: pad + first + 14, y: 3, width: cacheWidth, height: 22)
        let volumeWidth = min(volume.intrinsicContentSize.width, max(0, remaining - (cache.isHidden ? 0 : cacheWidth + 14)))
        volume.frame = NSRect(x: width - pad - volumeWidth, y: 5, width: volumeWidth, height: 18)
    }
}
