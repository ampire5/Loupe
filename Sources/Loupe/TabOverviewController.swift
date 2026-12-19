import AppKit
import HomeScreenModel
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
        case liveGrid(URL, String)
        case folderArtwork(URL)
        case folderCover([URL], revisions: [URL: FileStamp])
        case pdfCover(URL, savedView: String?)
        case pdfPage(page: Int, document: ObjectIdentifier, raster: ObjectIdentifier)

        var thumbnailURLs: [URL] {
            switch self {
            case .files(let urls, _, _), .folderCover(let urls, _): return urls
            case .pdfCover(let url, _): return [url]
            case .none, .folderArtwork, .liveGrid, .pdfPage: return []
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
    var pinned = false

    var searchText: String {
        let media: [URL]
        switch preview {
        case .files(let urls, _, _): media = urls
        case .pdfCover(let url, _): media = [url]
        case .none, .folderArtwork, .liveGrid, .folderCover, .pdfPage: media = []
        }
        // Cover photos represent folders. They aren't files open in those tabs.
        return ([name, folder] + media.map(ArchivePath.copyText)).joined(separator: "\n")
    }
}

struct TabOverviewPreviewResult: Sendable {
    var images: [CGImage?] = []
    var publication: TabOverviewThumbnailPublication? = nil
}

/// One reusable overlay over the selected viewer window. The actual tab stays selected until a card is invoked.
@MainActor final class TabOverviewController: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout, NSSearchFieldDelegate, NSDraggingSource {
    private typealias Overview = TabOverviewNavigation<Int>

    private static let tabDragType = NSPasteboard.PasteboardType("org.loupe.tab-overview-tab")
    private static let itemID = NSUserInterfaceItemIdentifier("TabOverviewItem")
    private static let spacing: CGFloat = 12
    private static let cardWidthRange = 190...400
    private static let defaultCardWidth = 280
    private static let cardWidthKey = "TabOverviewThumbnailWidth"
    private static let maxColumns = 5
    private static let cardMetadataHeight: CGFloat = 76
    // At 2x, about 16 square 500 px pictures, with a second slot charged separately on pair cards.
    private static let previewByteLimit = 16 * 1024 * 1024
    private static var underPressure = false
    private static weak var onscreen: TabOverviewController?

    private let root = TabOverviewBackdrop()
    private let search = NSSearchField(frame: .zero)
    private let close = TabOverviewCloseButton(frame: .zero)
    private let sizeSlider = TabOverviewSizeSlider()
    private let defaults: UserDefaults
    private var preferredCardWidth: CGFloat
    private var cardWidth: CGFloat = 280
    private var previewHeight: CGFloat = 140
    private let scroll = NSScrollView()
    private let grid = NSCollectionView()
    private let layout = TabOverviewFlowLayout()
    private let empty = NSTextField(labelWithString: "No matching tabs")
    private let reorderHint = NSTextField(labelWithString: "Clear the search to reorder tabs.")
    private var preferredGridWidth: NSLayoutConstraint!
    private var scrollTop: NSLayoutConstraint!
    private var scrollTopBelowHint: NSLayoutConstraint!
    private struct Drag {
        let id: Int
        let order: [Int]
        let token = UUID().uuidString
    }
    private var drag: Drag?
    private let obscured = NSHashTable<NSView>.weakObjects()
    private var attachmentConstraints: [NSLayoutConstraint] = []
    private weak var previousResponder: NSResponder?
    private var previousTextSelection: NSRange?
    private weak var originalGroup: NSWindowTabGroup?
    private(set) weak var window: NSWindow?
    private var currentID: Int?
    private var cards: [TabOverviewCard] = []
    private var byID: [Int: TabOverviewCard] = [:]
    private var orderedIDs: [Int] = []
    private var pinnedIDs = Set<Int>()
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
    private var onClose: ((Int) -> Void)?
    private var protectsPinnedTabs = false
    private var onTogglePin: ((Int) -> Void)?
    private var onMove: ((Int, Int, [Int]) -> Bool)?
    private var requestPreview: ((TabOverviewCard, Int) async -> TabOverviewPreviewResult)?
    private var isPreviewSourceCurrent: ((TabOverviewCard) -> Bool)?
    private var motionGeneration = 0
    private var isExiting = false
    private var transitionPicture: TabOverviewTransitionPicture?

    private var canAnimate: Bool {
        window?.occlusionState.contains(.visible) == true &&
            !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let storedWidth = defaults.integer(forKey: Self.cardWidthKey)
        preferredCardWidth = CGFloat(Self.cardWidthRange.contains(storedWidth) ? storedWidth : Self.defaultCardWidth)
        super.init()
        root.translatesAutoresizingMaskIntoConstraints = false
        let title = NSTextField(labelWithString: "Tab Overview")
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        search.placeholderString = "Search names, paths, and files"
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
        let sizeLabel = NSTextField(labelWithString: "Thumbnail Size")
        sizeLabel.font = .systemFont(ofSize: 11, weight: .medium)
        sizeLabel.textColor = .secondaryLabelColor
        sizeLabel.setAccessibilityElement(false)
        sizeSlider.controlSize = .small
        sizeSlider.minValue = Double(Self.cardWidthRange.lowerBound)
        sizeSlider.maxValue = Double(Self.cardWidthRange.upperBound)
        sizeSlider.doubleValue = Double(preferredCardWidth)
        sizeSlider.isContinuous = true
        sizeSlider.setAccessibilityLabel("Thumbnail Size")
        sizeSlider.target = self
        sizeSlider.action = #selector(changeThumbnailSize)

        layout.itemSize = NSSize(width: 1, height: 1)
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
        grid.setAccessibilityHelp("Press Space to pin or unpin the focused tab. Move it with Option-Shift-Left Arrow or Option-Shift-Right Arrow.")
        grid.registerForDraggedTypes([Self.tabDragType])
        scroll.documentView = grid
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        empty.textColor = .secondaryLabelColor
        reorderHint.textColor = .secondaryLabelColor
        reorderHint.isHidden = true

        for view in [title, search, close, sizeLabel, sizeSlider, scroll, empty, reorderHint] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        let header = NSLayoutGuide()
        root.addLayoutGuide(header)
        let preferredHeaderWidth = header.widthAnchor.constraint(equalToConstant: 460)
        // Keep these width preferences below AppKit's window-sizing priority.
        preferredHeaderWidth.priority = .defaultLow
        preferredGridWidth = scroll.widthAnchor.constraint(equalToConstant: preferredCardWidth + layout.sectionInset.left + layout.sectionInset.right)
        preferredGridWidth.priority = .defaultLow
        scrollTop = scroll.topAnchor.constraint(equalTo: sizeSlider.bottomAnchor, constant: 12)
        scrollTopBelowHint = scroll.topAnchor.constraint(equalTo: reorderHint.bottomAnchor, constant: 8)
        NSLayoutConstraint.activate([
            header.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            header.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -36),
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 32),
            header.bottomAnchor.constraint(equalTo: sizeSlider.bottomAnchor),
            preferredHeaderWidth,
            title.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            title.topAnchor.constraint(equalTo: header.topAnchor),
            close.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            close.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            search.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 10),
            search.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            search.trailingAnchor.constraint(equalTo: close.trailingAnchor),
            sizeSlider.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 9),
            sizeSlider.trailingAnchor.constraint(equalTo: search.trailingAnchor),
            sizeSlider.widthAnchor.constraint(equalToConstant: 104),
            sizeLabel.trailingAnchor.constraint(equalTo: sizeSlider.leadingAnchor, constant: -8),
            sizeLabel.centerYAnchor.constraint(equalTo: sizeSlider.centerYAnchor),
            reorderHint.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            reorderHint.topAnchor.constraint(equalTo: sizeSlider.bottomAnchor, constant: 8),
            scrollTop,
            scroll.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            scroll.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -32),
            preferredGridWidth,
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            empty.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 20),
        ])
        search.nextKeyView = grid
        grid.nextKeyView = sizeSlider
        sizeSlider.nextKeyView = close
        close.nextKeyView = search
    }

    func present(in window: NSWindow, cards: [TabOverviewCard], current: Int,
                 requestPreview: @escaping (TabOverviewCard, Int) async -> TabOverviewPreviewResult,
                 isPreviewSourceCurrent: @escaping (TabOverviewCard) -> Bool = { _ in true },
                 onChoose: @escaping (Int) -> Void, onCancel: @escaping () -> Void,
                 onClose: ((Int) -> Void)? = nil, onTogglePin: ((Int) -> Void)? = nil,
                 onMove: ((Int, Int, [Int]) -> Bool)? = nil,
                 protectsPinnedTabs: Bool = false) {
        guard self.window == nil, let content = window.contentView else { return }
        let layoutGuide = window.contentLayoutGuide as? NSLayoutGuide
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
        self.onClose = onClose
        self.protectsPinnedTabs = protectsPinnedTabs
        self.onTogglePin = onTogglePin
        self.onMove = onMove
        Self.onscreen = self
        search.stringValue = ""
        for sibling in content.subviews where !sibling.isAccessibilityHidden() {
            sibling.setAccessibilityHidden(true)
            obscured.add(sibling)
        }
        content.addSubview(root, positioned: .above, relativeTo: nil)
        attachmentConstraints = [
            root.topAnchor.constraint(equalTo: layoutGuide?.topAnchor ?? content.topAnchor),
            root.leadingAnchor.constraint(equalTo: layoutGuide?.leadingAnchor ?? content.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: layoutGuide?.trailingAnchor ?? content.trailingAnchor),
            root.bottomAnchor.constraint(equalTo: layoutGuide?.bottomAnchor ?? content.bottomAnchor),
        ]
        NSLayoutConstraint.activate(attachmentConstraints)
        // Install the final grid metrics before the first layout of the overlay.
        update(cards: cards, current: current)
        window.makeFirstResponder(search)
        NSAccessibility.post(element: root, notification: .layoutChanged)
        if canAnimate {
            root.alphaValue = 0.18
            animateBackdrop(to: 1, duration: 0.18)
        }
    }

    /// External lifecycle changes use dismiss directly so a closing or deselected window never waits for motion.
    func requestAnimatedCancel() {
        guard window != nil else { return }
        if isExiting {
            reverseExit()
            return
        }
        finishWithMotion(toward: currentID) { [weak self] in self?.onCancel?() }
    }

    private func choose(_ id: Int) {
        guard !isExiting else { return }
        finishWithMotion(toward: id) { [weak self] in self?.onChoose?(id) }
    }

    private func animateBackdrop(to opacity: CGFloat, duration: TimeInterval) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            root.animator().alphaValue = opacity
        }
    }

    private func finishWithMotion(toward id: Int?, action: @escaping () -> Void) {
        guard canAnimate, let host = root.superview else { action(); return }
        // Only already available previews are used. A switch never waits for a thumbnail or snapshots a live view.
        transitionPicture?.removeFromSuperview()
        transitionPicture = nil
        let duration = 0.23
        isExiting = true
        motionGeneration += 1
        let generation = motionGeneration
        if let id, let item = displayed[id], let images = previews[id], images.contains(where: { $0 != nil }) {
            let source = host.convert(item.pictureFrame, from: item.view)
            let destination = host.convert(root.bounds, from: root)
            let clip = host.convert(scroll.contentView.bounds, from: scroll.contentView)
            if !source.isEmpty, clip.contains(source), !destination.isEmpty {
                let picture = TabOverviewTransitionPicture(images: images)
                picture.frame = source
                host.addSubview(picture, positioned: .above, relativeTo: root)
                transitionPicture = picture
                picture.expand(from: source, to: destination, duration: duration)
            }
        }
        animateBackdrop(to: transitionPicture == nil ? 0.05 : 0.35, duration: duration)
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            guard let self, self.motionGeneration == generation, self.window != nil else { return }
            self.isExiting = false
            // Let the selected tab draw underneath the last preview before releasing it.
            let cover = self.transitionPicture
            self.transitionPicture = nil
            action()
            if let cover {
                if self.window == nil {
                    NSAnimationContext.runAnimationGroup { context in
                        context.duration = 0.11
                        cover.animator().alphaValue = 0
                    } completionHandler: { [weak cover] in
                        MainActor.assumeIsolated { cover?.removeFromSuperview() }
                    }
                } else { self.transitionPicture = cover }
            }
            // If the target disappeared during motion, the registry can leave the overview open.
            if self.window != nil { self.reverseExit() }
        }
    }

    private func reverseExit() {
        motionGeneration += 1
        isExiting = false
        let generation = motionGeneration
        let duration = 0.16
        if let picture = transitionPicture {
            picture.contract(duration: duration)
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self, weak picture] in
                guard let self, self.motionGeneration == generation else { return }
                picture?.removeFromSuperview()
                self.transitionPicture = nil
            }
        }
        animateBackdrop(to: 1, duration: duration)
    }

    func dismiss(restoreFocus: Bool) {
        guard let window else { return }
        self.window = nil
        motionGeneration += 1
        isExiting = false
        transitionPicture?.removeFromSuperview()
        transitionPicture = nil
        root.layer?.removeAllAnimations()
        root.alphaValue = 1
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
        onClose = nil
        protectsPinnedTabs = false
        onTogglePin = nil
        onMove = nil
        drag = nil
        requestPreview = nil
        isPreviewSourceCurrent = nil
        resetPreviews()
        displayed.removeAll()
        cards.removeAll()
        byID.removeAll()
        orderedIDs.removeAll()
        pinnedIDs.removeAll()
        searchNames.removeAll()
        tabsByThumbnail.removeAll()
        filteredIDs.removeAll()
        focusedID = nil
        currentID = nil
        grid.reloadData()
    }

    func stillOwnsGroup(of owner: NSWindow) -> Bool {
        guard window === owner, owner.tabGroup === originalGroup else { return false }
        guard let group = originalGroup, group.windows.count > 1 else { return true }
        return group.selectedWindow === owner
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
        orderedIDs.removeAll(keepingCapacity: true)
        pinnedIDs.removeAll(keepingCapacity: true)
        searchNames.removeAll(keepingCapacity: true)
        tabsByThumbnail.removeAll(keepingCapacity: true)
        for card in cards {
            orderedIDs.append(card.id)
            if card.pinned { pinnedIDs.insert(card.id) }
            searchNames[card.id] = card.searchText
            for url in card.preview.thumbnailURLs { tabsByThumbnail[url, default: []].insert(card.id) }
        }
        currentID = current
        applyFilter(reconfigure: true, revealFocus: focusedID == nil)
    }

    @objc private func cancel() { requestAnimatedCancel() }

    func controlTextDidChange(_ obj: Notification) { applySearch() }

    @objc private func applySearch() { applyFilter(reconfigure: false, revealFocus: true) }

    private func applyFilter(reconfigure: Bool, revealFocus: Bool) {
        let matches = Overview.filtered(ids: orderedIDs, query: search.stringValue) { searchNames[$0] }
        let closingIndex = focusedID.flatMap { id in
            reconfigure && byID[id] == nil ? filteredIDs.firstIndex(of: id) : nil
        }
        let next: Int?
        if let closingIndex, !matches.isEmpty {
            next = matches[min(closingIndex, matches.count - 1)]
        } else {
            next = Overview.focus(in: matches, keeping: focusedID, current: currentID)
        }
        let hidesTabs = cards.count > 1 && matches.count < cards.count
        if reorderHint.isHidden == hidesTabs {
            reorderHint.isHidden = !hidesTabs
            if hidesTabs {
                scrollTop.isActive = false
                scrollTopBelowHint.isActive = true
            } else {
                scrollTopBelowHint.isActive = false
                scrollTop.isActive = true
            }
        }
        let orderChanged = matches != filteredIDs
        if orderChanged {
            drag = nil
            filteredIDs = matches
            updatePreferredGridWidth()
            // The first presentation also resolves constraints attaching the backdrop.
            root.superview?.layoutSubtreeIfNeeded()
            grid.reloadData()
        } else if reconfigure {
            for (id, item) in displayed {
                if let card = byID[id] { configure(item, with: card) }
            }
        }
        empty.isHidden = !matches.isEmpty
        setFocus(next, reveal: (revealFocus && orderChanged) || next != focusedID)
        schedulePreviews()
    }

    private func setFocus(_ id: Int?, reveal: Bool) {
        let changed = focusedID != id
        focusedID = id
        if let id, let index = filteredIDs.firstIndex(of: id) {
            let path = IndexPath(item: index, section: 0)
            if grid.selectionIndexPaths != [path] { grid.selectionIndexPaths = [path] }
            if reveal {
                grid.layoutSubtreeIfNeeded()
                grid.scrollToItems(at: [path], scrollPosition: .nearestVerticalEdge)
            }
        } else {
            if !grid.selectionIndexPaths.isEmpty { grid.selectionIndexPaths = [] }
        }
        if changed { NSAccessibility.post(element: grid, notification: .selectedChildrenChanged) }
    }

    @objc private func changeThumbnailSize(_ sender: NSSlider) {
        guard !isExiting else { return }
        let width = sender.integerValue
        guard CGFloat(width) != preferredCardWidth else { return }
        preferredCardWidth = CGFloat(width)
        defaults.set(width, forKey: Self.cardWidthKey)
        updatePreferredGridWidth()
        root.layoutSubtreeIfNeeded()
        layout.invalidateLayout()
        setFocus(focusedID, reveal: true)
    }

    private func updatePreferredGridWidth() {
        let count = CGFloat(max(1, min(filteredIDs.count, Self.maxColumns)))
        preferredGridWidth.constant = count * preferredCardWidth + (count - 1) * Self.spacing
            + layout.sectionInset.left + layout.sectionInset.right
    }

    private func cardMetrics(in collectionView: NSCollectionView) -> (width: CGFloat, columns: Int, extraInset: CGFloat) {
        let inset = layout.sectionInset
        let contentInset = scroll.contentInsets
        let availableWidth = min(collectionView.bounds.width, scroll.contentSize.width)
            - inset.left - inset.right - contentInset.left - contentInset.right
        // Flow layout requires items to be strictly narrower than the available width.
        let width = max(1, ceil(availableWidth) - 1)
        let minimumWidth = floor(preferredCardWidth * 11 / 14)
        let availableColumns = Int((width + Self.spacing) / (minimumWidth + Self.spacing))
        let count = max(1, min(filteredIDs.count, Self.maxColumns, availableColumns))
        let spacing = CGFloat(count - 1) * Self.spacing
        let widthPerCard = min(preferredCardWidth, floor((width - spacing) / CGFloat(count)))
        let insetPerSide = (width - spacing - CGFloat(count) * widthPerCard) / 2
        return (widthPerCard, count, insetPerSide)
    }

    func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout,
                        insetForSectionAt section: Int) -> NSEdgeInsets {
        let inset = layout.sectionInset
        let extra = cardMetrics(in: collectionView).extraInset
        return NSEdgeInsets(top: inset.top, left: inset.left + extra, bottom: inset.bottom, right: inset.right + extra)
    }

    func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> NSSize {
        layout.lastMeasuredWidth = collectionView.bounds.width
        let metrics = cardMetrics(in: collectionView)
        columns = metrics.columns
        let height = max(80, floor(metrics.width / 2))
        if height != previewHeight {
            previewHeight = height
            for item in displayed.values { item.setPreviewHeight(height) }
        }
        cardWidth = metrics.width
        return NSSize(width: metrics.width, height: height + Self.cardMetadataHeight)
    }

    /// Let the search field handle text editing and marked text. The overlay owns bare navigation keys everywhere.
    func handle(_ event: NSEvent) -> Bool {
        guard let window, event.type == .keyDown else { return false }
        if isExiting {
            if event.keyCode == 53, !event.isARepeat { reverseExit() }
            return true
        }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let responder = window.firstResponder
        let editor = responder as? NSTextView
        guard editor?.hasMarkedText() != true else { return false }
        if event.keyCode == 48, modifiers.isEmpty || modifiers == .shift {
            let controls = [search, grid, sizeSlider, close] as [NSView]
            let current = controls.firstIndex { $0 === responder || $0 === (editor?.delegate as? NSView) } ?? 0
            let step = modifiers == .shift ? controls.count - 1 : 1
            for offset in 1..<controls.count {
                let next = (current + step * offset) % controls.count
                if window.makeFirstResponder(controls[next]) { break }
            }
            return true
        }
        if responder === sizeSlider, event.keyCode != 53 { return false }
        if responder === grid, modifiers == [.option, .shift], [123, 124].contains(event.keyCode) {
            if let id = focusedID, let index = filteredIDs.firstIndex(of: id) {
                _ = moveTab(id, toGap: index + (event.keyCode == 123 ? -1 : 2), in: filteredIDs)
            }
            return true
        }
        if modifiers.isEmpty {
            if responder === grid, event.keyCode == 49 {
                if !event.isARepeat, let id = focusedID { togglePin(id) }
                return true
            }
            if responder === grid, [51, 117].contains(event.keyCode) {
                if !event.isARepeat { closeFocusedTab() }
                return true
            }
            if responder === close, [36, 49, 76].contains(event.keyCode) { return false }
            let move: Overview.Move?
            switch event.keyCode {
            case 53:
                if !event.isARepeat { cancel() }
                return true
            case 36, 76:
                if !event.isARepeat, let id = focusedID { choose(id) }
                return true
            case 123: move = .left
            case 124: move = .right
            case 125: move = .down
            case 126: move = .up
            default: move = nil
            }
            if let move {
                setFocus(Overview.move(move, from: focusedID, in: filteredIDs, columns: columns), reveal: true)
                return true
            }
        }
        let hasText = event.characters?.unicodeScalars.contains {
            !CharacterSet.controlCharacters.contains($0) && !(0xf700...0xf8ff).contains($0.value)
        } == true
        guard modifiers.isDisjoint(with: [.command, .control]), responder !== search, editor?.delegate !== search,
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
        item.setPreviewHeight(previewHeight)
        item.show(card, current: card.id == currentID, previews: previews[card.id],
                  closeUnavailableReason: closeUnavailableReason(for: card),
                  choose: { [weak self] in self?.choose(card.id) },
                  close: { [weak self] in self?.requestClose(card.id) },
                  togglePin: { [weak self] in self?.togglePin(card.id) },
                  drag: { [weak self] view, event in self?.beginDrag(card.id, from: view, with: event) })
    }

    private func togglePin(_ id: Int) {
        guard !isExiting, filteredIDs.contains(id), let onTogglePin else { return }
        onTogglePin(id)
        if window != nil, filteredIDs.contains(id) { setFocus(id, reveal: true) }
    }

    private func closeUnavailableReason(for card: TabOverviewCard) -> String? {
        if cards.count <= 1 { return "This is the last tab in the window." }
        if protectsPinnedTabs && card.pinned { return "Unpin this tab to close it." }
        return nil
    }

    private func requestClose(_ id: Int) {
        guard !isExiting, let card = byID[id], closeUnavailableReason(for: card) == nil else { return }
        onClose?(id)
    }

    func closeFocusedTab() {
        if let focusedID { requestClose(focusedID) }
    }

    private var canReorderTabs: Bool { cards.count > 1 && filteredIDs.count == cards.count }

    private func canMoveTab(_ id: Int, toGap gap: Int, in order: [Int]) -> Bool {
        canReorderTabs && order == filteredIDs && Overview.canMove(id, toGap: gap, in: order, pinned: pinnedIDs)
    }

    private func moveTab(_ id: Int, toGap gap: Int, in order: [Int]) -> Bool {
        guard canMoveTab(id, toGap: gap, in: order),
              onMove?(id, gap, order) == true else { return false }
        setFocus(id, reveal: true)
        return true
    }

    private func beginDrag(_ id: Int, from view: NSView, with event: NSEvent) {
        guard canReorderTabs, onMove != nil, drag == nil, filteredIDs.contains(id), let window,
              stillOwnsGroup(of: window),
              let image = NSImage(systemSymbolName: "rectangle.on.rectangle", accessibilityDescription: "Move Tab")
        else { return }
        let drag = Drag(id: id, order: filteredIDs)
        self.drag = drag
        let payload = NSPasteboardItem()
        payload.setString(drag.token, forType: Self.tabDragType)
        let item = NSDraggingItem(pasteboardWriter: payload)
        let point = view.convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: point.x - 16, y: point.y - 16, width: 32, height: 32), contents: image)
        view.beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        drag = nil
    }

    private func currentDrag(_ info: NSDraggingInfo) -> Drag? {
        guard let drag, info.draggingSource as? TabOverviewController === self,
              info.draggingPasteboard.string(forType: Self.tabDragType) == drag.token else { return nil }
        return drag
    }

    func collectionView(_ collectionView: NSCollectionView, validateDrop draggingInfo: NSDraggingInfo,
                        proposedIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                        dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        guard let drag = currentDrag(draggingInfo) else { return [] }
        let path = proposedIndexPath.pointee as IndexPath
        guard path.count == 2, path.section == 0 else { return [] }
        var gap = path.item
        if dropOperation.pointee == .on, let frame = layout.layoutAttributesForItem(at: path)?.frame {
            let x = grid.convert(draggingInfo.draggingLocation, from: nil).x
            let trailing = grid.userInterfaceLayoutDirection == .rightToLeft ? x < frame.midX : x >= frame.midX
            if trailing { gap += 1 }
        }
        guard canMoveTab(drag.id, toGap: gap, in: drag.order) else { return [] }
        proposedIndexPath.pointee = IndexPath(item: gap, section: 0) as NSIndexPath
        dropOperation.pointee = .before
        return .move
    }

    func collectionView(_ collectionView: NSCollectionView, acceptDrop draggingInfo: NSDraggingInfo,
                        indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        guard dropOperation == .before, indexPath.count == 2, indexPath.section == 0,
              let drag = currentDrag(draggingInfo) else { return false }
        return moveTab(drag.id, toGap: indexPath.item, in: drag.order)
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
        let width = cardWidth / CGFloat(card.preview.slots)
        let maxPixel = max(1, Int((max(width, previewHeight) * window.backingScaleFactor).rounded(.up)))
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
        let controls = [search, sizeSlider, close] as [NSControl]
        return controls.allSatisfy { control in
            let frame = control.convert(control.bounds, to: nil)
            guard !frame.isEmpty, window.contentLayoutRect.contains(frame) else { return false }
            let center = NSPoint(x: frame.midX, y: frame.midY)
            let point = content.superview?.convert(center, from: nil) ?? center
            guard let hit = content.hitTest(point) else { return false }
            return hit === control || hit.isDescendant(of: control)
        }
    }

    var layoutFramesForBench: (bounds: NSRect, search: NSRect, firstCard: NSRect?) {
        root.layoutSubtreeIfNeeded()
        grid.layoutSubtreeIfNeeded()
        return (root.bounds, root.convert(search.bounds, from: search), cardFrameForBench(at: 0))
    }

    func cardFrameForBench(at index: Int) -> NSRect? {
        layout.layoutAttributesForItem(at: IndexPath(item: index, section: 0)).map { root.convert($0.frame, from: grid) }
    }

    var savedWidthForBench: Int { Int(preferredCardWidth) }

    func resizeThumbnailsForBench(to width: Int) {
        sizeSlider.integerValue = width
        sizeSlider.sendAction(sizeSlider.action, to: sizeSlider.target)
    }

    var focusedCloseControl: Bool { window?.firstResponder === close }
    var focusedSearchControl: Bool {
        let responder = window?.firstResponder
        if let editor = responder as? NSTextView, editor.isFieldEditor { return editor.delegate === search }
        return responder === search
    }
    var filteredKinds: [TabOverviewCard.Kind] { filteredIDs.compactMap { byID[$0]?.kind } }
    var filteredNumbersForBench: [Int] { filteredIDs.compactMap { byID[$0]?.number } }

    var searchEditorForBench: NSTextView? { search.currentEditor() as? NSTextView }
    func isPinnedForBench(_ id: Int) -> Bool { pinnedIDs.contains(id) }
    var explainsDisabledReorderForBench: Bool { !reorderHint.isHidden }

    func clickPinForBench(_ id: Int) -> Bool {
        root.layoutSubtreeIfNeeded()
        guard let index = filteredIDs.firstIndex(of: id),
              let item = grid.item(at: IndexPath(item: index, section: 0)) as? TabOverviewItem else { return false }
        item.performPinClickForBench()
        return true
    }

    func attemptDropForBench(_ id: Int, toGap gap: Int, from order: [Int]) -> Bool {
        moveTab(id, toGap: gap, in: order)
    }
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

