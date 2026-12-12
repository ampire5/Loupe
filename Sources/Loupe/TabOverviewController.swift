import AppKit
import LoupeCore

struct TabOverviewSources {
    var comparisonFiles: [URL] = []
    var folderCoverFiles: [URL] = []
    var folderCoverStamps: [URL: FileStamp] = [:]
    var pdfPageImage: CGImage? = nil
    var facts: TabFacts? = nil
}

struct TabOverviewCard: Equatable {
    enum Kind: String {
        case photo = "Photo", spread = "Photo Spread", comparison = "Comparison", video = "Video", pdf = "PDF"
        case fileView = "File View", home = "Home", gallery = "Gallery", empty = "Empty Tab"

        var symbol: String {
            switch self {
            case .photo: "photo"
            case .spread: "book"
            case .comparison: "rectangle.split.2x1"
            case .video: "film"
            case .pdf: "doc.richtext"
            case .fileView: "folder"
            case .home: "house"
            case .gallery: "photo.on.rectangle"
            case .empty: "macwindow"
            }
        }
    }

    enum Preview: Equatable {
        case none
        case files([URL], applyingOrientation: Bool, revisions: [FileStamp?])
        case folderCover([URL], revisions: [URL: FileStamp])
        case pdfCover(URL, savedView: String?)
        case pdfPage(page: Int, document: ObjectIdentifier, raster: ObjectIdentifier)

        var thumbnailURLs: [URL] {
            switch self {
            case .files(let urls, _, _), .folderCover(let urls, _): return urls
            case .pdfCover(let url, _): return [url]
            case .none, .pdfPage: return []
            }
        }

        var slots: Int {
            if case .files(let urls, _, _) = self { return max(1, urls.count) }
            return 1
        }
    }

    let id: Int
    let number: Int
    let name: String
    let folder: String
    let kind: Kind
    let rank: Int
    let preview: Preview
}

struct TabOverviewPreviewResult: Sendable {
    var images: [CGImage?] = []
    var publication: TabOverviewThumbnailPublication? = nil
}

/// One reusable overlay over the selected viewer window. The actual tab stays selected until a card is invoked.
@MainActor final class TabOverviewController: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate, NSSearchFieldDelegate {
    private static let itemID = NSUserInterfaceItemIdentifier("TabOverviewItem")
    private static let spacing: CGFloat = 12
    private static let minCardWidth: CGFloat = 186
    private static let cardHeight: CGFloat = 176
    // At 2x, about 16 square 500 px pictures, with a second slot charged separately on pair cards.
    private static let previewByteLimit = 16 * 1024 * 1024
    private static var underPressure = false
    private static weak var onscreen: TabOverviewController?

    private let root = TabOverviewBackdrop()
    private let search = NSSearchField(frame: .zero)
    private let close = TabOverviewCloseButton(frame: .zero)
    private let scroll = NSScrollView()
    private let grid = NSCollectionView()
    private let layout = NSCollectionViewFlowLayout()
    private let empty = NSTextField(labelWithString: "No matching tabs")
    private let obscured = NSHashTable<NSView>.weakObjects()
    private var attachmentConstraints: [NSLayoutConstraint] = []
    private weak var previousResponder: NSResponder?
    private var previousTextSelection: NSRange?
    private weak var originalGroup: NSWindowTabGroup?
    private(set) weak var window: NSWindow?
    private var currentID: Int?
    private var cards: [TabOverviewCard] = []
    private var byID: [Int: TabOverviewCard] = [:]
    private var searchNames: [Int: String] = [:]
    private var tabsByThumbnail: [URL: Set<Int>] = [:]
    private(set) var filteredIDs: [Int] = []
    private(set) var focusedID: Int?
    private var columns = 1
    private var displayed: [Int: TabOverviewItem] = [:]
    private var previews: [Int: [CGImage?]] = [:]
    private var previewBytes = 0
    private var previewGeneration = 0
    private var previewTask: Task<Void, Never>?
    private var loadingPreviewID: Int?
    private var schedulePending = false
    private var onCancel: (() -> Void)?
    private var onChoose: ((Int) -> Void)?
    private var requestPreview: ((TabOverviewCard, Int) async -> TabOverviewPreviewResult)?
    private var isPreviewSourceCurrent: ((TabOverviewCard) -> Bool)?

