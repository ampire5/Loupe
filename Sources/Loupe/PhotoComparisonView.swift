import AppKit
import LoupeCore
import LoupeRender
import QuartzCore

extension PhotoComparison.ZoomPreset {
    init?(keyAction: KeyAction) {
        switch keyAction {
        case .fit: self = .fit
        case .actual100: self = .actualSize
        default: return nil
        }
    }

    @MainActor init?(menuItem: NSMenuItem) {
        guard let name = menuItem.representedObject as? String, let action = KeyAction(rawValue: name) else { return nil }
        self.init(keyAction: action)
    }

    var keyAction: KeyAction { self == .fit ? .fit : .actual100 }
    var viewerMenuTitle: String { self == .fit ? "Fit" : "Actual Size" }

    func title(linked: Bool) -> String {
        switch self {
        case .fit: linked ? "Fit Both" : "Fit"
        case .actualSize: linked ? "Both at 100%" : "100%"
        }
    }
}

struct PhotoComparisonTitle {
    let name: String
    let origin: String?
    let narrowedOrigin: String?

    var text: String { origin.map { "\($0) › \(name)" } ?? name }

    init(_ url: URL, comparedWith other: URL?) {
        name = ArchivePath.displayName(url)
        guard let other, url != other, name == ArchivePath.displayName(other) else {
            origin = nil
            narrowedOrigin = nil
            return
        }
        // An archive's own name and full entry path are already in the label.
        let archive = ArchivePath.split(url)?.archive, otherArchive = ArchivePath.split(other)?.archive
        let parents = (archive ?? url).deletingLastPathComponent().pathComponents
        let otherParents = (otherArchive ?? other).deletingLastPathComponent().pathComponents
        let common = zip(parents.reversed(), otherParents.reversed()).prefix { $0.0 == $0.1 }.count
        var path = parents.suffix(common + 1).joined(separator: " › ")
        var otherPath = otherParents.suffix(common + 1).joined(separator: " › ")
        if path == otherPath {
            // A literal filename may spell the same text as an archive and its entry.
            if (archive == nil) != (otherArchive == nil) {
                path = archive == nil ? "File" : "Archive"
                otherPath = otherArchive == nil ? "File" : "Archive"
            } else {
                path = archive?.lastPathComponent ?? url.absoluteString
                otherPath = otherArchive?.lastPathComponent ?? other.absoluteString
            }
        }
        origin = path
        let sharedPrefix = zip(path, otherPath).prefix { $0.0 == $0.1 }.count
        // Keep the first different grapheme near the start when the tail has to be truncated.
        narrowedOrigin = sharedPrefix > 2 ? "…" + path.dropFirst(sharedPrefix - 2) : path
    }
}

/// A comparison tab has two render surfaces and one gesture model. Its cache session
/// is owned by the enclosing viewer tab, just like the regular photo viewer's.
@MainActor final class PhotoComparisonView: NSView {
    private typealias Side = PhotoComparison.Side
    private typealias ZoomPreset = PhotoComparison.ZoomPreset
    private static let dividerWidth: CGFloat = 1
    private static let headerInset: CGFloat = 12
    let files: [URL]
    private let left: Pane
    private let right: Pane
    private let link = NSButton(checkboxWithTitle: "Link Pan & Zoom", target: nil, action: nil)
    private let match = NSButton(title: "Match Visual Scale", target: nil, action: nil)
    private let matchStatus = NSTextField(wrappingLabelWithString: "")
    private let close = NSButton(title: "Done", target: nil, action: nil)
    var onClose: (() -> Void)?
    var onRetry: ((URL) -> Void)?
    private var comparison: PhotoComparison?
    private var active: Side = .left
    private var visible: Bool
    private var stopped = false
    private var config: Config
    private let history: FileViewHistory?
    private let historyVisibility = FileViewVisibility()
    private var tabOverviewVisible = false