@MainActor private final class TabOverviewFlowLayout: NSCollectionViewFlowLayout {
    var lastMeasuredWidth: CGFloat?

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        newBounds.width != lastMeasuredWidth || super.shouldInvalidateLayout(forBoundsChange: newBounds)
    }

    override func invalidationContext(forBoundsChange newBounds: NSRect) -> NSCollectionViewLayoutInvalidationContext {
        let context = super.invalidationContext(forBoundsChange: newBounds)
        if newBounds.width != lastMeasuredWidth, let flow = context as? NSCollectionViewFlowLayoutInvalidationContext {
            flow.invalidateFlowLayoutDelegateMetrics = true
        }
        return context
    }
}

@MainActor private final class TabOverviewSizeSlider: NSSlider {
    override var acceptsFirstResponder: Bool { true }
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

/// A single bounded layer tree, backed by the same card previews already held by the overview.
@MainActor private final class TabOverviewTransitionPicture: NSView {
    private let pictures: [CALayer]
    private var sourcePosition = CGPoint.zero
    private var sourceTransform = CATransform3DIdentity

    init(images: [CGImage?]) {
        pictures = images.map { image in
            let picture = CALayer()
            picture.contents = image
            picture.contentsGravity = .resizeAspect
            return picture
        }
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.95).cgColor
        layer?.cornerRadius = 5
        layer?.masksToBounds = true
        pictures.forEach { layer?.addSublayer($0) }
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let width = bounds.width / CGFloat(max(1, pictures.count))
        for (index, picture) in pictures.enumerated() {
            picture.frame = CGRect(x: width * CGFloat(index), y: 0, width: width, height: bounds.height)
        }
        CATransaction.commit()
    }

