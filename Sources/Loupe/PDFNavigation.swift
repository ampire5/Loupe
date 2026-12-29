import AppKit
import PDFKit
import LoupeCore

struct PDFSource: Sendable {
    let url: URL
    let password: String
    let rotations: [Int: Int]

    func open() throws -> PDFDocument {
        guard let doc = PDFDocument(url: url), !doc.isLocked || doc.unlock(withPassword: password) else {
            throw CocoaError(.fileReadNoPermission)
        }
        return doc
    }

    func page(_ index: Int, in doc: PDFDocument) throws -> PDFPage {
        guard let page = doc.page(at: index) else { throw CocoaError(.fileReadCorruptFile) }
        if let rotation = rotations[index] { page.rotation = rotation }
        return page
    }
}

struct PDFRow: Sendable {
    let page: Int
    let label: String
    var range: NSRange?
    var point: CGPoint?
    var bookmarkID: UUID?
}

/// The strip and scrubber share one drawing lane. No PDFKit page escapes its worker.
actor PDFNavigationWorker {
    static let shared = PDFNavigationWorker()

    private struct Key: Equatable {
        let reader: UUID
        let page: Int
        let rotation: Int?
    }

    private struct Thumbnail {
        let key: Key
        let image: CGImage
        var bytes: Int { image.bytesPerRow * image.height }
    }

    // The window bench used 360 KiB per preview across three visible rows on a 2× M4 Max.
    // Keep several viewports while bounding all readers together, including square pages.
    private static let thumbnailBudget = 16 * 1024 * 1024
    private var thumbnails: [Thumbnail] = []
    private var cachedBytes = 0
    private var caching = true
    #if DEBUG
    private(set) var thumbnailDraws = 0
    private(set) var thumbnailBytes = 0
    #endif

    func preview(_ source: PDFSource, reader: UUID, index: Int) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let key = Key(reader: reader, page: index, rotation: source.rotations[index])
        if let position = thumbnails.firstIndex(where: { $0.key == key }) {
            let thumbnail = thumbnails.remove(at: position)
            thumbnails.append(thumbnail)
            return thumbnail.image
        }
        let drawn: CGImage? = autoreleasepool {
            guard let doc = try? source.open(), let page = try? source.page(index, in: doc),
                  !Task.isCancelled else { return nil }
            defer { withExtendedLifetime(doc) {} }
            let size = page.bounds(for: .cropBox).size
            let ratio = 360 / max(1, size.width, size.height)
            let thumb = page.thumbnail(of: CGSize(width: size.width * ratio, height: size.height * ratio), for: .cropBox)
            return thumb.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        guard let image = drawn else { return nil }
        let thumbnail = Thumbnail(key: key, image: image)
        #if DEBUG
        thumbnailDraws += 1
        thumbnailBytes += thumbnail.bytes
        #endif
        if caching && thumbnail.bytes <= Self.thumbnailBudget {
            while thumbnails.count >= 32 || cachedBytes + thumbnail.bytes > Self.thumbnailBudget {
                cachedBytes -= thumbnails.removeFirst().bytes
            }
            thumbnails.append(thumbnail)
            cachedBytes += thumbnail.bytes
        }
        return image
    }

    func discardThumbnails(for reader: UUID) {
        thumbnails.removeAll { $0.key.reader == reader }
        cachedBytes = thumbnails.reduce(0) { $0 + $1.bytes }
    }

    func setMemoryPressure(_ level: MemoryPressure) {
        caching = level == .normal
        if !caching {
            thumbnails.removeAll()
            cachedBytes = 0
        }
    }

    func outline(_ source: PDFSource) -> [PDFRow] {
        guard !Task.isCancelled, let doc = try? source.open(), let root = doc.outlineRoot else { return [] }
        var rows: [PDFRow] = []
        func visit(_ node: PDFOutline, depth: Int) {
            guard depth < 64 else { return }
            for i in 0..<node.numberOfChildren {
                guard !Task.isCancelled, let child = node.child(at: i) else { return }
                if let dest = child.destination ?? (child.action as? PDFActionGoTo)?.destination,
                   let page = dest.page, doc.index(for: page) < doc.pageCount {
                    let prefix = String(repeating: "    ", count: min(depth, 5))
                    rows.append(PDFRow(page: doc.index(for: page), label: prefix + (child.label ?? "Section"), point: dest.point))
                }
                visit(child, depth: depth + 1)
            }
        }
        visit(root, depth: 0)
        return rows
    }
}

