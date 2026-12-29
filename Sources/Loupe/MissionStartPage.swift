import AppKit
import LoupeCore
import HomeScreenKit

/// The start page is a browser destination, so Back, sidebar rows and tab selection
/// all use the same navigation history. The full Recent grid remains a separate destination.
@MainActor final class MissionStartPage: NSView {
    static let sourceID = "mission-start"
    static let location = BrowserLocation.source(sourceID)
    enum Route: Int { case files, recent, favorites, tools, chooseFolder, webImages, compare, sessions, categories }
    private final class Canvas: NSView { override var isFlipped: Bool { true } }
    private let scroll = NSScrollView()
    private let canvas = Canvas()
    private var appliedZen = Settings.shared.config.zenMode
    func refreshCaptions() {
        let zen = Settings.shared.config.zenMode
        guard appliedZen != zen else { return }
        appliedZen = zen
        for card in cards { card.needsDisplay = true }
    }
    private let title = NSTextField(labelWithString: "New Tab")
    private let resume = NSTextField(labelWithString: "Continue Viewing")
    private let tools = NSTextField(labelWithString: "Tools")
    private let empty = NSTextField(wrappingLabelWithString: "Open a folder to start browsing. Your recent collections will appear here.")
    private var routes: [Route: StartButton] = [:]
    private var cards: [StartButton] = []
    private let all = NSButton(title: "All Recent  ›", target: nil, action: nil)
    private var covers: Task<Void, Never>?
    private var entries: [RecentEntry] = []
    var navigate: ((Route) -> Void)?
    var open: ((RecentEntry, HomeCardAction) -> Void)?
    private let thumbnails: ThumbnailStore