    func expand(from source: NSRect, to destination: NSRect, duration: TimeInterval) {
        // Lay out at the destination's aspect ratio. Compositor transforms interpolate only this layer tree.
        frame = destination
        layoutSubtreeIfNeeded()
        guard let layer else { return }
        sourcePosition = CGPoint(x: source.minX + source.width * layer.anchorPoint.x,
                                 y: source.minY + source.height * layer.anchorPoint.y)
        sourceTransform = CATransform3DMakeScale(source.width / destination.width,
                                                source.height / destination.height, 1)
        animate(from: sourcePosition, transform: sourceTransform, opacity: 1,
                to: layer.position, transform: CATransform3DIdentity, opacity: 1, duration: duration)
    }

    func contract(duration: TimeInterval) {
        guard let layer else { return }
        let visible = layer.presentation() ?? layer
        animate(from: visible.position, transform: visible.transform, opacity: visible.opacity,
                to: sourcePosition, transform: sourceTransform, opacity: 0, duration: duration)
    }

    private func animate(from start: CGPoint, transform startTransform: CATransform3D, opacity startOpacity: Float,
                         to end: CGPoint, transform endTransform: CATransform3D, opacity endOpacity: Float,
                         duration: TimeInterval) {
        let position = CABasicAnimation(keyPath: "position")
        position.fromValue = NSValue(point: start)
        position.toValue = NSValue(point: end)
        let scale = CABasicAnimation(keyPath: "transform")
        scale.fromValue = NSValue(caTransform3D: startTransform)
        scale.toValue = NSValue(caTransform3D: endTransform)
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = startOpacity
        opacity.toValue = endOpacity
        let animation = CAAnimationGroup()
        animation.animations = [position, scale, opacity]
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = false
        layer?.add(animation, forKey: "overviewExpansion")
    }
}

