import AppKit
import HomeChrome
import HomeScreenModel
import LoupeCore

enum ZoomWorkflow: Int, CaseIterable {
    case manual, smart, cinema

    init(mode: SmartZoomMode, cinematic: Bool) {
        self = mode == .off ? .manual : (cinematic ? .cinema : .smart)
    }

    var title: String {
        switch self { case .manual: "Manual"; case .smart: "SmartZoom"; case .cinema: "Cinema" }
    }
}

enum ViewerStatusAction: Equatable {
    case workflow(ZoomWorkflow)
    case info, advanced, labels, inspectDirector, moreLikeThis
    case position(Int), key(KeyAction), zoomPercent(Double)
    case mode(SmartZoomMode), profile(String), group(SubjectKind?)
}

struct ViewerStatusChoices {
    var profiles: [String] = []
    var groups: [SubjectKind] = []
    var selectedGroup: SubjectKind?
}

/// One retained 36 pt surface, with content-sized sections and a bounded native toolbar width.
@MainActor final class ViewerToolbarStatusView: NSView {
    static let height: CGFloat = 36
    private static let top: CGFloat = 18
    private static let bottom: CGFloat = 1
    private static let row: CGFloat = 17
    var onAction: ((ViewerStatusAction) -> Void)?
    var choices: (() -> ViewerStatusChoices)?
    // In a unified toolbar NSGlassEffectView samples even higher sibling
    // layers on macOS 27. Keep the blur confined to the backdrop instead.
    private let glass = NSVisualEffectView()
    private let foreground = NSView()
    private let titleLabel = NSTextField(labelWithString: "Loupe")
    private let folderLabel = NSTextField(labelWithString: "")
    let positionButton = NSButton(title: "—", target: nil, action: nil)
    private let labelsButton = NSButton(title: "", target: nil, action: nil)
    private let compactInfo = NSButton(title: "", target: nil, action: nil)
    let metadataButton = NSButton(title: "", target: nil, action: nil)
    private let exposureLabels = (0..<5).map { _ in NSTextField(labelWithString: "") }
    private let noExposure = NSTextField(labelWithString: "—")
    let zoomButton = NSButton(title: "100%", target: nil, action: nil)
    let profileButton = NSButton(title: "Vision", target: nil, action: nil)
    let groupButton = NSButton(title: "—", target: nil, action: nil)
    private let profileLabel = NSTextField(labelWithString: "Profile")
    private let groupLabel = NSTextField(labelWithString: "Group")
    private let dividers = [NSView(), NSView()]
    private let progress = NSView()
    private let cutClock = CutClockView()
    func updateTransport(_ sample: MontageReadout) {
        let hidden = cutClock.isHidden
        cutClock.update(sample)
        if hidden != cutClock.isHidden { needsLayout = true }
    }
    private var status = ImageStatus()
    private var zoomTitle = "100%"
    private var percentTitle = "100%"
    private var preferredZoomWidth: CGFloat = 42
    private var shownZoomMode: ZoomMode?
    private var hasStatus = false
    private var exposure: ImageStatus.Fact?
    private var zoomDetails: ImageStatus.ZoomDetails?
    private var numericPanels: [ViewerStatusPopover.Kind: ViewerStatusPopover] = [:]
    private var popover: NSPopover?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // NSToolbar owns this view's frame. A self-width constraint becomes its fitting minimum on macOS 26.
        translatesAutoresizingMaskIntoConstraints = false
        appearance = NSAppearance(named: .darkAqua)
        glass.material = .hudWindow
        glass.blendingMode = .withinWindow
        glass.state = .active
        glass.wantsLayer = true
        glass.layer?.cornerRadius = 12
        glass.layer?.cornerCurve = .continuous
        glass.layer?.masksToBounds = true
        glass.layer?.borderWidth = 0.5
        glass.layer?.borderColor = ProCameraStyle.separator.cgColor
        glass.frame = bounds
        glass.autoresizingMask = [.width, .height]
        addSubview(glass)
        // Keep controls out of the effect subtree during native toolbar reparenting.
        foreground.wantsLayer = true
        foreground.layer?.cornerRadius = 12
        foreground.layer?.cornerCurve = .continuous
        foreground.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.35).cgColor
        foreground.frame = glass.frame
        foreground.autoresizingMask = [.width, .height]
        addSubview(foreground, positioned: .above, relativeTo: glass)
        for label in [titleLabel, folderLabel, noExposure, profileLabel, groupLabel] + exposureLabels {
            label.font = .systemFont(ofSize: 11)
            label.textColor = ProCameraStyle.primary
            label.lineBreakMode = .byTruncatingMiddle
            label.maximumNumberOfLines = 1
            foreground.addSubview(label)
        }
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        for label in [folderLabel, noExposure, profileLabel, groupLabel] { label.textColor = ProCameraStyle.secondary }
        configure(positionButton, "Go to Photo", #selector(positionClicked))
        configure(labelsButton, "Photo & Set Labels (⌘K)", #selector(labelsClicked), symbol: "tag")
        configure(compactInfo, "Photo information", #selector(infoClicked), symbol: "info.circle")
        configure(metadataButton, "Photo information", #selector(infoClicked))
        configure(zoomButton, "Zoom", #selector(zoomClicked))
        configure(profileButton, "SmartZoom profile", #selector(profileClicked))
        configure(groupButton, "Subject group", #selector(groupClicked))
        zoomButton.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        compactInfo.contentTintColor = ProCameraStyle.secondary
        for button in [positionButton, metadataButton] {
            button.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        }
        for label in exposureLabels {
            label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        }
        for value in [profileButton, groupButton] { value.font = .systemFont(ofSize: 12, weight: .medium) }

        for divider in dividers {
            divider.wantsLayer = true
            divider.layer?.backgroundColor = ProCameraStyle.separator.withAlphaComponent(0.14).cgColor
            foreground.addSubview(divider)
        }
        progress.wantsLayer = true
        progress.layer?.backgroundColor = ProCameraStyle.secondary.cgColor
        foreground.addSubview(progress)
        foreground.addSubview(cutClock)
        heightAnchor.constraint(equalToConstant: Self.height).isActive = true
        toolTip = "Current photo, EXIF and zoom controls"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Self.height) }

    private func configure(_ button: NSButton, _ label: String, _ action: Selector, symbol: String? = nil) {
        button.target = self
        button.action = action
        button.isBordered = false
        button.bezelStyle = .inline
        button.font = .systemFont(ofSize: 11)
        button.alignment = .left
        button.contentTintColor = ProCameraStyle.primary
        button.cell?.lineBreakMode = .byTruncatingTail
        button.cell?.wraps = false
        button.setAccessibilityLabel(label)
        button.toolTip = label
        if let symbol {
            button.image = Icons.symbol(symbol, pointSize: 11, description: label)
            button.imagePosition = .imageOnly
        }
        foreground.addSubview(button)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        measuredSections = nil
        if window == nil { dismissPopover() }
    }

    private var director: DirectorStatus?
    func update(_ new: ImageStatus, zoomMode: ZoomMode? = nil, director: DirectorStatus? = nil) {
        guard !hasStatus || new != status || zoomMode != shownZoomMode || self.director != director else { return }
        self.director = director
        shownZoomMode = zoomMode
        hasStatus = true
        if new.photo != status.photo {
            exposure = nil
            dismissPopover()
        } else if popover?.isShown == true, let page = popover?.contentViewController as? ViewerStatusPopover {
            if page.kind == .position, new.count != status.count { page.updatePhotoCount(new.count) }
            if page.kind == .zoom, let scale = new.zoomDetails?.scale, scale != status.zoomDetails?.scale {
                page.updateZoomScale(scale)
            }
        }
        status = new
        if !new.pending.contains(.exposure) || exposure == nil { exposure = new.facts.first { $0.kind == .exposure } }
        zoomDetails = new.value(.zoom) == nil && director != nil ? nil : new.zoomDetails
        set(titleLabel, new.title.isEmpty ? "Loupe" : new.title)
        titleLabel.textColor = ProCameraStyle.color(new.titleTone, monochrome: false)
        // A root-volume display-name lookup would perform synchronous I/O. The pure path label suffices here.
        set(folderLabel, directorLine(director?.position ?? new.note ?? ""))
        folderLabel.textColor = ProCameraStyle.color(new.note == nil ? .quiet : new.noteTone, monochrome: false)
        folderLabel.toolTip = director?.hint ?? new.note ?? new.folder?.path
        set(positionButton, new.value(.position) ?? "—")
        positionButton.toolTip = new.value(.position).map { "Go to Photo (\($0))" } ?? "Go to Photo"
        positionButton.setAccessibilityValue(new.value(.position))
        let metadata = ([new.resolutionText] + [ImageStatus.Kind.megapixels, .format, .fileSize].map { new.value($0) })
            .compactMap { $0 }.joined(separator: " · ")
        set(metadataButton, director?.caption.title ?? (metadata.isEmpty ? "Photo info" : metadata))
        metadataButton.contentTintColor = new.stale ? ProCameraStyle.secondary : ProCameraStyle.primary
        let timings = [new.decodeMilliseconds.map { "Decode \($0) ms" }, new.upscale?.milliseconds.map { "Upscale \($0) ms" }]
            .compactMap { $0 }.joined(separator: " · ")
        let infoTip = [new.title.isEmpty ? nil : new.title, folderLabel.toolTip, metadata.isEmpty ? nil : metadata,
                       exposure?.value, timings.isEmpty ? nil : timings, "Show Info (⌘I)"].compactMap { $0 }.joined(separator: "\n")
        metadataButton.toolTip = infoTip
        compactInfo.toolTip = infoTip
        let parts = exposure?.parts.map(\.text) ?? []
        for i in exposureLabels.indices {
            set(exposureLabels[i], i < parts.count ? parts[i] : "")
            exposureLabels[i].textColor = new.stale ? ProCameraStyle.secondary : ProCameraStyle.primary
        }
        set(noExposure, director?.caption.description ?? exposure.map { $0.parts.isEmpty ? $0.value : "" }
            ?? (new.photo == nil ? "—" : (new.pending.contains(.exposure) || (metadata.isEmpty && new.titleTone != .warning)) ? "Reading EXIF…" : "No EXIF"))
        if let zoom = zoomDetails {
            set(profileButton, zoom.profile)
            set(groupButton, zoom.group)
            let percent = String(format: zoom.scale < 0.1 ? "%.1f%%" : "%.0f%%", zoom.scale * 100)
            let preset: String? = switch zoomMode {
            case .fit: "Fit"
            case .fitWidth: "Fit Width"
            case .fitHeight: "Fit Height"
            case .fill: "Fill"
            default: nil
            }
            percentTitle = new.upscale?.indicator ?? percent
            let auto = zoom.mode == .off ? nil : zoom.mode == .frame ? "Auto" : "Pan"
            zoomTitle = [auto, preset, percent, new.upscale?.indicator].compactMap { $0 }.joined(separator: " · ")
            profileButton.toolTip = "Profile: " + zoom.profile
            profileButton.setAccessibilityLabel("SmartZoom profile: " + zoom.profile)
            groupButton.toolTip = "Group: " + zoom.group
            groupButton.setAccessibilityLabel("Subject group: " + zoom.group)
        } else {
            percentTitle = new.upscale?.indicator ?? "—"
            zoomTitle = percentTitle
            set(profileButton, "—"); set(groupButton, "—")
            profileButton.toolTip = "SmartZoom profile"
            profileButton.setAccessibilityLabel("SmartZoom profile")
            groupButton.toolTip = "Subject group"
            groupButton.setAccessibilityLabel("Subject group")
        }
        set(zoomButton, zoomTitle)
        preferredZoomWidth = max(42, ceil(zoomButton.cell!.cellSize.width) + 4)
        let zoomTip = new.value(.zoom) ?? "Zoom presets and exact percentage"
        zoomButton.toolTip = (new.upscale?.detail ?? new.upscale?.indicator).map { zoomTip + "\n" + $0 } ?? zoomTip
        zoomButton.setAccessibilityValue(zoomDetails == nil ? nil : zoomButton.title)
        zoomButton.contentTintColor = ProCameraStyle.color(new.facts.first { $0.kind == .zoom }?.tone ?? .normal,
                                                          monochrome: false)
        labelsButton.isEnabled = new.photo.map { $0.isFileURL && Playlist.imageExtensions.contains($0.pathExtension.lowercased()) } ?? false
        let hasPhoto = new.photo != nil
        for button in [positionButton, compactInfo, metadataButton] {
            button.isEnabled = hasPhoto
        }
        for button in [zoomButton, profileButton, groupButton] {
            button.isEnabled = hasPhoto && zoomDetails != nil
        }
        measuredSections = nil
        // Progress is a frame change only; it never resizes the item or wakes the image renderer.
        needsLayout = true
    }

    private func set(_ label: NSTextField, _ value: String) {
        if label.stringValue != value { label.stringValue = value }
        label.toolTip = value.isEmpty ? nil : value
    }
    private func set(_ button: NSButton, _ value: String) {
        if button.title != value { button.title = value }
    }

    // AppKit asks for the item width repeatedly during one layout pass.
    // These uncompressed cell sizes depend on the status, not the allocation.
    private typealias Sections = (file: CGFloat, capture: CGFloat, zoom: CGFloat, position: CGFloat)
    private var measuredSections: Sections?
    private var preferredSections: Sections {
        if let measuredSections { return measuredSections }
        let positionWidth = min(120, max(48, ceil(positionButton.cell!.cellSize.width) + 4))
        // The long-exposure fixture clips compensation at 280 pt. Keep the existing 320 pt ceiling as the
        // preference while EXIF loads, and give secondary values less space when the toolbar compresses.
        let capture: CGFloat = 320
        let zoom = min(500, max(280, ceil(groupButton.cell!.cellSize.width) + 70,
            ceil(profileButton.cell!.cellSize.width) + 176))
        let file = min(600, max(280, titleLabel.cell!.cellSize.width + (labelsButton.isEnabled ? 38 : 18),
            folderLabel.cell!.cellSize.width + positionWidth + 24))
        let measured = (ceil(file), ceil(capture), ceil(zoom), positionWidth)
        measuredSections = measured
        return measured
    }

    private var positionWidth: CGFloat { preferredSections.position }

    /// NSToolbar may compress below this, but extra window space belongs outside the glass surface.
    var preferredWidth: CGFloat {
        let sections = preferredSections
        if zoomDetails?.mode ?? .off == .off {
            return min(480, max(290, sections.file + preferredZoomWidth + 28))
        }
        return sections.file + sections.capture + sections.zoom
    }

    private func directorLine(_ position:String) -> String {
        guard let folder = status.folder else { return position }
        return [StatsLine.folderName(of:folder,volumeName:nil),position].filter { !$0.isEmpty }.joined(separator:" · ")
    }

    override func layout() {
        super.layout()
        let preferred = preferredSections
        let width = min(bounds.width, preferredWidth)
        if let director {
            let compact = width < 550 || zoomDetails?.mode ?? .off == .off
            set(folderLabel, directorLine(compact ? director.compact : director.position))
            folderLabel.toolTip = director.hint
        }
        glass.frame = NSRect(x: 0, y: 0, width: width, height: Self.height)
        foreground.frame = glass.frame
        for label in exposureLabels { label.isHidden = exposure?.parts.isEmpty != false || label.stringValue.isEmpty }
        noExposure.isHidden = exposure?.parts.isEmpty == false
        if width < 550 || zoomDetails?.mode ?? .off == .off { layoutCompact(width: width); return }
        profileButton.isHidden = false
        groupButton.isHidden = false
        let captureMinimum: CGFloat = 210
        let fileWidth = min(preferred.file, max(180, width - captureMinimum - preferred.zoom))
        let captureWidth = min(preferred.capture, max(captureMinimum, width - fileWidth - preferred.zoom))
        let zoomWidth = width - fileWidth - captureWidth
        let captureRect = NSRect(x: fileWidth, y: 0, width: captureWidth, height: Self.height)
        let zoomRect = NSRect(x: fileWidth + captureWidth, y: 0, width: zoomWidth, height: Self.height)
        for (divider, x) in zip(dividers, [captureRect.minX, zoomRect.minX]) {
            divider.isHidden = false
            divider.frame = backingAlignedRect(NSRect(x: x, y: 4, width: 1, height: Self.height - 8), options: .alignAllEdgesNearest)
        }
        let top = Self.top, bottom = Self.bottom, row = Self.row
        // The foreground is unflipped. Both rows are placed explicitly in its coordinates.
        compactInfo.isHidden = true
        folderLabel.isHidden = false
        let positionWidth = positionWidth
        labelsButton.isHidden = !labelsButton.isEnabled
        labelsButton.frame = NSRect(x: fileWidth - 25, y: top, width: 18, height: row)
        titleLabel.frame = NSRect(x: 9, y: top, width: fileWidth - (labelsButton.isHidden ? 18 : 38), height: row)
        positionButton.isHidden = status.index == nil
        positionButton.frame = NSRect(x: fileWidth - positionWidth - 6, y: bottom, width: positionWidth, height: row)
        folderLabel.frame = NSRect(x: 9, y: bottom, width: max(0, fileWidth - (positionButton.isHidden ? 18 : positionWidth + 24)), height: row)
        layoutProgress(x: 8, width: fileWidth - 16)

        metadataButton.isHidden = false
        metadataButton.frame = NSRect(x: captureRect.minX + 8, y: top, width: captureWidth - 16, height: row)
        noExposure.frame = NSRect(x: captureRect.minX + 8, y: bottom, width: captureWidth - 16, height: row)
        if let director {
            for label in exposureLabels { label.isHidden = true }
            noExposure.isHidden = false
            noExposure.toolTip = director.hint
        } else {
            noExposure.toolTip = nil
            layoutExposure(x: captureRect.minX + 8, width: captureWidth - 16, gap: 8)
        }
        let left = zoomRect.minX + 8, right = zoomRect.maxX - 8
        let inner = max(0, right - left)
        let labelled = inner >= 200
        profileLabel.isHidden = !labelled; groupLabel.isHidden = !labelled
        let caption: CGFloat = labelled ? 54 : 0
        let valueX = left + caption
        profileLabel.frame = NSRect(x: left, y: top, width: caption, height: row)
        groupLabel.frame = NSRect(x: left, y: bottom, width: caption, height: row)
        zoomButton.isHidden = !cutClock.isHidden
        if !cutClock.isHidden {
            groupLabel.isHidden = true
            groupButton.isHidden = true
            profileButton.frame = NSRect(x: valueX, y: top, width: inner - caption, height: row)
            cutClock.frame = NSRect(x: left, y: bottom, width: inner, height: row)
            return
        }
        let percentWidth = min(preferredZoomWidth, inner * 0.70)
        set(zoomButton, percentWidth < preferredZoomWidth ? percentTitle : zoomTitle)
        zoomButton.frame = NSRect(x: right - percentWidth, y: top, width: percentWidth, height: row)
        profileButton.frame = NSRect(x: valueX, y: top, width: max(0, inner - caption - percentWidth - 6), height: row)
        groupButton.frame = NSRect(x: valueX, y: bottom, width: max(0, inner - caption), height: row)
    }

    /// Keep the current file and zoom in the first row when the native toolbar compresses the summary.
    private func layoutCompact(width: CGFloat) {
        for view in [profileLabel, groupLabel, metadataButton] as [NSView] { view.isHidden = true }
        dividers[1].isHidden = true
        let inset: CGFloat = 8, gap: CGFloat = 6
        let top = Self.top, bottom = Self.bottom, row = Self.row
        let right = width - inset
        compactInfo.isHidden = false
        compactInfo.frame = NSRect(x: inset, y: top, width: 17, height: row)
        labelsButton.isHidden = !labelsButton.isEnabled || width < 180
        labelsButton.frame = NSRect(x: compactInfo.frame.maxX + 3, y: top, width: 18, height: row)
        let titleX = (labelsButton.isHidden ? compactInfo : labelsButton).frame.maxX + 3
        zoomButton.isHidden = !cutClock.isHidden
        let zoomWidth = cutClock.isHidden ? min(preferredZoomWidth, width * 0.42) : min(185, width * 0.62)
        cutClock.frame = NSRect(x: right - zoomWidth, y: top, width: zoomWidth, height: row)
        set(zoomButton, zoomWidth < preferredZoomWidth ? percentTitle : zoomTitle)
        zoomButton.frame = NSRect(x: right - zoomWidth, y: top, width: zoomWidth, height: row)
        titleLabel.frame = NSRect(x: titleX, y: top, width: max(0, zoomButton.frame.minX - gap - titleX), height: row)

        positionButton.isHidden = status.index == nil
        positionButton.frame = NSRect(x: inset, y: bottom, width: min(positionWidth, width * 0.40), height: row)
        let start = positionButton.isHidden ? inset : positionButton.frame.maxX + gap
        let inner = max(0, right - inset)
        let remaining = max(0, right - start)
        dividers[0].isHidden = true
        profileButton.isHidden = true
        groupButton.isHidden = true
        for label in exposureLabels { label.isHidden = true }
        noExposure.isHidden = true
        folderLabel.isHidden = folderLabel.stringValue.isEmpty
        folderLabel.frame = NSRect(x: start, y: bottom, width: remaining, height: row)
        layoutProgress(x: inset, width: inner)
    }

    private func layoutProgress(x: CGFloat, width: CGFloat) {
        progress.isHidden = status.progress <= 0
        progress.frame = backingAlignedRect(NSRect(x: x, y: 0, width: width * min(1, max(0, status.progress)), height: 2),
                                            options: .alignAllEdgesNearest)
    }

    /// Keep each visible setting intact. The info control's tooltip and the Info panel keep the full values.
    private func layoutExposure(x origin: CGFloat, width: CGFloat, gap: CGFloat) {
        let end = origin + width
        var x = origin
        for label in exposureLabels where !label.isHidden {
            let measured = ceil(label.cell!.cellSize.width) + 1
            guard x + measured <= end else { label.isHidden = true; continue }
            label.frame = NSRect(x: x, y: Self.bottom, width: measured, height: Self.row)
            x += measured + gap
        }
    }

    /// Menus deliberately take a fresh snapshot on open, never on a photo update or layout pass.
    func makeMenu(for kind: String, directorEnabled: Bool = MissionWorkspace.contextEditorEnabled) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ action: ViewerStatusAction, selected: Bool = false) {
            let item = NSMenuItem(title: title, action: #selector(menuChosen(_:)), keyEquivalent: "")
            item.target = self; item.representedObject = action; item.state = selected ? .on : .off
            menu.addItem(item)
        }
        switch kind {
        case "profile":
            for profile in choices?().profiles ?? [] { add(profile, .profile(profile), selected: zoomDetails?.profile == profile) }
        case "group":
            let current = choices?() ?? ViewerStatusChoices()
            add("First available group", .group(nil), selected: current.selectedGroup == nil)
            for group in current.groups { add(group.title, .group(group), selected: current.selectedGroup == group) }
        default: break
        }
        menu.addItem(.separator())
        if kind == "profile", hasPhoto, directorEnabled {
            add("Director Inspector", .inspectDirector)
            add("More Like This…", .moreLikeThis)
        }
        add("SmartZoom settings…", .advanced)
        return menu
    }

    private func showMenu(_ kind: String, from button: NSButton) {
        makeMenu(for: kind).popUp(positioning: nil, at: NSPoint(x: button.bounds.minX, y: button.bounds.minY - 4), in: button)
    }
    var hasPhoto: Bool { status.photo != nil }
    var trackingNumbers: Bool { popover?.isShown == true }
    var onNumbersClosed: (() -> Void)?
    func showNumbers(_ kind: ViewerStatusPopover.Kind, from button: NSView, anchor: NSRect? = nil) {
        let page: ViewerStatusPopover
        if let existing = numericPanels[kind] { page = existing }
        else { page = ViewerStatusPopover(kind: kind); numericPanels[kind] = page }
        page.onClose = { [weak self] in self?.onNumbersClosed?() }
        page.onCancel = { [weak self] in self?.dismissPopover() }
        page.onAction = { [weak self] action in
            switch action {
            case .key(.zoomIn), .key(.zoomOut), .key(.toggleKeepZoom): break
            default: self?.popover?.performClose(nil)
            }
            self?.onAction?(action)
        }
        page.update(index: status.index, count: status.count, zoom: zoomDetails)
        if popover == nil { let p = NSPopover(); p.behavior = .transient; popover = p }
        popover?.contentViewController = page
        popover?.delegate = page
        popover?.show(relativeTo: anchor ?? button.bounds, of: button, preferredEdge: .minY)
    }
    func dismissPopover() { popover?.performClose(nil) }
    @objc private func menuChosen(_ item: NSMenuItem) {
        if let action = item.representedObject as? ViewerStatusAction { onAction?(action) }
    }
    @objc private func labelsClicked() { onAction?(.labels) }
    @objc private func infoClicked() { onAction?(.info) }
    @objc private func profileClicked() { showMenu("profile", from: profileButton) }
    @objc private func groupClicked() { showMenu("group", from: groupButton) }
    @objc private func zoomClicked() { showNumbers(.zoom, from: zoomButton) }
    @objc private func positionClicked() { showNumbers(.position, from: positionButton) }
}
