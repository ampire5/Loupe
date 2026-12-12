import AppKit
import PDFKit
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

@MainActor final class PDFReaderView: NSView, NSSearchFieldDelegate {
    private static let worker = PDFWorker()
    let url: URL
    let canvas = PDFView()
    private let number = NSTextField(string: "")
    private let total = NSTextField(labelWithString: "")
    private let search = NSSearchField()
    private let resultLabel = NSTextField(labelWithString: "")
    var onPageChange: (() -> Void)?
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
    private var initialPage: Int
    private var fitMode: ZoomMode?
    private(set) lazy var pointer = PDFPointer(reader: self)
    private var selectsText = false
    var onTabAction: ((KeyAction) -> Void)?
    var twoPages: Bool { canvas.displayMode == .twoUp || canvas.displayMode == .twoUpContinuous }
    private var scrolling: Bool { canvas.displayMode == .singlePageContinuous || canvas.displayMode == .twoUpContinuous }
    private var fitting = false
    var pageIndex: Int {
        guard let page = canvas.currentPage, let doc = canvas.document else { return initialPage }
        let index = doc.index(for: page)
        return index == NSNotFound ? initialPage : index
    }

    init(url: URL, page: Int) {
        self.url = url
        initialPage = (0..<Int.max).contains(page) ? page : 0
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        canvas.displayMode = Settings.shared.config.spread ? .twoUpContinuous : .singlePageContinuous
        canvas.displaysAsBook = Settings.shared.config.spreadShift
        canvas.displaysRTL = Settings.shared.config.spreadRightToLeft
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
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            bar.topAnchor.constraint(equalTo: topAnchor), bar.heightAnchor.constraint(equalToConstant: 40),
            canvas.topAnchor.constraint(equalTo: bar.bottomAnchor), canvas.bottomAnchor.constraint(equalTo: bottomAnchor),
            canvas.leadingAnchor.constraint(equalTo: leadingAnchor), canvas.trailingAnchor.constraint(equalTo: trailingAnchor),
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
        if resized { fitToolbar() }
    }

    /// Keep a usable Find field and the page number. Bring back whole groups in priority order.
    private func fitToolbar() {
        let gap = bar.spacing
        var space = bounds.width - 20 - 50 - 105 - more.intrinsicContentSize.width
            - total.intrinsicContentSize.width - 3 * gap
        if !resultLabel.isHidden { space -= resultLabel.intrinsicContentSize.width + gap }
        let hideTotal = space < 0
        if total.isHidden != hideTotal { total.isHidden = hideTotal }
        if hideTotal { space += total.intrinsicContentSize.width + gap }
        let position: NSControl.ImagePosition = bounds.width < 500 ? .imageOnly : .imageLeading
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
            let target = min(max(0, initialPage), doc.pageCount - 1)
            canvas.document = doc
            total.stringValue = "/ \(doc.pageCount)"
            fitToolbar()
            fitPage()
            if target > 0, let page = doc.page(at: target) { canvas.go(to: page) }
            changed()
            focus()
        }
    }

    func close() {
        cancelMotion()
        initialPage = pageIndex
        load?.cancel()
        lookup?.cancel()
        NotificationCenter.default.removeObserver(self)
        canvas.document = nil
        password.stringValue = ""
    }

    func focus() { window?.makeFirstResponder(password.isHidden ? canvas : password) }

    func cancelMotion() { pointer.cancel() }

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

    @objc private func scaleChanged() {
        if !fitting { fitMode = nil }
        updateZoom()
    }

    @objc private func changed() {
        if number.currentEditor() == nil { number.stringValue = String(max(0, pageIndex) + 1) }
        updateFit()
        updateControls()
        onPageChange?()
    }

    override func layout() {
        super.layout()
        updateFit()
    }

    /// The same zoom math as photos, expressed in PDF points and AppKit points.
    var pageTransform: ViewTransform? {
        guard let doc = canvas.document, let page = canvas.currentPage, canvas.scaleFactor > 0 else { return nil }
        func size(_ page: PDFPage) -> CGSize {
            let rect = canvas.convert(page.bounds(for: .cropBox), from: page)
            return CGSize(width: rect.width / canvas.scaleFactor, height: rect.height / canvas.scaleFactor)
        }
        var extent = size(page)
        if twoPages {
            let i = pageIndex
            let partner = (i % 2 == 0) != canvas.displaysAsBook ? i + 1 : i - 1
            if (0..<doc.pageCount).contains(partner), let other = doc.page(at: partner) {
                let second = size(other)
                extent.width += second.width
                extent.height = max(extent.height, second.height)
            } else if scrolling { extent.width *= 2 }
        }
        let margins = canvas.pageBreakMargins
        let box = canvas.bounds.size
        let available = CGSize(width: box.width - (margins.left + margins.right) * (twoPages ? 2 : 1),
                               height: box.height - margins.top - margins.bottom)
        guard extent.width > 0, extent.height > 0, available.width > 0, available.height > 0 else { return nil }
        return ViewTransform(imageSize: extent, viewSize: available, mode: .actual(canvas.scaleFactor))
    }

    private func updateFit() {
        guard !fitting, let fitMode, let transform = pageTransform else { return }
        let scale = transform.withMode(fitMode).scale
        guard abs(scale - canvas.scaleFactor) > 0.0001 else { return }
        fitting = true
        canvas.scaleFactor = scale
        fitting = false
    }

    private func fit(_ mode: ZoomMode) {
        cancelMotion()
        canvas.autoScales = false
        fitMode = mode
        updateFit()
        updateControls()
    }

    func setScale(_ value: CGFloat) {
        fitMode = nil
        canvas.autoScales = false
        canvas.scaleFactor = value
        updateZoom()
    }

    @objc private func options(_ sender: NSButton) {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, checked: Bool = false) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.state = checked ? .on : .off
        }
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
        add("Fit Page", #selector(fitPage), checked: fitMode == .fit)
        add("Fit Width", #selector(fitWidth), checked: fitMode == .fitWidth)
        add("Fit Height", #selector(fitHeight), checked: fitMode == .fitHeight)
        add("Fill", #selector(fill), checked: fitMode == .fill)
        add("Actual Size", #selector(actualSize))
        add("Zoom In", #selector(larger))
        add("Zoom Out", #selector(smaller))
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY), in: sender)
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
        case .previous: canvas.goToPreviousPage(nil)
        case .next: canvas.goToNextPage(nil)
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
        if term != query { hit = nil; query = term }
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
        lookup?.cancel()
        resultLabel.isHidden = true
        fitToolbar()
    }

    func handle(_ event: NSEvent) -> Bool {
        guard canvas.document != nil else { return false }
        if event.type != .keyDown { return pointer.handle(event, selectsText: selectsText) }
        let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
        let key = KeyboardLayout.characters(for: event)?.lowercased() ?? event.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags == .command || (flags == [.command, .shift] && ["g", "+", "="].contains(key)) {
            switch key {
            case "f": search.selectText(nil)
            case "g": find(backwards: flags.contains(.shift))
            case "l": number.selectText(nil)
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