    init(thumbnails: ThumbnailStore) {
        self.thumbnails = thumbnails
        super.init(frame: .zero)
        appearance = NSAppearance(named: .darkAqua)
        scroll.automaticallyAdjustsContentInsets = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.backgroundColor = NSColor(srgbRed: 0.078, green: 0.082, blue: 0.098, alpha: 1)
        canvas.frame.size = bounds.size
        scroll.documentView = canvas
        addSubview(scroll)
        for label in [title, resume, tools, empty] {
            label.font = .systemFont(ofSize: label === title ? 24 : 16, weight: .semibold)
            label.textColor = .white
            canvas.addSubview(label)
        }
        empty.font = .systemFont(ofSize: 14)
        empty.textColor = .secondaryLabelColor
        all.isBordered = false
        all.font = .systemFont(ofSize: 13, weight: .medium)
        all.contentTintColor = .systemBlue
        all.target = self
        all.action = #selector(allRecent)
        canvas.addSubview(all)
        func add(_ route: Route, _ name: String, _ symbol: String, _ color: NSColor, _ subtitle: String = "") {
            let b = StartButton(name, icon: symbol, color: color, detail: subtitle)
            b.tag = route.rawValue
            b.run = { [weak self] in self?.navigate?(route) }
            routes[route] = b
            canvas.addSubview(b)
        }
        add(.chooseFolder, "Open Folder…", "folder.badge.plus", .white)
        add(.files, "Files", "folder", .systemBlue)
        add(.recent, "Recent", "clock", .systemOrange)
        add(.favorites, "Favorites", "star", .systemOrange)
        add(.sessions, "Sessions", "rectangle.stack", .systemBlue)
        add(.tools, "Tools", "square.grid.2x2", .systemPurple)
        add(.categories, "Collections", "person.2", .systemTeal)
        add(.webImages, "Web Images", "globe", .systemPurple, "Find images online")
        add(.compare, "Compare", "rectangle.split.2x1", .systemTeal, "Choose two photos")
        for i in 0..<3 {
            let card = StartButton("", icon: "folder", color: .systemBlue)
            card.run = { [weak self] in self?.resume(i, how: .open) }
            card.isHidden = true
            card.isCollection = true
            card.tag = i
            cards.append(card)
            canvas.addSubview(card)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func allRecent() { navigate?(.recent) }

    private func resume(_ index: Int, how: HomeCardAction) {
        guard entries.indices.contains(index) else { return }
        open?(entries[index], how)
    }

    @objc private func openInTab(_ item: NSMenuItem) { resume(item.tag, how: .openNewTab) }

    func showTools() {
        let menu = NSMenu()
        for route in [Route.webImages, .compare] {
            let item = menu.addItem(withTitle: routes[route]?.title ?? "", action: #selector(tool(_:)), keyEquivalent: "")
            let symbol = route == .webImages ? "globe" : "rectangle.split.2x1"
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.tag = route.rawValue
            item.target = self
        }
        if let button = routes[.tools] {
            menu.popUp(positioning: nil, at: NSPoint(x: button.bounds.minX, y: button.bounds.maxY + 4), in: button)
        }
    }

    @objc private func tool(_ sender: NSMenuItem) {
        if let route = Route(rawValue: sender.tag) { navigate?(route) }
    }

    func pause() { covers?.cancel(); covers = nil }

    func present(_ recent: [RecentEntry]) {
        pause()
        entries = Array(recent.prefix(cards.count))
        empty.isHidden = !entries.isEmpty
        for (i, card) in cards.enumerated() {
            card.isHidden = !entries.indices.contains(i)
            guard !card.isHidden else { card.pictures = []; continue }
            let entry = entries[i]
            if card.represented != entry { card.pictures = []; card.represented = entry }
            card.title = entry.displayTitle
            let parent = (entry.path as NSString).deletingLastPathComponent
            card.detail = (parent as NSString).lastPathComponent
            if let index = entry.index, let count = entry.count {
                card.detail += "   ·   \(index + 1) / \(count)"
            } else if let file = entry.file { card.detail = file }
            card.toolTip = entry.path
            card.setAccessibilityLabel(entry.displayTitle)
            let menu = NSMenu()
            let item = menu.addItem(withTitle: "Open in New Tab", action: #selector(openInTab(_:)), keyEquivalent: "")
            item.tag = i
            item.target = self
            card.menu = menu
        }
        needsLayout = true
        guard !entries.isEmpty else { return }
        covers = Task(priority: .utility) { [weak self, thumbnails, entries] in
            // Show one remembered picture per card before refining any mosaic.
            for (i, entry) in entries.enumerated() where entry.gallery == nil {
                guard !Task.isCancelled else { return }
                guard let url = entry.coverURL, self?.cards[i].pictures.isEmpty == true else { continue }
                let cached = await thumbnails.catalogThumbnail(url, maxPixel: 384)
                guard !Task.isCancelled else { return }
                let image: CGImage?
                if let cached { image = cached } else { image = await thumbnails.cover(url, maxPixel: 384) }
                guard !Task.isCancelled else { return }
                if let image { self?.cards[i].pictures = [image] }
            }
            for (i, entry) in entries.enumerated() where entry.kind == .folder && entry.gallery == nil {
                guard !Task.isCancelled else { return }
                if self?.cards[i].pictures.count == 3 { continue }
                let samples = await thumbnails.folderSamples(entry.url, limit: 3)
                var images = Array((self?.cards[i].pictures ?? []).prefix(1))
                for url in samples where url != entry.coverURL && images.count < 3 {
                    guard !Task.isCancelled else { return }
                    if let image = await thumbnails.catalogThumbnail(url, maxPixel: 192) { images.append(image) }
                }
                guard !Task.isCancelled else { return }
                self?.cards[i].pictures = images
            }
        }
    }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        let width = scroll.contentSize.width
        let pad: CGFloat = width < 550 ? 16 : 28
        let w = max(0, width - 2 * pad)
        let columns = w < 490 ? 2 : (w < 790 ? 3 : 6)
        let cardColumns = w < 380 ? 1 : (w < 545 ? 2 : 3)
        title.frame = CGRect(x: pad, y: 18, width: max(0, w - 147), height: 32)
        routes[.chooseFolder]?.frame = CGRect(x: pad + w - 144, y: 17, width: 144, height: 34)
        func row(_ n: Int, _ columns: Int, _ y: CGFloat, _ h: CGFloat, _ gap: CGFloat) -> CGRect {
            let cell = max(0, (w - gap * CGFloat(columns - 1)) / CGFloat(columns))
            return CGRect(x: pad + CGFloat(n % columns) * (cell + gap), y: y + CGFloat(n / columns) * (h + gap),
                          width: cell, height: h).integral
        }
        for (i, route) in [Route.files, .recent, .favorites, .sessions, .categories, .tools].enumerated() {
            routes[route]?.frame = row(i, columns, 70, 41, 8)
        }
        let y: CGFloat = columns == 6 ? 137 : (columns == 3 ? 186 : 235)
        resume.frame = CGRect(x: pad, y: y, width: max(0, w - 92), height: 24)
        all.frame = CGRect(x: pad + w - 92, y: y, width: 92, height: 24)
        let imageHeight = min(218, max(86, row(0, cardColumns, 0, 0, 12).width / 2.12))
        let h = imageHeight + 48
        for (i, card) in cards.enumerated() { card.frame = row(i, cardColumns, y + 34, h, 12) }
        empty.frame = CGRect(x: pad, y: y + 47, width: w, height: 54)
        let next = entries.isEmpty ? y + 110 : cards[entries.count - 1].frame.maxY + 25
        tools.frame = CGRect(x: pad, y: next, width: w, height: 24)
        let toolColumns = w < 440 ? 1 : 2
        routes[.webImages]?.frame = row(0, toolColumns, next + 33, 65, 12)
        let last = row(1, toolColumns, next + 33, 65, 12)
        routes[.compare]?.frame = last
        let size = NSSize(width: width, height: max(last.maxY + pad, scroll.contentSize.height))
        if canvas.frame.size != size {
            let atTop = scroll.contentView.bounds.minY <= 0 || canvas.frame.height <= size.height
            canvas.setFrameSize(size)
            if atTop { scroll.contentView.scroll(to: .zero) }
        }
    }
}

@MainActor private final class StartButton: NSButton {
    var run: (() -> Void)?
    var isCollection = false
    var represented: RecentEntry?
    var pictures: [CGImage] = [] { didSet { needsDisplay = true } }
    var detail: String { didSet { needsDisplay = true } }
    private let glyph: NSImage?
    private let accent: NSColor
    private var hovered = false { didSet { needsDisplay = true } }
    private var area: NSTrackingArea?

    init(_ text: String, icon: String, color: NSColor, detail: String = "") {
        self.detail = detail
        accent = color
        glyph = NSImage(systemSymbolName: icon, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(hierarchicalColor: color))
        super.init(frame: .zero)
        title = text
        setAccessibilityLabel(text)
        isBordered = false
        target = self
        action = #selector(pressed)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    @objc private func pressed() { run?() }
    override var isFlipped: Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let tracking = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow], owner: self)
        addTrackingArea(tracking)
        area = tracking
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func draw(_ dirtyRect: NSRect) {
        let hot = hovered || isHighlighted
        func text(_ string: String, _ x: CGFloat, _ y: CGFloat, small: Bool = false) {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            let font = NSFont.systemFont(ofSize: small ? 12 : 13, weight: small ? .regular : .semibold)
            let color: NSColor = small ? .secondaryLabelColor : (hot ? .systemBlue : .white)
            (string as NSString).draw(in: CGRect(x: x, y: y, width: max(0, bounds.width - x - 5), height: 19),
                                       withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
        }
        let box = isCollection ? CGRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - 48)) : bounds
        let path = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
        NSColor(srgbRed: hot ? 0.17 : 0.13, green: hot ? 0.18 : 0.135, blue: hot ? 0.22 : 0.157, alpha: 1).setFill()
        path.fill()
        NSColor.white.withAlphaComponent(0.09).setStroke()
        path.stroke()
        if isCollection {
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            if pictures.isEmpty {
                glyph?.draw(in: CGRect(x: box.midX - 18, y: box.midY - 18, width: 36, height: 36),
                            from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            for (i, image) in pictures.enumerated() {
                let left = pictures.count == 1 ? box.width : (box.width * 0.65).rounded()
                let rightHeight = pictures.count == 3 ? (box.height - 2) / 2 : box.height
                let cell = i == 0 ? CGRect(x: 0, y: 0, width: left, height: box.height) :
                    CGRect(x: left + 2, y: i == 1 ? 0 : rightHeight + 2, width: box.width - left - 2, height: rightHeight)
                let scale = min(CGFloat(image.width) / max(1, cell.width), CGFloat(image.height) / max(1, cell.height))
                let crop = CGRect(x: (CGFloat(image.width) - cell.width * scale) / 2,
                                  y: (CGFloat(image.height) - cell.height * scale) / 2,
                                  width: cell.width * scale, height: cell.height * scale)
                NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
                    .draw(in: cell, from: crop, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            NSGraphicsContext.restoreGraphicsState()
            guard !Settings.shared.config.zenMode else { return }
            text(title, 0, box.height + 6)
            text(detail, 0, box.height + 26, small: true)
        } else {
            let side: CGFloat = detail.isEmpty ? 25 : 39
            let tile = CGRect(x: 9, y: (bounds.height - side) / 2, width: side, height: side)
            accent.withAlphaComponent(0.12).setFill()
            NSBezierPath(roundedRect: tile, xRadius: 6, yRadius: 6).fill()
            let inset: CGFloat = detail.isEmpty ? 5 : 10
            glyph?.draw(in: tile.insetBy(dx: inset, dy: inset), from: .zero, operation: .sourceOver,
                        fraction: 1, respectFlipped: true, hints: nil)
            text(title, tile.maxX + 8, detail.isEmpty ? bounds.midY - 8 : bounds.midY - 18)
            if !detail.isEmpty { text(detail, tile.maxX + 8, bounds.midY + 3, small: true) }
        }
    }
}