@MainActor private final class TabOverviewBackdrop: NSVisualEffectView {
    private let veil = NSView()

    init() {
        super.init(frame: .zero)
        appearance = NSAppearance(named: .darkAqua)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        setAccessibilityLabel("Tab Overview")
        veil.frame = bounds
        veil.wantsLayer = true
        veil.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.42).cgColor
        veil.autoresizingMask = [.width, .height]
        addSubview(veil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

}

@MainActor private final class TabOverviewItem: NSCollectionViewItem {
    private let button = TabOverviewCardButton()
    private let pinButton = NSButton()
    private let closeButton = NSButton()
    private let previewStack = NSStackView()
    private var previewHeightConstraint: NSLayoutConstraint!
    private let left = TabOverviewPicture()
    private let right = TabOverviewPicture()
    private let name = NSTextField(labelWithString: "")
    private let folder = NSTextField(labelWithString: "")
    private let details = NSTextField(labelWithString: "")
    private var choose: (() -> Void)?
    private var close: (() -> Void)?
    private var togglePin: (() -> Void)?
    private(set) var tabID: Int?

    override func loadView() {
        view = NSView()
        button.target = self
        button.action = #selector(invoke)
        pinButton.action = #selector(pinTab)
        closeButton.action = #selector(closeTab)
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close Tab")
        let actions = NSStackView(views: [pinButton, closeButton])
        actions.spacing = 4
        for control in [pinButton, closeButton] {
            control.bezelStyle = .accessoryBarAction
            control.imagePosition = .imageOnly
            control.target = self
            NSLayoutConstraint.activate([
                control.widthAnchor.constraint(equalToConstant: 24),
                control.heightAnchor.constraint(equalToConstant: 24),
            ])
        }
        button.translatesAutoresizingMaskIntoConstraints = false
        actions.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(button)
        view.addSubview(actions)
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            button.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            button.topAnchor.constraint(equalTo: view.topAnchor),
            button.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            actions.topAnchor.constraint(equalTo: view.topAnchor, constant: 13),
            actions.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -13),
        ])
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
        previewHeightConstraint = previewStack.heightAnchor.constraint(equalToConstant: 140)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 9),
            content.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -9),
            content.topAnchor.constraint(equalTo: button.topAnchor, constant: 9),
            previewHeightConstraint,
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

    func show(_ card: TabOverviewCard, current: Bool, previews: [CGImage?]?, closeUnavailableReason: String?,
              choose: @escaping () -> Void, close: @escaping () -> Void, togglePin: @escaping () -> Void,
              drag: @escaping (NSView, NSEvent) -> Void) {
        _ = view
        tabID = card.id
        self.choose = choose
        self.close = close
        self.togglePin = togglePin
        button.drag = drag
        name.stringValue = card.name
        folder.stringValue = card.folder
        details.stringValue = "\(card.number) · \(card.kind.rawValue)" + (current ? " · Current" : "")
        button.setAccessibilityLabel(["\(card.number)", card.name, card.folder, card.kind.rawValue,
                                      current ? "Current tab" : "", card.pinned ? "Pinned" : ""]
            .filter { !$0.isEmpty }.joined(separator: ", "))
        let pinAction = card.pinned ? "Unpin Tab" : "Pin Tab"
        pinButton.image = NSImage(systemSymbolName: card.pinned ? "pin.fill" : "pin", accessibilityDescription: pinAction)
        pinButton.setAccessibilityLabel("\(pinAction) — \(card.name)")
        pinButton.toolTip = "\(pinAction) (Space in the tab grid)"
        closeButton.setAccessibilityLabel("Close Tab — \(card.name)")
        closeButton.toolTip = closeUnavailableReason ?? "Close Tab"
        closeButton.isEnabled = closeUnavailableReason == nil
        button.toolTip = [card.name, card.folder].filter { !$0.isEmpty }.joined(separator: "\n")
        button.current = current
        button.selected = isSelected
        left.setSymbol(card.kind.symbol)
        right.setSymbol(card.kind.symbol)
        right.isHidden = card.preview.slots < 2
        setPreviews(previews)
    }

    var pictureFrame: NSRect { view.convert(previewStack.bounds, from: previewStack) }

    func setPreviewHeight(_ height: CGFloat) {
        _ = view
        previewHeightConstraint.constant = height
    }

    func setPreviews(_ images: [CGImage?]?) {
        left.setImage(images?.first ?? nil)
        right.setImage(images?.dropFirst().first ?? nil)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        tabID = nil
        choose = nil
        close = nil
        togglePin = nil
        button.drag = nil
        setPreviews(nil)
    }

    #if DEBUG
    func performPinClickForBench() { pinButton.performClick(nil) }
    #endif

    @objc private func invoke() { choose?() }
    @objc private func closeTab() { close?() }
    @objc private func pinTab() { togglePin?() }
}

@MainActor private final class TabOverviewCardButton: NSButton {
    private var pressedAt: NSPoint?
    var drag: ((NSView, NSEvent) -> Void)?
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

    // Keep the existing single-click card action, starting an AppKit drag only after pointer travel.
    override func mouseDown(with event: NSEvent) {
        pressedAt = event.locationInWindow
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressedAt, hypot(event.locationInWindow.x - pressedAt.x, event.locationInWindow.y - pressedAt.y) >= 5
        else { return }
        self.pressedAt = nil
        drag?(self, event)
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressedAt = nil }
        guard pressedAt != nil, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        performClick(nil)
    }
}

@MainActor private final class TabOverviewPicture: NSView {
    private let picture = CALayer()
    private let placeholder = NSImageView()
    private var symbol: String?
    private var displayedImage: CGImage?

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

    func setSymbol(_ symbol: String) {
        guard self.symbol != symbol else { return }
        self.symbol = symbol
        placeholder.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }

    func setImage(_ image: CGImage?) {
        guard displayedImage !== image else { return }
        displayedImage = image
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.contents = image
        placeholder.alphaValue = image == nil ? 1 : 0
        CATransaction.commit()
    }
}