    override init() {
        super.init()
        root.translatesAutoresizingMaskIntoConstraints = false
        let title = NSTextField(labelWithString: "Tab Overview")
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        search.placeholderString = "Search names and folders"
        search.setAccessibilityLabel("Search tabs")
        search.sendsSearchStringImmediately = true
        search.delegate = self
        search.target = self
        search.action = #selector(applySearch)
        close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close Tab Overview")
        close.imagePosition = .imageOnly
        close.target = self
        close.action = #selector(cancel)
        close.setAccessibilityLabel("Close Tab Overview")
        close.bezelStyle = .accessoryBarAction
        close.toolTip = "Close Tab Overview (Esc)"

        layout.minimumInteritemSpacing = Self.spacing
        layout.minimumLineSpacing = Self.spacing
        layout.sectionInset = NSEdgeInsets(top: 2, left: 2, bottom: 8, right: 2)
        grid.collectionViewLayout = layout
        grid.dataSource = self
        grid.delegate = self
        grid.register(TabOverviewItem.self, forItemWithIdentifier: Self.itemID)
        grid.backgroundColors = [.clear]
        grid.isSelectable = true
        grid.allowsMultipleSelection = false
        grid.autoresizingMask = [.width]
        grid.setAccessibilityLabel("Tabs in this window")
        scroll.documentView = grid
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        empty.textColor = .secondaryLabelColor

        for view in [title, search, close, scroll, empty] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            title.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            close.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            close.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            search.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 10),
            search.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            search.trailingAnchor.constraint(equalTo: close.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: title.leadingAnchor, constant: -2),
            scroll.trailingAnchor.constraint(equalTo: close.trailingAnchor, constant: 2),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            empty.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 20),
        ])
        search.nextKeyView = grid
        grid.nextKeyView = close
        close.nextKeyView = search
        root.didLayout = { [weak self] in self?.updateColumns() }
    }

    func present(in window: NSWindow, cards: [TabOverviewCard], current: Int,
                 requestPreview: @escaping (TabOverviewCard, Int) async -> TabOverviewPreviewResult,
                 isPreviewSourceCurrent: @escaping (TabOverviewCard) -> Bool = { _ in true },
                 onChoose: @escaping (Int) -> Void, onCancel: @escaping () -> Void) {
        guard self.window == nil, let content = window.contentView,
              let layoutGuide = window.contentLayoutGuide as? NSLayoutGuide else { return }
        self.window = window
        originalGroup = window.tabGroup
        if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor {
            previousResponder = editor.delegate as? NSResponder
            previousTextSelection = editor.selectedRange()
        } else {
            previousResponder = window.firstResponder
        }
        self.requestPreview = requestPreview
        self.isPreviewSourceCurrent = isPreviewSourceCurrent
        self.onChoose = onChoose
        self.onCancel = onCancel
        Self.onscreen = self
        search.stringValue = ""
        for sibling in content.subviews where !sibling.isAccessibilityHidden() {
            sibling.setAccessibilityHidden(true)
            obscured.add(sibling)
        }
        content.addSubview(root, positioned: .above, relativeTo: nil)
        attachmentConstraints = [
            root.topAnchor.constraint(equalTo: layoutGuide.topAnchor),
            root.leadingAnchor.constraint(equalTo: layoutGuide.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: layoutGuide.trailingAnchor),
            root.bottomAnchor.constraint(equalTo: layoutGuide.bottomAnchor),
        ]
        NSLayoutConstraint.activate(attachmentConstraints)
        content.layoutSubtreeIfNeeded()
        update(cards: cards, current: current)
        window.makeFirstResponder(search)
        NSAccessibility.post(element: root, notification: .layoutChanged)
    }

    func dismiss(restoreFocus: Bool) {
        guard let window else { return }
        self.window = nil
        originalGroup = nil
        if Self.onscreen === self { Self.onscreen = nil }
        let focus = previousResponder, textSelection = previousTextSelection
        previousResponder = nil
        previousTextSelection = nil
        if containsResponder(window.firstResponder) { window.makeFirstResponder(nil) }
        NSLayoutConstraint.deactivate(attachmentConstraints)
        attachmentConstraints.removeAll()
        root.removeFromSuperview()
        for sibling in obscured.allObjects { sibling.setAccessibilityHidden(false) }
        obscured.removeAllObjects()
        if restoreFocus, let focus, (focus as? NSView)?.window === window || focus === window {
            window.makeFirstResponder(focus)
            if let textSelection, let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
               NSMaxRange(textSelection) <= editor.string.utf16.count {
                editor.setSelectedRange(textSelection)
            }
        }
        onCancel = nil
        onChoose = nil
        requestPreview = nil
        isPreviewSourceCurrent = nil
        resetPreviews()
        displayed.removeAll()
        cards.removeAll()
        byID.removeAll()
        searchNames.removeAll()
        tabsByThumbnail.removeAll()
        filteredIDs.removeAll()
        focusedID = nil
        currentID = nil
        grid.reloadData()
    }

    func stillOwnsGroup(of owner: NSWindow) -> Bool {
        guard window === owner else { return false }
        guard let group = owner.tabGroup, group.windows.count > 1 else { return true }
        return group === originalGroup && group.selectedWindow === owner
    }

    /// The window uses this at its first-responder boundary, including async focus requests from the covered tab.
    func allowsFirstResponder(_ responder: NSResponder?) -> Bool {
        window == nil || containsResponder(responder)
    }

    private func containsResponder(_ responder: NSResponder?) -> Bool {
        if let editor = responder as? NSTextView, editor.isFieldEditor { return editor.delegate === search }
        guard let view = responder as? NSView else { return false }
        return view === root || view.isDescendant(of: root)
    }

    func update(cards: [TabOverviewCard], current: Int) {
        guard cards != self.cards || current != currentID else { return }
        let newByID = Dictionary(uniqueKeysWithValues: cards.map { ($0.id, $0) })
        let changed = Set(byID.compactMap { newByID[$0.key]?.preview != $0.value.preview ? $0.key : nil })
        invalidatePreviews(changed)
        self.cards = cards
        byID = newByID
        searchNames = Dictionary(uniqueKeysWithValues: cards.map { ($0.id, $0.name + "\n" + $0.folder) })
        tabsByThumbnail.removeAll(keepingCapacity: true)
        for card in cards {
            for url in card.preview.thumbnailURLs { tabsByThumbnail[url, default: []].insert(card.id) }
        }
        currentID = current
        applyFilter(reconfigure: true, revealFocus: focusedID == nil)
    }

    @objc private func cancel() { onCancel?() }

    func controlTextDidChange(_ obj: Notification) { applySearch() }

    @objc private func applySearch() { applyFilter(reconfigure: false, revealFocus: true) }

    private func applyFilter(reconfigure: Bool, revealFocus: Bool) {
        let matches = TabOverviewModel.filtered(ids: cards.map(\.id), names: searchNames, query: search.stringValue)
        let next = TabOverviewModel.focus(in: matches, keeping: focusedID, current: currentID)
        if matches != filteredIDs {
            filteredIDs = matches
            grid.reloadData()
        } else if reconfigure {
            for (id, item) in displayed {
                if let card = byID[id] { configure(item, with: card) }
            }
        }
        empty.isHidden = !matches.isEmpty
        setFocus(next, reveal: revealFocus)
        schedulePreviews()
    }

    private func setFocus(_ id: Int?, reveal: Bool) {
        let changed = focusedID != id
        focusedID = id
        if let id, let index = filteredIDs.firstIndex(of: id) {
            let path = IndexPath(item: index, section: 0)
            grid.selectionIndexPaths = [path]
            if reveal {
                grid.layoutSubtreeIfNeeded()
                grid.scrollToItems(at: [path], scrollPosition: .nearestVerticalEdge)
            }
        } else {
            grid.selectionIndexPaths = []
        }
        if changed { NSAccessibility.post(element: grid, notification: .selectedChildrenChanged) }
    }

    private func updateColumns() {
        let width = floor(scroll.contentSize.width) - layout.sectionInset.left - layout.sectionInset.right
        guard width >= 1 else { return }
        let count = max(1, Int((width + Self.spacing) / (Self.minCardWidth + Self.spacing)))
        let itemWidth = floor((width - CGFloat(count - 1) * Self.spacing) / CGFloat(count))
        let size = CGSize(width: itemWidth, height: Self.cardHeight)
        guard size != layout.itemSize else { return }
        columns = count
        layout.itemSize = size
        layout.invalidateLayout()
    }

    /// Let the search field handle text editing and marked text. The overlay owns bare navigation keys everywhere.
    func handle(_ event: NSEvent) -> Bool {
        guard let window, event.type == .keyDown else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let responder = window.firstResponder
        let editor = responder as? NSTextView
        guard editor?.hasMarkedText() != true else { return false }
        if event.keyCode == 48, modifiers.isEmpty || modifiers == .shift {
            let controls = [search, grid, close] as [NSView]
            let current = controls.firstIndex { $0 === responder || $0 === (editor?.delegate as? NSView) } ?? 0
            let step = modifiers == .shift ? controls.count - 1 : 1
            for offset in 1..<controls.count {
                let next = (current + step * offset) % controls.count
                if window.makeFirstResponder(controls[next]) { break }
            }
            return true
        }
        if modifiers.isEmpty {
            if responder === close, [36, 49, 76].contains(event.keyCode) { return false }
            let move: TabOverviewModel.Move?
            switch event.keyCode {
            case 53:
                if !event.isARepeat { cancel() }
                return true
            case 36, 76:
                if !event.isARepeat, let id = focusedID { onChoose?(id) }
                return true
            case 123: move = .left
            case 124: move = .right
            case 125: move = .down
            case 126: move = .up
            default: move = nil
            }
            if let move {
                setFocus(TabOverviewModel.move(move, from: focusedID, in: filteredIDs, columns: columns), reveal: true)
                return true
            }
        }
        let hasText = event.characters?.unicodeScalars.contains {
            !CharacterSet.controlCharacters.contains($0) && !(0xf700...0xf8ff).contains($0.value)
        } == true
        guard modifiers.isDisjoint(with: [.command, .control]), editor?.delegate !== search,
              hasText || event.keyCode == 51 else { return false }
        if window.makeFirstResponder(search) { window.firstResponder?.keyDown(with: event) }
        return true
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { filteredIDs.count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: Self.itemID, for: path) as! TabOverviewItem
        if filteredIDs.indices.contains(path.item), let card = byID[filteredIDs[path.item]] { configure(item, with: card) }
        return item
    }

    private func configure(_ item: TabOverviewItem, with card: TabOverviewCard) {
        item.show(card, current: card.id == currentID, previews: previews[card.id]) { [weak self] in self?.onChoose?(card.id) }
    }

    func collectionView(_ collectionView: NSCollectionView, willDisplay item: NSCollectionViewItem,
                        forRepresentedObjectAt path: IndexPath) {
        guard window != nil, let item = item as? TabOverviewItem, let id = item.tabID else { return }
        displayed[id] = item
        schedulePreviews()
    }

    func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem,
                        forRepresentedObjectAt path: IndexPath) {
        guard let item = item as? TabOverviewItem, let id = item.tabID, displayed[id] === item else { return }
        invalidatePreviews([id])
        displayed[id] = nil
    }

    func thumbnailChanged(_ url: URL) {
        guard let ids = tabsByThumbnail[url] else { return }
        invalidatePreviews(ids)
        schedulePreviews()
    }

    func thumbnailSourcesInvalidated() {
        invalidatePreviews(Set(tabsByThumbnail.values.flatMap { $0 }))
        schedulePreviews()
    }

    private func invalidatePreviews(_ ids: Set<Int>) {
        if let loadingPreviewID, ids.contains(loadingPreviewID) { previewTask?.cancel() }
        for id in ids {
            if let removed = previews.removeValue(forKey: id) { previewBytes -= bytes(of: removed) }
            displayed[id]?.setPreviews(nil)
        }
    }

    static func applyMemoryPressure(_ level: MemoryPressure) {
        underPressure = level != .normal
        if underPressure { onscreen?.resetPreviews() }
        else { onscreen?.schedulePreviews() }
    }

    private func resetPreviews() {
        previewGeneration += 1
        previewTask?.cancel()
        previews.removeAll()
        previewBytes = 0
        for item in displayed.values { item.setPreviews(nil) }
    }

    private func schedulePreviews() {
        guard window != nil, !Self.underPressure, previewTask == nil, !schedulePending else { return }
        schedulePending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            schedulePending = false
            loadNextPreview()
        }
    }

    private func loadNextPreview() {
        guard let window, !Self.underPressure, previewTask == nil, let requestPreview, previewBytes < Self.previewByteLimit,
              let isPreviewSourceCurrent,
              let card = displayed.keys.compactMap({ byID[$0] }).filter({ $0.preview != .none && previews[$0.id] == nil })
                  .max(by: { previewPriority($0) < previewPriority($1) }) else { return }
        let generation = previewGeneration
        let width = layout.itemSize.width / CGFloat(card.preview.slots)
        let maxPixel = max(1, Int((max(width, TabOverviewItem.previewHeight) * window.backingScaleFactor).rounded(.up)))
        loadingPreviewID = card.id
        previewTask = Task(priority: .utility) { [weak self, weak window] in
            let result = await requestPreview(card, maxPixel)
            guard let self else { return }
            previewTask = nil
            loadingPreviewID = nil
            defer { schedulePreviews() }
            guard !Task.isCancelled, self.window === window, window != nil, generation == previewGeneration,
                  byID[card.id]?.preview == card.preview, let item = displayed[card.id] else { return }
            // An empty entry records a completed attempt even if the source or publication was revoked.
            // Only invalidation or a new preview snapshot should request this card again.
            previews[card.id] = []
            guard isPreviewSourceCurrent(card) else { return }
            let size = bytes(of: result.images)
            let accepted = size <= Self.previewByteLimit - previewBytes ? result.images : []
            @MainActor func publish() {
                if !accepted.isEmpty { self.previewBytes += size }
                self.previews[card.id] = accepted
                item.setPreviews(accepted)
            }
            if let publication = result.publication { publication.commitIfCurrent { publish() } }
            else { publish() }
        }
    }

    private func previewPriority(_ card: TabOverviewCard) -> (Int, Int, Int) {
        (card.id == focusedID ? 1 : 0, card.rank, -card.number)
    }

    private func bytes(of images: [CGImage?]) -> Int {
        images.compactMap { $0 }.reduce(0) { $0 + $1.bytesPerRow * $1.height }
    }

    #if DEBUG
    var headerIsHittable: Bool {
        guard let window, let content = window.contentView else { return false }
        let controls = [search, close] as [NSControl]
        return controls.allSatisfy { control in
            let frame = control.convert(control.bounds, to: nil)
            guard !frame.isEmpty, window.contentLayoutRect.contains(frame) else { return false }
            let center = NSPoint(x: frame.midX, y: frame.midY)
            let point = content.superview?.convert(center, from: nil) ?? center
            guard let hit = content.hitTest(point) else { return false }
            return hit === control || hit.isDescendant(of: control)
        }
    }

    var focusedCloseControl: Bool { window?.firstResponder === close }
    var focusedSearchControl: Bool {
        let responder = window?.firstResponder
        if let editor = responder as? NSTextView, editor.isFieldEditor { return editor.delegate === search }
        return responder === search
    }
    var filteredKinds: [TabOverviewCard.Kind] { filteredIDs.compactMap { byID[$0]?.kind } }
    var loadedPreviewBytes: Int { previewBytes }
    var loadedPreviewCount: Int { previews.values.flatMap { $0 }.compactMap { $0 }.count }
    var isPreviewWorkPending: Bool { previewTask != nil || schedulePending }

    func previewForBench(_ tab: Int) -> CGImage? { previews[tab]?.compactMap { $0 }.first }

    func updateSearchForBench(_ query: String) {
        search.stringValue = query
        applyFilter(reconfigure: false, revealFocus: true)
        root.layoutSubtreeIfNeeded()
    }
    #endif
}