private final class PageCell: NSTableCellView {
    let picture = NSImageView()
    let caption = NSTextField(labelWithString: "")
    var job: Task<Void, Never>?

    override init(frame: NSRect) {
        super.init(frame: frame)
        picture.imageScaling = .scaleProportionallyUpOrDown
        caption.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        caption.alignment = .center
        caption.textColor = .white
        addSubview(picture)
        addSubview(caption)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        picture.frame = bounds.insetBy(dx: 8, dy: 6).divided(atDistance: 20, from: .minYEdge).remainder
        caption.frame = CGRect(x: 0, y: 4, width: bounds.width, height: 18)
    }
    override func prepareForReuse() {
        super.prepareForReuse()
        job?.cancel()
        picture.image = nil
    }
}

@MainActor final class PDFNavigation: NSView, NSTableViewDelegate, NSTableViewDataSource, NSMenuDelegate {
    enum Mode: Int { case pages, contents, bookmarks, results }
    private final class BookmarkTable: NSTableView {
        var menuForRow: ((Int) -> NSMenu?)?

        override func menu(for event: NSEvent) -> NSMenu? {
            menuForRow?(row(at: convert(event.locationInWindow, from: nil)))
        }
    }

    private let bookmarkTable = BookmarkTable()
    var table: NSTableView { bookmarkTable }
    private let scroll = NSScrollView()
    private let tabs = NSSegmentedControl()
    private let empty = NSTextField(wrappingLabelWithString: "")
    private let mark = NSButton()
    private let more = NSButton(title: "Next results", target: nil, action: nil)
    private let returnToReading = NSButton(title: "Return to Reading", target: nil, action: nil)
    private let addLocation = NSButton(title: "Add Location…", target: nil, action: nil)
    private let returnFromBookmark = NSButton(title: "Return from Bookmark", target: nil, action: nil)
    var nextResults: (() -> Void)? {
        didSet { updateFooter() }
    }
    private var outline: [PDFRow]?
    private var job: Task<Void, Never>?
    private var rows: [PDFRow] = []
    private(set) var results: [PDFRow] = []
    private(set) var mode = Mode.pages
    private(set) var isTrackingBookmarkMenu = false
    private weak var reader: PDFReaderView?
    private var searching = false

