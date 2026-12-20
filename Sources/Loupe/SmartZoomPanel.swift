import AppKit
import LoupeCore

/// A retained Slot page. No observation, timers or detection work while hidden.
@MainActor final class SmartZoomPanel: NSObject, NSMenuDelegate {
    struct Snapshot {
        var mode: SmartZoomMode
        var profile: String
        var profiles: [String]
        var groups: [SubjectKind]
        var selected: SubjectKind?
        var kinds: [SubjectKind]
        var options: CompositionOptions
        var size: Double
        var note: String
        var showsBoxes: Bool
        var modelPath = ""
        var models: [DetectorModelEntry] = []
        var modelLoading = false
        var modelNote = ""
        var canEditProfile = false
        var learned = false
        var camera = CinematicController.Configuration()
        var canPreview = false
        var playing = false
        var followed: SubjectKind?
        var modelUnavailable = false
        var cameraEdited = false
        var savingProfile = false
        var directorProfiles: Set<String> = []
    }
    let view = NSScrollView()
    private let body = SmartZoomDocumentView()
    private let workflow = NSSegmentedControl(labels: ZoomWorkflow.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
    private let workflowHelp = NSTextField(wrappingLabelWithString: "")
    private let mode = NSSegmentedControl(labels: ["Auto framing", "Pan only"], trackingMode: .selectOne, target: nil, action: nil)
    private let overflow = NSSegmentedControl(labels: ["Zoom out to fit group", "Keep zoom"], trackingMode: .selectOne, target: nil, action: nil)
    private let profile = SmartZoomPopUp()
    private let compare = NSButton(title: "Compare director styles", target: nil, action: nil)
    private let comparisons = NSStackView()
    private var comparisonRows = [DirectorRow]()
    private var comparisonTask: Task<Void, Never>?
    private var lastComparison: DirectorComparison?
    var directorInput: (() -> DirectorComparison?)?
    private let model = SmartZoomPopUp()
    private let browseModel = NSButton(title: "Choose model…", target: nil, action: nil)
    private let editProfileButton = NSButton(title: "Edit profile…", target: nil, action: nil)
    private let modelNote = NSTextField(wrappingLabelWithString: "")
    private let groups = SmartZoomPopUp()
    private let previousGroup = NSButton()
    private let nextGroup = NSButton()
    private let boxesButton = NSButton()
    private let timing = NSStackView()
    private let timingButton = NSButton()
    private let motionValue = NSTextField(labelWithString: "")
    private let section = NSSegmentedControl(labels: ["Camera", "Framing", "Tools"], trackingMode: .selectOne, target: nil, action: nil)
    private let cameraPage = NSStackView()
    private let framingPage = NSStackView()
    private let toolsPage = NSStackView()
    private let style = NSSegmentedControl(labels: ["Subtle", "Cinema", "Explore", "Director"], trackingMode: .selectOne, target: nil, action: nil)
    private let ending = SmartZoomPopUp()
    private let attention = NSButton(checkboxWithTitle: "Skip repeated views", target: nil, action: nil)
    private let sceneContext = NSButton(checkboxWithTitle: "Adapt framing to the scene", target: nil, action: nil)
    private let sceneHelp = NSTextField(wrappingLabelWithString: "")
    private let closeUps = NSButton(checkboxWithTitle: "Favor close-ups", target: nil, action: nil)
    private let play = NSButton(title: "Preview", target: nil, action: nil)
    private let cameraScope = NSTextField(wrappingLabelWithString: "")
    private let cameraSave = NSButton(title: "Save to profile", target: nil, action: nil)
    private let cameraRevert = NSButton(title: "Revert", target: nil, action: nil)
    private let cameraActions = NSStackView()
    private let saveChanges = NSButton(title: "Save to profile", target: nil, action: nil)
    private let cameraHelp = NSTextField(wrappingLabelWithString: "")
    private let styleHelp = NSTextField(wrappingLabelWithString: "")
    private var cameraControls: [String: SmartZoomSlider] = [:]
    var editCamera: ((String, String) -> Void)?
    var chooseWorkflow: ((ZoomWorkflow) -> Void)?
    var preview: (() -> Void)?
    var stop: (() -> Void)?
    private let note = NSTextField(wrappingLabelWithString: "")
    private let weights = NSStackView()
    private let normalize = NSSegmentedControl(labels: ["Per type", "Per object"], trackingMode: .selectOne, target: nil, action: nil)
    private let showBoxes = NSButton(checkboxWithTitle: "Show detections and frame", target: nil, action: nil)
    private let objectFeedback = NSButton(checkboxWithTitle: "Object feedback on right-click", target: nil, action: nil)
    private let protection = NSSegmentedControl(labels: ["Protect all found", "Selected group"], trackingMode: .selectOne, target: nil, action: nil)
    private let steady = NSButton(checkboxWithTitle: "Keep similar photos steady", target: nil, action: nil)
    private var controls: [String: SmartZoomSlider] = [:]
    private var weightRows: [SubjectKind: SmartZoomSlider] = [:]
    private var snapshot: Snapshot?
    private var visible = false
    private var menuTracking = false
    private var editingProfile = false
    var isInteracting: Bool { menuTracking || editingProfile }
    var interactionChanged: (() -> Void)?
    private var weightsExpanded = false
    var source: (() -> Snapshot)?
    var chooseMode: ((SmartZoomMode) -> Void)?
    var chooseProfile: ((String) -> Void)?
    var chooseDirector: ((String) -> Void)?
    var newProfile: (() -> Void)?
    var editProfile: (() -> Void)?
    var modelsRequested: (() -> Void)?
    var chooseModel: ((String?) -> Void)?
    var chooseGroup: ((SubjectKind?) -> Void)?
    var edit: ((String, String) -> Void)?
    var toggleBoxes: (() -> Void)?
    var saveFolder: (() -> Void)?
    var saveProfile: (() -> Void)?
    var saveCamera: (() -> Void)?
    var revertCamera: (() -> Void)?
    var saveReference: ((FramingIntent, Bool) -> Void)?
    var learn: (() -> Void)?
    var chooseIntent: ((FramingIntent) -> Void)?
    var feedbackSettings: (() -> FramingLearningLibrary?)?
    private var currentIntent = FramingIntent.detail

    override init() {
        super.init()
        view.drawsBackground = false; view.hasVerticalScroller = true
        view.appearance = NSAppearance(named: .darkAqua)
        body.orientation = .vertical; body.alignment = .leading; body.spacing = 9
        body.edgeInsets = NSEdgeInsets(top: 52, left: 14, bottom: 16, right: 14)
        body.translatesAutoresizingMaskIntoConstraints = false
        view.documentView = body
        NSLayoutConstraint.activate([body.widthAnchor.constraint(equalTo: view.contentView.widthAnchor)])
        let title = label("SmartZoom", size: 17)
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        play.target = self; play.action = #selector(playClicked)
        play.identifier = .init("smartzoom.preview")
        play.imagePosition = .imageLeading
        play.toolTip = "Preview the route once from this view. Click again to stop."
        play.widthAnchor.constraint(greaterThanOrEqualToConstant: 92).isActive = true
        icon(boxesButton, symbol: "viewfinder", title: "Show detections and frame", action: #selector(boxesChanged))
        boxesButton.identifier = .init("smartzoom.overlay")
        boxesButton.setButtonType(.toggle)
        wide(NSStackView(views: [title, NSView(), boxesButton, play]), in: body)
        workflow.identifier = .init("smartzoom.workflow")
        workflow.target = self; workflow.action = #selector(workflowChanged)
        workflow.setAccessibilityLabel("Zoom mode")
        workflow.toolTip = "⌥S switches between Manual and your last active setup."
        wide(workflow, in: body)
        workflowHelp.font = .systemFont(ofSize: 11)
        workflowHelp.textColor = .secondaryLabelColor
        wide(workflowHelp, in: body)
        mode.identifier = .init("smartzoom.mode")
        mode.target = self; mode.action = #selector(modeChanged)
        mode.toolTip = "Auto framing can zoom in. Pan only keeps your scale. ⇧Z reapplies framing."
        mode.setAccessibilityLabel("SmartZoom mode")
        wide(mode, in: body)
        profile.identifier = .init("smartzoom.profile")
        profile.target = self; profile.action = #selector(profileChanged)
        profile.setAccessibilityLabel("Composition profile")
        profile.menu?.delegate = self
        let newButton = NSButton()
        icon(newButton, symbol: "plus", title: "New profile…", action: #selector(newProfileClicked))
        icon(editProfileButton, symbol: "pencil", title: "Edit profile…", action: #selector(editProfileClicked))
        editProfileButton.identifier = .init("smartzoom.edit-profile")
        newButton.identifier = .init("smartzoom.new-profile")
        wide(row("Profile", profile, actions: [editProfileButton, newButton]), in: body)
        compare.identifier = .init("smartzoom.compare")
        compare.target = self; compare.action = #selector(toggleComparison)
        compare.isBordered = false
        compare.font = .systemFont(ofSize: 12, weight: .medium)
        compare.contentTintColor = .systemTeal
        compare.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
        compare.imagePosition = .imageLeading
        compare.setAccessibilityExpanded(false)
        body.addArrangedSubview(compare)
        comparisons.orientation = .vertical
        comparisons.alignment = .leading
        comparisons.spacing = 4
        comparisons.isHidden = true
        wide(comparisons, in: body)
        let legend = NSTextField(wrappingLabelWithString: "Left · Typical reference framing, face frequency and edge gaps. Right · Auto crop on this photo, relative to Fit.")
        legend.font = .systemFont(ofSize: 11)
        legend.textColor = .secondaryLabelColor
        wide(legend, in: comparisons)
        groups.identifier = .init("smartzoom.group")
        groups.target = self; groups.action = #selector(groupChanged)
        groups.menu?.delegate = self
        groups.setAccessibilityLabel("Follow subject group")
        icon(previousGroup, symbol: "chevron.left", title: "Previous subject", action: #selector(stepGroup(_:)))
        icon(nextGroup, symbol: "chevron.right", title: "Next subject", action: #selector(stepGroup(_:)))
        previousGroup.identifier = .init("smartzoom.previous-group")
        nextGroup.identifier = .init("smartzoom.next-group")
        wide(row("Subject", groups, actions: [previousGroup, nextGroup]), in: body)
        let divider = NSBox()
        divider.boxType = .separator
        wide(divider, in: body)
        section.identifier = .init("smartzoom.section")
        section.target = self; section.action = #selector(sectionChanged)
        section.selectedSegment = 0
        section.setAccessibilityLabel("SmartZoom controls")
        wide(section, in: body)
        for page in [cameraPage, framingPage, toolsPage] {
            page.orientation = .vertical; page.alignment = .leading; page.spacing = 10
            page.isHidden = page !== cameraPage
            wide(page, in: body)
        }
        buildCamera()
    }

    private func buildFraming() {
        framingPage.addArrangedSubview(heading("Composition", "crop"))
        let save = NSStackView(views: [
            saveChanges, SmartZoomButton("Save for folder") { [weak self] _ in self?.saveFolder?() }])
        saveChanges.target = self; saveChanges.action = #selector(saveProfileClicked)
        save.distribution = .fillEqually
        wide(note, in: framingPage)
        note.font = .systemFont(ofSize: 11); note.textColor = .secondaryLabelColor
        sceneContext.identifier = .init("scene-context")
        sceneContext.target = self
        sceneContext.action = #selector(sceneChanged)
        framingPage.addArrangedSubview(sceneContext)
        sceneHelp.font = .systemFont(ofSize: 11)
        sceneHelp.textColor = .secondaryLabelColor
        wide(sceneHelp, in: framingPage)
        wide(overflow, in: framingPage)
        overflow.target = self; overflow.action = #selector(overflowChanged)
        addSlider("max-zoom", title: "Max zoom", range: 25...400, step: 25)
        addSlider("size", title: "Target size", range: 20...100, step: 1)
        addSlider("margin", title: "Margin", range: 0...100, step: 1)
        addSlider("circle-radius", title: "Radius", range: 25...200, step: 1)
        framingPage.addArrangedSubview(heading("Crop protection", "shield"))
        wide(protection, in: framingPage)
        addSlider("protection-margin", title: "Padding", range: 0...50, step: 1)
        protection.target = self; protection.action = #selector(protectionChanged)
        framingPage.addArrangedSubview(steady); steady.target = self; steady.action = #selector(steadyChanged)
        let disclosure = SmartZoomButton("Type weights ▸") { [weak self] button in
            guard let self else { return }
            weightsExpanded.toggle()
            weights.isHidden = !weightsExpanded
            button.title = weightsExpanded ? "Type weights ▾" : "Type weights ▸"
            refreshWeights()
        }
        wide(save, in: framingPage)
        framingPage.addArrangedSubview(disclosure)
        weights.orientation = .vertical; weights.alignment = .leading; weights.spacing = 8; weights.isHidden = true
        wide(weights, in: framingPage)
        weights.addArrangedSubview(normalize); normalize.target = self; normalize.action = #selector(normalizeChanged)
        weights.addArrangedSubview(SmartZoomButton("Equal weights") { [weak self] _ in self?.edit?("weights", "") })
    }

    private func buildTools() {
        toolsPage.addArrangedSubview(heading("Detection", "viewfinder"))
        let modelRow = NSStackView(views: [model, browseModel]); modelRow.spacing = 8
        wide(modelRow, in: toolsPage)
        browseModel.title = "Browse…"
        browseModel.target = self; browseModel.action = #selector(browseModelClicked)
        model.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        model.target = self; model.action = #selector(modelChanged)
        model.identifier = .init("smartzoom.model")
        model.menu?.delegate = self
        modelNote.font = .systemFont(ofSize: 11); modelNote.textColor = .secondaryLabelColor
        wide(modelNote, in: toolsPage)
        toolsPage.addArrangedSubview(showBoxes); showBoxes.target = self; showBoxes.action = #selector(boxesChanged)
        toolsPage.addArrangedSubview(heading("Reference crops", "rectangle.stack"))
        let intentions = NSSegmentedControl(labels: ["Detail", "Overview"], trackingMode: .selectOne,
                                           target: self, action: #selector(intentChanged(_:)))
        intentions.selectedSegment = 0; intentions.identifier = .init("learning.intent")
        wide(intentions, in: toolsPage)
        let training = NSStackView(views: [
            SmartZoomButton("Comfortable detail view") { [weak self] _ in self?.saveReference?(.detail, false) },
            SmartZoomButton("Good overview composition") { [weak self] _ in self?.saveReference?(.overview, false) },
            SmartZoomButton("Remember and next photo") { [weak self] _ in guard let self else { return }; saveReference?(currentIntent, true) },
            SmartZoomButton("Learn from reference crops…") { [weak self] _ in self?.learn?() }])
        training.arrangedSubviews[0].toolTip = "⌥1 · Save detail crop; ⇧⌥1 · Save and next photo"
        training.arrangedSubviews[1].toolTip = "⌥2 · Save overview crop; ⇧⌥2 · Save and next photo"
        training.orientation = .vertical; training.alignment = .leading; training.spacing = 6
        toolsPage.addArrangedSubview(training)
        objectFeedback.target = self
        objectFeedback.action = #selector(objectFeedbackChanged)
        objectFeedback.identifier = .init("smartzoom.object-feedback-on-right-click")
        toolsPage.addArrangedSubview(objectFeedback)
    }

    private func wide(_ item: NSView, in stack: NSStackView) {
        stack.addArrangedSubview(item)
        item.widthAnchor.constraint(equalTo: body.widthAnchor, constant: -28).isActive = true
        if let segments = item as? NSSegmentedControl {
            segments.segmentDistribution = .fillEqually
            segments.controlSize = .small
        }
    }

    private func heading(_ text: String, _ symbol: String) -> NSStackView {
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .systemTeal
        let title = label(text, size: 13)
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        return NSStackView(views: [icon, title])
    }

    private func icon(_ button: NSButton, symbol: String, title: String, action: Selector) {
        button.title = title
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        button.imagePosition = .imageOnly
        button.bezelStyle = .rounded
        button.toolTip = title
        button.setAccessibilityLabel(title)
        button.target = self; button.action = action
        button.widthAnchor.constraint(equalToConstant: 30).isActive = true
    }

    private func row(_ title: String, _ control: NSPopUpButton, actions: [NSButton] = []) -> NSStackView {
        let caption = label(title, size: 12)
        caption.widthAnchor.constraint(equalToConstant: 50).isActive = true
        control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        control.lineBreakMode = .byTruncatingTail
        let row = NSStackView(views: [caption, control] + actions)
        row.spacing = 5
        row.distribution = .fill
        row.arrangedSubviews.last?.trailingAnchor.constraint(equalTo: row.trailingAnchor).isActive = true
        return row
    }

    private func buildCamera() {
        closeUps.controlSize = .small
        closeUps.identifier = .init("cinematic-close-ups")
        closeUps.target = self; closeUps.action = #selector(closeUpsChanged)
        closeUps.toolTip = "Give individual subjects more room on screen within the profile’s zoom and crop limits."
        cameraPage.addArrangedSubview(heading("Camera route", "movieclapper"))
        style.identifier = .init("cinematic-style")
        style.target = self; style.action = #selector(styleChanged)
        style.setAccessibilityLabel("Camera style")
        wide(style, in: cameraPage)
        for help in [styleHelp, cameraHelp] {
            help.font = .systemFont(ofSize: 12)
            help.textColor = .secondaryLabelColor
        }
        styleHelp.font = .systemFont(ofSize: 11)
        wide(styleHelp, in: cameraPage)
        attention.controlSize = .small
        attention.identifier = .init("cinematic-attention")
        attention.target = self
        attention.action = #selector(attentionChanged)
        attention.toolTip = "Remember what was already clear. Skip redundant stops while keeping the chosen ending."
        let choices = NSStackView(views: [closeUps, NSView(), attention])
        choices.spacing = 4
        wide(choices, in: cameraPage)
        ending.identifier = .init("cinematic-ending")
        ending.target = self; ending.action = #selector(endingChanged)
        ending.menu?.delegate = self
        ending.setAccessibilityLabel("Final framing")
        wide(row("Finish", ending), in: cameraPage)
        wide(cameraHelp, in: cameraPage)
        func slider(_ key: String, _ title: String, _ range: ClosedRange<Double>, _ step: Double,
                    _ suffix: String, in container: NSStackView, divisor: Double = 1) {
            let item = SmartZoomSlider(title: title, range: range, step: step, suffix: suffix, continuous: false, inline: true) { [weak self] value in
                self?.editCamera?(key, String(format: "%g", value / divisor))
            }
            item.identifier = .init(key)
            cameraControls[key] = item
            wide(item, in: container)
        }
        slider("cinematic-max-zoom", "Zoom limit", 1...4, 0.1, "× Fit", in: cameraPage)
        slider("cinematic-intensity", "Strength", 0...100, 1, "%", in: cameraPage, divisor: 100)
        cameraControls["cinematic-intensity"]?.toolTip = "100% reaches the full framing allowed by the profile and zoom limit. Lower values keep more context."
        timingButton.title = "Timing"
        timingButton.identifier = .init("smartzoom.timing")
        timingButton.isBordered = false
        timingButton.font = .systemFont(ofSize: 12)
        timingButton.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
        timingButton.imagePosition = .imageLeading
        timingButton.setAccessibilityLabel("Movement and pause timing")
        timingButton.target = self; timingButton.action = #selector(timingChanged)
        motionValue.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        motionValue.textColor = .secondaryLabelColor
        wide(NSStackView(views: [timingButton, NSView(), motionValue]), in: cameraPage)
        timing.orientation = .vertical; timing.alignment = .leading; timing.spacing = 10
        timing.isHidden = true
        wide(timing, in: cameraPage)
        slider("cinematic-move-duration", "Movement", 0...6000, 100, " ms", in: timing)
        slider("cinematic-pause-duration", "Pause", 0...3000, 100, " ms", in: timing)
        cameraScope.font = .systemFont(ofSize: 11)
        cameraScope.textColor = .secondaryLabelColor
        wide(cameraScope, in: cameraPage)
        cameraSave.identifier = .init("smartzoom.save-camera")
        cameraSave.target = self; cameraSave.action = #selector(saveCameraClicked)
        cameraRevert.target = self; cameraRevert.action = #selector(revertCameraClicked)
        cameraActions.addArrangedSubview(cameraSave)
        cameraActions.addArrangedSubview(cameraRevert)
        cameraActions.distribution = .fillEqually
        wide(cameraActions, in: cameraPage)
    }

    @objc private func timingChanged() {
        timing.isHidden.toggle()
        timingButton.image = NSImage(systemSymbolName: timing.isHidden ? "chevron.right" : "chevron.down", accessibilityDescription: nil)
        timingButton.setAccessibilityExpanded(!timing.isHidden)
    }

    @objc private func stepGroup(_ sender: NSButton) {
        guard let snapshot else { return }
        let current = snapshot.selected.flatMap { snapshot.groups.firstIndex(of: $0) }
        guard let index = ChoiceCycle.index(current: current, count: snapshot.groups.count,
                                            direction: sender === nextGroup ? 1 : -1) else { return }
        chooseGroup?(snapshot.groups[index])
    }

    @objc private func sectionChanged() {
        if section.selectedSegment == 1, framingPage.arrangedSubviews.isEmpty { buildFraming() }
        if section.selectedSegment == 2, toolsPage.arrangedSubviews.isEmpty { buildTools() }
        for (index, page) in [cameraPage, framingPage, toolsPage].enumerated() {
            page.isHidden = index != section.selectedSegment
        }
        if let snapshot { refreshPage(snapshot) }
        if section.selectedSegment == 2 { refreshObjectFeedbackBinding(); modelsRequested?() }
    }

    @objc private func playClicked() {
        if snapshot?.playing == true { stop?() } else { preview?() }
    }
    @objc private func saveCameraClicked() { saveCamera?() }
    @objc private func revertCameraClicked() { revertCamera?() }
    @objc private func saveProfileClicked() { saveProfile?() }
    @objc private func attentionChanged() { editCamera?("cinematic-attention", attention.state == .on ? "yes" : "no") }
    @objc private func sceneChanged() { edit?("scene-context", sceneContext.state == .on ? "yes" : "no") }
    @objc private func closeUpsChanged() { editCamera?("cinematic-close-ups", closeUps.state == .on ? "yes" : "no") }
    @objc private func styleChanged() {
        guard CinematicStyle.allCases.indices.contains(style.selectedSegment) else { return }
        editCamera?("cinematic-style", CinematicStyle.allCases[style.selectedSegment].rawValue)
    }
    @objc private func endingChanged() {
        if let value = ending.selectedItem?.representedObject as? String { editCamera?("cinematic-ending", value) }
    }
    @objc private func groupChanged() {
        chooseGroup?(groups.selectedItem?.representedObject as? SubjectKind)
    }
    private func refreshCamera(_ next: Snapshot) {
        let c = next.camera
        cameraActions.isHidden = !next.canEditProfile
        cameraSave.isEnabled = !next.savingProfile
        cameraRevert.isEnabled = next.cameraEdited && !next.savingProfile
        motionValue.stringValue = String(format: "%g s move  ·  %g s pause", Double(c.movementMS) / 1000, Double(c.pauseMS) / 1000)
        cameraScope.textColor = next.cameraEdited ? .systemOrange : .secondaryLabelColor
        let cameraName = next.directorProfiles.contains(next.profile) ? Self.directorTitle(next.profile) : next.profile
        cameraScope.stringValue = next.canEditProfile
            ? (next.cameraEdited ? "Unsaved camera changes for " : "Camera settings · ") + cameraName
            : "Vision uses the global camera settings."
        attention.state = c.attention ? .on : .off
        closeUps.state = c.closeUps ? .on : .off
        closeUps.isEnabled = next.mode == .frame
        play.isEnabled = next.playing || next.canPreview
        play.contentTintColor = next.playing ? .systemOrange : .systemTeal
        play.title = next.playing ? "Stop" : "Preview"
        play.image = NSImage(systemSymbolName: next.playing ? "stop.fill" : "play.fill", accessibilityDescription: nil)
        style.selectedSegment = CinematicStyle.allCases.firstIndex(of: c.style) ?? 1
        styleHelp.stringValue = switch c.style {
        case .subtle: "A gentle move to the main subject."
        case .cinematic: "Up to three shots, from overview to detail."
        case .explore: "Explore up to four different views."
        case .director: c.ending == .automatic
            ? "Vary the route and finish when you revisit a photo."
            : "Vary the route while keeping your chosen finish."
        }
        if ending.titleOfSelectedItem != c.ending.title {
            ending.removeAllItems(); ending.addItem(withTitle: c.ending.title)
            ending.lastItem?.representedObject = c.ending.rawValue
        }
        let hint: String
        if next.modelUnavailable { hint = next.note }
        else if next.mode == .off { hint = "Choose SmartZoom or Cinema to preview a route." }
        else if c.movementMS == 0 { hint = "Movement is set to zero. Preview shows the final frame." }
        else if c.intensity == 0 { hint = "Increase Strength to move the camera." }
        else if next.groups.isEmpty && !next.note.isEmpty { hint = next.note }
        else if next.mode == .pan { hint = "Pan keeps your zoom unless protection requires a wider view. Choose Auto framing for close-ups." }
        else if c.maximumFitScale == 1 { hint = "Raise the zoom limit above 1× Fit for close-ups." }
        else { hint = "" }
        cameraHelp.stringValue = hint
        cameraHelp.isHidden = hint.isEmpty
        cameraControls["cinematic-move-duration"]?.set(Double(c.movementMS))
        cameraControls["cinematic-pause-duration"]?.set(Double(c.pauseMS))
        cameraControls["cinematic-max-zoom"]?.set(c.maximumFitScale)
        cameraControls["cinematic-intensity"]?.set(c.intensity * 100)
    }

    private func label(_ text: String, size: Double) -> NSTextField {
        let result = NSTextField(wrappingLabelWithString: text)
        result.textColor = .labelColor; result.font = .systemFont(ofSize: size)
        return result
    }
    private func addSlider(_ key: String, title: String, range: ClosedRange<Double>, step: Double) {
        let row = SmartZoomSlider(title: title, range: range, step: step, suffix: "%", inline: true) { [weak self] value in
            self?.edit?(key, "\(value)%")
        }
        if key == "circle-radius" { row.toolTip = "Adjust the area around each subject used to frame the group." }
        if key == "max-zoom" { row.toolTip = "Maximum automatic zoom as a percentage of native image size." }
        controls[key] = row; framingPage.addArrangedSubview(row)
        row.identifier = .init("smartzoom." + key)
        row.widthAnchor.constraint(equalTo: body.widthAnchor, constant: -28).isActive = true
    }
    @objc private func toggleComparison() {
        comparisons.isHidden.toggle()
        compare.setAccessibilityExpanded(!comparisons.isHidden)
        compare.image = NSImage(systemSymbolName: comparisons.isHidden ? "chevron.right" : "chevron.down", accessibilityDescription: nil)
        refreshComparison()
    }

    private func refreshComparison() {
        guard let snapshot else { return }
        compare.isHidden = snapshot.directorProfiles.isEmpty
        if compare.isHidden {
            comparisons.isHidden = true
            compare.setAccessibilityExpanded(false)
            compare.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
        }
        guard visible, !comparisons.isHidden, let input = directorInput?() else {
            comparisonTask?.cancel()
            comparisonTask = nil
            lastComparison = nil
            return
        }
        if let old = lastComparison, old == input { return }
        lastComparison = input
        comparisonTask?.cancel()
        comparisonTask = Task { [weak self] in
            let rows = await input.results()
            guard !Task.isCancelled, let self, let current = self.snapshot?.profile else { return }
            for (i, item) in rows.enumerated() {
                if i == comparisonRows.count {
                    let row = DirectorRow()
                    row.select = { [weak self] name in self?.chooseDirector?(name) }
                    comparisonRows.append(row)
                    wide(row, in: comparisons)
                }
                comparisonRows[i].isHidden = false
                comparisonRows[i].update(item, current: current)
            }
            for row in comparisonRows.dropFirst(rows.count) { row.isHidden = true }
        }
    }

    func setProfileEditing(_ editing: Bool) { editingProfile = editing; interactionChanged?() }
    func setVisible(_ shown: Bool) {
        visible = shown
        if !shown { refreshComparison() }
        if shown {
            refresh()
            if section.selectedSegment == 2 { refreshObjectFeedbackBinding(); modelsRequested?() }
        }
    }
    func refreshObjectFeedbackBinding() {
        guard visible else { return }
        let settings = feedbackSettings?()
        objectFeedback.isEnabled = settings != nil
        objectFeedback.state = settings?.objectFeedbackOnRightClick == true ? .on : .off
    }
    func refresh() {
        guard visible, let next = source?() else { return }
        snapshot = next
        refreshComparison()
        refreshCamera(next)
        boxesButton.state = next.showsBoxes ? .on : .off
        boxesButton.contentTintColor = next.showsBoxes ? .systemTeal : .labelColor
        groups.isEnabled = !next.learned && !next.modelUnavailable && (!next.groups.isEmpty || next.followed != nil)
        previousGroup.isEnabled = groups.isEnabled && next.groups.count > 1
        nextGroup.isEnabled = previousGroup.isEnabled
        let active = ZoomWorkflow(mode: next.mode, cinematic: next.camera.enabled)
        workflow.selectedSegment = active.rawValue
        workflowHelp.stringValue = switch active {
        case .manual: "Zoom and pan freely. Your profile stays selected."
        case .smart: "Frame once per photo. Preview plays the route."
        case .cinema: "Motion starts when you stop browsing."
        }
        mode.isEnabled = active != .manual
        mode.selectedSegment = next.mode == .off ? -1 : (next.mode == .frame ? 0 : 1)
        if profile.selectedItem?.representedObject as? String != next.profile {
            profile.removeAllItems()
            addProfile(next.profile, director: next.directorProfiles.contains(next.profile))
        }
        editProfileButton.isEnabled = next.canEditProfile || next.profile == "Vision"
        editProfileButton.title = next.profile == "Vision" ? "Edit Vision settings…" : "Edit profile…"
        editProfileButton.imagePosition = .imageOnly
        editProfileButton.toolTip = editProfileButton.title
        editProfileButton.setAccessibilityLabel(editProfileButton.title)
        let selection = next.modelUnavailable ? "Vision fallback" :
            next.followed?.title ?? next.selected.map { "Auto · " + $0.title } ?? "Automatic"
        if groups.titleOfSelectedItem != selection {
            groups.removeAllItems(); groups.addItem(withTitle: selection)
            groups.lastItem?.representedObject = next.followed
        }
        groups.toolTip = next.note
        refreshPage(next)
    }

    private func refreshPage(_ next: Snapshot) {
        if section.selectedSegment == 2 {
            let modelTitle = next.modelPath.isEmpty ? "Choose a model…"
                : (next.models.first { $0.path == next.modelPath }?.title
                    ?? URL(fileURLWithPath: next.modelPath).deletingPathExtension().lastPathComponent)
            if model.titleOfSelectedItem != modelTitle { model.removeAllItems(); model.addItem(withTitle: modelTitle.isEmpty ? "Choose a model…" : modelTitle) }
            model.isEnabled = !next.modelLoading
            browseModel.isEnabled = !next.modelLoading
            modelNote.stringValue = next.modelNote
            modelNote.isHidden = next.modelNote.isEmpty
            showBoxes.state = next.showsBoxes ? .on : .off
            return
        }
        guard section.selectedSegment == 1 else { return }
        sceneContext.isHidden = !next.options.hasDirectorStyle
        sceneHelp.isHidden = sceneContext.isHidden
        sceneContext.state = next.options.sceneContext ? .on : .off
        sceneContext.isEnabled = !next.learned && !next.modelUnavailable
        sceneHelp.stringValue = next.mode == .frame
            ? "Use the subjects in this photo to adjust the crop within the profile’s limits."
            : "Choose Auto framing to use the director’s crop."
        saveChanges.isEnabled = next.canEditProfile && !next.savingProfile
        overflow.isHidden = next.mode != .pan
        steady.isEnabled = !next.learned
        controls["max-zoom"]?.set(next.options.maxZoom * 100)
        controls["size"]?.set(next.size * 100)
        controls["margin"]?.set(next.options.margin * 100)
        controls["circle-radius"]?.set(next.options.circleRadius * 100)
        controls["protection-margin"]?.set(next.options.protectionMargin * 100)
        protection.selectedSegment = next.options.protectionScope == .all ? 0 : 1
        steady.state = next.options.steadyFraming ? .on : .off
        overflow.selectedSegment = next.options.panOverflow == .fit ? 0 : 1
        normalize.selectedSegment = next.options.normalization == .class ? 0 : 1
        note.stringValue = next.note
        refreshWeights()
    }
    @objc private func overflowChanged() { edit?("pan-overflow", overflow.selectedSegment == 0 ? "fit" : "keep") }
    @objc private func intentChanged(_ sender: NSSegmentedControl) {
        currentIntent = sender.selectedSegment == 0 ? .detail : .overview; chooseIntent?(currentIntent)
    }
    @objc private func protectionChanged() { edit?("protection-scope", protection.selectedSegment == 0 ? "all" : "selected") }
    @objc private func steadyChanged() { edit?("steady-framing", steady.state == .on ? "yes" : "no") }
    @objc private func objectFeedbackChanged() {
        feedbackSettings?()?.objectFeedbackOnRightClick = objectFeedback.state == .on
    }

    private func refreshWeights() {
        guard visible, section.selectedSegment == 1, weightsExpanded, let snapshot else { return }
        let kinds = snapshot.kinds
        for kind in Array(weightRows.keys) where !kinds.contains(kind) {
            if let row = weightRows.removeValue(forKey: kind) { weights.removeArrangedSubview(row); row.removeFromSuperview() }
        }
        for kind in kinds {
            if weightRows[kind] == nil {
                let row = SmartZoomSlider(title: kind.title, range: 0.25...4, step: 0.25, suffix: "") { [weak self] value in
                    guard let self, var values = self.snapshot?.options.weights else { return }
                    values[kind] = value
                    let encoded = values.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key.rawValue):\($0.value)" }.joined(separator: ",")
                    edit?("weights", encoded)
                }
                weightRows[kind] = row; weights.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: body.widthAnchor, constant: -28).isActive = true
            }
            weightRows[kind]?.set(snapshot.options.weights[kind] ?? 1)
        }
    }
    func menuWillOpen(_ menu: NSMenu) {
        menuTracking = true
        view.window?.makeFirstResponder([profile, model, ending, groups].first { $0.menu === menu })
        interactionChanged?()
    }
    func menuDidClose(_ menu: NSMenu) {
        menuTracking = false; interactionChanged?()
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let snapshot else { return }
        if menu === ending.menu {
            ending.removeAllItems()
            for choice in CinematicEnding.allCases {
                ending.addItem(withTitle: choice.title)
                ending.lastItem?.representedObject = choice.rawValue
            }
            ending.selectItem(withTitle: snapshot.camera.ending.title)
            return
        }
        if menu === groups.menu {
            groups.removeAllItems()
            groups.addItem(withTitle: "Automatic")
            for kind in snapshot.groups {
                groups.addItem(withTitle: kind.title)
                groups.lastItem?.representedObject = kind
            }
            groups.selectItem(at: snapshot.followed.flatMap { snapshot.groups.firstIndex(of: $0) }.map { $0 + 1 } ?? 0)
            return
        }
        if menu === model.menu {
            model.removeAllItems()
            for entry in snapshot.models {
                model.addItem(withTitle: entry.title); model.lastItem?.representedObject = entry.path
            }
            model.addItem(withTitle: "Choose compiled model…")
            if let i = snapshot.models.firstIndex(where: { $0.path == snapshot.modelPath }) { model.selectItem(at: i) }
            return
        }
        guard menu === profile.menu else { return }
        profile.removeAllItems()
        for name in snapshot.profiles where !snapshot.directorProfiles.contains(name) {
            addProfile(name, director: false)
        }
        let styles = snapshot.profiles.filter { snapshot.directorProfiles.contains($0) }
        if !styles.isEmpty {
            profile.menu?.addItem(.separator())
            profile.menu?.addItem(.sectionHeader(title: "Director styles"))
            for name in styles { addProfile(name, director: true) }
        }
        profile.selectItem(at: profile.indexOfItem(withRepresentedObject: snapshot.profile))
    }
    static func directorTitle(_ name: String) -> String {
        name.hasPrefix("director-")
            ? name.dropFirst(9).replacingOccurrences(of: "-", with: " ").capitalized : name
    }
    private func addProfile(_ name: String, director: Bool) {
        let pretty = director ? Self.directorTitle(name) : name
        let item = NSMenuItem(title: pretty, action: nil, keyEquivalent: "")
        item.representedObject = name
        if director { item.image = NSImage(systemSymbolName: "movieclapper", accessibilityDescription: "Director style") }
        profile.menu?.addItem(item)
    }
    @objc private func workflowChanged() {
        if let active = ZoomWorkflow(rawValue: workflow.selectedSegment) { chooseWorkflow?(active) }
    }
    @objc private func modeChanged() { chooseMode?(mode.selectedSegment == 0 ? .frame : .pan) }
    @objc private func browseModelClicked() { chooseModel?(nil) }
    @objc private func newProfileClicked() { newProfile?() }
    @objc private func editProfileClicked() { editProfile?() }
    @objc private func modelChanged() { chooseModel?(model.selectedItem?.representedObject as? String) }
    @objc private func profileChanged() { if let value = profile.selectedItem?.representedObject as? String { chooseProfile?(value) } }
    @objc private func normalizeChanged() { edit?("weight-normalization", normalize.selectedSegment == 0 ? "class" : "object") }
    @objc private func boxesChanged() { toggleBoxes?() }
}

@MainActor final class SmartZoomButton: NSButton {
    private let clicked: (SmartZoomButton) -> Void
    init(_ title: String, clicked: @escaping (SmartZoomButton) -> Void) {
        self.clicked = clicked
        super.init(frame: .zero)
        self.title = title; bezelStyle = .rounded; target = self; action = #selector(invoke)
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    @objc private func invoke() { clicked(self) }
}

@MainActor final class SmartZoomSlider: NSStackView {
    private let slider: NSSlider
    private let caption = NSTextField(labelWithString: "")
    private let readout = NSTextField(labelWithString: "")
    private let title: String
    private let step: Double
    private let suffix: String
    private let changed: (Double) -> Void
    init(title: String, range: ClosedRange<Double>, step: Double, suffix: String, continuous: Bool = true, inline: Bool = false, changed: @escaping (Double) -> Void) {
        self.title = title; self.step = step; self.suffix = suffix; self.changed = changed
        slider = NSSlider(value: range.lowerBound, minValue: range.lowerBound, maxValue: range.upperBound, target: nil, action: nil)
        super.init(frame: .zero)
        orientation = inline ? .horizontal : .vertical
        alignment = inline ? .centerY : .leading
        spacing = inline ? 8 : 3
        caption.font = .systemFont(ofSize: inline ? 12 : 11); caption.textColor = .labelColor
        addArrangedSubview(caption); addArrangedSubview(slider)
        if inline {
            caption.stringValue = title
            caption.widthAnchor.constraint(equalToConstant: 68).isActive = true
            slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
            slider.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            readout.alignment = .right
            readout.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            readout.textColor = .systemTeal
            addArrangedSubview(readout)
            readout.widthAnchor.constraint(equalToConstant: 64).isActive = true
            readout.trailingAnchor.constraint(equalTo: trailingAnchor).isActive = true
        } else {
            slider.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
        slider.target = self; slider.action = #selector(editValue); slider.isContinuous = continuous
        slider.setAccessibilityLabel(title)
        set(range.lowerBound)
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    func set(_ value: Double) {
        slider.doubleValue = value
        let text = String(format: "%g", value) + suffix
        if orientation == .horizontal { readout.stringValue = text }
        else { caption.stringValue = "\(title)  \(text)" }
    }
    @objc private func editValue() {
        let value = (slider.doubleValue / step).rounded() * step
        set(value); changed(value)
    }
}

@MainActor private final class SmartZoomDocumentView: NSStackView {
    override var isFlipped: Bool { true }
}

private extension CinematicEnding {
    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .subject: "Primary Subject"
        case .group: "Primary Group"
        case .overview: "Overview"
        case .original: "Original View"
        }
    }
}

@MainActor private final class SmartZoomPopUp: NSPopUpButton {
    override var acceptsFirstResponder: Bool { true }
}