@MainActor private final class TabOverviewCloseButton: NSButton {
    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]), [36, 49, 76].contains(event.keyCode) {
            if !event.isARepeat { performClick(nil) }
            return
        }
        super.keyDown(with: event)
    }
}

@MainActor private final class TabOverviewBackdrop: NSVisualEffectView {
    private let veil = NSView()
    var didLayout: (() -> Void)?

    init() {
        super.init(frame: .zero)
        appearance = NSAppearance(named: .darkAqua)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        setAccessibilityLabel("Tab Overview")
        veil.frame = bounds
        veil.wantsLayer = true
        veil.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        veil.autoresizingMask = [.width, .height]
        addSubview(veil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        didLayout?()
    }
}

@MainActor private final class TabOverviewItem: NSCollectionViewItem {
    static let previewHeight: CGFloat = 100
    private let button = TabOverviewCardButton()
    private let previewStack = NSStackView()
    private let left = TabOverviewPicture()
    private let right = TabOverviewPicture()
    private let name = NSTextField(labelWithString: "")
    private let folder = NSTextField(labelWithString: "")
    private let details = NSTextField(labelWithString: "")
    private var choose: (() -> Void)?
    private(set) var tabID: Int?

    override func loadView() {
        view = button
        button.target = self
        button.action = #selector(invoke)
        previewStack.orientation = .horizontal
        previewStack.distribution = .fillEqually
        previewStack.spacing = 4
        previewStack.addArrangedSubview(left)
        previewStack.addArrangedSubview(right)
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        folder.font = .systemFont(ofSize: 11)
        folder.textColor = .secondaryLabelColor
        details.font = .systemFont(ofSize: 11, weight: .medium)
        details.textColor = .secondaryLabelColor
        for label in [name, folder, details] {
            label.lineBreakMode = .byTruncatingMiddle
            label.setAccessibilityElement(false)
        }
        let content = NSStackView(views: [previewStack, name, folder, details])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 4
        content.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 9),
            content.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -9),
            content.topAnchor.constraint(equalTo: button.topAnchor, constant: 9),
            previewStack.heightAnchor.constraint(equalToConstant: Self.previewHeight),
            previewStack.widthAnchor.constraint(equalTo: content.widthAnchor),
            name.widthAnchor.constraint(equalTo: content.widthAnchor),
            folder.widthAnchor.constraint(equalTo: content.widthAnchor),
            details.widthAnchor.constraint(equalTo: content.widthAnchor),
        ])
    }

    override var isSelected: Bool {
        didSet {
            guard isViewLoaded else { return }
            button.selected = isSelected
        }
    }

    func show(_ card: TabOverviewCard, current: Bool, previews: [CGImage?]?, choose: @escaping () -> Void) {
        _ = view
        tabID = card.id
        self.choose = choose
        name.stringValue = card.name
        folder.stringValue = card.folder
        details.stringValue = "\(card.number) · \(card.kind.rawValue)" + (current ? " · Current" : "")
        button.setAccessibilityLabel(["\(card.number)", card.name, card.folder, card.kind.rawValue, current ? "Current tab" : ""]
            .filter { !$0.isEmpty }.joined(separator: ", "))
        button.toolTip = [card.name, card.folder].filter { !$0.isEmpty }.joined(separator: "\n")
        button.current = current
        button.selected = isSelected
        left.setSymbol(card.kind.symbol)
        right.setSymbol(card.kind.symbol)
        right.isHidden = card.preview.slots < 2
        setPreviews(previews)
    }

    func setPreviews(_ images: [CGImage?]?) {
        left.setImage(images?.first ?? nil)
        right.setImage(images?.dropFirst().first ?? nil)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        tabID = nil
        choose = nil
        setPreviews(nil)
    }

    @objc private func invoke() { choose?() }
}

