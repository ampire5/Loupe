import AppKit
import PDFKit
import UniformTypeIdentifiers
import CoreImage
import LoupeCore

/// One document open at a time across windows, independent of text search.
private actor PDFOpenWorker {
    func run<T: Sendable>(_ body: @Sendable () throws -> T) throws -> T {
        try Task.checkCancellation()
        return try body()
    }
}

/// Ownership moves once, from the loader to the main actor. Search uses its own document.
private struct LoadedPDF: @unchecked Sendable {
    let document: PDFDocument?
    let locked: Bool
    let revision: PDFSearchFileRevision

    init(url: URL, password: String) throws {
        let opened = try PDFSearchFileRevision.readStable(url) {
            let pdf = PDFDocument(url: url)
            try Task.checkCancellation()
            if let pdf, pdf.isLocked, !password.isEmpty { _ = pdf.unlock(withPassword: password) }
            try Task.checkCancellation()
            let locked = pdf?.isLocked == true
            let ready = !locked && (pdf?.pageCount ?? 0) > 0 ? pdf : nil
            _ = ready?.page(at: 0)?.bounds(for: .cropBox)
            return (document: ready, locked: locked)
        }
        document = opened.value.document
        locked = opened.value.locked
        revision = opened.revision
    }
}

private struct ReadingState: Codable, Equatable {
    var page: Int
    var scale: Double
    var fit: ZoomMode?
    var paired: Bool
    var continuous: Bool
    var book: Bool
    var rtl: Bool
    var trim: Bool
    var extras: PDFExtras?
    var protectPhotos: Bool?

    static func decode(_ view: String?) -> ReadingState? {
        guard let view, view.hasPrefix("pdf:") else { return nil }
        return try? JSONDecoder().decode(Self.self, from: Data(view.dropFirst(4).utf8))
    }

    var displayMode: PDFDisplayMode {
        paired ? (continuous ? .twoUpContinuous : .twoUp) : (continuous ? .singlePageContinuous : .singlePage)
    }
}

@MainActor final class PDFReaderView: NSView, NSSearchFieldDelegate {
    // AppKit can install a field editor before it asks the text-editing delegate about a change.
    private final class PageNumberField: NSTextField {
        weak var reader: PDFReaderView?

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            reader?.cancelLinkPreviewsForEditing()
            return true
        }

        override func selectText(_ sender: Any?) {
            reader?.cancelLinkPreviewsForEditing()
            super.selectText(sender)
        }

