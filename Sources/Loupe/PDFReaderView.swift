import AppKit
import PDFKit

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
    private var load: Task<Void, Never>?
    private var lookup: Task<Void, Never>?
    private var hit: PDFHit?
    private var query = ""
    private var initialPage: Int
    private var fitsWidth = false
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
        canvas.displayMode = .singlePageContinuous
        canvas.displayBox = .cropBox
        canvas.displaysPageBreaks = true
        canvas.isHidden = true
        bar.spacing = 6
        bar.isHidden = true
        func button(_ symbol: String, _ label: String, _ action: Selector) -> NSButton {
            let b = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label)!,
                             target: self, action: action)
            b.bezelStyle = .accessoryBarAction
            b.toolTip = label
            bar.addArrangedSubview(b)
            return b
        }
        _ = button("ellipsis.circle", "Reading options", #selector(options(_:)))
        _ = button("chevron.up", "Previous page", #selector(previous))
        _ = button("chevron.down", "Next page", #selector(next))
        number.alignment = .center
        number.setAccessibilityLabel("Page number")
        number.target = self
        number.action = #selector(jump)
        number.widthAnchor.constraint(equalToConstant: 55).isActive = true
        bar.addArrangedSubview(number)
        bar.addArrangedSubview(total)
        let minus = button("minus.magnifyingglass", "Zoom out (⌘−)", #selector(smaller))
        let plus = button("plus.magnifyingglass", "Zoom in (⌘+)", #selector(larger))
        let fit = button("arrow.up.left.and.arrow.down.right", "Fit page (⌘0)", #selector(fitPage))
        let width = button("arrow.left.and.right", "Fit width (⌘2)", #selector(fitWidth))
        search.placeholderString = "Find in PDF"
        search.delegate = self
        search.target = self
        search.action = #selector(findNext)
        search.sendsWholeSearchString = true
        search.widthAnchor.constraint(greaterThanOrEqualToConstant: 100).isActive = true
        bar.addArrangedSubview(search)
        resultLabel.font = .preferredFont(forTextStyle: .caption1)
        resultLabel.textColor = .secondaryLabelColor
        resultLabel.isHidden = true
        bar.addArrangedSubview(resultLabel)
        let back = button("chevron.left", "Previous match (⇧⌘G)", #selector(findPrevious))
        let forward = button("chevron.right", "Next match (⌘G)", #selector(findNext))
        for b in [minus, plus, fit, width, back, forward, resultLabel] as [NSView] {
            bar.setVisibilityPriority(.detachOnlyIfNecessary, for: b)
        }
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
        openDocument()
    }
    required init?(coder: NSCoder) { fatalError() }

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
            fitPage()
            if target > 0, let page = doc.page(at: target) { canvas.go(to: page) }
            changed()
            focus()
        }
    }

    func close() {
        initialPage = pageIndex
        load?.cancel()
        lookup?.cancel()
        NotificationCenter.default.removeObserver(self)
        canvas.document = nil
        password.stringValue = ""
    }

    func focus() { window?.makeFirstResponder(password.isHidden ? canvas : password) }

    @objc private func scaleChanged() {
        if !fitting { fitsWidth = false }
    }

    @objc private func changed() {
        if number.currentEditor() == nil { number.stringValue = String(max(0, pageIndex) + 1) }
        if fitsWidth && !fitting { updateWidth() }
        onPageChange?()
    }

    override func layout() {
        super.layout()
        if fitsWidth { updateWidth() }
    }

    private func updateWidth() {
        guard !fitting, let page = canvas.currentPage, canvas.bounds.width > 20 else { return }
        let rect = canvas.convert(page.bounds(for: .cropBox), from: page)
        guard rect.width > 0 else { return }
        let columns: CGFloat = canvas.displayMode == .twoUpContinuous ? 2 : 1
        let scale = canvas.scaleFactor * (canvas.bounds.width - 20) / (rect.width * columns)
        guard abs(scale - canvas.scaleFactor) > 0.001 else { return }
        fitting = true
        canvas.scaleFactor = scale
        fitting = false
    }

    @objc private func options(_ sender: NSButton) {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, checked: Bool = false) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.state = checked ? .on : .off
        }
        add("Continuous", #selector(continuous), checked: canvas.displayMode == .singlePageContinuous)
        add("Single Page", #selector(single), checked: canvas.displayMode == .singlePage)
        add("Two Pages", #selector(spread), checked: canvas.displayMode == .twoUpContinuous)
        menu.addItem(.separator())
        add("Fit Page", #selector(fitPage), checked: canvas.autoScales)
        add("Fit Width", #selector(fitWidth), checked: fitsWidth)
        add("Actual Size", #selector(actualSize))
        add("Zoom In", #selector(larger))
        add("Zoom Out", #selector(smaller))
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY), in: sender)
    }

    private func display(_ mode: PDFDisplayMode) {
        let page = canvas.currentPage
        canvas.displayMode = mode
        fitPage()
        if let page { canvas.go(to: page) }
    }

    @objc private func continuous() { display(.singlePageContinuous) }
    @objc private func single() { display(.singlePage) }
    @objc private func spread() { display(.twoUpContinuous) }

    @objc func fitPage() { fitsWidth = false; canvas.autoScales = true }
    @objc func fitWidth() { canvas.autoScales = false; fitsWidth = true; updateWidth() }
    @objc func actualSize() { fitsWidth = false; canvas.autoScales = false; canvas.scaleFactor = 1 }
    @objc private func larger() { fitsWidth = false; canvas.autoScales = false; canvas.zoomIn(nil) }
    @objc private func smaller() { fitsWidth = false; canvas.autoScales = false; canvas.zoomOut(nil) }
    @objc private func next() { canvas.goToNextPage(nil) }
    @objc private func previous() { canvas.goToPreviousPage(nil) }
    @objc private func jump() {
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
        canvas.clearSelection()
        resultLabel.isHidden = true
    }

    @objc private func findNext() { find(backwards: false) }
    @objc private func findPrevious() { find(backwards: true) }

    private func find(backwards: Bool) {
        lookup?.cancel()
        let term = search.stringValue
        guard !term.isEmpty else { resetSearch(); return }
        if term != query { hit = nil; query = term }
        resultLabel.stringValue = "Searching…"
        resultLabel.isHidden = false
        let start = pageIndex, key = password.stringValue
        lookup = Task(priority: .userInitiated) { [weak self, url, hit] in
            let result = try? await Self.worker.run {
                try PDFHit.find(url: url, password: key, query: term, start: start, after: hit, backwards: backwards)
            }
            guard let self, !Task.isCancelled else { return }
            guard let result, let page = canvas.document?.page(at: result.page),
                  let selection = page.selection(for: result.range) else {
                resultLabel.stringValue = "No matches"
                NSSound.beep()
                return
            }
            resultLabel.isHidden = true
            self.hit = result
            canvas.setCurrentSelection(selection, animate: false)
            canvas.go(to: selection)
        }
    }

    func cancelSearch() {
        lookup?.cancel()
        resultLabel.isHidden = true
    }

    func handle(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, canvas.document != nil else { return false }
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
        return false
    }
}