@MainActor private final class TabOverviewCardButton: NSButton {
    var current = false { didSet { needsDisplay = true } }
    var selected = false {
        didSet {
            setAccessibilitySelected(selected)
            needsDisplay = true
        }
    }

    init() {
        super.init(frame: .zero)
        isBordered = false
        title = ""
        wantsLayer = true
        layer?.cornerRadius = 9
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        let accent = NSColor.controlAccentColor
        layer?.backgroundColor = (selected ? accent.withAlphaComponent(0.24) : NSColor.white.withAlphaComponent(0.08)).cgColor
        layer?.borderColor = (selected ? accent : current ? NSColor.labelColor.withAlphaComponent(0.75) : .clear).cgColor
        layer?.borderWidth = selected || current ? 2 : 0
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard super.hitTest(point) != nil else { return nil }
        return self
    }
}

@MainActor private final class TabOverviewPicture: NSView {
    private let picture = CALayer()
    private let placeholder = NSImageView()

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(false)
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.25).cgColor
        picture.contentsGravity = .resizeAspect
        layer?.addSublayer(picture)
        placeholder.contentTintColor = .secondaryLabelColor
        placeholder.symbolConfiguration = .init(pointSize: 26, weight: .regular)
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        addSubview(placeholder)
        NSLayoutConstraint.activate([
            placeholder.centerXAnchor.constraint(equalTo: centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.frame = bounds
        CATransaction.commit()
    }

    func setSymbol(_ symbol: String) { placeholder.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }

    func setImage(_ image: CGImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.contents = image
        placeholder.alphaValue = image == nil ? 1 : 0
        CATransaction.commit()
    }
}
