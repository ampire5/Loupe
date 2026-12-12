import AppKit
import PDFKit
import UniformTypeIdentifiers
import CoreImage
import LoupeCore

/// One blocking operation at a time across windows. Keep cancellation in the caller's task.
private actor PDFWorker {
    func run<T: Sendable>(_ body: @Sendable () throws -> T) throws -> T {
        try Task.checkCancellation()
        return try body()
    }
}

/// Ownership moves once, from the loader to the main actor. Search uses its own document.
private struct LoadedPDF: @unchecked Sendable {
    let document: PDFDocument?
    let locked: Bool

    init(url: URL, password: String) {
        let pdf = PDFDocument(url: url)
        if let pdf, pdf.isLocked, !password.isEmpty { _ = pdf.unlock(withPassword: password) }
        locked = pdf?.isLocked == true
        document = !locked && (pdf?.pageCount ?? 0) > 0 ? pdf : nil
        _ = document?.page(at: 0)?.bounds(for: .cropBox)
    }
}

private struct PDFHit: Sendable {
    let page: Int
    let range: NSRange

    /// Stop at the next match. Even a very common term costs one page of text at a time.
    static func find(url: URL, password: String, query: String, start: Int,
                     after: Self?, backwards: Bool) throws -> Self? {
        guard let pdf = LoadedPDF(url: url, password: password).document else { return nil }
        let count = pdf.pageCount
        let first = min(max(0, after?.page ?? start), count - 1)
        let options: NSString.CompareOptions = backwards ? [.caseInsensitive, .backwards] : .caseInsensitive
        for step in 0...(after == nil ? count - 1 : count) {
            try Task.checkCancellation()
            let index = (first + (backwards ? -step : step) + count) % count
            let hit: Self? = autoreleasepool {
                guard let text = pdf.page(at: index)?.string as NSString? else { return nil }
                var span = NSRange(location: 0, length: text.length)
                if step == 0, let after, NSMaxRange(after.range) <= text.length {
                    let end = NSMaxRange(after.range)
                    span = backwards ? NSRange(location: 0, length: after.range.location)
                                     : NSRange(location: end, length: text.length - end)
                }
                let range = text.range(of: query, options: options, range: span)
                return range.location == NSNotFound ? nil : Self(page: index, range: range)
            }
            if let hit { return hit }
        }
        return nil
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
}

@MainActor final class PDFReaderView: NSView, NSSearchFieldDelegate {
    private static let worker = PDFWorker()
    let url: URL
    let canvas = PDFView()
    private(set) lazy var navigation = PDFNavigation(reader: self)
    private let sidebar = NSButton()
    private let scrub = PDFScrubber()
    private var extras = PDFExtras()
    private var resultsTask: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var tracking: NSTrackingArea?
    private var hidePanel: Task<Void, Never>?
    private var hideBar: Task<Void, Never>?
    private var canvasEnd: NSLayoutConstraint!
    private var barEnd: NSLayoutConstraint!
    private var paneWidth: CGFloat { comparison == nil ? bounds.width : bounds.width / 2 }
    private var leading: NSLayoutConstraint!
    private var top: NSLayoutConstraint!
    private var region: PDFRegion?
    private(set) var comparison: PDFReaderView?
    private weak var primary: PDFReaderView?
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
    var bookmarks: Set<Int> { extras.bookmarks }
    var source: PDFSource { PDFSource(url: url, password: password.stringValue, rotations: extras.rotations) }
    private let number = NSTextField(string: "")
    private let total = NSTextField(labelWithString: "")
    private let search = NSSearchField()
    private let resultLabel = NSTextField(labelWithString: "")
    var makeCompanion: ((URL) -> PDFReaderView?)?
    var onViewChange: ((String) -> Void)?
    var onReadingPage: ((Int, Int) -> Void)?
    private var state: ReadingState
    private(set) var savedView: String
    private var restoring = true
    private let previews = PDFPreviews()
    private(set) var ignoresMargins: Bool
    private var centering = false
    private let password = NSSecureTextField()
    private let status = NSTextField(labelWithString: "Opening PDF…")
    private let bar = NSStackView()
    private let more = NSButton()
    private let history = NSSegmentedControl()
    private let pages = NSSegmentedControl()
    private let layoutMode = NSSegmentedControl()
    private let continuousButton = NSButton()
    private let zoom = NSSegmentedControl()
    private let fits = NSSegmentedControl()
    private let matches = NSSegmentedControl()
    private var load: Task<Void, Never>?
    private var lookup: Task<Void, Never>?
    private var hit: PDFHit?
    private var query = ""
    private(set) var fitMode: ZoomMode?
    private(set) lazy var pointer = PDFPointer(reader: self)
    private var selectsText = false
    var onTabAction: ((KeyAction) -> Void)?
    var twoPages: Bool { canvas.displayMode == .twoUp || canvas.displayMode == .twoUpContinuous }
    private var scrolling: Bool { canvas.displayMode == .singlePageContinuous || canvas.displayMode == .twoUpContinuous }
    private var fitting = false
    var pageIndex: Int {
        guard let page = canvas.currentPage, let doc = canvas.document else { return state.page }
        let index = doc.index(for: page)
        return index == NSNotFound ? state.page : index
    }