        override func mouseDown(with event: NSEvent) {
            reader?.cancelLinkPreviewsForEditing()
            super.mouseDown(with: event)
        }
    }

    private final class FindField: NSSearchField {
        weak var reader: PDFReaderView?

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            reader?.cancelLinkPreviewsForEditing()
            return true
        }

        override func selectText(_ sender: Any?) {
            reader?.cancelLinkPreviewsForEditing()
            super.selectText(sender)
        }

        override func mouseDown(with event: NSEvent) {
            reader?.cancelLinkPreviewsForEditing()
            super.mouseDown(with: event)
        }
    }

    private static let opener = PDFOpenWorker()
    let url: URL
    let thumbnailScope = UUID()
    let canvas = PDFView()
    private lazy var standardPageBreakMargins = canvas.pageBreakMargins
    private(set) lazy var navigation = PDFNavigation(reader: self)
    private let sidebar = NSButton()
    private let scrub = PDFScrubber()
    private var extras = PDFExtras()
    private(set) var paperColor = PDFPaperColor.original
    private var nightProtection: PDFNightProtection?
    private weak var paperClip: NSClipView?
    private var shownDarkPaper = false
    private lazy var paperFilter = CIFilter(name: "CIColorCube", parameters: [
        "inputCubeDimension": 17, "inputCubeData": Self.paperCube
    ])
    private let positions: FolderPositions?
    private let bookmarkPersistence: PDFBookmarkPersistence?
    private let documentBookmarks: PDFDocumentBookmarks
    private var bookmarkNameSheet: NSWindow?
    var isEditingBookmark: Bool { bookmarkNameSheet != nil }
    private var bookmarkReturn: PDFBookmarkPosition? {
        didSet { if (oldValue == nil) != (bookmarkReturn == nil) { navigation.updateFooter() } }
    }
    var canReturnFromBookmark: Bool { bookmarkReturn != nil }
    private let documentSearch = PDFSearchCoordinator()
    private var operation: Task<Void, Never>?
    private var tracking: NSTrackingArea?
    private var hidePanel: Task<Void, Never>?
    private var canvasEnd: NSLayoutConstraint!
    private var barEnd: NSLayoutConstraint!
    private var paneWidth: CGFloat { comparison == nil ? bounds.width : bounds.width / 2 }
    private var canPinSidebar: Bool { paneWidth >= 540 }
    private var leading: NSLayoutConstraint!
    private var region: PDFRegion?
    private var comparisonPicker: NSOpenPanel?
    private(set) var comparison: PDFReaderView?
    private weak var primary: PDFReaderView?
    private var sharesPrimaryBookmarks = false
    private var syncing = false
    private var dragInComparison = false
    private var suspended = false
    var mouseReader: PDFReaderView {
        guard let comparison, let window,
              comparison.frame.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) else { return self }
        return comparison
    }
    private var synchronized = true
    private var awaitingAnchor = false
    private var pendingAnchor: Task<Void, Never>?
    private var animated: Bool { !UserDefaults.standard.bool(forKey: "PDFDisableAnimation") }
    var bookmarks: Set<Int> { documentBookmarks.pages }
    var canEditBookmarks: Bool { documentBookmarks.canEdit && canvas.document != nil }
    var bookmarksAreLoading: Bool { documentBookmarks.isLoading }
    var locationBookmarks: [PDFLocationBookmark] {
        let count = canvas.document?.pageCount ?? 0
        return documentBookmarks.locations?.filter { $0.position.isValid(pageCount: count) } ?? []
    }
    var source: PDFSource { PDFSource(url: url, password: password.stringValue, rotations: extras.rotations) }
    private let number = PageNumberField(string: "")
    private let total = NSTextField(labelWithString: "")
    private let search = FindField()
    private let resultLabel = NSTextField(labelWithString: "")
    var makeCompanion: ((URL) -> PDFReaderView?)?
    var onViewChange: ((String) -> Void)?
    var onReadingPage: ((Int, Int) -> Void)?
    private var state: ReadingState
    private(set) var savedView: String
    private var restoring = true
    private let previews = PDFPreviews()
    private struct MarginVisit {
        let pages: [Int]
        let rotations: [Int?]
        let bounds: [Int: CGRect]
    }
    private var marginVisit: MarginVisit?
    let linkPreview = PDFLinkPreview()
    private var previewEscapeHeld = false
    private var linkPreviewsEnabled: Bool { !UserDefaults.standard.bool(forKey: "PDFDisableLinkPreviews") }
    private var isEditingText: Bool { window?.firstResponder is NSTextView }
    private var isPresented: Bool {
        !suspended && !pageCoverageCovered && !isHiddenOrHasHiddenAncestor
            && window?.isVisible == true && window?.isMiniaturized == false
    }
    var canPreviewLinks: Bool {
        !restoring && isPresented && window?.isKeyWindow == true
            && !isEditingBookmark && window?.attachedSheet == nil && !canvas.isHiddenOrHasHiddenAncestor
            && !isEditingText && linkPreviewsEnabled
    }
    var linkPreviewRevision: PDFSearchFileRevision? { searchRevision }
    var linkPreviewPassword: String { password.stringValue }
    private(set) var ignoresMargins: Bool
    private var centering = false
    private let password = NSSecureTextField()
    private let status = NSTextField(labelWithString: "Opening PDF…")
    private let bar = NSStackView()
    private let revealBar = NSButton()
    private var canvasTop: NSLayoutConstraint!
    private var controlInset: CGFloat { canvasTop.constant }

    @objc func toggleReadingControls() {
        guard canvas.document != nil, !canvas.isHidden else { return }
        let page = canvas.currentPage
        let position = page.map { anchor(on: $0) }
        let hiding = !bar.isHidden
        if hiding { focus() }
        bar.isHidden = hiding
        revealBar.isHidden = !hiding
        canvasTop.constant = hiding ? 0 : 40
        needsLayout = true
        layoutSubtreeIfNeeded()
        if let page, let position { place(position, on: page) }
    }
    private let more = NSButton()
    private let history = NSSegmentedControl()
    private let pages = NSSegmentedControl()
    private let layoutMode = NSSegmentedControl()
    private let continuousButton = NSButton()
    private let zoom = NSSegmentedControl()
    private let fits = NSSegmentedControl()
    private let matches = NSSegmentedControl()
    private var load: Task<Void, Never>?
    private var searchRevision: PDFSearchFileRevision?
    private let pageVisibility = PDFPageVisibility()
    private let pageCoverageLabel = NSTextField(labelWithString: "")
    private var pageCoverageCovered = false
    private var hit: PDFHit?
    private var query = ""
    private var recentSearches: [String] = [] {
        didSet { if oldValue != recentSearches { updateSearchMenu() } }
    }
    private struct SearchOrigin {
        let reading: ReadingState
        let navigationMode: PDFNavigation.Mode?
        let marginVisit: MarginVisit?
    }
    private var parkedSidebarMode: PDFNavigation.Mode?
    private var searchOrigin: SearchOrigin? {
        didSet { if (oldValue == nil) != (searchOrigin == nil) { navigation.updateFooter() } }
    }
    var canReturnToReading: Bool { searchOrigin != nil }
    private(set) var fitMode: ZoomMode?
    private(set) lazy var pointer = PDFPointer(reader: self)
    private var selectsText = false
    var onTabAction: ((KeyAction) -> Void)?
    var onTabOverviewPreviewChange: (() -> Void)?
    var tabOverviewPageImage: CGImage? { previews.tabOverviewImage(at: pageIndex) }
    var twoPages: Bool { canvas.displayMode == .twoUp || canvas.displayMode == .twoUpContinuous }
    private var scrolling: Bool { canvas.displayMode == .singlePageContinuous || canvas.displayMode == .twoUpContinuous }
    private var fitting = false
    var pageIndex: Int {
        guard let page = canvas.currentPage, let doc = canvas.document else { return state.page }
        let index = doc.index(for: page)
        return index == NSNotFound ? state.page : index
    }

    init(url: URL, view: String?, positions: FolderPositions? = nil,
         bookmarkPersistence: PDFBookmarkPersistence? = nil, sharedBookmarks: PDFDocumentBookmarks? = nil) {
        self.url = url
        self.positions = positions
        self.bookmarkPersistence = bookmarkPersistence
        let documentView = positions?.pdfView(for: url)
        let view = view ?? documentView
        let config = Settings.shared.config
        let data = view.flatMap { $0.hasPrefix("pdf:") ? $0.dropFirst(4) : nil } ?? ""
        let decoded = ReadingState.decode(view)
        // A session owns its position. The latest per-file extras supply only the legacy bookmark fallback.
        documentBookmarks = sharedBookmarks ?? PDFDocumentBookmarks.shared(
            for: url, in: positions, persistence: bookmarkPersistence, initial:
                view == documentView || documentView == nil ? decoded?.extras : ReadingState.decode(documentView)?.extras)
        state = decoded ?? ReadingState(page: Int(data) ?? 0, scale: 1, fit: .fit, paired: config.spread,
                                        continuous: true, book: config.spreadShift, rtl: config.spreadRightToLeft, trim: false)
        savedView = view ?? "pdf:0"
        ignoresMargins = state.trim
        extras = state.extras ?? PDFExtras()
        if extras.night { paperColor = state.protectPhotos == true ? .protected : .dark }
        super.init(frame: .zero)
        documentBookmarks.attach(self)
        wantsLayer = true
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        canvas.displaysAsBook = state.book
        canvas.displaysRTL = state.rtl
        previews.onReady = { [weak self] in
            guard let self else { return }
            previews.attach(to: canvas)
            onTabOverviewPreviewChange?()
        }
        previews.onClear = { [weak self] in self?.onTabOverviewPreviewChange?() }
        canvas.displayBox = .cropBox
        canvas.displaysPageBreaks = true
        configureDisplayMode(state.displayMode)
        canvas.isHidden = true
        makeToolbar()
        password.placeholderString = "Password"
        password.target = self
        password.action = #selector(openDocument)
        password.isHidden = true
        for view in [canvas, bar, status, password] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        scrub.owner = self
        scrub.target = self
        scrub.action = #selector(scrubPage)
        scrub.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrub)
        navigation.isHidden = true
        addSubview(navigation)
        revealBar.image = NSImage(systemSymbolName: "rectangle.topthird.inset.filled", accessibilityDescription: "Show PDF controls")
        revealBar.imagePosition = .imageOnly
        revealBar.bezelStyle = .toolbar
        revealBar.toolTip = "Show PDF controls (⌥⌘T)"
        revealBar.setAccessibilityLabel("Show PDF controls")
        revealBar.target = self
        revealBar.action = #selector(toggleReadingControls)
        revealBar.translatesAutoresizingMaskIntoConstraints = false
        revealBar.isHidden = true
        addSubview(revealBar)
        canvasTop = canvas.topAnchor.constraint(equalTo: topAnchor, constant: 40)
        canvasEnd = canvas.trailingAnchor.constraint(equalTo: trailingAnchor)
        barEnd = bar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10)
        leading = canvas.leadingAnchor.constraint(equalTo: leadingAnchor)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            barEnd,
            bar.topAnchor.constraint(equalTo: topAnchor), bar.heightAnchor.constraint(equalToConstant: 40),
            canvasTop, leading, canvasEnd,
            revealBar.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            revealBar.trailingAnchor.constraint(equalTo: canvas.trailingAnchor, constant: -16),
            revealBar.widthAnchor.constraint(equalToConstant: 32),
            revealBar.heightAnchor.constraint(equalToConstant: 28),
            canvas.bottomAnchor.constraint(equalTo: bottomAnchor),
            scrub.leadingAnchor.constraint(equalTo: canvas.leadingAnchor, constant: 10),
            scrub.trailingAnchor.constraint(equalTo: canvas.trailingAnchor, constant: -10),
            scrub.heightAnchor.constraint(equalToConstant: 24), scrub.bottomAnchor.constraint(equalTo: bottomAnchor, constant: 6),
            status.centerXAnchor.constraint(equalTo: centerXAnchor), status.centerYAnchor.constraint(equalTo: centerYAnchor),
            password.centerXAnchor.constraint(equalTo: centerXAnchor), password.widthAnchor.constraint(equalToConstant: 220),
            password.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 10)
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: .PDFViewPageChanged, object: canvas)
        NotificationCenter.default.addObserver(self, selector: #selector(scaleChanged), name: .PDFViewScaleChanged, object: canvas)
        NotificationCenter.default.addObserver(self, selector: #selector(updateHistory), name: .PDFViewChangedHistory, object: canvas)
        openDocument()
    }
    required init?(coder: NSCoder) { fatalError() }

    // Keep the toolbar state tied to PDFKit so menus, gestures and keyboard changes agree.
    private func makeToolbar() {
        bar.spacing = 7
        bar.detachesHiddenViews = true
        bar.isHidden = true
        func icon(_ name: String, _ label: String) -> NSImage {
            NSImage(systemSymbolName: name, accessibilityDescription: label)!
        }
        func group(_ control: NSSegmentedControl, _ name: String, _ items: [(String, String)],
                   _ action: Selector, mode: NSSegmentedControl.SwitchTracking = .momentary) {
            control.identifier = NSUserInterfaceItemIdentifier(name)
            control.setAccessibilityLabel(name)
            control.segmentCount = items.count
            control.trackingMode = mode
            control.setContentCompressionResistancePriority(.required, for: .horizontal)
            control.target = self
            control.action = action
            for (i, item) in items.enumerated() {
                if !item.0.isEmpty { control.setImage(icon(item.0, item.1), forSegment: i) }
                control.setToolTip(item.1, forSegment: i)
                control.setWidth(30, forSegment: i)
            }
            bar.addArrangedSubview(control)
        }
        more.image = icon("ellipsis.circle", "Reading options")
        more.imagePosition = .imageOnly
        more.target = self
        more.action = #selector(options(_:))
        more.bezelStyle = .accessoryBarAction
        more.toolTip = "Reading options"
        more.setAccessibilityLabel("Reading options")
        sidebar.image = icon("sidebar.left", "Page sidebar")
        sidebar.bezelStyle = .accessoryBarAction
        sidebar.toolTip = "Pages, contents, bookmarks and results (⌃⌘←)"
        sidebar.target = self
        sidebar.action = #selector(toggleSidebar)
        bar.addArrangedSubview(sidebar)
        bar.addArrangedSubview(more)
        group(history, "Reading history", [("chevron.backward", "Back to previous location"),
                                          ("chevron.forward", "Forward to next location")], #selector(historyStep))
        group(pages, "Pages", [("arrow.up", "Previous page"), ("arrow.down", "Next page")],
              #selector(pageStep))
        number.alignment = .center
        number.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        number.setAccessibilityLabel("Page number")
        number.toolTip = "Go to page (⌘L)"
        number.target = self
        number.reader = self
        number.action = #selector(jump)
        number.widthAnchor.constraint(equalToConstant: 50).isActive = true
        bar.addArrangedSubview(number)
        total.textColor = .secondaryLabelColor
        bar.addArrangedSubview(total)
        pageCoverageLabel.identifier = NSUserInterfaceItemIdentifier("PDFPageCoverage")
        pageCoverageLabel.font = .preferredFont(forTextStyle: .caption1)
        pageCoverageLabel.textColor = .secondaryLabelColor
        pageCoverageLabel.isHidden = true
        bar.addArrangedSubview(pageCoverageLabel)
        group(layoutMode, "Page layout", [("rectangle.portrait", "Single page"), ("book", "Two pages")],
              #selector(layoutPicked), mode: .selectOne)
        continuousButton.identifier = NSUserInterfaceItemIdentifier("Continuous")
        continuousButton.image = icon("rectangle.grid.1x2", "Continuous scrolling")
        continuousButton.imagePosition = .imageLeading
        continuousButton.title = "Continuous"
        continuousButton.bezelStyle = .rounded
        continuousButton.setButtonType(.pushOnPushOff)
        continuousButton.target = self
        continuousButton.action = #selector(continuous)
        continuousButton.toolTip = "Toggle continuous scrolling"
        continuousButton.setAccessibilityLabel("Continuous scrolling")
        bar.addArrangedSubview(continuousButton)
        group(zoom, "Zoom", [("minus.magnifyingglass", "Zoom out (⌘−)"), ("", "Actual size (⌘1)"),
                             ("plus.magnifyingglass", "Zoom in (⌘+)")], #selector(zoomPicked))
        zoom.setWidth(55, forSegment: 1)
        group(fits, "Fit", [("viewfinder", "Fit page (⌘0)"),
                            ("arrow.left.and.right.square", "Fit width (⌘2)"),
                            ("arrow.up.and.down.square", "Fit height")], #selector(fitPicked), mode: .selectOne)
        search.placeholderString = "Find in PDF"
        search.delegate = self
        search.reader = self
        search.target = self
        search.action = #selector(findNext)
        search.sendsWholeSearchString = true
        search.maximumRecents = 0
        updateSearchMenu()
        search.widthAnchor.constraint(greaterThanOrEqualToConstant: 105).isActive = true
        search.setContentHuggingPriority(.defaultLow, for: .horizontal)
        bar.addArrangedSubview(search)
        resultLabel.font = .preferredFont(forTextStyle: .caption1)
        resultLabel.textColor = .secondaryLabelColor
        resultLabel.isHidden = true
        bar.addArrangedSubview(resultLabel)
        group(matches, "Search results", [("chevron.up", "Previous match (⇧⌘G)"), ("chevron.down", "Next match (⌘G)")],
              #selector(matchStep))
        matches.isEnabled = false
        updateControls()
        fitToolbar()
    }

    override func setFrameSize(_ newSize: NSSize) {
        if frame.size != newSize { pointer.cancelLinkInteraction() }
        let resized = frame.width != newSize.width
        super.setFrameSize(newSize)
        if resized { updatePanes(); fitToolbar() }
    }

    /// Keep a usable Find field and the page number. Bring back whole groups in priority order.
    private func fitToolbar() {
        let gap = bar.spacing
        var space = paneWidth - 20 - 50 - 105 - more.intrinsicContentSize.width
            - total.intrinsicContentSize.width - 3 * gap
        if !resultLabel.isHidden { space -= resultLabel.intrinsicContentSize.width + gap }
        let buttonWidth = sidebar.intrinsicContentSize.width + gap
        sidebar.isHidden = space < buttonWidth + continuousButton.intrinsicContentSize.width + gap
        if !sidebar.isHidden { space -= buttonWidth }
        let hideTotal = space < 0
        if total.isHidden != hideTotal { total.isHidden = hideTotal }
        if hideTotal { space += total.intrinsicContentSize.width + gap }
        let position: NSControl.ImagePosition = paneWidth < 500 ? .imageOnly : .imageLeading
        if continuousButton.imagePosition != position { continuousButton.imagePosition = position }
        let coverageWidth = pageCoverageLabel.intrinsicContentSize.width + gap
        let readingWidth = pages.intrinsicContentSize.width + continuousButton.intrinsicContentSize.width + 2 * gap
        let showCoverage = !pageCoverageLabel.stringValue.isEmpty && paneWidth >= 540 && coverageWidth + readingWidth <= space
        if pageCoverageLabel.isHidden == showCoverage { pageCoverageLabel.isHidden = !showCoverage }
        if showCoverage { space -= coverageWidth }
        for item in [pages, continuousButton, layoutMode, history, zoom, fits, matches] as [NSControl] {
            let width = item.intrinsicContentSize.width + gap
            let hide = width > space
            if !hide { space -= width }
            if item.isHidden != hide { item.isHidden = hide }
        }
    }

    private func updateControls() {
        let layout = twoPages ? 1 : 0
        if layoutMode.selectedSegment != layout { layoutMode.selectedSegment = layout }
        let state: NSControl.StateValue = scrolling ? .on : .off
        if continuousButton.state != state { continuousButton.state = state }
        if (continuousButton.bezelColor != nil) != scrolling {
            continuousButton.bezelColor = scrolling ? .controlAccentColor : nil
        }
        updateZoom()
        setEnabled(pages, 0, canvas.canGoToPreviousPage)
        setEnabled(pages, 1, canvas.canGoToNextPage)
        updateHistory()
    }

    private func updateZoom() {
        let selected = switch fitMode {
        case .fit: 0
        case .fitWidth: 1
        case .fitHeight: 2
        default: -1
        }
        if fits.selectedSegment != selected { fits.selectedSegment = selected }
        let text = "\(Int((canvas.scaleFactor * 100).rounded()))%"
        if zoom.label(forSegment: 1) != text { zoom.setLabel(text, forSegment: 1) }
    }

    private func setEnabled(_ group: NSSegmentedControl, _ index: Int, _ enabled: Bool) {
        if group.isEnabled(forSegment: index) != enabled { group.setEnabled(enabled, forSegment: index) }
    }

    @objc private func updateHistory() {
        setEnabled(history, 0, canvas.canGoBack)
        setEnabled(history, 1, canvas.canGoForward)
    }

    @objc private func historyStep() {
        if history.selectedSegment == 0 { historyBack() } else { historyForward() }
    }
    @objc private func historyBack() { cancelMotion(); navigatePages { canvas.goBack(nil) }; focus() }
    @objc private func historyForward() { cancelMotion(); navigatePages { canvas.goForward(nil) }; focus() }
    @objc private func previous() { perform(.previous) }
    @objc private func next() { perform(.next) }
    @objc private func pageStep() { perform(pages.selectedSegment == 0 ? .previous : .next) }
    @objc private func layoutPicked() { display(pair: layoutMode.selectedSegment == 1, continuous: scrolling) }
    @objc private func zoomPicked() {
        switch zoom.selectedSegment {
        case 0: smaller()
        case 1: actualSize()
        default: larger()
        }
    }
    @objc private func fitPicked() {
        switch fits.selectedSegment {
        case 0: fitPage()
        case 1: fitWidth()
        default: fitHeight()
        }
    }
    @objc private func matchStep() { find(backwards: matches.selectedSegment == 0) }

    @objc private func openDocument() {
        pageVisibility.detach()
        updatePageCoverage(nil)
        cancelBookmarkEditing()
        bookmarkReturn = nil
        pointer.cancelLinkInteraction()
        load?.cancel()
        documentSearch.replaceDocument()
        clearSearchOwner()
        searchRevision = nil
        marginVisit = nil
        previews.resetDocument()
        nightProtection?.reset()
        refreshNightIfProtected()
        let key = password.stringValue
        load = Task(priority: .userInitiated) { [weak self, url] in
            let result = try? await Self.opener.run { try LoadedPDF(url: url, password: key) }
            guard !Task.isCancelled, let self else { return }
            guard let doc = result?.document else {
                if result?.locked == true {
                    status.stringValue = key.isEmpty ? "Enter the document password" : "Incorrect password. Try again."
                    password.isHidden = false
                    restoreLoadFocus(includePasswordEditor: true)
                } else { status.stringValue = "Couldn’t open this PDF." }
                return
            }
            searchRevision = result?.revision
            status.isHidden = true
            bar.isHidden = false
            canvas.isHidden = false
            layoutSubtreeIfNeeded()
            let target = min(max(0, state.page), doc.pageCount - 1)
            for (index, rotation) in extras.rotations where (0..<doc.pageCount).contains(index) {
                doc.page(at: index)?.rotation = rotation
            }
            canvas.document = doc
            scrub.maxValue = Double(doc.pageCount - 1)
            scrub.isEnabled = doc.pageCount > 1
            if extras.pinned {
                if canPinSidebar { showNavigation(.pages) }
                else { parkedSidebarMode = .pages }
            }
            applyNight()
            total.stringValue = "/ \(doc.pageCount)"
            fitToolbar()
            let saved = state
            if let mode = saved.fit { fit(mode) } else { setScale(saved.scale > 0 ? saved.scale : 1) }
            if target > 0, let page = doc.page(at: target) { canvas.go(to: page) }
            if let point = saved.extras?.anchor, let page = doc.page(at: target) {
                place(point, on: page)
            }
            restoring = false
            primary?.syncPosition()
            if let clip = canvas.documentView?.enclosingScrollView?.contentView {
                clip.postsBoundsChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(clipChanged),
                    name: NSView.boundsDidChangeNotification, object: clip)
            }
            if let positions, let revision = searchRevision {
                let count = doc.pageCount
                pageVisibility.attach(to: canvas, url: url, revision: revision, positions: positions,
                                      viewport: { [weak self] in
                                          guard let self, !restoring else { return nil }
                                          return readingViewport
                                      }, onCoverage: { [weak self] coverage in
                                          self?.updatePageCoverage(coverage, documentCount: count)
                                      })
                refreshPageCoveragePresentation()
            }
            changed()
            restoreLoadFocus(includePasswordEditor: true)
            password.isHidden = true
        }
    }

    func close() {
        pageVisibility.detach()
        cancelMotion()
        remember()
        restoring = true
        cancelBookmarkEditing()
        cancelComparisonPicker()
        bookmarkReturn = nil
        documentBookmarks.detach(self, in: positions)
        stopComparison()
        navigation.stop()
        Task(priority: .utility) { [thumbnailScope] in
            await PDFNavigationWorker.shared.discardThumbnails(for: thumbnailScope)
        }
        hidePanel?.cancel()
        documentSearch.close()
        clearSearchOwner()
        operation?.cancel()
        pendingAnchor?.cancel()
        scrub.hide()
        marginVisit = nil
        previews.resetDocument()
        nightProtection?.reset()
        load?.cancel()
        load = nil
        NotificationCenter.default.removeObserver(self)
        canvas.document = nil
        password.stringValue = ""
    }

    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { false }

    func focus() {
        guard let window else { return }
        if !canvas.isHidden { window.makeFirstResponder(canvas) }
        else if !password.isHidden { window.makeFirstResponder(password) }
        else { window.makeFirstResponder(self) }
    }

    // The reader itself stands in for its canvas during opening. If the user has left it,
    // a late result must not replace the first responder they chose.
    func restoreLoadFocus(includePasswordEditor: Bool = false) {
        guard isPresented, let window, window.isKeyWindow, window.attachedSheet == nil,
              let responder = window.firstResponder,
              responder === self || (includePasswordEditor
                && (responder === password || responder === password.currentEditor())) else { return }
        if canvas.document != nil { window.makeFirstResponder(canvas) }
        else if !password.isHidden { password.selectText(nil) }
    }

    func cancelMotion() { pointer.cancel(); comparison?.pointer.cancel() }

    func dismissNavigationProgress() {
        scrub.hide()
        comparison?.dismissNavigationProgress()
    }

    func follow(_ link: PDFAnnotation) {
        cancelMotion()
        guard let target = PDFLinkTarget(link) else { return }
        switch target {
        case .destination(let destination): navigatePages { canvas.go(to: destination) }
        case .action(let action): navigatePages { canvas.perform(action) }
        case .address(_, let action): canvas.perform(action)
        }
    }

    // Explicit navigation gives a brief page-position control. PDFKit's scrolling,
    // fitting, restoration and comparison sync update the page without revealing it.
    private func navigatePages(_ move: () -> Void) {
        let previous = pageIndex
        move()
        let current = pageIndex
        if current != previous, !restoring, isPresented {
            scrub.integerValue = current
            scrub.showAfterNavigation()
        }
    }

    private func remember() {
        guard !restoring, !fitting, canvas.document != nil, documentBookmarks.isCurrent else { return }
        if let page = canvas.currentPage, canvas.bounds.width > 0, canvas.bounds.height > 0 {
            extras.anchor = anchor(on: page)
        }
        documentBookmarks.copy(into: &extras)
        let current = readingState(page: pageIndex, extras: extras)
        guard current != state || !savedView.hasPrefix("pdf:{"),
              let data = try? JSONEncoder().encode(current) else { return }
        state = current
        savedView = "pdf:" + String(decoding: data, as: UTF8.self)
        if !sharesPrimaryBookmarks {
            documentBookmarks.recordReading(savedView) { positions?.recordPDF(savedView, for: url) }
            onViewChange?(savedView)
        }
    }

    private func readingState(page: Int, extras: PDFExtras) -> ReadingState {
        ReadingState(page: page, scale: canvas.scaleFactor, fit: fitMode,
                     paired: twoPages, continuous: scrolling, book: canvas.displaysAsBook,
                     rtl: canvas.displaysRTL, trim: ignoresMargins, extras: extras,
                     protectPhotos: paperColor == .protected ? true : nil)
    }

    func toggleRTL() {
        pointer.cancelLinkInteraction()
        canvas.displaysRTL.toggle()
        updateFit()
        remember()
    }

    func refreshPreviews() {
        refreshNightReaders()
        guard primary == nil, !suspended, !restoring, let window, window.isVisible, window.isKeyWindow || NSApp.keyWindow == nil,
              let doc = canvas.document, let revision = searchRevision else { return }
        let indices = spreadIndices
        let source = source
        previews.prepare(indices, count: doc.pageCount, source: source, revision: revision,
                         display: window.screen?.colorSpace?.cgColorSpace)
        previews.attach(to: canvas)
        previews.refine(indices, source: source, revision: revision, scale: canvas.scaleFactor, screen: window.screen)
        scheduleBacking()
    }

    #if DEBUG
    func hasPreview(_ index: Int) -> Bool { previews.tabOverviewImage(at: index) != nil }

    func hasMarginSample(_ index: Int) -> Bool {
        guard let revision = searchRevision else { return false }
        return previews.bounds(index, revision: revision, rotations: extras.rotations) != nil
    }

    func fittedMarginBounds(_ index: Int) -> CGRect {
        marginVisit?.bounds[index] ?? PDFMarginGuide.fullPage
    }

    func inspectedNightPageForBench(_ index: Int) -> PDFNightPageKind? {
        nightProtection?.inspectedPageForBench(index)
    }

    var nightInspectionPendingForBench: Bool { nightProtection?.pendingForBench ?? false }

    func clearNightBackingForBench() { previews.clear() }
    #endif

    func resumePreviews() {
        suspended = false
        refreshPageCoveragePresentation()
        updateSidebarBookmark()
        if parkedSidebarMode != nil { needsLayout = true }
        else if !navigation.isHidden { navigation.show(navigation.mode) }
        comparison?.resumePreviews()
        refreshPreviews()
    }

    func suspendPreviews() {
        suspended = true
        pageVisibility.setPresented(false)
        cancelBookmarkEditing()
        cancelComparisonPicker()
        pointer.cancelLinkInteraction()
        previews.clear()
        nightProtection?.suspend()
        navigation.stop()
        scrub.hide()
        comparison?.cancelMotion()
        comparison?.cancelSearch()
        comparison?.suspendPreviews()
    }

    func cancelNightInspection() {
        nightProtection?.suspend()
        comparison?.cancelNightInspection()
    }

    @objc private func scaleChanged() {
        defer { pageVisibility.layoutChanged() }
        pointer.cancelLinkInteraction()
        if !fitting { fitMode = nil; updateElasticity() }
        updateZoom()
        if !restoring, let revision = searchRevision {
            previews.refine(spreadIndices, source: source, revision: revision, scale: canvas.scaleFactor, screen: window?.screen)
        }
        scheduleBacking()
        refreshNightIfProtected()
        remember()
    }

    @objc private func changed() {
        defer { pageVisibility.layoutChanged() }
        pointer.cancelLinkInteraction()
        if number.currentEditor() == nil { number.stringValue = String(max(0, pageIndex) + 1) }
        if canvas.currentPage != nil { lockMargins(for: spreadIndices) }
        updateFit()
        updateControls()
        refreshPreviews()
        remember()
        if !restoring, let doc = canvas.document, canvas.currentPage != nil {
            syncPosition()
            scrub.integerValue = pageIndex
            updateSidebarBookmark()
            if !navigation.isHidden { navigation.select(pageIndex) }
            onReadingPage?(pageIndex, doc.pageCount)
        }
    }

    private var attachmentPending = false

    // PDFKit may replace the page layers after its page and zoom notifications.
    private func scheduleBacking() {
        guard !attachmentPending, !restoring else { return }
        attachmentPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            attachmentPending = false
            previews.attach(to: canvas)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        track(convert(event.locationInWindow, from: nil))
        pointer.hover(at: event.locationInWindow, pressedButtons: NSEvent.pressedMouseButtons)
    }

    override func mouseExited(with event: NSEvent) {
        pointer.cancelLinkInteraction()
        track(convert(event.locationInWindow, from: nil))
    }

    override func viewDidHide() {
        super.viewDidHide()
        pageVisibility.setPresented(false)
        nightProtection?.suspend()
        cancelBookmarkEditing()
        cancelComparisonPicker()
        pointer.cancelLinkInteraction()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        refreshPageCoveragePresentation()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshPageCoveragePresentation()
    }

    func setPageCoverageCovered(_ covered: Bool) {
        pageCoverageCovered = covered
        if covered { cancelComparisonPicker() }
        refreshPageCoveragePresentation()
        comparison?.setPageCoverageCovered(covered)
    }

    func refreshPageCoverageWindowVisibility() {
        refreshPageCoveragePresentation()
        comparison?.refreshPageCoverageWindowVisibility()
    }

    private func refreshPageCoveragePresentation() {
        pageVisibility.setPresented(window != nil && !suspended && !isHiddenOrHasHiddenAncestor && !pageCoverageCovered)
        pageVisibility.layoutChanged()
        refreshNightIfProtected()
    }

    private func updatePageCoverage(_ coverage: PDFPageCoverage?, documentCount: Int? = nil) {
        let count = coverage?.count ?? documentCount ?? 0
        let label = count > 0 ? "Shown \(coverage?.pages.count ?? 0) of \(count)" : ""
        guard pageCoverageLabel.stringValue != label else { return }
        pageCoverageLabel.stringValue = label
        fitToolbar()
    }
    private func updatePanes() {
        guard canvasEnd != nil else { return }
        let end = paneWidth - bounds.width
        if canvasEnd.constant != end {
            pointer.cancelLinkInteraction()
            canvasEnd.constant = end
            barEnd.constant = end - 10
        }
        let pin = extras.pinned && canPinSidebar
        if !pin, leading.constant > 0, extras.pinned, searchOrigin == nil, !navigation.isHidden {
            parkNavigation()
        }
        let width = min(220, max(184, bounds.width * 0.21))
        if leading.constant != (pin ? width : 0) {
            pointer.cancelLinkInteraction()
            leading.constant = pin ? width : 0
        }
    }

    override func layout() {
        super.layout()
        linkPreview.dismissIfLayoutChanged(in: self)
        let pin = leading.constant > 0
        let width = pin ? leading.constant : min(220, max(184, paneWidth * 0.21))
        let inset = pin ? 0.0 : 6.0
        navigation.frame = NSRect(x: inset, y: inset, width: width,
                                  height: max(0, bounds.height - controlInset - 2 * inset))
        navigation.layer?.cornerRadius = pin ? 0 : 12
        navigation.layer?.shadowOpacity = pin ? 0 : 0.24
        if pin, let mode = parkedSidebarMode, !suspended { revealNavigation(mode) }
        if let comparison { comparison.frame = CGRect(x: bounds.midX, y: 0, width: bounds.width / 2, height: bounds.height) }
        updateFit()
        pageVisibility.layoutChanged()
        refreshNightIfProtected()
    }

    private var spreadIndices: [Int] {
        let i = pageIndex
        guard twoPages, let doc = canvas.document else { return [i] }
        let other = (i % 2 == 0) != canvas.displaysAsBook ? i + 1 : i - 1
        return (0..<doc.pageCount).contains(other) ? [min(i, other), max(i, other)] : [i]
    }

    // A cold page starts with its full crop box. Raster arrivals can help a later visit or explicit
    // Fit, but this visit uses the same bounds for layout, fitting, zoom gestures and centering.
    private func lockMargins(for indices: [Int]) {
        guard ignoresMargins, let revision = searchRevision else { return }
        let rotations = indices.map { extras.rotations[$0] }
        guard marginVisit?.pages != indices || marginVisit?.rotations != rotations else { return }
        var bounds: [Int: CGRect] = [:]
        for index in indices {
            bounds[index] = previews.bounds(index, revision: revision, rotations: extras.rotations)
        }
        marginVisit = MarginVisit(pages: indices, rotations: rotations, bounds: bounds)
    }

    /// The document and its margins are both magnified by the clip view.
    private var readingRect: CGRect? {
        guard let doc = canvas.document, let view = canvas.documentView, canvas.currentPage != nil else { return nil }
        var result = CGRect.null
        let indices = spreadIndices
        lockMargins(for: indices)
        for index in indices {
            guard let page = doc.page(at: index) else { return nil }
            var rect = view.convert(canvas.convert(page.bounds(for: .cropBox), from: page), from: canvas)
            if ignoresMargins, let content = marginVisit?.bounds[index] {
                let y = view.isFlipped ? content.minY : 1 - content.maxY
                rect = CGRect(x: rect.minX + content.minX * rect.width, y: rect.minY + y * rect.height,
                              width: content.width * rect.width, height: content.height * rect.height)
            }
            result = result.union(rect)
        }
        return result.isEmpty ? nil : result
    }

    var pageTransform: ViewTransform? {
        guard let rect = readingRect, let clip = canvas.documentView?.enclosingScrollView?.contentView else { return nil }
        let margins = canvas.pageBreakMargins
        let box = clip.frame.size
        var width = rect.width + margins.left + margins.right
        if twoPages && scrolling && spreadIndices.count == 1 { width *= 2 }
        // AppKit round trips can put an integral fitted edge just above that integer at one zoom.
        // Keep the guide's size stable without rounding off any part of a fractional edge.
        let tolerance = ignoresMargins ? 0.000001 : 0
        let extent = CGSize(width: ceil(width - tolerance),
                            height: ceil(rect.height + margins.top + margins.bottom - tolerance))
        guard box.width > 0, box.height > 0 else { return nil }
        return ViewTransform(imageSize: extent, viewSize: box, mode: .actual(canvas.scaleFactor))
    }

    @objc private func clipChanged() {
        pointer.cancelLinkInteraction()
        alignFit()
        pageVisibility.layoutChanged()
        refreshNightIfProtected()
    }

    private func alignFit() {
        scheduleBacking()
        centerFit(explicit: false)
        guard !restoring, !fitting, !centering, !syncing else { return }
        syncPosition()
        guard !awaitingAnchor else { return }
        awaitingAnchor = true
        pendingAnchor = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self else { return }
            awaitingAnchor = false
            remember()
        }
    }

    private func centerFit(explicit: Bool) {
        guard !centering, !fitting, let fitMode, fitMode != .fill,
              let view = canvas.documentView, let scroll = view.enclosingScrollView,
              let rect = readingRect else { return }
        let clip = scroll.contentView
        let center = clip.convert(rect, from: view)
        var target = clip.bounds
        if fitMode != .fitHeight { target.origin.x = center.midX - target.width / 2 }
        // Continuous reading must still allow movement along the sequence of pages.
        if (!scrolling || explicit) && fitMode != .fitWidth { target.origin.y = center.midY - target.height / 2 }
        let point = clip.constrainBoundsRect(target).origin
        guard abs(point.x - clip.bounds.minX) > 0.01 || abs(point.y - clip.bounds.minY) > 0.01 else { return }
        centering = true
        clip.scroll(to: point)
        scroll.reflectScrolledClipView(clip)
        centering = false
    }

    private func updateElasticity() {
        guard let scroll = canvas.documentView?.enclosingScrollView else { return }
        scroll.horizontalScrollElasticity = fitMode == .fitWidth || fitMode == .fit ? .none : .automatic
        scroll.verticalScrollElasticity = !scrolling && (fitMode == .fitHeight || fitMode == .fit) ? .none : .automatic
    }

    private func updateFit() {
        guard !fitting, let fitMode, let transform = pageTransform else { return }
        let scale = transform.withMode(fitMode).scale
        fitting = true
        if abs(scale - canvas.scaleFactor) > 0.0001 { canvas.scaleFactor = scale }
        fitting = false
        alignFit()
        remember()
    }

    private func fit(_ mode: ZoomMode, refreshMargins: Bool = false) {
        cancelMotion()
        if refreshMargins { marginVisit = nil }
        canvas.autoScales = false
        fitMode = mode
        updateElasticity()
        updateFit()
        centerFit(explicit: true)
        updateControls()
    }

    func setScale(_ value: CGFloat) {
        fitMode = nil
        updateElasticity()
        canvas.autoScales = false
        canvas.scaleFactor = value
        updateZoom()
        remember()
    }

    @objc private func options(_ sender: NSButton) {
        let menu = NSMenu()
        if pageCoverageLabel.isHidden, !pageCoverageLabel.stringValue.isEmpty {
            menu.addItem(withTitle: pageCoverageLabel.stringValue, action: nil, keyEquivalent: "").isEnabled = false
            menu.addItem(.separator())
        }
        func add(_ title: String, _ action: Selector, checked: Bool = false) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.state = checked ? .on : .off
        }
        add("Hide PDF Controls (⌥⌘T)", #selector(toggleReadingControls))
        add("Show Page Sidebar", #selector(toggleSidebar), checked: !navigation.isHidden)
        add("Table of Contents", #selector(contents))
        add("Bookmarks", #selector(showMarks))
        if canEditBookmarks {
            add(bookmarks.contains(pageIndex) ? "Remove Bookmark" : "Bookmark Page (⌘D)", #selector(toggleBookmark))
            add("Add Location Bookmark…", #selector(addLocationBookmark))
        }
        if canReturnFromBookmark { add("Return from Bookmark", #selector(returnFromBookmark)) }
        navigation.addSelectedBookmarkActions(to: menu)
        add("Search Results", #selector(showResults))
        if canReturnToReading { add("Return to Reading", #selector(returnToReading)) }
        if linkPreviewsEnabled { add("Preview Visible Link", #selector(previewVisibleLink)) }
        add("Link Previews", #selector(toggleLinkPreviews), checked: linkPreviewsEnabled)
        menu.addItem(.separator())
        let paperMenu = NSMenu(title: "Paper Color")
        for color in PDFPaperColor.allCases {
            let item = paperMenu.addItem(withTitle: color.title, action: #selector(choosePaperColor(_:)), keyEquivalent: "")
            item.target = self
            item.tag = color.rawValue
            item.state = paperColor == color ? .on : .off
            if color == .protected {
                item.toolTip = "If a visible page has images or uncertain content, all visible pages keep their original colors."
            }
        }
        let paper = menu.addItem(withTitle: "Paper Color", action: nil, keyEquivalent: "")
        paper.submenu = paperMenu
        add("Animate Page Turns", #selector(toggleAnimation), checked: animated)
        add("Rotate Page Clockwise", #selector(rotatePage))
        add("Recognize Text on Page…", #selector(recognize))
        add("Copy Area as Image…", #selector(copyArea))
        add("Export Selected Pages as PDF…", #selector(exportPDF))
        add("Export Selected Pages as PNG…", #selector(exportPNG))
        if primary == nil {
            add(comparison == nil ? "Compare with PDF…" : "Close Comparison", #selector(compare))
            if comparison != nil { add("Synchronize Scrolling", #selector(toggleSync), checked: synchronized) }
        } else { add("Close Comparison", #selector(compare)) }
        menu.addItem(.separator())
        if pages.isHidden {
            add("Previous Page", #selector(previous))
            add("Next Page", #selector(next))
        }
        if matches.isHidden && matches.isEnabled {
            add("Previous Match", #selector(findPrevious))
            add("Next Match", #selector(findNext))
        }
        if canvas.canGoBack { add("Back to Previous Location", #selector(historyBack)) }
        if canvas.canGoForward { add("Forward to Next Location", #selector(historyForward)) }
        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        add("Pan with Mouse", #selector(hand), checked: !selectsText)
        add("Select Text (⌥-drag)", #selector(textTool), checked: selectsText)
        menu.addItem(.separator())
        add("Continuous Scrolling", #selector(continuous), checked: scrolling)
        add("Single Page", #selector(single), checked: !twoPages)
        add("Two Pages", #selector(spread), checked: twoPages)
        menu.addItem(.separator())
        add("Ignore Page Margins", #selector(toggleTrim), checked: ignoresMargins)
        add("Fit Page", #selector(fitPage), checked: fitMode == .fit)
        add("Fit Width", #selector(fitWidth), checked: fitMode == .fitWidth)
        add("Fit Height", #selector(fitHeight), checked: fitMode == .fitHeight)
        add("Fill", #selector(fill), checked: fitMode == .fill)
        add("Actual Size", #selector(actualSize))
        add("Zoom In", #selector(larger))
        add("Zoom Out", #selector(smaller))
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY), in: sender)
    }

    @objc func previewVisibleLink() {
        guard canPreviewLinks else { return }
        let viewport = readingViewport
        for page in canvas.visiblePages {
            if let link = page.annotations.first(where: { annotation in
                viewport.intersects(canvas.convert(annotation.bounds, from: page))
                    && PDFLinkTarget(annotation)?.canPreview == true
            }) {
                linkPreview.show(link, mode: .keyboard, in: self)
                return
            }
        }
        NSSound.beep()
    }

    @objc private func toggleLinkPreviews() {
        let wasEnabled = linkPreviewsEnabled
        (primary ?? self).cancelMotion()
        UserDefaults.standard.set(wasEnabled, forKey: "PDFDisableLinkPreviews")
    }

    @objc func toggleTrim() {
        ignoresMargins.toggle()
        fit(fitMode ?? .fit, refreshMargins: true)
    }

    @objc private func hand() { cancelMotion(); selectsText = false; focus() }
    @objc private func textTool() { cancelMotion(); selectsText = true; focus() }

    private func configureDisplayMode(_ mode: PDFDisplayMode) {
        let standard = standardPageBreakMargins
        canvas.displayMode = mode
        // Keep the vertical separation between spreads. PDFKit places pages
        // at the center of document-wide columns in continuous two-up mode;
        // zero horizontal margins remove its extra gutter on equal-width rows.
        canvas.pageBreakMargins = mode == .twoUpContinuous
            ? NSEdgeInsets(top: standard.top, left: 0, bottom: standard.bottom, right: 0)
            : standard
        // The margin setter updates its property without invalidating the
        // existing column frames. Fit and hit testing must see the new geometry.
        if canvas.document != nil { canvas.layoutDocumentView() }
    }

    private func display(pair: Bool, continuous: Bool) {
        cancelMotion()
        let page = canvas.currentPage, mode = fitMode, scale = canvas.scaleFactor
        configureDisplayMode(pair ? (continuous ? .twoUpContinuous : .twoUp)
                                  : (continuous ? .singlePageContinuous : .singlePage))
        if let page { canvas.go(to: page) }
        if let mode { fit(mode) } else { setScale(scale); updateControls() }
        refreshPreviews()
        remember()
    }

    @objc private func continuous() { display(pair: twoPages, continuous: !scrolling) }
    @objc private func single() { display(pair: false, continuous: scrolling) }
    @objc private func spread() { display(pair: true, continuous: scrolling) }
    @objc func fitPage() { fit(.fit, refreshMargins: true) }
    @objc func fitWidth() { fit(.fitWidth, refreshMargins: true) }
    @objc private func fitHeight() { fit(.fitHeight, refreshMargins: true) }
    @objc private func fill() { fit(.fill, refreshMargins: true) }
    @objc func actualSize() { cancelMotion(); setScale(1) }
    @objc private func larger() { zoomStep(1) }
    @objc private func smaller() { zoomStep(-1) }

    func zoomStep(_ steps: Int) {
        cancelMotion()
        if let transform = pageTransform { setScale(transform.zoomedStep(steps).scale) }
    }

    static let actions: Set<KeyAction> = [
        .next, .previous, .first, .last, .toggleSpread, .shiftSpread, .fit, .fitWidth, .fitHeight, .fill,
        .actual100, .actual200, .actual400, .toggleFitActual, .zoomIn, .zoomOut,
        .panLeft, .panRight, .panUp, .panDown, .browse, .back, .home, .toggleFullScreen, .showTabOverview
    ]

    @discardableResult func perform(_ action: KeyAction) -> Bool {
        if action == .showTabOverview, let onTabAction {
            onTabAction(action)
            return true
        }
        guard Self.actions.contains(action), canvas.document != nil else { return false }
        cancelMotion()
        switch action {
        case .toggleSpread: display(pair: !twoPages, continuous: scrolling)
        case .shiftSpread:
            let page = canvas.currentPage
            canvas.displaysAsBook.toggle()
            if let page { canvas.go(to: page) }
            updateFit()
            refreshPreviews()
            remember()
        case .fit: fitPage()
        case .fitWidth: fitWidth()
        case .fitHeight: fitHeight()
        case .fill: fill()
        case .actual100: actualSize()
        case .actual200: setScale(2)
        case .actual400: setScale(4)
        case .toggleFitActual:
            if fitMode == nil && abs(canvas.scaleFactor - 1) < 0.0001 { fitPage() } else { actualSize() }
        case .zoomIn: larger()
        case .zoomOut: smaller()
        case .previous: turn(forward: false)
        case .next: turn(forward: true)
        case .first: navigatePages { canvas.goToFirstPage(nil) }
        case .last: navigatePages { canvas.goToLastPage(nil) }
        case .panLeft: pointer.pan(x: canvas.bounds.width / 10, y: 0)
        case .panRight: pointer.pan(x: -canvas.bounds.width / 10, y: 0)
        case .panUp: pointer.pan(x: 0, y: -canvas.bounds.height / 10)
        case .panDown: pointer.pan(x: 0, y: canvas.bounds.height / 10)
        case .browse, .back, .home: onTabAction?(action)
        case .toggleFullScreen: window?.toggleFullScreen(nil)
        default: return false
        }
        return true
    }

    @objc private func jump() {
        cancelMotion()
        if let doc = canvas.document, let value = Int(number.stringValue), (1...doc.pageCount).contains(value),
           let page = doc.page(at: value - 1) { navigatePages { canvas.go(to: page) } }
        else { NSSound.beep() }
        focus()
        changed()
    }

    private func updateSearchMenu() {
        // The reader owns the list so AppKit never autosaves terms across documents.
        let menu = NSMenu()
        if recentSearches.isEmpty {
            menu.addItem(withTitle: "No Recent Searches", action: nil, keyEquivalent: "")
        } else {
            for term in recentSearches {
                let item = menu.addItem(withTitle: term, action: #selector(repeatRecentSearch(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = term
            }
            menu.addItem(.separator())
            let clear = menu.addItem(withTitle: "Clear Recent Searches", action: #selector(clearRecentSearches), keyEquivalent: "")
            clear.target = self
        }
        search.searchMenuTemplate = menu
    }

    @objc private func repeatRecentSearch(_ item: NSMenuItem) {
        guard let term = item.representedObject as? String, recentSearches.contains(term) else { return }
        focus()
        search.stringValue = term
        find(backwards: false)
    }

    @objc private func clearRecentSearches() { recentSearches.removeAll() }

    private func clearSearchOwner() {
        parkedSidebarMode = nil
        searchOrigin = nil
        clearRecentSearches()
        search.stringValue = ""
        resetSearch()
    }

    private func cancelLinkPreviewsForEditing() {
        let owner = primary ?? self
        owner.pointer.cancelLinkInteraction()
        owner.comparison?.pointer.cancelLinkInteraction()
    }

    func controlTextDidChange(_ obj: Notification) {
        resetSearch()
    }

    private func resetSearch() {
        if !query.isEmpty {
            documentSearch.cancel()
            query = ""
            navigation.updateResults([], reset: true, searching: false)
        }
        clearMatchStatus()
        hit = nil
        matches.isEnabled = !search.stringValue.isEmpty
        canvas.clearSelection()
    }

    @objc private func findPrevious() { find(backwards: true) }
    @objc private func findNext() { find(backwards: false) }

    private func find(backwards: Bool) {
        let term = search.stringValue
        guard !term.isEmpty else { resetSearch(); return }
        guard isPresented, !restoring, let doc = canvas.document, let searchRevision else { return }
        captureSearchOrigin()
        recentSearches = PDFSearchReturn.record(term, recent: recentSearches, limit: 12)
        matches.isEnabled = true
        resultLabel.stringValue = "Searching…"
        resultLabel.isHidden = false
        fitToolbar()
        if term == query {
            documentSearch.next(source: source, from: pageIndex, after: hit, backwards: backwards)
        } else {
            hit = nil
            query = term
            navigation.updateResults([], reset: true, searching: true)
            if canPinSidebar { showResults() }
            documentSearch.start(source: source, revision: searchRevision, pageCount: doc.pageCount,
                                 term: term, from: pageIndex, backwards: backwards,
                                 onMatch: { [weak self] in self?.showMatch($0) },
                                 onList: { [weak self] in self?.showMatchList($0) })
        }
    }

    private func showMatch(_ result: PDFSearchResponse) {
        guard isPresented, !restoring else { return }
        switch result {
        case let .match(hit):
            guard let page = canvas.document?.page(at: hit.page), let selection = page.selection(for: hit.range) else {
                showMatch(.finished(.unavailable))
                return
            }
            resultLabel.isHidden = true
            navigateToSearchHit(hit, selection: selection)
        case let .finished(status):
            switch status {
            case .noMatches: resultLabel.stringValue = "No matches"
            case .noText: resultLabel.stringValue = "No searchable text"
            case .unavailable:
                resultLabel.stringValue = "Couldn’t search this PDF."
            }
            resultLabel.isHidden = false
            NSSound.beep()
        }
        fitToolbar()
    }

    private func showMatchList(_ update: PDFSearchListUpdate) {
        switch update {
        case let .rows(rows):
            navigation.updateResults(rows, searching: true)
        case .paused:
            navigation.updateResults([], searching: false)
            if !navigation.results.isEmpty { offerMoreResults() }
        case let .resumed(reset):
            navigation.nextResults = nil
            navigation.updateResults([], reset: reset, searching: true)
        case let .finished(more):
            navigation.updateResults([], searching: false)
            if more { offerMoreResults() }
        }
    }

    private func offerMoreResults() {
        navigation.nextResults = { [weak self] in
            guard let self, !suspended, canvas.document != nil else { return }
            documentSearch.continueList(source: source)
        }
    }

    func cancelSearch() {
        documentSearch.pause()
        hit = nil
        clearMatchStatus()
    }

    private func captureSearchOrigin() {
        guard searchOrigin == nil, !suspended, !restoring, let doc = canvas.document,
              canvas.bounds.width > 0, canvas.bounds.height > 0 else { return }
        let uncovered = readingViewport
        let viewport = uncovered.isEmpty ? canvas.bounds : uncovered
        let center = CGPoint(x: viewport.midX, y: viewport.midY)
        // In a spread, the page under the centre can be different from PDFKit’s current page.
        guard let page = canvas.page(for: center, nearest: true) ?? canvas.currentPage else { return }
        let index = doc.index(for: page)
        let point = anchor(on: page, at: center)
        guard index != NSNotFound, point.x.isFinite, point.y.isFinite else { return }
        let shown = !navigation.isHidden && navigation.layer?.animation(forKey: "hiding") == nil
        let reading = readingState(page: index, extras: PDFExtras(anchor: point, pinned: extras.pinned))
        searchOrigin = SearchOrigin(reading: reading, navigationMode: shown ? navigation.mode : parkedSidebarMode,
                                    marginVisit: marginVisit)
    }

    private func navigateToSearchHit(_ hit: PDFHit, selection: PDFSelection) {
        captureSearchOrigin()
        cancelMotion()
        self.hit = hit
        canvas.setCurrentSelection(selection, animate: false)
        navigatePages { canvas.go(to: selection) }
    }

    @objc func returnToReading() {
        guard let origin = searchOrigin, !suspended, !restoring,
              let page = canvas.document?.page(at: origin.reading.page),
              let point = origin.reading.extras?.anchor else { return }
        restoring = true
        searchOrigin = nil
        resetSearch()
        cancelMotion()
        pendingAnchor?.cancel()
        pendingAnchor = nil
        awaitingAnchor = false
        let saved = origin.reading
        fitMode = nil
        ignoresMargins = saved.trim
        canvas.displaysAsBook = saved.book
        canvas.displaysRTL = saved.rtl
        if canvas.displayMode != saved.displayMode { configureDisplayMode(saved.displayMode) }
        extras.pinned = saved.extras?.pinned == true
        hidePanel?.cancel()
        hidePanel = nil
        if let navigationMode = origin.navigationMode {
            showNavigation(navigationMode, pinned: extras.pinned)
        } else {
            hideNavigation()
            updatePanes()
            needsLayout = true
            layoutSubtreeIfNeeded()
        }
        if !canvas.visiblePages.contains(page) { canvas.go(to: page) }
        marginVisit = origin.marginVisit
        if let fitMode = saved.fit { fit(fitMode) } else { setScale(saved.scale) }
        canvas.layoutDocumentView()
        let viewport = readingViewport
        if viewport == canvas.bounds {
            place(point, on: page)
        } else {
            if !viewport.isEmpty { place(point, on: page, centeredAt: CGPoint(x: viewport.midX, y: viewport.midY)) }
            let tolerance = 1.001 / (window?.backingScaleFactor ?? 1)
            if viewport.isEmpty || abs(project(point, on: page).x - viewport.midX) > tolerance {
                // A fitted axis or the page edge can prevent moving the line past the floating panel.
                parkNavigation()
                place(point, on: page)
            }
        }
        restoring = false
        changed()
        focus()
    }

    private var readingViewport: CGRect {
        let bounds = canvas.bounds
        guard leading.constant == 0, !navigation.isHidden,
              navigation.layer?.animation(forKey: "hiding") == nil else { return bounds }
        let overlap = canvas.convert(navigation.bounds, from: navigation).intersection(bounds)
        guard !overlap.isEmpty else { return bounds }
        return bounds.divided(atDistance: overlap.maxX - bounds.minX, from: .minXEdge).remainder
    }

    private func clearMatchStatus() {
        guard !resultLabel.isHidden else { return }
        resultLabel.isHidden = true
        fitToolbar()
    }

    func dismissLinkPreviewForEscape() -> Bool {
        guard !isEditingText else { return false }
        if linkPreview.isActive || pointer.isLinkHoldPending {
            pointer.cancelLinkInteraction()
            return true
        }
        return comparison?.dismissLinkPreviewForEscape() ?? false
    }

    func handle(_ event: NSEvent) -> Bool {
        guard canvas.document != nil else { return false }
        if event.type == .keyDown, event.keyCode == 53,
           event.modifierFlags.isDisjoint(with: [.command, .shift, .control, .option]) {
            if !event.isARepeat { previewEscapeHeld = false }
            if !isEditingText {
                if previewEscapeHeld { return true }
                previewEscapeHeld = dismissLinkPreviewForEscape()
                if previewEscapeHeld { return true }
            }
        }
        if let comparison, let window {
            let inRight = event.type == .keyDown
                ? (window.firstResponder as? NSView)?.isDescendant(of: comparison) == true
                : comparison.frame.contains(convert(event.locationInWindow, from: nil))
            switch event.type {
            case .leftMouseDown, .rightMouseDown: dragInComparison = inRight
            case .leftMouseUp, .rightMouseUp, .leftMouseDragged, .rightMouseDragged:
                defer { if event.type == .leftMouseUp || event.type == .rightMouseUp { dragInComparison = false } }
                return dragInComparison ? comparison.handle(event) : pointer.handle(event, selectsText: selectsText)
            default: break
            }
            if inRight { return comparison.handle(event) }
        }
        if event.type != .keyDown { return pointer.handle(event, selectsText: selectsText) }
        if event.keyCode == 53, region == nil, !navigation.isHidden, leading.constant == 0,
           search.currentEditor() == nil, number.currentEditor() == nil {
            parkedSidebarMode = nil
            extras.pinned = false
            hideNavigation()
            remember()
            return true
        }
        if event.keyCode == 53, let region { region.removeFromSuperview(); self.region = nil; focus(); return true }
        let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
        let key = KeyboardLayout.characters(for: event)?.lowercased() ?? event.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags == [.option, .command], key == "t" {
            if !event.isARepeat { toggleReadingControls() }
            return true
        }
        if flags == [.control, .command], event.keyCode == 123 { toggleSidebar(); return true }
        if flags == .command || (flags == [.command, .shift] && ["g", "+", "="].contains(key)) {
            switch key {
            case "d": toggleBookmark()
            case "f": if bar.isHidden { toggleReadingControls() }; search.selectText(nil)
            case "g": find(backwards: flags.contains(.shift))
            case "l": if bar.isHidden { toggleReadingControls() }; number.selectText(nil)
            case "+", "=": larger()
            case "-": smaller()
            case "0": fitPage()
            case "1": actualSize()
            case "2": fitWidth()
            default: return false
            }
            return true
        }
        if flags.isEmpty && event.keyCode == 53 && (search.currentEditor() != nil || number.currentEditor() != nil) {
            cancelSearch()
            focus()
            changed()
            return true
        }
        guard search.currentEditor() == nil, number.currentEditor() == nil,
              !isEditingText else { return false }
        if flags.isEmpty, let handled = navigation.handleBookmarkKey(event) { return handled }
        if flags.isEmpty, [36, 49, 76].contains(event.keyCode), let button = window?.firstResponder as? NSButton,
           button.isDescendant(of: self), !button.isHiddenOrHasHiddenAncestor {
            return false
        }
        switch KeyboardLayout.viewerBinding(event) {
        case .action(.action(let action)): return perform(action)
        case .ignoredRepeat: return true
        default: return false
        }
    }
}

extension PDFReaderView {
    @objc func toggleSidebar() {
        if navigation.isHidden || parkedSidebarMode != nil || !extras.pinned && canPinSidebar {
            showNavigation(parkedSidebarMode ?? (navigation.isHidden ? .pages : navigation.mode))
        }
        else {
            extras.pinned = false
            hideNavigation()
            updatePanes()
            needsLayout = true
            remember()
        }
    }

    func showNavigation(_ mode: PDFNavigation.Mode, pinned: Bool = true) {
        parkedSidebarMode = nil
        hidePanel?.cancel()
        hidePanel = nil
        if pinned { extras.pinned = true }
        updatePanes()
        needsLayout = true
        layoutSubtreeIfNeeded()
        revealNavigation(mode)
        remember()
    }

    private func revealNavigation(_ mode: PDFNavigation.Mode) {
        pointer.cancelLinkInteraction()
        parkedSidebarMode = nil
        if navigation.isHidden || navigation.layer?.animation(forKey: "hiding") != nil {
            PDFMotion.reveal(navigation, key: "transform.translation.x", from: -navigation.frame.width)
        }
        navigation.show(mode)
        sidebar.contentTintColor = .controlAccentColor
    }

    private func parkNavigation() {
        parkedSidebarMode = extras.pinned ? navigation.mode : nil
        hideNavigation()
    }

    private func hideNavigation() {
        pointer.cancelLinkInteraction()
        navigation.stop()
        sidebar.contentTintColor = nil
        if suspended { navigation.isHidden = true }
        else { PDFMotion.hide(navigation, key: "transform.translation.x", to: -navigation.frame.width) }
    }

    @objc private func contents() { showNavigation(.contents) }
    @objc private func showMarks() { showNavigation(.bookmarks) }
    @objc private func showResults() { showNavigation(.results) }
    @objc func toggleBookmark() {
        guard !restoring, !suspended, let doc = canvas.document, (0..<doc.pageCount).contains(pageIndex) else { return }
        finishBookmarkEdit(documentBookmarks.togglePage(pageIndex))
    }

    private func finishBookmarkEdit(_ accepted: Bool) {
        guard accepted else {
            documentBookmarksDidChange()
            NSSound.beep()
            return
        }
        let readingOwner = sharesPrimaryBookmarks ? primary : self
        readingOwner?.remember()
    }

    func documentBookmarksDidChange() {
        guard !restoring, !suspended, canvas.document != nil else { return }
        if !navigation.isHidden { navigation.reloadBookmarks() }
        updateSidebarBookmark()
    }

    private func updateSidebarBookmark() {
        sidebar.image = NSImage(systemSymbolName: bookmarks.contains(pageIndex) ? "bookmark.fill" : "sidebar.left",
                                accessibilityDescription: "Page sidebar")
    }

    @objc func addLocationBookmark() {
        guard let position = bookmarkPosition() else { return }
        editBookmarkName(title: "Bookmark Location", button: "Add", name: "Page \(position.page + 1)") { reader, name in
            reader.documentBookmarks.add(name: name, position: position)
        }
    }

    private func locationBookmark(_ id: UUID) -> PDFLocationBookmark? {
        guard let entry = documentBookmarks.locations?.first(where: { $0.id == id }),
              entry.position.isValid(pageCount: canvas.document?.pageCount ?? 0) else { return nil }
        return entry
    }

    func renameLocationBookmark(_ id: UUID) {
        guard let entry = locationBookmark(id) else { return }
        editBookmarkName(title: "Rename Bookmark", button: "Rename", name: entry.name) { reader, name in
            reader.documentBookmarks.rename(id, to: name)
        }
    }

    func deleteLocationBookmark(_ id: UUID) {
        guard !restoring, !suspended, locationBookmark(id) != nil else { return }
        finishBookmarkEdit(documentBookmarks.delete(id))
    }

    private func editBookmarkName(title: String, button: String, name: String,
                                  apply: @escaping (PDFReaderView, String) -> Bool) {
        guard !restoring, !suspended, !isEditingBookmark, let document = canvas.document,
              let window, window.attachedSheet == nil else { return }
        guard canEditBookmarks else { finishBookmarkEdit(false); return }
        cancelLinkPreviewsForEditing()
        hidePanel?.cancel()
        hidePanel = nil
        let field = NSTextField(string: name)
        field.frame.size = CGSize(width: 240, height: 24)
        field.setAccessibilityLabel("Bookmark name")
        let alert = NSAlert()
        alert.messageText = title
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        alert.accessoryView = field
        let sheet = alert.window
        sheet.initialFirstResponder = field
        bookmarkNameSheet = sheet
        alert.beginSheetModal(for: window) { [weak self, weak document, weak sheet] answer in
            guard let self, let sheet, bookmarkNameSheet === sheet else { return }
            bookmarkNameSheet = nil
            guard answer == .alertFirstButtonReturn, let document, canvas.document === document,
                  !restoring, !suspended else { return }
            finishBookmarkEdit(apply(self, field.stringValue))
        }
        field.selectText(nil)
    }

    private func cancelBookmarkEditing() {
        guard let sheet = bookmarkNameSheet else { return }
        bookmarkNameSheet = nil
        sheet.sheetParent?.endSheet(sheet, returnCode: .cancel)
    }

    private func bookmarkPosition() -> PDFBookmarkPosition? {
        guard let document = canvas.document, !restoring else { return nil }
        let viewport = readingViewport
        guard !viewport.isEmpty else { return nil }
        let center = CGPoint(x: viewport.midX, y: viewport.midY)
        guard let page = canvas.page(for: center, nearest: true) else { return nil }
        let index = document.index(for: page)
        let point = anchor(on: page, at: center)
        // The middle of a spread can fall in the gutter. Save the nearest point on its crop box.
        guard point.x.isFinite, point.y.isFinite else { return nil }
        let normalized = CGPoint(x: min(1, max(0, point.x)), y: min(1, max(0, point.y)))
        let position = PDFBookmarkPosition(page: index, anchor: normalized, fit: fitMode, scale: canvas.scaleFactor)
        return position.isValid(pageCount: document.pageCount) ? position : nil
    }

    func navigateToLocationBookmark(_ id: UUID) {
        guard !restoring, !suspended, let entry = locationBookmark(id) else { return }
        if bookmarkReturn == nil { bookmarkReturn = bookmarkPosition() }
        restoreBookmarkPosition(entry.position)
    }

    @objc func returnFromBookmark() {
        guard !restoring, !suspended, let origin = bookmarkReturn else { return }
        bookmarkReturn = nil
        restoreBookmarkPosition(origin)
    }

    private func restoreBookmarkPosition(_ position: PDFBookmarkPosition) {
        guard !restoring, !suspended, let document = canvas.document,
              position.isValid(pageCount: document.pageCount), let page = document.page(at: position.page) else { return }
        cancelMotion()
        pendingAnchor?.cancel()
        pendingAnchor = nil
        awaitingAnchor = false
        restoring = true
        if !canvas.visiblePages.contains(page) { canvas.go(to: page) }
        if let mode = position.fit { fit(mode) } else { setScale(position.scale) }
        canvas.layoutDocumentView()
        let viewport = readingViewport
        if !viewport.isEmpty {
            place(position.anchor, on: page, centeredAt: CGPoint(x: viewport.midX, y: viewport.midY))
        }
        if viewport != canvas.bounds, viewport.isEmpty || project(position.anchor, on: page).x < viewport.minX {
            // The fitted horizontal axis can leave the bookmark underneath the floating sidebar.
            parkNavigation()
            place(position.anchor, on: page)
        }
        restoring = false
        changed()
        focus()
    }

    @objc private func scrubPage() { navigate(PDFRow(page: Int(scrub.doubleValue.rounded()), label: "")) }

    func navigate(_ entry: PDFRow) {
        guard let page = canvas.document?.page(at: entry.page) else { return }
        if let range = entry.range, let selection = page.selection(for: range) {
            navigateToSearchHit(PDFHit(page: entry.page, range: range), selection: selection)
        } else {
            cancelMotion()
            navigatePages {
                if let point = entry.point { canvas.go(to: PDFDestination(page: page, at: point)) }
                else { canvas.go(to: page) }
            }
        }
        focus()
    }

    private func anchor(on page: PDFPage, at point: CGPoint? = nil) -> CGPoint {
        let p = canvas.convert(point ?? CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), to: page)
        let box = page.bounds(for: .cropBox)
        return CGPoint(x: (p.x - box.minX) / max(1, box.width), y: (p.y - box.minY) / max(1, box.height))
    }

    private func project(_ anchor: CGPoint, on page: PDFPage) -> CGPoint {
        let box = page.bounds(for: .cropBox)
        return canvas.convert(CGPoint(x: box.minX + anchor.x * box.width, y: box.minY + anchor.y * box.height), from: page)
    }

    private func place(_ anchor: CGPoint, on page: PDFPage, centeredAt center: CGPoint? = nil) {
        let point = project(anchor, on: page)
        guard point.x.isFinite, point.y.isFinite else { return }
        let center = center ?? CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY)
        pointer.pan(x: center.x - point.x, y: center.y - point.y)
    }

    func followHistory(forward: Bool) -> Bool {
        guard forward ? canvas.canGoForward : canvas.canGoBack else { return false }
        if forward { historyForward() } else { historyBack() }
        return true
    }

    @objc private func toggleAnimation() { UserDefaults.standard.set(animated, forKey: "PDFDisableAnimation") }

    static func pageTurnTransition(forward: Bool) -> CATransition {
        let transition = CATransition()
        transition.type = .push
        // Continue in document order: the next page enters from below, the previous from above.
        transition.subtype = forward ? .fromBottom : .fromTop
        transition.duration = 0.16
        transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
        return transition
    }

    private func turn(forward: Bool) {
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion &&
            (forward ? canvas.canGoToNextPage : canvas.canGoToPreviousPage) {
            canvas.layer?.add(Self.pageTurnTransition(forward: forward), forKey: "turn")
        }
        navigatePages {
            if forward { canvas.goToNextPage(nil) } else { canvas.goToPreviousPage(nil) }
        }
    }

    @objc func rotatePage() {
        pointer.cancelLinkInteraction()
        guard let page = canvas.currentPage else { return }
        let index = pageIndex
        let rotation = (page.rotation + 90) % 360
        extras.rotations[index] = rotation
        marginVisit = nil
        scrub.dismissPreview()
        previews.clear()
        page.rotation = rotation
        canvas.layoutDocumentView()
        canvas.go(to: page)
        if !navigation.isHidden { navigation.show(navigation.mode) }
        changed()
    }

    @objc func toggleNight() {
        setPaperColor(extras.night ? .original : .dark)
    }

    @objc private func choosePaperColor(_ sender: NSMenuItem) {
        if let color = PDFPaperColor(rawValue: sender.tag) { setPaperColor(color) }
    }

    func setPaperColor(_ color: PDFPaperColor) {
        guard color != paperColor else { return }
        paperColor = color
        extras.night = color != .original
        if color != .protected { nightProtection?.suspend() }
        applyNight()
        remember()
    }

    // Remap near-neutral ink and paper. Saturated illustration colors pass through unchanged.
    private static let paperCube: Data = {
        var values = [Float]()
        for b in 0..<17 { for g in 0..<17 { for r in 0..<17 {
            let saturation = Float(max(r, g, b) - min(r, g, b)) / 16
            let lightness = Float(r + g + b) / 48
            let amount = max(0, 1 - saturation * 8) * min(1, max(0, (abs(lightness - 0.5) - 0.19) * 5))
            for component in [r, g, b] {
                let x = Float(component) / 16
                values.append(x + amount * (0.82 - 1.80 * x))
            }
            values.append(1)
        } } }
        return values.withUnsafeBytes { Data($0) }
    }()

    private func applyNight() {
        let dark: Bool
        switch paperColor {
        case .original: dark = false
        case .dark: dark = true
        case .protected: dark = protectedNightPaper()
        }
        guard let clip = canvas.documentView?.enclosingScrollView?.contentView,
              clip !== paperClip || dark != shownDarkPaper else { return }
        // A single clip-level filter gives the preview backing and PDFKit tiles the same colors.
        paperClip = clip
        shownDarkPaper = dark
        if dark, let paperFilter { clip.contentFilters = [paperFilter] }
        else { clip.contentFilters = [] }
    }

    private func refreshNightIfProtected() {
        if paperColor == .protected { applyNight() }
    }

    private func refreshNightReaders() {
        refreshNightIfProtected()
        comparison?.refreshNightIfProtected()
    }

    private var canShowProtectedPaper: Bool {
        !restoring && !suspended && !pageCoverageCovered && !isHiddenOrHasHiddenAncestor && window?.isVisible == true
    }

    private var canInspectNightPages: Bool {
        paperColor == .protected && canShowProtectedPaper
            && window?.isKeyWindow == true && window?.occlusionState.contains(.visible) == true
    }

    private func protectedNightPaper() -> Bool {
        guard canShowProtectedPaper, let doc = canvas.document,
              let revision = searchRevision, canvas.currentPage != nil else {
            nightProtection?.suspend()
            return false
        }
        let visible = canvas.visiblePages
        guard !visible.isEmpty, visible.count <= 4 else {
            nightProtection?.suspend()
            return false
        }
        // A spread stays together, even when panning temporarily crops one side out of the viewport.
        let pages = Set(visible.map { doc.index(for: $0) } + spreadIndices).sorted()
        guard pages.count <= 4, pages.allSatisfy({ (0..<doc.pageCount).contains($0) }) else {
            nightProtection?.suspend()
            return false
        }
        if nightProtection == nil { nightProtection = PDFNightProtection() }
        return nightProtection?.darkPaper(for: pages, count: doc.pageCount, url: url, revision: revision,
                                         eligible: { [weak self] in self?.canInspectNightPages == true }) { [weak self] in
            guard let self else { return }
            // Both panes share the one admission slot. A finish can free it for the other pane.
            (primary ?? self).refreshNightReaders()
        } ?? false
    }

    private func track(_ point: CGPoint) {
        guard canvas.document != nil, NSEvent.pressedMouseButtons == 0 else { return }
        if !extras.pinned && leading.constant == 0 && !isEditingBookmark && !navigation.isTrackingBookmarkMenu {
            if point.x >= 0 && point.x <= 3 && point.y < bounds.height - controlInset {
                if navigation.isHidden || navigation.layer?.animation(forKey: "hiding") != nil {
                    showNavigation(.pages, pinned: false)
                }
            }
            if point.x >= -200 && point.x <= navigation.frame.maxX && point.y >= 0 && point.y <= bounds.height {
                hidePanel?.cancel()
                hidePanel = nil
            } else if !navigation.isHidden && hidePanel == nil {
                hidePanel = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(150))
                    guard let self, !Task.isCancelled else { return }
                    hidePanel = nil
                    if NSEvent.pressedMouseButtons == 0 && leading.constant == 0 && !navigation.isTrackingBookmarkMenu {
                        hideNavigation()
                    }
                }
            }
        }
    }
}

extension PDFReaderView {
    private func report(_ error: Error) {
        guard let window else { return }
        NSAlert(error: error).beginSheetModal(for: window)
    }

    @objc private func recognize() {
        operation?.cancel()
        resultLabel.stringValue = "OCR…"
        resultLabel.isHidden = false
        fitToolbar()
        operation = Task(priority: .userInitiated) { [weak self, source, index = pageIndex] in
            defer { self?.resultLabel.isHidden = true; self?.fitToolbar() }
            do {
                let text = try await PDFTools.shared.recognize(source, page: index)
                guard !Task.isCancelled, let window = self?.window else { return }
                let alert = NSAlert()
                alert.messageText = "Recognized Text · Page \(index + 1)"
                let box = NSTextView.scrollableTextView()
                box.frame = CGRect(x: 0, y: 0, width: 420, height: 300)
                let view = box.documentView as? NSTextView
                view?.font = .systemFont(ofSize: 14)
                view?.isEditable = false
                view?.string = text.isEmpty ? "No text recognized." : text
                alert.accessoryView = box
                if !text.isEmpty { alert.addButton(withTitle: "Copy Text") }
                alert.addButton(withTitle: "Close")
                alert.beginSheetModal(for: window) { answer in
                    if !text.isEmpty && answer == .alertFirstButtonReturn {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    }
                }
            } catch { if !Task.isCancelled { self?.report(error) } }
        }
    }

    @objc private func copyArea() {
        cancelMotion()
        region?.removeFromSuperview()
        let overlay = PDFRegion(frame: canvas.frame)
        overlay.capture = { [weak self] rect in
            guard let self, let doc = canvas.document, let page = canvas.page(for: CGPoint(x: rect.midX, y: rect.midY), nearest: false)
            else { return }
            region = nil
            let crop = canvas.convert(rect, to: page)
            operation = Task(priority: .userInitiated) { [weak self, source, index = doc.index(for: page)] in
                do {
                    let image = try await PDFTools.shared.image(source, page: index, region: crop)
                    guard !Task.isCancelled else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects([NSImage(cgImage: image, size: .zero)])
                } catch { if !Task.isCancelled { self?.report(error) } }
            }
        }
        region = overlay
        addSubview(overlay)
        window?.makeFirstResponder(overlay)
    }

    @objc private func exportPDF() { export(png: false) }
    @objc private func exportPNG() { export(png: true) }
    private func export(png: Bool) {
        guard let window else { return }
        var selected = IndexSet(integer: pageIndex)
        if !navigation.isHidden && navigation.mode == .pages && !navigation.table.selectedRowIndexes.isEmpty {
            selected = navigation.table.selectedRowIndexes
        }
        let panel: NSSavePanel
        if png && selected.count > 1 {
            let folder = NSOpenPanel()
            folder.canChooseDirectories = true
            folder.canChooseFiles = false
            folder.canCreateDirectories = true
            folder.prompt = "Export"
            panel = folder
        } else {
            panel = NSSavePanel()
            panel.allowedContentTypes = [png ? .png : .pdf]
            panel.nameFieldStringValue = url.deletingPathExtension().lastPathComponent + "-selection." + (png ? "png" : "pdf")
        }
        panel.message = "Export \(selected.count) page(s). Use ⇧ or ⌘ in the page sidebar to select several."
        panel.beginSheetModal(for: window) { [weak self, selected, source] response in
            guard response == .OK, let target = panel.url, let self else { return }
            operation?.cancel()
            operation = Task(priority: .userInitiated) { [weak self] in
                do { try await PDFTools.shared.export(source, pages: selected, to: target, png: png) }
                catch { if !Task.isCancelled { self?.report(error) } }
            }
        }
    }

    @objc private func compare() {
        if let primary { primary.stopComparison(); return }
        if comparison != nil { stopComparison(); return }
        guard isPresented, let window, window.attachedSheet == nil, comparisonPicker == nil else { return }
        let panel = NSOpenPanel()
        comparisonPicker = panel
        panel.allowedContentTypes = [.pdf]
        panel.beginSheetModal(for: window) { [weak self, weak panel] response in
            guard let self, let panel, comparisonPicker === panel else { return }
            comparisonPicker = nil
            if response == .OK, let url = panel.url { compareWith(url) }
        }
    }

    private func cancelComparisonPicker() {
        guard let panel = comparisonPicker else { return }
        comparisonPicker = nil
        panel.sheetParent?.endSheet(panel, returnCode: .cancel)
    }

    func compareWith(_ other: URL) {
        guard isPresented, !restoring, comparison == nil else { return }
        let sameFile = other.standardizedFileURL == url.standardizedFileURL
        let companion = sameFile ? nil : makeCompanion?(other)
        let reader = companion ?? PDFReaderView(url: other, view: "pdf:\(pageIndex)", positions: positions,
                                                bookmarkPersistence: bookmarkPersistence,
                                                sharedBookmarks: sameFile ? documentBookmarks : nil)
        reader.primary = self
        reader.sharesPrimaryBookmarks = sameFile
        reader.setPageCoverageCovered(pageCoverageCovered)
        comparison = reader
        addSubview(reader)
        updatePanes()
        needsLayout = true
        fitToolbar()
    }

    func stopComparison() {
        guard let other = comparison else { return }
        other.removeFromSuperview()
        other.close()
        comparison = nil
        updatePanes()
        needsLayout = true
        fitToolbar()
    }

    @objc func toggleSync() { synchronized.toggle(); syncPosition() }

    private func syncPosition() {
        guard !syncing, !restoring, (primary ?? self).synchronized, let other = primary ?? comparison,
              !other.restoring, !other.syncing, let doc = other.canvas.document, let current = canvas.currentPage,
              let target = doc.page(at: min(pageIndex, doc.pageCount - 1)) else { return }
        other.syncing = true
        defer { other.syncing = false }
        if other.canvas.currentPage !== target { other.canvas.go(to: target) }
        other.place(anchor(on: current), on: target)
    }
}