    init(reader: PDFReaderView) {
        self.reader = reader
        super.init(frame: .zero)
        wantsLayer = true
        appearance = NSAppearance(named: .darkAqua)
        layer?.backgroundColor = NSColor(white: 0.105, alpha: 1).cgColor
        tabs.segmentCount = 4
        tabs.trackingMode = .selectOne
        tabs.target = self
        tabs.action = #selector(picked)
        for (i, pair) in [("rectangle.grid.1x2", "Pages"), ("list.bullet.indent", "Contents"),
                          ("bookmark", "Bookmarks"), ("magnifyingglass", "Search results")].enumerated() {
            tabs.setImage(NSImage(systemSymbolName: pair.0, accessibilityDescription: pair.1), forSegment: i)
            tabs.setToolTip(pair.1, forSegment: i)
            tabs.setWidth(30, forSegment: i)
        }
        mark.bezelStyle = .accessoryBarAction
        mark.target = self
        mark.action = #selector(bookmark)
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .inset
        table.addTableColumn(NSTableColumn(identifier: .init("page")))
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.intercellSpacing = NSSize(width: 0, height: 4)
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(chosen)
        table.setAccessibilityLabel("Document navigation")
        bookmarkTable.menuForRow = { [weak self] row in self?.bookmarkMenu(at: row) }
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        empty.textColor = NSColor(white: 0.85, alpha: 1)
        empty.alignment = .center
        more.target = self
        more.action = #selector(nextBatch)
        more.isHidden = true
        returnToReading.target = reader
        returnToReading.action = #selector(PDFReaderView.returnToReading)
        returnToReading.isHidden = true
        addLocation.target = reader
        addLocation.action = #selector(PDFReaderView.addLocationBookmark)
        addLocation.isHidden = true
        returnFromBookmark.target = reader
        returnFromBookmark.action = #selector(PDFReaderView.returnFromBookmark)
        returnFromBookmark.isHidden = true
        for child in [tabs, mark, scroll, empty, more, returnToReading, addLocation, returnFromBookmark] as [NSView] {
            addSubview(child)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        tabs.frame = CGRect(x: 8, y: bounds.height - 35, width: bounds.width - 46, height: 28)
        mark.frame = CGRect(x: bounds.width - 36, y: bounds.height - 35, width: 30, height: 28)
        var bottom: CGFloat = 0
        for button in [returnToReading, more, returnFromBookmark, addLocation] where !button.isHidden {
            button.frame = CGRect(x: 8, y: bottom + 4, width: bounds.width - 16, height: 28)
            bottom += 36
        }
        scroll.frame = CGRect(x: 0, y: bottom, width: bounds.width, height: max(0, bounds.height - 40 - bottom))
        table.tableColumns.first?.width = max(1, scroll.contentSize.width - 18)
        empty.frame = CGRect(x: 13, y: bounds.midY - 55, width: bounds.width - 26, height: 92)
    }

    @objc private func nextBatch() { nextResults?() }
    func updateFooter() {
        more.isHidden = mode != .results || nextResults == nil
        returnToReading.isHidden = mode != .results || reader?.canReturnToReading != true
        addLocation.isHidden = mode != .bookmarks
        addLocation.isEnabled = reader?.canEditBookmarks == true
        returnFromBookmark.isHidden = mode != .bookmarks || reader?.canReturnFromBookmark != true
        needsLayout = true
    }

    @objc private func picked() { show(Mode(rawValue: tabs.selectedSegment) ?? .pages) }
    @objc private func bookmark() { reader?.toggleBookmark() }
    @objc private func chosen() {
        let i = mode != .bookmarks && table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        guard i >= 0, table.numberOfSelectedRows <= 1 else { return }
        if mode == .pages { reader?.navigate(PDFRow(page: i, label: "")) }
        else if rows.indices.contains(i) {
            let entry = rows[i]
            if let id = entry.bookmarkID { reader?.navigateToLocationBookmark(id) }
            else { reader?.navigate(entry) }
        }
    }

    func handleBookmarkKey(_ event: NSEvent) -> Bool? {
        guard mode == .bookmarks, !isHidden, window?.firstResponder === table else { return nil }
        switch event.keyCode {
        case 36, 76: chosen(); return true
        case 125, 126: return false // AppKit selects the previous or next row.
        default: return nil
        }
    }

    private func bookmarkID(at row: Int) -> UUID? {
        guard mode == .bookmarks, rows.indices.contains(row) else { return nil }
        return rows[row].bookmarkID
    }

    private func bookmarkMenu(at row: Int) -> NSMenu? {
        guard let id = bookmarkID(at: row) else { return nil }
        let menu = NSMenu()
        menu.delegate = self
        addBookmarkActions(to: menu, id: id)
        return menu
    }

    func menuWillOpen(_ menu: NSMenu) { isTrackingBookmarkMenu = true }
    func menuDidClose(_ menu: NSMenu) { isTrackingBookmarkMenu = false }

    func addSelectedBookmarkActions(to menu: NSMenu) {
        guard !isHidden, let id = bookmarkID(at: table.selectedRow) else { return }
        addBookmarkActions(to: menu, id: id)
    }

    private func addBookmarkActions(to menu: NSMenu, id: UUID) {
        let rename = menu.addItem(withTitle: "Rename Bookmark…", action: #selector(renameBookmark(_:)), keyEquivalent: "")
        let delete = menu.addItem(withTitle: "Delete Bookmark", action: #selector(deleteBookmark(_:)), keyEquivalent: "")
        for item in [rename, delete] {
            item.target = self
            item.representedObject = id
        }
    }

    @objc private func renameBookmark(_ item: NSMenuItem) {
        if let id = item.representedObject as? UUID { reader?.renameLocationBookmark(id) }
    }

    @objc private func deleteBookmark(_ item: NSMenuItem) {
        if let id = item.representedObject as? UUID { reader?.deleteLocationBookmark(id) }
    }

    func reloadBookmarks() {
        if let reader { updatePageMark(reader.pageIndex) }
        switch mode {
        case .pages:
            // Keep the existing thumbnail jobs when only their star captions have changed.
            table.enumerateAvailableRowViews { [weak reader] rowView, index in
                guard let cell = rowView.view(atColumn: 0) as? PageCell else { return }
                cell.caption.stringValue = (reader?.bookmarks.contains(index) == true ? "★  " : "") + String(index + 1)
            }
        case .bookmarks: show(.bookmarks)
        default: break
        }
    }

    func show(_ mode: Mode) {
        guard let reader else { return }
        let selectedBookmark = bookmarkID(at: table.selectedRow)
        self.mode = mode
        updateFooter()
        tabs.selectedSegment = mode.rawValue
        switch mode {
        case .pages: rows = []
        case .bookmarks:
            let count = reader.canvas.document?.pageCount ?? 0
            rows = reader.bookmarks.sorted().filter { (0..<count).contains($0) }
                .map { PDFRow(page: $0, label: "Page \($0 + 1)") }
            rows.append(contentsOf: reader.locationBookmarks.map {
                PDFRow(page: $0.position.page, label: $0.name, bookmarkID: $0.id)
            })
        case .results: rows = results
        case .contents:
            rows = outline ?? []
            if outline == nil && job == nil {
                job = Task(priority: .userInitiated) { [weak self, source = reader.source] in
                    let entries = await PDFNavigationWorker.shared.outline(source)
                    guard !Task.isCancelled, let self else { return }
                    outline = entries
                    job = nil
                    if self.mode == .contents { show(.contents) }
                }
            }
        }
        // AppKit can request visible cells synchronously when the row height changes.
        table.reloadData()
        table.allowsMultipleSelection = mode == .pages
        let height: CGFloat = mode == .pages ? 198 : 56
        if table.rowHeight != height { table.rowHeight = height }
        updateEmpty()
        select(reader.pageIndex)
        if mode == .bookmarks {
            let index = if let selectedBookmark { rows.firstIndex { $0.bookmarkID == selectedBookmark } }
                        else { rows.firstIndex { $0.bookmarkID == nil && $0.page == reader.pageIndex } }
            if let index {
                table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
                table.scrollRowToVisible(index)
            } else { table.deselectAll(nil) }
        }
    }

    func updateResults(_ batch: [PDFRow], reset: Bool = false, searching: Bool) {
        self.searching = searching
        if reset { results.removeAll(); nextResults = nil }
        results.append(contentsOf: batch)
        if mode == .results {
            if reset { rows = results; table.reloadData() }
            else { rows.append(contentsOf: batch); table.noteNumberOfRowsChanged() }
            updateEmpty()
        }
    }

    private func updateEmpty() {
        empty.isHidden = mode == .pages || !rows.isEmpty
        switch mode {
        case .contents: empty.stringValue = outline == nil ? "Loading contents…" : "No table of contents"
        case .bookmarks:
            if reader?.bookmarksAreLoading == true { empty.stringValue = "Loading bookmarks…" }
            else if reader?.canEditBookmarks == true { empty.stringValue = "Bookmark a page with ⌘D or add a location." }
            else { empty.stringValue = "Bookmarks unavailable" }
        default: empty.stringValue = searching ? "Searching…" : "No results. Use ⌘F to search."
        }
    }

    private func updatePageMark(_ page: Int) {
        let marked = reader?.bookmarks.contains(page) == true
        mark.isEnabled = reader?.canEditBookmarks == true
        mark.toolTip = marked ? "Remove bookmark (⌘D)" : "Bookmark page (⌘D)"
        mark.image = NSImage(systemSymbolName: marked ? "bookmark.fill" : "bookmark", accessibilityDescription: mark.toolTip)
        mark.contentTintColor = marked ? .systemYellow : .white
    }

    func select(_ page: Int) {
        updatePageMark(page)
        guard !isHidden, mode != .bookmarks else { return }
        let index = mode == .pages ? page : rows.firstIndex { $0.page == page }
        guard let index, index < table.numberOfRows else { table.deselectAll(nil); return }
        if table.selectedRow != index || !table.rows(in: table.visibleRect).contains(index) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            table.scrollRowToVisible(index)
        }
    }

    func stop() {
        job?.cancel()
        job = nil
        table.enumerateAvailableRowViews { row, _ in (row.view(atColumn: 0) as? PageCell)?.job?.cancel() }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        mode == .pages ? reader?.canvas.document?.pageCount ?? 0 : rows.count
    }

    func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow row: Int) {
        (rowView.view(atColumn: 0) as? PageCell)?.job?.cancel()
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let reader else { return nil }
        if mode == .pages {
            guard row >= 0, row < reader.canvas.document?.pageCount ?? 0 else { return nil }
            let id = NSUserInterfaceItemIdentifier("thumbnail")
            let cell = table.makeView(withIdentifier: id, owner: nil) as? PageCell ?? PageCell()
            cell.identifier = id
            cell.caption.stringValue = (reader.bookmarks.contains(row) ? "★  " : "") + String(row + 1)
            cell.job?.cancel()
            cell.job = Task(priority: .utility) { [weak cell, source = reader.source, scope = reader.thumbnailScope] in
                guard !Task.isCancelled, let image = await PDFNavigationWorker.shared.preview(source, reader: scope, index: row),
                      !Task.isCancelled else { return }
                cell?.picture.image = NSImage(cgImage: image, size: .zero)
            }
            return cell
        }
        guard rows.indices.contains(row) else { return nil }
        let id = NSUserInterfaceItemIdentifier("destination")
        let label = table.makeView(withIdentifier: id, owner: nil) as? NSTextField ?? NSTextField(wrappingLabelWithString: "")
        label.identifier = id
        label.maximumNumberOfLines = 3
        label.lineBreakMode = .byTruncatingTail
        label.textColor = .white
        let entry = rows[row]
        if entry.bookmarkID != nil { label.stringValue = "\(entry.label)\nPage \(entry.page + 1)" }
        else { label.stringValue = mode == .bookmarks ? entry.label : "\(entry.page + 1)   \(entry.label)" }
        label.toolTip = entry.label
        return label
    }
}

final class PDFScrubber: NSSlider {
    weak var owner: PDFReaderView?
    private var tracking: NSTrackingArea?
    private var job: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    private var hovering = false
    private var dragging = false
    private let bubble = NSView()
    private let picture = NSImageView()
    private let number = NSTextField(labelWithString: "")
    private var index: Int?

