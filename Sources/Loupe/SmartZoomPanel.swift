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
        var sharingSetup = false
        var profileEdited = false
        var savingProfile = false
        var directorProfiles: Set<String> = []
        var effectiveCrop: Int?
        var profileChain = [SubjectKind]()
        var profileFraming = DetectorFraming()
        var montage = MontageOptions()
        var montageAvailable = false
        var montagePlaying = false
        var montageModelPasses = ""
        var montageAnalysis: String? = nil
        var transitionsAvailable = false
        var transition = PhotoTransitionStyle.dissolve
        var preferredTransition = PhotoTransitionStyle.dissolve
        var transitionDuration = 600
    }
    let view = NSScrollView()
    private let body = SmartZoomDocumentView()
    private let workflow = NSSegmentedControl(labels: ZoomWorkflow.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
    var commitSetup: (() -> Void)?
    var restoreSetup: (() -> Void)?
    private lazy var saveSetup = SmartZoomButton("Save profile") { [weak self] _ in self?.commitSetup?() }
    private lazy var resetSetup = SmartZoomButton("Revert") { [weak self] _ in self?.restoreSetup?() }
    private let profileActions = NSStackView()
    private let scopeHint = NSTextField(wrappingLabelWithString: "")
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
    private let setup = NSStackView()
    private let section = SmartZoomTabs(labels: ["Camera", "Framing", "Tools", "Collage", "Behavior"], trackingMode: .selectOne, target: nil, action: nil)
    private let cameraPage = NSStackView()
    private let framingPage = NSStackView()
    private let toolsPage = NSStackView()
    private let collagePage = NSStackView()
    private let behaviorPage = NSStackView()
    private let collageControls = MontageCollageControls(frame: .zero)
    private let montageModelPasses = NSTextField(wrappingLabelWithString: "")
    private let montageAnalysis = NSTextField(wrappingLabelWithString: "")
    private let flow = NSButton(checkboxWithTitle: "Continuous flow", target: nil, action: nil)
    private let transitions = NSButton(checkboxWithTitle: "Photo transitions", target: nil, action: nil)
    private let transitionStyle = SmartZoomPopUp()
    private let nextMontage = NSButton(title: "Next montage", target: nil, action: nil)
    private let montagePlay = NSButton(title: "Play", target: nil, action: nil)
    private lazy var transitionDuration = SmartZoomSlider(title: "Duration", range: 0...1500, step: 25, suffix: " ms") {
        [weak self] value in self?.setTransitionDuration?(Int(value))
    }
    var applyMontage: ((MontageOptions) -> Void)?
    var regenerateLayout: (() -> Void)?
    var advanceMontage: (() -> Void)?
    var toggleMontage: (() -> Void)?
    var chooseTransition: ((PhotoTransitionStyle) -> Void)?
    var setTransitionDuration: ((Int) -> Void)?
    private var pages: [NSStackView] { [cameraPage, framingPage, toolsPage, collagePage, behaviorPage] }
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
    private let chart = CameraProfileChart()
    private let subjectSort = NSSegmentedControl(labels: ["By finals", "By hold time"], trackingMode: .selectOne, target: nil, action: nil)
    private let showSubjects = NSButton(title: "", target: nil, action: nil)
    private let prioritiesHint = NSTextField(wrappingLabelWithString: "")
    private let chartSummary = NSTextField(labelWithString: "")
    private let builder = NSStackView()
    private let buildButton = NSButton(title: "Style builder", target: nil, action: nil)
    private var recipes = [CameraRecipe]()
    private var requestedRecipes = false
    private var sample: CameraSample?
    private var sampleInput: CameraSample.Input?
    private var sampleTask: Task<Void, Never>?
    private let scene = NSSegmentedControl()
    private let mood = NSSegmentedControl()
    private let tryStyle = NSButton(title: "Try in Cinema", target: nil, action: nil)
    private let copyStyle = NSButton(title: "New profile…", target: nil, action: nil)
    var editPriority: ((SubjectKind, Bool, Double) -> Void)?
    var applyRecipe: ((CameraRecipe, Bool) -> Void)?
    var editCamera: ((String, String) -> Void)?
    var chooseWorkflow: ((ZoomWorkflow) -> Void)?
    var preview: (() -> Void)?
    var stop: (() -> Void)?
    private let note = NSTextField(wrappingLabelWithString: "")
    private let showBoxes = NSButton(checkboxWithTitle: "Show detections and frame", target: nil, action: nil)
    private let objectFeedback = NSButton(checkboxWithTitle: "Object feedback on right-click", target: nil, action: nil)
    private let protection = NSSegmentedControl(labels: ["Protect all found", "Selected group"], trackingMode: .selectOne, target: nil, action: nil)
    private let steady = NSButton(checkboxWithTitle: "Keep similar photos steady", target: nil, action: nil)
    private var controls: [String: SmartZoomSlider] = [:]
    private var snapshot: Snapshot?
    private var visible = false
    private var menuTracking = false
    private var editingProfile = false
    var isInteracting: Bool { menuTracking || editingProfile }
    var interactionChanged: (() -> Void)?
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
        profile.identifier = .init("smartzoom.profile")
        profile.target = self; profile.action = #selector(profileChanged)
        profile.setAccessibilityLabel("Viewing profile")
        profile.menu?.delegate = self
        let newButton = NSButton()
        icon(newButton, symbol: "plus", title: "New profile…", action: #selector(newProfileClicked))
        icon(editProfileButton, symbol: "pencil", title: "Edit profile…", action: #selector(editProfileClicked))
        editProfileButton.identifier = .init("smartzoom.edit-profile")
        newButton.identifier = .init("smartzoom.new-profile")
        wide(row("Profile", profile, actions: [editProfileButton, newButton]), in: body)
        profileActions.addArrangedSubview(saveSetup)
        profileActions.addArrangedSubview(resetSetup)
        profileActions.distribution = .fillEqually
        saveSetup.toolTip = "Make the current settings the saved version of this profile."
        resetSetup.toolTip = "Discard changes since the last save, including context and collage."
        wide(profileActions, in: body)
        scopeHint.font = .systemFont(ofSize: 11)
        scopeHint.textColor = .secondaryLabelColor
        wide(scopeHint, in: body)
        section.identifier = .init("smartzoom.section")
        section.target = self; section.action = #selector(sectionChanged)
        section.selectedSegment = 0
        section.controlSize = .small
        section.setAccessibilityLabel("SmartZoom controls")
        wide(section, in: body)
        section.heightAnchor.constraint(equalToConstant: 28).isActive = true
        setup.orientation = .vertical
        setup.alignment = .leading
        setup.spacing = 9
        wide(setup, in: body)
        workflow.identifier = .init("smartzoom.workflow")
        workflow.target = self; workflow.action = #selector(workflowChanged)
        workflow.setAccessibilityLabel("Zoom mode")
        workflow.toolTip = "⌥S switches between Manual and your last active setup."
        wide(workflow, in: setup)
        workflowHelp.font = .systemFont(ofSize: 11)
        workflowHelp.textColor = .secondaryLabelColor
        wide(workflowHelp, in: setup)
        mode.identifier = .init("smartzoom.mode")
        mode.target = self; mode.action = #selector(modeChanged)
        mode.toolTip = "Auto framing can zoom in. Pan only keeps your scale. ⇧Z reapplies framing."
        mode.setAccessibilityLabel("SmartZoom mode")
        wide(mode, in: setup)
        let summary = heading("Profile settings", "chart.bar.xaxis")
        summary.addArrangedSubview(NSView())
        chartSummary.font = .systemFont(ofSize: 11)
        chartSummary.textColor = .secondaryLabelColor
        chartSummary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        summary.addArrangedSubview(chartSummary)
        wide(summary, in: setup)
        chart.identifier = .init("smartzoom.chart")
        chart.setAccessibilityElement(true)
        chart.setAccessibilityRole(.group)
        chart.editPriority = { [weak self] in self?.editPriority?($0, $1, $2) }
        chart.setAccessibilityLabel("Camera settings")
        chart.toolTip = "Configured values within each slider’s range. Actual framing and timing depend on the photo."
        wide(chart, in: setup)
        subjectSort.selectedSegment = 0
        subjectSort.identifier = .init("smartzoom.subject-sort")
        subjectSort.setAccessibilityLabel("Order subjects by")
        subjectSort.isHidden = true
        subjectSort.target = self
        subjectSort.action = #selector(sortSubjects)
        wide(subjectSort, in: setup)
        showSubjects.isBordered = false
        showSubjects.contentTintColor = .systemTeal
        showSubjects.font = .systemFont(ofSize: 11, weight: .medium)
        showSubjects.isHidden = true
        showSubjects.target = self
        showSubjects.action = #selector(toggleSubjects)
        setup.addArrangedSubview(showSubjects)
        buildButton.isHidden = true
        buildButton.identifier = .init("smartzoom.builder")
        buildButton.target = self
        buildButton.action = #selector(toggleBuilder)
        buildButton.isBordered = false
        buildButton.imagePosition = .imageLeading
        buildButton.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
        buildButton.setAccessibilityExpanded(false)
        setup.addArrangedSubview(buildButton)
        builder.orientation = .vertical
        builder.alignment = .leading
        builder.spacing = 6
        builder.isHidden = true
        wide(builder, in: setup)
        compare.identifier = .init("smartzoom.compare")
        compare.target = self; compare.action = #selector(toggleComparison)
        compare.isBordered = false
        compare.font = .systemFont(ofSize: 12, weight: .medium)
        compare.contentTintColor = .systemTeal
        compare.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
        compare.imagePosition = .imageLeading
        compare.setAccessibilityExpanded(false)
        setup.addArrangedSubview(compare)
        comparisons.orientation = .vertical
        comparisons.alignment = .leading
        comparisons.spacing = 4
        comparisons.isHidden = true
        wide(comparisons, in: setup)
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
        wide(row("Subject", groups, actions: [previousGroup, nextGroup]), in: setup)
        let divider = NSBox()
        divider.boxType = .separator
        wide(divider, in: setup)
        for page in pages {
            page.orientation = .vertical; page.alignment = .leading; page.spacing = 10
            page.isHidden = page !== cameraPage
            page.setAccessibilityHidden(page.isHidden)
            wide(page, in: body)
        }
        buildCamera()
        buildCollage()
        buildBehavior()
    }

    weak var contextViewer: ViewerView?
    var changeContext: ((ContextSettings) -> Void)?
    private let contextGroup = NSStackView()
    private let contextMode = NSPopUpButton()
    private let widthMenu = NSPopUpButton()
    private let imagination = NSSlider(value:80,minValue:0,maxValue:100,target:nil,action:nil)
    private let creativityValue = NSTextField(labelWithString:"")
    private lazy var creativityRow = NSStackView(views:[label("Creativity",size:12),imagination,creativityValue])
    private(set) var directorEditor:DirectorEditor?
    private lazy var editDirection = NSButton(title:"Director settings…",target:self,action:#selector(editPolicy))
    @objc private func editPolicy() {
        guard let viewer = contextViewer, let window = view.window, directorEditor == nil else { return }
        guard let options = viewer.contextSettings.activeDirection else { return }
        let kinds = snapshot?.kinds ?? [], subjects = viewer.directionSubjects
        let editor = DirectorEditor(viewer.contextSettings,
            keys:Set(kinds.map(\.rawValue)).union(subjects)
                .union(options.priorities.keys).union([SubjectKind.face.rawValue]).sorted(),
            chain:snapshot?.profileChain.map(\.rawValue) ?? [],review:viewer.directionReview,
            allowsInserts:viewer.montageOptions.panels <= 1 && viewer.montageOptions.addsCloseUps) { [weak self] settings in
            self?.changeContext?(settings)
            self?.refreshContext()
        }
        directorEditor = editor
        window.beginSheet(editor.sheet) { [weak self] _ in self?.directorEditor = nil }
    }
    private let directorMenu = NSPopUpButton()
    private lazy var directorRow = row("Director",directorMenu)
    private let composition = NSSegmentedControl(labels:["Framing","Layout","Quality"],trackingMode:.selectOne,target:nil,action:nil)
    private let cameraMenu = NSPopUpButton()
    private lazy var cameraRow = row("Camera",cameraMenu)
    private let priorityMenu = NSPopUpButton()
    private lazy var priorityRow = row("Prioritize",priorityMenu)
    private let mixMenu = NSPopUpButton()
    private let accentMenu = NSPopUpButton()
    private let coverageMenu = NSPopUpButton()
    private lazy var coverageRow = row("Screen fill",coverageMenu)
    private let closeRateMenu = NSPopUpButton()
    private let limitMenu = NSPopUpButton()
    private let pixelLimit = NSPopUpButton()
    private lazy var pixelLimitRow = row("Pixel limit",pixelLimit)
    private let guardInfo = NSTextField(wrappingLabelWithString:"")
    private lazy var limitRow = row("Zoom guard",limitMenu)
    private let nativeRateMenu = NSPopUpButton()
    private let holdMenu = NSPopUpButton()
    private lazy var mixRow = row("Mix",mixMenu)
    private lazy var accentRow = row("Focus",accentMenu)
    private lazy var closeRateRow = row("Close-ups",closeRateMenu)
    private lazy var nativeRateRow = row("Extreme",nativeRateMenu)
    private lazy var holdRow = row("Hold",holdMenu)
    private let shapeMenu = NSPopUpButton()
    private lazy var shapeRow = row("Two panels",shapeMenu)
    private let theme = NSPopUpButton()
    private let widths = ContextSettings.widths
    private let depth = NSSlider(value: 1, minValue: 0, maxValue: 3, target: nil, action: nil)
    private let level = NSTextField(labelWithString: "")
    private let debugShots = NSButton(checkboxWithTitle: "Show shot details", target: nil, action: nil)
    private let replay = NSButton(checkboxWithTitle:"End with Best Moments",target:nil,action:nil)
    private let playHighlights = NSButton(title:"Play Best Moments",target:nil,action:nil)
    private let contextHint = NSTextField(wrappingLabelWithString:"")
    private let shotInfo = NSTextField(wrappingLabelWithString: "")
    private lazy var widthRow = row("Range", widthMenu)
    private lazy var themeRow = row("Themes", theme)
    private lazy var depthRow = NSStackView(views: [label("Detail", size: 12), depth, level])

    private func buildContext() {
        contextGroup.orientation = .vertical
        contextGroup.alignment = .leading
        contextGroup.spacing = 8
        contextGroup.isHidden = true
        wide(contextGroup, in: collagePage)
        contextGroup.addArrangedSubview(heading("Direction", "slider.horizontal.3"))
        contextMode.addItems(withTitles: ["Classic · no collage", "Single", "Sequence", "Story"])
        directorMenu.addItems(withTitles:["Editorial","Reference","Directed","Compare"])
        imagination.toolTip = "Vary combinations, series and framing."
        imagination.isContinuous = false
        imagination.setContentHuggingPriority(.defaultLow,for:.horizontal)
        directorMenu.toolTip = "Editorial uses contact edges, oval comparisons and continuity across shots. Reference keeps the earlier composition rules. Directed and Compare use automatic panels. Compare keeps Editorial on screen and reports both step counts in shot details."
        composition.selectedSegment = 0
        composition.setAccessibilityLabel("Composition settings")
        composition.identifier = .init("context.composition")
        cameraMenu.addItems(withTitles:ContextSettings.CameraMotion.allCases.map(\.rawValue))
        priorityMenu.addItems(withTitles:ContextSettings.Direction.Profile.allCases.map(\.rawValue))
        priorityMenu.item(at:0)?.title = "Default"
        composition.target = self
        composition.action = #selector(toggleEditingOptions)
        mixMenu.addItems(withTitles:ContextSettings.Mix.allCases.map(\.rawValue))
        accentMenu.addItems(withTitles:ContextSettings.Accent.allCases.map(\.rawValue))
        coverageMenu.addItems(withTitles:["Off"] + ContextSettings.Coverage.allCases.map { "\($0.rawValue)%" })
        coverageMenu.toolTip = "Target screen coverage for single overviews and automatic landscape pairs. Protected subjects and resolution take priority."
        closeRateMenu.addItems(withTitles:ContextSettings.CloseRate.allCases.map(\.rawValue))
        limitMenu.addItems(withTitles:DetailLimit.Level.allCases.map(\.rawValue))
        pixelLimit.addItems(withTitles:DetailLimit.Ceiling.allCases.map(\.title))
        pixelLimit.toolTip = "100% aims for one display pixel per source pixel. Automatic framing still fills the panel."
        limitMenu.toolTip = "Target quality on this display · Gentle 55, Normal 70, Strict 85. Focus and cleanliness are measured in the selected subject. Hover over the readout for sizes and confidence. Off leaves automatic framing unchanged."
        nativeRateMenu.addItems(withTitles:ContextSettings.NativeRate.allCases.map(\.rawValue))
        holdMenu.addItems(withTitles:ContextSettings.Hold.allCases.map(\.rawValue))
        mixMenu.toolTip = "Balance screen area and viewing time across themes in Detailed and Study. Profile only keeps the original edit."
        accentMenu.toolTip = "Prefer this subject when replacing a repeated angle. Quality and framing still apply."
        closeRateMenu.toolTip = "Frequency of extra detail views in Automatic layouts, Detailed or Study. Requires extra close-ups and an editor mix."
        nativeRateMenu.toolTip = "Frequency of near-100% inserts. Requires a clear protected subject and enough original pixels. Off keeps ordinary close-ups."
        holdMenu.toolTip = "Automatic playback only. Brisk shortens holds by 20%. Linger adds 45%. Dense layouts retain reading time."
        shapeMenu.addItems(withTitles:ContextSettings.Shape.allCases.map(\.rawValue))
        shapeMenu.toolTip = "Static composition for two panels. Changes the current layout even when playback is paused."
        widthMenu.addItems(withTitles: widths.map { $0 == 0 ? "Adaptive" : "\($0) photos" })
        theme.menu?.delegate = self
        depth.numberOfTickMarks = ContextSettings.Detail.allCases.count
        depth.allowsTickMarkValuesOnly = true
        depth.toolTip = "Quick keeps one stop per photo. Balanced adds a second view. Detailed shares close-ups across photos. Study explores more angles before moving on."
        level.font = .systemFont(ofSize: 11)
        level.alignment = .right
        level.widthAnchor.constraint(equalToConstant: 60).isActive = true
        depth.setContentHuggingPriority(.defaultLow, for: .horizontal)
        for (control, name) in [(contextMode as NSControl, "Context"), (widthMenu, "Window size"), (directorMenu, "Director"), (cameraMenu,"Camera"), (priorityMenu,"Priority"), (shapeMenu, "Two panels"),
                                (theme, "Themes"), (coverageMenu, "Screen fill"), (mixMenu, "Mix"), (accentMenu, "Focus"), (closeRateMenu, "Close-ups"), (nativeRateMenu, "Extreme"), (limitMenu, "Zoom guard"), (pixelLimit, "Pixel limit"), (holdMenu, "Hold"), (depth, "Detail"), (imagination,"Creativity"), (debugShots, "Show shot details")] {
            control.identifier = .init("context." + name.lowercased().replacingOccurrences(of: " ", with: "-"))
            control.setAccessibilityLabel(name)
            control.target = self
            control.action = #selector(contextAction(_:))
        }
        wide(row("Mode", contextMode), in: contextGroup)
        wide(widthRow, in: contextGroup)
        wide(themeRow, in: contextGroup)
        wide(directorRow,in:contextGroup)
        wide(priorityRow,in:contextGroup)
        wide(depthRow,in:contextGroup)
        wide(creativityRow,in:contextGroup)
        editDirection.identifier = .init("context.policy")
        wide(editDirection,in:contextGroup)
        wide(cameraRow,in:contextGroup)
        wide(holdRow,in:contextGroup)
        wide(composition,in:contextGroup)
        wide(closeRateRow,in:contextGroup)
        wide(mixRow,in:contextGroup)
        wide(accentRow,in:contextGroup)
        wide(nativeRateRow,in:contextGroup)
        wide(limitRow,in:contextGroup)
        wide(pixelLimitRow,in:contextGroup)
        guardInfo.font = .monospacedDigitSystemFont(ofSize:11,weight:.regular)
        guardInfo.textColor = .secondaryLabelColor
        guardInfo.maximumNumberOfLines = 0
        guardInfo.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        wide(guardInfo,in:contextGroup)
        wide(coverageRow,in:contextGroup)
        wide(shapeRow, in: contextGroup)
        contextHint.font = .systemFont(ofSize:11)
        contextHint.textColor = .secondaryLabelColor
        contextHint.maximumNumberOfLines = 0
        wide(contextHint,in:contextGroup)
        replay.toolTip = "After Story or Compilation, revisit a selection from the current edit and stop."
        playHighlights.toolTip = "Play a slow selection now. Window size sets the maximum number of photos."
        for button in [replay,playHighlights] {
            button.target = self
            button.action = #selector(contextAction(_:))
        }
        replay.identifier = .init("context.replay")
        playHighlights.identifier = .init("context.play-highlights")
        contextGroup.addArrangedSubview(replay)
        wide(playHighlights,in:contextGroup)
        contextGroup.addArrangedSubview(debugShots)
        shotInfo.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        shotInfo.maximumNumberOfLines = 0
        wide(shotInfo, in: contextGroup)
        let line = NSBox()
        line.boxType = .separator
        wide(line, in: contextGroup)
    }

    @objc private func toggleEditingOptions() { refreshContext() }

    @objc private func contextAction(_ sender: NSControl) {
        guard let viewer = contextViewer else { return }
        var settings = viewer.contextSettings
        if sender === playHighlights { viewer.playBestMoments(); refreshContext(); return }
        if sender === replay { settings.bestMoments = replay.state == .on }
        if sender === contextMode { settings.mode = ContextSettings.controlOrder[contextMode.indexOfSelectedItem] }
        if sender === directorMenu {
            let index = directorMenu.indexOfSelectedItem
            settings.referenceDirector = index == 1 ? true : nil
            var options = settings.direction ?? settings.inheritedDirection
            options.enabled = index >= 2
            options.compare = index == 3
            settings.direction = options
        }
        if settings.activeDirection != nil {
            var options = settings.direction ?? settings.inheritedDirection
            if sender === priorityMenu { options.profile = ContextSettings.Direction.Profile.allCases[priorityMenu.indexOfSelectedItem] }
            if sender === depth { options.depth = depth.integerValue }
            if sender === imagination { options.creativity = imagination.integerValue }
            settings.direction = options
        }
        if sender === mixMenu { settings.mix = ContextSettings.Mix.allCases[mixMenu.indexOfSelectedItem] }
        if sender === accentMenu { settings.accent = ContextSettings.Accent.allCases[accentMenu.indexOfSelectedItem] }
        if sender === coverageMenu {
            let index = coverageMenu.indexOfSelectedItem - 1
            settings.coverage = index >= 0 ? ContextSettings.Coverage.allCases[index] : nil
        }
        if sender === closeRateMenu { settings.closeRate = ContextSettings.CloseRate.allCases[closeRateMenu.indexOfSelectedItem] }
        if sender === pixelLimit { settings.zoomCeiling = DetailLimit.Ceiling.allCases[pixelLimit.indexOfSelectedItem] }
        if sender === limitMenu { settings.artifactLimit = DetailLimit.Level.allCases[limitMenu.indexOfSelectedItem] }
        if sender === nativeRateMenu { settings.nativeRate = ContextSettings.NativeRate.allCases[nativeRateMenu.indexOfSelectedItem] }
        if sender === cameraMenu { settings.cameraMotion = ContextSettings.CameraMotion.allCases[cameraMenu.indexOfSelectedItem] }
        if sender === holdMenu { settings.hold = ContextSettings.Hold.allCases[holdMenu.indexOfSelectedItem] }
        if sender === shapeMenu { settings.shape = ContextSettings.Shape.allCases[shapeMenu.indexOfSelectedItem] }
        if sender === widthMenu { settings.width = widths[widthMenu.indexOfSelectedItem] }
        if sender === depth && settings.activeDirection == nil { settings.detail = ContextSettings.Detail(rawValue: depth.integerValue) ?? .balanced }
        if sender === theme {
            if let tag = theme.selectedItem?.representedObject as? String {
                if settings.stages.contains(tag) { settings.stages.removeAll { $0 == tag } }
                else { settings.stages.append(tag) }
            } else { settings.stages.removeAll() }
        }
        if sender === debugShots { viewer.contextDebug = debugShots.state == .on }
        else { changeContext?(settings) }
        refreshContext()
    }

    func refreshContext() {
        if visible, let snapshot { refreshScope(snapshot) }
        guard section.selectedSegment == 3, let viewer = contextViewer else { return }
        let settings = viewer.contextSettings
        contextGroup.isHidden = false
        replay.state = settings.bestMoments ? .on : .off
        replay.isHidden = settings.mode != 2
        playHighlights.isEnabled = viewer.session.playlist != nil && viewer.contextCinemaEnabled
        let active = settings.activeDirection
        editDirection.isHidden = active == nil
        directorMenu.selectItem(at:active.map { $0.compare ? 3 : 2 } ?? (settings.referenceDirector == true ? 1 : 0))
        creativityRow.isHidden = active == nil
        if let options = active {
            imagination.integerValue = options.creativity
            creativityValue.stringValue = "\(options.creativity)%"
            imagination.setAccessibilityValueDescription(creativityValue.stringValue)
        }
        cameraRow.isHidden = active == nil
        priorityRow.isHidden = active == nil
        cameraMenu.selectItem(withTitle:(settings.cameraMotion ?? .explore).rawValue)
        priorityMenu.selectItem(at:ContextSettings.Direction.Profile.allCases.firstIndex(of:active?.profile ?? .inherited) ?? 0)
        directorRow.isHidden = !settings.usesSequence
        holdRow.isHidden = !settings.usesSequence
        composition.isHidden = !settings.usesSequence
        let tab = composition.selectedSegment
        for row in [closeRateRow,mixRow,accentRow,nativeRateRow] { row.isHidden = !settings.usesSequence || tab != 0 }
        for row in [coverageRow,shapeRow] { row.isHidden = !settings.usesSequence || tab != 1 }
        limitRow.isHidden = settings.isClassic || (settings.usesSequence && tab != 2)
        pixelLimitRow.isHidden = limitRow.isHidden || settings.artifactLimit == .off
        pixelLimit.selectItem(withTitle:(settings.zoomCeiling ?? .automatic).title)
        mixMenu.selectItem(withTitle:settings.mix.rawValue)
        accentMenu.selectItem(withTitle:settings.accent.rawValue)
        coverageMenu.isEnabled = viewer.montageOptions.panels <= 1
        coverageMenu.selectItem(at:settings.coverage.flatMap { ContextSettings.Coverage.allCases.firstIndex(of:$0) }.map { $0+1 } ?? 0)
        closeRateMenu.selectItem(withTitle:settings.closeRate.rawValue)
        limitMenu.selectItem(withTitle:(settings.artifactLimit ?? .normal).rawValue)
        nativeRateMenu.selectItem(withTitle:settings.nativeRate.rawValue)
        holdMenu.selectItem(withTitle:settings.hold.rawValue)
        mixMenu.isEnabled = settings.planningDetail.explores
        accentMenu.isEnabled = mixMenu.isEnabled && settings.mix != .profile
        let ratesEnabled = accentMenu.isEnabled && viewer.montageOptions.panels <= 1 && viewer.montageOptions.addsCloseUps
        closeRateMenu.isEnabled = active != nil || ratesEnabled
        nativeRateMenu.isEnabled = ratesEnabled
        shapeMenu.selectItem(withTitle:settings.shape.rawValue)
        contextMode.item(at:3)?.title = settings.mode == 2 ? viewer.contextEditTitle : "Story"
        contextMode.selectItem(at: ContextSettings.controlOrder.firstIndex(of:settings.mode) ?? 1)
        widthRow.isHidden = !settings.usesSequence
        widthMenu.selectItem(at: widths.firstIndex(of: settings.width) ?? 2)
        themeRow.isHidden = settings.mode != 2
        theme.removeAllItems()
        let anthology = viewer.contextMultipleSets
        theme.toolTip = anthology ? "Select themes in chapter order." : "Filter this story while keeping the grid order."
        let title = anthology ? "Automatic chapters" : "All photos in order"
        theme.addItem(withTitle: settings.stages.isEmpty ? title : settings.stages.joined(separator: anthology ? " → " : " + "))
        depth.isEnabled = !settings.isClassic
        depth.allowsTickMarkValuesOnly = false
        depth.numberOfTickMarks = active == nil ? ContextSettings.Detail.allCases.count : 0
        depth.maxValue = active == nil ? 3 : 100
        depth.allowsTickMarkValuesOnly = active == nil
        depth.isContinuous = active == nil
        depth.integerValue = active?.depth ?? settings.detail.rawValue
        level.stringValue = active.map { "\($0.depth)%" } ?? settings.detail.title
        depth.setAccessibilityValueDescription(level.stringValue)
        contextHint.isHidden = !settings.usesSequence
        if settings.mode == 2 {
            let pace = switch settings.planningDetail {
            case .quick: "Short shots and pairs."
            case .balanced: "Longer shots with scene overviews."
            case .detailed: "Adds close-ups and matched series."
            case .study: "Slower holds and extra angles when available."
            }
            widthMenu.toolTip = "Maximum photos in Best Moments. The main timeline uses the whole selection."
            contextHint.stringValue = (anthology ? "Several folders · Themes form chapters. " : "One folder · Themes filter in grid order. ") + pace
        }
        if settings.mode == 1 {
            widthMenu.toolTip = "Photos considered around the current image"
            let count = settings.planningDetail.windowStops(settings.width)
            let extra = switch settings.planningDetail {
            case .quick: "One step per photo."
            case .balanced: "Up to \(count) base steps per photo."
            case .detailed: "Up to \(count) base steps plus shared details."
            case .study: "Up to \(count) base steps plus distinct angles with a partner."
            }
            let reach = switch settings.width {
            case 3: "Adjacent moments."
            case 5: "Short sequences and galleries."
            case 7: "Scenes and parallel views."
            case 11: "Long sequences and recaps."
            default: "Adaptive · 3–11 photos per scene."
            }
            contextHint.stringValue = reach + " " + extra + " Width selects photos. Detail selects views."
        }
        if let active {
            if viewer.montageOptions.panels > 1 || !viewer.montageOptions.addsCloseUps || settings.mix == .profile {
                contextHint.stringValue = "For thematic combinations use Auto panels, Close-ups and Balanced or More variety mix."
            } else if active.compare {
                contextHint.stringValue = "Showing Editorial. Show shot details to compare step counts. Choose Directed to see the new cut."
            } else if active.depth < 30 {
                contextHint.stringValue = "Increase Detail to 30% or more for new thematic combinations."
            }
        }
        debugShots.state = viewer.contextDebug ? .on : .off
        refreshContextReadout(viewer.contextReport)
    }

    func refreshContextReadout(_ report: ContextReadout?) {
        guard section.selectedSegment == 3 else { return }
        guardInfo.isHidden = limitRow.isHidden
        let off = limitMenu.titleOfSelectedItem == DetailLimit.Level.off.rawValue
        let guardReport = report?.zoomGuard ?? DetailLimit.Report()
        let status = off ? "Off · Director’s zoom" : guardReport.text
        let details = off ? "Automatic zoom limits are off." : guardReport.details
        if guardInfo.stringValue != status { guardInfo.stringValue = status }
        if guardInfo.toolTip != details {
            guardInfo.toolTip = details
            guardInfo.setAccessibilityHelp(details)
        }
        let rows = report?.panels ?? []
        shotInfo.isHidden = debugShots.state != .on || rows.isEmpty
        if !shotInfo.isHidden {
            shotInfo.stringValue = (["Cell  Photo  View  Zoom  ·  Center"] + rows).joined(separator: "\n")
        }
    }

    private func buildCollage() {
        if MissionWorkspace.contextEditorEnabled { buildContext() }
        collageControls.onChange = { [weak self] options in
            self?.snapshot?.montage = options
            self?.applyMontage?(options)
        }
        collageControls.onRegenerate = { [weak self] in self?.regenerateLayout?() }
        wide(collageControls, in: collagePage)
        for label in [montageModelPasses, montageAnalysis] {
            label.font = .systemFont(ofSize: 11)
            label.textColor = .secondaryLabelColor
            label.maximumNumberOfLines = 0
            label.setContentHuggingPriority(.defaultLow, for: .horizontal)
            wide(label, in: collagePage)
        }
        montageAnalysis.identifier = .init("montage.analysis")
        montageAnalysis.toolTip = "Groups are ranked by detection confidence and proximity. "
            + "Pause and ending preferences affect playback separately from panel assignment. "
            + "These values rank possible compositions. They are not probabilities or promised hold durations."
        montageModelPasses.identifier = .init("montage.passes")
    }

    private func buildBehavior() {
        behaviorPage.addArrangedSubview(heading("Photo transitions", "photo.on.rectangle.angled"))
        transitions.identifier = .init("montage.transitions")
        transitions.target = self; transitions.action = #selector(transitionsChanged)
        behaviorPage.addArrangedSubview(transitions)
        transitionStyle.identifier = .init("montage.transition-style")
        transitionStyle.setAccessibilityLabel("Photo transition effect")
        transitionStyle.target = self; transitionStyle.action = #selector(transitionStyleChanged)
        transitionStyle.menu?.delegate = self
        wide(transitionStyle, in: behaviorPage)
        transitionDuration.identifier = .init("montage.transition-duration")
        wide(transitionDuration, in: behaviorPage)

        behaviorPage.addArrangedSubview(heading("Cinema", "movieclapper"))
        flow.identifier = .init("montage.flow")
        flow.target = self; flow.action = #selector(flowChanged)
        behaviorPage.addArrangedSubview(flow)
        montagePlay.identifier = .init("montage.play")
        montagePlay.target = self; montagePlay.action = #selector(montagePlayClicked)
        nextMontage.identifier = .init("montage.next")
        nextMontage.target = self; nextMontage.action = #selector(nextMontageClicked)
        let buttons = NSStackView(views: [montagePlay, nextMontage])
        buttons.distribution = .fillEqually
        wide(buttons, in: behaviorPage)
    }

    private func changeMontage(_ edit: (inout MontageOptions) -> Void) {
        guard var options = snapshot?.montage else { return }
        edit(&options)
        snapshot?.montage = options
        applyMontage?(options)
    }

    @objc private func flowChanged() { changeMontage { $0.flow = flow.state == .on } }
    @objc private func nextMontageClicked() { advanceMontage?() }
    @objc private func montagePlayClicked() { toggleMontage?() }
    @objc private func transitionsChanged() {
        chooseTransition?(transitions.state == .on ? snapshot?.preferredTransition ?? .dissolve : .off)
    }
    @objc private func transitionStyleChanged() {
        if let raw = transitionStyle.selectedItem?.representedObject as? String, let style = PhotoTransitionStyle(rawValue: raw) {
            chooseTransition?(style)
        }
    }

    private static let photoStyles: [(PhotoTransitionStyle, String)] = [
        (.dissolve, "Dissolve"), (.slide, "Slide"), (.morph, "Morph"), (.dreamy, "Dreamy"),
        (.crossWarp, "Cross Warp"), (.opticalFlowSmooth, "Optical Flow Smooth"), (.opticalFlowRaw, "Optical Flow Raw")
    ]

    private func refreshCollage(_ next: Snapshot) {
        collageControls.update(next.montage, available: next.montageAvailable)
        let passes = next.montageModelPasses
        if montageModelPasses.stringValue != passes { montageModelPasses.stringValue = passes }
        montageModelPasses.isHidden = passes.isEmpty
        let summary = next.montageAnalysis ?? "Choose Collage or play a montage to see the current scene’s priorities."
        if montageAnalysis.stringValue != summary { montageAnalysis.stringValue = summary }
    }

    private func refreshBehavior(_ next: Snapshot) {
        transitions.isEnabled = next.transitionsAvailable
        transitions.state = next.transition == .off ? .off : .on
        let selected = next.transition == .off ? next.preferredTransition : next.transition
        if transitionStyle.selectedItem?.representedObject as? String != selected.rawValue {
            transitionStyle.removeAllItems()
            transitionStyle.addItem(withTitle: Self.photoStyles.first(where: { $0.0 == selected })?.1 ?? "Dissolve")
            transitionStyle.lastItem?.representedObject = selected.rawValue
        }
        transitionStyle.isEnabled = next.transitionsAvailable
        transitionDuration.set(Double(next.transitionDuration))
        flow.state = next.montage.flow ? .on : .off
        flow.isEnabled = next.montageAvailable
        montagePlay.isEnabled = next.montageAvailable && next.camera.enabled && next.mode != .off
        nextMontage.isEnabled = next.montageAvailable
        montagePlay.title = next.montagePlaying ? "Pause" : "Play"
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
        if !MissionWorkspace.contextEditorEnabled { wide(save, in: framingPage) }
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

    func installRecipes(_ rows: [CameraRecipe]) {
        guard recipes.isEmpty, !rows.isEmpty else { return }
        recipes = rows
        for (control, choices) in [(scene, rows.map(\.scene)), (mood, rows.map(\.mood))] {
            var seen = Set<String>()
            let names = choices.filter { seen.insert($0).inserted }
            control.segmentCount = names.count
            control.trackingMode = .selectOne
            for (i, name) in names.enumerated() { control.setLabel(name, forSegment: i) }
            control.selectedSegment = 0
        }
        buildButton.isHidden = false
        if let snapshot { matchRecipe(snapshot) }
    }

    private func matchRecipe(_ state: Snapshot) {
        let c = state.camera
        guard let recipe = recipes.first(where: { recipe in
            if let priority = recipe.priorities, priority.ranked(state.profileChain) != state.profileChain { return false }
            let v = recipe.values
            return v["cinematic-style"] == c.style.rawValue && v["cinematic-ending"] == c.ending.rawValue
                && v["cinematic-close-ups"] == (c.closeUps ? "yes" : "no")
                && v["cinematic-attention"] == (c.attention ? "yes" : "no")
                && Int(v["cinematic-move-duration"] ?? "") == c.movementMS
                && Int(v["cinematic-pause-duration"] ?? "") == c.pauseMS
                && Int(v["cinematic-final-crop"] ?? "") == c.finalCrop
                && Double(v["cinematic-intensity"] ?? "") == c.intensity
                && Double(v["cinematic-max-zoom"] ?? "") == c.maximumFitScale
        }) else { return }
        for (control, title) in [(scene, recipe.scene), (mood, recipe.mood)] {
            if let index = (0..<control.segmentCount).first(where: { control.label(forSegment: $0) == title }) {
                control.selectedSegment = index
            }
        }
    }

    @objc private func sortSubjects() {
        chart.byTime = subjectSort.selectedSegment == 1
    }

    @objc private func toggleSubjects() {
        chart.expanded.toggle()
        refreshSubjects()
    }

    private func refreshSubjects() {
        let count = chart.rowCount
        subjectSort.isHidden = count == 0
        showSubjects.isHidden = count <= 3
        showSubjects.title = chart.expanded ? "Show fewer" : "All subjects and groups (\(count))"
        showSubjects.setAccessibilityExpanded(chart.expanded)
    }

    @objc private func showPriorities() {
        guard let snapshot, !builder.isHidden, scene.selectedSegment >= 0, mood.selectedSegment >= 0,
              let recipe = recipes.first(where: { $0.scene == scene.label(forSegment: scene.selectedSegment) &&
                    $0.mood == mood.label(forSegment: mood.selectedSegment) }) else { return }
        let ranked = recipe.priorities?.ranked(snapshot.profileChain) ?? snapshot.profileChain
        prioritiesHint.stringValue = "Priority   " + ranked.prefix(3).map(\.title).joined(separator: "  →  ")
        prioritiesHint.toolTip = ranked.map(\.title).joined(separator: "  →  ")
    }

    @objc private func toggleBuilder() {
        if builder.arrangedSubviews.isEmpty {
            for (control, name) in [(scene, "Scene"), (mood, "Mood")] {
                control.identifier = .init("smartzoom." + name.lowercased())
                control.setAccessibilityLabel(name)
                control.target = self; control.action = #selector(showPriorities)
                builder.addArrangedSubview(label(name, size: 11))
                wide(control, in: builder)
            }
            prioritiesHint.font = .systemFont(ofSize: 11, weight: .medium)
            prioritiesHint.textColor = .systemTeal
            wide(prioritiesHint, in: builder)
            let help = NSTextField(wrappingLabelWithString: "Try a draft or create a separate profile. Missing subjects fall back to the next rule.")
            help.font = .systemFont(ofSize: 11)
            help.textColor = .secondaryLabelColor
            wide(help, in: builder)
            for button in [tryStyle, copyStyle] {
                button.target = self
                button.action = #selector(useRecipe(_:))
            }
            tryStyle.identifier = .init("smartzoom.try-style")
            copyStyle.identifier = .init("smartzoom.copy-style")
            let buttons = NSStackView(views: [tryStyle, copyStyle])
            buttons.distribution = .fillEqually
            wide(buttons, in: builder)
        }
        builder.isHidden.toggle()
        showPriorities()
        buildButton.setAccessibilityExpanded(!builder.isHidden)
        buildButton.image = NSImage(systemSymbolName: builder.isHidden ? "chevron.right" : "chevron.down", accessibilityDescription: nil)
    }

    @objc private func useRecipe(_ sender: NSButton) {
        guard scene.selectedSegment >= 0, mood.selectedSegment >= 0 else { return }
        let content = scene.label(forSegment: scene.selectedSegment)
        let tone = mood.label(forSegment: mood.selectedSegment)
        guard let recipe = recipes.first(where: { $0.scene == content && $0.mood == tone }) else { return }
        applyRecipe?(recipe, sender === copyStyle)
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
        slider("cinematic-final-crop", "Final crop", 0...100, 1, "%", in: cameraPage)
        cameraControls["cinematic-final-crop"]?.toolTip = "Extra zoom for SmartZoom Auto and the last Cinema shot. 0% keeps the original crop. Subject protection and zoom limits still apply."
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

    private func refreshScope(_ state: Snapshot) {
        profileActions.isHidden = !state.sharingSetup
        scopeHint.isHidden = !state.sharingSetup
        guard state.sharingSetup else { return }
        saveSetup.isEnabled = state.profileEdited && !state.savingProfile
        resetSetup.isEnabled = saveSetup.isEnabled
        let status = state.profileEdited ? "Draft kept after restart" : "Saved"
        let hint: String
        if section.selectedSegment == 2 {
            hint = "Models apply to the app. The current subject and playback position stay in this window."
        } else if let viewer = contextViewer {
            let context = viewer.contextSettings
            let width = context.width == 0 ? "Adaptive" : String(context.width)
            let mode = context.isClassic ? "Classic" : context.mode == 0 ? "Single" : context.mode == 1 ? "Sequence · " + width : viewer.contextEditTitle
            let layout = state.montage.panels == 0 ? "Auto layout" : state.montage.panels == 1 ? "One panel" : String(state.montage.panels) + " panels"
            let summary = context.isClassic ? "Classic · One photo without collages" : mode + " · " + context.planningDetail.title + " · " + layout
            hint = status + " · All windows" + "\n" + summary
        } else { hint = status + " · All windows" }
        if scopeHint.stringValue != hint { scopeHint.stringValue = hint }
    }

    @objc private func sectionChanged() {
        if let snapshot { refreshScope(snapshot) }
        setup.isHidden = section.selectedSegment >= 3
        setup.setAccessibilityHidden(setup.isHidden)
        if section.selectedSegment == 3 { refreshContext() }
        view.contentView.scroll(to: .zero)

        if section.selectedSegment == 1, framingPage.arrangedSubviews.isEmpty { buildFraming() }
        if section.selectedSegment == 2, toolsPage.arrangedSubviews.isEmpty { buildTools() }
        for (index, page) in pages.enumerated() {
            let hidden = index != section.selectedSegment
            page.isHidden = hidden
            page.setAccessibilityHidden(hidden)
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
        chart.update(c)
        chartSummary.stringValue = "\(next.profileChain.count) rules · \(next.profileChain.count(where: { $0.isCombination })) groups"
        refreshSample(next)
        chartSummary.toolTip = "Priority rules and how many combine several subjects."
        tryStyle.isEnabled = next.canEditProfile && !next.savingProfile && !next.modelUnavailable
        tryStyle.toolTip = next.canEditProfile ? "Preview without saving" : "Choose a named profile to try a draft."
        copyStyle.isEnabled = !next.savingProfile
        cameraActions.isHidden = next.sharingSetup || !next.canEditProfile
        cameraSave.isEnabled = !next.savingProfile
        cameraRevert.isEnabled = next.cameraEdited && !next.savingProfile
        motionValue.stringValue = String(format: "%g s move  ·  %g s pause", Double(c.movementMS) / 1000, Double(c.pauseMS) / 1000)
        cameraScope.textColor = next.cameraEdited ? .systemOrange : .secondaryLabelColor
        let cameraName = next.directorProfiles.contains(next.profile) ? Self.directorTitle(next.profile) : next.profile
        cameraScope.stringValue = next.canEditProfile
            ? (next.cameraEdited ? (next.sharingSetup ? "Shared edits · Profile unchanged · " : "Window edits · Not saved to ") : "Camera settings · ") + cameraName
            : "Vision uses the global camera settings."
        cameraScope.isHidden = next.sharingSetup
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
        else if let applied = next.effectiveCrop, applied < c.finalCrop {
            hint = "Final crop: +\(applied)% of +\(c.finalCrop)% requested. Framing or zoom limit reached."
        }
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
        cameraControls["cinematic-final-crop"]?.set(Double(c.finalCrop))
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

    private func refreshSample(_ next: Snapshot) {
        guard let sample else { return }
        let input = CameraSample.Input(chain: next.profileChain, options: next.options, size: next.size,
                                       framing: next.profileFraming, camera: next.camera)
        chart.configure(chain: next.profileChain, options: next.options, editable: next.canEditProfile && !next.savingProfile)
        guard input != sampleInput else { refreshSubjects(); return }
        let preserveRows = sampleInput?.chain == input.chain
        sampleTask?.cancel()
        sampleInput = input
        chart.hasSample = true
        if !preserveRows { chart.summary = nil }
        chart.busy = true
        refreshSubjects()
        chart.toolTip = "Simulated final zoom at 6144 × 3456. Wide below 1.3× Fit, Mid below 2×, Close from 2×. Timings are base settings."
        sampleTask = Task(priority: .utility) { [weak self] in
            do { try await Task.sleep(for: .milliseconds(45)) } catch { return }
            guard let result = await sample.evaluate(input), !Task.isCancelled,
                  let self, visible, sampleInput == input else { return }
            chart.busy = false
            chart.summary = result
            refreshSubjects()
        }
    }

    func setProfileEditing(_ editing: Bool) { editingProfile = editing; interactionChanged?() }
    func setVisible(_ shown: Bool) {
        visible = shown
        if !shown {
            sampleTask?.cancel()
            sampleInput = nil
            refreshComparison()
        }
        if shown {
            if !requestedRecipes && recipes.isEmpty {
                requestedRecipes = true
                Task { [weak self] in
                    let (rows, sample) = await Task.detached(priority: .utility) {
                        (CameraRecipe.load(), CameraSample.load())
                    }.value
                    guard let self else { return }
                    self.installRecipes(rows)
                    self.sample = sample
                    if self.visible, let snapshot = self.snapshot { self.refreshSample(snapshot) }
                }
            }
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
        let updateHint = snapshot?.profile != next.profile || snapshot?.profileChain != next.profileChain
        if snapshot?.profile != next.profile { matchRecipe(next) }
        snapshot = next
        refreshScope(next)
        if updateHint { showPriorities() }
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
        if section.selectedSegment == 3 { refreshCollage(next); return }
        if section.selectedSegment == 4 { refreshBehavior(next); return }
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
        note.stringValue = next.note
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

    func menuWillOpen(_ menu: NSMenu) {
        menuTracking = true
        view.window?.makeFirstResponder([profile, model, ending, groups, transitionStyle].first { $0.menu === menu })
        interactionChanged?()
    }
    func menuDidClose(_ menu: NSMenu) {
        menuTracking = false; interactionChanged?()
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === theme.menu, let viewer = contextViewer {
            menu.removeAllItems()
            theme.addItem(withTitle: viewer.contextMultipleSets ? "Automatic chapters" : "All photos in order")
            let chosen = viewer.contextSettings.stages
            theme.lastItem?.state = chosen.isEmpty ? .on : .off
            for tag in chosen + viewer.contextTags.filter({ !chosen.contains($0) }) {
                let item = NSMenuItem(title: tag, action: nil, keyEquivalent: "")
                item.representedObject = tag
                item.state = chosen.contains(tag) ? .on : .off
                menu.addItem(item)
            }
            return
        }

        guard let snapshot else { return }
        if menu === transitionStyle.menu {
            transitionStyle.removeAllItems()
            for (style, title) in Self.photoStyles {
                transitionStyle.addItem(withTitle: title)
                transitionStyle.lastItem?.representedObject = style.rawValue
            }
            let selected = snapshot.transition == .off ? snapshot.preferredTransition : snapshot.transition
            transitionStyle.selectItem(at: transitionStyle.indexOfItem(withRepresentedObject: selected.rawValue))
            return
        }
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

/// Shared native controls for the independent toolbar popover and the expanded
/// settings page. They own only displayed values. Both issue the same options
/// changes and layout command to the viewer.
@MainActor final class MontageCollageControls: NSStackView {
    private var options = MontageOptions()
    private let count = NSSegmentedControl(labels: ["Auto", "1", "2", "3", "4", "5"], trackingMode: .selectOne,
                                            target: nil, action: nil)
    private let regenerate = NSButton(title: "New layout", target: nil, action: nil)
    private let keep = NSButton(checkboxWithTitle: "Keep layout across photos", target: nil, action: nil)
    private let extraCloseUps = NSPopUpButton(frame:.zero,pullsDown:false)
    private let mirrorMargins = NSButton(checkboxWithTitle: "Mirror context margins", target: nil, action: nil)
    private let sharp = NSButton(checkboxWithTitle: "Sharp reflections", target: nil, action: nil)
    private let reflection = NSPopUpButton()
    private let flip = NSButton(checkboxWithTitle: "Mirror layout", target: nil, action: nil)
    private let curved = NSButton(checkboxWithTitle: "Curved seams", target: nil, action: nil)
    private let pose = NSButton(checkboxWithTitle: "Use body poses", target: nil, action: nil)
    private let context = NSButton(checkboxWithTitle: "Use scene context", target: nil, action: nil)
    private lazy var seam = SmartZoomSlider(title: "Seam softness", range: 0...128, step: 1, suffix: "") {
        [weak self] value in self?.change { $0.softness = value }
    }
    var onChange: ((MontageOptions) -> Void)?
    var onRegenerate: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        orientation = .vertical
        alignment = .leading
        spacing = 9
        addArrangedSubview(heading("Panels", symbol: "rectangle.split.2x2"))
        count.identifier = .init("montage.panels")
        count.setAccessibilityLabel("Number of panels")
        count.segmentDistribution = .fillEqually
        count.controlSize = .small
        count.target = self; count.action = #selector(countChanged)
        wide(count)
        let help = NSTextField(wrappingLabelWithString: "Auto chooses the panel count from distinct subjects and available detail. Select 1–5 for a fixed grid.")
        help.font = .systemFont(ofSize: 11); help.textColor = .secondaryLabelColor
        wide(help)
        regenerate.identifier = .init("montage.regenerate")
        regenerate.target = self; regenerate.action = #selector(regenerateClicked)
        wide(regenerate)
        keep.identifier = .init("montage.keepLayout")
        keep.toolTip = "Keep panel sizes and positions when browsing. Reframe subjects for each photo. New layout replaces the grid."
        keep.target = self; keep.action = #selector(keepChanged)
        addArrangedSubview(keep)
        extraCloseUps.identifier = .init("montage.extraCloseUps")
        extraCloseUps.addItems(withTitles:["Close-ups · Follow profile","Close-ups · Balanced","Close-ups · Prefer close","Extra close-ups · Off"])
        extraCloseUps.setAccessibilityLabel("Extra close-ups")
        extraCloseUps.toolTip = "Prefer close gives a distinct detail more room in Detailed and Study. Keeps the same context width and native resolution limits."
        extraCloseUps.target = self; extraCloseUps.action = #selector(extraCloseUpsChanged)
        wide(extraCloseUps)
        flip.identifier = .init("montage.flipped")
        flip.target = self; flip.action = #selector(flipChanged)
        addArrangedSubview(flip)
        addArrangedSubview(heading("Reflections", symbol: "rectangle.split.2x1"))
        reflection.addItems(withTitles: ["Edges only", "Auto · protect subject", "Left to right", "Top to bottom", "Four-way mirror", "Follow profile"])
        reflection.identifier = .init("montage.reflection")
        reflection.setAccessibilityLabel("Reflection in the first panel")
        reflection.toolTip = "Fold the first panel in a collage. Auto looks for space beside the subject and falls back to edges."
        reflection.target = self
        reflection.action = #selector(reflectionChanged)
        wide(reflection)
        mirrorMargins.identifier = .init("montage.mirrorContextMargins")
        mirrorMargins.toolTip = "Fill empty space in Sequence and Story with reflected image edges."
        mirrorMargins.target = self
        mirrorMargins.action = #selector(marginsChanged)
        addArrangedSubview(mirrorMargins)
        sharp.identifier = .init("montage.sharpReflections")
        sharp.toolTip = "Keep reflected margins at full brightness and sharpness."
        sharp.target = self
        sharp.action = #selector(sharpChanged)
        addArrangedSubview(sharp)
        addArrangedSubview(heading("Seams", symbol: "line.3.horizontal.decrease"))
        seam.identifier = .init("montage.softness")
        wide(seam)
        curved.identifier = .init("montage.curved")
        curved.target = self; curved.action = #selector(curvedChanged)
        addArrangedSubview(curved)
        addArrangedSubview(heading("Scene analysis", symbol: "viewfinder"))
        pose.identifier = .init("montage.pose")
        pose.target = self; pose.action = #selector(poseChanged)
        addArrangedSubview(pose)
        context.identifier = .init("montage.context")
        context.target = self; context.action = #selector(contextChanged)
        addArrangedSubview(context)
        update(options, available: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func update(_ next: MontageOptions, available: Bool) {
        options = next
        count.selectedSegment = min(5, max(0, next.panels))
        count.isEnabled = available
        regenerate.isEnabled = available
        keep.state = next.keepLayout == true ? .on : .off
        extraCloseUps.selectItem(at: next.addsCloseUps ? (next.preferCloseUps.map { $0 ? 2 : 1 } ?? 0) : 3)
        extraCloseUps.isEnabled = available && next.panels <= 1
        reflection.selectItem(at: next.reflection.flatMap { MontageOptions.Reflection.allCases.firstIndex(of: $0) } ?? MontageOptions.Reflection.allCases.count)
        mirrorMargins.state = next.mirrorContextMargins == true ? .on : .off
        sharp.state = next.sharpReflections == true ? .on : .off
        flip.state = next.flipped ? .on : .off
        curved.state = next.curved ? .on : .off
        seam.set(next.softness)
        pose.state = next.pose ? .on : .off
        context.state = next.context ? .on : .off
    }

    private func wide(_ item: NSView) {
        addArrangedSubview(item)
        item.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }

    private func heading(_ title: String, symbol: String) -> NSStackView {
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .systemTeal
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        return NSStackView(views: [icon, label])
    }

    private func change(_ edit: (inout MontageOptions) -> Void) {
        let previous = options
        edit(&options)
        if options != previous { onChange?(options) }
    }
    @objc private func countChanged() { change { $0.panels = count.selectedSegment } }
    @objc private func keepChanged() { change { $0.keepLayout = keep.state == .on } }
    @objc private func extraCloseUpsChanged() {
        let index = extraCloseUps.indexOfSelectedItem
        change {
            $0.extraCloseUps = index != 3
            $0.preferCloseUps = index == 0 || index == 3 ? nil : index == 2
        }
    }
    @objc private func reflectionChanged() {
        let modes = MontageOptions.Reflection.allCases
        let index = reflection.indexOfSelectedItem
        guard (0...modes.count).contains(index) else { return }
        change { $0.reflection = index == modes.count ? nil : modes[index] }
    }
    @objc private func marginsChanged() { change { $0.mirrorContextMargins = mirrorMargins.state == .on } }
    @objc private func sharpChanged() { change { $0.sharpReflections = sharp.state == .on } }
    @objc private func flipChanged() { change { $0.flipped = flip.state == .on } }
    @objc private func curvedChanged() { change { $0.curved = curved.state == .on } }
    @objc private func poseChanged() { change { $0.pose = pose.state == .on } }
    @objc private func contextChanged() { change { $0.context = context.state == .on } }
    @objc private func regenerateClicked() { onRegenerate?() }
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

private final class SmartZoomTabs: NSSegmentedControl {
    override func draw(_ dirtyRect: NSRect) {
        guard segmentCount > 0 else { return }
        let width = bounds.width / CGFloat(segmentCount)
        for i in 0..<segmentCount {
            let selected = i == selectedSegment
            let text = NSAttributedString(string: label(forSegment: i) ?? "", attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: selected ? .semibold : .regular),
                .foregroundColor: selected ? NSColor.labelColor : NSColor.secondaryLabelColor
            ])
            let x = CGFloat(i) * width
            text.draw(at: CGPoint(x: x + (width-text.size().width)/2, y: (bounds.height-text.size().height)/2))
            if selected {
                NSColor.systemTeal.setFill()
                NSRect(x: x+3, y: isFlipped ? bounds.height-2 : 0, width: width-6, height: 2).fill()
            }
        }
    }
}