    init(url: URL, view: String?) {
        self.url = url
        let config = Settings.shared.config
        let data = view.flatMap { $0.hasPrefix("pdf:") ? String($0.dropFirst(4)) : nil } ?? ""
        let decoded = try? JSONDecoder().decode(ReadingState.self, from: Data(data.utf8))
        state = decoded ?? ReadingState(page: Int(data) ?? 0, scale: 1, fit: .fit, paired: config.spread,
                                        continuous: true, book: config.spreadShift, rtl: config.spreadRightToLeft, trim: false)
        savedView = view ?? "pdf:0"
        ignoresMargins = state.trim
        extras = state.extras ?? PDFExtras()
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        canvas.displayMode = state.paired ? (state.continuous ? .twoUpContinuous : .twoUp)
                                          : (state.continuous ? .singlePageContinuous : .singlePage)
        canvas.displaysAsBook = state.book
        canvas.displaysRTL = state.rtl
        previews.onReady = { [weak self] in
            guard let self else { return }
            previews.attach(to: canvas)
            if ignoresMargins { updateFit() }
        }
        canvas.displayBox = .cropBox
        canvas.displaysPageBreaks = true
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
        bar.wantsLayer = true
        navigation.isHidden = true
        addSubview(navigation)
        canvasEnd = canvas.trailingAnchor.constraint(equalTo: trailingAnchor)
        barEnd = bar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10)
        leading = canvas.leadingAnchor.constraint(equalTo: leadingAnchor)
        top = canvas.topAnchor.constraint(equalTo: topAnchor, constant: 40)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            barEnd,
            bar.topAnchor.constraint(equalTo: topAnchor), bar.heightAnchor.constraint(equalToConstant: 40),
            top, leading, canvasEnd,
            canvas.bottomAnchor.constraint(equalTo: scrub.topAnchor),
            scrub.leadingAnchor.constraint(equalTo: canvas.leadingAnchor, constant: 6),
            scrub.trailingAnchor.constraint(equalTo: canvas.trailingAnchor, constant: -6),
            scrub.heightAnchor.constraint(equalToConstant: 16), scrub.bottomAnchor.constraint(equalTo: bottomAnchor),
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
        number.action = #selector(jump)
        number.widthAnchor.constraint(equalToConstant: 50).isActive = true
        bar.addArrangedSubview(number)
        total.textColor = .secondaryLabelColor
        bar.addArrangedSubview(total)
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
        search.target = self
        search.action = #selector(findNext)
        search.sendsWholeSearchString = true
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
    @objc private func historyBack() { cancelMotion(); canvas.goBack(nil); focus() }
    @objc private func historyForward() { cancelMotion(); canvas.goForward(nil); focus() }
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
        load?.cancel()
        let key = password.stringValue
        load = Task(priority: .userInitiated) { [weak self, url] in
            let result = try? await Self.worker.run { LoadedPDF(url: url, password: key) }
            guard !Task.isCancelled, let self else { return }
            guard let doc = result?.document else {
                if result?.locked == true {
                    status.stringValue = key.isEmpty ? "Enter the document password" : "Incorrect password. Try again."
                    password.isHidden = false
                    password.selectText(nil)
                } else { status.stringValue = "Couldn’t open this PDF." }
                return
            }
            status.isHidden = true
            password.isHidden = true
            bar.isHidden = false
            canvas.isHidden = false
            layoutSubtreeIfNeeded()
            let target = min(max(0, state.page), doc.pageCount - 1)
            extras.bookmarks = extras.bookmarks.filter { (0..<doc.pageCount).contains($0) }
            for (index, rotation) in extras.rotations where (0..<doc.pageCount).contains(index) {
                doc.page(at: index)?.rotation = rotation
            }
            canvas.document = doc
            scrub.maxValue = Double(doc.pageCount - 1)
            scrub.isEnabled = doc.pageCount > 1
            if extras.pinned { showNavigation(.pages, pinned: true) }
            updateFullscreen()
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
                NotificationCenter.default.addObserver(self, selector: #selector(alignFit),
                    name: NSView.boundsDidChangeNotification, object: clip)
            }
            changed()
            focus()
        }
    }

    func close() {
        cancelMotion()
        remember()
        restoring = true
        stopComparison()
        navigation.stop()
        hideBar?.cancel()
        hidePanel?.cancel()
        resultsTask?.cancel()
        operation?.cancel()
        pendingAnchor?.cancel()
        scrub.dismiss()
        previews.clear()
        load?.cancel()
        lookup?.cancel()
        NotificationCenter.default.removeObserver(self)
        canvas.document = nil
        password.stringValue = ""
    }

    func focus() { window?.makeFirstResponder(password.isHidden ? canvas : password) }

    func cancelMotion() { pointer.cancel(); comparison?.pointer.cancel() }

    func follow(_ link: PDFAnnotation) {
        cancelMotion()
        if let destination = (link.action as? PDFActionGoTo)?.destination ?? link.destination {
            canvas.go(to: destination)
        } else if let action = link.action {
            canvas.perform(action)
        } else if let url = link.url {
            canvas.perform(PDFActionURL(url: url))
        }
    }

    private func remember() {
        guard !restoring, !fitting, canvas.document != nil else { return }
        if let page = canvas.currentPage, canvas.bounds.width > 0, canvas.bounds.height > 0 {
            extras.anchor = anchor(on: page)
        }
        let current = ReadingState(page: pageIndex, scale: canvas.scaleFactor, fit: fitMode,
                                   paired: twoPages, continuous: scrolling, book: canvas.displaysAsBook,
                                   rtl: canvas.displaysRTL, trim: ignoresMargins, extras: extras)
        guard current != state || !savedView.hasPrefix("pdf:{"),
              let data = try? JSONEncoder().encode(current) else { return }
        state = current
        savedView = "pdf:" + String(decoding: data, as: UTF8.self)
        onViewChange?(savedView)
    }

    func toggleRTL() {
        canvas.displaysRTL.toggle()
        updateFit()
        remember()
    }

    func refreshPreviews() {
        guard primary == nil, !suspended, !restoring, let window, window.isVisible, window.isKeyWindow || NSApp.keyWindow == nil,
              let doc = canvas.document else { return }
        previews.prepare(spreadIndices, count: doc.pageCount, source: source,
                         display: window.screen?.colorSpace?.cgColorSpace)
        previews.attach(to: canvas)
        previews.refine(spreadIndices, source: source, scale: canvas.scaleFactor, screen: window.screen)
        scheduleBacking()
    }

    #if DEBUG
    func hasPreview(_ index: Int) -> Bool { previews.bounds(index) != nil }
    #endif

    func resumePreviews() {
        suspended = false
        if !navigation.isHidden { navigation.show(navigation.mode) }
        comparison?.resumePreviews()
        refreshPreviews()
    }

    func suspendPreviews() {
        suspended = true
        previews.clear()
        navigation.stop()
        scrub.dismiss()
        comparison?.cancelMotion()
        comparison?.cancelSearch()
        comparison?.suspendPreviews()
    }

    @objc private func scaleChanged() {
        if !fitting { fitMode = nil; updateElasticity() }
        updateZoom()
        if !restoring { previews.refine(spreadIndices, source: source, scale: canvas.scaleFactor, screen: window?.screen) }
        scheduleBacking()
        remember()
    }

    @objc private func changed() {
        if number.currentEditor() == nil { number.stringValue = String(max(0, pageIndex) + 1) }
        updateFit()
        updateControls()
        refreshPreviews()
        remember()
        if !restoring, let doc = canvas.document, canvas.currentPage != nil {
            syncPosition()
            scrub.integerValue = pageIndex
            sidebar.image = NSImage(systemSymbolName: bookmarks.contains(pageIndex) ? "bookmark.fill" : "sidebar.left",
                                    accessibilityDescription: "Page sidebar")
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

    override func mouseMoved(with event: NSEvent) { track(convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { track(convert(event.locationInWindow, from: nil)) }
    private func updatePanes() {
        guard canvasEnd != nil else { return }
        let end = paneWidth - bounds.width
        if canvasEnd.constant != end { canvasEnd.constant = end; barEnd.constant = end - 10 }
        let pin = extras.pinned && paneWidth >= 540
        let width = min(220, max(184, bounds.width * 0.21))
        if leading.constant != (pin ? width : 0) { leading.constant = pin ? width : 0 }
    }

    override func layout() {
        super.layout()
        let pin = leading.constant > 0
        let width = pin ? leading.constant : min(220, max(184, paneWidth * 0.21))
        let inset = pin ? 0.0 : 6.0
        navigation.frame = NSRect(x: inset, y: 16 + inset, width: width,
                                  height: max(0, bounds.height - 56 - 2 * inset))
        navigation.layer?.cornerRadius = pin ? 0 : 12
        navigation.layer?.shadowOpacity = pin ? 0 : 0.24
        if let comparison { comparison.frame = CGRect(x: bounds.midX, y: 0, width: bounds.width / 2, height: bounds.height) }
        updateFit()
    }

    private var spreadIndices: [Int] {
        let i = pageIndex
        guard twoPages, let doc = canvas.document else { return [i] }
        let other = (i % 2 == 0) != canvas.displaysAsBook ? i + 1 : i - 1
        return (0..<doc.pageCount).contains(other) ? [min(i, other), max(i, other)] : [i]
    }

    /// The document and its margins are both magnified by the clip view.
    private var readingRect: CGRect? {
        guard let doc = canvas.document, let view = canvas.documentView, canvas.currentPage != nil else { return nil }
        var result = CGRect.null
        for index in spreadIndices {
            guard let page = doc.page(at: index) else { return nil }
            var rect = view.convert(canvas.convert(page.bounds(for: .cropBox), from: page), from: canvas)
            if ignoresMargins, let content = previews.bounds(index) {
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
        let extent = CGSize(width: ceil(width), height: ceil(rect.height + margins.top + margins.bottom))
        guard box.width > 0, box.height > 0 else { return nil }
        return ViewTransform(imageSize: extent, viewSize: box, mode: .actual(canvas.scaleFactor))
    }

    @objc private func alignFit() {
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

    private func fit(_ mode: ZoomMode) {
        cancelMotion()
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
        hideBar?.cancel()
        hideBar = nil
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, checked: Bool = false) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.state = checked ? .on : .off
        }
        add("Show Page Sidebar", #selector(toggleSidebar), checked: !navigation.isHidden)
        add("Table of Contents", #selector(contents))
        add("Bookmarks", #selector(showMarks))
        add(bookmarks.contains(pageIndex) ? "Remove Bookmark" : "Bookmark Page (⌘D)", #selector(toggleBookmark))
        add("Search Results", #selector(showResults))
        menu.addItem(.separator())
        add("Dark Paper", #selector(toggleNight), checked: extras.night)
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

    @objc func toggleTrim() {
        ignoresMargins.toggle()
        fit(fitMode ?? .fit)
    }

    @objc private func hand() { cancelMotion(); selectsText = false; focus() }
    @objc private func textTool() { cancelMotion(); selectsText = true; focus() }

    private func display(pair: Bool, continuous: Bool) {
        cancelMotion()
        let page = canvas.currentPage, mode = fitMode, scale = canvas.scaleFactor
        canvas.displayMode = pair ? (continuous ? .twoUpContinuous : .twoUp)
                                  : (continuous ? .singlePageContinuous : .singlePage)
        if let page { canvas.go(to: page) }
        if let mode { fit(mode) } else { setScale(scale); updateControls() }
        refreshPreviews()
        remember()
    }

    @objc private func continuous() { display(pair: twoPages, continuous: !scrolling) }
    @objc private func single() { display(pair: false, continuous: scrolling) }
    @objc private func spread() { display(pair: true, continuous: scrolling) }
    @objc func fitPage() { fit(.fit) }
    @objc func fitWidth() { fit(.fitWidth) }
    @objc private func fitHeight() { fit(.fitHeight) }
    @objc private func fill() { fit(.fill) }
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
        .panLeft, .panRight, .panUp, .panDown, .browse, .back, .home, .toggleFullScreen
    ]

    @discardableResult func perform(_ action: KeyAction) -> Bool {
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
        case .first: canvas.goToFirstPage(nil)
        case .last: canvas.goToLastPage(nil)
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
           let page = doc.page(at: value - 1) { canvas.go(to: page) }
        else { NSSound.beep() }
        focus()
        changed()
    }

    func controlTextDidChange(_ obj: Notification) {
        resetSearch()
    }

    private func resetSearch() {
        lookup?.cancel()
        resultsTask?.cancel()
        navigation.updateResults([], reset: true, searching: false)
        query = ""
        hit = nil
        matches.isEnabled = !search.stringValue.isEmpty
        canvas.clearSelection()
        resultLabel.isHidden = true
        fitToolbar()
    }

    @objc private func findPrevious() { find(backwards: true) }
    @objc private func findNext() { find(backwards: false) }

    private func find(backwards: Bool) {
        lookup?.cancel()
        let term = search.stringValue
        guard !term.isEmpty else { resetSearch(); return }
        if term != query {
            hit = nil
            query = term
            listMatches(term)
        }
        matches.isEnabled = true
        resultLabel.stringValue = "Searching…"
        resultLabel.isHidden = false
        fitToolbar()
        let start = pageIndex, key = password.stringValue
        lookup = Task(priority: .userInitiated) { [weak self, url, hit] in
            let result = try? await Self.worker.run {
                try PDFHit.find(url: url, password: key, query: term, start: start, after: hit, backwards: backwards)
            }
            guard let self, !Task.isCancelled else { return }
            guard let result, let page = canvas.document?.page(at: result.page),
                  let selection = page.selection(for: result.range) else {
                resultLabel.stringValue = "No matches"
                fitToolbar()
                NSSound.beep()
                return
            }
            resultLabel.isHidden = true
            fitToolbar()
            self.hit = result
            canvas.setCurrentSelection(selection, animate: false)
            canvas.go(to: selection)
        }
    }

    func cancelSearch() {
        resultsTask?.cancel()
        query = ""
        lookup?.cancel()
        resultLabel.isHidden = true
        fitToolbar()
    }

    func handle(_ event: NSEvent) -> Bool {
        guard canvas.document != nil else { return false }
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
            extras.pinned = false
            hideNavigation()
            remember()
            return true
        }
        if event.keyCode == 53, let region { region.removeFromSuperview(); self.region = nil; focus(); return true }
        let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
        let key = KeyboardLayout.characters(for: event)?.lowercased() ?? event.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags == [.control, .command], event.keyCode == 123 { toggleSidebar(); return true }
        if flags == .command || (flags == [.command, .shift] && ["g", "+", "="].contains(key)) {
            switch key {
            case "d": toggleBookmark()
            case "f": revealToolbar(); search.selectText(nil)
            case "g": find(backwards: flags.contains(.shift))
            case "l": revealToolbar(); number.selectText(nil)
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
              !(window?.firstResponder is NSTextView) else { return false }
        switch KeyboardLayout.viewerBinding(event) {
        case .action(.action(let action)): return perform(action)
        case .ignoredRepeat: return true
        default: return false
        }
    }
}

extension PDFReaderView {
    @objc func toggleSidebar() {
        if navigation.isHidden || !extras.pinned && paneWidth >= 540 {
            showNavigation(navigation.isHidden ? .pages : navigation.mode, pinned: true)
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
        hidePanel?.cancel()
        if pinned { extras.pinned = true }
        updatePanes()
        needsLayout = true
        layoutSubtreeIfNeeded()
        if navigation.isHidden || navigation.layer?.animation(forKey: "hiding") != nil {
            PDFMotion.reveal(navigation, key: "transform.translation.x", from: -navigation.frame.width)
        }
        navigation.show(mode)
        sidebar.contentTintColor = .controlAccentColor
        remember()
    }

    private func hideNavigation() {
        navigation.stop()
        sidebar.contentTintColor = nil
        PDFMotion.hide(navigation, key: "transform.translation.x", to: -navigation.frame.width)
    }

    @objc private func contents() { showNavigation(.contents) }
    @objc private func showMarks() { showNavigation(.bookmarks) }
    @objc private func showResults() { showNavigation(.results) }
    @objc func toggleBookmark() {
        if extras.bookmarks.remove(pageIndex) == nil { extras.bookmarks.insert(pageIndex) }
        if !navigation.isHidden { navigation.show(navigation.mode) }
        sidebar.image = NSImage(systemSymbolName: bookmarks.contains(pageIndex) ? "bookmark.fill" : "sidebar.left",
                                accessibilityDescription: "Page sidebar")
        remember()
    }

    @objc private func scrubPage() { navigate(PDFRow(page: Int(scrub.doubleValue.rounded()), label: "")) }

    func navigate(_ entry: PDFRow) {
        guard let page = canvas.document?.page(at: entry.page) else { return }
        cancelMotion()
        if let range = entry.range, let selection = page.selection(for: range) {
            hit = PDFHit(page: entry.page, range: range)
            canvas.setCurrentSelection(selection, animate: false)
            canvas.go(to: selection)
        } else if let point = entry.point {
            canvas.go(to: PDFDestination(page: page, at: point))
        } else { canvas.go(to: page) }
        focus()
    }

    private func listMatches(_ term: String, start: Int = 0, offset: Int = 0) {
        resultsTask?.cancel()
        guard let doc = canvas.document else { return }
        navigation.updateResults([], reset: true, searching: true)
        if paneWidth >= 540 { showResults() }
        resultsTask = Task(priority: .utility) { [weak self, source, count = doc.pageCount] in
            let index = PDFResultIndex()
            var remaining = 10000
            for page in start..<count {
                guard !Task.isCancelled else { break }
                let batch = try? await index.matches(source, page: page, term: term,
                                                     offset: page == start ? offset : 0, limit: remaining + 1)
                guard !Task.isCancelled, let batch else { break }
                if batch.count > remaining, let next = batch.last?.range {
                    self?.navigation.updateResults(Array(batch.prefix(remaining)), searching: false)
                    self?.navigation.nextResults = { [weak self] in
                        self?.listMatches(term, start: page, offset: next.location)
                    }
                    return
                }
                remaining -= batch.count
                if !batch.isEmpty { self?.navigation.updateResults(batch, searching: true) }
            }
            guard !Task.isCancelled else { return }
            self?.navigation.updateResults([], searching: false)
        }
    }

    private func anchor(on page: PDFPage) -> CGPoint {
        let p = canvas.convert(CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), to: page)
        let box = page.bounds(for: .cropBox)
        return CGPoint(x: (p.x - box.minX) / max(1, box.width), y: (p.y - box.minY) / max(1, box.height))
    }

    private func place(_ anchor: CGPoint, on page: PDFPage) {
        let box = page.bounds(for: .cropBox)
        let p = canvas.convert(CGPoint(x: box.minX + anchor.x * box.width, y: box.minY + anchor.y * box.height), from: page)
        guard p.x.isFinite, p.y.isFinite else { return }
        pointer.pan(x: canvas.bounds.midX - p.x, y: canvas.bounds.midY - p.y)
    }

    func followHistory(forward: Bool) -> Bool {
        guard forward ? canvas.canGoForward : canvas.canGoBack else { return false }
        if forward { historyForward() } else { historyBack() }
        return true
    }

    @objc private func toggleAnimation() { UserDefaults.standard.set(animated, forKey: "PDFDisableAnimation") }

    private func turn(forward: Bool) {
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion &&
            (forward ? canvas.canGoToNextPage : canvas.canGoToPreviousPage) {
            let transition = CATransition()
            transition.type = .push
            transition.subtype = forward ? .fromTop : .fromBottom
            transition.duration = 0.16
            transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
            canvas.layer?.add(transition, forKey: "turn")
        }
        if forward { canvas.goToNextPage(nil) } else { canvas.goToPreviousPage(nil) }
    }

    @objc func rotatePage() {
        guard let page = canvas.currentPage else { return }
        let index = pageIndex
        page.rotation = (page.rotation + 90) % 360
        extras.rotations[index] = page.rotation
        previews.clear()
        canvas.layoutDocumentView()
        canvas.go(to: page)
        if !navigation.isHidden { navigation.show(navigation.mode) }
        changed()
    }

    @objc func toggleNight() {
        extras.night.toggle()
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
        guard let view = canvas.documentView?.enclosingScrollView?.contentView else { return }
        if extras.night, let filter = CIFilter(name: "CIColorCube", parameters: [
            "inputCubeDimension": 17, "inputCubeData": Self.paperCube
        ]) { view.contentFilters = [filter] }
        else { view.contentFilters = [] }
    }

    private func track(_ point: CGPoint) {
        guard canvas.document != nil, NSEvent.pressedMouseButtons == 0 else { return }
        if !extras.pinned && leading.constant == 0 {
            if point.x >= 0 && point.x <= 3 && point.y < bounds.height - 40 {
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
                    if NSEvent.pressedMouseButtons == 0 && leading.constant == 0 { hideNavigation() }
                }
            }
        }
        guard window?.styleMask.contains(.fullScreen) == true else { return }
        if point.y >= bounds.height - 4 { revealToolbar() }
        if point.y >= bounds.height - 40 { hideBar?.cancel(); hideBar = nil }
        else { scheduleToolbarHide() }
    }

    private func revealToolbar() {
        hideBar?.cancel()
        hideBar = nil
        if bar.isHidden || bar.layer?.animation(forKey: "hiding") != nil {
            PDFMotion.reveal(bar, key: "transform.translation.y", from: 40)
        }
    }

    private func scheduleToolbarHide() {
        guard hideBar == nil, !bar.isHidden else { return }
        hideBar = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, !Task.isCancelled else { return }
            hideBar = nil
            guard search.currentEditor() == nil, number.currentEditor() == nil, NSEvent.pressedMouseButtons == 0 else { return }
            PDFMotion.hide(bar, key: "transform.translation.y", to: 40)
        }
    }

    func updateFullscreen() {
        guard canvas.document != nil else { return }
        let full = window?.styleMask.contains(.fullScreen) == true
        top.constant = full ? 0 : 40
        bar.appearance = full ? NSAppearance(named: .darkAqua) : nil
        bar.layer?.backgroundColor = full ? NSColor(white: 0.1, alpha: 0.96).cgColor : nil
        bar.layer?.cornerRadius = full ? 9 : 0
        if full { scheduleToolbarHide() } else { revealToolbar() }
        comparison?.updateFullscreen()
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
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.compareWith(url)
        }
    }

    func compareWith(_ other: URL) {
        let companion = other.standardizedFileURL == url.standardizedFileURL ? nil : makeCompanion?(other)
        let reader = companion ?? PDFReaderView(url: other, view: "pdf:\(pageIndex)")
        reader.primary = self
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

    @objc private func toggleSync() { synchronized.toggle(); syncPosition() }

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