    override init(frame: NSRect) {
        super.init(frame: frame)
        minValue = 0
        isContinuous = false
        controlSize = .mini
        isHidden = true
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.1, alpha: 0.93).cgColor
        layer?.cornerRadius = 8
        setAccessibilityLabel("Go to page")
        bubble.wantsLayer = true
        bubble.layer?.backgroundColor = NSColor(white: 0.1, alpha: 0.97).cgColor
        bubble.layer?.cornerRadius = 9
        picture.frame = CGRect(x: 8, y: 27, width: 124, height: 165)
        number.frame = CGRect(x: 4, y: 5, width: 132, height: 18)
        number.textColor = .white
        number.alignment = .center
        bubble.addSubview(picture)
        bubble.addSubview(number)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited], owner: self)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) {
        guard !isHidden else { return }
        hovering = true
        scheduleHide()
    }
    override func mouseMoved(with event: NSEvent) { preview(convert(event.locationInWindow, from: nil).x) }
    override func mouseExited(with event: NSEvent) {
        hovering = false
        if !dragging { dismissPreview() }
        scheduleHide()
    }
    override func mouseDown(with event: NSEvent) {
        guard !isHidden, isEnabled else { return }
        dragging = true
        scheduleHide()
        mouseDragged(with: event)
    }
    override func mouseDragged(with event: NSEvent) {
        guard dragging else { return }
        preview(convert(event.locationInWindow, from: nil).x)
        if let index { integerValue = index }
    }
    override func mouseUp(with event: NSEvent) {
        guard dragging else { return }
        mouseDragged(with: event)
        dragging = false
        if let index { owner?.navigate(PDFRow(page: index, label: "")) }
        dismissPreview()
        scheduleHide()
    }

    func showAfterNavigation() {
        guard isEnabled else { return }
        isHidden = false
        scheduleHide()
    }

    func hide() {
        hideTask?.cancel()
        hideTask = nil
        hovering = false
        dragging = false
        isHidden = true
        dismissPreview()
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = nil
        guard !isHidden, !hovering, !dragging else { return }
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    func dismissPreview() {
        job?.cancel()
        job = nil
        index = nil
        picture.image = nil
        bubble.removeFromSuperview()
    }
    private func preview(_ x: CGFloat) {
        guard !isHidden, isEnabled, let owner else { return }
        let page = Int((min(1, max(0, (x - 6) / max(1, bounds.width - 12))) * maxValue).rounded())
        guard page != index else { return }
        index = page
        let p = owner.convert(CGPoint(x: x, y: bounds.maxY), from: self)
        bubble.frame = CGRect(x: max(0, min(owner.bounds.width - 140, p.x - 70)), y: p.y + 3, width: 140, height: 200)
        if bubble.superview == nil { owner.addSubview(bubble) }
        number.stringValue = "Page \(page + 1)"
        picture.image = nil
        job?.cancel()
        job = Task(priority: .userInitiated) { [weak self, source = owner.source, scope = owner.thumbnailScope] in
            guard let image = await PDFNavigationWorker.shared.preview(source, reader: scope, index: page),
                  !Task.isCancelled else { return }
            self?.picture.image = NSImage(cgImage: image, size: .zero)
        }
    }
}

