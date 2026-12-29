import AppKit
import LoupeCore
import HomeScreenKit

/// Retained by the window. A small pool of buttons follows the visible rows,
/// including when the favorites list is much longer than the recent list.
@MainActor final class NativeStart69: NSView {
    private final class Canvas: NSView { override var isFlipped: Bool { true } }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    private let title = NSTextField(labelWithString: "New Tab")
    private let group = NSTextField(labelWithString: "")
    private let hint = NSTextField(wrappingLabelWithString: "")
    private let choose = NSButton(title: "Open Folder…", target: nil, action: nil)
    private let link = NSButton(title: "", target: nil, action: nil)
    private let slider = NSSlider(value: 150, minValue: 110, maxValue: 280, target: nil, action: nil)
    private let scroll = NSScrollView()
    private let canvas = Canvas()
    private let names = ["Continue", "Files", "Recent", "Favorites", "Tools", "Collections", "Sessions"]
    private let icons = ["plus.rectangle", "folder", "clock", "star", "square.grid.2x2", "rectangle.stack.person.crop", "rectangle.stack"]
    private var tabs = [NSButton]()
    private var entries = [RecentEntry]()
    private var places = [HomeSidebarRow]()
    private var favorites = [HomeSidebarRow]()
    private var cards = [Int: StartCard69]()
    private var spare = [StartCard69]()
    private var pictures = [Int: CGImage]()
    private var offsets = [Int: CGFloat]()
    struct State {
        var category = 0
        var offsets = [Int: CGFloat]()
        var selected: RecentEntry?
    }
    var state: State {
        var positions = offsets
        positions[categoryIndex] = scroll.contentView.bounds.minY
        return State(category: categoryIndex, offsets: positions,
                     selected: selected.flatMap { entries.indices.contains($0) ? entries[$0] : nil })
    }
    func restore(_ state: State) {
        categoryIndex = state.category
        offsets = state.offsets
        selected = state.selected.flatMap { entries.firstIndex(of: $0) }
        restoreOffset = true
        recycle()
        updateHeading()
        needsLayout = true
    }
    private var selected: Int?
    private var columns = 1
    private var rowHeight: CGFloat = 1
    private var cellWidth: CGFloat = 1
    private var layingOut = false
    private var restoreOffset = false
    private(set) var categoryIndex = 0
    var visibleCardCount: Int { cards.count }
    var pictureCount: Int { pictures.count }
    var action: ((String, Int, NSView) -> Void)?
    var search: ((Bool) -> Void)?
    var resized: ((Int) -> Void)?
    private var recent: Bool { categoryIndex == 0 || categoryIndex == 2 }
    private var count: Int {
        switch categoryIndex {
        case 0: min(12, entries.count)
        case 1: places.count
        case 2: entries.count
        case 3: favorites.count
        default: 2
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 0.078, green: 0.082, blue: 0.098, alpha: 1).cgColor
        title.font = .systemFont(ofSize: 23, weight: .semibold)
        group.font = .systemFont(ofSize: 16, weight: .semibold)
        hint.textColor = .secondaryLabelColor
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = canvas
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        for view in [title as NSView, group, choose, link, slider, scroll, hint] { addSubview(view) }
        slider.setAccessibilityLabel("Preview size")
        slider.target = self
        slider.action = #selector(resizeCards)
        slider.isContinuous = true
        slider.controlSize = .small
        choose.bezelStyle = .toolbar
        choose.image = NSImage(systemSymbolName: "folder.badge.plus", accessibilityDescription: nil)
        choose.imagePosition = .imageLeading
        choose.target = self
        choose.action = #selector(openFolder)
        link.isBordered = false
        link.contentTintColor = .controlAccentColor
        link.target = self
        link.action = #selector(openGroup)
        for (i, name) in names.enumerated() {
            let tab = NSButton(title: name, target: self, action: #selector(changeCategory(_:)))
            tab.tag = i
            tab.isBordered = true
            tab.bezelStyle = .rounded
            tab.controlSize = .large
            tab.setButtonType(.pushOnPushOff)
            tab.image = NSImage(systemSymbolName: icons[i], accessibilityDescription: nil)
            tab.imagePosition = .imageLeading
            tab.font = .systemFont(ofSize: 15, weight: .semibold)
            tab.setAccessibilityLabel(name)
            tabs.append(tab)
            addSubview(tab)
        }
        tabs = [0, 1, 2, 3, 6, 5, 4].map { tabs[$0] }
        updateHeading()
    }
    required init?(coder: NSCoder) { nil }

    func update(_ items: [RecentEntry], places: [HomeSidebarRow], favorites: [HomeSidebarRow], size: Int) {
        let changed = items != entries
        let rebuild = recent ? changed : (categoryIndex == 1 && self.places != places || categoryIndex == 3 && self.favorites != favorites)
        if changed { selected = nil; pictures.removeAll() }
        self.entries = items
        self.places = places
        self.favorites = favorites
        slider.integerValue = size
        if rebuild { recycle() }
        updateHeading()
        needsLayout = true
    }

    func put(_ image: CGImage, at slot: Int) {
        guard entries.indices.contains(slot / 3) else { return }
        pictures[slot] = image
        if recent { cards[slot / 3]?.setPictures(mosaic(slot / 3)) }
    }
    func hasPicture(_ slot: Int) -> Bool { pictures[slot] != nil }
    private func mosaic(_ i: Int) -> [CGImage] { (0..<3).compactMap { pictures[i * 3 + $0] } }

    private var appliedZen = Settings.shared.config.zenMode
    func refreshCaptions() {
        let zen = Settings.shared.config.zenMode
        guard appliedZen != zen else { return }
        appliedZen = zen
        needsLayout = true
        for card in cards.values { card.needsDisplay = true }
    }

    private func updateHeading() {
        group.stringValue = categoryIndex == 0 ? "Continue Viewing" : names[categoryIndex]
        link.title = ["All Recent ›", "Browse Files ›", "All Recent ›", "All Favorites ›", ""][categoryIndex]
        link.isHidden = categoryIndex == 4
        slider.isHidden = !recent
        hint.isHidden = count > 0
        hint.stringValue = categoryIndex == 3 ? "No favorites yet." : "Open a folder to start browsing."
        for button in tabs {
            let current = button.tag == categoryIndex
            button.state = current ? .on : .off
            button.contentTintColor = current ? .controlAccentColor : .labelColor
            button.setAccessibilitySelected(current)
        }
    }

    @objc private func changeCategory(_ sender: NSButton) {
        if sender.tag == 5 || sender.tag == 6 {
            sender.state = .off
            action?(sender.tag == 5 ? "categories" : "sessions", -1, sender)
            return
        }
        selectCategory(sender.tag)
        sender.state = .on
    }
    @objc private func openFolder() { action?("chooseFolder", -1, choose) }
    @objc private func openGroup() {
        if categoryIndex == 0 { selectCategory(2) }
        else { action?(["", "files", "recent", "favorites", ""][categoryIndex], -1, link) }
    }
    @objc private func resizeCards() { resized?(slider.integerValue); needsLayout = true }
    func selectCategory(_ index: Int) {
        guard (0...4).contains(index), categoryIndex != index else { return }
        offsets[categoryIndex] = scroll.contentView.bounds.minY
        categoryIndex = index
        restoreOffset = true
        recycle()
        updateHeading()
        needsLayout = true
    }
    private func recycle() {
        for card in cards.values {
            if window?.firstResponder === card { window?.makeFirstResponder(self) }
            card.isHidden = true
            card.setPictures([])
            spare.append(card)
        }
        cards.removeAll(keepingCapacity: true)
    }
    override func layout() {
        super.layout()
        guard bounds.width > 1 else { return }
        layingOut = true
        let pad = min(29, max(13, bounds.width * 0.02))
        let width = max(1, bounds.width - pad * 2)
        let buttonWidth = min(width, 135)
        let stacked = width < buttonWidth + title.intrinsicContentSize.width + 12
        let sliderWidth = min(width, min(142, max(72, width * 0.1)))
        let compact = recent && width < buttonWidth + sliderWidth + title.intrinsicContentSize.width + 26
        choose.frame = NSRect(x: pad + width - buttonWidth, y: stacked ? 50 : 17, width: buttonWidth, height: 30)
        let topEnd = choose.frame.maxY
        slider.frame = NSRect(x: compact ? pad : choose.frame.minX - sliderWidth - 10,
                              y: compact ? topEnd + 2 : 21, width: sliderWidth, height: 22)
        let titleEnd = stacked ? pad + width : (compact || !recent ? choose.frame.minX : slider.frame.minX) - 10
        title.frame = NSRect(x: pad, y: 17, width: max(0, titleEnd - pad), height: 30)
        var x = pad, y = (compact ? slider.frame.maxY : topEnd) + 9
        for tab in tabs {
            let w = min(width, max(112, ceil(tab.intrinsicContentSize.width) + 26))
            if x > pad && x + w > pad + width { x = pad; y += 48 }
            tab.frame = NSRect(x: x, y: y, width: w, height: 42)
            x += w + 6
        }
        y += 60
        let linkWidth = link.isHidden ? 0 : min(width, link.intrinsicContentSize.width + 8)
        group.frame = NSRect(x: pad, y: y, width: max(0, width - linkWidth), height: 23)
        link.frame = NSRect(x: pad + width - linkWidth, y: y, width: linkWidth, height: 23)
        y += 30
        hint.frame = NSRect(x: pad, y: y, width: width, height: 48)
        scroll.frame = NSRect(x: pad - 4, y: y - 4, width: width + 8, height: max(0, bounds.height - y))
        let available = max(1, scroll.contentSize.width - 8)
        let gap: CGFloat = recent ? 12 : 8
        let target = recent ? CGFloat(slider.integerValue) : 206
        columns = max(1, Int((available + gap) / (target + gap)))
        cellWidth = floor((available + gap) / CGFloat(columns) - gap)
        rowHeight = recent ? round(min(96, max(55, bounds.width * 0.06)) * target / 150) + (Settings.shared.config.zenMode ? 16 : 50) : 54
        let rows = (count + columns - 1) / columns
        canvas.frame.size = NSSize(width: scroll.contentSize.width, height: max(scroll.contentSize.height, CGFloat(rows) * rowHeight + 12))
        if restoreOffset {
            canvas.scroll(NSPoint(x: 0, y: offsets[categoryIndex] ?? 0))
            restoreOffset = false
        }
        layingOut = false
        scrolled()
    }
    @objc private func scrolled() {
        guard !layingOut, rowHeight > 1 else { return }
        let visible = scroll.documentVisibleRect
        let lower = min(count, max(0, Int(visible.minY / rowHeight) - 1) * columns)
        let upper = min(count, (Int(visible.maxY / rowHeight) + 2) * columns)
        guard lower <= upper else { return }
        for key in Array(cards.keys) where !(lower..<upper).contains(key) {
            if let card = cards.removeValue(forKey: key) {
                if window?.firstResponder === card { window?.makeFirstResponder(self) }
                card.isHidden = true
                card.setPictures([])
                spare.append(card)
            }
        }
        for i in lower..<upper {
            let card: StartCard69
            if let current = cards[i] { card = current }
            else {
                card = spare.popLast() ?? StartCard69(frame: .zero)
                if card.superview == nil { canvas.addSubview(card) }
                cards[i] = card
                bind(card, i)
                card.isHidden = false
            }
            card.frame = NSRect(x: 4 + CGFloat(i % columns) * (cellWidth + (recent ? 12 : 8)),
                                y: 4 + CGFloat(i / columns) * rowHeight, width: cellWidth, height: rowHeight - 10)
        }
    }

    private func bind(_ card: StartCard69, _ i: Int) {
        card.selected69 = recent && selected == i
        card.isEnabled = true
        var route = ""
        if recent {
            let entry = entries[i]
            var detail = ((entry.path as NSString).deletingLastPathComponent as NSString).lastPathComponent
            if let index = entry.index, let count = entry.count { detail += " · \(index + 1) / \(count)" }
            else if let file = entry.file { detail = file }
            card.configure(title: entry.displayTitle, detail: detail, symbol: entry.kind == .pdf ? "doc.richtext" : "folder", tint: .systemBlue, recent: true)
            card.setPictures(mosaic(i))
        } else if categoryIndex == 4 {
            route = ["webImages", "compare"][i]
            card.configure(title: ["Web Images", "Compare"][i],
                           detail: ["Find images online", "Choose two photos"][i],
                           symbol: ["photo.on.rectangle", "rectangle.split.2x1"][i],
                           tint: [NSColor.systemPurple, .systemMint][i], recent: false)
        } else {
            let star = categoryIndex == 3
            let item = (star ? favorites : places)[i]
            route = star ? "favorite" : "place"
            card.configure(title: item.title, detail: "", symbol: star ? "star" : "folder",
                           tint: star ? .systemOrange : .systemBlue, recent: false)
            card.isEnabled = !item.isDimmed
        }
        card.invoke = { [weak self, weak card] event in
            guard let self, let card, cards[i] === card else { return }
            if event == "select" {
                if let selected { cards[selected]?.selected69 = false }
                selected = i
                card.selected69 = true
            } else { action?(route.isEmpty ? event : route, i, card) }
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            if event.keyCode == 44 { search?(event.modifierFlags.contains(.shift)); return }
            if event.keyCode == 17 { if !event.isARepeat { action?("overview", -1, self) }; return }
            if let delta = [123: -1, 124: 1, 125: columns, 126: -columns][Int(event.keyCode)], count > 0 {
                let current = cards.first { $0.value === window?.firstResponder }?.key
                let next = min(count - 1, max(0, current.map { $0 + delta } ?? 0))
                canvas.scrollToVisible(NSRect(x: 0, y: CGFloat(next / columns) * rowHeight, width: 1, height: rowHeight))
                scrolled()
                if let card = cards[next] { window?.makeFirstResponder(card) }
                return
            }
        }
        super.keyDown(with: event)
    }
}