    init(files: [URL], config: Config, visible: Bool, history: FileViewHistory? = nil,
         keys: @escaping @MainActor () -> KeyMap = { Settings.shared.inputMap.keys }) {
        self.files = files
        self.config = config
        self.visible = visible
        self.history = history
        left = Pane(url: files[0], title: PhotoComparisonTitle(files[0], comparedWith: files[1]), config: config, keys: keys)
        right = Pane(url: files[1], title: PhotoComparisonTitle(files[1], comparedWith: files[0]), config: config, keys: keys)
        super.init(frame: .zero)

        wantsLayer = true
        link.target = self
        link.action = #selector(toggleLink)
        match.target = self
        match.action = #selector(matchScale)
        close.target = self
        close.action = #selector(closeComparison)
        close.toolTip = "Close comparison (Esc or ⌘W)"
        close.setAccessibilityLabel("Close Comparison")
        matchStatus.font = .systemFont(ofSize: 11)
        matchStatus.textColor = .secondaryLabelColor
        matchStatus.alignment = .center
        let buttons = NSStackView(views: [link, match, close])
        buttons.spacing = 12
        let controls = NSStackView(views: [buttons, matchStatus])
        controls.orientation = .vertical
        controls.spacing = 12
        controls.alignment = .centerX

        let divider = NSBox()
        divider.boxType = .separator
        for view in [controls, left, right, divider] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            controls.centerXAnchor.constraint(equalTo: centerXAnchor),
            controls.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            controls.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8),
            controls.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            left.leadingAnchor.constraint(equalTo: leadingAnchor),
            left.trailingAnchor.constraint(equalTo: divider.leadingAnchor),
            left.topAnchor.constraint(equalTo: controls.bottomAnchor, constant: 8),
            left.bottomAnchor.constraint(equalTo: bottomAnchor),
            right.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            right.trailingAnchor.constraint(equalTo: trailingAnchor),
            right.topAnchor.constraint(equalTo: left.topAnchor),
            right.bottomAnchor.constraint(equalTo: bottomAnchor),
            right.widthAnchor.constraint(equalTo: left.widthAnchor),
            divider.widthAnchor.constraint(equalToConstant: Self.dividerWidth),
            divider.topAnchor.constraint(equalTo: left.topAnchor),
            divider.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        for side in Side.allCases {
            let pane = pane(side)
            let canvas = pane.canvas
            canvas.onSelect = { [weak self] in self?.select(side) }
            canvas.onPan = { [weak self] delta in self?.pan(side, by: delta) }
            canvas.onZoom = { [weak self] multiplier, anchor in self?.zoom(side, by: multiplier, at: anchor) }
            canvas.onSwitchSide = { [weak self] in self?.focus(side.other) }
            canvas.onZoomPreset = { [weak self] preset in self?.applyZoomPreset(preset, from: side) }
            pane.onZoomPreset = { [weak self] preset in
                self?.applyZoomPreset(preset, from: side)
                self?.focus(side)
            }
            pane.onRetry = { [weak self] in self?.retry(side) }
        }
        updateControls()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        // Both origins must shorten together: a shortened origin can otherwise match the other full label.
        let available = (bounds.width - Self.dividerWidth) / 2 - 2 * Self.headerInset
        let compact = available > 0 && available < max(left.fullOriginWidth, right.fullOriginWidth)
        left.setCompactOrigin(compact)
        right.setCompactOrigin(compact)
        updateGeometry()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateGeometry()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        setHistoryVisible(false)
        updateHistoryVisibility()
        if window == nil { stopCanvases() }
        else { draw() }
    }

    override func viewDidHide() {
        super.viewDidHide()
        updateHistoryVisibility()
        stopCanvases()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        updateHistoryVisibility()
        left.needsRedraw()
        right.needsRedraw()
        draw()
    }

    override func updateLayer() { layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor }
    override var wantsUpdateLayer: Bool { true }

    func focus() { focus(active) }

    func zoomMenuTitle(_ preset: PhotoComparison.ZoomPreset) -> String {
        preset.title(linked: comparison?.isLinked == true)
    }

    static func showZoomKey(of action: KeyAction, on item: NSMenuItem, using keys: KeyMap) {
        item.showKey(of: action, using: keys)
        let code: UInt16? = switch item.keyEquivalent {
        case "Esc", "\u{1B}": 53
        case "\t", "\u{19}": 48
        default: nil
        }
        guard let code, reservesKey(code, modifiers: item.keyEquivalentModifierMask) else { return }
        item.keyEquivalent = ""
        item.keyEquivalentModifierMask = []
    }

    private static func reservesKey(_ code: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        let modifiers = modifiers.intersection([.command, .option, .control, .shift])
        return (code == 48 && modifiers == .shift) || (code == 53 && modifiers.isEmpty)
    }

    var canZoomActivePhoto: Bool { visible && comparison?.isAvailable(active) == true }

    func applyZoomPreset(_ preset: PhotoComparison.ZoomPreset) { applyZoomPreset(preset, from: active) }

    private func focus(_ side: Side) {
        select(side)
        window?.makeFirstResponder(pane(side).canvas)
    }

    func setVisible(_ visible: Bool) {
        guard !stopped, visible != self.visible else { return }
        self.visible = visible
        updateHistoryVisibility()
        if visible {
            left.needsRedraw()
            right.needsRedraw()
            updateGeometry()
        }
        else {
            releasePhotos()
            stopCanvases()
        }
    }

    func stopRendering() {
        guard !stopped else { return }
        stopped = true
        visible = false
        updateHistoryVisibility()
        onRetry = nil
        onClose = nil
        releasePhotos()
        stopCanvases()
    }

    private func stopCanvases() {
        left.canvas.stopRendering()
        right.canvas.stopRendering()
    }

    func setTabOverviewVisible(_ covered: Bool) {
        guard covered != tabOverviewVisible else { return }
        tabOverviewVisible = covered
        updateHistoryVisibility()
    }

    private func updateHistoryVisibility() {
        setHistoryVisible(visible && window != nil && !isHiddenOrHasHiddenAncestor && !tabOverviewVisible)
    }

    private func setHistoryVisible(_ showsHistory: Bool) {
        guard let history else { return }
        guard showsHistory != historyVisibility.isVisible else { return }
        historyVisibility.setVisible(showsHistory)
        for pane in [left, right] {
            if !showsHistory {
                history.cancelWait(for: pane.historyClient)
                pane.historyReceipt = nil
            } else {
                pane.needsRedraw()
            }
        }
    }

    private func releasePhotos() {
        left.canvas.clearGesture()
        right.canvas.clearGesture()
        left.releasePhoto()
        right.releasePhoto()
    }

    func receive(_ entry: CacheEntryView<TiledImage>, for url: URL) {
        guard visible, let index = files.firstIndex(of: url) else { return }
        let pane = index == 0 ? left : right
        guard !pane.retryPending else { return }
        pane.receive(entry, applyingOrientation: config.exifOrientation)
        updateGeometry()
    }

    func finishRetry(_ entry: CacheEntryView<TiledImage>?, for url: URL) {
        guard visible, let index = files.firstIndex(of: url) else { return }
        let pane = index == 0 ? left : right
        guard pane.finishRetry() else { return }
        if let entry { receive(entry, for: url) }
    }

    func applyConfig(_ config: Config) {
        guard config != self.config else { return }
        let orientationChanged = config.exifOrientation != self.config.exifOrientation
        let needsRefit = orientationChanged || config.fitUpscale != self.config.fitUpscale
        self.config = config
        if needsRefit { comparison = nil }
        if orientationChanged {
            left.releasePhoto()
            right.releasePhoto()
        }
        left.canvas.applyConfig(config)
        right.canvas.applyConfig(config)
        updateGeometry()
    }

    private func pane(_ side: Side) -> Pane { side == .left ? left : right }

    private func select(_ side: Side) {
        guard active != side else { return }
        active = side
        updateControls()
    }

    private func updateGeometry() {
        guard visible else { return }
        let l = left.canvas.syncDrawableSize(), r = right.canvas.syncDrawableSize()
        guard l.width > 0, l.height > 0, r.width > 0, r.height > 0 else { return }
        if comparison == nil {
            comparison = PhotoComparison(
                ViewTransform(imageSize: .zero, viewSize: l, fitUpscale: config.fitUpscale),
                ViewTransform(imageSize: .zero, viewSize: r, fitUpscale: config.fitUpscale)
            )
        }
        comparison?.updateImages(left: left.imageSize, right: right.imageSize)
        comparison?.resize(left: l, right: r)
        draw()
    }

    private func draw() {
        guard visible, window != nil, !isHiddenOrHasHiddenAncestor, let comparison else { return }
        for side in Side.allCases {
            let pane = pane(side)
            if let history, historyVisibility.isVisible, pane.imageSize != nil,
               !pane.historyVisit.isConfirmed, pane.historyReceipt == nil {
                let file = files[side == .left ? 0 : 1]
                guard let receipt = history.presentation(for: file, client: pane.historyClient,
                    visibility: historyVisibility, visit: pane.historyVisit, retry: { [weak self] in
                        DispatchQueue.main.async { [weak self] in self?.draw() }
                    }) else { continue }
                pane.historyReceipt = receipt
                pane.needsRedraw()
            }
            pane.draw(comparison[side])
        }
        updateControls()
    }

    private func updateControls() {
        let ready = comparison?.bothAvailable == true
        let linked = comparison?.isLinked == true
        if link.isEnabled != ready { link.isEnabled = ready }
        let linkState: NSControl.StateValue = linked ? .on : .off
        if link.state != linkState { link.state = linkState }
        left.setLinkedZoomTitles(linked)
        right.setLinkedZoomTitles(linked)
        let reason: String = switch comparison.map({ $0.matchScaleLimit(from: active) }) ?? .missingPhoto {
        case .missingPhoto: "Both photos must be available to match their size."
        case .differentProportions: "Matching size requires the same proportions."
        case .zoomLimit: "The other photo cannot reach this size. Adjust the active photo’s zoom."
        case nil: ""
        }
        if matchStatus.stringValue != reason {
            matchStatus.stringValue = reason
            matchStatus.isHidden = reason.isEmpty
            match.toolTip = reason.isEmpty ? "Match the active photo’s displayed size once." : reason
        }
        if match.isEnabled != reason.isEmpty { match.isEnabled = reason.isEmpty }
        left.setActive(active == .left)
        right.setActive(active == .right)
    }

    @objc private func toggleLink() {
        comparison?.isLinked = link.state == .on
        updateControls()
        focus()
    }

    @objc private func matchScale() {
        comparison?.matchScale(from: active)
        draw()
        focus()
    }

    @objc private func closeComparison() { onClose?() }

    private func retry(_ side: Side) {
        guard visible, let onRetry, pane(side).beginRetry() else { return }
        comparison?.preserveFramingOnArrival()
        focus(side)
        onRetry(files[side == .left ? 0 : 1])
    }

    private func pan(_ side: Side, by delta: CGVector) {
        if active != side { select(side) }
        comparison?.pan(from: side, by: delta)
        draw()
    }

    private func zoom(_ side: Side, by multiplier: Double, at anchor: CGPoint) {
        if active != side { select(side) }
        comparison?.zoom(from: side, by: multiplier, anchor: anchor)
        draw()
    }

    private func applyZoomPreset(_ preset: ZoomPreset, from side: Side) {
        guard visible, comparison?.isAvailable(side) == true else { return }
        select(side)
        comparison?.setZoomPreset(preset, from: side)
        draw()
    }

    private final class Pane: NSView, NSMenuDelegate {
        let canvas: Canvas
        private let title: PhotoComparisonTitle
        private var active: Bool?
        private let name: NSTextField
        private let origin: NSTextField?
        let fullOriginWidth: CGFloat
        private var usesCompactOrigin = false
        private let scale = NSPopUpButton(frame: .zero, pullsDown: true)
        private var scaleValue: String?
        private let fit = NSMenuItem(title: "Fit", action: nil, keyEquivalent: "")
        private let actualSize = NSMenuItem(title: "100%", action: nil, keyEquivalent: "")
        var onZoomPreset: ((ZoomPreset) -> Void)?
        var onRetry: (() -> Void)?
        private let status = NSTextField(wrappingLabelWithString: "Loading…")
        private let retry = NSButton(title: "Retry", target: nil, action: nil)
        private var failure: String?
        private(set) var retryPending = false
        private var image: TiledImage?
        private var orientation: ImageOrientation = .up
        private var thumbnailPixelSize: PixelSize?
        private var lastTransform: ViewTransform?
        private(set) var imageSize: CGSize?
        let historyClient = UUID()
        let historyVisit = FileViewVisit()
        var historyReceipt: FileViewReceipt?

        init(url: URL, title: PhotoComparisonTitle, config: Config, keys: @escaping @MainActor () -> KeyMap) {
            self.title = title
            let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
            name = NSTextField(labelWithString: title.name)
            let originField = title.origin.map { path in
                let field = NSTextField(labelWithString: "✓  \(path) ›")
                field.font = font
                field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                return field
            }
            origin = originField
            fullOriginWidth = originField?.intrinsicContentSize.width ?? 0
            canvas = Canvas(config: config, keys: keys)
            super.init(frame: .zero)
            let path = url.isFileURL ? ArchivePath.copyText(url) : title.text
            name.lineBreakMode = .byTruncatingMiddle
            name.toolTip = path
            name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            name.font = font
            scale.controlSize = .small
            scale.isBordered = false
            scale.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            scale.addItem(withTitle: "")
            scale.menu?.delegate = self
            scale.menu?.autoenablesItems = false
            for item in [fit, actualSize] {
                item.target = self
                item.action = #selector(chooseZoomPreset(_:))
                scale.menu?.addItem(item)
            }
            scale.setAccessibilityElement(true)
            scale.setAccessibilityRole(.popUpButton)
            scale.setAccessibilityLabel("Zoom for \(title.text)")
            scale.isHidden = true
            scale.setContentCompressionResistancePriority(.required, for: .horizontal)
            status.alignment = .center
            status.textColor = .white
            status.wantsLayer = true
            status.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.9).cgColor
            retry.controlSize = .small
            retry.target = self
            retry.action = #selector(retryPhoto)
            retry.setAccessibilityLabel("Retry \(title.text)")
            retry.isHidden = true
            for view in [canvas, name, scale, status, retry] {
                view.translatesAutoresizingMaskIntoConstraints = false
                addSubview(view)
            }
            if let origin {
                // Give the distinguishing path the full pane width before the filename and zoom share a row.
                origin.toolTip = path
                origin.lineBreakMode = .byTruncatingTail
                origin.setAccessibilityElement(false)
                origin.translatesAutoresizingMaskIntoConstraints = false
                addSubview(origin)
                NSLayoutConstraint.activate([
                    origin.leadingAnchor.constraint(equalTo: name.leadingAnchor),
                    origin.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -PhotoComparisonView.headerInset),
                    origin.topAnchor.constraint(equalTo: topAnchor, constant: 3),
                    name.topAnchor.constraint(equalTo: origin.bottomAnchor),
                ])
            } else {
                name.topAnchor.constraint(equalTo: topAnchor, constant: 3).isActive = true
            }
            NSLayoutConstraint.activate([
                name.leadingAnchor.constraint(equalTo: leadingAnchor, constant: PhotoComparisonView.headerInset),
                scale.leadingAnchor.constraint(greaterThanOrEqualTo: name.trailingAnchor, constant: 8),
                scale.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -PhotoComparisonView.headerInset),
                scale.centerYAnchor.constraint(equalTo: name.centerYAnchor),
                canvas.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 6),
                canvas.leadingAnchor.constraint(equalTo: leadingAnchor),
                canvas.trailingAnchor.constraint(equalTo: trailingAnchor),
                canvas.bottomAnchor.constraint(equalTo: bottomAnchor),
                status.centerXAnchor.constraint(equalTo: canvas.centerXAnchor),
                status.centerYAnchor.constraint(equalTo: canvas.centerYAnchor),
                status.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -24),
                retry.centerXAnchor.constraint(equalTo: status.centerXAnchor),
                retry.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 8),
            ])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        func setCompactOrigin(_ compact: Bool) {
            guard usesCompactOrigin != compact else { return }
            usesCompactOrigin = compact
            updateOriginLabel()
        }

        func setLinkedZoomTitles(_ linked: Bool) {
            let fitTitle = ZoomPreset.fit.title(linked: linked)
            let actualTitle = ZoomPreset.actualSize.title(linked: linked)
            if fit.title != fitTitle { fit.title = fitTitle }
            if actualSize.title != actualTitle { actualSize.title = actualTitle }
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            let keys = canvas.keys()
            PhotoComparisonView.showZoomKey(of: .fit, on: fit, using: keys)
            PhotoComparisonView.showZoomKey(of: .actual100, on: actualSize, using: keys)
        }

        @objc private func chooseZoomPreset(_ sender: NSMenuItem) {
            onZoomPreset?(sender === fit ? .fit : .actualSize)
        }

        @objc private func retryPhoto() { onRetry?() }

        func beginRetry() -> Bool {
            guard failure != nil, !retryPending else { return false }
            retryPending = true
            retry.isHidden = true
            status.stringValue = "Retrying…"
            return true
        }

        func finishRetry() -> Bool {
            guard retryPending else { return false }
            retryPending = false
            status.stringValue = failure ?? "Loading…"
            retry.isHidden = failure == nil
            return true
        }

        private func updateOriginLabel() {
            guard let origin, let full = title.origin else { return }
            let path = usesCompactOrigin ? title.narrowedOrigin ?? full : full
            let marker = active == true ? "✓  " : ""
            let text = "\(marker)\(path) ›"
            if origin.stringValue != text { origin.stringValue = text }
        }

        func setActive(_ active: Bool) {
            guard self.active != active else { return }
            self.active = active
            if origin != nil {
                updateOriginLabel()
            } else {
                name.stringValue = active ? "✓  " + title.name : title.name
            }
            name.setAccessibilityLabel(title.text)
            canvas.setAccessibilityLabel(active ? title.text + ", active photo" : title.text)
            let color: NSColor = active ? .controlAccentColor : .labelColor
            (origin ?? name).textColor = color
        }

        func receive(_ entry: CacheEntryView<TiledImage>, applyingOrientation: Bool) {
            image = nil
            thumbnailPixelSize = nil
            needsRedraw()
            failure = entry.failure
            status.stringValue = failure ?? "Loading…"
            retry.isHidden = failure == nil
            guard entry.failure == nil, let pyramid = entry.pyramid, pyramid.finestResidentLevel != nil,
                  let info = entry.info else {
                status.isHidden = false
                imageSize = nil
                return
            }
            image = pyramid
            status.isHidden = true
            orientation = info.drawOrientation(applying: applyingOrientation, seeded: entry.pyramidIsSeeded)
            thumbnailPixelSize = entry.thumbnailPixelSize.map { orientation.orientedSize($0) }
            let size = info.displaySize(applying: applyingOrientation)
            imageSize = CGSize(width: size.width, height: size.height)
        }

        func needsRedraw() { lastTransform = nil }

        func releasePhoto() {
            historyReceipt = nil
            image = nil
            imageSize = nil
            thumbnailPixelSize = nil
            setScaleLabel(nil)
            if let lastTransform { canvas.drawPhoto(nil, orientation: .up, transform: lastTransform) }
            status.stringValue = "Loading…"
            status.isHidden = false
            failure = nil
            retryPending = false
            retry.isHidden = true
            needsRedraw()
        }

        func draw(_ transform: ViewTransform) {
            guard lastTransform != transform else { return }
            if lastTransform?.drawnScale != transform.drawnScale {
                setScaleLabel(scaleLabel(for: transform))
            }
            lastTransform = transform
            canvas.drawPhoto(image, orientation: orientation, transform: transform, receipt: historyReceipt)
        }

        private func scaleLabel(for transform: ViewTransform) -> String? {
            guard let image, let finest = image.finestResidentLevel else { return nil }
            let drawnScale = transform.drawnScale // Drawable pixels per image pixel, as in TileRenderer.
            let needed = TileGrid.level(forScale: drawnScale, levelCount: image.grid.levelCount)
            // A thumbnail can have been enlarged to fill the coarsest level before upload.
            let sourceScale = min(drawnScale, 1)
            let thumbnailIsTooSmall = thumbnailPixelSize.map {
                transform.imageSize.width * sourceScale > Double($0.width)
                    || transform.imageSize.height * sourceScale > Double($0.height)
            } ?? false
            let percent = transform.scale.formatted(.percent.precision(.fractionLength(0...2)))
            return finest > needed || thumbnailIsTooSmall ? "Preview · \(percent)" : percent
        }

        private func setScaleLabel(_ value: String?) {
            guard scaleValue != value else { return }
            scaleValue = value
            scale.item(at: 0)?.title = value ?? ""
            scale.setAccessibilityValue(value)
            scale.isHidden = value == nil
            canvas.setAccessibilityValue(value)
        }
    }

    private final class Canvas: NSView {
        private var config: Config
        let keys: @MainActor () -> KeyMap
        private var renderLoop: RenderLoop?
        private var zoomDragAnchor: CGPoint?
        private var sentBackingScale: CGFloat = 0
        private var metal: CAMetalLayer { layer as! CAMetalLayer }
        var onSelect: (() -> Void)?
        var onPan: ((CGVector) -> Void)?
        var onZoom: ((Double, CGPoint) -> Void)?
        var onSwitchSide: (() -> Void)?
        var onZoomPreset: ((ZoomPreset) -> Void)?

        init(config: Config, keys: @escaping @MainActor () -> KeyMap) {
            self.config = config
            self.keys = keys
            super.init(frame: .zero)
            wantsLayer = true
            layerContentsPlacement = .center
            setAccessibilityElement(true)
            setAccessibilityRole(.image)
            setAccessibilityHelp("Use arrow keys to pan, plus and minus to zoom, and Shift-Tab to switch photos. Open the zoom menu for Fit and 100%.")
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override func makeBackingLayer() -> CALayer {
            let layer = CAMetalLayer()
            layer.device = MetalContext.shared.device
            layer.pixelFormat = .bgra8Unorm_srgb
            layer.colorspace = CGColorSpace(name: CGColorSpace.displayP3)
            layer.framebufferOnly = false
            layer.isOpaque = true
            layer.backgroundColor = config.background.cgColor
            return layer
        }

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            onSelect?()
            return true
        }

        override var acceptsFirstResponder: Bool { true }
        override var isFlipped: Bool { true }
        override func updateLayer() {}
        override var wantsUpdateLayer: Bool { true }

        var drawableSize: CGSize { metal.drawableSize }

        func syncDrawableSize() -> CGSize {
            let backing = window?.backingScaleFactor ?? 1
            let size = CGSize(width: (bounds.width * backing).rounded(), height: (bounds.height * backing).rounded())
            if size.width > 0, size.height > 0 {
                if metal.contentsScale != backing { metal.contentsScale = backing }
                if metal.drawableSize != size { metal.drawableSize = size }
            }
            return size
        }

        func drawPhoto(_ image: TiledImage?, orientation: ImageOrientation, transform: ViewTransform,
                       receipt: FileViewReceipt? = nil) {
            let loop: RenderLoop
            if let renderLoop {
                loop = renderLoop
            } else {
                guard image != nil else { return }
                loop = RenderLoop(layer: metal)
                loop.setResampling(ResampleSettings(config: config))
                loop.setTransparency(TransparencySettings(config: config))
                loop.setBackground(config.background)
                renderLoop = loop
            }
            if sentBackingScale != metal.contentsScale {
                sentBackingScale = metal.contentsScale
                loop.setBackingScale(sentBackingScale)
            }
            let pages = image.map {
                RenderPages(first: RenderPage(image: $0, orientation: orientation, color: nil,
                                              rect: CGRect(origin: .zero, size: transform.imageSize), viewReceipt: receipt))
            } ?? .none
            loop.update(pages: pages, transform: transform)
        }

        func applyConfig(_ config: Config) {
            let previous = self.config
            self.config = config
            if config.background != previous.background {
                metal.backgroundColor = config.background.cgColor
                renderLoop?.setBackground(config.background)
            }
            let resampling = ResampleSettings(config: config)
            if resampling != ResampleSettings(config: previous) { renderLoop?.setResampling(resampling) }
            let transparency = TransparencySettings(config: config)
            if transparency != TransparencySettings(config: previous) { renderLoop?.setTransparency(transparency) }
        }

        func stopRendering() {
            renderLoop?.stop()
            renderLoop = nil
            sentBackingScale = 0
        }

        func clearGesture() { zoomDragAnchor = nil }

        private func point(_ event: NSEvent) -> CGPoint {
            let location = convert(event.locationInWindow, from: nil)
            let backing = window?.backingScaleFactor ?? 1
            return CGPoint(x: location.x * backing, y: location.y * backing)
        }

        private func select() {
            onSelect?()
            window?.makeFirstResponder(self)
        }

        override func mouseDown(with event: NSEvent) { select() }
        override func mouseDragged(with event: NSEvent) {
            let backing = window?.backingScaleFactor ?? 1
            onPan?(CGVector(dx: event.deltaX * backing, dy: event.deltaY * backing))
        }

        override func rightMouseDown(with event: NSEvent) {
            select()
            zoomDragAnchor = point(event)
        }
        override func rightMouseDragged(with event: NSEvent) {
            guard let zoomDragAnchor else { return }
            let direction = config.rmbZoomInvert ? 1.0 : -1.0
            let travel = RMBZoom.pointsPerDoubling(speed: config.rmbZoomSpeed)
            onZoom?(exp2(direction * event.deltaY / travel), zoomDragAnchor)
        }
        override func rightMouseUp(with event: NSEvent) { zoomDragAnchor = nil }

        override func magnify(with event: NSEvent) {
            if event.phase == .began { select() }
            onZoom?(max(0.01, 1 + event.magnification), point(event))
        }

        override func scrollWheel(with event: NSEvent) {
            if event.momentumPhase.isEmpty { select() }
            if event.modifierFlags.contains(.command) {
                let divisor = event.hasPreciseScrollingDeltas ? 120.0 : 6.0
                onZoom?(exp2(event.scrollingDeltaY / divisor), point(event))
            } else {
                let factor = (window?.backingScaleFactor ?? 1) * (event.hasPreciseScrollingDeltas ? 1 : 16)
                onPan?(CGVector(dx: event.scrollingDeltaX * factor, dy: event.scrollingDeltaY * factor))
            }
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if event.type == .keyDown, window?.isKeyWindow == true, window?.firstResponder === self,
               handleZoomPreset(event) { return true }
            return super.performKeyEquivalent(with: event)
        }

        override func keyDown(with event: NSEvent) {
            if event.keyCode == 48 && PhotoComparisonView.reservesKey(event.keyCode, modifiers: event.modifierFlags) {
                onSwitchSide?()
                return
            }
            if handleZoomPreset(event) { return }
            let view = drawableSize
            let center = CGPoint(x: view.width / 2, y: view.height / 2)
            if event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
                switch event.keyCode {
                case 123: onPan?(CGVector(dx: view.width * 0.1, dy: 0)); return
                case 124: onPan?(CGVector(dx: -view.width * 0.1, dy: 0)); return
                case 125: onPan?(CGVector(dx: 0, dy: -view.height * 0.1)); return
                case 126: onPan?(CGVector(dx: 0, dy: view.height * 0.1)); return
                default: break
                }
                switch event.charactersIgnoringModifiers {
                case "+", "=": onZoom?(2.0.squareRoot(), center); return
                case "-": onZoom?(1 / 2.0.squareRoot(), center); return
                default: break
                }
            }
            super.keyDown(with: event)
        }

        private func handleZoomPreset(_ event: NSEvent) -> Bool {
            let flags = event.modifierFlags
            guard flags.isDisjoint(with: [.command, .control]),
                  !PhotoComparisonView.reservesKey(event.keyCode, modifiers: flags) else { return false }
            var modifiers: KeyModifiers = []
            if flags.contains(.shift) { modifiers.insert(.shift) }
            if flags.contains(.option) { modifiers.insert(.option) }
            let key = KeyboardLayout.characters(for: event)?.lowercased()
            let keys = self.keys()
            guard case .action(.action(let action)) = keys.lookup(keyCode: event.keyCode, character: key,
                modifiers: modifiers, isRepeat: false), let preset = ZoomPreset(keyAction: action) else { return false }
            if !event.isARepeat || keys.lookup(keyCode: event.keyCode, character: key, modifiers: modifiers,
                isRepeat: true) != .ignoredRepeat {
                onZoomPreset?(preset)
            }
            return true
        }
    }
}