struct PDFExtras: Codable, Equatable {
    var bookmarks: Set<Int> = []
    var locationBookmarks: [PDFLocationBookmark]?
    var rotations: [Int: Int] = [:]
    var anchor: CGPoint?
    var night = false
    var pinned = false
}

@MainActor enum PDFMotion {
    static func reveal(_ view: NSView, key: String, from: CGFloat) {
        view.layer?.removeAnimation(forKey: "hiding")
        view.isHidden = false
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let spring = CASpringAnimation(keyPath: key)
        spring.mass = 1
        spring.stiffness = 300
        spring.damping = 28.4
        spring.duration = 0.28
        spring.fromValue = from
        spring.toValue = 0
        view.layer?.add(spring, forKey: "reveal")
    }

    static func hide(_ view: NSView, key: String, to: CGFloat) {
        guard !view.isHidden else { return }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { view.isHidden = true; return }
        let slide = CABasicAnimation(keyPath: key)
        slide.fromValue = 0
        slide.toValue = to
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [slide, fade]
        group.duration = 0.15
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false
        view.layer?.add(group, forKey: "hiding")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak view] in
            guard let view, view.layer?.animation(forKey: "hiding") != nil else { return }
            view.isHidden = true
            view.layer?.removeAnimation(forKey: "hiding")
        }
    }
}
