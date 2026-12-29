import SwiftUI
import AppKit
import EverythingSearchUI
import PDFKit
import SlotModel
import HomeChrome
import HomeEverything
import HomeScreenKit
import InfoPanelKit
import LoupeInspector
import LoupeCore
import LoupeRender
import MouseContract
import MouseClient
import SettingsKit
import StashKitUI
import UniformTypeIdentifiers

/// One viewer window: owns its `ViewerSession` and lays out the stats status, the viewer and the thumbnail strip
/// inside it. Windowed, the status sits above the viewer (the viewer shrinks to make room); in native full
/// screen the viewer fills the window and the status floats over its top edge. The thumbnail strip floats over the
/// viewer's bottom edge, except windowed with `strip-window=beside`, where the viewer ends at the strip's top. The info
/// panel (`⌘I`, M4a spec §3) floats at the viewer's top right while it is open.
@MainActor final class ViewerWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    let session: ViewerSession
    let viewerView: ViewerView
    let scene55 = WindowScene55()
    var zoomTransit: ZoomTransit { scene55.transit }
    private lazy var surfaceColour = SurfaceColourPreview { [weak self] on in
        self?.viewerView.setColourBypass(on)
    }
    private let activeViewerContent = ActiveViewerContent()
    var pdfReader: PDFReaderView? { activeViewerContent.pdfReader }
    private var hasCustomViewer: Bool { comparisonView != nil || pdfReader != nil }
    private var comparisonView: PhotoComparisonView? { activeViewerContent.comparisonView }
    var isShowingComparison: Bool { activeViewerContent.isComparison }
    /// The app's viewer windows; set when added. The one whose `active` this is remembers full screen.
    weak var registry: WindowRegistry?
    private let statsBar = StatsBar()
    /// The key toast's column (`toast-position`): one of these is active.
    private let keyToastLeft: NSLayoutConstraint
    private let keyToastCenter: NSLayoutConstraint
    private let keyToastRight: NSLayoutConstraint
    /// The toast's rows: at the top under the bar or at the window's top, at the bottom over the bar or the strip.
    private let keyToastBelowBar: NSLayoutConstraint
    private let keyToastAtTop: NSLayoutConstraint
    private let keyToastAboveStrip: NSLayoutConstraint
    private var folderSlots: ViewerSlotsController?
    private let viewerLeading: NSLayoutConstraint
    private let viewerTrailing: NSLayoutConstraint
    private var slotInsets = ViewerSlotLayout.Insets.zero
    private let strip: StripController
    var filmstripHidden: Bool { strip.view.isHiddenOrHasHiddenAncestor && !strip.isShown }
    private let loadingIndicator = LoadingIndicator()
    /// Over the viewer while the photo navigated to cannot be shown yet (`switch-preview`, `ViewerSession.standIn`).
    private let standInView = SwitchStandInView()
    private let warningsOverlay = ConfigWarningsOverlay()
    private let cheatSheet = CheatSheetView()
    private var keyThatClosedCheatSheet: UInt16?
    /// What `S`, `A` and their ⇧ forms just did, at the bottom centre.
    private let toast = ToastView()
    private let montageCue = MontageCue()
    private var clockTask: Task<Void, Never>?
    private var cueTask: Task<Void, Never>?
    private var transportPlaying = false
    private var announcedPlaying = false
    /// The Stash WebUI over the viewer (Stash spec §2.1); nil until first shown, dropped when its settings change.
    private var stash: StashLibrary?
    private var stashPicks = StashPickGate()
    /// File › Back (⌘[) goes back to this Home tab: what is shown was opened from it (Home spec §2.1).
    private var returnsTo: HomeTab? {
        didSet { updateBackButton() }
    }
    /// The Home tab a gallery being entered returns to (Recent when a Recent card opened it).
    private var galleryReturn = HomeTab.stash
    private var webImageViewer: WebImageViewer?
    private var webImageActionsView: WebImageActionsView?
    private var photosTask: Task<Void, Never>?
    private var photosObservation: (any PhotosChangeObservation)?
    private var photosAlbum: String?
    private var photosGeneration = 0
    private var photosIsVisible = true
    private var playbackVisible = false
    private var fileHistoryCoveredByHome = false
    private var replacingViewerContentForHistory = false
    private(set) var isTabOverviewVisible = false
    private var playbackActive = false
    private let photoShow = PhotoShowController()
    private var observesPhotoShowMenus = false
    private var embeddedPlayback: EmbeddedPlayback?
    private var playbackStripLayout = PlaybackTransportLayout(height: 0)
    private var photosNeedsRefresh = false
    private var photosWantedAsset: String?
    private var photosPendingOpen = false
    private var photosPendingRestore = false
    private var photosPendingView: SavedView?
    private let photosLibrary: any PhotosLibraryAccess
    private let photosSorts: PhotosSortStore
    private let thumbnails: ThumbnailStore
    /// The Stash gallery last entered from this tab's Stash, or stepped to in its list, and its folder (or zip): the tab
    /// shows that gallery while it is in that folder (another open leaves it).
    private var stashGallery: (id: String, folder: URL)?
    /// The Stash list the gallery on screen was opened from, at its place in it (Recent keeps it).
    private var stashList: StashGalleryListContext?
    /// Asked before a gallery clicked in this tab's Stash is opened: true when it was handled elsewhere (the registry
    /// switched to a tab showing it), and this tab stays on Stash.
    var onStashPick: ((StashGalleryPick) -> Bool)?
    private let positions: FolderPositions
    /// The app's per-folder values, which `S` and `A` write for this window's folder.
    private let folderSettings: FolderSettings
    /// The folder of the photo on screen (standardized), whose values the window's scaling takes; nil before the
    /// first photo, and then `S`, `⇧S`, `A`, `⇧A` do nothing.
    private var folder: URL?
    /// `folderSettings.values(for: folder)` as of the last recompute, less what `Config.applying` refused: what the
    /// stats line marks ` · folder` and what `⇧S` saves.
    private var folderValues: [String: String] = [:]
    /// loupe.conf with the folder's values on top (folder settings spec §7): what this window scales with. Recomputed
    /// when the folder changes, on `.settingsChanged` and on `.folderSettingsChanged`.
    private var activeSetup: ViewingProfile?
    private var profileEdited = false
    private var sharedTransition: String?
    private var sharingSetup: Bool { activeSetup != nil }
    private var visionPlayback: Bool?
    private var priorityDrafts: [String: [String: String]] = [:]
    private var sceneDrafts: [String: CameraRecipe.Priorities] = [:]
    private var cameraDrafts: [String: [String: String]] = [:]
    private(set) var effectiveConfig = Settings.shared.config.applyingProfileCamera([:])
    /// The tab's own zoom choices (the zoom keys, the zoom menu; owner, 2026-10-28): over the folder's values for any
    /// folder the tab shows, until it closes; `⌥L` writes them for the folder (`rememberZoom`).
    private var tabZoomValues: [String: String] = [:]
    /// The folder entries already reported as refused, so a recompute does not print them again.
    private static var reportedRejections: Set<String> = []
    /// The warnings the overlay last showed, so a settings push that changes nothing does not bring a dismissed box back.
    private var shownWarnings: [String] = []
    private let warningsBelowBar: NSLayoutConstraint
    private let warningsAtTop: NSLayoutConstraint
    private let viewerAtTop: NSLayoutConstraint
    /// The pan pills' top: below the toolbar in a window, the container's top in full screen.
    private let pillsAtTop: NSLayoutConstraint
    private let viewerAboveStrip: NSLayoutConstraint
    private var readingAvoidsPinnedStrip = false
    private var unseenNameFilter: (parent: URL, text: String)?
    private let viewerAtBottom: NSLayoutConstraint
    private let stripAtBottom: NSLayoutConstraint
    private let statsAtTop: NSLayoutConstraint
    private let viewerAtScreenTop: NSLayoutConstraint
    private let pillsAtScreenTop: NSLayoutConstraint
    /// What the toolbar's buttons do.
    private lazy var viewerActions = ViewerToolbarController.Actions(
        back: { [weak self] in self?.goBack(nil) },
        step: { [weak self] step in self?.performViewerAction(step < 0 ? .previous : .next) },
        zoom: { [weak self] action in self?.performViewerAction(action) },
        colour: { [weak self] action in self?.performViewerAction(action) },
        setValue: { [weak self] key, value in self?.setColourValue(key, value) },
        stats: { [weak self] in self?.toggleStats() },
        strip: { [weak self] in self?.strip.togglePin() },
        info: { [weak self] in self?.toggleInfoPanel(nil) },
        smartZoom: { [weak self] in self?.folderSlots?.showSmartZoom() },
        statusAction: { [weak self] action in self?.performStatusAction(action) },
        statusChoices: { [weak self] in self?.statusChoices() ?? .init() },
        comparisonChoices: { [weak self] in self?.comparisonChoices ?? (nil, false, false) },
        selectForComparison: { [weak self] in self?.selectForComparison(nil) },
        compareWithSelected: { [weak self] in
            // The toolbar's native menu restores its window when tracking ends.
            DispatchQueue.main.async { [weak self] in self?.compareWithSelectedPhoto(nil) }
        },
        neighbors: NeighborOverview.enabled ? { [weak self] in
            self?.toggleNearbyPhotos()
        } : nil,
        montage: { [weak self] action in self?.performMontageAction(action) })
    private lazy var viewerToolbar = ViewerToolbarController(actions: viewerActions)
    private let windowToolbarController = WindowToolbarController()
    private var isFullScreen = false
    private var isEnteringFullScreen = false
    /// Full screen: AppKit reveals the toolbar together with the menu bar and window controls;
    /// `⌥⌘T` disables or enables the viewer's toolbar. Home pins the same native toolbar, as Photos does. The stats bar (`I`) is shown over the
    /// picture on its own.
    private var fullScreenToolbarOverride: Bool?
    private var fullScreenToolbar: Bool {
        get {
            if let fullScreenToolbarOverride { return fullScreenToolbarOverride }
            switch Settings.shared.config.fullScreenToolbar {
            case .shown: return true
            case .hidden: return false
            case .remember: return UserDefaults.standard.object(forKey: "fullScreenToolbar") as? Bool ?? true
            }
        }
        set {
            fullScreenToolbarOverride = newValue
            if Settings.shared.config.fullScreenToolbar == .remember { UserDefaults.standard.set(newValue, forKey: "fullScreenToolbar") }
        }
    }
    /// `⌥⌘T` in a window: the toolbar shown or hidden, in every window and across launches.
    private var windowToolbar: Bool {
        get { UserDefaults.standard.object(forKey: "viewerToolbar") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "viewerToolbar") }
    }
    private let windowedToolbarReveal = WindowToolbarRevealController(hideDelay: Chrome.Motion.duration(Chrome.Motion.hide))
    private var windowedToolbarPin: Bool?
    private var isExitingFullScreen = false
    private var windowedToolbarVisibility: ViewerToolbarVisibility {
        ViewerToolbarVisibility(.windowed(enabled: windowToolbar), pinOverride: windowedToolbarPin)
    }
    private var windowedToolbarWanted: Bool { windowedToolbarVisibility.wanted }
    private var fullScreenToolbarPin: Bool?
    /// Only viewer commands change the saved pin. File View pins the native host independently.
    private var toolbarPinnedOverride: Bool? {
        get { isFullScreen ? fullScreenToolbarPin : windowedToolbarPin }
        set {
            if isFullScreen {
                fullScreenToolbarPin = newValue
                missionSessions?.viewerToolbarPin = newValue.map {
                    .init(pinned: $0, tabsMode: appliedFullScreenTabs.rawValue)
                }
            } else { windowedToolbarPin = newValue }
        }
    }
    private var lastLayoutToolbarPinned: Bool?
    private var toolbarLayoutReconcileScheduled = false
    private var appliedFullScreenTabs = Settings.shared.config.fullScreenTabs
    private var fullScreenTabBarPinsToolbar: Bool {
        appliedFullScreenTabs == .shown && (missionSessions?.tabs.count ?? 1) > 1
    }
    private var toolbarVisibility: ViewerToolbarVisibility {
        if autoPanHidesPanels {
            // Leave the native sliding host installed. Toggling isVisible during
            // a full-screen reveal can strand its glass halfway through the fade.
            if isFullScreen {
                return ViewerToolbarVisibility(.fullScreen(enabled: preferredToolbarVisibility.wanted,
                                                          tabsPinToolbar: false), pinOverride: false)
            }
            return ViewerToolbarVisibility(.windowed(enabled: false), pinOverride: nil)
        }
        return preferredToolbarVisibility
    }

    // Temporary panel suppression during pan must not change the status choice
    // or make a pinned toolbar look unpinned to the Image Status command.
    private var preferredToolbarVisibility: ViewerToolbarVisibility {
        guard isFullScreen else { return windowedToolbarVisibility }
        return fullScreenToolbarVisibility(pinOverride: fullScreenToolbarPin)
    }
    private func fullScreenToolbarVisibility(pinOverride: Bool?) -> ViewerToolbarVisibility {
        let enabled = fullScreenToolbar
        // The workspace may arrive after willEnterFullScreen. Read the restored
        // choice here so either launch order works and an explicit Hide still wins.
        let saved = missionSessions?.viewerToolbarPin
        let remembered = enabled && saved?.tabsMode == appliedFullScreenTabs.rawValue ? saved?.pinned : nil
        return ViewerToolbarVisibility(.fullScreen(enabled: enabled, tabsPinToolbar: fullScreenTabBarPinsToolbar),
                                       pinOverride: pinOverride ?? remembered)
    }
    private var viewerToolbarPinned: Bool { toolbarVisibility.pinned }
    private var toolbarWanted: Bool { toolbarVisibility.wanted }
    /// What the window's toolbar was last told, so the system's slide-in in full screen is not pinned by telling it again.
    private var toolbarWasWanted = true
    /// Remembered like the windowed `statsMode`, for the next full screen.
    private var fullScreenStatus: Bool {
        get { UserDefaults.standard.bool(forKey: "fullScreenStatus") }
        set { UserDefaults.standard.set(newValue, forKey: "fullScreenStatus") }
    }
    /// The photo the status last spoke of, so only a move to another photo brings back a bar that hides by itself.
    private var lastNavigationKey = ""
    private static let statsModeKey = "statsMode"
    /// The first viewer window's frame autosave name.
    static let frameName = "LoupeViewer"
    private static let fullScreenKey = "fullScreen"
    /// The info panel is open, in every window and across launches (M4a spec §3.1).
    static let infoPanelKey = "infoPanelVisible"
    /// Set when the app starts quitting or the window closes: macOS leaves full screen while closing the window,
    /// and that exit is not the user's choice, so it must not clear the remembered flag.
    private var isTerminating = false

    /// The info panel (InfoPanelKit): shown, placed, dragged, resized and remembered by the package, the same in every
    /// window (`keyPrefix` `infoPanel`). Made with the window.
    private var infoPanel: InfoPanelController!
    /// The user wants the panel and this window reads for it (metadata, diagnostics); off: nothing read for it.
    private var infoActive = false
    /// Keeps the previous photo's File and Capture on screen until the new photo's are all known (`InfoPanelHold`), so a
    /// step swaps them at once; the timer ends a hold at its limit.
    private var infoHold = InfoPanelHold()
    private var infoHoldTimer: Timer?
    /// Selection/read lifetime is independent of AppKit presentation and diagnostics.
    private lazy var viewerMetadata: ViewerMetadataLoader = {
        let loader = ViewerMetadataLoader(thumbnails: thumbnails)
        loader.onChange = { [weak self] force in self?.updateInfoPanel(force: force) }
        return loader
    }()
    /// The panel's Diagnostics rows as of the last timer tick.
    private var diagnosticsRows: [InfoRow] = []
    /// The File and Display inputs the panel shows, so the session changes that alter neither (most frames of a pan)
    /// rebuild nothing.
    private var shownFile: InfoFileFacts?
    private var shownDisplay: InfoDisplayFacts?
    /// The 0.5 s refresh of the panel's Diagnostics and Display; exists only while the panel is open and the window
    /// can be seen (CPU at rest stays ~0).
    private var diagnosticsTimer: Timer?
    /// Set when the window closes: a late notification (a full-screen exit finishing) must not restart the
    /// timer or the frame recording.
    private var isClosed = false
    private let compactTab = CompactTabPreview()
    private var compactPictureID: String?
    private var compactPictureTask: Task<Void, Never>?
    private var compactPictureRequest: CompactPictureRequest?
    private var compactPictureRefreshScheduled = false

    private enum CompactPictureRequest: Equatable, Sendable {
        case folder(URL)
        case files([URL], applyingOrientation: Bool)
    }
    private let recentOpen = RecentCardOpens()
    private var recentViewerMembership: (visit: UUID, generation: Int)?
    private var dropOpen: Task<Void, Never>?
    /// Observers of this window's notifications, removed when it closes.
    private var windowObservers: [NSObjectProtocol] = []
    /// The `background` the window and the viewer show, so a reload that leaves it alone touches neither.
    private var appliedBackground = Settings.shared.config.background
    /// The resampling keys the viewer draws with, so a reload that leaves them alone does not redraw.
    private var appliedResampling: ResampleSettings
    /// The transparency keys the viewer draws with (`background` included, for `transparency=background`).
    private var appliedTransparency = TransparencySettings(config: Settings.shared.config)

    /// Persisted in `UserDefaults`; compact unless the user chose otherwise.
    private var statsMode: StatsMode {
        get { StatsMode.stored(UserDefaults.standard.string(forKey: Self.statsModeKey)) }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Self.statsModeKey) }
    }

    init(cache: ImageCache<MetalPyramidLoader>, thumbnails: ThumbnailStore, thumbnailsReady: Task<Void, Never>?,
         positions: FolderPositions, folderSettings: FolderSettings, recent: RecentStore?,
         photosLibrary: any PhotosLibraryAccess = PhotosLibrary.shared, photosSorts: PhotosSortStore? = nil) {
        self.photosLibrary = photosLibrary
        self.photosSorts = photosSorts ?? .shared
        self.positions = positions
        self.folderSettings = folderSettings
        self.thumbnails = thumbnails
        session = ViewerSession(cache: cache, thumbnails: thumbnails, thumbnailsReady: thumbnailsReady,
                                positions: positions, photosLibrary: photosLibrary)
        session.recent = recent
        // No photo yet, so no folder: the effective config is loupe.conf's.
        appliedResampling = ResampleSettings(config: Settings.shared.config)
        viewerView = ViewerView(session: session, resampling: appliedResampling)
        strip = StripController(session: session, store: thumbnails, photosLibrary: photosLibrary)
        // The content runs under the title bar and the toolbar Home brings, as Home's grid does; the viewer's parts hold to
        // `contentLayoutGuide` (the area below them), so under a bare title bar they stand where they always stood.
        let window = ViewerWindow(contentRect: Self.initialFrame(),
                                  styleMask: [.titled, .resizable, .closable, .miniaturizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
        window.toolbarStyle = .unified
        window.titlebarAppearsTransparent = false
        window.titleVisibility = .hidden
        window.title = "Loupe"
        window.collectionBehavior = .fullScreenPrimary
        window.tabbingMode = .disallowed
        window.minSize = NSSize(width: 320, height: 240)
        window.backgroundColor = NSColor(cgColor: Settings.shared.config.background.cgColor)
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true

        let container = ViewerContainerView()
        window.contentView = container
        let top = (window.contentLayoutGuide as! NSLayoutGuide).topAnchor
        viewerView.translatesAutoresizingMaskIntoConstraints = false
        statsBar.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(viewerView)
        container.addSubview(standInView)   // right over the picture, under everything else
        container.addSubview(statsBar)   // above the viewer in z-order, including the full-screen overlay
        // Above both: as a sibling over the viewer it wins its hit tests, so the viewer's hand cursor and cursor
        // autohide leave it alone (`isMouseOverPicture`).
        container.addSubview(strip.view)
        // The pan position pills: over the strip (and its capsule, `strip.attach`) and the info panel, at the window's
        // edge, under the toast and the cheat sheet; takes no clicks.
        container.addSubview(viewerView.panIndicatorsView)
        // The info panel goes between the bar and the strip while it is shown (`makeInfoPanel`).
        // Over the strip: in the viewer's bottom-right corner, lifted above the band, which covers the viewer's
        // bottom while it floats (and is on screen whenever the strip just jumped).
        container.addSubview(loadingIndicator)
        // Over the strip too, centred above it; takes no clicks.
        container.addSubview(toast)
        montageCue.isHidden = true
        montageCue.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(montageCue)
        NSLayoutConstraint.activate([
            montageCue.centerXAnchor.constraint(equalTo: viewerView.centerXAnchor),
            montageCue.bottomAnchor.constraint(equalTo: strip.view.topAnchor, constant: -16),
            montageCue.widthAnchor.constraint(equalToConstant: 52),
            montageCue.heightAnchor.constraint(equalToConstant: 46)
        ])
        // Over everything, top centre; the sibling's hit test passes every click outside the box through.
        container.addSubview(warningsOverlay)
        // Over everything, the whole window: while open it takes every click (see CheatSheetView).
        container.addSubview(cheatSheet)
        warningsBelowBar = warningsOverlay.topAnchor.constraint(equalTo: statsBar.bottomAnchor, constant: 8)
        warningsAtTop = warningsOverlay.topAnchor.constraint(equalTo: top, constant: 8)
        let overlayWidth = warningsOverlay.widthAnchor.constraint(lessThanOrEqualToConstant: 640)
        let overlayFits = warningsOverlay.widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor, constant: -32)
        let overlayShort = warningsOverlay.heightAnchor.constraint(lessThanOrEqualTo: container.heightAnchor, constant: -100)
        viewerLeading = viewerView.leadingAnchor.constraint(equalTo: container.leadingAnchor)
        viewerTrailing = viewerView.trailingAnchor.constraint(equalTo: container.trailingAnchor)
        viewerAtTop = viewerView.topAnchor.constraint(equalTo: top)
        pillsAtTop = viewerView.panIndicatorsView.topAnchor.constraint(equalTo: top)
        viewerAboveStrip = viewerView.bottomAnchor.constraint(equalTo: strip.view.topAnchor)
        viewerAtBottom = viewerView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        stripAtBottom = strip.view.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        statsAtTop = statsBar.topAnchor.constraint(equalTo: top)
        viewerAtScreenTop = viewerView.topAnchor.constraint(equalTo: container.topAnchor)
        pillsAtScreenTop = viewerView.panIndicatorsView.topAnchor.constraint(equalTo: container.topAnchor)
        keyToastLeft = toast.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 26)
        keyToastCenter = toast.centerXAnchor.constraint(equalTo: container.centerXAnchor)
        keyToastRight = toast.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -26)
        keyToastBelowBar = toast.topAnchor.constraint(equalTo: statsBar.bottomAnchor, constant: 8)
        keyToastAtTop = toast.topAnchor.constraint(equalTo: top, constant: 12)
        keyToastAboveStrip = toast.bottomAnchor.constraint(equalTo: strip.view.topAnchor, constant: -12)
        NSLayoutConstraint.activate([
            viewerLeading, viewerTrailing,
            viewerView.panIndicatorsView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            viewerView.panIndicatorsView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            viewerView.panIndicatorsView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            statsAtTop,
            statsBar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            statsBar.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            strip.view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            strip.view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stripAtBottom,
            warningsOverlay.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            overlayWidth, overlayFits, overlayShort,
            standInView.leadingAnchor.constraint(equalTo: viewerView.leadingAnchor),
            standInView.trailingAnchor.constraint(equalTo: viewerView.trailingAnchor),
            standInView.topAnchor.constraint(equalTo: viewerView.topAnchor),
            standInView.bottomAnchor.constraint(equalTo: viewerView.bottomAnchor),
            loadingIndicator.trailingAnchor.constraint(equalTo: viewerView.trailingAnchor, constant: -12),
            loadingIndicator.bottomAnchor.constraint(equalTo: strip.view.topAnchor, constant: -10),
            toast.widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor, constant: -32),
            cheatSheet.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            cheatSheet.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            cheatSheet.topAnchor.constraint(equalTo: top),
            cheatSheet.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        window.initialFirstResponder = viewerView
        window.center()
        super.init(window: window)
        NotificationCenter.default.addObserver(self, selector: #selector(syncMontagePreferences),
                                               name: MontageOptions.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(personMasksReady(_:)),
                                               name: ThumbnailStore.personMasksReady, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(cameraLabelsChanged(_:)),
                                               name: ThumbnailStore.passiveLabelsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshCameraLabels),
                                               name: LibraryCommands.analysisCompleted, object: nil)
        session.onActionsReady = { [weak self] url in self?.viewerView.actionsReady(for:url) }
        compactTab.onPictureChanged = { [weak self] in self?.registry?.scheduleMissionTabRefresh() }
        session.pilotLimitsThumbnails = useDirectFolders
        if let remembered = Settings.detectorPreferences.dictionary(forKey: SmartZoomState.preferenceKey) as? [String: String] {
            session.smartZoom = SmartZoomState(restoring: remembered)
            tabZoomValues["smart-zoom"] = session.smartZoom.mode.rawValue
        }
        if MissionWorkspace.contextEditorEnabled {
            let defaults = Settings.detectorPreferences
            let name = defaults.string(forKey: ViewingProfile.activeKey)
                ?? effectiveConfig.selectedCameraProfile?.name ?? "Vision"
            let setup = loadProfile(name)
            installSetup(setup)
            viewerView.onContextPreference = { [weak self] in self?.publishSetup() }
        }
        viewerToolbar.onQuickTuning = { [weak self] tuning in
            guard let self else { return }
            var options = viewerView.montageOptions
            options.tuning = tuning
            applyMontageOptions(options)
        }
        viewerToolbar.onQuickTuningPreview = { [weak self] tuning in
            guard let self else { return }
            var options = viewerView.montageOptions
            options.tuning = tuning
            updateMontageOptions(options)
        }
        viewerToolbar.updateQuickTuning(viewerView.montageOptions.tuning)
        if MissionWorkspace.contextEditorEnabled {
            refreshDirectorToolbar()
            viewerToolbar.director.change = { [weak self] parameter, value in
                guard let self else { return }
                var next = viewerView.contextSettings
                next.adjustDirector(parameter,value:value)
                guard next != viewerView.contextSettings else { return }
                pausePhotoShowForInput()
                viewerView.configureContext(next)
            }
            viewerToolbar.director.profiles = { [weak self] in
                ["Vision"] + (self?.effectiveConfig.detectorSetup.modes.map(\.name) ?? [])
            }
            viewerToolbar.director.selectProfile = { [weak self] name in
                self?.setDetector(name == "Vision" ? nil : name)
            }
            viewerToolbar.director.edit = { [weak self] in self?.editDirectorFromToolbar() }
            viewerToolbar.onContext = { [weak self] index in
                guard let self else { return }
                pausePhotoShowForInput()
                if index == ContextSettings.classic {
                    viewerView.toggleDirector()
                } else {
                    viewerView.setPhotoContext(index)
                }
            }
            viewerView.contextChanged = { [weak self] _ in
                self?.refreshDirectorToolbar()
                if let self { viewerToolbar.updateCollage(viewerView.montageOptions, available: montageAvailable) }
                self?.singleCaption = nil
                self?.syncTransport()
                self?.applyContextStatus()
                self?.folderSlots?.refreshContext()
            }
            viewerView.contextOptionsChanged = { [weak self] in
                guard let self else { return }
                refreshDirectorToolbar()
                self.folderSlots?.refreshContext()
            }
            viewerView.contextReportChanged = { [weak self] report in
                guard let self else { return }
                self.folderSlots?.refreshContextReadout(report)
                applyContextStatus()
            }
        }
        viewerToolbar.onCollageChange = { [weak self] options in self?.applyMontageOptions(options) }
        viewerToolbar.updateCollage(viewerView.montageOptions, available: montageAvailable)
        viewerToolbar.onZoomModesChange = { [weak self] old, new in
            guard let self else { return }
            windowToolbarController.replaceItem(old, with: new, source: viewerToolbar.nsToolbar)
        }
        viewerToolbar.attach(to: window)
        windowToolbarController.show(viewerToolbar.nsToolbar)
        window.toolbar = windowToolbarController.toolbar
        NotificationCenter.default.addObserver(self, selector: #selector(updateFileToolbarMode),
            name: .missionToolbarStyleChanged, object: nil)
        toolbarWasWanted = windowToolbar
        windowToolbarController.toolbar.isVisible = toolbarWasWanted

        session.onChange = { [weak self] in self?.sessionDidChange() }
        session.onContextLeadSelection = { [weak self] url in self?.autoPhoto = url }
        session.onMotionFrame = { [weak self] in self?.motionFrameDidChange() }
        session.onFolderMembershipChange = { [weak self] folder in
            guard let self else { return }
            recentViewerMembership = nil
            self.folderSlots?.refreshFolderCoverage(folder)
        }
        session.projectLongImageHeight = { [weak self] height in
            guard let self, let window = self.window else { return height }
            let inset = self.pendingPinnedStripInset * window.backingScaleFactor
            return max(0, height - inset.rounded())
        }
        viewerView.neuralUpscale.folderSettings = folderSettings
        viewerView.neuralUpscale.onChange = { [weak self] in
            guard let self, !isClosed else { return }
            viewerView.upscaleDidChange()
            updateStatus()
        }
        session.onSourceStep = { [weak self] step, atBoundary in
            guard let self, let viewer = self.webImageViewer else { return false }
            return viewer.step(step, atBoundary: atBoundary, completed: self.webPageCompletion(for: viewer))
        }
        windowObservers.append(NotificationCenter.default.addObserver(
            forName: WebImagesPreferences.changed, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.webImagesPreferencesChanged() }
        })
        windowObservers.append(NotificationCenter.default.addObserver(
            forName: WebImagesPreferences.originalPrefetchChanged, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateWebImageViewer() }
        })
        session.cellPicture = { [weak self] in self?.strip.cellPicture(for: $0) }
        // A Stash list step: the tab now shows that gallery (`tabFacts`).
        session.onListFolder = { [weak self] id, folder in
            guard let self else { return }
            self.stashGallery = id.map { ($0, folder.standardizedFileURL) }
            if let id { self.recordRecentGallery(id: id, at: folder) }
        }
        session.onFolderLabel = { [weak self] in
            if Settings.shared.config.folderToast { self?.toast.show($0) }
        }
        session.onSpreadRefusal = { [weak self] refusal in
            // Only right after `D`: the pair it showed was taken back once the other page's header was in.
            guard let self, let at = self.spreadKeyTime, ProcessInfo.processInfo.systemUptime - at < 2 else { return }
            self.toast.show(SpreadKeys.toast(on: true, refusal: refusal))
        }
        windowedToolbarReveal.onVisibilityChange = { [weak self] in self?.applyStatsLayout() }
        windowedToolbarReveal.trackingNumbers = { [weak self] in self?.viewerToolbar.trackingNumbers ?? false }
        viewerToolbar.onNumbersClosed = { [weak self] in self?.windowedToolbarReveal.interactionEnded() }
        viewerView.onTrackballRing = { [weak self] direction, time, complete in
            self?.trackballInput(ring: true, direction: direction, at: time, complete: complete)
        }
        viewerView.onToggleToolbarPin = { [weak self] in self?.toggleToolbarPin() }
        viewerView.onShowToolbar = { [weak self] in self?.setViewerToolbar($0, pinInFullScreen: true) }
        viewerView.onShowStrip = { [weak self] in self?.strip.setStripVisibility($0) }
        viewerView.onToggleStats = { [weak self] in self?.toggleStats() }
        viewerView.onDoubleTapStatus = { [weak self] in self?.toggleTrackpadStatus() }
        viewerView.onToggleStrip = { [weak self] in self?.strip.togglePin() }
        viewerView.onToggleStripPlacement = { [weak self] in self?.strip.togglePlacement() }
        viewerView.onToggleCheatSheet = { [weak self] in self?.toggleCheatSheet() }
        viewerView.onScalingKey = { [weak self] in self?.scalingKey($0) ?? false }
        viewerView.onColourKey = { [weak self] in self?.colourKey($0) ?? false }
        viewerView.onRendererWarning = { [weak self] in self?.toast.show($0) }
        viewerView.onEffectKey = { [weak self] in self?.effectKey($0) ?? false }
        viewerView.onZoomKey = { [weak self] in self?.zoomKey($0) ?? false }
        viewerView.onSpreadKey = { [weak self] in self?.spreadKey($0) ?? false }
        viewerView.onPointerPageChanged = { [weak self] in self?.updateInfoPanel() }
        viewerView.onPanIndicatorKey = { [weak self] in self?.panIndicatorKey($0) ?? false }
        viewerView.onToggleInfoPanel = { [weak self] in self?.toggleInfoPanel(nil) }
        viewerView.onToggleSubjects = { [weak self] in self?.toggleSubjects(nil) }
        viewerView.subjectOverlayView.source = { [weak self] url in
            self?.subjectOverlaySource(url) ?? .init(boxes: nil, chain: [], note: nil)
        }
        viewerView.subjectOverlayView.onSettled = { [weak self] url, transform in self?.lookAtCrop(url, transform) }
        viewerView.onTabAction = { [weak self] in self?.tabAction($0) }
        viewerView.onUnseenNavigation = { [weak self] direction in
            guard let self, canNavigateUnseen else { return false }
            viewerView.cancelPhotoTransition()
            let filter = unseenNameFilter.flatMap { scope in
                session.playlist?.current.deletingLastPathComponent().quicklyStandardized == scope.parent ? scope.text : nil
            }
            strip.navigateToUnseen(direction, nameFilter: filter) { [weak self] in self?.toast.show($0) }
            return true
        }
        viewerView.isCovered = { [weak self] in self?.isShowingHome ?? false }
        viewerView.usesDefaultLongImageSpace = { Settings.shared.inputMap.usesDefaultSpace }
        viewerView.isLongImageInputBlocked = { [weak self] in
            guard let self else { return true }
            return isTabOverviewVisible || replacingViewerContentForHistory || embeddedPlayback?.hasRemotePicture == true
        }
        viewerView.setLongImageReading(enabled: effectiveConfig.longImageReading, overlap: effectiveConfig.longImageOverlap / 100)
        viewerView.subjectPanEnabled = effectiveConfig.subjectPanDetents
        applyPhotoTransition(effectiveConfig)
        viewerView.cinematicConfiguration = Self.cinematicConfiguration(effectiveConfig)
        configurePhotoShow()
        viewerView.canRecordFileViews = { [weak self] in
            guard let self else { return false }
            return (registry == nil || playbackVisible)
                && !fileHistoryCoveredByHome && !isTabOverviewVisible && !replacingViewerContentForHistory
        }
        viewerView.onAdjust = { [weak self] key, step, steps in self?.adjust(key: key, step: step, steps: steps) }
        viewerView.onToast = { [weak self] text in self?.toast.show(text) }
        viewerView.onTransportChange = { [weak self] in self?.syncTransport() }
        viewerView.onSmartZoomChanged = { [weak self] in
            guard let self else { return }
            self.folderSlots?.refreshSmartZoom()
            viewerToolbar.updateMontage(playing: viewerView.cameraPlaying, transitions: effectiveConfig.photoTransition != .off)
            viewerToolbar.updateCollage(viewerView.montageOptions, available: montageAvailable)
        }
        viewerView.onSubjectZoom = { [weak self] url in self?.askSubjectZoom(url) }
        viewerView.onCinematicSubjectsRequested = { [weak self] visit, urgent in
            self?.askCinematicSubjects(visit, urgent: urgent)
        }
        // The folder of the photo asked about, not the window's: a folder step takes the new folder's rules.
        session.zoomRules = { [weak self] url in
            let config = self?.folderConfig(url.deletingLastPathComponent()).config ?? Settings.shared.config
            var rules = ZoomRules(config: config)
            if let profile = config.selectedCameraProfile,
               let value = self?.cameraDrafts[profile.name]?["cinematic-final-crop"] ?? profile.camera["cinematic-final-crop"],
               let percent = Int(value) { rules.finalCrop = percent }
            switch self?.session.smartZoom.mode ?? config.smartZoomMode {
            case .off: rules.pan = config.stepPan == .center ? .center : .keep; rules.stepZoom = .keep
            case .pan: rules.pan = .subject; rules.stepZoom = .keep
            case .frame: rules.pan = .subject; rules.stepZoom = .subject
            }
            return rules
        }
        session.subjectBoxes = { [weak self] url in
            guard let self else { return nil }
            // A pair's layout is both pages: one page's boxes would frame the wrong spot.
            guard session.currentPages?.second == nil else { return nil }
            return SubjectFinder.boxes(for: url, applied: session.appliesOrientation, setup: effectiveConfig.detectorSetup)
        }
        viewerView.subjectPanBoxes = { [weak self] url, image in
            guard let self else { return nil }
            return SubjectFinder.boxes(for: url, matching: image, applied: session.appliesOrientation,
                                       setup: effectiveConfig.detectorSetup)
        }
        session.askSubjectsNow = { [weak self] url, image, orientation, done in
            guard let self, subjectAnalysis != .off, session.currentPages?.second == nil else { return false }
            subjects.request(url, image: image, orientation: orientation, applied: session.appliesOrientation,
                             setup: effectiveConfig.detectorSetup, ahead: false, urgent: true, pose: montageNeedsPose) { _ in done() }
            return true
        }
        session.spreadRules = { [weak self] url in
            SpreadRules(config: self?.folderConfig(url.deletingLastPathComponent()).config ?? Settings.shared.config)
        }
        viewerView.isCheatSheetOpen = { [weak cheatSheet] in cheatSheet?.isOpen ?? false }
        cheatSheet.onClose = { [weak self] in self?.setCheatSheet(open: false) }
        strip.attach(to: container)
        makeInfoPanel(in: container)
        let folderSlots = ViewerSlotsController(container: container, above: strip.view, session: session, store: thumbnails, positions: positions, makeSmartZoom: { [weak self] in self?.makeSmartZoomPanel() ?? SmartZoomPanel() },
                                               upscale: viewerView.neuralUpscale)
        self.folderSlots = folderSlots
        strip.slotOverlayArea = folderSlots.area
        folderSlots.preview.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(folderSlots.preview, positioned: .above, relativeTo: standInView)
        NSLayoutConstraint.activate([
            folderSlots.preview.leadingAnchor.constraint(equalTo: viewerView.leadingAnchor),
            folderSlots.preview.trailingAnchor.constraint(equalTo: viewerView.trailingAnchor),
            folderSlots.preview.topAnchor.constraint(equalTo: viewerView.topAnchor),
            folderSlots.preview.bottomAnchor.constraint(equalTo: viewerView.bottomAnchor),
        ])
        folderSlots.onInsets = { [weak self] insets in
            guard let self else { return }; slotInsets = insets
            viewerLeading.constant = insets.left; viewerTrailing.constant = -insets.right
            applyStripLayout()
        }
        folderSlots.onGallerySelected = { [weak self] id, folder, index in
            guard let self, let list = stashList, let library = stash else { return }
            let context = StashGalleryListContext(variables: list.variables, index: index, count: list.count)
            stashList = context; stashGallery = (id, folder.standardizedFileURL)
            session.stashNavigator = StashGalleryNavigator.make(list: context, library: library, toast: toast)
        }
        folderSlots.onMessage = { [weak self] message in
            guard let self else { return }
            if let browserView { browserView.showToast(message) }
            else { toast.show(message) }
        }
        folderSlots.onFocus = { [weak self] in guard let self else { return }; self.window?.makeFirstResponder(self.viewerView) }

        strip.onReservesSpaceChange = { [weak self] in
            self?.applyStripLayout()
        }
        strip.onToast = { [weak self] in self?.toast.show($0) }
        strip.onCurrentPicture = { [weak self] url, image in
            guard let self, !self.isClosed, !self.isShowingHome, !self.hasCustomViewer,
                  self.session.playlist?.current == url else { return }
            self.presentCompactPicture(image, id: url.absoluteString, symbol: "photo")
        }
        windowObservers.append(NotificationCenter.default.addObserver(
            forName: .thumbnailChanged, object: nil, queue: .main
        ) { [weak self] note in
            guard let url = note.object as? URL else { return }
            MainActor.assumeIsolated { self?.compactThumbnailChanged(url) }
        })
        strip.onShownChange = { [weak self] in
            self?.infoPanel.place()
            self?.updatePinnedLabels()
            self?.layoutFolderSlots()
        }
        strip.onSessionScrubEnd = { [weak self] in self?.updatePlaybackStripLayout() }
        // A resize, full screen, the strip's height: the panel keeps to its corner of the new area.
        container.onLayout = { [weak self] in
            guard let self else { return }
            self.infoPanel.place(); self.layoutFolderSlots(); self.updatePinnedLabels()
            self.scheduleToolbarLayoutReconciliation()
        }
        window.tabOverview = { [weak self, weak window] in
            guard let window else { return nil }
            return self?.registry?.tabOverview(in: window)
        }
        window.onKeyDown = { [weak self] in self?.windowKey($0) ?? false }
        window.onCancelCoverageDrag = { [weak strip] in strip?.cancelCoverageDrag() ?? false }
        window.onFileViewKey = { [weak self] in self?.fileViewKey($0) ?? false }
        var lastCatalogInput = ContinuousClock.now - .seconds(1)
        window.onPhotoShowInput = { [weak self] in
            guard let self else { return }
            pausePhotoShowForInput()
            // Coalesce continuous gestures. Photo changes signal the store directly as well.
            if LibraryCommands.usesPreviewWorker, ContinuousClock.now - lastCatalogInput >= .milliseconds(250) {
                lastCatalogInput = .now
                Task { [thumbnails] in await thumbnails.passiveInput() }
            }
        }
        if NeighborOverview.enabled {
            viewerView.neighbors.onBrowseFolder = { [weak self] in self?.browseFromNeighbors() }
        }
        window.onViewerInput = { [weak self] event in
            if let self, event.type == .magnify, NeighborOverview.enabled,
               handleLevelPinch(event) { return true }
            if let self, NeighborOverview.enabled, !self.isShowingHome, !self.hasCustomViewer,
               !self.isTabOverviewVisible, !(self.window?.firstResponder is NSTextInputClient),
               self.viewerView.neighbors.handle(event) { return true }
            if event.type == .scrollWheel, self?.strip.isCoveragePressed == true { return true }
            if let reader = self?.pdfReader { return reader.handle(event) }
            if event.type == .scrollWheel, self?.isShowingHome == true { self?.zoomTransit.cancelReturn() }
            if self?.windowPlaybackInput(event) == true { return true }
            return self?.continuePhotoClicks(event) ?? false
        }
        strip.view.onScroll = { [weak viewerView] in viewerView?.scrollWheel(with: $0) }
        viewerView.isStripPressed = { [weak strip] in strip?.isPressed ?? false }
        strip.isScrollSpent = { [weak viewerView] in viewerView?.stripScrollIsSpent($0) ?? false }
        let center = NotificationCenter.default
        func observe(_ name: Notification.Name, _ action: @escaping @MainActor (ViewerWindowController) -> Void) {
            windowObservers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { action(self) } }
            })
        }
        observe(NSWindow.willEnterFullScreenNotification) {
            $0.pausePhotoShowForInput()
            $0.isEnteringFullScreen = true
            $0.setFullScreen(true)
        }
        observe(NSWindow.willExitFullScreenNotification) {
            $0.pausePhotoShowForInput()
            $0.isExitingFullScreen = true
            $0.applyStatsLayout()
        }
        observe(NSWindow.didExitFullScreenNotification) { $0.setFullScreen(false) }
        observe(NSWindow.didChangeScreenNotification) { $0.updateScreenSize() }
        let updateVisibility: @MainActor (ViewerWindowController) -> Void = {
            $0.updateDiagnosticsTimer()
            $0.layoutFolderSlots()
            $0.loadingIndicator.refreshAnimation()
            $0.refreshStandaloneCustomViewerVisibility()
            $0.pdfReader?.refreshPageCoverageWindowVisibility()
            $0.refreshPhotoShowContext()
            if $0.requestsSubjectPanAnalysis { $0.askSubjects() }
        }
        observe(NSWindow.didMiniaturizeNotification, updateVisibility)
        observe(NSWindow.didDeminiaturizeNotification, updateVisibility)
        observe(NSWindow.didChangeOcclusionStateNotification, updateVisibility)
        observe(NSWindow.didBecomeKeyNotification) {
            $0.session.isKeyWindow = true
            if $0.requestsSubjectPanAnalysis { $0.askSubjects() }
            $0.restoreHomeSidebarAfterTabSelection()
            $0.applyFullScreenToolbar()
            $0.applyToolbarVisibility()   // `⌥⌘T` in another window or tab since this one was in front
        }
        observe(NSWindow.didResignKeyNotification) {
            $0.suspendTrackball()
            $0.viewerView.stopTimeScrub()
            if NeighborOverview.enabled { $0.viewerView.neighbors.cancel() }
            $0.folderPresentation?.cancelPendingEdits()
            $0.pausePhotoShowForInput()
            // A press whose release goes to another window must not fire later; a tab step's press goes on (`tabAction`).
            if !MouseButtons.shared.keepsPresses { MouseButtons.shared.cancelAll() }
            $0.activeViewerContent.windowResignedKey()
            $0.embeddedPlayback?.cancelRightClick()
            $0.session.isKeyWindow = false
            $0.stopExactSubjectAnalysis()
            $0.surfaceColour.cancel()
            $0.strip.windowDidResignKey()
        }
        observe(NSWindow.didEndSheetNotification) { $0.refreshTrackball() }
        observe(NSWindow.willBeginSheetNotification) { $0.suspendTrackball(); $0.viewerView.stopTimeScrub(); $0.pausePhotoShowForInput() }
        observe(NSWindow.willStartLiveResizeNotification) { $0.pausePhotoShowForInput() }
        windowObservers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshTrackball() }
        })
        windowObservers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.suspendTrackball(); self?.pausePhotoShowForInput() }
        })
        homeObservers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification,
            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.pausePhotoShowForInput() }
        })
        // A reload that turns `strip-loading-indicator` on or off while a thumbnail is on screen, or changes
        // `background`, the transparency keys, `rubber-band`, the stats bar keys or `exif-orientation`.
        let settings = center.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.comparisonView?.applyConfig(Settings.shared.config)
                self?.session.updateOrientationSetting()
                self?.folderSlots?.applySettings(Settings.shared.config)
                self?.applyBrowserSettings()
                self?.updateLoadingIndicator()
                self?.applyBackground()
                self?.applyTransparency()
                self?.viewerView.setRubberBand(Settings.shared.config.rubberBand)
                self?.viewerView.setPanIndicators(Settings.shared)   // `P` / the menu in any window, or a reload
                self?.updateEffectiveConfig()
                self?.session.setFitUpscale(Settings.shared.config.fitUpscale)
                self?.statsBar.apply(Settings.shared.config)
                self?.updateInfoPanelFontSize()
                self?.applyFullScreenTabs(Settings.shared.config.fullScreenTabs)
                self?.updateStatus()
                self?.applyStatsLayout()
                self?.applyToastPosition()
                self?.updateConfigWarnings()
                if let self, self.cheatSheet.isOpen {
                    self.cheatSheet.update(.bindings(inputMap: Settings.shared.inputMap))
                }
            }
        }
        windowObservers.append(settings)
        let profiles = center.addObserver(forName: .detectorProfilesChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateEffectiveConfig(); self?.folderSlots?.refreshSmartZoom()
                self?.viewerView.subjectOverlayView.refresh(); self?.updateStatus()
            }
        }
        windowObservers.append(profiles)
        // `S` or `A` here or in another window, which may show this folder or one above it; ⌥T in another window on
        // this folder with `grid-style-memory` per folder (cheap and idempotent elsewhere); `K`, whose `keep-zoom-as`
        // names the zoom in the status (`Screen 72 %`).
        let folders = center.addObserver(forName: .folderSettingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateEffectiveConfig()
                self?.viewerView.neuralUpscale.refreshFolderRule(self?.folder)
                self?.applyGridStyle()
                self?.updateStatus()
                self?.viewerView.subjectOverlayView.refresh()   // ⌥G: another chain
            }
        }
        windowObservers.append(folders)
        // ⌘I in any window: the package shows or hides every window's panel; each window starts or stops its reads.
        let panel = center.addObserver(forName: InfoPanelController.stateDidChange, object: UserDefaults.standard,
                                       queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyInfoPanel() }
        }
        windowObservers.append(panel)
        let terminate = center.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                           queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.isTerminating = true }
        }
        windowObservers.append(terminate)
        window.delegate = self   // for windowDidFailToEnterFullScreen and windowWillClose
        updateScreenSize()
        applyStatsLayout()
        applyStripLayout()
        statsBar.apply(Settings.shared.config)
        applyToastPosition()
        updateStatus()
        updateConfigWarnings()
        applyInfoPanel()
    }

    /// The loupe.conf problems box: shown when the warnings differ from the ones this window showed last (a new window
    /// shows the current ones once), gone when the file is fixed or `config-warnings=no`.
    private func updateConfigWarnings() {
        let settings = Settings.shared
        guard settings.config.configWarnings, !settings.warnings.isEmpty else {
            warningsOverlay.hide()
            // With `config-warnings=no` the current warnings count as handled: switching it back on must not bring up
            // a box the user already dismissed (or never asked for).
            shownWarnings = settings.warnings
            return
        }
        guard settings.warnings != shownWarnings else { return }
        shownWarnings = settings.warnings
        warningsOverlay.show(settings.warnings)
    }

    func stopPresentationsForWindowClose() {
        flushCardSize()
        compactPictureTask?.cancel()
        compactPictureTask = nil
        compactTab.stop()
        homeSources?.home.startPage?.pause()
        photoShow.stop()
        viewerView.cancelPhotoTransition()
        viewerView.stopFileViewHistory()
        activeViewerContent.prepareToClose()
    }

    /// The window goes away: nothing it does from here on is the user's choice of full screen or not.
    func windowWillClose(_ notification: Notification) {
        viewerView.stopTimeScrub()
        clockTask?.cancel()
        cueTask?.cancel()
        if NeighborOverview.enabled { viewerView.neighbors.cancel() }
        restoredCovers?.cancel()
        if missionSessions != nil { captureMission() }
        zoomTransit.end()
        directFolder?.stop()
        if directFolder != nil { folderPresentation = nil; directFolder = nil }
        homeView?.browser.tab.transition(to: .closed)
        folderPresentation?.stop()
        folderPresentation = nil
        stopPresentationsForWindowClose()
        surfaceColour.cancel()
        activeViewerContent.close()?.removeFromSuperview()
        webImageViewer?.pause()
        framingLearning?.close()
        stopPhotos()
        homeSources?.home.photos.stop()
        dropStash()
        homeView?.browser.stop()
        homeSources?.folders.stop()
        homeSources?.collections.stopRecent()
        homeObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        homeObservers = []
        // First: closing in full screen (⌘W, the red button) exits full screen on the way out, and that exit must
        // not be remembered as the user choosing a window.
        isTerminating = true
        recentOpen.cancel()
        suspendTrackball(forget:true)
        isClosed = true
        dropOpen?.cancel()
        dropOpen = nil
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers = []
        MouseButtons.shared.cancelAll()
        applyInfoPanel()   // closed: its reads stop
        stopDiagnosticsTimer()
        folderSlots?.close()
        embeddedPlayback?.reset()
        viewerView.teardown()
        strip.close()
        subjects.keepOnly([])
        session.close()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        syncViewerSetup()
        refreshTrackball()
        viewerView.transportChanged()
        refreshStandaloneCustomViewerVisibility()
        activeViewerContent.windowBecameKey()
        registry?.scheduleMissionTabRefresh()
        updatePlayback()
        folderSlots?.refreshObjectFeedbackBinding()
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        updatePlayback()
        isEnteringFullScreen = false
        applyFullScreenToolbar()
        applyStatsLayout()
        rememberFullScreen(true)
        viewerView.holdReveal(false)
        finishFullScreenEntry()
        viewerView.contextDisplayChanged()
    }
    func windowDidExitFullScreen(_ notification: Notification) {
        updatePlayback()
        rememberFullScreen(false)
        viewerView.contextDisplayChanged()
    }

    /// The state the user last left the active window in, restored at the next launch (`restoreFullScreen`); the other
    /// windows' changes are not remembered (spec §2.4).
    private func rememberFullScreen(_ on: Bool) {
        guard !isTerminating, registry.map({ $0.active === self }) ?? true else { return }
        UserDefaults.standard.set(on, forKey: Self.fullScreenKey)
    }

    /// This window just became the active one (spec §2.4, "closed last"): its state is the one remembered, so a window
    /// closed or quit last is restored as it was. Not while it is still being put up (a launch, a new tab or window).
    func rememberFullScreenAsActive() {
        guard let window, window.isVisible else { return }
        rememberFullScreen(window.styleMask.contains(.fullScreen))
    }

    /// At quit: the active window's state is the one the next launch restores.
    func rememberFullScreenAtQuit() {
        guard let window else { return }
        UserDefaults.standard.set(window.styleMask.contains(.fullScreen), forKey: Self.fullScreenKey)
    }

    /// The legacy active-window preference, used for snapshots without per-window state.
    static var lastFullScreen: Bool { UserDefaults.standard.bool(forKey: fullScreenKey) }

    /// What runs once the window entered full screen, failed to, or `revealTimeout` passed (`enterFullScreen`).
    private var afterFullScreenEntry: (() -> Void)?

    /// Enters full screen once the window is on screen (a launch, a new window from a full-screen one). With
    /// `launch-reveal=settled` the photo is held back until the window is in full screen (or failed to get there), so
    /// the system's animation moves an empty window; `revealTimeout` lets it go should neither callback come. `then`
    /// runs once, at the first of these.
    func enterFullScreen(then: (() -> Void)? = nil) {
        afterFullScreenEntry = then
        let holds = Settings.shared.config.launchReveal == .settled
        if holds { viewerView.holdReveal(true) }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.revealTimeout) { [weak self] in
            if holds { self?.viewerView.holdReveal(false) }
            self?.finishFullScreenEntry()
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, let window, !window.styleMask.contains(.fullScreen) else {
                self?.viewerView.holdReveal(false)
                self?.finishFullScreenEntry()
                return
            }
            window.toggleFullScreen(nil)
        }
    }

    private func finishFullScreenEntry() {
        let then = afterFullScreenEntry
        afterFullScreenEntry = nil
        then?()
    }

    /// The longest a launch holds the photo back for the full-screen animation (about 0.5–1 s on its own).
    private static let revealTimeout: TimeInterval = 3

    /// Install native edge tracking on fullscreen entry. Once AppKit has created
    /// the host, apply the active surface's pinning policy to the retained toolbar.
    func window(_ window: NSWindow, willUseFullScreenPresentationOptions proposed: NSApplication.PresentationOptions)
        -> NSApplication.PresentationOptions {
        // Delegate can run before willEnter sets isFullScreen. Use the tab policy
        // or explicit B override, rather than legacy windowed toolbar visibility.
        let pinned = fullScreenToolbarVisibility(pinOverride: toolbarPinnedOverride).pinned
        let autohiding = (!isShowingHome && !pinned) || !windowToolbarController.supportsFullScreenAutohiding
        windowToolbarController.setFullScreenTabBarAutohiding(autohiding, in: window)
        windowToolbarController.prepareForFullScreen()
        return proposed.union(.autoHideToolbar)
    }

    /// A failed enter reverts the layout chosen at `willEnterFullScreen`. (There is no matching failure
    /// callback for exit: the window stays in full screen then, and so does the layout.)
    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        isEnteringFullScreen = false
        setFullScreen(false)
        viewerView.holdReveal(false)
        finishFullScreenEntry()
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        refreshStandaloneCustomViewerVisibility()
        if let pilot = folderPresentation, pilot.running {
            if !pilot.ownsInput, let window { pilot.focusContent(in: window) }
        } else if let pdfReader { pdfReader.focus() }
        else if let comparisonView { comparisonView.focus() }
        else { window?.makeFirstResponder(viewerView) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// A closed tab's controller goes once the registry lets it go (the windows checklist counts these lines).
    deinit { DebugLog.log("viewer window freed") }

    /// Makes this window the one in front of the user: unhides the app, restores a miniaturized window, orders
    /// it front and activates the app. Ordering a window front while the app is active the window in its own Space, so a window in
    /// full screen is switched to.
    func bringToFront(activating: Bool = true) {
        guard let window else { return }
        guard activating else { return }
        if NSApp.isHidden { NSApp.unhide(nil) }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func forgetFolderListings() { session.forgetFolderListings() }

    // MARK: Tabs (spec §2.1)

    /// File › New Tab (⌘T) and the tab bar's +: a tab in this window.
    override func newWindowForTab(_ sender: Any?) { registry?.newTab(beside: self) }

    /// File › New Window (⌘N): a window cascaded from this one.
    @objc func newViewerWindow(_ sender: Any?) { registry?.newWindow(from: self) }

    /// File › Open in New Tab… (⌥⌘O) and Open in New Window… (⇧⌘O): the Open panel, then a tab in this window or a
    /// window of its own, whatever `open-in` says and whatever is open.
    @objc func openInNewTab(_ sender: Any?) { openPicked(force: .tab) }
    @objc func openInNewWindow(_ sender: Any?) { openPicked(force: .window) }

    /// A sheet belongs to this window and must not retarget another tab.
    func chooseMissionItem(force: OpenForce? = nil) {
        guard let window, window.attachedSheet == nil, let sessions = missionSessions else { return }
        let tab = sessions.selected
        let picker = Self.makeOpenPanel(allowFolders: true)
        picker.beginSheetModal(for: window) { [weak self, weak sessions] result in
            guard result == .OK, let self, !self.isClosed, let url = picker.url,
                  let sessions, self.missionSessions === sessions, sessions.selected == tab else { return }
            self.registry?.openMissionItem(url, force: force, from: self)
        }
    }

    private func openPicked(force: OpenForce) {
        if missionSessions != nil { chooseMissionItem(force: force); return }
        let panel = Self.makeOpenPanel()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        registry?.open(.file(url), force: force, from: self)
    }


    /// `new-tab`, `new-window`, `close-tab`, `next-tab`, `previous-tab` (input.conf keys and buttons): what File › New
    /// Tab, New Window, Close and Window › Next / Previous Tab do; the tab steps go round the window's tabs. A held
    /// button that steps tabs stays held in the tab it lands on, so its wheel goes on stepping, unless Stash covers
    /// that tab: its page takes the release.
    func tabAction(_ action: KeyAction) {
        if let sessions = missionSessions {
            switch action {
            case .nextTab, .previousTab:
                let n = sessions.tabs.count
                guard let index = sessions.tabs.firstIndex(where: { $0.id == sessions.selected }) else { return }
                missionSelect(sessions.tabs[(index + (action == .nextTab ? 1 : n - 1)) % n].id)
                return
            case .closeTab where sessions.tabs.count > 1 || sessions.current.pinned:
                if let window, registry?.closeFocusedTabInOverview(in: window) == true { return }
                missionClose(sessions.selected)
                return
            case .showTabOverview:
                missionOverview()
                return
            default: break
            }
        }
        switch action {
        case .newTab: newWindowForTab(nil)
        case .newWindow: newViewerWindow(nil)
        case .closeTab:
            guard let window, registry?.closeFocusedTabInOverview(in: window) != true else { return }
            window.performClose(nil)
        case .closeWindow: closeWindow(nil)
        case .back: goBack(nil)
        case .browse: browseFolder(nil)
        case .reopenTab: registry?.reopenClosedTab()
        case .showTabOverview: registry?.showTabOverview()
        case .openInNewTab: openInNewTab(nil)
        case .openInNewWindow: openInNewWindow(nil)
        case .home: showHome()
        case .nextTab, .previousTab:
            break
        default:
            assertionFailure("\(action) is no tab action")
        }
    }

    /// A new tab or window with nothing to show: Home (Home spec §2.1).
    func startEmpty() { showHome(tab: .recent, startPage: true) }

    private var comparisonPhoto: URL? {
        guard !isShowingHome, !isShowingComparison, let photo = session.entry?.url,
              session.image != nil, embeddedPlayback?.hasRemotePicture != true else { return nil }
        return photo
    }

    private var comparisonChoices: (first: String?, canSelect: Bool, canCompare: Bool) {
        let selected = registry?.selectedComparisonPhoto
        let photo = comparisonPhoto
        return (selected.map { PhotoComparisonTitle($0, comparedWith: photo).text },
                photo != nil, selected != nil && photo != nil && selected != photo)
    }

    private var comparisonSelection: [URL]? {
        guard registry != nil, isShowingHome, let location = directFolder?.location ?? homeView?.browser.location,
              LoupeHomeSource.isLocalFileView(location),
              let chosen = directFolder?.target.selectedEntries ?? homeView?.browser.selectedEntries else { return nil }
        guard chosen.count == 2, chosen.allSatisfy({ entry in
            entry.isFile && Playlist.imageExtensions.contains(entry.url.pathExtension.lowercased())
        }), chosen[0].url != chosen[1].url else { return nil }
        return chosen.map(\.url)
    }

    @objc func compareSelectedPhotos(_ sender: Any?) {
        guard let files = comparisonSelection else { return }
        registry?.openComparison(files, from: self)
    }

    private var fileViewBrowser: HomeBrowserView? {
        guard let browser = browserView, LoupeHomeSource.isLocalFileView(browser.location) else { return nil }
        return browser
    }

    /// File menu actions follow the front surface even when a viewer is parked underneath it.
    var fileMenuURLs: [URL] {
        guard !isTabOverviewVisible, !isShowingStash else { return [] }
        if isShowingHome {
            if let host = directFolder {
                guard host.allowsMultipleSelection, host.browserTab.phase == .visible else { return [] }
                return host.target.selectedEntries.map(\.url).filter(\.isFileURL)
            }
            return fileViewBrowser?.selectedEntries.map(\.url).filter(\.isFileURL) ?? []
        }
        guard !isShowingComparison, let url = pdfReader?.url ?? session.playlist?.current,
              url.isFileURL else { return [] }
        return [url]
    }

    var hasFileMenuTarget: Bool {
        guard !isTabOverviewVisible, !isShowingStash else { return false }
        if isShowingHome {
            if let host = directFolder {
                return host.allowsMultipleSelection && host.browserTab.phase == .visible && host.target.selectedEntry?.url.isFileURL == true
            }
            return fileViewBrowser?.selectedEntry?.url.isFileURL == true
        }
        return !isShowingComparison && (pdfReader?.url ?? session.playlist?.current)?.isFileURL == true
    }

    private var focusedFileViewBrowser: HomeBrowserView? {
        guard let browser = fileViewBrowser else { return nil }
        if let pilot = folderPresentation, pilot.running { return pilot.hasGridFocus ? browser : nil }
        return window?.firstResponder === browser ? browser : nil
    }

    var routesGridEditing: Bool {
        (directFolder?.allowsMultipleSelection == true || fileViewBrowser != nil) && folderPresentation?.hasGridFocus == true
    }

    private func directEdit(_ command: NativeFileBrowserCommands.Command?) -> Bool {
        guard let host = directFolder, isShowingHome else { return false }
        let clipboard = NSPasteboard.general.changeCount
        host.page.withGridFocus { [weak self, weak host] in
            guard let self, let host, self.directFolder === host, self.routesGridEditing else { return }
            if let command {
                guard !command.readsClipboard || clipboard == NSPasteboard.general.changeCount else { return }
                host.commands.perform(command)
            } else { host.selectAll() }
        }
        return true
    }

    private func withFocusedFiles(_ action: @escaping @MainActor (HomeBrowserView) -> Void) {
        guard let browser = focusedFileViewBrowser else { return }
        guard let pilot = folderPresentation, pilot.running else { action(browser); return }
        pilot.withGridFocus { [weak self, weak browser, weak pilot] in
            guard let self, let browser, let pilot, self.folderPresentation === pilot,
                  self.focusedFileViewBrowser === browser else { return }
            action(browser)
        }
    }

    @objc func selectGridFiles(_ sender: Any?) {
        if directEdit(nil) { return }
        withFocusedFiles { $0.selectAll(nil) }
    }

    @objc func copy(_ sender: Any?) {
        if directEdit(.copy) { return }
        withFocusedFiles { FileViewCommands.copy(FileViewCommands.files($0.selectedEntries)) }
    }

    @objc func paste(_ sender: Any?) { pasteFileViewItems(moving: false) }
    @objc func moveFileViewItemsHere(_ sender: Any?) { pasteFileViewItems(moving: true) }

    private func pasteFileViewItems(moving: Bool) {
        if directEdit(moving ? .moveHere : .paste) { return }
        let change = NSPasteboard.general.changeCount
        withFocusedFiles { [weak self] browser in
            guard change == NSPasteboard.general.changeCount,
                  let folder = FileViewCommands.destination(in: browser.location),
                  FileViewCommands.hasClipboardFiles else { return }
            self?.homeSources?.folders.pasteFiles(into: folder, moving: moving)
        }
    }

    @objc func trashFileViewItems(_ sender: Any?) {
        if directEdit(.trash) { return }
        withFocusedFiles { [weak self] browser in
            self?.homeSources?.folders.trashFiles(browser.selectedEntries.filter(\.canTrash).map(\.url))
        }
    }

    private func fileViewKey(_ event: NSEvent) -> Bool {
        if isShowingHome, !isTabOverviewVisible, !cheatSheet.isOpen,
           folderPresentation?.routeNavigation(event) == true { return true }
        if event.type == .keyDown, event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
           let host = directFolder, isShowingHome, host.page.hasGridFocus,
           let key = event.charactersIgnoringModifiers, key == "[" || key == "]" {
            if !event.isARepeat { host.performFolderCommand(.history(back: key == "[")) }
            return true
        }
        guard event.type == .keyDown, event.keyCode == 51,
              event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
              focusedFileViewBrowser != nil || routesGridEditing else { return false }
        if !event.isARepeat { trashFileViewItems(nil) }
        return true
    }

    private var batchSelection: [URL] {
        if let host = directFolder, isShowingHome, host.allowsMultipleSelection, host.browserTab.phase == .visible {
            return FileViewCommands.images(host.target.selectedEntries)
        }
        return fileViewBrowser.map { FileViewCommands.images($0.selectedEntries) } ?? []
    }

    @objc func batchUpscaleFileViewItems(_ sender: Any?) {
        startBatchUpscale(batchSelection)
    }

    @objc func cancelBatchUpscale(_ sender: Any?) { ViewerUpscale.cancelBatch() }

    private func startBatchUpscale(_ urls: [URL]) {
        guard !urls.isEmpty, fileViewBrowser != nil || (isShowingHome && directFolder?.allowsMultipleSelection == true) else { return }
        viewerView.neuralUpscale.startBatch(urls, cache: session.cache) { [weak self, weak browser = fileViewBrowser] message in
            if let browser { browser.showToast(message, for: 6) }
            else { self?.toast.show(message) }
        }
    }

    @objc func selectForComparison(_ sender: Any?) {
        guard let registry, let photo = comparisonPhoto else { return }
        registry.selectedComparisonPhoto = photo
        toast.show("Selected for comparison: \(ArchivePath.displayName(photo))")
    }

    @objc func compareWithSelectedPhoto(_ sender: Any?) {
        guard let registry, let first = registry.selectedComparisonPhoto, let second = comparisonPhoto,
              first != second else { return }
        registry.openComparison([first, second], from: self)
    }

    func showComparison(_ files: [URL]) {
        pausePhotoShowForInput()
        guard !isClosed, files.count == 2, files[0] != files[1],
              let window, let container = window.contentView else { return }
        activeViewerContent.remove()?.removeFromSuperview()
        if isShowingHome { hideHome() }
        refreshStandaloneCustomViewerVisibility()
        activeViewerContent.installComparison(files, session: session, history: positions.fileViews,
                                              onClose: { [weak self] in self?.window?.performClose(nil) }) { view in
            mountViewer(view, in: window, container: container)
        }
        updateTitle()
        comparisonView?.focus()
    }

    private func showPDF(_ url: URL, view: String? = nil, restoring: Bool = false) {
        pausePhotoShowForInput()
        guard !isClosed, let window, let container = window.contentView else { return }
        zoomTransit.end()
        zoomTransit.forget62()
        activeViewerContent.remove()?.removeFromSuperview()
        if isShowingHome { hideHome() }
        refreshStandaloneCustomViewerVisibility()
        activeViewerContent.installPDF(url, view: view, restoring: restoring, positions: positions,
                                       recent: session.recent,
                                       onTabAction: { [weak self] in self?.tabAction($0) },
                                       onViewChange: { [weak self] in self?.registry?.contentChanged() },
                                       onPreviewChange: { [weak self] in
                                           self?.updateCompactTab()
                                           self?.registry?.tabOverviewContentChanged()
                                       }) { reader in
            mountViewer(reader, in: window, container: container)
        }
        updateTitle()
        registry?.contentChanged()
        pdfReader?.focus()
    }

    private func mountViewer(_ view: NSView, in window: NSWindow, container: NSView) {
        setViewerCoveredByHome(true)
        registry?.dismissTabOverview(in: window, restoreFocus: false)
        windowedToolbarReveal.setEnabled(false, for: window)
        window.toolbar?.isVisible = false
        viewerView.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        let guide = window.contentLayoutGuide as! NSLayoutGuide
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: guide.topAnchor),
            view.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            view.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
        ])
        updateScreenSize()
    }

    private func clearCustomViewer() {
        guard hasCustomViewer else { return }
        activeViewerContent.remove()?.removeFromSuperview()
        if let window { registry?.dismissTabOverview(in: window, restoreFocus: false) }
        viewerView.isHidden = false
        window?.makeFirstResponder(viewerView)
        setViewerCoveredByHome(false)
        if isFullScreen { applyFullScreenToolbar() }
        else { applyToolbarVisibility() }
        updateTitle()
        registry?.contentChanged()
    }

    func startBrowsing(_ folder: URL) {
        restoreBrowserAt = (folder, nil)
        showHome(tab: .folders)
    }

    /// File › Open… accepts photos, movies, PDFs and supported archives.
    static func makeOpenPanel(allowFolders: Bool = false) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = allowFolders
        let extensions = ArchivePath.supportedExtensions.union(PlaybackMedia.videoExtensions)
        panel.allowedContentTypes = [.image, .movie, .pdf] + extensions.sorted().compactMap {
            UTType(filenameExtension: $0)
        }
        return panel
    }

    func tabOverviewSources(rank: Int) -> TabOverviewSources {
        let covers = directFolder.flatMap { host in
            host.folders.tabOverviewCovers(at: host.location, selected: host.target.selectedEntry)
        } ?? fileViewBrowser.flatMap { browser in
            homeSources?.folders.tabOverviewCovers(at: browser.location, selected: browser.selectedEntry)
        }
        return TabOverviewSources(comparisonFiles: comparisonView?.files ?? [],
                                  folderCoverFiles: covers?.files ?? [], folderCoverStamps: covers?.revisions ?? [:],
                                  pdfPageImage: pdfReader?.tabOverviewPageImage,
                                  facts: tabFacts(rank: rank, normalizePaths: false))
    }

    func setTabOverviewVisible(_ visible: Bool) {
        if visible && NeighborOverview.enabled { viewerView.neighbors.cancel() }
        guard visible != isTabOverviewVisible else { return }
        if visible {
            pausePhotoShowForInput()
            MouseButtons.shared.cancelAll()
            viewerView.cancelLongImageInput()
        }
        isTabOverviewVisible = visible
        refreshTrackball()
        syncFolderPresentation()
        if isShowingStart { updateStartPage() }
        activeViewerContent.setOverviewVisible(visible)
        if visible { stopExactSubjectAnalysis() }
        else if requestsSubjectPanAnalysis { askSubjects() }
        updateStripCoverage()
        viewerView.sessionDidChange()
    }

    /// What `OpenRouter` knows of this tab: nothing open while Stash is on screen (no file, folder or gallery). The tab
    /// is its session's id, the window its tab group as it is now.
    func tabFacts(rank: Int, normalizePaths: Bool = true) -> TabFacts {
        let source = isShowingHome ? nil : (pdfReader?.url ?? session.playlist?.current)
        let current = normalizePaths ? source?.standardizedFileURL : source
        let folder = current.flatMap { url -> URL? in
            guard url.isFileURL else { return nil }
            if normalizePaths { return OpenRouter.folder(of: url) }
            if PDFFile.matches(url) || ArchivePath.isArchive(url) { return url }
            return ArchivePath.split(url)?.archive ?? url.deletingLastPathComponent()
        }
        let gallery = stashGallery.flatMap { $0.folder.path == folder?.path ? $0.id : nil }
        let group = window.map(ObjectIdentifier.init)
        return TabFacts(tab: session.cacheID.raw, window: group.map { Int(bitPattern: $0) } ?? 0, current: current,
                        folder: folder, stashGallery: gallery, lastActive: rank)
    }

    /// An open routed here (`WindowRegistry.open`): a file, or a folder to enter. A Stash gallery is opened by the click:
    /// `stashPick` is the ⌘-click (or the Recent card) that asked for this tab, entered here as it would be from Stash
    /// (spec §2.3). `returnTo`: the Home tab ⌘W goes back to (a Recent card opened it here); nil: as from Stash.
    func open(_ target: OpenTarget, stashPick: StashGalleryPick? = nil, returnTo: HomeTab? = nil,
              recursive: RecursivePhotoListing? = nil, unseenNameFilter: String? = nil) {
        pausePhotoShowForInput()
        switch target {
        case .photos(let album, let asset):
            openPhotos(album: album, asset: asset)
        case .file(let url): open(url, recursive: recursive, unseenNameFilter: unseenNameFilter)
        case .folder(let url): openFolder(url)
        case .stashGallery:
            guard let stashPick else { break }
            galleryReturn = returnTo ?? .stash
            if returnTo == nil {
                showHome(tab: .stash)
            } else if attachedStash() == nil {
                return
            }
            enterFromStash(stashPick)
        }
    }

    func setUnseenNameFilter(_ filter: String?, for url: URL) {
        if let filter, !filter.isEmpty {
            unseenNameFilter = (url.deletingLastPathComponent().quicklyStandardized, filter)
        } else {
            unseenNameFilter = nil
        }
        strip.cancelUnseenNavigation()
    }

    func open(_ url: URL, recursive: RecursivePhotoListing? = nil, unseenNameFilter: String? = nil) {
        pausePhotoShowForInput()
        if missionSessions != nil, useDirectFolders, directFolder == nil, url.isFileURL {
            startBrowsing(url.deletingLastPathComponent())
        }
        if missionSessions != nil && isShowingHome {
            captureMission()
            missionSessions?.current.viewer = url
        }
        setUnseenNameFilter(unseenNameFilter, for: url)
        let isPDF = PDFFile.matches(url)
        if !isPDF { clearCustomViewer() }
        if let album = PhotosLocation.album(in: url), let asset = PhotosLocation.asset(in: url) {
            openPhotos(album: album, asset: asset)
            return
        }
        stopPhotos()
        // Record the Home page that opened this file. A replacement from Finder has its own Back destination.
        if isShowingHome {
            returnsTo = shownTab
            hideHome()
        } else if returnsTo == .everything || returnsTo == .webImages {
            returnsTo = nil
        }
        stashPicks.cancel()
        restoredTab = nil
        session.entersFromOutside = true
        if isPDF { showPDF(url); return }
        session.open(url, recursive: recursive)
    }

    /// A folder from outside (`open -a Loupe folder`, Open in New Tab on a folder card): entered as a zip is. One
    /// without photos of its own (only subfolders) or that cannot be listed shows in Folders instead, where its
    /// subfolders or the reason are, rather than leaving an empty viewer.
    private func openFolder(_ url: URL) {
        unseenNameFilter = nil
        strip.cancelUnseenNavigation()
        clearCustomViewer()
        stopPhotos()
        if isShowingHome {
            returnsTo = shownTab
            hideHome()
        }
        stashPicks.cancel()
        restoredTab = nil
        session.entersFromOutside = true
        session.openFolder(url, completion: { [weak self] entered in
            guard !entered, let self else { return }
            self.restoreBrowserAt = (url, nil)
            self.showHome(tab: .folders)
        })
    }

    // MARK: Sessions (Home spec §2.6)

    /// A session tab not opened yet: it opens when the tab is first shown (`openPending`).
    private(set) var pending: SessionSnapshot.Tab?

    /// The session tab this tab was restored to but could not show (a file gone, a gallery Stash has not given yet):
    /// Last Session keeps it until something else is opened here.
    private var restoredTab: SessionSnapshot.Tab?

    /// This tab in a session snapshot: Home and its tab, a Stash gallery with its list and photo, a photo, or what it
    /// waits to open.
    func sessionTab() -> SessionSnapshot.Tab {
        if let pdfTab = activeViewerContent.pdfTab { return pdfTab }
        if let pending { return pending }
        if let restoredTab { return restoredTab }
        if let host = directFolder, isShowingHome {
            let under = viewerTab().flatMap { tab -> SessionSnapshot.Tab? in if case .file = tab { tab } else { nil } }
            if case .folder(let folder) = host.location {
                let state = SessionSnapshot.Browser(selection: host.browserSelection, anchor: host.browserAnchor,
                    style: tabGridStyle.own, selectedItems: host.browserTab.collection.selectionBookmark,
                    filter: host.browserTab.collection.filter, recursive: host.target.includesSubfolders)
                return .homeKeeping(.folders, folder: folder.path, under: under, browser: state)
            }
            return .homeKeeping(shownTab, folder: lastDirectFolder?.path, under: under, browser: nil)
        }
        if let homeView, isShowingHome {
            // A gallery under Home is not kept: entering it again would cover Home.
            let under = viewerTab().flatMap { tab -> SessionSnapshot.Tab? in if case .file = tab { tab } else { nil } }
            let browser = homeView.browser
            // A restored folder not shown yet (its Home tab is on Recent) is kept as it came.
            if !hasBrowsed, let restore = restoreBrowserAt {
                var kept = restore.browser ?? SessionSnapshot.Browser(selection: nil, anchor: nil, style: nil)
                kept.style = tabGridStyle.own ?? kept.style   // a toggle made on Recent meanwhile
                return .homeKeeping(shownTab, folder: restore.folder.path, under: under, browser: kept)
            }
            let folder: String? = if hasBrowsed, case .folder(let url) = browser.lastBrowsed { url.path } else { nil }
            // The selection and the scroll while the folder is on screen; the tab's own Square / Aspect always.
            let onFolder = folder != nil && browser.location == browser.lastBrowsed
            let state = SessionSnapshot.Browser(selection: onFolder ? browser.selection : nil,
                                                anchor: onFolder ? browser.anchor : nil, style: tabGridStyle.own,
                                                selectedItems: onFolder ? browserTab.collection.selectionBookmark : nil,
                                                filter: onFolder ? browserTab.collection.filter : nil,
                                                recursive: onFolder && browser.includesSubfolders)
            return .homeKeeping(shownTab, folder: folder, under: under, browser: state)
        }
        return viewerTab() ?? .home(.recent)
    }

    var zoomMemorySnapshot: AspectZoomMemory {
        var memory = session.currentAspectMemory
        memory.enabledOverride = tabZoomValues[ZoomKeys.keepKey].map { $0 == "yes" }
        memory.carryOverride = tabZoomValues[ZoomKeys.carryKey].flatMap(ZoomCarry.init(rawValue:))
        return memory
    }

    func restoreZoomMemory(_ memory: AspectZoomMemory) {
        tabZoomValues[ZoomKeys.keepKey] = memory.enabledOverride.map { $0 ? "yes" : "no" }
        tabZoomValues[ZoomKeys.carryKey] = memory.carryOverride?.rawValue
        updateEffectiveConfig()
        session.restoreAspectMemory(memory)
    }

    /// The photo on screen (in a Stash gallery or not), or nil. With two pages on screen, the current page: a restored
    /// tab opens the pair containing it.
    private func viewerTab() -> SessionSnapshot.Tab? {
        guard let current = session.playlist?.current else { return nil }
        let view = session.currentViewText
        if PhotosLocation.album(in: current) != nil, PhotosLocation.asset(in: current) != nil {
            return .file(path: current.absoluteString, view: view)
        }
        guard current.isFileURL else { return nil }
        if let gallery = stashGallery, gallery.folder == OpenRouter.folder(of: current) {
            return .gallery(id: gallery.id, list: stashList?.variables, index: stashList?.index, count: stashList?.count,
                            file: current.lastPathComponent, view: view)
        }
        return .file(path: current.path, view: view)
    }

    /// One tab of a restored session: opened now, kept for its first show, or Home (with a toast for a file gone).
    func restore(_ step: SessionRestorePlan.TabStep) {
        switch step {
        case .open(let tab): openSessionTab(tab)
        case .lazy(let tab):
            pending = tab
            updateTitle()
        case .home(let tab, let notAvailable, let keeps):
            showHome(tab: tab)
            restoredTab = keeps
            if let notAvailable { toast.show("\(notAvailable) is not available") }
        }
    }

    /// The pending tab opens: it was selected for the first time.
    func openPending() {
        guard let tab = pending else { return }
        pending = nil
        openSessionTab(tab)
    }

    private func openSessionTab(_ tab: SessionSnapshot.Tab) {
        // What a restore opens is not news for Recent until the first step in it.
        session.recordsRecent = false
        switch tab {
        case .file(let path, let view):
            if let source = URL(string: path), let album = PhotosLocation.album(in: source),
               let asset = PhotosLocation.asset(in: source) {
                openPhotos(album: album, asset: asset, restoring: true, restoringView: view.flatMap(SavedView.init(text:)))
                return
            }
            let url = URL(fileURLWithPath: path, isDirectory: false)
            if PDFFile.matches(url) {
                showPDF(url, view: view, restoring: true)
                return
            }
            clearCustomViewer()
            session.open(url, view: view.flatMap(SavedView.init(text:)))
            window?.title = url.lastPathComponent
        case .gallery(let id, let list, let index, let count, _, _):
            let context = list.map { StashGalleryListContext(variables: $0, index: index ?? 0, count: count) }
            // As from a Recent card: Home stays while Stash is asked; a gallery that cannot be reached is a toast there.
            showHome(tab: .recent)
            galleryReturn = .stash
            restoredTab = tab   // until the gallery is entered
            guard attachedStash() != nil else { return }
            enterFromStash(StashGalleryPick(id: id, list: context), restoring: tab)
        case .home(let home):
            showHome(tab: home)
        case .homeOver(let home, let folder, let under, let browser):
            if let under { openSessionTab(under) }
            restoreBrowserAt = folder.map { (URL(fileURLWithPath: $0), browser) }
            tabGridStyle.restore(browser?.style, memory: Settings.shared.config.gridStyleMemory)
            showHome(tab: home)
        }
    }

    /// The tab's label (`WindowTitle.text`: Home's tab, a restored tab not shown yet, or the photo) and the window's own
    /// title, which is that too, except on Home, where the browser gives the folder's name and the line under it
    /// (`homeWindowText`). Every change of Home, the pending tab or the session ends here.
    private func updateTitle() {
        if !activatingMission, let sessions = missionSessions, !isShowingHome, let url = pdfReader?.url ?? session.playlist?.current,
           sessions.current.viewer != url {
            sessions.current.preview = nil
            sessions.current.viewer = url
            refreshMissionTabs()
        }
        let home = isShowingHome ? shownTab : nil
        let text: String
        if let pdfReader {
            text = pdfReader.url.lastPathComponent
        } else if let comparisonView {
            text = comparisonView.files.map(ArchivePath.displayName).joined(separator: " ↔ ")
        } else if home == nil, let list = session.playlist, list.isSourceOrdered {
            text = "\(list.index + 1) / \(list.files.count) · \(list.current.lastPathComponent)"
        } else if home == nil, let pending {
            text = WindowTitle.text(of: pending)
        } else {
            // A pair names both pages, in reading order (spread spec, «Положение»).
            let list = session.playlist, pages = session.currentPages
            text = WindowTitle.text(home: home, file: pages.flatMap { p in list?.files[p.first] } ?? list?.current,
                                    companion: pages?.second.flatMap { k in list?.files[k] })
        }
        updateCompactTab()
        registry?.scheduleMissionTabRefresh()
        if home != nil, let homeWindowText {
            window?.title = homeWindowText.title
            window?.subtitle = homeWindowText.subtitle
        } else {
            if window?.title != text { window?.title = text }
            if window?.subtitle.isEmpty == false { window?.subtitle = "" }
        }
    }

    private func presentCompactPicture(_ picture: CGImage?, id: String?, symbol: String) {
        if picture != nil || compactPictureID != id {
            compactPictureTask?.cancel()
            compactPictureTask = nil
            compactPictureRequest = nil
        }
        compactPictureID = id
        compactTab.show(picture, id: id, symbol: symbol)
    }

    private func updateCompactTab() {
        guard !isClosed, !isTerminating, pending == nil else { return }
        if isShowingHome, let host = directFolder {
            guard case .folder(let folder) = host.location else {
                presentCompactPicture(nil, id: nil, symbol: "house")
                return
            }
            let id = folder.absoluteString + "#"
            if FolderShell67.enabled, let image = FolderArtwork.shared.tabImage(folder) {
                presentCompactPicture(image, id: id, symbol: "folder")
                return
            }
            presentCompactPicture(nil, id: id, symbol: "folder")
            // The parent may have published a replacement card since we composed the tab.
            // Keep the old preview visible while its replacement is prepared.
            if FolderShell67.enabled, FolderArtwork.shared.image(folder) != nil,
               compactPictureTask == nil {
                compactPictureRequest = nil
                loadCompactPicture(.folder(folder), id: id, symbol: "folder")
                return
            }
            if compactTab.picture == nil {
                loadCompactPicture(.folder(folder), id: id, symbol: "folder")
            }
        } else if isShowingHome, let browser = homeView?.browser {
            let symbol = shownTab == .folders ? "folder" : "house"
            guard case .folder(let folder) = browser.location else {
                presentCompactPicture(browser.selectedCardPicture, id: browser.selectedEntry?.id, symbol: symbol)
                return
            }
            let id = folder.absoluteString + "#" + (browser.selectedEntry?.id ?? "")
            let picture = browser.selectedCardPicture
            presentCompactPicture(picture, id: id, symbol: symbol)
            guard picture == nil, compactTab.picture == nil else { return }
            if let covers = homeSources?.folders.tabOverviewCovers(at: browser.location,
                                                                          selected: browser.selectedEntry),
               !covers.files.isEmpty {
                loadCompactPicture(.files(covers.files, applyingOrientation: true), id: id, symbol: symbol)
            }
        } else if let pdfReader {
            let id = pdfReader.url.absoluteString + "#\(pdfReader.pageIndex)"
            let picture = pdfReader.tabOverviewPageImage
            presentCompactPicture(picture, id: id, symbol: "doc.richtext")
            if picture == nil, compactTab.picture == nil, pdfReader.pageIndex == 0 {
                loadCompactPicture(.files([pdfReader.url], applyingOrientation: true), id: id, symbol: "doc.richtext")
            }
        } else if let comparisonView {
            let files = comparisonView.files
            let id = files.first.map { "comparison:" + $0.absoluteString }
            presentCompactPicture(nil, id: id, symbol: "rectangle.split.2x1")
            if compactTab.picture == nil, let id {
                loadCompactPicture(.files(files, applyingOrientation: session.appliesOrientation),
                                   id: id, symbol: "rectangle.split.2x1")
            }
        } else if let url = session.playlist?.current {
            let stamp = session.entry?.url == url ? session.entry?.sourceStamp : nil
            let revision = stamp ?? session.playlist?.stamps[url]
            let id = url.absoluteString + "#oriented=\(session.appliesOrientation)"
                + (revision.map { "&size=\($0.size)&modified=\($0.modified.timeIntervalSinceReferenceDate)" } ?? "")
            let picture = strip.cellPicture(for: url)
            presentCompactPicture(picture, id: id, symbol: "photo")
            if picture == nil, compactTab.picture == nil {
                loadCompactPicture(.files([url], applyingOrientation: session.appliesOrientation), id: id, symbol: "photo")
            }
        } else {
            presentCompactPicture(nil, id: nil, symbol: "macwindow")
        }
    }

    private func loadCompactPicture(_ request: CompactPictureRequest, id: String, symbol: String) {
        guard compactPictureTask == nil, compactPictureRequest != request else { return }
        compactPictureRequest = request
        let store = thumbnails
        compactPictureTask = Task(priority: .utility) { [weak self] in
            let image = await CompactPictureRasterizer.shared.picture(store: store, request: request)
            guard let self, !Task.isCancelled, self.compactPictureID == id, !self.isClosed else { return }
            self.compactPictureTask = nil
            if let image {
                self.compactTab.show(image, id: id, symbol: symbol)
            }
            else { self.updateCompactTab() }
        }
    }

    private actor CompactPictureRasterizer {
        static let shared = CompactPictureRasterizer()
        private static let maxPixel = 636

        func picture(store: ThumbnailStore, request: CompactPictureRequest) async -> CGImage? {
            guard !Task.isCancelled else { return nil }
            switch request {
            case .folder(let folder):
                return await FolderArtwork.shared.resolveTab(folder, store: store)
            case .files(let urls, let applyingOrientation):
                for url in urls {
                    guard !Task.isCancelled else { return nil }
                    if let image = await store.cell(url, maxPixel: Self.maxPixel,
                                                    applyingOrientation: applyingOrientation) { return image }
                }
                return nil
            }
        }
    }

    private func compactThumbnailChanged(_ url: URL) {
        guard !isClosed, compactTab.picture == nil else { return }
        if isShowingHome {
            guard let browser = homeView?.browser, case .folder(let folder) = browser.location,
                  folder == url.deletingLastPathComponent() else { return }
        } else {
            guard session.playlist?.current == url || pdfReader?.url == url ||
                    comparisonView?.files.contains(url) == true else { return }
        }
        // A ready notification can arrive during an unsuccessful lookup.
        compactPictureRequest = nil
        scheduleCompactPictureRefresh()
    }

    private func scheduleCompactPictureRefresh() {
        guard !compactPictureRefreshScheduled, compactTab.picture == nil else { return }
        compactPictureRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.compactPictureRefreshScheduled = false
            self.updateCompactTab()
        }
    }

    /// What the browser last said the window's title and subtitle are (`HomeBrowserView.onWindowText`).
    private var homeWindowText: (title: String, subtitle: String)?

    // MARK: Home (Home spec §2.1, Photos style spec §3)

    /// Home over the viewer: the sidebar beside the browser of folders, Recent, Sessions and Stash.
    var isShowingHome: Bool { directFolder.map { !$0.container.isHidden && !$0.container.coveringViewer } ?? homeView.map { !$0.isHidden } ?? false }
    /// The Home tab on screen, by the browser's location (a place or a folder is Folders).
    var shownTab: HomeTab { directFolder.map { HomeCollections.tab(of: $0.location) } ?? homeView.map { HomeCollections.tab(of: $0.browser.location) } ?? .recent }
    var isShowingRecent: Bool { isShowingHome && shownTab == .recent }
    private var isShowingRecentCards: Bool {
        isShowingHome && (directFolder?.location ?? homeView?.browser.location) == .source(HomeCollections.recent)
    }
    var isShowingStash: Bool { isShowingHome && shownTab == .stash }
    var isShowingFolders: Bool { isShowingHome && shownTab == .folders }

    /// Home's browser while it is on screen and not on Stash's page: a mouse's back and forward buttons go to it.
    var browserView: HomeBrowserView? { isShowingHome && !isShowingStash ? homeView?.browser : nil }

    var benchFileViewThumbnails: (ready: Int, visible: Int) { homeSources?.folders.benchThumbnails ?? (0, 0) }
    var benchStripThumbnails: (ready: Int, visible: Int) { strip.benchThumbnails }
    func showBenchStrip() { strip.setStripVisibility(true) }

    #if DEBUG
    var benchStripCoverage: (bins: Int, seen: Int, complete: Bool, current: Int)? { strip.benchViewingCoverage }
    var isBenchStripPressed: Bool { strip.isPressed }
    func benchFolderCardID(for folder: URL) -> String? { homeSources?.folders.benchFolderCardID(for: folder) }
    func benchFolderCoverage(for folder: URL) -> PhotoProgress? { homeSources?.folders.benchFolderCoverage(for: folder) }
    func benchFolderStripProgress(_ folder: URL) -> PhotoProgress? { folderSlots?.benchFolderProgress(folder) }
    func showBenchFolderStrip(_ shown: Bool) { folderSlots?.setBenchFoldersVisible(shown) }
    func benchViewerReceivesKey(_ event: NSEvent) -> Bool {
        guard let window = window as? ViewerWindow else { return false }
        var delivered = false
        let handler = window.onKeyDown
        window.onKeyDown = { _ in delivered = true; return true }
        defer { window.onKeyDown = handler }
        window.sendEvent(event)
        return delivered
    }
    func benchStripIgnoresScroll(_ event: NSEvent) -> Bool {
        if case .ignore? = strip.view.routeScroll?(event) { return true }
        return false
    }
    func configureBenchStrip(mode: StripWindowMode, coverage: Bool) {
        var config = Settings.shared.config
        config.stripWindow = mode
        config.stripViewingCoverage = coverage
        strip.apply(config)
    }
    func hideBenchStrip() { strip.setStripVisibility(false) }
    func scrubBenchStripCoverage(fractions: [Double], commit: Bool) -> Bool {
        strip.benchViewingCoverageScrub(fractions: fractions, commit: commit)
    }
    #endif

    /// File › Stash Library (⇧⌘L): Home on Stash.
    @objc func showStashLibrary(_ sender: Any?) { showHome(tab: .stash) }

    /// File › Home (⇧⌘H), the `home` action.
    /// File › Home (⇧⌘H): Home over the viewer; on Home, its start page, as a browser's Home.
    @objc func showHomeScreen(_ sender: Any?) {
        if isShowingHome { showStartPage() } else { showHome() }
    }

    /// The toolbar's house and ⇧⌘H on Home: `home-start` (Stash only with `stash-url` set, else Recent; `folders`:
    /// Places). The browser's own move, so `home-tab` follows it as after a click in the sidebar.
    private func showStartPage() {
        if let host = directFolder { host.load(MissionStartPage.location); return }
        guard let homeView else { return }
        let start = Settings.shared.config.homeStart
        let shown = availableHomeTab(start)
        homeView.browser.show(shown == .recent ? MissionStartPage.location : HomeCollections.location(of: shown) ?? .places, selecting: nil)
    }

    /// File › Hide Sidebar / Show Sidebar (⌃⌘S) and the toolbar's button: kept as `home-sidebar`.
    @objc func toggleHomeSidebar(_ sender: Any?) {
        if let host = directFolder, isShowingHome, host.page.running { host.header.onCommand?(.sidebar); return }
        guard let homeView, isShowingHome else { return }
        if let folderPresentation, folderPresentation.running { folderPresentation.toggleSide(); return }
        homeView.isSidebarVisible.toggle()
        Settings.shared.saveAsDefault(["home-sidebar": homeView.isSidebarVisible ? "yes" : "no"])
    }

    func restoreHomeSidebarAfterTabSelection() {
        if let directFolder, isShowingHome {
            directFolder.page.applySidebarPreference()
            return
        }
        guard let homeView else { return }
        if isShowingHome {
            homeView.isSidebarVisible = Settings.shared.config.homeSidebar
        }
    }

    /// File › Hide Path Bar / Show Path Bar (⌥⌘P): kept as `home-path-bar`.
    @objc func toggleHomePathBar(_ sender: Any?) {
        guard let homeView, isShowingHome else { return }
        homeView.browser.showsPathBar.toggle()
        Settings.shared.saveAsDefault(["home-path-bar": homeView.browser.showsPathBar ? "yes" : "no"])
    }

    @objc func toggleSidebar(_ sender: Any?) {
        toggleHomeSidebar(sender)
    }

    /// Home over the viewer on `tab` (nil: `home-tab`); Stash only with `stash-url` set, else Recent. Recent and the
    /// sessions are read afresh each time they are shown; Folders keeps its location or reveals the current photo.
    func showHome(tab: HomeTab? = nil, revealCurrentPhoto: Bool = false, startPage: Bool = false) {
        if !labelsPinned { removeLabels() }
        replacingViewerContentForHistory = true
        defer { replacingViewerContentForHistory = false }
        surfaceColour.cancel()
        recentOpen.cancel()
        let documentURL = pdfReader?.url
        clearCustomViewer()
        if let window { registry?.dismissTabOverview(in: window, restoreFocus: false) }
        folderSlots?.setActive(false)
        guard let window else { return }
        windowedToolbarReveal.setEnabled(false, for: window)
        let returningFromViewer = !isShowingHome
        if returningFromViewer {
            zoomTransit.end()
        }
        let config = Settings.shared.config
        let wanted = tab ?? config.homeTab
        let shown = availableHomeTab(wanted)
        if shown == .webImages, returningFromViewer || shownTab != .webImages {
            DebugLog.measureTurn(hasShownHome ? "return to Web Images page" : "open Web Images page")
        }
        webImageActionsView?.isHidden = true
        webImageViewer?.pause()
        if useDirectFolders, homeView == nil {
            let reveal = returningFromViewer || revealCurrentPhoto ? (documentURL ?? session.playlist?.current) : nil
            showDirectFolder(window, tab: shown, start: startPage, returning: returningFromViewer, reveal: reveal)
            return
        }
        if directFolder != nil { retireDirectFolder() }
        let view = homeView ?? makeHome()
        if !isShowingHome { titleVisibilityBeforeHome = window.titleVisibility }
        attachHome(view)
        view.isHidden = false
        enterBrowser(window, returning: returningFromViewer)
        view.sidebarWidth = CGFloat(config.homeSidebarWidth)
        view.isSidebarVisible = config.homeSidebar
        view.isParked = false
        homeSources?.folders.isPaused = false
        homeSources?.home.photos.isPaused = !photosIsVisible
        applyBrowserSettings()
        returnsTo = nil
        let browser = view.browser
        let handoff = pendingFolderHandoff
        pendingFolderHandoff = nil
        let revealTarget = (handoff?.visible != true && (returningFromViewer || revealCurrentPhoto)) ?
            (documentURL ?? session.playlist?.current).map { BrowseTarget.location(for: $0) } : nil
        if let handoff, shown == .folders, !startPage,
           revealTarget == nil || revealTarget?.location == handoff.history.current {
            let selected = revealTarget?.select ?? handoff.selection
            browser.resumeFolder(history: handoff.history, selection: selected,
                                 anchor: selected == handoff.selection ? handoff.anchor : nil,
                                 filter: handoff.filter, includesSubfolders: handoff.recursive,
                                 selectionBookmark: selected == handoff.selection ? handoff.bookmark : nil)
        } else if startPage {
            browser.show(MissionStartPage.location, selecting: nil)
        } else if returningFromViewer, let current = session.playlist?.current, let album = PhotosLocation.album(in: current),
           tab == nil || tab == .recent {
            browser.show(.source(PhotosLocation.collection(album)), selecting: current.absoluteString)
        } else if shown == .folders {
            let viewerLocation = (returningFromViewer || revealCurrentPhoto) ? (documentURL ?? session.playlist?.current).map { current in
                let target = BrowseTarget.location(for: current)
                if case .folder(let currentFolder) = target.location, case .folder(let root) = browser.location {
                    let existingRoot = root.quicklyStandardized
                    if currentFolder.path == existingRoot.path || (browser.includesSubfolders
                        && currentFolder.pathComponents.starts(with: existingRoot.pathComponents)) {
                        return (location: browser.location, select: target.select)
                    }
                }
                return target
            } : nil
            if let start = viewerLocation {
                browser.lastOpenedID = start.select
                browser.show(start.location, selecting: start.select)
            } else if let restore = restoreBrowserAt {
                restoreBrowserAt = nil
                var anchor = restore.browser?.anchor
                if let id = anchor?.id { anchor?.id = BrowseTarget.restoredCardID(id) }
                browser.resumeFolder(history: BrowserHistory(start: .folder(restore.folder)),
                    selection: restore.browser?.selection.map(BrowseTarget.restoredCardID), anchor: anchor,
                    filter: restore.browser?.filter ?? BrowserFilter(), includesSubfolders: restore.browser?.recursive == true,
                    selectionBookmark: restore.browser?.selectedItems)
            } else if !hasBrowsed {
                startBrowser(browser, last: (registry?.browserPlaces ?? BrowserPlaces(database: nil)).lastFolder)
            } else if HomeCollections.tab(of: browser.location) != .folders {
                browser.show(browser.lastBrowsed, selecting: nil)
            }
        } else if let location = HomeCollections.location(of: shown) {
            if browser.location != location { browser.show(location, selecting: nil) }
            else if hasShownHome, shown != .everything, shown != .webImages { browser.reload() }
        }
        hasShownHome = true
        syncFolderPresentation()
        updateBrowserPanels()
        updateBrowserInspectorActivity()
        if shown != .stash, shown != .everything, shown != .webImages {
            window.makeFirstResponder(browser)
        }
        if let handoff, let range = handoff.filterSelection, handoff.history.current == browser.location {
            missionHeader?.refresh()
            missionHeader?.resumeFilter(range)
        }
        scheduleBrowserRecovery()
        DebugLog.log("home shown: \(shown)")
        updateRecentResumeDetails()
        updateTitle()
        updateBackButton()
    }

    /// Shared by the direct and compatibility hosts after their content becomes visible.
    private func enterBrowser(_ window: NSWindow, returning: Bool) {
        if returning { setViewerCoveredByHome(true) }
        updatePlayback()
        window.titlebarAppearsTransparent = true
        strip.setPhotosWorkVisible(false)
        session.setPhotosViewerVisible(false)
        window.titleVisibility = .hidden
        if let source = directFolder?.fileToolbar {
            window.titlebarAppearsTransparent = false
            windowToolbarController.show(source)
            updateFileToolbarMode()
            windowToolbarController.toolbar.isVisible = true
        } else if windowToolbarController.toolbar.isVisible {
            windowToolbarController.toolbar.isVisible = false
        }
    }

    @objc private func updateFileToolbarMode() {
        guard isShowingHome, directFolder?.fileToolbar != nil else { return }
        let mode: NSToolbar.DisplayMode = directFolder?.header.gridTools != nil || MissionToolbarStyle.current == .compact ? .iconOnly : .iconAndLabel
        if windowToolbarController.toolbar.displayMode != mode { windowToolbarController.toolbar.displayMode = mode }
    }

    private func updateBrowserPanels() {
        refreshMissionTabs()
        applyFullScreenToolbar()
        applyInfoPanel()
    }

    func hideHome() {
        if !labelsPinned { removeLabels() }
        recentOpen.cancel()
        folderSlots?.setActive(session.playlist?.current.isFileURL == true)
        guard isShowingHome else { return }
        if let window { registry?.dismissTabOverview(in: window, restoreFocus: false) }
        homeSources?.collections.stopRecent()
        zoomTransit.cancelReturn()
        zoomTransit.prepareCover()
        browserTab.transition(to: .hidden)
        folderPresentation?.sync()
        homeView?.isHidden = true
        directFolder?.sync()
        if directFolder?.container.coveringViewer != true { directFolder?.container.isHidden = true }
        homeSources?.home.startPage?.pause()
        updateRecentResumeDetails()
        // Transition capture checks the first responder when the viewer is uncovered.
        window?.makeFirstResponder(viewerView)
        setViewerCoveredByHome(false)
        updatePlayback()
        strip.setPhotosWorkVisible(photosIsVisible)
        session.setPhotosViewerVisible(photosIsVisible)
        homeView?.isParked = true
        updateBrowserInspectorActivity()
        applyInfoPanel()
        refreshMissionTabs()
        windowToolbarController.toolbar.displayMode = viewerToolbar.nsToolbar.displayMode
        windowToolbarController.show(viewerToolbar.nsToolbar)
        // Restore whether the viewer's toolbar is enabled. In full screen it stays
        // attached and AppKit reveals it with the native window controls.
        if isFullScreen {
            applyFullScreenToolbar()
        } else {
            applyToolbarVisibility()
        }
        toolbarWasWanted = toolbarWanted
        window?.titlebarAppearsTransparent = false
        if let titleVisibilityBeforeHome {
            window?.titleVisibility = titleVisibilityBeforeHome
            self.titleVisibilityBeforeHome = nil
        }
        homeSources?.folders.isPaused = true
        homeSources?.home.photos.stop()
        homeSources?.home.photos.isPaused = true
        updateBackButton()
        updateTitle()
        updateWebImageViewer()
    }

    private func setViewerCoveredByHome(_ covered: Bool) {
        defer { refreshTrackball() }
        viewerView.browser62(covered)
        if fileHistoryCoveredByHome != covered {
            fileHistoryCoveredByHome = covered
            if covered {
                pausePhotoShowForInput()
                viewerView.cancelLongImageInput()
                stopExactSubjectAnalysis()
            } else if requestsSubjectPanAnalysis { askSubjects() }
            viewerView.sessionDidChange()
            updateLongImageStripClearance()
        }
        loadingIndicator.isViewerShown = !covered
        updateStripCoverage()
        viewerView.setUpscaleCovered(covered)
    }

    private func applyToastPosition() {
        // Deactivate first: the three are alternatives for one axis and must never be active together.
        keyToastLeft.isActive = false
        keyToastCenter.isActive = false
        keyToastRight.isActive = false
        let position = Settings.shared.config.toastPosition
        (position.column < 0 ? keyToastLeft : position.column > 0 ? keyToastRight : keyToastCenter).isActive = true
        applyToastRows()
    }

    /// The toast's row: a top one stands under the bar while the bar shows (it is always at the top), else at the window's
    /// edge; a bottom one stands above the strip.
    private func applyToastRows() {
        let top = Settings.shared.config.toastPosition.isTop
        for constraint in [keyToastAboveStrip, keyToastBelowBar, keyToastAtTop] { constraint.isActive = false }
        (top ? (!statsBar.isHidden ? keyToastBelowBar : keyToastAtTop) : keyToastAboveStrip).isActive = true
    }

    /// A toolbar slider of the colour values: recorded for the folder like the keys' steps.
    private func setColourValue(_ key: String, _ value: Double) {
        guard let folder else { return }
        folderSettings.set(key, FolderAdjust.text(value), for: folder)
    }

    private func statusChoices() -> ViewerStatusChoices {
        let rules = ZoomRules(config: effectiveConfig)
        let boxes = session.entry.flatMap { session.subjectBoxes($0.url) }
        let groups = boxes.map { boxes in rules.stepKinds.filter {
            SubjectFraming.composition(boxes, kind: $0, options: rules.composition, imageSize: self.session.transform.imageSize) != nil
        } } ?? []
        return .init(profiles: ["Vision"] + effectiveConfig.detectorSetup.modes.map(\.name),
                     groups: groups, selectedGroup: session.browse.followed)
    }

    private var canMarkExample: Bool {
        MissionWorkspace.contextEditorEnabled && ordinaryStatus?.photo != nil && !isShowingHome && !isShowingComparison && !viewerView.isHiddenOrHasHiddenAncestor
    }

    @objc func inspectDirector(_ sender:Any?) {
        guard MissionWorkspace.contextEditorEnabled else { return }
        let settings = viewerView.contextSettings
        let report = viewerView.contextReport
        guard let caption = settings.mode == 0 ? singleCaption : report?.caption else { return }
        let mode = settings.mode == 0 ? "Single" : settings.mode == 1 ? "Window" : "Story"
        let menu = NSMenu()
        menu.autoenablesItems = false
        let hint = caption.hint(mode:mode,settings:settings,tuning:viewerView.montageOptions.tuning)
        for line in [report?.title].compactMap({ $0 }) + hint.components(separatedBy:"\n") {
            menu.addItem(withTitle:line,action:nil,keyEquivalent:"")
        }
        menu.popUp(positioning:nil,at:NSPoint(x:viewerView.bounds.midX,y:viewerView.bounds.midY),in:viewerView)
    }

    var directorProfileName:String { activeSetup?.name ?? effectiveConfig.selectedCameraProfile?.name ?? "Vision" }

    @objc func moreLikeThis(_ sender: Any?) {
        guard canMarkExample else { return }
        let panels = viewerView.examplePanels()
        guard !panels.isEmpty else { return }
        let mode = viewerView.contextSettings.mode
        let caption = mode == 0 ? singleCaption : viewerView.contextReport?.caption
        let profile = directorProfileName
        let book = DirectorExample.Book(profile:profile,defaults:Settings.detectorPreferences)
        let sample = viewerView.montageReadout(at:CACurrentMediaTime())
        let example = DirectorExample(panels:panels,layout:caption?.layout ?? "Single",
            theme:caption?.theme,stage:caption?.stage,purpose:caption?.purpose,mode:mode,
            seconds:sample.span > 0 ? sample.span/max(0.01,sample.rate) : caption?.seconds)
        let menu = NSMenu()
        menu.autoenablesItems = false
        let saved = book.examples
        let selected = saved.first { $0.matches(example) }?.reasons ?? []
        menu.addItem(withTitle:"More Like This · " + profile,action:nil,keyEquivalent:"").isEnabled = false
        for reason in DirectorExample.Reason.allCases {
            let item = menu.addItem(withTitle:reason.rawValue,action:#selector(markExample(_:)),keyEquivalent:"")
            item.target = self
            item.representedObject = (book, example, reason)
            item.state = selected.contains(reason) ? .on : .off
            if reason == .theme { item.isEnabled = example.theme?.isEmpty == false }
            if reason == .rhythm { item.isEnabled = example.seconds != nil }
        }
        menu.addItem(.separator())
        if let last = saved.last, let reason = last.reasons.last {
            let undo = menu.addItem(withTitle:"Remove latest mark · " + reason.rawValue,
                                    action:#selector(markExample(_:)),keyEquivalent:"")
            undo.target = self
            undo.representedObject = (book,last,reason)
        }
        menu.addItem(withTitle:"Preferences apply to the next directed edit",action:nil,keyEquivalent:"").isEnabled = false
        menu.popUp(positioning:nil,at:NSPoint(x:viewerView.bounds.midX,y:viewerView.bounds.midY),in:viewerView)
    }

    @objc private func markExample(_ sender:NSMenuItem) {
        guard let (book,example,reason) = sender.representedObject as? (DirectorExample.Book, DirectorExample, DirectorExample.Reason) else { return }
        let added = book.toggle(reason,for:example)
        toast.show((added ? "Saved · " : "Removed · ") + reason.rawValue + " · " + book.profile)
    }

    private func performStatusAction(_ action: ViewerStatusAction) {
        switch action {
        case .inspectDirector: inspectDirector(nil)
        case .moreLikeThis: moreLikeThis(nil)
        case .labels: showLibraryMatches()
        case .position(let index):
            guard let count = session.playlist?.files.count, (0..<count).contains(index) else { return }
            session.scrub(to: index)
            session.endScrub()
        case .zoomPercent(let percent): viewerView.setManualZoom(percent: percent)
        case .workflow(let workflow): selectZoomWorkflow(workflow)
        case .mode(let mode): setSmartZoomMode(mode)
        case .profile(let name): setDetector(name == "Vision" ? nil : name)
        case .group(let kind):
            session.browse.followed = kind
            viewerView.frameSubjectNow()
            folderSlots?.refreshSmartZoom()
        default: break // Info, key bindings and steps are routed by the toolbar's existing actions.
        }
    }

    private let ball = PointingMotionCapture()
    private var requestedBall: String?
    private var ballHeld = false
    private var lastRingStep: TimeInterval?

    private func trackballInput(ring: Bool, direction: Int, at time: TimeInterval, complete: Bool = true) {
        guard canReceiveTrackball else { return }
        let zoom = ring == effectiveConfig.trackballRingZoom && !(ring && ball.isActive && trackballVideo)
        if !zoom {
            guard complete else { return }
            // AppKit may deliver the same completed event twice.
            if ring && time > 0 {
                guard time != lastRingStep else { return }
                lastRingStep = time
            }
        }
        pausePhotoShowForInput()
        if zoom {
            viewerView.trackballTurn(direction, at: time)
        } else {
            viewerView.cancelTrackballFrames()
            viewerView.ringStep(down: ring ? direction < 0 : direction > 0, at: time)
        }
    }
    private var ballMonitor: Any?
    private var autoPhoto: URL?
    private var automaticBall = false
    private(set) var autoPanHidesPanels = false

    private func updateStripCoverage() {
        strip.setControlsCovered(fileHistoryCoveredByHome || isTabOverviewVisible || autoPanHidesPanels)
    }

    // Derive a temporary layout from successful capture. Never toggle or
    // persist the user's pins. A failed capture leaves the viewer untouched.
    private func updateBallPanels() {
        let hide = automaticBall && viewerView.trackballCaptured && !trackballVideo
        guard !isClosed, !isTerminating, hide != autoPanHidesPanels else { return }
        autoPanHidesPanels = hide
        folderSlots?.setPanSuppressed(hide)
        updateStripCoverage()
        applyStripLayout()
        refreshMissionTabs()
        applyStatsLayout()
        applyInfoPanel()
    }

    private var canReceiveTrackball: Bool {
        !isClosed && NSApp.isActive && window?.isKeyWindow == true && window?.attachedSheet == nil &&
        NSApp.modalWindow == nil && !(window?.firstResponder is NSText) && !isTabOverviewVisible &&
        !isShowingHome && !cheatSheet.isOpen && !fileHistoryCoveredByHome && !hasCustomViewer && !viewerView.isHiddenOrHasHiddenAncestor &&
        !viewerView.timeScrubbing && session.playlist != nil
    }

    // A video has a playlist position but no photo-cache entry. Keep navigation
    // and capture alive while the player owns the picture or a photo loads.
    private var trackballVideo: Bool {
        (session.playlist?.current).flatMap(PlaybackMedia.candidate) == .video
    }

    private var canPanWithBall: Bool {
        canReceiveTrackball && session.entry?.url == session.playlist?.current
    }

    private var canCaptureTrackball: Bool {
        canReceiveTrackball && (session.entry?.url == session.playlist?.current || trackballVideo)
    }

    #if DEBUG
    var benchPlayback: EmbeddedPlayback? { embeddedPlayback }
    #endif

    private func suspendTrackball(forget: Bool = false) {
        if forget {
            requestedBall = nil
            automaticBall = false
            autoPhoto = session.playlist?.current
        }
        ballHeld = false
        embeddedPlayback?.endBallScrub()
        viewerView.cancelTrackballFrames()
        viewerView.trackballCaptured = false
        ball.stop()
        updateBallPanels()
        if let ballMonitor { NSEvent.removeMonitor(ballMonitor); self.ballMonitor = nil }
    }

    func trackballMotion(_ sample: PointingMotionSample) {
        guard !ballHeld else { return }
        guard canReceiveTrackball else { suspendTrackball(); return }
        if session.entry == nil, trackballVideo {
            guard sample.x != 0 else { return }
            pausePhotoShowForInput()
            embeddedPlayback?.scrubVideo(sample, speed: effectiveConfig.trackballVideoSpeed)
        } else if canPanWithBall {
            pausePhotoShowForInput()
            viewerView.trackballPan(sample)
        }
    }

    private var pointerInToolbar: Bool {
        guard let window, window.toolbar?.isVisible == true else { return false }
        let point = window.mouseLocationOutsideOfEventStream
        if point.y >= window.contentLayoutRect.maxY { return true }
        // Full-screen toolbars can slide over the content without resizing it.
        return viewerToolbar.pointerOverStatusRow
    }

    func refreshTrackball() {
        guard canCaptureTrackball else {
            if ball.isActive && !canReceiveTrackball { suspendTrackball() }
            return
        }
        let profile = (NSApp.delegate as? AppDelegate)?.motionProfile ?? .empty
        if effectiveConfig.trackballPanAuto, autoPhoto != session.playlist?.current, let source = profile.motionSource {
            autoPhoto = session.playlist?.current
            requestedBall = source
            automaticBall = true
        }
        if ball.isActive { updateBallPanels(); return }
        guard let source = requestedBall else { return }
        // Do not freeze the pointer on the native toolbar, including when
        // resuming a suspended capture after an interaction with a sheet.
        if automaticBall && pointerInToolbar {
            requestedBall = nil
            automaticBall = false
            return
        }
        viewerView.cancelTrackballFrames()
        ball.profile = profile
        ball.onOtherMouse = { [weak self] in self?.suspendTrackball(forget:true) }
        guard ball.start(sourceName:source, onMove:{ [weak self] sample in
            self?.trackballMotion(sample)
        }, onDisconnect:{ [weak self] in self?.suspendTrackball(forget:true) }) else {
            requestedBall = nil
            automaticBall = false
            autoPhoto = nil
            return
        }
        viewerView.trackballCaptured = true
        updateBallPanels()
        ballMonitor = NSEvent.addLocalMonitorForEvents(matching:[.keyDown,.scrollWheel]) { [weak self] event in
            if event.type == .scrollWheel {
                guard let self, canReceiveTrackball, NativeWheel.isTimed(event.cgEvent) else { return event }
                pausePhotoShowForInput()
                viewerView.scrollWheel(with:event)
                return nil
            }
            guard event.keyCode == 53 else { return event }
            self?.suspendTrackball(forget:true)
            return nil
        }
    }

    func pointingCommand(_ request: String, profile: PointingProfile = .empty) {
        if request == "modifierUp" {
            ballHeld = false
            if ball.isActive { CGAssociateMouseAndMouseCursorPosition(0) }
            viewerView.holdTimeScrub(false)
            return
        }
        guard NSApp.isActive, window?.isKeyWindow == true, window?.attachedSheet == nil,
              !(window?.firstResponder is NSText), !isShowingHome, !isShowingComparison,
              !hasCustomViewer, session.playlist != nil else { return }
        let parts = request.split(separator: ":", maxSplits: 1)
        if session.entry == nil {
            switch parts.first {
            case "cinema", "playCamera":
                guard trackballVideo, canReceiveTrackball else { return }
                pausePhotoShowForInput()
                embeddedPlayback?.togglePlayback()
                return
            case "toggleScrub", "togglePan", "zoomIn", "zoomOut": break
            default: return
            }
        }
        switch parts.first {
        case "toggleScrub", "togglePan":
            if ball.isActive || requestedBall != nil {
                suspendTrackball(forget:true)
                toast.show("Trackball pointer")
                return
            }
            guard parts.count == 2, canCaptureTrackball else { return }
            pausePhotoShowForInput()
            autoPhoto = session.playlist?.current
            automaticBall = false
            requestedBall = String(parts[1])
            refreshTrackball()
            toast.show(ball.isActive ? "Trackball pan · Esc to leave" : "Trackball unavailable")
        case "toggleTimeScrub":
            suspendTrackball(forget:true)
            if viewerView.timeScrubbing { viewerView.stopTimeScrub(); toast.show("Time scrub off"); return }
            guard parts.count == 2 else { return }
            pausePhotoShowForInput()
            guard viewerView.contextCinemaEnabled else { toast.show("Select Cinematic to scrub time"); return }
            toast.show(viewerView.startTimeScrub(source: String(parts[1]), profile: profile) ?
                       "Time scrub · → forward · Esc to leave" : "Time scrub unavailable")
        case "modifierDown":
            ballHeld = true
            if ball.isActive { viewerView.cancelTrackballFrames() }
            viewerView.holdTimeScrub(true)
        case "zoomIn", "zoomOut":
            // The pointing port labels right roller directions as zoom commands.
            trackballInput(ring: false, direction: request == "zoomIn" ? 1 : -1, at: CACurrentMediaTime())
        case "manual", "smart", "cinema":
            viewerView.stopTimeScrub()
            selectZoomWorkflow(request == "manual" ? .manual : request == "smart" ? .smart : .cinema)
        case "playCamera":
            viewerView.stopTimeScrub()
            viewerView.toggleMontagePlayback()
        case "autoUp", "autoDown", "vibranceUp", "vibranceDown", "toggleAutoColor", "toggleVibrance",
             "toggleDirector", "toggleSmartZoom", "toggleFitActual", "cycleStats", "toggleInfoPanel":
            _ = controlSurfaceReply(request)
        default: break
        }
    }

    func controlSurfaceReply(_ request: String) -> [String: String] {
        guard !isShowingHome, !isShowingComparison, session.playlist != nil else { return ["status": "No photo"] }
        let allowed: Set<KeyAction> = [.previous, .next, .toggleAutoColor, .toggleVibrance, .zoomIn, .zoomOut,
            .toggleFitActual, .toggleSmartZoom, .toggleDirector, .cycleDetectorMode, .toggleSpread, .toggleInfoPanel,
            .toggleStrip, .cycleStats, .toggleFullScreen, .previousDetectorMode, .fitWidth, .fill,
            .toggleKeepZoom, .toggleSubjects, .toggleGrain, .toggleDeband]
        switch request {
        case "autoDown", "autoUp":
            let delta = request == "autoUp" ? 0.05 : -0.05
            setColourValue("auto-color-strength", min(1, max(0, effectiveConfig.autoColorStrength + delta)))
        case "vibranceDown", "vibranceUp":
            let delta = request == "vibranceUp" ? 0.05 : -0.05
            setColourValue("vibrance-amount", min(1, max(0, effectiveConfig.vibranceAmount + delta)))
        default: break
        }
        if let action = KeyAction(rawValue: request), allowed.contains(action) { performViewerAction(action) }
        let current = window?.isKeyWindow == true && NSApp.isActive && !hasCustomViewer &&
            session.entry?.url == session.playlist?.current ? comparisonPhoto : nil
        surfaceColour.receive(request, current: current)
        let status = session.imageStatus
        let config = effectiveConfig
        let zoomMode: String = switch session.transform.mode {
        case .fit: "Вписано"
        case .fitWidth: "По ширине"
        case .fitHeight: "По высоте"
        case .fill: "Заполнение"
        case .actual(1): "1:1"
        case .actual, .free: "Вручную"
        }
        return ["status": "ready", "colourToken": surfaceColour.token, "colourBefore": surfaceColour.active ? "1" : "0",
                "auto": config.autoColor ? "\(Int(config.autoColorStrength * 100))%" : "OFF",
                "vibrance": config.vibrance ? "\(Int(config.vibranceAmount * 100))%" : "OFF",
                "autoLevel": String(Int((config.autoColorStrength * 100).rounded())),
                "vibranceLevel": String(Int((config.vibranceAmount * 100).rounded())),
                "grain": config.grain != .off ? "ON" : "OFF", "deband": config.deband != .off ? "ON" : "OFF",
                "position": status.value(.position) ?? "—", "file": status.title,
                "zoom": "\(Int((session.transform.scale * 100).rounded()))%", "zoomMode": zoomMode,
                "profile": status.zoomDetails?.profile ?? "—", "subject": status.zoomDetails?.group ?? "—",
                "smart": status.zoomDetails.map { String(describing: $0.mode) } ?? "—",
                "spread": config.spread ? "ON" : "OFF", "info": status.value(.size) ?? "—",
                "format": status.value(.format) ?? "", "fileSize": status.value(.fileSize) ?? "",
                "exposure": status.value(.exposure) ?? "", "keep": config.keepZoomPosition ? "ON" : "OFF",
                "overlay": viewerView.subjectOverlayView.isOn ? "ON" : "OFF", "strip": strip.isPinned ? "ON" : "OFF",
                "width": session.transform.mode == .fitWidth ? "ON" : "OFF",
                "fill": session.transform.mode == .fill ? "ON" : "OFF"]
    }

    private func performViewerAction(_ action: KeyAction) {
        let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        item.representedObject = action.rawValue
        viewerView.performKeyAction(item)
    }

    /// Home goes into the window the first time it shows and stays there, hidden and parked (`HomeView.isParked`: its
    /// sidebar item collapsed, else the system keeps room for a sidebar in the viewer's toolbar, and in full screen
    /// put it a sidebar's width from the left edge) while the viewer shows. Taken out and put back on every Return it
    /// cost 25 ms of main thread each way on an M4 Max (docs/bench/2026-10-26-viewer-to-folders.md).
    private func attachHome(_ view: HomeView) {
        guard view.superview == nil, let container = window?.contentView else { return }
        container.addSubview(view, positioned: .below, relativeTo: cheatSheet)
        let header = MissionNavigationBar(home: view)
        missionHeader = header
        header.sidebarVisibility = { [weak self] in
            guard let page = self?.folderPresentation, page.running else { return nil }
            return page.sidebarVisible
        }
        header.onStart = { [weak view] in view?.browser.show(MissionStartPage.location, selecting: nil) }
        header.onSettings = { (NSApp.delegate as? AppDelegate)?.openSettings(page: nil) }
        header.onProgress = { [weak view] in view?.browser.showProgressPopover() }
        header.filterReturnView = { [weak view] in view?.browser }
        header.onNewTab = { [weak self] url in
            guard let self else { return }
            registry?.browseInNewTab(url, beside: self)
        }
        header.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(header, positioned: .below, relativeTo: cheatSheet)
        let navigation = MissionTabMount()
        browserTabMount = navigation
        headerStyle = MissionHeaderStyle(header)
        navigation.onHeight = { [weak view, weak header] height in view?.setTabStripHeight((header?.preferredHeight ?? 48) + height) }
        headerStyle?.changed = { [weak view, weak header, weak navigation] in
            view?.setTabStripHeight((header?.preferredHeight ?? 48) + (navigation?.bounds.height ?? 0))
        }
        container.addSubview(navigation, positioned: .below, relativeTo: cheatSheet)
        let details = RecentResumeDetails()
        recentResumeDetails = details
        container.addSubview(details, positioned: .below, relativeTo: cheatSheet)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            header.topAnchor.constraint(equalTo: container.topAnchor),
            header.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            navigation.topAnchor.constraint(equalTo: header.bottomAnchor),
            navigation.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            navigation.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            view.topAnchor.constraint(equalTo: container.topAnchor),
            view.bottomAnchor.constraint(equalTo: details.topAnchor),
            details.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            details.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            details.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }

    /// Home: the sidebar and the browser, made on first show; nil until then.
    private var homeView: HomeView?
    private lazy var browserTab = BrowserTab()
    private(set) var folderPresentation: NativeFolderPresentation?

    private func syncFolderPresentation() {
        let visible = isShowingHome && browserWindowIsVisible && !isTabOverviewVisible
        guard browserTab.phase != .closed else { return }
        browserTab.transition(to: visible ? .visible : (isShowingHome ? .parked : .hidden))
        if let host = directFolder { host.sync() }
        else if let homeView {
            missionHeader?.allowsNameFilter = !isShowingStart
            missionHeader?.updateSidebar(homeView.isSidebarVisible)
        }
    }

    private var missionHeader: MissionNavigationBar?
    private var headerStyle: MissionHeaderStyle?
    #if DEBUG
    // Exercise the presentation policy without changing Spaces on the test machine.
    func benchViewerPresentation(fullScreen: Bool, pinned: Bool) {
        if fullScreen != isFullScreen { setFullScreen(fullScreen) }
        if fullScreen {
            fullScreenToolbarOverride = true
            fullScreenToolbarPin = pinned
        }
        applyStatsLayout()
        window?.contentView?.layoutSubtreeIfNeeded()
    }
    func benchBallCapture(automatic:Bool, captured:Bool) {
        automaticBall = automatic
        viewerView.trackballCaptured = captured
        updateBallPanels()
    }
    var benchTabsVisible:Bool { windowTabs.strip?.isHidden == false }
    var benchViewerInset: CGFloat { (isFullScreen ? viewerAtScreenTop : viewerAtTop).constant }
    func benchReplayKeys(_ on: Bool) { (window as? ViewerWindow)?.replayKeyWindow = on }
    var benchTrackingNumbers: Bool { viewerToolbar.trackingNumbers }
    func closeBenchNumbers() { viewerToolbar.dismissNumbers() }
    #endif
    private func toggleNearbyPhotos() {
        guard !isClosed, !isShowingHome, !hasCustomViewer, !isTabOverviewVisible,
              viewerToolbar.hasPhoto, let window else { return }
        window.makeFirstResponder(viewerView)
        viewerView.neighbors.toggle()
    }

    private let windowTabs = MissionWindowTabs()

    fileprivate func scrollMissionTabs(_ event: NSEvent) -> Bool {
        guard let window, let strip = windowTabs.strip, strip.window === window,
              !strip.isHiddenOrHasHiddenAncestor,
              strip.bounds.contains(strip.convert(event.locationInWindow, from: nil)) else { return false }
        strip.scrollWheel(with: event)
        return true
    }
    private var appliedTabCaptions: Bool?
    private weak var browserTabMount: MissionTabMount?
    var missionTabImage: CGImage? { compactTab.picture }

    // Avoid a placeholder flash while CompactTabPreview downsamples the current cell.
    // Only the compact raster is stored when the tab becomes inactive.
    func missionDisplayImage(for photo: URL?) -> CGImage? {
        if let photo, !isShowingHome, !hasCustomViewer, session.playlist?.current == photo,
           let cell = strip.cellPicture(for: photo) { return cell }
        return missionTabImage
    }

    /// Borrow only resident filmstrip cells. A hidden strip must not cause
    /// requests for adjacent files or hold their images on inactive tabs.
    func missionPhotoContext(for url: URL) -> MissionTabStrip.PhotoContext {
        guard !isShowingHome, !hasCustomViewer, let list = session.playlist,
              list.current == url else { return .init() }
        func neighbor(_ index: Int) -> CGImage? {
            guard list.files.indices.contains(index) else { return nil }
            return strip.cellPicture(for: list.files[index])
        }
        return .init(previous: neighbor(list.index - 1), next: neighbor(list.index + 1))
    }

    func refreshMissionTabs() {
        guard !isClosed, let window else { return }
        let browsing = isShowingHome
        missionHeader?.isHidden = !browsing
        windowTabs.update(window: window, browser: browserTabMount, showingBrowser: browsing,
                          nativeBrowserToolbar: directFolder?.fileToolbar != nil,
                          registry: registry, owner: self)
    }

    private var isShowingStart: Bool {
        isShowingHome && (directFolder?.location ?? homeView?.browser.location) == MissionStartPage.location
    }

    private func updateStartPage() {
        if let host = directFolder { host.page.refreshStart(); return }
        guard let page = homeSources?.home.startPage else { return }
        guard isShowingStart, browserWindowIsVisible, !isTabOverviewVisible else { page.pause(); return }
        page.present(session.recent?.shown(limit: min(3, Settings.shared.config.recentCount)) ?? [])
    }

    private var recentResumeDetails: RecentResumeDetails?
    private var browserRecoveryPending = false
    private var noFilterMatches: BrowserActionPrompt?
    private var photoHiddenByFilter: BrowserActionPrompt?
    private var browserInspector: BrowserInspectorController?
    private var browserWindowIsVisible = true
    private var titleVisibilityBeforeHome: NSWindow.TitleVisibility?
    /// Home's sources (the view holds its source weakly: kept here).
    private var homeSources: (folders: FolderBrowserSource, collections: CollectionSource, home: LoupeHomeSource)?
    /// A place or a folder was shown: Folders goes back to it, not to the last run's folder.
    private var hasBrowsed = false
    private var hasShownHome = false
    private var homeObservers: [NSObjectProtocol] = []

    /// The browser's last folder goes to Loupe.db here (`BrowserPlaces.lastFolder`): one write after another, never on
    /// the main thread.
    private static let placesWriter = DispatchQueue(label: "local.loupe.browserPlaces", qos: .utility)

    private func configureDeleteConfirmation(_ folders: FolderBrowserSource) {
        folders.confirmDelete = { [weak self] count, name, answer in
            guard let window = self?.window, window.isVisible, window.attachedSheet == nil else { answer(false); return }
            let alert = NSAlert()
            alert.messageText = "Delete permanently?"
            alert.informativeText = count == 1
                ? "“\(name)” is on a volume without a Trash. It will be deleted right away."
                : "\(count) items are on volumes without a Trash. They will be deleted right away."
            alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
            alert.addButton(withTitle: "Delete").hasDestructiveAction = true
            alert.beginSheetModal(for: window) { answer($0 == .alertSecondButtonReturn) }
        }
    }

    var missionSessions: MissionTabSessions?

    private var activatingMission = false
    private var restoredCovers: Task<Void, Never>?

    func warmMissionCovers() {
        guard let sessions = missionSessions else { return }
        restoredCovers?.cancel()
        let pending = sessions.tabs.compactMap { tab -> (Int, URL, Bool)? in
            guard tab.id != sessions.selected, !tab.start, tab.surface == nil, tab.preview == nil,
                  tab.gallery == nil || tab.viewer != nil else { return nil }
            let url = tab.viewer ?? tab.folder
            guard url.isFileURL else { return nil }
            return (tab.id, url, tab.viewer == nil)
        }
        restoredCovers = Task(priority: .utility) { [weak self, weak sessions, thumbnails] in
            for (id, url, folder) in pending {
                guard !Task.isCancelled, self?.isClosed == false else { return }
                let cover = if folder && FolderShell67.enabled {
                    await FolderArtwork.shared.resolveTab(url, store: thumbnails)
                } else { await thumbnails.restoredTabCover(url, folder: folder, maxPixel: 202) }
                guard let picture = cover,
                      !Task.isCancelled, sessions?.acceptPreview(picture, for: id, url: url) == true else { continue }
                self?.registry?.scheduleMissionTabRefresh()
                await Task.yield()
            }
        }
    }

    func missionOverview() {
        if let window { registry?.showTabOverview(in: window) }
    }

    func captureMission() {
        guard !activatingMission else { return }
        guard let sessions = missionSessions else { return }
        var tab = sessions.current
        let zoomMemory = zoomMemorySnapshot
        tab.zoomMemory = zoomMemory.isEmpty ? nil : zoomMemory
        if let picture = missionTabImage { tab.preview = picture }
        if isShowingHome, let host = directFolder {
            if photosPendingOpen, let album = photosAlbum, let asset = photosWantedAsset {
                tab.viewer = PhotosLocation.assetURL(album: album, asset: asset, revision: "")
                tab.view = photosPendingView?.text
                tab.gallery = nil
            } else if let restoredTab, case .gallery = restoredTab {
                tab.gallery = restoredTab
                tab.viewer = nil
            } else {
                tab.viewer = nil
                tab.view = nil
                tab.gallery = nil
            }
            tab.start = host.location == MissionStartPage.location
            if tab.start, let page = host.gridMount.startPage { tab.startState = page.state }
            tab.surface = nil
            tab.surfaceTitle = nil
            tab.grid = host.gridAppearance
            tab.history = host.browserTab.collection.history
            if case .folder(let url) = host.location {
                tab.folder = url
                let collection = host.browserTab.collection
                tab.history.remember(selection: host.browserSelection, scroll: CGFloat(host.browserTab.scrollOffset), anchor: host.browserAnchor)
                tab.saved = SessionSnapshot.Browser(selection: host.browserSelection, anchor: host.browserAnchor,
                    style: tabGridStyle.own, selectedItems: collection.selectionBookmark,
                    filter: collection.filter, recursive: host.target.includesSubfolders)
            } else if !tab.start {
                tab.surface = host.location
                tab.surfaceTitle = host.locationTitle
                tab.saved = nil
            }
        } else if photosPendingOpen, let album = photosAlbum, let asset = photosWantedAsset {
            tab.viewer = PhotosLocation.assetURL(album: album, asset: asset, revision: "")
            tab.view = photosPendingView?.text
            tab.gallery = nil
        } else if !isShowingHome {
            switch sessionTab() {
            case .file(let path, let view):
                tab.viewer = URL(string: path).flatMap { PhotosLocation.asset(in: $0) != nil ? $0 : nil }
                    ?? URL(fileURLWithPath: path, isDirectory: false)
                tab.view = view
                tab.gallery = nil
            case .gallery:
                tab.gallery = sessionTab()
                tab.viewer = session.playlist?.current
                tab.view = session.currentViewText
            default: break
            }
        }
        sessions.current = tab
    }

    func activateMission() {
        guard !activatingMission, let tab = missionSessions?.current else { return }
        activatingMission = true
        levelPinch.cancel()
        defer { activatingMission = false }
        dropOpen?.cancel()
        dropOpen = nil
        stopPhotos()
        stashPicks.cancel()
        stashGallery = nil
        stashList = nil
        restoredTab = nil
        session.stashNavigator = nil
        restoreZoomMemory(tab.zoomMemory ?? AspectZoomMemory())
        tabGridStyle.restore(tab.saved?.style, memory: Settings.shared.config.gridStyleMemory)
        browserTab.collection.history = tab.history
        browserTab.rememberViewport(tab.saved?.anchor, offset: Double(tab.history.scroll(for: .folder(tab.folder)) ?? 0))
        browserTab.cards.resetPlace()
        directFolder?.target.includesSubfolders = false
        if NeighborOverview.enabled { viewerView.neighbors.cancel() }
        directFolder?.restoreGrid(tab.grid)
        directFolder?.page.beginLogicalTab(anchor: tab.saved?.anchor)

        restoreBrowserAt = tab.start || tab.surface != nil ? nil : (tab.folder, tab.saved)
        // Keep the browser parked between viewers. Its saved location is consumed on return.
        let photos = tab.viewer.flatMap(PhotosLocation.album(in:)) != nil
        let directViewer = FolderShell67.enabled && directFolder != nil && tab.viewer != nil && tab.gallery == nil && !photos
        if !directViewer { showHome(tab: .folders, startPage: tab.start) }
        if tab.start && !directViewer { directFolder?.gridMount.startPage?.restore(tab.startState) }
        if !tab.start { directFolder?.browserTab.collection.history = tab.history }
        if let gallery = tab.gallery {
            openSessionTab(gallery)
        } else if let url = tab.viewer, let album = PhotosLocation.album(in: url),
                  let asset = PhotosLocation.asset(in: url) {
            openPhotos(album: album, asset: asset, restoring: true, restoringView: tab.view.flatMap(SavedView.init(text:)))
        } else if let url = tab.viewer {
            returnsTo = .folders
            if isShowingHome { hideHome() }
            clearCustomViewer()
            session.recordsRecent = false
            if PDFFile.matches(url) { showPDF(url, view: tab.view, restoring: true) }
            else { session.openLogicalTab(url, view: tab.view.flatMap(SavedView.init(text:))) }
        }
        refreshMissionTabs()
    }

    @discardableResult func missionAdd(_ folder: URL, start: Bool = false) -> Int {
        guard let sessions = missionSessions else { return -1 }
        captureMission()
        let id = sessions.add(folder)
        sessions.current.start = start
        activateMission()
        return id
    }

    func missionSelect(_ id: Int) {
        guard let sessions = missionSessions, id != sessions.selected else { return }
        captureMission()
        if sessions.select(id) { activateMission() }
    }

    func missionReopen() {
        guard let sessions = missionSessions, sessions.canReopen, let window,
              window.attachedSheet == nil, !isClosed else { return }
        registry?.dismissTabOverview(in: window, restoreFocus: false)
        captureMission()
        if sessions.reopen() { activateMission() }
    }

    func missionClose(_ id: Int) {
        guard let sessions = missionSessions else { return }
        let current = sessions.selected
        if id == current { captureMission() }
        guard sessions.close(id) else { return }
        if current == id { activateMission() } else { refreshMissionTabs() }
    }

    private(set) var directFolder: DirectFolderHost?
    var useDirectFolders = false { didSet { session.pilotLimitsThumbnails = useDirectFolders } }
    private var lastDirectFolder: URL?

    private func createBrowserSources() -> (BrowserPlaces, FolderBrowserSource, CollectionSource, LoupeHomeSource) {
        let places = registry?.browserPlaces ?? BrowserPlaces(database: nil)
        let folders = FolderBrowserSource(thumbnails: thumbnails, places: places, settings: folderSettings,
                                          positions: registry?.positions ?? FolderPositions(database: nil),
                                          recent: session.recent, stores: registry?.pathStores ?? [])
        let collections = CollectionSource(thumbnails: thumbnails, recent: { [weak self] in
            self?.session.recent?.shown(limit: Settings.shared.config.recentCount) ?? []
        }, sessions: { [weak self] in await self?.registry?.sessions?.all() ?? [] }, stashPage: { [weak self] in
            self?.attachedStash()?.container
        }, resumeStore: session.recent, positions: positions)
        let source = LoupeHomeSource(folders: folders, collections: collections,
                                     hasStash: { StashLibrary.Source.current != nil },
                                     photos: PhotosBrowserSource(library: photosLibrary, sorts: photosSorts))
        collections.onRecent = { [weak self] entry, action in self?.recentChosen(entry, action) }
        collections.onRecentFirstUnseen = { [weak self] entry in self?.openFirstUnseenFromRecent(entry) }
        collections.onResumeSummaryChanged = { [weak self] in self?.updateRecentResumeDetails() }
        collections.onSession = { [weak self] saved, action in self?.sessionChosen(saved, action) }
        source.fileViewPluginActions = { [weak self] in
            self?.folderSlots?.pluginActions(for: .fileView).map { HomeMenuItem(id: $0.id, title: $0.label) } ?? []
        }
        source.onFileViewPluginAction = { [weak self] in self?.invokeSlotPluginAction($0) }
        source.onLibraryMatches = { [weak self] entry in self?.showLibraryMatches(entry: entry) }
        source.canCompareFileViewSelection = { [weak self] url in self?.comparisonSelection?.contains(url) == true }
        source.onCompareFileViewSelection = { [weak self] in self?.compareSelectedPhotos(nil) }
        folders.onBatchUpscale = { [weak self] in self?.startBatchUpscale($0) }
        collections.onStashFilter = { [weak self] i in
            let paths = ["/scenes", "/images", "/galleries"]
            guard let library = self?.attachedStash(), paths.indices.contains(i) else { return }
            library.page.navigate(to: paths[i])
        }
        collections.openPhotoOrFolder = { [weak self] in self?.choosePhotoOrFolder() }
        collections.showSetOnDisk = { [weak self] url in self?.goToSetOnDisk(url) }
        source.makeLibraryPage = { [weak self] in
            guard let self else { return nil }
            let page = LibraryPage(store: thumbnails, language: { [weak self] in
                self?.effectiveConfig.categoryLanguage == "ru"
            }) { [weak self] groups, view, title in
                self?.showLibrary(groups, view: view, title: title)
            }
            page.state.openFrame = { [weak self] files, current in
                guard let self else { return }
                pausePhotoShowForInput()
                clearCustomViewer()
                stopPhotos()
                stashPicks.cancel()
                hideHome()
                returnsTo = .folders
                session.openSource(files, current: current, cinematic: .immediate)
            }
            page.state.openFolder = { [weak self] folder in
                if let host = self?.directFolder { host.load(.folder(folder)) }
                else { self?.homeView?.browser.show(.folder(folder), selecting: nil) }
            }
            return page
        }
        source.webImagesTabVisible = browserWindowIsVisible
        folders.setHistoryWindowVisible(browserWindowIsVisible)
        source.onWebImageOpen = { [weak self] result, search in self?.openWebImage(result, in: search) }
        source.onWebImagesSettings = { (NSApp.delegate as? AppDelegate)?.openSettings(page: "web-images") }
        source.onEverythingOpen = { [weak self] url in
            guard let self else { return }
            if PDFFile.matches(url), let registry { registry.open(.file(url), openIn: .replace, from: self) }
            else { open(url) }
        }
        source.photos.onOpen = { [weak self] target, how in self?.openFromBrowser(target, how) }
        return (places, folders, collections, source)
    }

    #if DEBUG
    func makeLabSlot(_ window: NSWindow) -> DirectFolderHost {
        let (places, folders, collections, source) = createBrowserSources()
        let host = DirectFolderHost(tab: BrowserTab(), folders: folders, places: places,
                                    source: source, collections: collections, store: thumbnails, window: window)
        if let content = window.contentView {
            content.addSubview(host.container, positioned: .below, relativeTo: cheatSheet)
            NSLayoutConstraint.activate([
                host.container.topAnchor.constraint(equalTo: content.topAnchor),
                host.container.bottomAnchor.constraint(equalTo: content.bottomAnchor),
                host.container.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                host.container.trailingAnchor.constraint(equalTo: content.trailingAnchor)
            ])
        }
        return host
    }
    #endif

    private func openDroppedBrowserURL(_ url: URL) {
        guard let registry = self.registry else { return }
        let previousApp = NSWorkspace.shared.frontmostApplication
        self.dropOpen?.cancel()
        self.dropOpen = Task { [weak self, weak registry] in
            guard let requests = registry?.openRequests, let target = await requests.resolveDrop(url),
                  !Task.isCancelled, let self, !self.isClosed, let registry else { return }
            self.dropOpen = nil
            registry.open(target, openIn: .replace, from: self,
                          activating: WindowRegistry.canActivate(after: previousApp))
        }
    }

    private func makeDirectFolder(_ window: NSWindow) -> DirectFolderHost {
        let (places, folders, collections, source) = createBrowserSources()
        let host = DirectFolderHost(tab: browserTab, folders: folders, places: places, source: source,
                                    collections: collections, store: thumbnails, window: window)
        homeSources = (folders, collections, source)
        recentResumeDetails = host.details
        if StashLibrary.Source.current != nil { host.extraSources.append(("Library", .source(HomeCollections.stash))) }
        Task { [weak host] in
            if await SavedEverythingConnection.isConfigured() {
                host?.extraSources.append(("Everything", .source(HomeCollections.everything)))
            }
        }
        host.onDrop = { [weak self] in self?.openDroppedBrowserURL($0) }
        installLabels(in: host.inspector)
        directFolder = host
        host.gridTools.resize = { [weak self] change in self?.resizeBrowserCards(change) }
        host.restoreGrid(missionSessions?.current.grid)
        folderPresentation = host.page
        host.page.labOwner = self
        missionHeader = host.header
        browserTabMount = host.tabMount
        if let container = window.contentView {
            let top = host.fileToolbar == nil ? container.topAnchor : (window.contentLayoutGuide as! NSLayoutGuide).topAnchor
            container.addSubview(host.container, positioned: .below, relativeTo: cheatSheet)
            NSLayoutConstraint.activate([
                host.container.topAnchor.constraint(equalTo: top),
                host.container.bottomAnchor.constraint(equalTo: container.bottomAnchor),
                host.container.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                host.container.trailingAnchor.constraint(equalTo: container.trailingAnchor)
            ])
        }
        configureDeleteConfirmation(folders)
        folders.onOpen = { [weak self] target, how, recursive, filter in
            self?.openFromBrowser(target, how, recursive: recursive, unseenNameFilter: filter)
        }
        host.target.onToast = { [weak self] message, _ in self?.toast.show(message) }
        host.focusLibrary = { [weak self] in self?.stash?.page.focusPage() }
        host.onChoose = { [weak self] in self?.chooseStartFolder() }
        host.onNewTab = { [weak self] folder in
            guard let self else { return }
            self.registry?.browseInNewTab(folder, beside: self)
        }
        host.onFallback = { [weak self, weak host] place in
            guard let self, let host else { return }
            guard let sessions = self.missionSessions else {
                self.handoffFolder(to: place)
                return
            }
            // An unavailable source must not dismantle the native browser that
            // captures and restores this window's logical tabs.
            let tab = sessions.selected
            let location = host.location
            DispatchQueue.main.async { [weak self, weak host] in
                guard let self, let host, self.directFolder === host, self.isShowingHome,
                      self.missionSessions?.selected == tab, host.location == location else { return }
                host.load(.source(HomeCollections.recent))
            }
        }
        host.onChange = { [weak self, weak host] in
            guard let self, let host, self.directFolder === host, self.isShowingHome else { return }
            if !self.activatingMission, let sessions = self.missionSessions, case .folder(let url) = host.location,
               sessions.current.folder != url || sessions.current.start || sessions.current.viewer != nil {
                var changed = sessions.current
                changed.folder = url
                changed.preview = nil
                changed.start = false
                changed.viewer = nil
                sessions.current = changed
                self.refreshMissionTabs()
            }
            if self.photosTask != nil, let album = self.photosAlbum, host.location != .source(PhotosLocation.collection(album)) {
                self.stopPhotos()
            }
            let title: String
            if case .folder(let url) = host.location {
                title = url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent
                if self.lastDirectFolder != url {
                    self.lastDirectFolder = url
                    Self.placesWriter.async { places.lastFolder = url }
                }
            } else { title = host.locationTitle }
            if !self.activatingMission, let sessions = self.missionSessions {
                let isStart = host.location == MissionStartPage.location
                let surface: BrowserLocation?
                if case .folder = host.location { surface = nil }
                else { surface = isStart ? nil : host.location }
                if sessions.current.start != isStart || sessions.current.surface != surface {
                    var changed = sessions.current
                    changed.preview = nil
                    changed.start = isStart
                    changed.surface = surface
                    changed.surfaceTitle = surface != nil ? title : nil
                    changed.viewer = nil
                    sessions.current = changed
                    self.refreshMissionTabs()
                }
            }
            self.homeWindowText = (title, host.browserTab.collection.footer.line)
            self.updateRecentResumeDetails()
            self.updateTitle()
            self.registry?.tabOverviewContentChanged()
        }
        bindGridAppearance(host.page)
        host.page.recents = { [weak self] in self?.session.recent?.shown(limit: min(24, Settings.shared.config.recentCount)) ?? [] }
        host.page.navigateStart = { [weak self] in self?.navigateFromStart($0) }
        host.page.openRecent = { [weak self] in self?.recentChosen($0, $1) }
        host.page.overview = { [weak self] in
            if let window = self?.window { self?.registry?.showTabOverview(in: window) }
        }
        host.page.onFolderPictureChange = { [weak self] in self?.scheduleCompactPictureRefresh() }
        return host
    }

    private func retireDirectFolder() {
        zoomTransit.end()
        guard let host = directFolder else { return }
        host.stop()
        homeSources = nil
        recentResumeDetails = nil
        directFolder = nil
        folderPresentation = nil
        browserTabMount = nil
        missionHeader = nil
        browserTab = BrowserTab()
    }

    private var pendingFolderHandoff: (history: BrowserHistory, selection: String?, anchor: BrowserAnchor?,
                                       filter: BrowserFilter, recursive: Bool, bookmark: BrowserSelection.Bookmark?,
                                       visible: Bool, filterSelection: NSRange?)?

    private func handoffFolder(to place: BrowserLocation) {
        guard let host = directFolder else { return }
        if case .folder = place, host.location == place {
            let collection = host.browserTab.collection
            pendingFolderHandoff = (collection.history, host.browserSelection, host.browserAnchor,
                                    collection.filter, host.target.includesSubfolders, collection.selectionBookmark,
                                    isShowingHome, host.header.filterSelection)
            restoreBrowserAt = nil
        }
        let visible = isShowingHome
        retireDirectFolder()
        useDirectFolders = false
        guard visible else { return }
        showHome(tab: HomeCollections.tab(of: place), startPage: place == MissionStartPage.location)
        if homeView?.browser.location != place { homeView?.browser.show(place, selecting: nil) }
    }

    private func showDirectFolder(_ window: NSWindow, tab: HomeTab, start: Bool, returning: Bool, reveal: URL?) {
        if returning { titleVisibilityBeforeHome = window.titleVisibility }
        let host = directFolder ?? makeDirectFolder(window)
        viewerView.browser62(true)
        host.container.isHidden = false
        enterBrowser(window, returning: returning)
        returnsTo = nil
        browserTab.transition(to: browserWindowIsVisible && !isTabOverviewVisible ? .visible : .parked)
        host.source.photos.setPaused(!photosIsVisible, reloadOnResume: false)
        if start { host.load(MissionStartPage.location) }
        else if activatingMission, let surface = missionSessions?.current.surface { host.load(surface) }
        else if returning, tab == .folders, (host.location == .source(CollectionSource.libraryID) || host.location == LibraryPage.location),
                session.playlist?.isSourceOrdered == true {
            host.sync()
        } else if !activatingMission, returning, let reveal, let album = PhotosLocation.album(in: reveal), tab == .folders || tab == .recent {
            let place = BrowserLocation.source(PhotosLocation.collection(album))
            let sameAlbum = host.location == place
            host.load(place, selecting: reveal.absoluteString, anchor: sameAlbum ? host.browserAnchor : nil, keepFilter: sameAlbum)
        } else if tab != .folders, let location = HomeCollections.location(of: tab) {
            if returning && host.location == location {
                if tab == .recent { host.reload() } else { host.sync() }
            } else { host.load(location) }
        } else if let reveal, PDFFile.matches(reveal), let saved = restoreBrowserAt,
                  saved.browser?.recursive != true,
                  saved.folder.quicklyStandardized != reveal.deletingLastPathComponent().quicklyStandardized {
            // An external PDF can be opened over an unrelated folder. Browse the document's
            // location after a tab restore, without applying the unrelated selection or filter.
            restoreBrowserAt = nil
            let item = BrowseTarget.location(for: reveal)
            browserTab.cards.lastOpenedID = item.select
            host.load(item.location, selecting: item.select)
        } else if let saved = restoreBrowserAt {
            restoreBrowserAt = nil
            if returning, !activatingMission, let reveal, reveal.isFileURL, !PDFFile.matches(reveal), let state = saved.browser {
                let item = BrowseTarget.location(for: reveal)
                let root = saved.folder.quicklyStandardized
                let contains: Bool
                if case .folder(let folder) = item.location {
                    let current = folder.quicklyStandardized
                    contains = current.path == root.path || (state.recursive == true && current.pathComponents.starts(with: root.pathComponents))
                } else { contains = false }
                host.load(contains ? .folder(saved.folder) : item.location, selecting: item.select,
                          restoring: contains ? state : nil, rememberingViewport: false)
            } else {
                var anchor = saved.browser?.anchor
                if let id = anchor?.id { anchor?.id = BrowseTarget.restoredCardID(id) }
                host.load(.folder(saved.folder), selecting: saved.browser?.selection.map(BrowseTarget.restoredCardID),
                          anchor: anchor, restoring: saved.browser)
            }
        } else if let reveal {
            let item = BrowseTarget.location(for: reveal)
            browserTab.cards.lastOpenedID = item.select
            let retained: Bool
            if host.target.includesSubfolders, case .folder(let root) = host.location,
               case .folder(let folder) = item.location {
                retained = folder.pathComponents.starts(with: root.quicklyStandardized.pathComponents)
            } else { retained = item.location == host.location }
            let status = browserTab.listingStatus
            if retained, browserTab.collection.index(of: item.select) != nil {
                if browserTab.collection.selection.primaryID != item.select {
                    browserTab.collection.select(.single, id: item.select, visibleFrom: 0)
                }
                host.sync()
            } else if retained, status.phase != .complete, status.phase != .failed {
                host.sync()
            } else {
                host.load(retained ? host.location : item.location, selecting: item.select, rememberingViewport: false)
            }
        } else if host.location == MissionStartPage.location { host.load(.places) }
        else if browserTab.collection.listing == nil { host.load(.places) }
        else { host.sync() }
        hasShownHome = true
        updateBrowserPanels()
        if returning, !leavingNeighbors, !start, tab == .folders, host.page.running, let url = session.playlist?.current, reveal == url {
            zoomTransit.returnToGrid(view: viewerView, folder: host, url: url)
        }
        if host.page.running { host.page.focusContent(in: window) } else if host.showsTool { host.tools.focusPage() }
        updateTitle()
        updateBackButton()
    }

    var libraryFolder: URL? {
        if !isShowingHome { return session.playlist?.current.deletingLastPathComponent() }
        if case .folder(let url) = directFolder?.location ?? homeView?.browser.location { return url }
        return nil
    }

    var libraryFileOnDisk: URL? {
        guard !isTabOverviewVisible, let location = directFolder?.location ?? homeView?.browser.location else { return nil }
        if isShowingHome {
            guard location == .source(CollectionSource.libraryID),
                  let entry = directFolder?.target.selectedEntry ?? homeView?.browser.selectedEntry else { return nil }
            return homeSources?.collections.library[entry.id]?.files.first
        }
        guard location == .source(CollectionSource.libraryID) || location == LibraryPage.location,
              session.playlist?.isSourceOrdered == true else { return nil }
        return session.playlist?.current
    }

    /// Leave the virtual source. Back should return to its retained catalog page,
    /// not the intermediate results grid.
    func goToSetOnDisk(_ photo: URL) {
        guard photo.isFileURL else { return }
        let target = BrowseTarget.location(for: photo)
        let card = photo.quicklyStandardized.path
        if !isShowingHome { showHome(tab: .folders) }
        if let host = directFolder {
            if host.location == .source(CollectionSource.libraryID) {
                var history = host.browserTab.collection.history
                if history.back(), history.current == LibraryPage.location {
                    host.performFolderCommand(.history(back: true))
                }
            }
            host.browserTab.cards.lastOpenedID = card
            host.load(target.location, selecting: card, rememberingViewport: false, revealSetFile: photo.lastPathComponent)
        } else if let browser = homeView?.browser {
            if browser.location == .source(CollectionSource.libraryID), homeSources?.home.categories?.window != nil {
                browser.goBack()
            }
            browser.show(target.location, selecting: card)
            browser.takeFocus()
        }
    }

    var matchContext: (folder: URL, photo: URL?)? {
        guard !isTabOverviewVisible, let folder = libraryFolder, folder.isFileURL else { return nil }
        if isShowingHome {
            if let entry = directFolder?.target.selectedEntry ?? homeView?.browser.selectedEntry {
                if entry.isContainer { return (entry.url, nil) }
                if Playlist.imageExtensions.contains(entry.url.pathExtension.lowercased()) {
                    return (entry.url.deletingLastPathComponent(), entry.url)
                }
            }
            return (folder, nil)
        }
        guard let photo = infoPhoto, photo.isFileURL, Playlist.imageExtensions.contains(photo.pathExtension.lowercased()) else { return nil }
        return (photo.deletingLastPathComponent(), photo)
    }

    #if DEBUG
    var observePinnedLabels: ((Bool) -> Void)?
    #endif
    private var labelsPinned = false
    private(set) var labelsHost: NSHostingView<LibraryMatches>?
    private(set) var labelsPhoto: URL?
    private var labelsOrigin: CGPoint?
    private var dragOffset: CGPoint?
    private var dismissLabels: Any?

    private func removeLabels() {
        if let dismissLabels { NSEvent.removeMonitor(dismissLabels) }
        dismissLabels = nil
        dragOffset = nil
        labelsHost?.removeFromSuperview()
        labelsHost = nil
        labelsPhoto = nil
    }

    func pinLabels(_ value: Bool) {
        labelsPinned = value
        if value {
            if let dismissLabels { NSEvent.removeMonitor(dismissLabels) }
            dismissLabels = nil
            if let host = labelsHost, let content = host.superview {
                labelsOrigin = CGPoint(x: host.frame.minX, y: content.bounds.maxY - host.frame.maxY)
            }
            labelsPhoto = nil
            updatePinnedLabels()
            window?.makeFirstResponder(viewerView)
        } else { removeLabels() }
    }

    private func updatePinnedLabels() {
        guard labelsPinned else {
            if isClosed || !browserWindowIsVisible { removeLabels() }
            else { placeLabels() }
            return
        }
        guard !isClosed, browserWindowIsVisible, !isShowingHome, !hasCustomViewer,
              let context = matchContext, let photo = context.photo else {
            removeLabels()
            return
        }
        if labelsPhoto != photo { presentLabels(context) }
        else { placeLabels() }
    }

    fileprivate enum LabelInput { case drag, controls, other }

    fileprivate func routeLabelsInput(_ event: NSEvent) -> LabelInput {
        guard let host = labelsHost, let content = host.superview else { return .other }
        switch event.type {
        case .leftMouseDragged, .leftMouseUp:
            guard dragOffset != nil else { return .other }
            dragLabels(event.type == .leftMouseUp ? nil : event.locationInWindow)
            return .drag
        case .leftMouseDown, .rightMouseDown, .scrollWheel:
            guard host.bounds.contains(host.convert(event.locationInWindow, from: nil)) else { return .other }
            if event.type == .leftMouseDown,
               host.hitTest(content.convert(event.locationInWindow, from: nil)) is LabelDragView {
                dragLabels(event.locationInWindow)
                return .drag
            }
            return .controls
        default: return .other
        }
    }

    private func dragLabels(_ point: CGPoint?) {
        guard let point, let host = labelsHost, let content = host.superview else {
            dragOffset = nil
            return
        }
        let local = content.convert(point, from: nil)
        let offset = dragOffset ?? CGPoint(x: local.x - host.frame.minX, y: local.y - host.frame.maxY)
        dragOffset = offset
        labelsOrigin = CGPoint(x: local.x - offset.x, y: content.bounds.maxY - local.y + offset.y)
        placeLabels()
    }

    private func placeLabels() {
        guard let host = labelsHost, let content = host.superview else { return }
        let safe = content.safeAreaRect
        let area = isShowingHome
            ? CGRect(x: safe.minX, y: content.bounds.maxY - safe.maxY, width: safe.width, height: safe.height)
            : infoPanelArea(in: content)
        let width = min(350, max(0, area.width - 24))
        let height = min(420, max(0, area.height - 24))
        let position = labelsOrigin ?? CGPoint(x: labelsPinned ? area.minX + 12 : area.maxX - width - 12, y: area.minY + 12)
        let x = max(area.minX + 12, min(position.x, area.maxX - width - 12))
        let top = max(area.minY + 12, min(position.y, area.maxY - height - 12))
        host.frame = NSRect(x: x.rounded(), y: (content.bounds.maxY - top - height).rounded(), width: width, height: height)
    }

    private func labelsView(_ context: (folder: URL, photo: URL?), embedded: Bool) -> LibraryMatches {
        let overlay = !embedded
        let transient = overlay && !labelsPinned
        let dismiss = { [weak self] in if transient { self?.pinLabels(false) } }
        return LibraryMatches(store: thumbnails, folder: context.folder, photo: context.photo,
            russian: effectiveConfig.categoryLanguage == "ru", pinned: overlay && labelsPinned,
            close: overlay ? { [weak self] in self?.pinLabels(false) } : nil,
            pin: overlay && !isShowingHome ? { [weak self] in
                guard let self else { return }
                pinLabels(!labelsPinned)
            } : nil,
            explore: { [weak self] key in dismiss(); self?.showCategories(topic: key) },
            map: { [weak self] in dismiss(); self?.showCategories(map: context) },
            show: { [weak self] groups, view, title in dismiss(); self?.showLibrary(groups, view: view, title: title) })
    }

    private func presentLabels(_ context: (folder: URL, photo: URL?)) {
        guard let content = window?.contentView else { return }
        labelsPhoto = context.photo
        var panel = labelsView(context, embedded: false)
        #if DEBUG
        panel.observeLabels = observePinnedLabels
        #endif
        if let labelsHost { labelsHost.rootView = panel }
        else {
            let host = NSHostingView(rootView: panel)
            host.safeAreaRegions = []
            host.sizingOptions = []
            host.appearance = NSAppearance(named: .darkAqua)
            host.wantsLayer = true
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.32)
            shadow.shadowBlurRadius = 14
            shadow.shadowOffset = NSSize(width: 0, height: -4)
            host.shadow = shadow
            labelsHost = host
            content.addSubview(host)
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let slide = CASpringAnimation(keyPath: "transform.translation.x")
                slide.mass = 1
                slide.stiffness = 300
                slide.damping = 28.4
                slide.fromValue = labelsPinned ? -32 : 32
                slide.toValue = 0
                slide.duration = 0.28
                host.layer?.add(slide, forKey: "reveal")
            }
        }
        placeLabels()
    }

    func showLibraryMatches(entry: BrowserEntry? = nil) {
        if labelsHost != nil { pinLabels(false); return }
        let target: (folder: URL, photo: URL?)? = entry.map {
            $0.isContainer ? ($0.url, nil) : ($0.url.deletingLastPathComponent(), $0.url)
        } ?? matchContext
        guard let context = target else { return }
        pausePhotoShowForInput()
        labelsPinned = false
        presentLabels(context)
        dismissLabels = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self, let host = self.labelsHost, event.window === host.window else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53 { self.pinLabels(false); return nil }
            } else if !host.bounds.contains(host.convert(event.locationInWindow, from: nil)) {
                self.pinLabels(false)
            }
            return event
        }
    }

    private func installLabels(in inspector: BrowserInspectorController) {
        let host = NSHostingView<LibraryMatches?>(rootView: nil)
        host.sizingOptions = []
        host.clipsToBounds = true
        host.appearance = NSAppearance(named: .darkAqua)
        let height = host.heightAnchor.constraint(equalToConstant: 0)
        height.isActive = true
        inspector.installSupplement(host) { [weak self, weak host, height] entry in
            guard let self, let host, let entry, entry.url.isFileURL,
                  entry.isContainer || Playlist.imageExtensions.contains(entry.url.pathExtension.lowercased()) else {
                height.constant = 0
                host?.rootView = nil
                return
            }
            let context: (URL, URL?) = entry.isContainer ? (entry.url, nil) : (entry.url.deletingLastPathComponent(), entry.url)
            var panel = self.labelsView(context, embedded: true)
            panel.presence = { [weak height] count in
                height?.constant = count == 0 ? 0 : min(370, 220 + CGFloat(count) * 36)
            }
            host.rootView = panel
        }
    }

    func showCategories(map: (folder: URL, photo: URL?)? = nil, topic: String? = nil) {
        let folder = map?.folder ?? libraryFolder
        let photo = map == nil ? (isShowingHome ? nil : session.playlist?.current) : map?.photo
        if !isShowingHome { showHome(tab: .folders) }
        guard let page = homeSources?.home.categories else { return }
        if let folder { page.setContext(folder, photo: photo) }
        page.state.mapRequested = map != nil
        if let topic { page.state.push(.topic(topic)) }
        if let host = directFolder {
            host.load(LibraryPage.location)
            host.tools.focusPage()
        } else {
            homeView?.browser.show(LibraryPage.location, selecting: nil)
            homeView?.browser.takeFocus()
        }
    }

    func showLibrary(_ groups: [LibraryGroup], view: LibraryView, title: String) {
        if !isShowingHome { showHome(tab: .folders) }
        guard let collections = directFolder?.collections ?? homeSources?.collections else { return }
        collections.stopPictures()
        collections.libraryTitle = title
        collections.library.removeAll()
        collections.libraryEntries = groups.map { group in
            let first = group.files[0]
            let count = group.files.count
            let detail = view == .photos ? first.deletingLastPathComponent().lastPathComponent
                : "\(count) matching · \(group.total) in set"
            let entry = BrowserEntry(url: first, name: group.title, kind: .collection,
                                     key: "objects:" + first.path, subtitle: detail)
            collections.library[entry.id] = group
            return entry
        }
        collections.libraryOpen = { [weak self, weak collections] entry, group in
            guard let self, let collections else { return }
            let files = view == .photos
                ? (directFolder?.browserTab.collection.entries.map(\.url) ?? collections.libraryEntries.map(\.url))
                : group.files
            pausePhotoShowForInput()
            clearCustomViewer()
            stopPhotos()
            stashPicks.cancel()
            hideHome()
            returnsTo = .folders
            session.openSource(files, current: entry.url)
        }
        let location = BrowserLocation.source(CollectionSource.libraryID)
        if let host = directFolder { host.load(location) }
        else { homeView?.browser.show(location, selecting: nil) }
    }

    private func makeHome() -> HomeView {
        let (places, folders, collections, source) = createBrowserSources()
        // Keep the browser inside its native safe area. Extending list/card
        // edges under the titlebar reflects their text into the toolbar backdrop.
        let page = MissionStartPage(thumbnails: thumbnails)
        source.startPage = page
        page.navigate = { [weak self] in self?.navigateFromStart($0) }
        page.open = { [weak self] in self?.recentChosen($0, $1) }
        let view = HomeView(source: source, tabStripHeight: (MissionToolbarStyle.current == .compact ? 48 : 64) + MissionTabStrip.height,
                            tab: browserTab)
        view.appearance = NSAppearance(named: .darkAqua)
        view.background = NSColor(srgbRed: 0.078, green: 0.082, blue: 0.098, alpha: 1).cgColor
        view.onOpenFolderFromSidebar = { [weak self] in self?.chooseStartFolder() }
        source.onFileListingComplete = { [weak self] in
            self?.scheduleBrowserRecovery()
            self?.registry?.tabOverviewContentChanged()
        }
        view.browser.selectsOnHover = false
        let width = UserDefaults.standard.object(forKey: "browserInspector.width") as? Double ?? 320
        view.configureInspector(width: CGFloat(width)) { [weak self, weak view, thumbnails] in
            let inspector = BrowserInspectorController(thumbnails: thumbnails)
            self?.installLabels(in: inspector)
            self?.browserInspector = inspector
            inspector.onClose = { [weak view] in view?.isInspectorVisible = false }
            inspector.loader.select(view?.browser.selectedEntry)
            return inspector
        }
        view.onInspectorWidthChange = { UserDefaults.standard.set(Double($0), forKey: "browserInspector.width") }
        view.browser.isFolderFavorite = { places.isPinned($0) }
        view.browser.onToggleFolderFavorite = { [weak folders] url in
            guard let folders else { return }
            _ = folders.performFavoriteCommand(folders.favoriteMenuItem(for: url).id, for: url)
        }
        view.browser.onToggleFileViewInspector = { [weak view] in view?.isInspectorVisible.toggle() }
        view.onInspectorVisibilityChange = { [weak self, weak view] visible in
            view?.browser.isFileViewInspectorVisible = visible
            UserDefaults.standard.set(visible, forKey: "browserInspector.visible")
            self?.updateBrowserInspectorActivity()
        }
        view.isInspectorVisible = UserDefaults.standard.bool(forKey: "browserInspector.visible")
        view.browser.onSelectedCardPicture = { [weak self] _ in
            if self?.isShowingHome == true { self?.updateCompactTab() }
        }
        view.browser.onSelectionChange = { [weak self] entry in
            if self?.isShowingHome == true { self?.updateCompactTab() }
            self?.browserInspector?.loader.select(entry)
            self?.updateRecentResumeDetails()
            self?.scheduleBrowserRecovery()
            self?.registry?.tabOverviewContentChanged()
        }
        source.view = view.browser
        view.browser.showsFolderSectionControls = true
        view.browser.unreadable = .app
        // A photo's exposure (else its pixels and size) under its name when names are below (file-cards spec).
        view.browser.files.factsLine = true
        view.browser.files.facts = true
        folders.onFoldersChecked = { [weak view] entries, folder in view?.sidebarFoldersChanged(entries, in: folder) }
        view.translatesAutoresizingMaskIntoConstraints = false
        view.isHidden = true
        let browser = view.browser
        browser.onWindowText = { [weak self] title, subtitle in
            guard let self else { return }
            self.homeWindowText = (title, subtitle)
            if self.isShowingHome { self.updateTitle() }
            self.scheduleBrowserRecovery()
        }
        browser.onLocation = { [weak self, weak browser, weak collections] location in
            guard let self else { return }
            if let browser { self.applyFileViewSelection(to: browser) }
            self.syncFolderPresentation()
            if self.isShowingHome { self.updateCompactTab() }
            if self.photosTask != nil, let album = self.photosAlbum,
               location != .source(PhotosLocation.collection(album)) { self.stopPhotos() }
            // A write to Loupe.db: off the main thread, in the order of the moves.
            if case .folder(let url) = location { Self.placesWriter.async { places.lastFolder = url } }
            let tab = HomeCollections.tab(of: location)
            self.updateStartPage()
            if location != .source(HomeCollections.recent) {
                self.recentOpen.cancel()
                collections?.stopRecent()
            }
            self.updateRecentResumeDetails()
            if tab == .folders { self.hasBrowsed = true }
            if tab == .stash { self.stash?.page.focusPage() }
            self.registry?.tabOverviewContentChanged()
            // `grid-style-memory=folder`: each folder its own Square / Aspect, before its cards are laid out.
            self.applyGridStyle()
            self.updateTitle()
        }
        browser.onResize = { [weak self] in self?.resizeBrowserCards($0) }
        // ⌥T, the style button: kept for the tab, saved for the folder or as the default (`grid-style-memory`), then
        // shown. ⌥N: saved as the default, then shown.
        browser.onStyle = { [weak self, weak browser] style in
            if let browser { self?.changeGrid(.style(style), at: browser.location) }
        }
        browser.onNames = { [weak self, weak browser] names in
            if let browser { self?.changeGrid(.names(names), at: browser.location) }
        }
        browser.onOtherMouse = { event, down in
            down ? MouseButtons.shared.otherMouseDown(event) : MouseButtons.shared.otherMouseUp(event)
        }
        view.onSidebarToggle = { [weak self] in
            guard let self, self.isShowingHome else { return }
            self.toggleHomeSidebar(nil)
        }
        view.sidebarSearchEnabled = true
        view.sidebarIndexedFolders = IndexedFolderSearch.folders
        view.onOpenSidebarFolderInNewTab = { [weak self] folder in
            guard let self else { return }
            self.registry?.browseInNewTab(folder, beside: self)
        }
        view.onHome = { [weak self] in self?.showStartPage() }
        view.onSidebarWidthChange = { width in
            Settings.shared.saveAsDefault(["home-sidebar-width": String(Int(width.rounded()))])
        }
        view.onDrop = { [weak self] in self?.openDroppedBrowserURL($0) }
        folders.onOpen = { [weak self] target, how, recursive, unseenNameFilter in
            self?.openFromBrowser(target, how, recursive: recursive, unseenNameFilter: unseenNameFilter)
        }
        folders.onPlacesChanged = { [weak view] in
            view?.browser.refreshFolderFavorite()
            view?.reloadSidebar()
        }
        folders.onSidebarAvailabilityChanged = { [weak view] in view?.reloadSidebar() }
        // The toolbar's pill: after `thumbs-pill-delay` of work, out a second after it is done. The popover (View ›
        // Thumbnails…) has the counts whether or not anything is being prepared (`ThumbsProgress.display`).
        folders.onProgress = { [weak browser] progress in
            browser?.setProgress(progress.display, delay: Config.pillDelay(seconds: Settings.shared.config.thumbsPillDelay))
        }
        configureDeleteConfirmation(folders)
        // A volume mounted or unmounted: check sidebar Favorites and Places again.
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            homeObservers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak view, weak folders] _ in
                MainActor.assumeIsolated {
                    folders?.mountedVolumesChanged()
                    view?.reloadSidebar()
                    view?.browser.reloadPlaces()
                }
            })
        }
        homeView = view
        homeSources = (folders, collections, source)
        return view
    }

    /// View › as Posters / as Cards / as List (⌥⌘1–⌥⌘3, the item's tag the style's index): how Home draws this folder's
    /// folders and archives, saved for the folder (`folder-cards`).
    @objc func chooseCardStyle(_ sender: Any?) {
        guard canChooseCardStyle, let tag = (sender as? NSMenuItem)?.tag, CardStyle.allCases.indices.contains(tag) else {
            return
        }
        let style = CardStyle.allCases[tag]
        if let host = directFolder {
            host.folders.setCardStyle(style, for: host.location)
        } else {
            homeView?.browser.chooseCardStyle(style)
        }
        folderPresentation?.updateAppearance()
    }

    /// View › Thumbnails…: the progress popover with the folder's counts (from the pill when it shows, else the sort).
    @objc func showThumbsProgress(_ sender: Any?) {
        guard canShowThumbsProgress else { return }
        if let directFolder { directFolder.showProgressPopover() }
        else { homeView?.browser.showProgressPopover() }
    }

    /// Home's browser is on screen with a folder (whether or not anything is being prepared), or its pill is lit.
    var canShowThumbsProgress: Bool { isShowingHome && (directFolder?.canShowProgressPopover ?? homeView?.browser.canShowProgressPopover ?? false) }

    /// Home is on screen on a folder: its folder cards' style can be chosen (the View items and ⌥⌘1–⌥⌘3 are theirs).
    private var currentFolderStyle: CardStyle? {
        guard isShowingHome, !isTabOverviewVisible else { return nil }
        if let host = directFolder {
            guard case .folder = host.location else { return nil }
            return host.folders.cardStyle(for: host.location)
        }
        guard let browser = homeView?.browser, browser.canChooseCardStyle else { return nil }
        return browser.cardStyle
    }

    var canChooseCardStyle: Bool { currentFolderStyle != nil }

    /// File › Larger Cards / Smaller Cards / Default Card Size: Home's ⌘= / ⌘− / ⌘0 (the keys are Home's own, not the
    /// menu's: a menu key is taken even while its item is off).
    @objc func largerCards(_ sender: Any?) { resizeBrowserCards(.largerSize) }
    @objc func smallerCards(_ sender: Any?) { resizeBrowserCards(.smallerSize) }
    @objc func defaultCardSize(_ sender: Any?) { resizeBrowserCards(.reset) }

    /// A card size on Home, saved as `browser-card-size` (⌘0: the default): ⌘= / ⌘− and the toolbar's − + the next of
    /// the four sizes, the wheel and a pinch a column, the toolbar's slider its own size (saved once the drag rests,
    /// without a toast: the slider shows it).
    private func resizeBrowserCards(_ resize: HomeResize) {
        let next: CGFloat?
        if let host = directFolder { next = resize.size(from: host.cardSize, range: 60...960) }
        else if let view = homeView?.browser { next = view.cardSize(after: resize, range: 60...960) }
        else { return }
        let size = next.map { Int($0.rounded()) } ?? Config().browserCardSize
        if let host = directFolder { host.cardSize = CGFloat(size) }
        else { homeView?.browser.cardSize = CGFloat(size) }
        cardSizeSave?.cancel()
        pendingCardSize = nil
        if case .to = resize {
            pendingCardSize = size
            cardSizeSave = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                self?.flushCardSize()
            }
            return
        }
        Settings.shared.saveAsDefault(["browser-card-size": String(size)])
        let name = zip(HomeResize.sizes, ["Small", "Medium", "Large", "Huge"]).first { Int($0.0) == size }?.1
        toast.show(name.map { "Cards: \($0)" } ?? "Cards: \(size) pt")
    }

    private var cardSizeSave: Task<Void, Never>?
    private var pendingCardSize: Int?
    func flushCardSize() {
        guard let size = pendingCardSize else { return }
        pendingCardSize = nil
        cardSizeSave?.cancel()
        cardSizeSave = nil
        Settings.shared.saveAsDefault(["browser-card-size": String(size)])
    }

    // MARK: Folders (file browser spec §4)

    /// Return or double click (`browse`) returns a web image to its search or selects a local photo in Folders.
    private var levelPinch = NavigationPinch()
    private var pinchStart = CGPoint.zero
    private var pinchInGrid = false
    private var startedInward = false
    private var pinchGeneration = 0
    private var leavingNeighbors = false

    private func handleLevelPinch(_ event: NSEvent) -> Bool {
        let began = event.phase.contains(.began)
        if began { levelPinch.cancel() }
        guard !hasCustomViewer, !isTabOverviewVisible, window?.attachedSheet == nil,
              event.window === window else { levelPinch.cancel(); return false }
        if began {
            pinchStart = event.locationInWindow
            pinchInGrid = isShowingHome
            startedInward = false
            if pinchInGrid {
                guard let page = directFolder?.page, let grid = page.native55,
                      let root = window?.contentView, let hit = root.hitTest(pinchStart),
                      hit === grid || hit.isDescendant(of: grid) else { return false }
                pinchGeneration = page.generation
            } else {
                guard viewerView.neighbors.canZoomOut,
                      viewerView.bounds.contains(viewerView.convert(pinchStart, from: nil)) else { return false }
            }
        }
        guard began || levelPinch.isActive else { return false }
        guard pinchInGrid == isShowingHome else { levelPinch.cancel(); return true }
        // Let the existing continuous neighbor-to-photo gesture handle positive travel.
        if !pinchInGrid && !startedInward {
            if event.magnification > 0 { levelPinch.cancel(); return false }
            startedInward = event.magnification < 0
        }
        let direction = levelPinch.update(Double(event.magnification), began: began,
                                          ended: event.phase.contains(.ended),
                                          cancelled: event.phase.contains(.cancelled))
        if let direction {
            if pinchInGrid, let page = directFolder?.page, page.generation == pinchGeneration {
                page.native55?.navigate(direction, at: pinchStart)
            } else if !pinchInGrid, viewerView.neighbors.canZoomOut {
                if direction == .inward { browseFromNeighbors() }
                else { viewerView.neighbors.cancel() }
            }
        }
        return true
    }

    private func browseFromNeighbors() {
        guard viewerView.neighbors.isActive, !isShowingHome else { return }
        let frames = viewerView.neighbors.windowRects
        leavingNeighbors = true
        defer { leavingNeighbors = false }
        zoomTransit.forget62()
        browseFolder(nil)
        if let page = directFolder?.page, page.running,
           !frames.isEmpty, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            page.pending56 = Motion56(route: .neighbors(frames))
        }
    }

    @objc func browseFolder(_ sender: Any?) {
        if !isShowingHome, let current = session.playlist?.current, WebImageLocation.owns(current) {
            goBack(sender)
            return
        }
        DebugLog.measureTurn("browse")
        showHome(tab: .folders, revealCurrentPhoto: true)
    }

    private func choosePhotoOrFolder() {
        guard let window, window.attachedSheet == nil else { return }
        let panel = Self.makeOpenPanel(allowFolders: true)
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self, let url = panel.url else { return }
            registry?.open(url.hasDirectoryPath ? .folder(url) : .file(url), from: self)
        }
    }

    private func clearBrowserNameFilter() {
        guard let browser = homeView?.browser else { return }
        browser.filterText = ""
        browser.takeFocus()
        scheduleBrowserRecovery()
    }

    private func scheduleBrowserRecovery() {
        guard !browserRecoveryPending else { return }
        browserRecoveryPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            browserRecoveryPending = false
            updateBrowserRecovery()
        }
    }

    private func updateBrowserRecovery() {
        guard isShowingHome, let browser = homeView?.browser else { return }
        let filter = BrowserFilter(text: browser.filterText)
        let canRecover = filter.isActive && homeSources?.home.completedFileListing == browser.location
        let noMatches = canRecover && browser.selectedEntry == nil
        let hidesPhoto = canRecover && !noMatches && session.playlist.map { playlist in
            let target = BrowseTarget.location(for: playlist.current)
            return browser.selection == target.select && browser.selectedEntry?.id != target.select
                && filter.apply([BrowserListingSource.fileEntry(playlist.current, stamp: nil)]).isEmpty
        } == true
        if noMatches {
            let prompt = noFilterMatches ?? BrowserActionPrompt(
                title: "No Files Match the Name Filter", button: "Clear Name Filter") { [weak self] in
                    self?.clearBrowserNameFilter()
                }
            noFilterMatches = prompt
            showBrowserPrompt(prompt, in: browser, compact: false)
        } else {
            noFilterMatches?.isHidden = true
        }
        if hidesPhoto {
            let prompt = photoHiddenByFilter ?? BrowserActionPrompt(
                title: "The current photo is hidden by the name filter.", button: "Clear Name Filter", compact: true) {
                    [weak self] in self?.clearBrowserNameFilter()
                }
            photoHiddenByFilter = prompt
            showBrowserPrompt(prompt, in: browser, compact: true)
        } else {
            photoHiddenByFilter?.isHidden = true
        }
    }

    private func showBrowserPrompt(_ prompt: BrowserActionPrompt, in browser: HomeBrowserView, compact: Bool) {
        if prompt.superview == nil {
            prompt.translatesAutoresizingMaskIntoConstraints = false
            browser.addSubview(prompt)
            let vertical = compact ? prompt.topAnchor.constraint(equalTo: browser.topAnchor, constant: 48)
                : prompt.centerYAnchor.constraint(equalTo: browser.centerYAnchor)
            NSLayoutConstraint.activate([
                vertical, prompt.centerXAnchor.constraint(equalTo: browser.centerXAnchor),
                prompt.widthAnchor.constraint(lessThanOrEqualTo: browser.widthAnchor, constant: -16),
            ])
            if !compact {
                prompt.heightAnchor.constraint(equalToConstant: 110).isActive = true
                prompt.widthAnchor.constraint(equalTo: browser.widthAnchor, constant: -16).isActive = true
            }
        }
        prompt.isHidden = false
    }

    /// The folder a restored session tab had in the browser, with its selection and scroll, opened on Folders' next
    /// show.
    private var restoreBrowserAt: (folder: URL, browser: SessionSnapshot.Browser?)?

    /// loupe.conf's `folder-cards` as `applyBrowserSettings` last applied it.
    private var shownFolderCards: CardStyle?

    /// This tab's Square / Aspect under `grid-style-memory` (its own choice, for the session).
    private var tabGridStyle = TabGridStyle()

    private static func folder(of location: BrowserLocation) -> URL? {
        if case .folder(let url) = location { return url }
        return nil
    }


    private func bindGridAppearance(_ page: NativeFolderPresentation) {
        page.gridAppearance = { [weak self] location in
            let config = Settings.shared.config
            let style = self?.tabGridStyle.style(memory: config.gridStyleMemory, global: config.gridStyle,
                folder: Self.folder(of: location), settings: self?.folderSettings) ?? config.gridStyle
            return BrowserGridAppearance(style: style, names: config.gridNames,
                metadata: GridMetadataMode.read() == .always,
                folderStyle: (self?.directFolder?.folders ?? self?.homeSources?.folders)?.cardStyle(for: location) ?? .posters)
        }
        page.onGridChange = { [weak self] change, location in self?.changeGrid(change, at: location) }
    }

    private func changeGrid(_ change: BrowserGridAppearance.Change, at location: BrowserLocation) {
        switch change {
        case .style(let style):
            switch tabGridStyle.choose(style, memory: Settings.shared.config.gridStyleMemory, folder: Self.folder(of: location)) {
            case .none: break
            case .folder(let url, let value): folderSettings.set(GridStyle.settingKey, value.rawValue, for: url)
            case .global(let value): Settings.shared.saveAsDefault(["grid-style": value.rawValue])
            }
        case .names(let names): Settings.shared.saveAsDefault(["grid-names": names.rawValue])
        case .metadata(let enabled):
            (enabled ? GridMetadataMode.always : .hidden).save()
            homeView?.browser.showsCardData = enabled
        }
        applyBrowserSettings()
    }

    /// Square / Aspect for where Home's browser is: the tab's, the folder's or loupe.conf's (`grid-style-memory`).
    private func applyGridStyle() {
        folderPresentation?.updateAppearance()
        guard let view = homeView?.browser else { return }
        let config = Settings.shared.config
        view.style = tabGridStyle.style(memory: config.gridStyleMemory, global: config.gridStyle,
                                        folder: Self.folder(of: view.location), settings: folderSettings)
    }

    /// `browser-card-size`, `grid-style` (with `grid-style-memory`), `grid-names`, `folder-cover`, `folder-cards`: on
    /// every show and every settings change.
    private func applyFileViewSelection(to browser: HomeBrowserView) {
        browser.allowsMultipleSelection = LoupeHomeSource.isLocalFileView(browser.location)
    }

    private func applyBrowserSettings() {
        homeSources?.home.startPage?.refreshCaptions()
        let captions = Settings.shared.config.showsTabCaptions
        if appliedTabCaptions != captions {
            appliedTabCaptions = captions
            windowTabs.strip?.showsCaptions = captions
            if let window { registry?.tabOverview(in: window)?.updateCaptions(captions) }
        }
        guard let homeView else {
            folderPresentation?.applySidebarPreference()
            folderPresentation?.updateAppearance()
            return
        }
        let config = Settings.shared.config
        let view = homeView.browser
        applyFileViewSelection(to: view)
        view.cardSize = CGFloat(config.browserCardSize)
        applyGridStyle()
        view.names = config.zenMode ? .off : config.gridNames
        view.showsCardData = !config.zenMode && GridMetadataMode.read() == .always
        let coverLayout = HomeMosaic.Layout(rawValue: config.folderCover.rawValue) ?? .hero
        homeSources?.folders.coverLayout = coverLayout
        homeSources?.collections.coverLayout = coverLayout
        // `folder-cards` is the browser's style where a folder has none of its own: another default shows at once.
        if let shown = shownFolderCards, shown != config.folderCards, view.canChooseCardStyle,
           homeSources?.folders.cardStyle(for: view.location) != view.cardStyle {
            view.reload()
        }
        shownFolderCards = config.folderCards
        homeView.sidebarWidth = CGFloat(config.homeSidebarWidth)
        homeView.sidebarCompactChains = config.homeSidebarCompact
        homeView.sidebarCompactIndent = config.homeSidebarIndent == .compact
        homeView.sidebarFoldersFirst = config.homeSidebarFoldersFirst
        homeView.sidebarRerootDepth = config.homeSidebarReroot
        if isShowingHome { homeView.isSidebarVisible = config.homeSidebar }
        homeView.browser.showsPathBar = config.homePathBar
    }

    /// The last folder when it answers within a second, else Places with the reason; nothing if the user went
    /// somewhere meanwhile (the sidebar is there at once).
    private func startBrowser(_ view: HomeBrowserView, last: URL?) {
        let before = view.location
        let show = { (location: BrowserLocation) in view.show(location, selecting: nil) }
        guard let last else { show(.places); return }
        Task { [weak view] in
            let found = await HomeGrid.availability(of: [last.path], timeout: .seconds(1))
            guard let view, view.location == before else { return }
            if found[last.path] == .some(true) {
                show(.folder(last))
            } else {
                show(.places)
                view.showToast("Folder unavailable: \(last.path)")
            }
        }
    }

    /// A photo, folder or zip opened from the browser: here (unless another tab shows it), or in a new tab or window.
    private func openFromBrowser(_ target: OpenTarget, _ how: HomeClick, recursive: RecursivePhotoListing? = nil,
                                 unseenNameFilter: String? = nil) {
        DebugLog.measureTurn("open from browser")
        if missionSessions != nil, how != .openNewWindow, case .file(let url) = target {
            if how == .openNewTab { missionAdd(url.deletingLastPathComponent()) }
            open(url, recursive: recursive, unseenNameFilter: unseenNameFilter)
            return
        }
        if how == .openNewTab, case .folder(let folder) = target {
            registry?.browseInNewTab(folder, beside: self)
            return
        }
        let force: OpenForce? = how == .openNewTab ? .tab : how == .openNewWindow ? .window : nil
        let returnTo: HomeTab = if case .photos = target { .recent } else { .folders }
        registry?.open(target, force: force, openIn: force == nil ? .replace : nil, from: self, returnTo: returnTo,
                       recursive: recursive, unseenNameFilter: unseenNameFilter)
    }

    private func availableHomeTab(_ tab: HomeTab) -> HomeTab {
        if tab == .stash, StashLibrary.Source.current == nil { return .recent }
        return tab
    }

    private func webImagesPreferencesChanged() {
        homeSources?.home.webImagesPreferencesChanged()
    }

    func openWebImage(_ result: WebImageResult, in search: WebImageSearch) {
        clearCustomViewer()
        DebugLog.measureTurn("open Web Images result")
        webImageViewer?.pause()
        webImageViewer = nil
        // Hide the page before the viewer starts any new page request.
        stopPhotos()
        stashPicks.cancel()
        restoredTab = nil
        hideHome()
        returnsTo = .webImages
        let viewer = WebImageViewer(search: search)
        webImageViewer = viewer
        session.openSource(viewer.files, current: viewer.identity(for: result))
    }

    private func updateWebImageViewer() {
        guard let viewer = webImageViewer else { return }
        guard let list = session.playlist, WebImageLocation.owns(list.current) else {
            viewer.pause()
            webImageViewer = nil
            return
        }
        guard !isShowingHome, browserWindowIsVisible else { return }
        if viewer.search.results.count > list.files.count {
            viewer.appendFiles()
            session.openSource(viewer.files, current: list.current, refreshing: true)
            return
        }
        viewer.show(list.current) { [weak self] in self?.updateLoadingIndicator() }
        viewer.updateOriginalPrefetch(enabled: WebImagesPreferences.preloadOriginals,
                                      currentReady: session.entry?.url == list.current && session.image != nil,
                                      depth: WebImagesPreferences.originalPrefetchDepth,
                                      concurrency: WebImagesPreferences.originalPrefetchConcurrency)
        viewer.prefetch(near: list.index, completed: webPageCompletion(for: viewer))
    }

    private func webPageCompletion(for viewer: WebImageViewer) -> (URL?, String?) -> Void {
        { [weak self, weak viewer] advance, error in
            guard let self, let viewer, webImageViewer === viewer, !isShowingHome,
                  let list = session.playlist, WebImageLocation.owns(list.current) else { return }
            let willMove = advance == list.current && list.index + 1 < viewer.files.count
            if viewer.files.count != list.files.count {
                session.openSource(viewer.files, current: list.current, refreshing: true)
            }
            if willMove { session.go(by: 1) }
            else if advance != nil { toast.show(error ?? "No more images") }
            updateStatus()
        }
    }

    private var currentWebImageCanSave: Bool {
        guard !isShowingHome, let list = session.playlist, let entry = session.entry,
              WebImageLocation.owns(list.current), entry.url == list.current else { return false }
        return entry.failure == nil && entry.pyramid != nil
    }

    @objc func saveWebImage(_ sender: Any?) {
        guard currentWebImageCanSave, let identity = session.playlist?.current,
              let original = WebImageLocation.original(in: identity) else { return }
        guard let folder = WebImagesPreferences.saveFolder else {
            showWebImageSaveError("Choose a save folder in Web Images settings.")
            return
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                let bytes = await session.webImageBytes(identity)
                let saved = try await WebImageFiles.shared.save(original, bytes: bytes, to: folder)
                if !isClosed { toast.show("Saved \(saved.lastPathComponent)") }
            } catch {
                if !isClosed { showWebImageSaveError(error.localizedDescription) }
            }
        }
    }

    private func showWebImageSaveError(_ details: String) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Couldn’t Save Original"
        alert.informativeText = details
        alert.addButton(withTitle: "Open Web Images Settings")
        alert.addButton(withTitle: "Close")
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn { (NSApp.delegate as? AppDelegate)?.openSettings(page: "web-images") }
        }
    }

    @objc func openWebImageSource(_ sender: Any?) {
        guard !isShowingHome, let url = webImageViewer?.result?.sourceURL else { return }
        NSWorkspace.shared.open(url)
    }

    @objc func retryWebImageResults(_ sender: Any?) {
        guard !isShowingHome, let viewer = webImageViewer else { return }
        viewer.retry(completed: webPageCompletion(for: viewer))
    }

    private func stopPhotos() {
        photosGeneration += 1
        photosTask?.cancel()
        photosTask = nil
        photosObservation = nil
        photosAlbum = nil
        photosNeedsRefresh = false
        photosWantedAsset = nil
        photosPendingOpen = false
        photosPendingRestore = false
        photosPendingView = nil
    }

    /// WindowRegistry supplies selected-tab visibility, including tab switches without an occlusion event.
    func photosVisibilityChanged(_ visible: Bool) {
        photosIsVisible = visible
        session.setPhotosViewerVisible(visible && !isShowingHome)
        homeSources?.home.photos.isPaused = !visible || !isShowingHome
        strip.setPhotosWorkVisible(visible && !isShowingHome)
        if !visible, photosTask != nil {
            photosTask?.cancel()
            photosTask = nil
            photosNeedsRefresh = true
        }
        let current = session.playlist.map(\.current)
        let selected = photosPendingOpen ? photosWantedAsset : current.flatMap(PhotosLocation.asset(in:))
        if visible, photosNeedsRefresh, photosPendingOpen || !isShowingHome, let album = photosAlbum,
           let asset = selected {
            let refreshing = !photosPendingOpen && current.flatMap(PhotosLocation.album(in:)) == album
            photosNeedsRefresh = false
            openPhotos(album: album, asset: asset, refreshing: refreshing,
                       restoring: photosPendingRestore, restoringView: photosPendingView)
        }
    }

    private var photosViewerSort: BrowserSort?

    private func openPhotos(album: String, asset: String, refreshing: Bool = false,
                            restoring: Bool = false, restoringView: SavedView? = nil) {
        clearCustomViewer()
        if missionSessions != nil, !refreshing {
            if directFolder == nil { showHome(tab: .recent) }
            let place = BrowserLocation.source(PhotosLocation.collection(album))
            if isShowingHome, let host = directFolder, host.location != place { host.load(place) }
        }
        let sort = refreshing && photosAlbum == album ? photosViewerSort ?? photosSorts.sort(for: PhotosLocation.collection(album))
            : photosSorts.sort(for: PhotosLocation.collection(album))
        photosViewerSort = sort
        photosTask?.cancel()
        photosGeneration += 1
        let generation = photosGeneration
        if photosAlbum != album { photosObservation = nil }
        photosAlbum = album
        photosWantedAsset = asset
        photosPendingOpen = !refreshing
        photosPendingRestore = restoring
        photosPendingView = restoringView
        photosTask = Task { [weak self] in
            do {
                guard let library = self?.photosLibrary else { return }
                try await library.authorize()
                let assets = try await library.assets(in: album)
                let files = await Task.detached(priority: .userInitiated) {
                    sort.order(PhotosAlbumListing.entries(assets, album: album)).map(\.url)
                }.value
                guard let self, !self.isClosed, !Task.isCancelled, self.photosGeneration == generation else { return }
                self.photosTask = nil
                self.photosPendingOpen = false
                self.photosPendingRestore = false
                self.photosPendingView = nil
                self.photosNeedsRefresh = false
                guard !files.isEmpty else {
                    self.showHome(tab: .recent)
                    let place = BrowserLocation.source(PhotosLocation.collection(album))
                    self.directFolder?.load(place)
                    self.homeView?.browser.show(place, selecting: nil)
                    return
                }
                let selected = refreshing ? self.session.playlist.map(\.current).flatMap(PhotosLocation.asset(in:)) ?? asset : asset
                let selectedIndex = files.firstIndex { PhotosLocation.asset(in: $0) == selected }
                    ?? min(self.session.playlist?.index ?? 0, files.count - 1)
                let current = files[selectedIndex]
                if !refreshing {
                    self.restoredTab = nil
                    self.stashPicks.cancel()
                    self.hideHome()
                    self.returnsTo = .recent
                }
                let previous = self.session.playlist.map(\.current)
                let samePhoto = previous.flatMap(PhotosLocation.album(in:)) == album
                    && previous.flatMap(PhotosLocation.asset(in:)) == selected
                self.session.openPhotos(files, current: current, refreshing: refreshing || samePhoto,
                                        restoring: restoring, view: PhotosLocation.asset(in: current) == asset ? restoringView : nil)
                self.captureMission()
                self.refreshMissionTabs()
                if self.photosObservation == nil {
                    self.photosObservation = library.observeChanges { [weak self] in
                        Task { @MainActor in
                            guard let self, self.photosAlbum == album, let current = self.session.playlist?.current,
                                  let asset = PhotosLocation.asset(in: current) else { return }
                            self.photosNeedsRefresh = true
                            if self.photosIsVisible, !self.isShowingHome {
                                self.openPhotos(album: album, asset: asset, refreshing: true)
                            }
                        }
                    }
                }
            } catch {
                guard let self, !Task.isCancelled, !self.isClosed, self.photosGeneration == generation else { return }
                self.photosTask = nil
                self.photosPendingOpen = false
                self.photosPendingRestore = false
                self.photosPendingView = nil
                if refreshing {
                    self.showHome(tab: .recent)
                    self.directFolder?.load(.source(PhotosLocation.root))
                    self.homeView?.browser.show(.source(PhotosLocation.root), selecting: nil)
                }
                self.toast.show(error.localizedDescription)
            }
        }
    }

    private var gridWheelRemainder = 0.0

    /// The MX side wheel on Home: twelve size steps a turn, right larger (as it zooms a photo in).
    func homeThumbWheel(delta: Int, stepsPerRevolution: Int) {
        guard stepsPerRevolution > 0 else { return }
        let inward = Settings.shared.config.thumbZoomInvert ? delta : -delta
        let notches = Double(inward) * 12 / Double(stepsPerRevolution)
        if let host = directFolder, host.showsGrid, host.page.running {
            gridWheelRemainder += notches
            let steps = gridWheelRemainder.rounded(.towardZero)
            gridWheelRemainder -= steps
            if steps != 0 { resizeBrowserCards(.to(host.cardSize + CGFloat(steps) * HomeResize.step)) }
        } else { homeView?.browser.resize(notches: notches) }
    }

    /// The Stash library, made if needed with its page in (Home shows its container on Stash); nil without `stash-url`.
    private func attachedStash() -> StashLibrary? {
        guard let source = StashLibrary.Source.current else { return nil }
        if stash?.source != source { dropStash() }
        let library = stash ?? StashLibrary(source: source) { [weak self] pick in self?.openFromStash(pick) }
        if stash == nil {
            stash = library
            library.attachPage()
            DebugLog.log("stash made")
        }
        return library
    }

    /// A session card's action. Opening asks where the saved tabs should be restored.
    private func sessionChosen(_ saved: SavedSession, _ action: SessionCardAction) {
        guard let registry, let sessions = registry.sessions, let window else { return }
        switch action {
        case .open:
            guard window.attachedSheet == nil else { return }
            let alert = NSAlert()
            alert.messageText = "Restore “\(saved.name)”"
            alert.informativeText = "Choose where to open the saved tabs."
            alert.addButton(withTitle: "Add to Current Window")
            alert.addButton(withTitle: "Open in New Window")
            alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { [weak self] response in
                guard let self, !self.isClosed else { return }
                switch response {
                case .alertFirstButtonReturn:
                    registry.open(session: saved.snapshot, appendingTo: self)
                case .alertSecondButtonReturn:
                    registry.open(session: saved.snapshot)
                default: break
                }
            }
        case .rename:
            Self.askName(on: window, title: "Rename “\(saved.name)”", initial: saved.name) { [weak self] name in
                guard let self else { return }
                Task {
                    let result = await sessions.rename(saved, to: name)
                    self.sessionMutationFinished(result, name: name)
                }
            }
        case .replaceWithCurrent:
            let snapshot = registry.snapshot()
            Task {
                let result = await sessions.replace(saved, with: snapshot)
                sessionMutationFinished(result, name: saved.name)
            }
        case .delete:
            let alert = NSAlert()
            alert.messageText = "Delete “\(saved.name)”?"
            alert.addButton(withTitle: "Delete")
            alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { [weak self] response in
                guard response == .alertFirstButtonReturn, let self else { return }
                Task {
                    let result = await sessions.delete(saved)
                    self.sessionMutationFinished(result, name: saved.name)
                }
            }
        }
    }

    private func sessionMutationFinished(_ result: SessionStore.MutationResult, name: String) {
        let message: String
        switch result {
        case .saved:
            sessionsChanged()
            return
        case .missing:
            sessionsChanged()
            message = "This session no longer exists."
        case .changed:
            sessionsChanged()
            message = "This session changed in another window. Try again."
        case .nameTaken, .confirmationRequired:
            message = "A session named “\(name)” already exists."
        case .unavailable:
            message = "The session storage is unavailable."
        case .writeFailed:
            message = "Loupe couldn’t save the session change."
        }
        guard !isClosed, let window else { return }
        let alert = NSAlert()
        alert.messageText = message
        alert.beginSheetModal(for: window)
    }

    /// A sheet asking for a session name; `done` gets a non-empty one.
    static func askName(on window: NSWindow, title: String, initial: String, done: @escaping (String) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(string: initial)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { response in
            let name = field.stringValue.trimmingCharacters(in: .whitespaces)
            guard response == .alertFirstButtonReturn, !name.isEmpty else { return }
            done(name)
        }
    }

    /// File › Save Session As…: every viewer window under a name; a name taken asks first.
    @objc func saveSessionAs(_ sender: Any?) {
        guard let registry, let sessions = registry.sessions, let window else { return }
        Self.askName(on: window, title: "Save Session As", initial: "") { [weak self] name in
            self?.saveSession(registry.snapshot(), name: name, in: sessions)
        }
    }

    private func saveSession(_ snapshot: SessionSnapshot, name: String, in sessions: SessionStore,
                             replacing confirmed: SessionStore.Replacement? = nil) {
        Task { [self] in
            let result = await sessions.save(snapshot, name: name, replacing: confirmed)
            guard case .confirmationRequired(let replacement) = result else {
                sessionMutationFinished(result, name: name)
                return
            }
            guard !isClosed, let window else { return }
            let alert = NSAlert()
            alert.messageText = "Replace “\(name)”?"
            alert.addButton(withTitle: "Replace")
            alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { [weak self] response in
                guard response == .alertFirstButtonReturn else { return }
                self?.saveSession(snapshot, name: name, in: sessions, replacing: replacement)
            }
        }
    }

    /// The saved sessions changed: every window showing them lists them again.
    private func sessionsChanged() {
        for controller in registry?.controllers ?? [] where controller.isShowingHome && controller.shownTab == .sessions {
            controller.directFolder?.reload()
            controller.homeView?.browser.reload()
        }
    }

    /// A Recent card's action (Home spec §2.3): this tab, a new tab or a new window; a gallery goes through Stash.
    private func recentChosen(_ entry: RecentEntry, _ action: HomeCardAction) {
        let force: OpenForce?
        switch action {
        case .open: force = nil
        case .openNewTab: force = .tab
        case .openNewWindow: force = .window
        case .remove:
            session.recent?.hide(entry.path)
            showHome(tab: .recent)
            return
        case .copyPath:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(entry.path, forType: .string)
            toast.show("Path copied")
            return
        case .showInFinder:
            let file = entry.coverURL
            NSWorkspace.shared.activateFileViewerSelecting([file.flatMap { ArchivePath.split($0)?.archive } ?? file ?? entry.url])
            return
        }
        guard let recent = session.recent, let visit = recent.visitToken(for: entry.url) else { return }
        // A share that does not answer within a second is tried as if it were there.
        recentOpen.submit(inCurrentTab: force == nil) {
            let file = entry.kind == .pdf ? nil : entry.coverURL
            let inArchive = entry.kind == .archive
            let paths = [entry.path] + (file.map { inArchive ? [] : [$0.path] } ?? [])
            let found = await HomeGrid.availability(of: paths, timeout: .seconds(1))
            let folderExists = found[entry.path].flatMap { $0 } ?? true
            let fileExists = inArchive ? folderExists : (file.flatMap { found[$0.path].flatMap { $0 } } ?? true)
            return RecentOpen.plan(entry, folderExists: folderExists, fileExists: fileExists && file != nil)
        } deliver: { [weak self] plan in
            guard let self, !isClosed, recent.visitToken(for: entry.url) == visit,
                  force != nil || ((isShowingRecentCards || isShowingStart) && browserWindowIsVisible) else { return }
            openRecent(plan, force: force)
        }
    }

    #if DEBUG
    func selectRecentItemForBench(_ url: URL) {
        homeView?.browser.show(.source(HomeCollections.recent), selecting: "recent:" + url.standardizedFileURL.path)
    }

    func recentSummaryForBench(_ url: URL) -> ResumeSummary? {
        homeSources?.collections.resumeSummary(for: "recent:" + url.standardizedFileURL.path)
    }

    var recentDetailForBench: String? { recentResumeDetails?.benchLine }

    func recentFileViewCountForBench(_ folder: URL) -> Int? {
        guard isShowingHome, homeView?.browser.location == .folder(folder.standardizedFileURL) else { return nil }
        return homeSources?.folders.lastListing(for: .folder(folder.standardizedFileURL))?.entries.count
    }

    func recentFileViewWatchReadyForBench(_ folder: URL) -> Bool {
        homeSources?.folders.isWatchingForBench(folder.standardizedFileURL) == true
    }

    func openRecentItemForBench() {
        guard let entry = homeView?.browser.selectedEntry else { return }
        homeSources?.collections.open(entry, how: .open)
    }

    func continueRecentItemForBench() -> Bool {
        guard let entry = homeView?.browser.selectedEntry, let source = homeSources?.collections,
              source.menu(for: entry).contains(where: { $0.id == "first-unseen" }) else { return false }
        source.perform("first-unseen", on: entry)
        return true
    }
    #endif

    private func chooseStartFolder() {
        guard let window, window.attachedSheet == nil else { return }
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = picker.url, let self, self.isShowingHome else { return }
            if let host = self.directFolder { host.load(.folder(url)); return }
            self.homeView?.browser.show(.folder(url), selecting: nil)
            self.homeView?.browser.takeFocus()
        }
    }

    private func navigateFromStart(_ route: MissionStartPage.Route) {
        guard isShowingStart, !isTabOverviewVisible else { return }
        if let host = directFolder {
            switch route {
            case .files: host.load(.places)
            case .favorites: host.load(.source(HomeFavorites.sourceID))
            case .recent: host.load(.source(HomeCollections.recent))
            case .sessions: host.load(.source(HomeCollections.sessions))
            case .categories: showCategories()
            case .webImages: host.load(.source(HomeCollections.webImages))
            case .chooseFolder: chooseStartFolder()
            case .compare: chooseComparisonPhotos()
            case .tools: host.gridMount.startPage?.selectCategory(4)
            }
            return
        }
        guard let browser = homeView?.browser else { return }
        switch route {
        case .files: browser.show(.places, selecting: nil)
        case .recent: browser.show(.source(HomeCollections.recent), selecting: nil)
        case .favorites: browser.show(.source(HomeFavorites.sourceID), selecting: nil)
        case .sessions: browser.show(.source(HomeCollections.sessions), selecting: nil)
        case .categories: showCategories(); return
        case .webImages: browser.show(.source(HomeCollections.webImages), selecting: nil)
        case .chooseFolder: chooseStartFolder(); return
        case .tools: homeSources?.home.startPage?.showTools(); return
        case .compare: chooseComparisonPhotos(); return
        }
        browser.takeFocus()
    }

    private func chooseComparisonPhotos() {
        guard let window, window.attachedSheet == nil else { return }
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.image]
        picker.allowsMultipleSelection = true
        picker.message = "Select two photos to compare."
        picker.beginSheetModal(for: window) { [weak self] result in
            guard result == .OK, let self, !self.isClosed else { return }
            guard picker.urls.count == 2 else { self.toast.show("Select exactly two photos"); return }
            self.registry?.openComparison(picker.urls, from: self)
        }
    }

    private func updateRecentResumeDetails() {
        let selected = isShowingRecentCards && browserWindowIsVisible ? (directFolder?.target.selectedEntry ?? homeView?.browser.selectedEntry) : nil
        let summary = selected.flatMap { homeSources?.collections.resumeSummary(for: $0.id) }
        recentResumeDetails?.show(summary?.detailLine)
    }

    private func openFirstUnseenFromRecent(_ entry: RecentEntry) {
        guard isShowingRecentCards, browserWindowIsVisible, let recent = session.recent,
              let visit = recent.visitToken(for: entry.url) else { return }
        let history = session.fileViewHistory
        let settings = folderSettings
        recentOpen.submit(inCurrentTab: true, coalescing: visit) {
            () async -> (RecentOpen.FirstUnseen, BrowserSort, FileViewHistory.RouteCheckpoint) in
            let startSort = BrowserSort.forFolder(entry.url, settings: settings)
            let checkpoint = history.routeCheckpoint
            guard let target = await FolderNavigator.recentContents(of: entry.url), !Task.isCancelled,
                  recent.visitToken(for: entry.url) == visit,
                  var list = try? await FolderPlaylistPreparation.shared.prepare(target, sort: startSort,
                                                                                 remembered: { _, _ in nil }) else {
                return (.unavailable, startSort, checkpoint)
            }
            while !Task.isCancelled, recent.visitToken(for: entry.url) == visit {
                let sort = BrowserSort.forFolder(entry.url, settings: settings)
                if list.sort != sort {
                    guard let reordered = try? await FolderPlaylistPreparation.shared.reorder(list, sort: sort) else { break }
                    list = reordered
                }
                let checkpoint = history.routeCheckpoint
                let result = await RecentOpen.firstUnseen(entry, ordered: list.files, history: history)
                if sort == BrowserSort.forFolder(entry.url, settings: settings) { return (result, sort, checkpoint) }
            }
            return (.unavailable, startSort, checkpoint)
        } deliver: { [weak self] result in
            guard let self, !isClosed, isShowingRecentCards, browserWindowIsVisible,
                  recent.visitToken(for: entry.url) == visit else { return }
            let (destination, sort, checkpoint) = result
            if destination != .unavailable, sort != BrowserSort.forFolder(entry.url, settings: settings) {
                openFirstUnseenFromRecent(entry)
                return
            }
            switch destination {
            case .file(let url):
                if history.mayUseUnseenResult(for: url, since: checkpoint) { openRecent(.file(url), force: nil) }
            case .allViewed:
                if history.mayUseUnseenResult(since: checkpoint) { toast.show("All Photos Viewed") }
            case .unavailable: toast.show("Viewing progress is unavailable")
            }
        }
    }

    private func openRecent(_ plan: RecentOpen.Plan, force: OpenForce?) {
        // A plain click: this tab, unless another tab shows it already.
        let openIn: OpenIn? = force == nil ? .replace : nil
        switch plan {
        case .file(let url): registry?.open(.file(url), force: force, openIn: openIn, from: self, returnTo: .recent)
        case .folder(let url): registry?.open(.folder(url), force: force, openIn: openIn, from: self, returnTo: .recent)
        case .gallery(let id, let list):
            let context = list.map { StashGalleryListContext(variables: $0.variables, index: $0.index, count: $0.count) }
            let pick = StashGalleryPick(id: id, list: context, newTab: force == .tab, newWindow: force == .window)
            registry?.open(.stashGallery(id: id), force: force, openIn: openIn, from: self, stashPick: pick,
                           returnTo: .recent)
        case .notAvailable(let name):
            toast.show("\(name) is not available")
        }
    }

    /// `stash-url`, its key or the path rules changed: a new library next time; one on screen is made again now.
    func stashSettingsChanged() {
        guard let stash, stash.source != StashLibrary.Source.current else { return }
        let shown = isShowingStash
        dropStash()
        if shown { showHome(tab: .stash) }
    }

    private func dropStash() {
        stashPicks.cancel()
        stash?.container.removeFromSuperview()
        stash = nil
    }

    /// File › Back (⌘[), "‹ Recent" / "‹ Stash", the `back` action: back to the Home tab what is shown was opened
    /// from, as a browser's Back.
    @objc func goBack(_ sender: Any?) {
        guard let backTarget else { return }
        if HomeBack.showsCurrentPhoto(backTarget) { browseFolder(nil) } else { showHome(tab: backTarget) }
    }

    /// Where Back goes (`HomeBack`): the Home tab the photo was opened from, else Recent.
    private var backTarget: HomeTab? {
        HomeBack.target(returnsTo: returnsTo, showingHome: isShowingHome, hasPhoto: pdfReader != nil || session.playlist?.current != nil,
                        stashAvailable: StashLibrary.Source.current != nil)
    }

    private var canGoBack: Bool { backTarget != nil }

    /// File › Close Window (⇧⌘W), the `close-window` action: every tab of this window.
    @objc func closeWindow(_ sender: Any?) {
        guard let window else { return }
        window.performClose(sender)
    }

    // MARK: Stash

    /// A gallery clicked in Stash (Stash spec §2.2): entered here, unless another tab takes it.
    private func openFromStash(_ pick: StashGalleryPick) {
        guard stash != nil else { return }
        DebugLog.log("stash pick gallery \(pick.id) list \(pick.list.map { "#\($0.index)" } ?? "none")")
        // Open in another tab (the one showing it, or a new one for a ⌘-click): this one stays on Stash (spec §2.3).
        let initiatingTab = missionSessions?.selected
        if onStashPick?(pick) == true {
            // A logical destination in this window starts its own request during routing.
            if missionSessions?.selected == initiatingTab { stashPicks.cancel() }
            return
        }
        enterFromStash(pick)
    }

    /// The gallery of `pick`, whichever tab it was clicked in: asked of Stash, mapped to this Mac (mounting its share),
    /// opened like a folder; Stash goes away only once the gallery is entered, and only for the latest click.
    private func enterFromStash(_ pick: StashGalleryPick, restoring: SessionSnapshot.Tab? = nil) {
        stopPhotos()
        guard let library = stash else { return }
        if missionSessions != nil {
            restoredTab = restoring ?? .gallery(id: pick.id, list: pick.list?.variables, index: pick.list?.index,
                count: pick.list?.count, file: nil, view: nil)
        }
        let savedFile: String?
        let savedView: SavedView?
        if case .gallery(_, _, _, _, let file, let view) = restoring {
            savedFile = file
            savedView = view.flatMap(SavedView.init(text:))
        } else {
            savedFile = nil
            savedView = nil
        }
        let token = stashPicks.begin()
        Task { [weak self] in
            let gallery: StashGallery?
            do {
                gallery = try await library.client.gallery(id: pick.id)
            } catch {
                guard let self, self.stashPicks.isCurrent(token) else { return }
                self.stashFailed(library, StashOpenError.noAnswer(error.localizedDescription).localizedDescription)
                return
            }
            guard let self, self.stashPicks.isCurrent(token) else { return }
            guard let gallery, let path = gallery.path else {
                if self.galleryReturn == .recent { self.showHome(tab: .stash) }
                library.page.navigate(to: "/galleries/\(pick.id)")   // a virtual gallery: Stash's own page
                return
            }
            switch await library.resolve(path) {
            case .failure(let error):
                guard self.stashPicks.isCurrent(token) else { return }
                self.stashFailed(library, error.localizedDescription)
            case .success(let url):
                guard self.stashPicks.isCurrent(token) else { return }
                self.session.openFolder(url, isWanted: { [weak self] in self?.stashPicks.isCurrent(token) ?? false },
                                        restoringFile: savedFile, restoringView: savedView, restoring: restoring != nil) {
                    [weak self] entered in
                    guard let self, self.stashPicks.isCurrent(token) else { return }
                    guard entered else {
                        // Why, as the stats line says it: no photos, a damaged archive, a share not answering.
                        self.stashFailed(library, self.session.folderMessage ?? "No photos in \(path)")
                        return
                    }
                    self.galleryEntered(gallery, id: pick.id, at: url, list: pick.list)
                }
            }
        }
    }

    /// A gallery could not be entered: Stash says why on its page; from a Recent card, the toast does (Home stays).
    private func stashFailed(_ library: StashLibrary, _ text: String) {
        if galleryReturn == .recent || !isShowingStash {
            galleryReturn = .stash
            toast.show(text)
        } else {
            library.showMessage(text)
        }
    }

    /// The gallery is on screen: Home steps aside, ⌘W brings it back.
    private func galleryEntered(_ gallery: StashGallery, id: String, at url: URL, list: StashGalleryListContext?) {
        hideHome()
        returnsTo = galleryReturn
        galleryReturn = .stash
        restoredTab = nil
        stashGallery = (id, url.standardizedFileURL)
        stashList = list
        captureMission()
        refreshMissionTabs()
        let tidy = Settings.shared.config.stashTitleTidy
        session.recent?.entered(url, kind: ArchivePath.isArchive(url) ? .archive : .folder,
                                gallery: RecentGallery(id: id, list: list.map(Self.recentList)),
                                title: StashGalleryTitle.display(title: gallery.title, path: gallery.path, tidy: tidy),
                                clearsGallery: false)
        guard let library = stash else { return }
        session.stashNavigator = list.map { StashGalleryNavigator.make(list: $0, library: library, toast: toast) }
        if let list {
            folderSlots?.useGalleries(StashFolderStripSource(context: list, library: library, tidy: tidy), id: id, folder: url)
        }
        let config = Settings.shared.config
        guard config.folderToast else { return }
        let title = StashGalleryTitle.display(title: gallery.title, path: gallery.path, tidy: config.stashTitleTidy)
        toast.show(list.map { ListFolderNavigator.label(title: title, index: $0.index, count: $0.count) } ?? title)
    }

    /// A Stash list step entered gallery `id`: Recent keeps it with the list at the gallery's place in it.
    private func recordRecentGallery(id: String, at folder: URL) {
        guard let navigator = session.stashNavigator else { return }
        Task { [weak self] in
            let index = await navigator.position
            guard let self else { return }
            let list = self.stashList.map { StashGalleryListContext(variables: $0.variables, index: index, count: $0.count) }
            self.stashList = list
            let title = StashGalleryTitle.display(title: folder.lastPathComponent, path: folder.path,
                                                  tidy: Settings.shared.config.stashTitleTidy)
            self.session.recent?.entered(folder, kind: ArchivePath.isArchive(folder) ? .archive : .folder,
                                         gallery: RecentGallery(id: id, list: list.map(Self.recentList)), title: title,
                                         clearsGallery: false)
        }
    }

    static func recentList(_ list: StashGalleryListContext) -> RecentGalleryList {
        RecentGalleryList(variables: list.variables, index: list.index, count: list.count)
    }

    private static func tabTitle(_ tab: HomeTab) -> String { WindowTitle.title(of: tab) }

    /// Keep the return destination on the native toolbar button in both window modes.
    private func updateBackButton() {
        let destination: String?
        if !canGoBack { destination = nil }
        else if session.playlist.flatMap({ PhotosLocation.asset(in: $0.current) }) != nil { destination = "Photos" }
        else { destination = backTarget.map(Self.tabTitle) }
        viewerToolbar.setBackDestination(destination)
    }

    /// The one status of the photo on screen, to the stats bar and the toolbar's chip. A move to another photo brings back a
    /// stats bar that hides by itself.
    private var singleCaption: DirectorCaption?
    private var ordinaryStatus: ImageStatus?

    private var showsTransport: Bool {
        !isClosed && !isShowingHome && !isShowingComparison && !viewerView.isHiddenOrHasHiddenAncestor
            && window?.occlusionState.contains(.visible) == true && (registry == nil || playbackVisible)
    }

    private func syncTransport() {
        guard !isClosed else { return }
        let playing = viewerView.cameraPlaying
        viewerToolbar.updateMontage(playing: playing, transitions: effectiveConfig.photoTransition != .off)
        if playing != transportPlaying {
            transportPlaying = playing
            folderSlots?.refreshSmartZoom()
            cueTask?.cancel()
            if showsTransport && playing != announcedPlaying {
                cueTask = Task { [weak self] in
                    do { try await Task.sleep(for: .milliseconds(110)) } catch { return }
                    guard let self, showsTransport, viewerView.cameraPlaying == playing else { return }
                    announcedPlaying = playing
                    montageCue.show(playing: playing)
                }
            }
        }
        guard showsTransport else {
            let idle = MontageReadout(playing:false,panels:1)
            viewerToolbar.updateTransport(idle)
            statsBar.updateTransport(idle)
            clockTask?.cancel()
            clockTask = nil
            montageCue.isHidden = true
            return
        }
        let advancing = updateCutClock()
        if !advancing { clockTask?.cancel(); clockTask = nil }
        else if clockTask == nil {
            clockTask = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                    guard let self else { return }
                    if !showsTransport || !updateCutClock() { clockTask = nil; return }
                }
            }
        }
    }

    private var lastPanelScale:CGFloat?
    private func updateCutClock() -> Bool {
        let sample = viewerView.montageReadout(at: CACurrentMediaTime())
        viewerToolbar.updateTransport(sample)
        statsBar.updateTransport(sample)
        let next = viewerView.singleCaption(sample)
        if singleCaption != next || lastPanelScale != viewerView.visiblePanelScale {
            singleCaption = next
            applyContextStatus()
        }
        return sample.playing && sample.advancing
    }

    #if DEBUG
    var auditLeadStatus:(ImageStatus,String) { (statsBar.auditStatus,viewerToolbar.auditPosition) }
    #endif

    private func applyContextStatus() {
        guard var status = ordinaryStatus else { return }
        let settings = viewerView.contextSettings
        let report = viewerView.contextReport
        let mode = report?.replay == true ? "Best Moments" : ["Single", "Sequence", viewerView.contextEditTitle, "Classic"][settings.mode]
        if settings.usesSequence, let report, let owner = viewerView.contextOwner,
           let i = report.leadIndex, let list = session.playlist, list.files.indices.contains(i), list.files[i] == owner {
            status.showLead(owner,index:i,count:list.files.count,counted:session.folderCounted,
                            size:report.leadSize,metadata:session.photoFacts[owner],bytes:list.stamps[owner]?.size)
            status.upscale = viewerView.upscaleStatus
            status.zoomDetails?.group = report.caption?.theme ?? "—"
            askPhotoFacts(owner)
        }
        var step = ""
        if let report, !report.numbers.isEmpty, settings.mode != 0 || report.total > 1 {
            if settings.mode != 0 { status.title = report.title }
            step = " · \(report.step)/\(report.total)"
            status.note = mode + step
        }
        var director: DirectorStatus?
        if let caption = settings.mode == 0 ? singleCaption : report?.caption, status.photo != nil {
            let position = mode + step
            var hint = caption.hint(mode: position, settings: settings, tuning: viewerView.montageOptions.tuning)
            if let report { hint += "\n" + report.title }
            director = DirectorStatus(caption: caption, position: position, compact: caption.short + step, hint: hint)
            let theme = caption.theme.flatMap { $0.isEmpty ? nil : String($0.prefix(32)) }
            status.note = [caption.title, theme, position].compactMap { $0 }.joined(separator: " · ")
        }
        lastPanelScale = viewerView.visiblePanelScale
        if let scale = lastPanelScale, scale.isFinite, scale > 0 {
            status.zoomDetails?.scale = scale
            let text = String(format:scale < 0.1 ? "%.1f%%" : "%.0f%%",scale*100)
            status.compactZoom = text
            if let i = status.facts.firstIndex(where:{ $0.kind == .zoom }) { status.facts[i] = .init(.zoom,text) }
            else { status.facts.append(.init(.zoom,text)) }
        }
        status.zoomDetails?.cinematic = !settings.isClassic && effectiveConfig.cinematicMotion
        statsBar.update(status, director: director)
        viewerToolbar.updateStatus(status, zoomMode:lastPanelScale == nil && report?.leadIndex == nil ? (session.zoomTarget ?? session.transform).mode : nil, director: director)
    }

    private func updateStatus() {
        updateBackButton()
        // Camera begin and end publish their own updates. Avoid solving every group on every frame.
        if !viewerView.isCinematicRouteInProgress { folderSlots?.refreshSmartZoom() }
        var status = session.imageStatus
        status.zoomDetails?.cinematic = !viewerView.contextSettings.isClassic && effectiveConfig.cinematicMotion
        if !isShowingHome, !status.stale, status.photo != nil, status.photo == session.entry?.url {
            status.upscale = viewerView.upscaleStatus
        }
        status.mayLoadMore = webImageViewer?.search.hasMore == true
        askPhotoFacts(status.photo)
        ordinaryStatus = status
        applyContextStatus()
        viewerToolbar.updateMontage(playing: viewerView.cameraPlaying, transitions: effectiveConfig.photoTransition != .off)
        viewerToolbar.updateCollage(viewerView.montageOptions, available: montageAvailable)
        if !status.navigationKey.isEmpty, status.navigationKey != lastNavigationKey {
            lastNavigationKey = status.navigationKey
            statsBar.reveal()
        }
    }

    /// The photo's EXIF for the status chip and the stats bar: its thumbnail's facts (memory or the catalog), else its
    /// header (ImageIO reads only that; the viewer is reading the file anyway). Once per photo.
    private func askPhotoFacts(_ url: URL?) {
        guard let url, url.isFileURL, PlaybackMedia.candidate(url) != .video,
              session.photoFacts[url] == nil, !factsAsked.contains(url) else { return }
        if factsAsked.count > 300 { factsAsked = []; session.photoFacts = [:] }
        factsAsked.insert(url)
        let store = thumbnails
        Task { @MainActor [weak self] in
            var facts = await store.facts([url])[url]
            if facts == nil, url.isFileURL, ArchivePath.split(url) == nil {
                facts = await Task.detached(priority: .utility) { PhotoFacts.read(url: url) }.value
            }
            // A photo without EXIF is read too (empty facts): its exposure is no longer awaited.
            guard let self else { return }
            self.session.photoFacts[url] = facts ?? FileFacts()
            self.updateStatus()
        }
    }

    private var factsAsked: Set<URL> = []

    /// The subjects of the photo on screen and, with `subject-analysis=ahead`, of the next ones (smart zoom spec §5),
    /// while `step-pan=subject` needs them. A new photo on screen first drops what the step left behind; nothing starts
    /// while it is not sharp yet (`ShownQuality`); then it is asked for once, and its neighbours. Runs on every session
    /// change (a pan too), so the photo asked for already returns before anything else is read.
    private var montageNeedsAnalysis: Bool { viewerView.usesMontage }
    private var montageNeedsPose: Bool { montageNeedsAnalysis && viewerView.montageOptions.pose }
    private var subjectAnalysis: SubjectAnalysis {
        let configured = Settings.shared.config.subjectAnalysis
        if montageNeedsAnalysis { return configured == .off ? .onDemand : configured }
        return session.smartZoom.analysis(configured)
    }

    private var requestsSubjectPanAnalysis: Bool {
        effectiveConfig.subjectPanDetents && effectiveConfig.subjectAnalysis != .off
    }

    private struct SubjectRequest: Equatable {
        let url: URL
        let image: ObjectIdentifier
        let stamp: FileStamp?
        let analysisID: String
        let applied: Bool
        let exact: Bool
        let pose: Bool
    }

    private func stopExactSubjectAnalysis() {
        guard subjectsAsked?.exact == true else { return }
        subjectsAsked = nil
        subjects.keepOnly([])
    }

    private func askSubjects() {
        let exact = requestsSubjectPanAnalysis && window?.isKeyWindow == true
            && window?.occlusionState.contains(.visible) == true && !fileHistoryCoveredByHome && !isTabOverviewVisible
        let image = session.image
        let current = session.playlist?.current
        if let asked = subjectsAsked, asked.exact,
           !exact || current != asked.url || image.map(ObjectIdentifier.init) != asked.image {
            stopExactSubjectAnalysis()
        }
        guard let current else { return }
        if current != subjectsCurrent {
            subjectsCurrent = current
            subjects.keepOnly([current])
        }
        let analysis = subjectAnalysis
        guard analysis != .off || exact else { subjects.keepOnly([]); subjectsAsked = nil; return }
        let busy = (session.shownQuality ?? .thumb) < .sharp
        subjects.setForegroundBusy(busy)
        let entry = session.entry
        guard !busy, entry?.url == current, entry?.pyramidIsSeeded == false, let image else { return }
        let applied = session.appliesOrientation
        let setup = effectiveConfig.detectorSetup
        // Track the decoded pixels even if a replacement kept the same path.
        let asked = SubjectRequest(url: current, image: ObjectIdentifier(image), stamp: entry?.sourceStamp, analysisID: setup.analysisID,
                                   applied: applied, exact: exact, pose: montageNeedsPose)
        guard asked != subjectsAsked else { return }
        let rules = session.zoomRules(current)
        let needed = exact || session.smartZoom.mode != .off || rules.pan == .subject || session.subjectZoom
            || rules.anchor == .subject || rules.stepZoom == .subject || viewerView.subjectOverlayView.isOn || montageNeedsAnalysis
        guard needed, session.currentPages?.second == nil else { subjects.keepOnly([]); return }
        subjectsAsked = asked
        subjects.request(current, image: image, orientation: session.drawOrientation, applied: applied, setup: setup,
                         ahead: false, exactImage: exact, pose: asked.pose) { [weak self, weak image] boxes in
            guard let self, let image, session.image === image, subjectsAsked == asked else { return }
            self.viewerView.subjectZoomArrived(for: current, boxes: boxes)
            self.viewerView.subjectsArrived(for: current, boxes: boxes)
            self.viewerView.subjectOverlayView.refresh()
        }
        // Under the custom detector the next photos are looked at ahead too: each comes framed, with no Fit first.
        guard analysis == .ahead else { return }
        session.subjectNeighbours(limit: SubjectFinder.aheadLimit) { [weak self] neighbours in
            // A callback that comes after another step belongs to a photo no longer on screen.
            guard let self, subjectAnalysis == .ahead, subjectsAsked == asked, session.playlist?.current == current else { return }
            subjects.keepOnly(Set([current] + neighbours.map(\.0)))
            for (url, image, orientation) in neighbours {
                subjects.request(url, image: image, orientation: orientation, applied: applied,
                                 setup: effectiveConfig.detectorSetup, ahead: true) { _ in }
            }
        }
    }

    /// Show Subjects (`⇧G`, View › Show Subjects) for this window: on, it asks for the subjects of the photo on screen
    /// as smart zoom would.
    @objc func toggleSubjects(_ sender: Any?) {
        pausePhotoShowForInput()
        let overlay = viewerView.subjectOverlayView
        overlay.isOn.toggle()
        viewerView.refreshSubjectPreview()
        toast.show(overlay.isOn ? "Show subjects: on" : "Show subjects: off")
        if overlay.isOn {
            if session.smartZoom.mode == .off { setSmartZoomMode(preferredSmartMode) }
            subjectsAsked = nil; askSubjects()
        }
    }

    /// The crop check (`SubjectCrop`): Vision on the visible part of the photo on screen, once the view rested; a
    /// view that is (most of) the whole photo clears it.
    private func lookAtCrop(_ url: URL, _ transform: ViewTransform) {
        guard !viewerView.isCinematicRouteInProgress else { return }
        let overlay = viewerView.subjectOverlayView
        let chain = session.zoomRules(url).chain
        guard Settings.shared.config.subjectRecheck, session.entry?.url == url, let image = session.image,
              session.currentPages?.second == nil,
              subjectAnalysis != .off, let region = SubjectCrop.region(transform) else {
            overlay.setCrop(url, boxes: nil, chain: chain)
            return
        }
        let analysisID = effectiveConfig.detectorSetup.analysisID
        subjects.requestCrop(image: image, orientation: session.drawOrientation, region: region, setup: effectiveConfig.detectorSetup) { [weak self, weak overlay] boxes in
            guard let self, !viewerView.isCinematicRouteInProgress,
                  effectiveConfig.detectorSetup.analysisID == analysisID else { return }
            overlay?.setCrop(url, boxes: boxes, chain: chain)
        }
    }

    /// What Show Subjects draws for `url`: the boxes known for it with the folder's chain, or why there are none.
    private func subjectOverlaySource(_ url: URL) -> SubjectOverlayView.Source {
        let rules = session.zoomRules(url)
        // Framing while browsing frames the kind ⇧Z follows first, and may guess a head on a person.
        let chain = session.browse.chain(rules.chain)
        if session.currentPages?.second != nil { return .init(boxes: nil, chain: chain, note: "Subjects: not in two-page view") }
        if subjectAnalysis == .off, SubjectFinder.boxes(for: url, applied: session.appliesOrientation, setup: effectiveConfig.detectorSetup) == nil { return .init(boxes: nil, chain: chain, note: "SmartZoom is off · choose Pan only or Auto framing to analyse subjects") }
        let applied = session.appliesOrientation
        // Every kind is looked for (`SubjectFinder.searched`): another chain (⌥G, the menu) frames the same boxes anew.
        let boxes = SubjectFinder.boxes(for: url, applied: applied, setup: effectiveConfig.detectorSetup)
        return .init(boxes: boxes, chain: chain, note: boxes == nil ? "Looking for subjects…" : nil,
                     mode: rules.detector?.name,
                     composition: boxes.flatMap { b in
                         chain.lazy.compactMap { SubjectFraming.composition(b, kind: $0, options: rules.composition, imageSize: self.session.transform.imageSize) }.first
                     })
    }

    /// The zoom menu's smart zoom items (`SmartZoomMenu`): a folder key for the main window's folder, a global one
    /// (`subject-analysis`) into loupe.conf.
    @objc func chooseSmartZoom(_ sender: NSMenuItem) {
        guard let id = sender.identifier?.rawValue, id.hasPrefix("smart-zoom|") else { return }
        pausePhotoShowForInput()
        let parts = id.split(separator: "|", maxSplits: 2).map(String.init)
        let key = parts[1], value = parts[2]
        if key == "smart-zoom", let mode = SmartZoomMode(rawValue: value) { setSmartZoomMode(mode); return }
        if Config.zoomFolderKeys.contains(key) {
            setTabZoom(key, value)
            toast.show("\(sender.title) · tab")
        } else if Config.folderKeys.contains(key), let folder {
            folderSettings.set(key, value, for: folder)
            toast.show("\(sender.title) · folder")
        } else {
            let title = sender.title
            Settings.shared.saveAsDefault([key: value]) { [weak self] result in
                switch result {
                case .saved: self?.toast.show(title)
                case .failed: self?.showConfigWriteFailure()
                case .superseded: break
                }
            }
        }
    }

    /// Zoom › Custom Detector › a mode: the detector on for the folder in that mode, at the mode's size (chosen again: its
    /// size back).
    @objc func chooseDetectorMode(_ sender: NSMenuItem) {
        guard let id = sender.identifier?.rawValue, id.hasPrefix("detector-mode|") else { return }
        pausePhotoShowForInput()
        setDetector(String(id.dropFirst("detector-mode|".count)))
    }

    /// Zoom › Custom Detector › Off, as `0`.
    @objc func turnDetectorOff(_ sender: Any?) {
        pausePhotoShowForInput()
        setDetector(nil)
    }

    /// The custom detector on in `mode` for the folder, or off (nil), remembered at once (owner, 2026-10-28: "чтобы
    /// все было на автомате"): the folder's values, the tab's own dropped. The sizes carried start again from the mode's,
    /// and the photo on screen is framed now.
    private func setDetector(_ mode: String?, activate: Bool = false) {
        if MissionWorkspace.contextEditorEnabled {
            pausePhotoShowForInput()
            let setup = loadProfile(mode ?? "Vision")
            setup.store(in: Settings.detectorPreferences)
            Settings.detectorPreferences.set(ZoomKeys.profileSelection(mode), forKey: ZoomKeys.lastProfileKey)
            applyProfile(setup)
            toast.show("Profile: " + setup.name)
            return
        }
        let selection = ZoomKeys.profileSelection(mode)
        var values = selection
        if activate && session.smartZoom.mode == .off { values["smart-zoom"] = session.smartZoom.lastEnabled.rawValue }
        setTabZoom(values)
        Settings.detectorPreferences.set(selection, forKey: ZoomKeys.lastProfileKey)
        if let folder { for (key, value) in selection { folderSettings.set(key, value, for: folder) } }
        session.browse.useProfile(ZoomRules(config: effectiveConfig).detector?.name ?? "vision")
        toast.show("Profile: \(mode ?? "Vision")")
        viewerView.frameSubjectNow()
    }

    /// `⇧M`: `size` of `mode` in detector.conf set to `size`, the share of the window the target framed takes; the
    /// settings read again, so every window frames at it.
    private func saveDetectorSize(_ size: Double, of mode: String) {
        writeProfileValues(["size": "\(min(max(size, 0.2), 1) * 100)%"], name: mode)
    }

    /// A zoom choice for this tab (`tabZoomValues`): the window follows at once, as for a folder's change.
    private func setTabZoom(_ key: String, _ value: String) {
        setTabZoom([key: value])
    }

    private func setTabZoom(_ values: [String: String], startingCamera: Bool = false) {
        var values = values
        let targetChanged = values[ZoomKeys.targetKey] != nil
        if targetChanged && session.smartZoom.mode == .off && values["smart-zoom"] == nil { values["smart-zoom"] = session.smartZoom.lastEnabled.rawValue }
        tabZoomValues.merge(values) { $1 }
        if !ViewingProfile.keys.isDisjoint(with: values.keys) { publishSetup() }
        updateEffectiveConfig(startingCamera: startingCamera)
        if values["smart-zoom"] != nil {
            Settings.detectorPreferences.set(session.smartZoom.rememberedValues, forKey: SmartZoomState.preferenceKey)
        }
        updateStatus()
        viewerView.subjectOverlayView.refresh()
        askSubjects()   // another chain or a pan that needs the subjects
        if targetChanged { session.browse.followed = nil; viewerView.frameSubjectNow() }
    }

    private func zoomSaveValues(smart: Bool) -> [String: String] {
        let keys = smart ? ZoomKeys.smartSaveKeys : ZoomKeys.manualSaveKeys
        var values = Dictionary(uniqueKeysWithValues: keys.compactMap { key in effectiveConfig.text(forKey: key).map { (key, $0) } })
        if smart && session.smartZoom.mode == .off { values["smart-zoom"] = session.smartZoom.lastEnabled.rawValue }
        return values
    }

    private func saveZoomFolder(smart: Bool) {
        guard let folder else { return }
        let wasManual = session.smartZoom.mode == .off
        let values = zoomSaveValues(smart: smart)
        if smart && wasManual { tabZoomValues["smart-zoom"] = "off" }
        for (key, value) in values { folderSettings.set(key, value, for: folder) }
        for (key, value) in values where tabZoomValues[key] == value {
            if !sharingSetup || !ViewingProfile.keys.contains(key) { tabZoomValues[key] = nil }
        }
        // Saving the inactive Smart preference must not enable it in the current tab.
        if smart && wasManual { tabZoomValues["smart-zoom"] = "off" }
        updateEffectiveConfig()
        toast.show(smart ? "SmartZoom settings saved for folder" : "Manual zoom settings saved for folder")
    }

    @objc func saveManualZoomFolder(_ sender: Any?) { saveZoomFolder(smart: false) }
    @objc func saveSmartZoomFolder(_ sender: Any?) { saveZoomFolder(smart: true) }
    @objc func saveManualZoomDefaults(_ sender: Any?) { saveZoomDefaults(smart: false) }
    @objc func saveSmartZoomDefaults(_ sender: Any?) { saveZoomDefaults(smart: true) }
    private var zoomDefaultsSaveInFlight = false
    private func saveZoomDefaults(smart: Bool) {
        guard !zoomDefaultsSaveInFlight else { return }
        let values = zoomSaveValues(smart: smart)
        zoomDefaultsSaveInFlight = true
        if smart && session.smartZoom.mode == .off { tabZoomValues["smart-zoom"] = "off" }
        Settings.shared.saveAsDefault(values) { [weak self] result in
            guard let self else { return }
            zoomDefaultsSaveInFlight = false
            switch result {
            case .saved: toast.show(smart ? "SmartZoom defaults saved" : "Manual zoom defaults saved")
            case .failed: toast.show("Zoom defaults could not be saved")
            case .superseded: break
            }
        }
    }

    /// `⇧Z`: the subjects of the photo on screen at once (`.userInitiated`), whatever `step-pan` and `subject-analysis`
    /// say; the view zooms when they are in.
    private func askSubjectZoom(_ url: URL) {
        guard session.smartZoom.mode != .off, let image = session.image, session.entry?.url == url else { return }
        let analysisID = effectiveConfig.detectorSetup.analysisID
        subjects.request(url, image: image, orientation: session.drawOrientation, applied: session.appliesOrientation,
                         setup: effectiveConfig.detectorSetup, ahead: false, urgent: true, pose: montageNeedsPose) { [weak self] boxes in
            guard let self, effectiveConfig.detectorSetup.analysisID == analysisID else { return }
            self.viewerView.subjectZoomArrived(for: url, boxes: boxes)
        }
    }

    private func askCinematicSubjects(_ visit: CinematicController.Visit, urgent: Bool) {
        guard session.cinematicVisit == visit, let image = session.image else { return }
        guard urgent || subjectAnalysis != .off else {
            viewerView.cinematicSubjectsArrived(for: visit, boxes: nil)
            return
        }
        subjects.request(visit.url, image: image, orientation: session.drawOrientation,
                         applied: session.appliesOrientation, setup: effectiveConfig.detectorSetup,
                         ahead: false, urgent: urgent, pose: montageNeedsPose) { [weak self] boxes in
            guard let self, session.cinematicVisit == visit else { return }
            viewerView.cinematicSubjectsArrived(for: visit, boxes: boxes)
        }
    }

    /// The finder of this window's photos' subjects, over the catalog.
    private lazy var subjects: SubjectFinder = {
        let store = thumbnails
        return SubjectFinder(stored: { url in await store.subjects([url])[url] },
                             keep: { url, boxes in await store.keepSubjects([url: boxes]) })
    }()
    /// The photo on screen the finder's queue was last cut for.
    private var subjectsCurrent: URL?

    /// The photo and chain whose subjects were asked for last.
    private var subjectsAsked: SubjectRequest?

    private var lastMotionChromeUpdate: CFTimeInterval = 0

    private func motionFrameDidChange() {
        // The photo and listing are the same. Keep the render state, overlays and
        // scale-dependent cache decisions live, while the text controls refresh
        // at a readable rate. Structural changes and leg endings use onChange.
        viewerView.sessionDidChange()
        let now = CACurrentMediaTime()
        guard now - lastMotionChromeUpdate >= 0.1 else { return }
        lastMotionChromeUpdate = now
        updateStatus()
        updateInfoPanel()
    }

    private func sessionDidChange() {
        refreshTrackball()
        lastMotionChromeUpdate = CACurrentMediaTime()
        surfaceColour.invalidateIfChanged(session.playlist?.current)
        updateWebImageViewer()
        folderSlots?.synchronize(folder: session.playlist?.current.isFileURL == true ? session.playlist?.current.deletingLastPathComponent() : nil)
        folderSlots?.setActive(!isShowingHome && session.playlist?.current.isFileURL == true)
        updateFolder()
        recordRecentViewerMembership()
        viewerView.sessionDidChange()
        updateLongImageStripClearance()
        updatePlayback()
        refreshPhotoShowContext()
        askSubjects()
        updateStatus()
        strip.sessionDidChange()
        updateInfoPanel()
        updateLoadingIndicator()
        updateTitle()
        registry?.contentChanged()
    }

    /// `strip-loading-indicator`: the spinner turns while only the stretched thumbnail is on screen.
    private func applyBackground() {
        let color = Settings.shared.config.background
        guard color != appliedBackground else { return }
        appliedBackground = color
        window?.backgroundColor = NSColor(cgColor: color.cgColor)
        viewerView.setBackground(color)
        updateLoadingIndicator()   // the stand-in's background
    }

    /// `transparency`, `checker-size`, `checker-colors` (and `background`, which `transparency=background` shows): live,
    /// the next frame of a photo with alpha draws over the new backdrop.
    private func applyTransparency() {
        let settings = TransparencySettings(config: Settings.shared.config)
        guard settings != appliedTransparency else { return }
        appliedTransparency = settings
        viewerView.setTransparency(settings)
    }

    /// The folder of the photo on screen, nil before the first photo: the settings window's folder notes.
    var currentFolder: URL? { folder }

    private func recordRecentViewerMembership() {
        guard !isShowingHome, !hasCustomViewer, (registry == nil || playbackVisible), let folder,
              let recent = session.recent, let list = session.playlist, list.usesFolderListing,
              session.coverageOrderIsKnown, let visit = session.recentMembershipVisit, visit.folder == folder else { return }
        let generation = session.viewingOrderGeneration
        if let latest = recentViewerMembership, latest.visit == visit.token, latest.generation == generation { return }
        recentViewerMembership = (visit.token, generation)
        recent.refreshPosition(folder, file: list.current.lastPathComponent, index: list.index,
                               count: list.files.count, for: visit.token)
        recent.recordMembership(list.files, in: folder, for: visit.token, visited: true)
    }

    /// The folder of the photo on screen; a step into another folder recomputes the effective config.
    private func updateFolder() {
        let current = session.playlist?.current.isFileURL == true ? session.playlist?.current.deletingLastPathComponent().standardizedFileURL : nil
        guard current != folder else { return }
        let previous = folder
        folder = current
        viewerView.neuralUpscale.refreshFolderRule(current)
        announceFolder(current, after: previous)
        updateEffectiveConfig(changingFolder: true)
        NotificationCenter.default.post(name: .viewerFolderChanged, object: self)
    }

    /// `folder-toast`: another folder's name as the window enters it (not at the first photo). A Stash list step says
    /// the gallery's own label (`onFolderLabel`); an open from Stash says it in `galleryEntered`, right after this.
    private func announceFolder(_ folder: URL?, after previous: URL?) {
        guard previous != nil, let folder, session.stashNavigator == nil, Settings.shared.config.folderToast else { return }
        toast.show(FolderLabel.name(of: folder))
    }

    /// loupe.conf with the folder's values on top, then the filters from it. A folder entry `Config.applying` refuses
    /// (a hand-edited file) is skipped, reported once, and does not count as the folder's.
    private func updateEffectiveConfig(changingFolder: Bool = false, startingCamera: Bool = false) {
        let (base, values, rejected) = folderConfig(folder)
        var config = base.applyingProfileCamera(cameraDrafts)
        if config.selectedCameraProfile == nil {
            if let visionPlayback { config.cinematicMotion = visionPlayback }
            for (key, value) in cameraDrafts["Vision"] ?? [:] where Config.profileCameraKeys.contains(key) {
                _ = config.set(key, value)
            }
        }
        let accepted = values.filter { key, value in !rejected.contains("\(key)=\(value)") }
        let changed = config != effectiveConfig || accepted != folderValues
        folderValues = accepted
        if let folder {
            for entry in rejected where Self.reportedRejections.insert("\(folder.path): \(entry)").inserted {
                let line = "folder settings for \(folder.path): ignored \(entry)"
                if DebugLog.isEnabled { DebugLog.log(line) } else { FileHandle.standardError.write(Data("loupe: \(line)\n".utf8)) }
            }
        }
        let modelChanged = effectiveConfig.detectorSetup.analysisID != config.detectorSetup.analysisID
        let keepZoomChanged = effectiveConfig.keepZoomPosition != config.keepZoomPosition
        let photoTransitionChanged = config.photoTransition != effectiveConfig.photoTransition
            || config.photoTransitionDebounce != effectiveConfig.photoTransitionDebounce
            || config.photoTransitionResume != effectiveConfig.photoTransitionResume
            || config.photoTransitionDurationMilliseconds != effectiveConfig.photoTransitionDurationMilliseconds
            || config.photoOpticalFlow != effectiveConfig.photoOpticalFlow
            || config.photoFlowRawSmoothingPercent != effectiveConfig.photoFlowRawSmoothingPercent
        let camera = Self.cinematicConfiguration(config)
        let cameraChanged = camera != Self.cinematicConfiguration(effectiveConfig)
        let oldCamera = Self.cinematicConfiguration(effectiveConfig)
        let profileChanged = config.selectedCameraProfile != effectiveConfig.selectedCameraProfile
        let cropChanged = config.cinematicFinalCrop != effectiveConfig.cinematicFinalCrop
            && !changingFolder && config.selectedCameraProfile?.name == effectiveConfig.selectedCameraProfile?.name
        let photoShowDwellChanged = config.photoShowDwellSeconds != effectiveConfig.photoShowDwellSeconds
        let requestedPanAnalysis = requestsSubjectPanAnalysis
        let autoChanged = effectiveConfig.trackballPanAuto != config.trackballPanAuto
        if effectiveConfig.trackballRingZoom != config.trackballRingZoom ||
            effectiveConfig.zoomStopMode != config.zoomStopMode ||
            effectiveConfig.zoomStops != config.zoomStops ||
            effectiveConfig.zoomStopBreakaway != config.zoomStopBreakaway ||
            effectiveConfig.thumbZoomStops != config.thumbZoomStops {
            viewerView.cancelTrackballFrames()
        }
        effectiveConfig = config
        if autoChanged {
            if config.trackballPanAuto { autoPhoto = nil; refreshTrackball() }
            else { suspendTrackball(forget:true) }
        }
        if keepZoomChanged, !changingFolder { session.rebaseManualZoom(keeping: config.keepZoomPosition) }
        updatePlayback()
        viewerView.zoomStopMode = config.zoomStopMode
        viewerView.setLongImageReading(enabled: config.longImageReading, overlap: config.longImageOverlap / 100)
        viewerView.subjectPanEnabled = config.subjectPanDetents
        if photoTransitionChanged { applyPhotoTransition(config) }
        if cameraChanged {
            viewerView.cinematicConfiguration = camera
            folderSlots?.refreshSmartZoom()
        }
        if profileChanged && oldCamera.maximumFitScale == camera.maximumFitScale &&
            oldCamera.emphasis == camera.emphasis && oldCamera.intensity == camera.intensity {
            viewerView.invalidateEventMap()
        }
        if photoShowDwellChanged {
            photoShow.minimumDwell = Double(config.photoShowDwellSeconds)
        }
        updateLongImageStripClearance()
        if modelChanged {
            viewerView.holdSmartZoomView(); subjectsAsked = nil; subjects.keepOnly([])
            viewerView.subjectOverlayView.analysisChanged()
        }
        let smartZoomEffect = session.applyZoomMode(config.smartZoomMode)
        if !viewerView.contextCinemaEnabled && viewerView.cameraPlaying { viewerView.cancelCinematicRoute() }
        if smartZoomEffect != .none { viewerView.holdSmartZoomView() }
        if session.smartZoom.mode == .off && !requestsSubjectPanAnalysis && !montageNeedsAnalysis { subjects.keepOnly([]); subjectsAsked = nil }
        viewerToolbar.updateColour(config)
        applyResampling()
        session.setColor(ColorSettings(config: config), reach: config.cachePreviews)
        session.updateSpreadRules()   // `D`, `⌥D` here or in another window, a reload: the pair follows at once
        // The panel names the filter and the colour (and ` · folder`): at once, not on the next tick.
        if changed { updateInfoPanel() }
        if !startingCamera && (smartZoomEffect == .reframe || modelChanged && session.smartZoom.mode != .off) {
            viewerView.frameSubjectNow()
        } else if cropChanged, !startingCamera, session.smartZoom.mode == .frame {
            if camera.enabled { viewerView.adjustRestingCrop() }
            else { viewerView.frameSubjectNow() }
        }
        if requestsSubjectPanAnalysis && (requestedPanAnalysis != requestsSubjectPanAnalysis || modelChanged) { askSubjects() }
    }

    private func applyPhotoTransition(_ config: Config) {
        let style: PhotoTransitionIntent.Style = switch config.photoTransition {
        case .off: .instant
        case .dissolve: .dissolve
        case .slide: .slide
        case .morph: .morph
        case .dreamy: .dreamy
        case .crossWarp: .crossWarp
        case .opticalFlowSmooth: .opticalFlowSmooth
        case .opticalFlowRaw: .opticalFlowRaw
        }
        let duration = style == .instant ? 0 : config.photoTransitionDurationMilliseconds
        var flow = config.photoOpticalFlow
        if style == .opticalFlowRaw { flow.smoothingPercent = config.photoFlowRawSmoothingPercent }
        viewerView.photoTransitionConfiguration = .init(style: style, durationMS: duration, flow: flow,
            debounceMS: config.photoTransitionDebounce, resumeMS: config.photoTransitionResume)
    }

    static func cinematicConfiguration(_ config: Config) -> CinematicController.Configuration {
        .init(emphasis: config.selectedCameraProfile?.composition.emphasis ?? .narrative,
            enabled: config.cinematicMotion, closeUps: config.cinematicCloseUps, attention: config.cinematicAttention, style: config.cinematicStyle, ending: config.cinematicEnding,
            movementMS: config.cinematicMoveMilliseconds, pauseMS: config.cinematicPauseMilliseconds,
            maximumFitScale: config.cinematicMaxZoom, finalCrop: config.cinematicFinalCrop, intensity: config.cinematicIntensity)
    }

    private var canPreviewCinematicMotion: Bool {
        !isShowingHome && !isTabOverviewVisible && pdfReader == nil && comparisonView == nil
            && viewerView.contextCinemaEnabled && viewerView.canPreviewCinematicRoute
    }

    @objc func previewCinematicMotion(_ sender: Any?) {
        guard canPreviewCinematicMotion else { return }
        pausePhotoShowForInput()
        viewerView.previewCinematicRoute()
    }

    private var photoShowContext: PhotoShowController.Context {
        let position = session.photoShowPosition
        let eligible = position != nil && session.error == nil && !isClosed && !hasCustomViewer
            && !isShowingHome && !isTabOverviewVisible && (registry == nil || playbackVisible && playbackActive)
            && viewerView.canPresentPhotoShow
        return .init(navigation: position?.navigation ?? 0, visit: session.cinematicVisit, eligible: eligible,
                     cameraExpected: session.expectsCinematicArrival || viewerView.isCinematicRouteInProgress)
    }

    private func configurePhotoShow() {
        photoShow.minimumDwell = Double(effectiveConfig.photoShowDwellSeconds)
        photoShow.onAdvance = { [weak self] in
            guard let self, photoShowContext.eligible, let position = session.photoShowPosition else { return .blocked }
            switch viewerView.advancePhotoShow(from: position) {
            case .advanced: return .advanced
            case .end: return .end
            case .blocked: return .blocked
            }
        }
        photoShow.onStartCurrentCamera = { [weak self] visit in
            guard let self, session.cinematicVisit == visit else { return false }
            if viewerView.hasCinematicRoute(for: visit) { viewerView.limitCameraToSlideshow(); return true }
            guard viewerView.cinematicConfiguration.enabled else { return false }
            return viewerView.previewCinematicRoute(slideshow: true)
        }
        photoShow.onRequestPresentation = { [weak self] in self?.viewerView.requestPhotoShowPresentation($0) }
        photoShow.onBecameInactive = { [weak self] in
            guard let self else { return }
            if observesPhotoShowMenus {
                NotificationCenter.default.removeObserver(self, name: NSMenu.willSendActionNotification, object: nil)
                observesPhotoShowMenus = false
            }
            viewerView.cancelPhotoShowPresentation()
            viewerView.cancelCinematicRoute()
            session.cancelPhotoShowTransition()
        }
        viewerView.onPhotoShowPresentation = { [weak self] time, receipt in
            self?.photoShow.presented(time, for: receipt)
        }
        viewerView.onCinematicRouteResolved = { [weak self] visit, outcome in
            guard let self else { return }
            photoShow.cameraResolved(visit, outcome: outcome, transform: session.transform)
            updateStatus()
            updateInfoPanel()
            registry?.contentChanged()
        }
        viewerView.onPhotoShowInput = { [weak self] in self?.pausePhotoShowForInput() }
    }

    private func refreshPhotoShowContext() {
        if photoShow.state == .playing { photoShow.update(photoShowContext) }
    }

    private func pausePhotoShowForInput() {
        if photoShow.state == .playing { photoShow.pause() }
    }

    @objc func playPhotoShow(_ sender: Any?) {
        photoShow.update(photoShowContext)
        photoShow.play()
        guard photoShow.state == .playing, !observesPhotoShowMenus else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(photoShowMenuWillSend(_:)),
            name: NSMenu.willSendActionNotification, object: nil)
        observesPhotoShowMenus = true
    }

    @objc private func photoShowMenuWillSend(_ note: Notification) {
        guard window?.isKeyWindow == true, let action = (note.userInfo?["MenuItem"] as? NSMenuItem)?.action,
              action != #selector(playPhotoShow(_:)), action != #selector(pausePhotoShow(_:)),
              action != #selector(stopPhotoShow(_:)) else { return }
        pausePhotoShowForInput()
    }

    @objc func pausePhotoShow(_ sender: Any?) { photoShow.pause() }
    @objc func stopPhotoShow(_ sender: Any?) { photoShow.stop() }

    #if DEBUG
    func photoShowBenchAdapter() -> PhotoShowBenchAdapter {
        .init(controller: photoShow, play: { [weak self] in self?.playPhotoShow(nil) },
              pause: { [weak self] in self?.pausePhotoShow(nil) }, stop: { [weak self] in self?.stopPhotoShow(nil) })
    }
    #endif

    /// loupe.conf with `folder`'s values on top (folder settings spec §7), the values and the entries `Config.applying`
    /// refused: this window's `effectiveConfig`, and for any other folder the session's zoom rules.
    private func folderConfig(_ folder: URL?) -> (config: Config, values: [String: String], rejected: [String]) {
        let values = ZoomKeys.layered(folder: folder.map { folderSettings.values(for: $0) } ?? [:], tab: tabZoomValues)
        let (base, rejected) = Settings.shared.config.applying(values)
        var config = base
        if !sceneDrafts.isEmpty, let mode = config.selectedCameraProfile, let scene = sceneDrafts[mode.name],
           let index = config.detectorSetup.modes.firstIndex(where: { $0.name == mode.name }) {
            var edited = mode
            scene.apply(to: &edited.chain, options: &edited.composition)
            config.detectorSetup.modes[index] = edited
        }
        if !priorityDrafts.isEmpty, let name = config.selectedCameraProfile?.name, let edits = priorityDrafts[name],
           let index = config.detectorSetup.modes.firstIndex(where: { $0.name == name }) {
            for (key, value) in edits { _ = config.detectorSetup.modes[index].composition.set(key, value) }
        }
        return (config, values, rejected)
    }

    /// `upscale`, `downscale`, `lanczos-antiring`, `pixel-art`: live, the next frame draws with the new filter.
    private func applyResampling() {
        let settings = ResampleSettings(config: effectiveConfig)
        guard settings != appliedResampling else { return }
        appliedResampling = settings
        viewerView.setResampling(settings)
    }

    /// The stand-in over the viewer (`switch-preview`), and the spinner: always over the blank placeholder (nothing
    /// else says a photo is coming), and as `strip-loading-indicator` says while only a thumbnail stands for it.
    private func updateLoadingIndicator() {
        let web = webImageViewer
        let current = session.playlist?.current
        let needsWebPreview = web?.current != nil && web?.current == current
            && (session.entry?.url != current || session.image == nil)
        let standIn: SwitchStandIn? = if needsWebPreview, let current, let picture = web?.preview {
            SwitchStandIn(url: current, picture: picture)
        } else if current.flatMap(PlaybackMedia.candidate) == .video {
            nil
        } else { session.standIn }
        standInView.show(standIn, background: appliedBackground.cgColor)
        updateWebImageActions()
        let thumbnailOnly = session.error == nil && (session.showsThumbnailOnly || standIn?.picture != nil)
        loadingIndicator.isLoading = (standIn != nil && standIn?.picture == nil)
            || (thumbnailOnly && Settings.shared.config.stripLoadingIndicator)
    }

    private func updateWebImageActions() {
        guard !isShowingHome, let current = session.playlist?.current, WebImageLocation.owns(current),
              let viewer = webImageViewer, let container = window?.contentView else {
            webImageActionsView?.isHidden = true
            return
        }
        let actions: WebImageActionsView
        if let webImageActionsView { actions = webImageActionsView }
        else {
            actions = WebImageActionsView(target: self, openSource: #selector(openWebImageSource(_:)),
                                          save: #selector(saveWebImage(_:)))
            webImageActionsView = actions
            container.addSubview(actions, positioned: .above, relativeTo: standInView)
            NSLayoutConstraint.activate([
                actions.centerXAnchor.constraint(equalTo: viewerView.centerXAnchor),
                actions.leadingAnchor.constraint(greaterThanOrEqualTo: viewerView.leadingAnchor, constant: 12),
                actions.trailingAnchor.constraint(lessThanOrEqualTo: viewerView.trailingAnchor, constant: -12),
                actions.widthAnchor.constraint(lessThanOrEqualToConstant: 480),
                actions.bottomAnchor.constraint(equalTo: strip.view.topAnchor, constant: -52),
            ])
        }
        actions.show(error: session.entry?.url == current ? session.error : nil,
                     canOpenSource: viewer.result?.sourceURL != nil, canSave: currentWebImageCanSave)
    }

    /// The pixel size of the screen the window is on (the main screen before it is placed): previews are sized
    /// for the screen, not the window, so a resize or full screen keeps them valid.
    private func updateScreenSize() {
        guard let screen = window?.screen ?? NSScreen.main else { return }
        let k = screen.backingScaleFactor
        session.screenSize = PixelSize(width: Int((screen.frame.width * k).rounded()),
                                       height: Int((screen.frame.height * k).rounded()))
    }

    private var trackpadStatusOverride: Bool?

    private func toggleTrackpadStatus() {
        let show = statsBar.isHidden
        trackpadStatusOverride = show
        if isFullScreen { fullScreenStatus = show } else { statsMode = show ? .compact : .hidden }
        if show { statsBar.reveal() }
        applyStatsLayout()
    }

    /// `I` and View › Image Status: windowed hidden ↔ compact, fullscreen hidden ↔ shown.
    private func toggleStats() {
        trackpadStatusOverride = nil
        if preferredToolbarVisibility.pinned {
            toolbarPinnedOverride = false
            if isFullScreen { fullScreenStatus = true } else { statsMode = .compact }
            applyFullScreenToolbar()
            statsBar.reveal()
            applyStatsLayout()
            return
        }
        if isFullScreen {
            fullScreenStatus.toggle()
        } else {
            statsMode = statsMode.next
        }
        statsBar.reveal()
        applyStatsLayout()
    }

    func applyFullScreenTabs(_ mode: FullScreenTabs) {
        guard appliedFullScreenTabs != mode else { return }
        appliedFullScreenTabs = mode
        missionSessions?.viewerToolbarPin = nil
        toolbarPinnedOverride = nil
        applyFullScreenToolbar()
    }

    func toggleToolbarPin() {
        toolbarPinnedOverride = !viewerToolbarPinned
        if isFullScreen { fullScreenToolbar = true }
        else { windowToolbar = true }
        applyFullScreenToolbar()
        applyStatsLayout()
    }

    @objc func toggleViewerToolbar(_ sender: Any?) {
        setViewerToolbar(!toolbarWanted)
    }

    private func setViewerToolbar(_ enabled: Bool, pinInFullScreen: Bool = false) {
        toolbarPinnedOverride = pinInFullScreen && isFullScreen ? enabled : nil
        if isFullScreen { fullScreenToolbar = enabled } else { windowToolbar = enabled }
        applyFullScreenToolbar()
        applyStatsLayout()
    }

    private func setFullScreen(_ on: Bool) {
        if on, !isFullScreen { fullScreenToolbarPin = windowedToolbarPin }
        if let window { windowedToolbarReveal.setEnabled(false, for: window) }
        isFullScreen = on
        windowTabs.strip?.maximumResizeFrameRate = on ? 60 : nil
        isExitingFullScreen = false
        if on { fullScreenToolbarOverride = nil }   // `fullscreen-toolbar` decides at each entry
        if on {
            applyFullScreenToolbar()
        } else {
            windowToolbarController.resetFullScreenAutohiding()
            if let window { windowToolbarController.setFullScreenTabBarAutohiding(false, in: window) }
            if !isShowingHome {
                windowToolbarController.toolbar.isVisible = !hasCustomViewer && toolbarWanted
            }
            toolbarWasWanted = toolbarWanted
        }
        applyStatsLayout()
        strip.setFullScreen(on)
    }

    /// F (or the key input.conf gives full screen) while the viewer does not have the keys: on Home's grid and sidebar,
    /// or with nothing focused (`KeyMap.windowLookup`). A text field (Home's filter, a rename, a selected info panel
    /// value) and Stash's page keep every key, so F types there; the viewer takes its own keys (`ViewerView`).
    private func windowKey(_ event: NSEvent) -> Bool {
        guard let window, window.isKeyWindow else { return false }
        if let pdfReader, event.keyCode == 53, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            if !event.isARepeat {
                if returnsTo == nil { window.performClose(nil) } else { goBack(pdfReader) }
            }
            return true
        }
        if isShowingComparison, event.keyCode == 53,
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            if !event.isARepeat { window.performClose(nil) }
            return true
        }
        if let closedWith = keyThatClosedCheatSheet {
            if event.isARepeat, event.keyCode == closedWith { return true }
            if !event.isARepeat { keyThatClosedCheatSheet = nil }
        }
        if cheatSheet.isOpen {
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if flags.isEmpty {
                switch event.keyCode {
                case 53:
                    if !event.isARepeat {
                        keyThatClosedCheatSheet = event.keyCode
                        setCheatSheet(open: false)
                    }
                    return true
                case 116, 121:
                    cheatSheet.scrollPage(down: event.keyCode == 121)
                    return true
                default: break
                }
            }
            if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "f" {
                cheatSheet.focusSearch()
                return true
            }
            return false
        }
        if let pilot = folderPresentation, pilot.running {
            if !pilot.ownsInput, event.keyCode == 44, !(window.firstResponder is NSTextInputClient),
               event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
                pilot.focusSearch(event.modifierFlags.contains(.shift))
                return true
            }
        } else if isShowingHome, homeView?.handleSidebarSearchKey(event) == true { return true }
        if folderSlots?.key(event) == true { return true }
        if !isShowingHome, let playback = embeddedPlayback, playback.isViewLoaded, !playback.view.isHidden,
           event.keyCode == 123 || event.keyCode == 124 {
            let modifiers = event.modifierFlags.intersection([.shift, .option, .command, .control])
            if modifiers == [.option, .shift], playback.hasRemotePicture {
                playback.step(event.keyCode == 123 ? -1 : 1)
                return true
            }
            if viewerView.handleKey(event) { return true }
        }
        let responder = window.firstResponder
        guard (responder !== viewerView || isShowingHome), !(responder is NSTextInputClient) else { return false }
        // A name being typed in the grid ("Sofa") takes its F: full screen only as a first letter.
        if let browser = homeView?.browser, responder === browser, browser.isTypingName(at: event.timestamp) { return false }
        guard let shortcut = windowShortcut(event, inGrid: isShowingHome && responder === homeView?.browser) else { return false }
        shortcut()
        return true
    }

    // The native grid uses the same window bindings before starting a name search.
    // Its type-select buffer decides whether an idle shortcut or another letter wins.
    func windowShortcut(_ event: NSEvent, inGrid: Bool) -> (() -> Void)? {
        guard let window, window.isKeyWindow, window.attachedSheet == nil else { return nil }
        let flags = event.modifierFlags
        guard flags.isDisjoint(with: [.command, .control]) else { return nil }
        var modifiers: KeyModifiers = []
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.option) { modifiers.insert(.option) }
        let key = KeyboardLayout.characters(for: event)?.lowercased()
        // The filmstrip owns T in the viewer. In the grid, honor custom bindings and ongoing type select.
        if inGrid, modifiers.isEmpty, key == "t",
           Settings.shared.inputMap.keys.action(keyCode: event.keyCode, character: key,
                                               modifiers: modifiers, isRepeat: false) == .toggleStrip {
            if event.isARepeat { return {} }
            return { [weak self] in self?.missionOverview() }
        }
        switch Settings.shared.inputMap.keys.windowLookup(keyCode: event.keyCode, character: key, modifiers: modifiers,
                                                          isRepeat: event.isARepeat) {
        case .action(.action(.toggleFullScreen)): return { [weak window] in window?.toggleFullScreen(nil) }
        case .action(.action(.showTabOverview)): return { [weak self] in self?.missionOverview() }
        case .ignoredRepeat: return {} // A held one-shot shortcut stays consumed.
        case .action, .unbound: return nil
        }
    }

    // A single AppKit multi-click sequence can span two presentation owners.
    // Re-hit-test the third and subsequent presses instead of letting the grid
    // that handled the first pair retain the rest of the mouse sequence.
    private weak var clickRecipient: NSView?

    private func continuePhotoClicks(_ event: NSEvent) -> Bool {
        switch event.type {
        case .leftMouseDown:
            clickRecipient = nil
            guard event.clickCount >= 3, NeighborOverview.enabled, !hasCustomViewer,
                  !isTabOverviewVisible, !viewerView.neighbors.isActive,
                  let window, window.attachedSheet == nil, let root = window.contentView,
                  let hit = root.hitTest(root.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow),
                  let host = directFolder else { return false }
            if isShowingHome {
                guard hit === host.page.native55?.inputView67 else { return false }
            } else {
                guard hit === viewerView else { return false }
            }
            clickRecipient = hit
            hit.mouseDown(with: event)
        case .leftMouseDragged, .leftMouseUp:
            guard let recipient = clickRecipient else { return false }
            if event.type == .leftMouseUp { clickRecipient = nil }
            guard recipient.window === window, !recipient.isHiddenOrHasHiddenAncestor else { return true }
            if event.type == .leftMouseDragged { recipient.mouseDragged(with: event) }
            else { recipient.mouseUp(with: event) }
        default: return false
        }
        return true
    }

    private func windowPlaybackInput(_ event: NSEvent) -> Bool {
        guard let playback = embeddedPlayback, !cheatSheet.isOpen else { return false }
        switch event.type {
        case .flagsChanged:
            guard !(window?.firstResponder is NSTextInputClient) else {
                playback.cancelInputChord()
                return false
            }
            playback.playbackModifiers(event)
        case .keyDown:
            if event.keyCode != 53, let responder = window?.firstResponder as? NSView,
               responder !== viewerView, playback.isViewLoaded,
               responder is NSControl || (responder !== playback.view && !responder.isDescendant(of: playback.view)) {
                playback.cancelInputChord()
                return false
            }
            return playback.playbackKey(event)
        case .scrollWheel:
            // A tagged ring over the poster or transport still belongs to
            // playlist navigation. Leave modified scrubbing to the player.
            if trackballVideo, ball.isActive || !effectiveConfig.trackballRingZoom, canReceiveTrackball,
               event.modifierFlags.isDisjoint(with: [.control, .option, .command, .shift]),
               let direction = TrackballZoom.ringDirection(event) {
                playback.cancelRightClick()
                trackballInput(ring: true, direction: direction, at: event.timestamp, complete: TrackballZoom.completesStep(event))
                return true
            }
            return playback.playbackScroll(event, viewer: viewerView)
        case .rightMouseDragged:
            playback.moveRightClick(event)
            return playback.isRightWheelScrubbing
        case .rightMouseUp:
            playback.endRightClick(event, viewer: viewerView)
        case .leftMouseDown where playback.isPictureDoubleClick(event):
            playback.cancelRightClick()
            playback.cancelInputChord()
            browseFolder(nil)
            return true
        case .rightMouseDown:
            playback.beginRightClick(event, viewer: viewerView)
        case .leftMouseDown, .otherMouseDown:
            playback.cancelRightClick()
            playback.cancelInputChord()
        default:
            break
        }
        return false
    }

    /// `?`: opens or closes the cheat sheet.
    func toggleCheatSheet() {
        pausePhotoShowForInput()
        setCheatSheet(open: !cheatSheet.isOpen)
    }

    /// While the sheet is open a strip on screen stays, and the viewer's cursor is re-chosen on both edges (the sheet
    /// shows the arrow; the viewer's remembered hand would otherwise not be set again).
    private func setCheatSheet(open: Bool) {
        guard open != cheatSheet.isOpen else { return }
        embeddedPlayback?.cancelRightClick()
        if open {
            cheatSheet.show(.bindings(inputMap: Settings.shared.inputMap))
        } else {
            cheatSheet.hide()
        }
        DebugLog.log(open ? "cheat sheet open" : "cheat sheet closed")
        refreshTrackball()
        strip.staysShown = open
        viewerView.overlayDidChange()
    }

    /// View › Thumbnail Strip: the same pin as `T`.
    @objc func toggleThumbnailStrip(_ sender: Any?) {
        pausePhotoShowForInput()
        strip.togglePin()
    }

    /// View › Strip Beside the Photo: the same as `⇧T`.
    @objc func toggleStripPlacement(_ sender: Any?) {
        pausePhotoShowForInput()
        strip.togglePlacement()
    }

    /// View › Image Status: the same as `I`.
    @objc func toggleStatsBar(_ sender: Any?) { toggleStats() }

    /// View › Two Pages: the same as `D`.
    @objc func toggleTwoPages(_ sender: Any?) {
        pausePhotoShowForInput()
        if let pdfReader { pdfReader.perform(.toggleSpread) }
        else { spreadKey(.toggleSpread) }
    }

    /// View › Shift Pages: the same as `⌥D`.
    @objc func toggleShiftPages(_ sender: Any?) {
        if let pdfReader { pdfReader.perform(.shiftSpread) }
        else { spreadKey(.shiftSpread) }
    }

    /// View › Right to Left: the folder's `spread-direction` the other way round (the folder's own value, as `D` writes
    /// `spread`). The session follows through `.folderSettingsChanged`, as for `D`.
    @objc func toggleRightToLeft(_ sender: Any?) {
        if let pdfReader {
            pdfReader.cancelMotion()
            pdfReader.toggleRTL()
            return
        }
        guard let folder else { return }
        let value = SpreadKeys.toggledDirection(effectiveConfig)
        folderSettings.set(SpreadKeys.directionKey, value, for: folder)
        toast.show(SpreadKeys.toast(rightToLeft: value == "rtl"))
    }

    /// View › Landscape Pages Alone: the folder's `spread-landscape` the other way round, as Right to Left.
    @objc func toggleLandscapeAlone(_ sender: Any?) {
        guard let folder else { return }
        let value = SpreadKeys.toggledLandscape(effectiveConfig)
        folderSettings.set(SpreadKeys.landscapeKey, value, for: folder)
        toast.show(SpreadKeys.toast(landscapeAlone: value == "alone"))
    }

    /// A viewer-key menu item (`NSMenuItem.viewerKey`) while the viewer is not the first responder (a value selected in
    /// the info panel): the viewer does it all the same.
    @objc func performKeyAction(_ sender: NSMenuItem) {
        if let pdfReader {
            if let name = sender.representedObject as? String, let action = KeyAction(rawValue: name) {
                pdfReader.perform(action)
            }
            return
        }
        if let comparisonView, let preset = PhotoComparison.ZoomPreset(menuItem: sender) {
            comparisonView.applyZoomPreset(preset)
            return
        }
        viewerView.performKeyAction(sender)
    }

    private var canNavigateUnseen: Bool {
        guard !isShowingHome, !isTabOverviewVisible, !hasCustomViewer, let current = session.playlist?.current else {
            return false
        }
        return !WebImageLocation.owns(current)
    }

    private var canUseSubjectPanMenu: Bool {
        !isShowingHome && !isTabOverviewVisible && !hasCustomViewer && !(window?.firstResponder is NSTextView)
    }

    @objc func centerPanSubject(_ sender: NSMenuItem) {
        guard canUseSubjectPanMenu else { return }
        viewerView.centerSubjectPan(forward: sender.tag > 0)
    }

    private static let finePanDirections: [CGVector] = [.init(dx: -1, dy: 0), .init(dx: 1, dy: 0),
                                                       .init(dx: 0, dy: -1), .init(dx: 0, dy: 1)]

    @objc func panSubjectOnePoint(_ sender: NSMenuItem) {
        guard canUseSubjectPanMenu, Self.finePanDirections.indices.contains(sender.tag) else { return }
        let step = Self.finePanDirections[sender.tag]
        viewerView.panSubjectFine(dx: step.dx, dy: step.dy)
    }

    @objc func performPhotoNavigation(_ sender: NSMenuItem) {
        guard isPhotoNavigationAvailable(sender) else { return }
        pausePhotoShowForInput()
        viewerView.performKeyAction(sender)
    }

    private func isPhotoNavigationAvailable(_ item: NSMenuItem) -> Bool {
        guard let name = item.representedObject as? String, let action = KeyAction(rawValue: name) else { return false }
        switch action {
        case .nextUnseen, .previousUnseen, .firstUnseen: return canNavigateUnseen
        case .nextReadingScreen, .previousReadingScreen, .skipReadingFile, .skipReadingFileBack:
            return viewerView.canStepLongImage
        default: return false
        }
    }

    func comparisonZoomMenuTitle(_ preset: PhotoComparison.ZoomPreset) -> String? {
        comparisonView?.zoomMenuTitle(preset)
    }

    /// Scaling › Reset Folder Scaling: drops this folder's own filter entries (the ancestors' stay, and the
    /// folder inherits them again). The toast is for `S` / `A`; a menu action needs none.
    @objc func resetFolderScaling(_ sender: Any?) {
        guard let folder else { return }
        folderSettings.clear(Config.scalingFolderKeys, for: folder)
    }

    /// The Scaling menu's `this folder: <value>`: `key`'s value in loupe.conf's spelling when this window gets it from a
    /// folder's record (its own or an ancestor's), nil when it comes from loupe.conf.
    func folderValueText(forKey key: String) -> String? {
        folderValues[key] != nil ? effectiveConfig.text(forKey: key) : nil
    }

    /// Colour › Reset Folder Colour: drops this folder's own colour entries (the ancestors' stay), like Reset Folder
    /// Scaling.
    @objc func resetFolderColour(_ sender: Any?) {
        guard let folder else { return }
        folderSettings.clear(Config.colorFolderKeys, for: folder)
        toast.show(ColourKeys.folderReset)
        refreshColourLine()
    }

    /// Colour › Method: the folder's `auto-color-method` (a radio on `AutoColorMethod.rawValue`).
    @objc func pickColourMethod(_ sender: NSMenuItem) {
        guard let folder, let name = sender.representedObject as? String, let method = AutoColorMethod(rawValue: name) else { return }
        folderSettings.set("auto-color-method", method.rawValue, for: folder)
        toast.show(ColourKeys.toast(method: method))
        refreshColourLine()
    }

    /// What the window draws with, for the Colour menu's checkmarks (the main window's, as `folderValueText`); the Zoom
    /// menu's Keep Zoom and Position reads `effectiveConfig` the same way.
    var colourConfig: Config { effectiveConfig }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if let host = directFolder, isShowingHome {
            switch item.action {
            case #selector(copy(_:)): return routesGridEditing && host.commands.canPerform(.copy)
            case #selector(paste(_:)): return routesGridEditing && host.commands.canPerform(.paste)
            case #selector(moveFileViewItemsHere(_:)): return routesGridEditing && host.commands.canPerform(.moveHere)
            case #selector(trashFileViewItems(_:)): return routesGridEditing && host.commands.canPerform(.trash)
            default: break
            }
        }
        switch item.action {
        case #selector(selectGridFiles(_:)): return routesGridEditing
        case #selector(copy(_:)):
            return focusedFileViewBrowser.map { !FileViewCommands.files($0.selectedEntries).isEmpty } ?? false
        case #selector(paste(_:)), #selector(moveFileViewItemsHere(_:)):
            return focusedFileViewBrowser.flatMap { FileViewCommands.destination(in: $0.location) } != nil
                && FileViewCommands.hasClipboardFiles
        case #selector(trashFileViewItems(_:)):
            return focusedFileViewBrowser?.selectedEntries.contains(where: \.canTrash) == true
        case #selector(batchUpscaleFileViewItems(_:)):
            return !batchSelection.isEmpty
        case #selector(cancelBatchUpscale(_:)):
            return ViewerUpscale.batchIsRunning
        case #selector(compareSelectedPhotos(_:)): return comparisonSelection != nil
        case #selector(selectForComparison(_:)): return comparisonPhoto != nil && registry != nil
        case #selector(compareWithSelectedPhoto(_:)):
            let choices = comparisonChoices
            item.title = choices.first.map { "Compare with “\($0)”" } ?? "Compare with Selected Photo"
            return choices.canCompare
        case #selector(centerPanSubject(_:)):
            return canUseSubjectPanMenu && viewerView.canCenterSubjectPan(forward: item.tag > 0)
        case #selector(panSubjectOnePoint(_:)):
            guard canUseSubjectPanMenu, Self.finePanDirections.indices.contains(item.tag) else { return false }
            let step = Self.finePanDirections[item.tag]
            return viewerView.canPanSubjectFine(dx: step.dx, dy: step.dy)
        case #selector(performPhotoNavigation(_:)): return isPhotoNavigationAvailable(item)
        case #selector(inspectDirector(_:)): return (viewerView.contextSettings.mode == 0 ? singleCaption : viewerView.contextReport?.caption) != nil
        case #selector(moreLikeThis(_:)): return canMarkExample
        case #selector(previewCinematicMotion(_:)): return canPreviewCinematicMotion
        case #selector(playPhotoShow(_:)): return photoShow.state != .playing && photoShowContext.eligible
        case #selector(pausePhotoShow(_:)): return photoShow.state == .playing
        case #selector(stopPhotoShow(_:)): return photoShow.state != .stopped
        case #selector(performKeyAction(_:)):
            if pdfReader != nil {
                guard let name = item.representedObject as? String, let action = KeyAction(rawValue: name) else { return false }
                return PDFReaderView.actions.contains(action)
            }
            guard PhotoComparison.ZoomPreset(menuItem: item) != nil else { return true }
            return comparisonView?.canZoomActivePhoto ?? true
        case #selector(undoFramingFeedback(_:)): return framingLearning?.canUndoFeedback == true
        case #selector(saveDetailCrop(_:)), #selector(saveOverviewCrop(_:)),
             #selector(saveDetailCropAndNext(_:)), #selector(saveOverviewCropAndNext(_:)), #selector(saveFramingReference(_:)):
            return !isShowingHome && session.image != nil && session.currentPages?.second == nil
        case #selector(toggleLeftSlot(_:)), #selector(toggleRightSlot(_:)), #selector(toggleBottomSlot(_:)):
            return !isShowingHome && session.playlist?.current.isFileURL == true
        case #selector(chooseCardStyle(_:)):
            let style = currentFolderStyle
            item.state = CardStyle.allCases.indices.contains(item.tag)
                && style == CardStyle.allCases[item.tag] ? .on : .off
            return style != nil
        case #selector(showThumbsProgress(_:)):
            return canShowThumbsProgress
        case #selector(largerCards(_:)), #selector(smallerCards(_:)), #selector(defaultCardSize(_:)):
            return isShowingHome && !isShowingStash
        case #selector(toggleHomeSidebar(_:)):
            item.title = homeView?.isSidebarVisible == false ? "Show Sidebar" : "Hide Sidebar"
            return isShowingHome
        case #selector(toggleHomePathBar(_:)):
            item.title = homeView?.browser.showsPathBar == false ? "Show Path Bar" : "Hide Path Bar"
            return isShowingHome
        case #selector(goBack(_:)):
            item.title = backTarget.map { "Back to \(Self.tabTitle($0))" } ?? "Back"
            return canGoBack
        case #selector(saveWebImage(_:)):
            return currentWebImageCanSave
        case #selector(openWebImageSource(_:)):
            return !isShowingHome && webImageViewer?.result?.sourceURL != nil
        case #selector(retryWebImageResults(_:)):
            return !isShowingHome && webImageViewer?.search.error != nil
        case #selector(toggleThumbnailStrip(_:)):
            item.state = strip.isPinned ? .on : .off
            return strip.canTogglePin
        case #selector(toggleStripPlacement(_:)):
            item.state = Settings.shared.config.stripWindow == .beside && !isFullScreen ? .on : .off
        case #selector(toggleStatsBar(_:)):
            item.state = !isShowingHome && !statsBar.isHidden ? .on : .off
        case #selector(toggleViewerToolbar(_:)):
            item.state = toolbarWanted ? .on : .off
            return !isShowingHome
        case #selector(toggleTwoPages(_:)):
            if let pdfReader { item.state = pdfReader.twoPages ? .on : .off; return true }
            item.state = effectiveConfig.spread ? .on : .off
            return folder != nil
        case #selector(toggleShiftPages(_:)):
            if let pdfReader { item.state = pdfReader.canvas.displaysAsBook ? .on : .off; return pdfReader.twoPages }
            item.state = effectiveConfig.spreadShift ? .on : .off
            return folder != nil
        case #selector(toggleRightToLeft(_:)):
            if let pdfReader { item.state = pdfReader.canvas.displaysRTL ? .on : .off; return pdfReader.twoPages }
            item.state = effectiveConfig.spreadRightToLeft ? .on : .off
            return folder != nil
        case #selector(toggleLandscapeAlone(_:)):
            item.state = effectiveConfig.spreadLandscapeAlone ? .on : .off
            return folder != nil
        case #selector(toggleSubjects(_:)):
            item.state = viewerView.subjectOverlayView.isOn ? .on : .off
        case #selector(chooseDetectorMode(_:)):
            return folder != nil && !isShowingHome && effectiveConfig.detectorSetup.detects
        case #selector(turnDetectorOff(_:)):
            return folder != nil && ZoomRules(config: effectiveConfig).detector != nil
        case #selector(toggleInfoPanel(_:)):
            item.title = (isShowingHome ? homeView?.isInspectorVisible == true : infoPanel.isVisible) ? "Hide Info" : "Show Info"
        case #selector(pickColourMethod(_:)):
            item.state = (item.representedObject as? String) == effectiveConfig.autoColorMethod.rawValue ? .on : .off
            return folder != nil
        case #selector(resetFolderColour(_:)):
            guard let folder else { return false }
            return ScalingKeys.canReset(own: folderSettings.ownValues(for: folder), keys: Config.colorFolderKeys)
        case #selector(resetFolderScaling(_:)):
            guard let folder else { return false }
            return ScalingKeys.canReset(own: folderSettings.ownValues(for: folder), keys: Config.scalingFolderKeys)
        default: break
        }
        return true
    }

    /// The viewer ends at the strip's top while the strip is a bar of its own, at the window's bottom otherwise.
    private func layoutFolderSlots() {
        guard let container = window?.contentView else { return }
        folderSlots?.setActive(!isShowingHome && session.playlist?.current.isFileURL == true && window?.isMiniaturized == false && window?.occlusionState.contains(.visible) == true)
        let top = statsBar.isHidden ? viewerView.frame.maxY : min(viewerView.frame.maxY, statsBar.frame.minY)
        let stripHeight = !autoPanHidesPanels && (strip.isShown || strip.reservesSpace) ? strip.bandHeight : 0
        folderSlots?.layout(in: container.bounds, top: max(0, container.bounds.maxY - top),
                            bottom: stripHeight + playbackStripLayout.height)
    }
    /// The scope is determined by the frontmost surface at invocation.
    private var slotPluginScope: SlotPluginScope? {
        if isShowingHome, let host = directFolder {
            return LoupeHomeSource.isLocalFileView(host.location) && host.target.selectedEntry?.url.isFileURL == true
                ? .fileView : nil
        }
        if let browserView {
            return LoupeHomeSource.isLocalFileView(browserView.location) && browserView.selectedEntry?.url.isFileURL == true
                ? .fileView : nil
        }
        return !isShowingHome && session.image != nil && session.entry?.url.isFileURL == true ? .viewer : nil
    }

    func slotPluginActions() -> [(id: String, label: String)] {
        guard let scope = slotPluginScope else { return [] }
        return folderSlots?.pluginActions(for: scope) ?? []
    }

    func invokeSlotPluginAction(_ id: String) {
        guard let scope = slotPluginScope else { return }
        let items: [SlotPluginItem]
        switch scope {
        case .viewer:
            guard let url = session.entry?.url else { return }
            items = [SlotPluginItem(url: url, name: ArchivePath.shortName(url), kind: "file")]
        case .fileView:
            guard let selection = directFolder?.target.selectedEntries ?? browserView?.selectedEntries, !selection.isEmpty else { return }
            guard selection.allSatisfy({ $0.url.isFileURL && $0.kind != .collection }) else {
                toast.show("Select only files, folders or archives")
                return
            }
            items = selection.map { SlotPluginItem(url: $0.url, name: $0.name, kind: String(describing: $0.kind)) }
        }
        folderSlots?.invokePluginAction(id, scope: scope, items: items)
    }

    @objc func toggleLeftSlot(_ sender: Any?) { folderSlots?.toggle(.left) }
    @objc func toggleRightSlot(_ sender: Any?) { folderSlots?.toggle(.right) }
    @objc func toggleBottomSlot(_ sender: Any?) { folderSlots?.toggle(.bottom) }

    private var canReservePinnedStripSpace: Bool {
        !autoPanHidesPanels && strip.isPinned && !strip.reservesSpace && !fileHistoryCoveredByHome && embeddedPlayback?.hasRemotePicture != true
    }

    private var pendingPinnedStripInset: CGFloat {
        guard canReservePinnedStripSpace, !viewerAboveStrip.isActive else { return 0 }
        return max(0, strip.bandHeight - slotInsets.bottom)
    }

    private func longImageNeedsStripSpace() -> Bool {
        guard canReservePinnedStripSpace else { return false }
        // Keep the drawable of the visible photo until its replacement arrives. AppKit can otherwise
        // coalesce removal and re-addition of the constraint, leaving a pending opening with no resize.
        if readingAvoidsPinnedStrip, session.isLongImageReadingEnabled, session.image != nil,
           let current = session.playlist?.current, session.entry?.url != current {
            return true
        }
        return viewerView.longImageReadingUsesStripClearance(additionalBottomInset: pendingPinnedStripInset)
    }

    private func updateLongImageStripClearance() {
        guard longImageNeedsStripSpace() != readingAvoidsPinnedStrip else { return }
        applyStripLayout()
    }

    private func applyStripLayout() {
        readingAvoidsPinnedStrip = longImageNeedsStripSpace()
        let reservesSpace = !autoPanHidesPanels && (strip.reservesSpace || readingAvoidsPinnedStrip)
        let clearance = playbackStripLayout.stripClearance(reservesSpace: reservesSpace, bottomInset: slotInsets.bottom)
        stripAtBottom.constant = -clearance
        strip.setPlaybackClearance(clearance)
        viewerAtBottom.constant = slotInsets.bottom
        viewerAboveStrip.constant = max(0, slotInsets.bottom - strip.bandHeight)

        // Deactivate first: both bottom constraints are required and must never be active together.
        if reservesSpace {
            viewerAtBottom.isActive = false
            viewerAboveStrip.isActive = true
        } else {
            viewerAboveStrip.isActive = false
            viewerAtBottom.isActive = true
        }
    }

    /// The viewer's toolbar follows `⌥⌘T`. Left alone while it is wanted: the system slides it in and out with the menu
    /// bar in full screen, and setting it visible again pins it on screen. Only the viewer's own toolbar is touched, and
    /// only while it is the window's: Home's stays enabled, and `hideHome` puts the viewer's back as it was left.
    private func applyToolbarVisibility() {
        guard !isClosed, !isShowingHome, !hasCustomViewer, let window else { return }
        let visibility = toolbarVisibility
        if isFullScreen {
            if visibility.wanted != toolbarWasWanted {
                toolbarWasWanted = visibility.wanted
                applyFullScreenToolbar()
            }
            return
        }
        windowedToolbarReveal.setEnabled(visibility.revealsInWindow, for: window)
        if !visibility.revealsInWindow {
            toolbarWasWanted = visibility.wanted
            if windowToolbarController.toolbar.isVisible != visibility.wanted {
                windowToolbarController.toolbar.isVisible = visibility.wanted
            }
        }
    }

    /// Tab geometry can change without a fullscreen transition. AppKit forbids
    /// changing toolbar hierarchy during layout, so coalesce into one deferred
    /// reconciliation. Closing/exiting before it runs makes it a no-op.
    private func scheduleToolbarLayoutReconciliation() {
        guard isFullScreen, !isClosed, !toolbarLayoutReconcileScheduled, window != nil else { return }
        toolbarLayoutReconcileScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.toolbarLayoutReconcileScheduled = false
            guard self.isFullScreen, !self.isClosed, self.window != nil else { return }
            let pinned = self.viewerToolbarPinned
            if self.lastLayoutToolbarPinned != pinned {
                self.lastLayoutToolbarPinned = pinned
                self.applyStatsLayout()
            }
            self.applyFullScreenToolbar()
        }
    }

    private func applyFullScreenToolbar() {
        guard !isClosed, isFullScreen, let window, window.toolbar != nil else { return }
        if let group = window.tabGroup, group.selectedWindow !== window { return }
        // willEnterFullScreen arrives before the native host is ready.
        // didEnter passes hostReady=true to reconcile pinning once more.
        let hostReady = !isEnteringFullScreen && window.styleMask.contains(.fullScreen)
        if isShowingHome {
            let pinned = directFolder?.fileToolbar != nil
            windowToolbarController.reconcileFullScreenToolbar(visible: pinned, autoHide: !pinned, hostReady: hostReady, in: window)
            return
        }
        let surface: ViewerToolbarVisibility.Surface = hasCustomViewer ? .comparison : .viewer
        guard case .apply(let enabled, let autoHide) = ViewerToolbarVisibility.fullScreenDecision(
            for: surface, selected: true, visibility: toolbarVisibility
        ) else { return }
        windowToolbarController.reconcileFullScreenToolbar(visible: enabled, autoHide: autoHide, hostReady: hostReady, in: window)
    }

    /// The stats bar (`I`) floats over the picture and reserves no room, always at the top: windowed under the toolbar, in
    /// full screen at the window's top edge (the system's toolbar slides over it there). The picture always fills what is
    /// left of the toolbar.
    private func applyStatsLayout() {
        // The native toolbar may still be visible until applyToolbarVisibility below.
        let toolbarVisible = autoPanHidesPanels ? false : window?.toolbar?.isVisible
        let visible = trackpadStatusOverride ?? preferredToolbarVisibility.showsStatus(
            requested: isFullScreen ? fullScreenStatus : statsMode != .hidden,
            toolbarVisible: isFullScreen ? nil : toolbarVisible,
            toolbarArriving: isExitingFullScreen && windowedToolbarWanted,
            allowsTogether: Settings.shared.config.statsBarWithToolbar)
        statsBar.isHidden = !visible
        guard !isClosed else { return }
        applyToolbarVisibility()
        infoPanel.place()   // away from the bar
        // Deactivate first: the alternatives of one edge are all required and must never be active together.
        if visible {
            warningsAtTop.isActive = false
            warningsBelowBar.isActive = true
        } else {
            warningsBelowBar.isActive = false
            warningsAtTop.isActive = true
        }
        statsAtTop.isActive = visible
        applyToastRows()
        viewerAtTop.isActive = false
        viewerAtScreenTop.isActive = false
        pillsAtTop.isActive = false
        pillsAtScreenTop.isActive = false
        (isFullScreen ? viewerAtScreenTop : viewerAtTop).isActive = true
        (isFullScreen ? pillsAtScreenTop : pillsAtTop).isActive = true
        window?.contentView?.needsLayout = true   // Slot headers follow status visibility even without a resize.
    }

    // MARK: Info panel (M4a spec §3, InfoPanelKit)

    /// The panel's controller: under the strip (magnified strip cells draw over it), kept to the viewer's area
    /// (`infoPanelArea`), off screen without sections (no photo), its mouse buttons and wheel the viewer's bindings, and
    /// a key typed in a selected value the viewer's or the menus' (`PanelKeyRoute`).
    private func makeInfoPanel(in container: NSView) {
        let panel = InfoPanelController(host: container, below: strip.view, keyPrefix: "infoPanel",
                                        defaultOrder: ["File", "Capture", "Display", "Diagnostics"],
                                        defaultPlacement: .standard,
                                        area: { [weak self, weak container] in
                                            guard let self, let container else { return .zero }
                                            return self.infoPanelArea(in: container)
                                        })
        panel.hidesWhenEmpty = true
        panel.isAvailable = true
        panel.middleTruncated = ["Folder"]
        panel.wheel = { MouseButtons.shared.wheel($0) }
        panel.otherMouse = { event in
            switch event.type {
            case .otherMouseDown: MouseButtons.shared.otherMouseDown(event)
            case .otherMouseDragged: MouseButtons.shared.moved(event)
            case .otherMouseUp: MouseButtons.shared.otherMouseUp(event)
            default: break
            }
        }
        panel.plainKey = { [weak self] event in
            guard let self else { return }
            self.window?.makeFirstResponder(self.viewerView)
            let flags = event.modifierFlags
            switch PanelKeyRoute.route(command: flags.contains(.command), control: flags.contains(.control)) {
            case .menu: _ = NSApp.mainMenu?.performKeyEquivalent(with: event)
            case .viewer: self.viewerView.keyDown(with: event)
            }
        }
        // The panel may have come up under the cursor, or gone from under it.
        panel.onShownChange = { [weak self] _ in self?.viewerView.overlayDidChange() }
        infoPanel = panel
        updateInfoPanelFontSize()
    }

    private func updateInfoPanelFontSize() {
        let size = CGFloat(Settings.shared.config.infoPanelFontSize)
        if infoPanel.fontSize != size { infoPanel.fontSize = size }
    }

    /// View › Show Info / Hide Info (`⌘I`): the panel opens or closes in every window.
    @objc func toggleInfoPanel(_ sender: Any?) {
        pausePhotoShowForInput()
        if isShowingHome, let host = directFolder { host.toggleInspector(); return }
        if isShowingHome, let homeView {
            homeView.isInspectorVisible.toggle()
            return
        }
        infoPanel.toggle()
        applyInfoPanel()
    }

    /// Starts or stops this window's reads for the panel to match what the user wants (`isVisible`, any window's ⌘I).
    private func applyInfoPanel() {
        updatePinnedLabels()
        infoPanel.isAvailable = !isClosed && !isShowingHome && !autoPanHidesPanels
        let wanted = infoPanel.isAvailable && infoPanel.isVisible
        guard wanted != infoActive else { return }
        infoActive = wanted
        if wanted {
            updateInfoPanel(force: true)
        } else {
            stopInfoPanel()
        }
        updateDiagnosticsTimer()
    }

    /// Forgets what was read for the panel; the panel is left empty (off screen).
    private func stopInfoPanel() {
        infoHold.cancel()
        infoHoldTimer?.invalidate()
        infoHoldTimer = nil
        viewerMetadata.stop()
        diagnosticsRows = []
        shownFile = nil
        shownDisplay = nil
        infoPanel.show([])
    }

    /// The part of the viewer the panel may cover, in the content view's points with y down: under the status (in a
    /// window it reserves the room, in full screen it floats over the picture), above the strip while it is on screen, and below the back
    /// button while it is shown for a panel in the top left corner.
    private func infoPanelArea(in container: NSView) -> CGRect {
        let viewer = viewerView.frame
        var top = viewer.maxY, bottom = viewer.minY + playbackStripLayout.height
        if !statsBar.isHidden {
            top = min(top, statsBar.frame.minY)
        }
        if strip.isShown { bottom = max(bottom, strip.view.frame.maxY) }
        return CGRect(x: viewer.minX, y: container.bounds.height - top, width: viewer.width, height: max(0, top - bottom))
    }

    /// The window's field editor for the panel's values (the package's), nil for any other field.
    func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? {
        infoPanel?.fieldEditor(for: client)
    }

    /// Brings the panel up to date: a new current photo starts its metadata read, and the File and Display sections
    /// are rebuilt when what they show changed (`force`: the metadata or the diagnostics changed). Called on every
    /// session change, so it only compares unless something did change.
    private func updateInfoPanel(force: Bool = false) {
        if labelsPinned, labelsPhoto != infoPhoto { updatePinnedLabels() }
        guard infoActive else { return }
        var force = force
        let current = infoPhoto
        if current != viewerMetadata.url {
            force = true
            // A panel showing a photo keeps it until the new one's facts are in (none to keep on opening).
            if shownFile != nil { infoHold.photoChanged(at: ProcessInfo.processInfo.systemUptime) }
            viewerMetadata.select(current)
        }
        let file = fileFacts(of: current), display = displayFacts()
        let ready = current == nil || (viewerMetadata.metadata != nil && (file?.info != nil || file?.error != nil))
        if infoHold.holds(ready: ready, now: ProcessInfo.processInfo.systemUptime) {
            scheduleInfoHoldEnd()
            return
        }
        infoHoldTimer?.invalidate()
        infoHoldTimer = nil
        guard force || file != shownFile || display != shownDisplay else { return }
        shownFile = file
        shownDisplay = display
        // No photo, no sections: the panel is off screen (`hidesWhenEmpty`). The package places it for the new height
        // and gives the keys back to the viewer when a selected value's field went.
        infoPanel.show(InfoPanelContent.sections(file: file, metadata: viewerMetadata.metadata, metadataPending: viewerMetadata.isPending,
                                                 display: display, diagnostics: diagnosticsRows))
    }

    /// The photo the panel is about: the current one, or in a pair the page under the pointer, the first in reading
    /// order when the pointer is on neither (spread spec, «Положение»).
    private var infoPhoto: URL? {
        guard let list = session.playlist, let pages = session.currentPages, let second = pages.second else {
            return session.playlist?.current
        }
        return list.files[viewerView.pointerPage == 1 ? second : pages.first]
    }

    /// At the hold's limit the panel shows what is known of the new photo by then.
    private func scheduleInfoHoldEnd() {
        guard infoHoldTimer == nil, let deadline = infoHold.deadline else { return }
        let timer = Timer(timeInterval: max(0, deadline - ProcessInfo.processInfo.systemUptime), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.infoHoldTimer = nil
                self?.updateInfoPanel(force: true)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        infoHoldTimer = timer
    }

    /// What the window knows about `url` without the metadata: the header once the photo is the entry on screen,
    /// meanwhile its name, folder and (once stat'ed) size. Nil without a photo.
    private func fileFacts(of url: URL?) -> InfoFileFacts? {
        guard let url else { return nil }
        let entry = [session.entry, session.shownCompanion].lazy.compactMap { $0 }.first { $0.url == url }
        // The metadata read's header until the decoder's own is in: the same ImageIO header, read sooner on a cold photo.
        let info = entry?.info ?? (viewerMetadata.url == url ? viewerMetadata.metadata?.header : nil)
        // An archive entry: the archive and its inner path, in the archive's folder (Stash spec §2.4).
        let archive = ArchivePath.split(url)?.archive
        let photo = PhotosLocation.asset(in: url) != nil
        return InfoFileFacts(name: ArchivePath.displayName(url),
                             folder: photo ? "Photos" : ((archive ?? url).deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath,
                             fileSize: info?.fileSize ?? viewerMetadata.size, info: info,
                             applyingOrientation: session.appliesOrientation, error: entry?.failure)
    }

    /// The zoom, filter and colour of the frame on screen; nil before any photo is shown. The zoom is the target of a
    /// running zoom animation (M4b spec §2.2), the filter the one each frame is drawn with.
    private func displayFacts() -> InfoDisplayFacts? {
        guard session.entry != nil else { return nil }
        return InfoDisplayFacts(mode: StatsLine.modeText(session.zoomTarget ?? session.transform), filter: filterName(),
                                colour: colourLine())
    }

    /// The frame counter and the 0.5 s timer run while the panel is open and the window can be seen (not closed,
    /// miniaturized or fully occluded): M4a spec §3.5.
    func browserVisibilityChanged(_ visible: Bool) {
        guard !isClosed else { return }
        if !visible { zoomTransit.end(); zoomTransit.forget62() }
        let changed = browserWindowIsVisible != visible
        browserWindowIsVisible = visible
        updatePinnedLabels()
        syncFolderPresentation()
        if changed && isShowingStart { updateStartPage() }
        if changed && isShowingRecentCards {
            if visible { directFolder?.reload(); homeView?.browser.reload() }
            else {
                recentOpen.cancel()
                homeSources?.collections.stopRecent()
            }
            updateRecentResumeDetails()
        }
        homeSources?.home.webImagesTabVisible = visible
        homeSources?.folders.setHistoryWindowVisible(visible)
        if !visible { webImageViewer?.pause() }
        else { updateWebImageViewer() }
        updateBrowserInspectorActivity()
    }

    func playbackVisibilityChanged(_ visible: Bool, active: Bool) {
        let visibilityChanged = visible != playbackVisible
        playbackVisible = visible
        if visibilityChanged { viewerView.transportChanged() }
        if !visible || !active { pausePhotoShowForInput() }
        if visibilityChanged {
            viewerView.sessionDidChange()
            if visible { recordRecentViewerMembership() }
        }
        playbackActive = active
        activeViewerContent.setWindowVisible(visible)
        viewerView.setUpscaleVisibility(visible, active: active)
        updatePlayback()
    }

    private func refreshStandaloneCustomViewerVisibility() {
        guard registry == nil, let window else { return }
        activeViewerContent.setWindowVisible(window.isVisible && !window.isMiniaturized)
    }

    private var trackballVideoHintShown = false

    private func updatePlayback() {
        guard let current = session.playlist?.current, let media = PlaybackMedia.candidate(current) else {
            if let embeddedPlayback {
                embeddedPlayback.update(url: nil, mayPlay: false, active: false, autoplay: false)
                updatePlaybackStripLayout()
            }
            return
        }
        guard let window else { return }
        let showing = (window.isVisible || window.isKeyWindow) && !window.isMiniaturized
            && !isShowingHome && !isClosed && registry?.isQuitting != true && !session.isScrubbing
        let url = showing ? current : nil
        if url != nil, media == .video { viewerView.cancelLongImageInput() }
        if url != nil, embeddedPlayback == nil,
           let container = viewerView.superview {
            DebugLog.log("playback: attaching viewer surface")
            let content = NSViewController()
            content.view = container
            let playback = EmbeddedPlayback()
            playback.onTransportVisibilityChange = { [weak self, weak playback] in
                guard let self else { return }
                if playback?.hasRemotePicture == true {
                    pausePhotoShowForInput()
                    viewerView.cancelLongImageInput()
                }
                updateLongImageStripClearance()
                updatePlaybackStripLayout()
            }
            playback.onTrackpadNavigation = { [weak viewerView] in viewerView?.trackPlaybackNavigation($0, at: $1) }
            playback.onCancelTrackpadNavigation = { [weak viewerView] in viewerView?.cancelPlaybackNavigation() }
            content.addChild(playback)
            let surface = playback.view
            surface.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(surface, positioned: .above, relativeTo: standInView)
            NSLayoutConstraint.activate([
                surface.leadingAnchor.constraint(equalTo: viewerView.leadingAnchor),
                surface.trailingAnchor.constraint(equalTo: viewerView.trailingAnchor),
                surface.topAnchor.constraint(equalTo: viewerView.topAnchor),
                surface.bottomAnchor.constraint(equalTo: viewerView.bottomAnchor),
            ])
            embeddedPlayback = playback
            // ExtensionKit needs a controller hierarchy. Install it around the already laid-out viewer.
            window.contentViewController = content
        }
        let mayPlay = showing && (playbackVisible || window.isKeyWindow)
        embeddedPlayback?.update(url: url, mayPlay: mayPlay, active: playbackActive, autoplay: effectiveConfig.playbackAutoplay)
        if media == .video, mayPlay, ball.isActive, !trackballVideoHintShown {
            trackballVideoHintShown = true
            toast.show("Video · Roll left or right to scrub · Cinema to play or pause")
        }
        updatePlaybackStripLayout()
    }

    private func updatePlaybackStripLayout() {
        let layout = embeddedPlayback?.transportLayout ?? .init(height: 0)
        // The timeline can disappear while the strip previews another file. Keep the cells under
        // the pointer until the drag settles, then restore the normal layout for the new file.
        guard layout.height != playbackStripLayout.height,
              layout.height != 0 || !session.isScrubbing else { return }
        playbackStripLayout = layout
        applyStripLayout()
        infoPanel.place()
        layoutFolderSlots()
    }

    private func updateBrowserInspectorActivity() {
        let seen = window.map { !$0.isMiniaturized && $0.occlusionState.contains(.visible) } ?? false
        browserInspector?.loader.isActive = !isClosed && browserWindowIsVisible && isShowingHome && homeView?.isInspectorVisible == true && seen
        if isShowingHome { browserInspector?.loader.select(homeView?.browser.selectedEntry) }
    }

    private func updateDiagnosticsTimer() {
        updateBrowserInspectorActivity()
        let seen = window.map { !$0.isMiniaturized && $0.occlusionState.contains(.visible) } ?? false
        let on = !isClosed && infoActive && seen
        if on != (diagnosticsTimer != nil) { DebugLog.log("info panel diagnostics \(on ? "on" : "off")") }
        viewerView.setFrameStatsEnabled(on)
        if on { startDiagnosticsTimer() } else { stopDiagnosticsTimer() }
    }

    private func startDiagnosticsTimer() {
        guard diagnosticsTimer == nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshDiagnostics() }
        }
        RunLoop.main.add(timer, forMode: .common)   // keeps ticking while a menu is open or the window resizes
        diagnosticsTimer = timer
        refreshDiagnostics()
    }

    private func stopDiagnosticsTimer() {
        diagnosticsTimer?.invalidate()
        diagnosticsTimer = nil
    }

    /// Builds the Diagnostics rows from the session, the cache's counts (an actor call, so asynchronous), the process
    /// and GPU memory and the render loop's frame statistics, and refreshes Display with them.
    private func refreshDiagnostics() {
        let cache = session.cache
        Task { [weak self] in
            let stats = await cache.stats()
            guard let self, self.diagnosticsTimer != nil else { return }
            let entry = self.session.entry
            self.diagnosticsRows = StatsLine.diagnostics(
                colorSpace: entry?.info?.colorSpaceName ?? entry?.pyramid.map { EmbeddedColorSpace.displayName(of: $0.colorSpace) },
                decoder: entry?.decoderName, timings: entry?.timings ?? LoadTimings(), fromCache: self.session.shownFromCache,
                state: entry?.state, isSeededOnly: self.session.showsThumbnailOnly, cache: stats,
                ramBytes: ProcessMemory.footprint(),
                gpuBytes: MetalContext.shared.device.currentAllocatedSize, frames: self.viewerView.frameStats())
            self.updateInfoPanel(force: true)
        }
    }

    /// The pyramid level the frame on screen is drawn from and its zoom: the level is the finer of the one the zoom
    /// wants and the finest resident, at the scale drawn (a zoom stretch included), as in the renderer. In a pair it is
    /// the page the panel is about (`infoPhoto`), at that page's own scale (`ViewerSession.drawnPage`). Nil without a
    /// picture (nothing decoded yet, a failed photo).
    private func drawnFrame() -> (level: Int, scale: Double)? {
        guard let (pyramid, scale) = session.drawnPage(infoPhoto), let finest = pyramid.finestResidentLevel else {
            return nil
        }
        return (pyramid.grid.drawnLevel(forScale: scale, finestResident: finest), scale)
    }

    /// The scaling regime and resampler of the frame on screen (spec §6), the path as drawn on this GPU (`metalfx` falls back to
    /// Lanczos-3 without MetalFX), with ` · folder` when the filter key behind it comes from a folder's record. Nil
    /// without a picture.
    private func filterName() -> String? {
        guard let (level, scale) = drawnFrame() else { return nil }
        let settings = ResampleSettings(config: effectiveConfig)
        let mode = MetalContext.shared.drawnMode(settings.mode(scale: scale, level: level))
        let regime = settings.activeKey(scale: scale, level: level)
        let fromFolder = regime.map { folderValues[$0.rawValue] != nil } ?? false
        return StatsLine.filterName(regime: regime, mode: mode, level: level, m: scale * Double(1 << level),
                                    fromFolder: fromFolder)
    }

    /// The panel's colour row for the photo on screen (the one `session.entry` holds), with the window's
    /// vibrance and ` · folder` when a colour value comes from a folder's record (M3c spec §2.3). Nil without a photo.
    private func colourLine() -> String? {
        guard let shown = session.entry?.url else { return nil }
        // In a pair: the page the panel is about, when it is on screen.
        let url = infoPhoto.flatMap { $0 == session.shownCompanion?.url ? $0 : nil } ?? shown
        let config = effectiveConfig
        return StatsLine.colour(session.colorStatus(for: url), vibrance: config.vibrance ? config.vibranceAmount : nil,
                                fromFolder: Config.colorFolderKeys.contains { folderValues[$0] != nil })
    }

    /// A colour change that leaves the shown cube as it is does not reach the session, so the panel is refreshed here.
    private func refreshColourLine() { updateInfoPanel() }

    // MARK: Scaling keys (folder settings spec §4)

    /// `S`, `⇧S`, `A`, `⇧A`. Without a photo there is no folder, and they do nothing. `S` and `A` also wait while the
    /// screen still shows the previous photo (a step into another folder): what they would change is not on screen.
    @discardableResult
    private func scalingKey(_ action: KeyAction) -> Bool {
        guard let folder else { return false }
        if action == .cycleFilter || action == .toggleAntiring {
            guard let entry = session.entry, entry.url == session.playlist?.current else { return false }
        }
        switch action {
        case .cycleFilter:
            return cycleFilter(in: folder)
        case .toggleAntiring:
            let value = ScalingKeys.toggledAntiring(effectiveConfig)
            folderSettings.set(ScalingKeys.antiringKey, value, for: folder)
            toast.show(ScalingKeys.toast(key: ScalingKeys.antiringKey, setForFolder: value))
        case .saveFilters:
            let keys = ScalingKeys.keysToSave(folderValues: folderValues, among: ScalingKeys.filterKeys)
            guard !keys.isEmpty else {
                toast.show(ScalingKeys.nothingToSave)
                return true
            }
            saveAsDefault(keys, from: folder)
        case .saveAntiring:
            // Even when the value is loupe.conf's already: the file gets the same line, the folder loses its own.
            saveAsDefault([ScalingKeys.antiringKey], from: folder)
        default:
            break
        }
        return true
    }

    /// N/J/Y remember only this folder; Shift saves all parameters through the usual default path.
    private func effectKey(_ action: KeyAction) -> Bool {
        guard let folder, let entry = session.entry, entry.url == session.playlist?.current else { return false }
        if action == .togglePhotoTransition || action == .savePhotoTransition {
            let key = "photo-transition"
            let global = Settings.shared.config.photoTransition
            let fallback = global != .off ? global.rawValue : Settings.effectPreferences.string(forKey: Settings.transitionMemory)
            let last = folderSettings.rememberedEffectMode(key, for: folder) ?? fallback
            let preferred = effectiveConfig.photoTransition == .off
                ? (last.flatMap(PhotoTransitionStyle.init(rawValue:)) ?? .dissolve) : effectiveConfig.photoTransition
            if action == .savePhotoTransition {
                saveAsDefault(Config.transitionFolderKeys, from: folder, toast: "Photo transitions saved as default") {
                    Settings.effectPreferences.set(preferred.rawValue, forKey: Settings.transitionMemory)
                }
            } else {
                let value: PhotoTransitionStyle = effectiveConfig.photoTransition == .off ? preferred : .off
                if sharingSetup {
                    choosePhotoTransition(effectiveConfig.photoTransition == .off ? preferredPhotoTransition : .off)
                    return true
                }
                folderSettings.setEffectMode(key, value.rawValue, remembering: effectiveConfig.photoTransition.rawValue, for: folder)
                toast.show(value == .off ? "Photo transitions off" : "Photo transitions on")
            }
            return true
        }
        let effect: DisplayEffect = action == .toggleDeband || action == .saveDeband ? .deband : .grain
        if action == .saveDeband || action == .saveGrain {
            saveAsDefault(EffectFolderKeys.keys(effect), from: folder)
        } else {
            let key = EffectFolderKeys.modeKey(effect)
            let global = Settings.shared.config.text(forKey: key)
            let fallback = global != "off" ? global : Settings.effectPreferences.string(forKey:
                effect == .grain ? GrainToggle.lastStyleKey : "deband.lastEnabledMode")
            let remembered = folderSettings.rememberedEffectMode(key, for: folder) ?? fallback
            let value = EffectFolderKeys.toggled(effect, config: effectiveConfig, remembered: remembered)
            folderSettings.setEffectMode(key, value, remembering: effectiveConfig.text(forKey: key), for: folder)
            toast.show(ScalingKeys.toast(key: key, setForFolder: value))
        }
        return true
    }

    // MARK: Colour keys (M3c spec §2.1)

    /// `C`, `⇧C`, `V`, `⇧V`, the same way: without a photo there is no folder and they do nothing, and `C` / `V` also
    /// wait while the screen still shows the previous photo. `⇧C` / `⇧V` save the window's values even when they are
    /// loupe.conf's already.
    @discardableResult
    private func colourKey(_ action: KeyAction) -> Bool {
        guard let folder else { return false }
        if action == .toggleAutoColor || action == .toggleVibrance {
            guard let entry = session.entry, entry.url == session.playlist?.current else { return false }
        }
        switch action {
        case .toggleAutoColor:
            let value = ColourKeys.toggled(effectiveConfig, key: "auto-color")
            folderSettings.set("auto-color", value, for: folder)
            toast.show(ColourKeys.toast(autoColor: value == "yes"))
        case .toggleVibrance:
            let value = ColourKeys.toggled(effectiveConfig, key: "vibrance")
            folderSettings.set("vibrance", value, for: folder)
            toast.show(ColourKeys.toast(vibrance: value == "yes"))
        case .saveAutoColor:
            saveAsDefault(ColourKeys.autoKeys, from: folder, toast: ColourKeys.autoColorSaved)
        case .saveVibrance:
            saveAsDefault(ColourKeys.vibranceKeys, from: folder, toast: ColourKeys.vibranceSaved)
        default:
            break
        }
        refreshColourLine()
        return true
    }

    // MARK: Folder value steps (M4c spec §2.3)

    /// input.conf's `add <key> <step>`, `steps` times (negative: down): the window's value of `key` moved, rounded to the
    /// step and held to the key's range (`FolderAdjust`), recorded for the folder like `C` / `V`; the cube follows at once
    /// (`.folderSettingsChanged` → `updateEffectiveConfig`). The toast says the value (with ` (off)` when the feature is
    /// off in the folder) on every step, at a bound too. Without a photo, or while the screen still shows the previous
    /// photo, it does nothing (`applied` false). `hitLimit`: the step pushed past the range. The mouse answers every
    /// applied step (M4c spec §5): `haptic-limit` at a bound, else `haptic-detent` when the value
    /// reached or crossed 25 / 50 / 75 % of the range (spec §11), else `haptic-step`; this is their one call site.
    @discardableResult
    private func adjust(key: String, step: Double, steps: Int) -> (applied: Bool, hitLimit: Bool) {
        guard let folder, let entry = session.entry, entry.url == session.playlist?.current,
              let current = FolderAdjust.current(key, in: effectiveConfig) else {   // nil: a key `add` does not take
            return (false, false)
        }
        let (value, hitLimit) = FolderAdjust.stepped(current.value, step: step, times: steps, key: key)
        // Pushing against a bound changes nothing: the folder is not pinned to a value it only inherits.
        if value != current.value { folderSettings.set(key, FolderAdjust.text(value), for: folder) }
        toast.show(FolderAdjust.toast(key: key, value: value, enabled: current.enabled))
        refreshColourLine()
        if hitLimit {
            MouseHaptics.shared.limit()
        } else if FolderAdjust.crossesDetent(from: current.value, to: value, key: key) {
            MouseHaptics.shared.detent()
        } else {
            MouseHaptics.shared.step()
        }
        return (true, hitLimit)
    }

    // MARK: Keep-zoom keys (M4b spec §4.4)

    /// `L`, `⇧L`: without a photo there is no folder and they do nothing. Unlike `C` they do not wait for the photo:
    /// `keep-zoom-position` decides the next switch, not what is on screen. `L` writes the folder's value even when it
    /// equals the inherited one; `⇧L` saves the window's value even when it is loupe.conf's already, and the window
    /// does not change.
    @discardableResult
    private func zoomKey(_ action: KeyAction) -> Bool {
        switch action {
        case .confirmDetail: saveDetailCrop(nil); return true
        case .confirmOverview: saveOverviewCrop(nil); return true
        case .confirmDetailAndNext: saveDetailCropAndNext(nil); return true
        case .confirmOverviewAndNext: saveOverviewCropAndNext(nil); return true
        case .undoFramingFeedback: undoFramingFeedback(nil); return true
        case .compareFraming: showFramingLearning(nil); return true
        case .toggleFramingIntent:
            guard let framingLearning else { return false }
            let next: FramingIntent = framingLearning.intent == .detail ? .overview : .detail
            framingLearning.selectIntent(next); toast.show("Framing · " + next.title); return true
        default: break
        }
        if action == .toggleSmartZoom || action == .toggleZoomSet {
            if session.smartZoom.mode == .off { resumeSmartZoom() }
            else { setSmartZoomMode(.off) }
            return true
        }
        if action == .manualZoom { setSmartZoomMode(.off); return true }
        if action == .zoomSubject {
            if session.smartZoom.mode == .off { resumeSmartZoom() }
            else { viewerView.frameSubjectNow() }
            return true
        }
        if action == .toggleStepZoom {
            session.browse.forgetSizes()
            setSmartZoomMode(.frame)
            return true
        }
        if action == .cycleDetectorMode || action == .previousDetectorMode {
            setDetector(ZoomKeys.profileAfter(effectiveConfig, direction: action == .cycleDetectorMode ? 1 : -1), activate: false)
            return true
        }
        if action == .toggleKeepZoom {
            let value = ZoomKeys.toggled(effectiveConfig)
            setTabZoom(ZoomKeys.keepKey, value)
            toast.show(ZoomKeys.toast(keep: value == "yes"))
            return true
        }
        guard let folder else { return false }
        switch action {
        case .rememberZoom:
            saveZoomFolder(smart: session.smartZoom.mode != .off)
        case .cycleZoomStops:
            let mode = effectiveConfig.zoomStopMode.next
            setTabZoom("zoom-stop-mode", mode.rawValue)
            toast.show("Zoom stops: \(mode.title)")
        case .saveZoomStops:
            saveAsDefault(["zoom-stop-mode"], from: folder, toast: "Zoom stops saved as default")
        case .saveKeepZoom:
            saveAsDefault([ZoomKeys.keepKey], from: folder, toast: ZoomKeys.keepSaved)
        case .toggleZoomCarry:
            let carry = ZoomKeys.toggledCarry(effectiveConfig)
            setTabZoom(ZoomKeys.carryKey, carry.rawValue)
            toast.show(ZoomKeys.toast(carry: carry))
        case .saveZoomCarry:
            saveAsDefault([ZoomKeys.carryKey], from: folder, toast: ZoomKeys.carrySaved)
        case .cycleStepPan:
            let pan = ZoomKeys.toggledPan(effectiveConfig)
            setTabZoom(ZoomKeys.panKey, pan.rawValue)
            toast.show(ZoomKeys.toast(pan: pan))
        case .saveStepPan:
            saveAsDefault([ZoomKeys.panKey], from: folder, toast: ZoomKeys.panSaved)
        case .cycleZoomAnchor:
            let anchor = ZoomKeys.toggledAnchor(effectiveConfig)
            setTabZoom(ZoomKeys.anchorKey, anchor.rawValue)
            toast.show(ZoomKeys.toast(anchor: anchor))
        case .saveZoomAnchor:
            saveAsDefault([ZoomKeys.anchorKey], from: folder, toast: ZoomKeys.anchorSaved)
        case .screenShare:
            setTabZoom(ZoomKeys.carryKey, ZoomCarry.screen.rawValue)
            toast.show(ZoomKeys.toast(carry: .screen))
        case .saveDetectorSize:
            guard let mode = ZoomRules(config: effectiveConfig).detector, let url = session.entry?.url,
                  let size = session.framedSize(url) else {
                toast.show("Detector: nothing framed to measure")
                return true
            }
            saveDetectorSize(size, of: mode.name)
        case .cycleSubjectTarget:
            let target = ZoomKeys.toggledTarget(effectiveConfig)
            setTabZoom(ZoomKeys.targetKey, target)
            toast.show(ZoomKeys.toast(target: target))
        default:
            break
        }
        return true
    }

    private var preferredSmartMode: SmartZoomMode {
        if let profile = effectiveConfig.selectedCameraProfile,
           let value = cameraDrafts[profile.name]?["smart-zoom"] ?? profile.camera["smart-zoom"],
           let preferred = SmartZoomMode(rawValue: value), preferred != .off { return preferred }
        return session.smartZoom.lastEnabled
    }

    private func resumeSmartZoom() {
        setSmartZoomMode(preferredSmartMode, play: !viewerView.contextSettings.isClassic && effectiveConfig.cinematicMotion)
    }

    private func selectZoomWorkflow(_ workflow: ZoomWorkflow) {
        pausePhotoShowForInput()
        guard workflow != .manual else { setSmartZoomMode(.off); return }
        let play = workflow == .cinema
        if play && viewerView.contextSettings.isClassic { viewerView.setPhotoContext(0) }
        if let profile = effectiveConfig.selectedCameraProfile {
            let value = play ? "yes" : "no"
            let stored = profile.camera["cinematic-motion"] ?? folderConfig(folder).config.text(forKey: "cinematic-motion")
            cameraDrafts[profile.name, default: [:]]["cinematic-motion"] = value == stored ? nil : value
            if cameraDrafts[profile.name]?.isEmpty == true { cameraDrafts[profile.name] = nil }
        } else {
            visionPlayback = play
        }
        // Enter Cinema with zoom available even if the previous workflow held a fixed scale.
        setSmartZoomMode(play ? .frame : preferredSmartMode, play: play)
    }

    private func setSmartZoomMode(_ mode: SmartZoomMode, play: Bool = false) {
        if session.plainPhoto { session.setPlainPhoto(false) }
        let same = session.smartZoom.mode == mode
        if mode != .off, let profile = effectiveConfig.selectedCameraProfile {
            if profile.camera["smart-zoom"] == mode.rawValue {
                cameraDrafts[profile.name]?["smart-zoom"] = nil
                if cameraDrafts[profile.name]?.isEmpty == true { cameraDrafts[profile.name] = nil }
            } else {
                cameraDrafts[profile.name, default: [:]]["smart-zoom"] = mode.rawValue
            }
        }
        setTabZoom(["smart-zoom": mode.rawValue], startingCamera: play)
        if play && canPreviewCinematicMotion {
            viewerView.holdSmartZoomView()
            previewCinematicMotion(nil)
        } else if same || play {
            viewerView.holdSmartZoomView()
            if mode != .off { viewerView.frameSubjectNow() }
        }
        let workflow = ZoomWorkflow(mode: mode, cinematic: !viewerView.contextSettings.isClassic && effectiveConfig.cinematicMotion)
        toast.show(mode == .off ? "Manual zoom · SmartZoom profile retained" : "\(workflow.title) · \(mode.title) · \(ZoomRules(config: effectiveConfig).detector?.name ?? "Vision")")
    }

    private var detectorModels: [DetectorModelEntry] = []
    private var detectorCatalogLoading = false
    private var detectorModelLoading = false
    private var detectorModelNote = ""

    private func refreshDetectorModels() {
        guard !detectorCatalogLoading else { return }
        detectorCatalogLoading = true
        folderSlots?.refreshSmartZoom()
        let selected = effectiveConfig.detectorSetup.model
        Task { [weak self] in
            let entries = await Task.detached(priority: .utility) {
                let configured = DetectorSetup.load().0.model
                return DetectorModelCatalog.scan(selected: selected, configured: configured)
            }.value
            guard let self else { return }
            detectorCatalogLoading = false
            guard effectiveConfig.detectorSetup.model == selected else { refreshDetectorModels(); return }
            detectorModels = entries
            folderSlots?.refreshSmartZoom()
        }
    }

    private func chooseDetectorModel(_ path: String?) {
        guard !detectorModelLoading else { return }
        guard let path else {
            let picker = NSOpenPanel()
            picker.title = "Choose a compiled Core ML detector (.mlmodelc)"
            picker.canChooseFiles = true; picker.canChooseDirectories = true; picker.allowsMultipleSelection = false
            picker.directoryURL = DetectorModelCatalog.directory
            guard let window else { return }
            picker.beginSheetModal(for: window) { [weak self] response in
                if response == .OK, let url = picker.url { self?.chooseDetectorModel(url.path) }
            }
            return
        }
        detectorModelLoading = true; detectorModelNote = "Loading model…"
        folderSlots?.refreshSmartZoom()
        Task { [weak self] in
            let ready = await Task.detached(priority: .utility) {
                DetectorModelCatalog.installed(URL(fileURLWithPath: path)) && ModelDetector.prepare(path)
            }.value
            guard let self else { return }
            detectorModelLoading = false
            if ready {
                Settings.detectorPreferences.set(path, forKey: DetectorModelCatalog.selectionKey)
                detectorModelNote = ""
                Settings.shared.reloadInBackground()
                await Settings.shared.waitForFileWork()
                refreshDetectorModels()
                toast.show("Detection model: " + URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent)
            } else {
                detectorModelNote = "Could not load this compiled model. Previous model remains selected."
            }
            folderSlots?.refreshSmartZoom()
        }
    }

    private var montageAvailable: Bool {
        !viewerView.contextSettings.isClassic && (session.cinematicVisit != nil || viewerView.contextSettings.usesSequence) && !isShowingHome && !isShowingComparison
    }

    private var preferredPhotoTransition: PhotoTransitionStyle {
        if effectiveConfig.photoTransition != .off { return effectiveConfig.photoTransition }
        if let sharedTransition, let value = PhotoTransitionStyle(rawValue: sharedTransition) { return value }
        let global = Settings.shared.config.photoTransition
        let fallback = global != .off ? global.rawValue : Settings.effectPreferences.string(forKey: Settings.transitionMemory)
        let remembered = folder.flatMap { folderSettings.rememberedEffectMode("photo-transition", for: $0) } ?? fallback
        let style = remembered.flatMap(PhotoTransitionStyle.init(rawValue:)) ?? .dissolve
        return style == .off ? .dissolve : style
    }

    private func choosePhotoTransition(_ style: PhotoTransitionStyle) {
        guard let folder else { return }
        pausePhotoShowForInput()
        if sharingSetup {
            if style != .off { sharedTransition = style.rawValue }
            setTabZoom("photo-transition", style.rawValue)
            folderSlots?.refreshSmartZoom()
            return
        }
        folderSettings.setEffectMode("photo-transition", style.rawValue,
                                     remembering: preferredPhotoTransition.rawValue, for: folder)
        folderSlots?.refreshSmartZoom()
    }

    @objc private func refreshCameraLabels() {
        session.prefetchActions(force:true)
        viewerView.invalidateEventMap()
    }

    @objc nonisolated private func personMasksReady(_ note:Notification) {
        guard let directory = note.object as? URL else { return }
        Task { @MainActor [weak self] in self?.viewerView.refreshMasks(in:directory) }
    }

    @objc nonisolated private func cameraLabelsChanged(_ note: Notification) {
        guard let folder = note.object as? URL else { return }
        Task { @MainActor [weak self] in
            guard let self, session.playlist?.current.deletingLastPathComponent().path == folder.path else { return }
            session.prefetchActions(force:true)
            viewerView.refreshMasks(in:folder)
        }
    }

    private func loadProfile(_ requested: String) -> ViewingProfile {
        let defaults = Settings.detectorPreferences
        let mode = Settings.shared.config.detectorSetup.modes.first { $0.name == requested }
        let name = mode?.name ?? "Vision"
        if let stored = ViewingProfile.load(name, from: defaults) ?? ViewingProfile.load(name, from: defaults, saved: true) {
            return stored
        }
        // Migrate the current controls once. A new profile starts from its own
        // detector rules, never the previous profile’s temporary framing edits.
        var values = ZoomKeys.profileSelection(mode?.name)
        let initial = defaults.string(forKey: ViewingProfile.activeKey) == nil
        let base = Settings.shared.config
        values["smart-zoom"] = initial ? tabZoomValues["smart-zoom"] ?? base.smartZoomMode.rawValue
            : mode?.camera["smart-zoom"] ?? "frame"
        values["subject-target"] = base.text(forKey: "subject-target")
        values["smart-zoom-options"] = initial ? base.text(forKey: "smart-zoom-options") : "{}"
        values["photo-transition"] = base.photoTransition.rawValue
        values["photo-transition-duration"] = String(base.photoTransitionDurationMilliseconds)
        var context = viewerView.contextSettings
        context.mode = ContextSettings.preferredMode(in: Settings.effectPreferences)
        context.stages = []
        let setup = ViewingProfile(values: values, camera: [:], priorities: [:], scenes: [:],
                                   context: context, montage: viewerView.montageOptions)
        setup.store(in: defaults, save: true)
        return setup
    }

    private func installSetup(_ setup: ViewingProfile) {
        activeSetup = setup
        profileEdited = setup != ViewingProfile.load(setup.name, from: Settings.detectorPreferences, saved: true)
        tabZoomValues = setup.replacingSetup(in: tabZoomValues)
        cameraDrafts = setup.camera
        priorityDrafts = setup.priorities
        sceneDrafts = setup.scenes
        visionPlayback = setup.visionPlayback
        sharedTransition = setup.preferredTransition
        let effects = Settings.effectPreferences
        if ContextSettings.preferredMode(in: effects) != setup.context.mode {
            ContextSettings.rememberMode(setup.context.mode, in: effects)
        }
        var prior = ContextSettings.load(from: effects)
        prior.mode = setup.context.mode
        if prior != setup.context { setup.context.save(to: effects) }
        if MontageOptions.load(from: effects) != setup.montage { setup.montage.save(to: effects) }
        viewerView.montageOptions = setup.montage
        viewerToolbar.updateQuickTuning(setup.montage.tuning)
        viewerToolbar.updateCollage(setup.montage, available: montageAvailable)
        viewerView.syncContextPreferences()
    }

    private func applyProfile(_ setup: ViewingProfile) {
        installSetup(setup)
        session.browse.useProfile(setup.name == "Vision" ? "vision" : setup.name)
        session.browse.forgetSizes()
        updateEffectiveConfig()
        Settings.detectorPreferences.set(session.smartZoom.rememberedValues, forKey: SmartZoomState.preferenceKey)
        refreshDirectorToolbar()
        updateStatus()
        folderSlots?.refreshSmartZoom()
        askSubjects()
    }

    private func publishSetup(save: Bool = false) {
        guard var setup = activeSetup else { return }
        let defaults = Settings.detectorPreferences
        guard defaults.string(forKey: ViewingProfile.activeKey) == setup.name else { return }
        setup.values = tabZoomValues.filter { ViewingProfile.keys.contains($0.key) }
        setup.camera = cameraDrafts
        setup.priorities = priorityDrafts
        setup.scenes = sceneDrafts
        setup.visionPlayback = visionPlayback
        setup.preferredTransition = sharedTransition
        setup.context = viewerView.contextSettings
        setup.context.stages = []
        setup.context.mode = ContextSettings.preferredMode(in: Settings.effectPreferences)
        setup.montage = MontageOptions.load(from: Settings.effectPreferences)
        guard save || setup != activeSetup else { return }
        setup.store(in: defaults, save: save)
        activeSetup = setup
        let edited = !save && setup != ViewingProfile.load(setup.name, from: defaults, saved: true)
        if edited != profileEdited {
            profileEdited = edited
            folderSlots?.refreshSmartZoom()
        }
    }

    // Only reconcile on activation. A slider drag must not replan every hidden viewer.
    private func syncViewerSetup() {
        guard !isClosed, MissionWorkspace.contextEditorEnabled else { return }
        let defaults = Settings.detectorPreferences
        guard let name = defaults.string(forKey: ViewingProfile.activeKey) else { return }
        let setup = loadProfile(name)
        if setup != activeSetup { applyProfile(setup) }
        else if profileEdited && setup == ViewingProfile.load(name, from: defaults, saved: true) {
            profileEdited = false
            folderSlots?.refreshSmartZoom()
        }
    }

    @objc private func syncMontagePreferences() {
        guard !isClosed else { return }
        updateMontageOptions(MontageOptions.load(from: Settings.effectPreferences))
    }

    private func applyMontageOptions(_ options: MontageOptions) {
        // A tuning drag already previews these settings in the active viewer.
        // Compare against the saved options so releasing the slider commits once.
        guard options != MontageOptions.load(from: Settings.effectPreferences) else { return }
        options.save(to: Settings.effectPreferences)
        if sharingSetup {
            updateMontageOptions(options)
            publishSetup()
            return
        }
        NotificationCenter.default.post(name: MontageOptions.changed, object: nil)
    }

    private func updateMontageOptions(_ options: MontageOptions) {
        let previous = viewerView.montageOptions
        guard previous != options else { return }
        pausePhotoShowForInput()
        viewerView.montageOptions = options
        viewerToolbar.updateQuickTuning(options.tuning)
        viewerToolbar.updateCollage(options, available: montageAvailable)
        if previous.pose != options.pose || previous.panels != options.panels || previous.flow != options.flow {
            subjectsAsked = nil
            askSubjects()
        }
        folderSlots?.refreshSmartZoom()
    }

    private func performMontageAction(_ action: ViewerMontageAction) {
        guard montageAvailable else { return }
        pausePhotoShowForInput()
        switch action {
        case .play:
            viewerView.toggleMontagePlayback()
        case .next:
            viewerView.nextMontage()
        case .layout:
            if viewerView.montageOptions.panels == 1 {
                var options = viewerView.montageOptions
                options.panels = 0
                applyMontageOptions(options)
            }
            viewerView.regenerateLayout()
        case .transitions:
            choosePhotoTransition(effectiveConfig.photoTransition == .off ? preferredPhotoTransition : .off)
        }
        folderSlots?.refreshSmartZoom()
        viewerToolbar.updateMontage(playing: viewerView.cameraPlaying, transitions: effectiveConfig.photoTransition != .off)
        viewerToolbar.updateCollage(viewerView.montageOptions, available: montageAvailable)
    }

    private func refreshDirectorToolbar() {
        guard MissionWorkspace.contextEditorEnabled else { return }
        viewerToolbar.updateDirector(viewerView.contextSettings,
            name:activeSetup?.name ?? effectiveConfig.selectedCameraProfile?.name ?? "Vision")
    }

    private func editDirectorFromToolbar() {
        guard let window, window.attachedSheet == nil, let active = viewerView.contextSettings.activeDirection else { return }
        viewerToolbar.dismissNumbers()
        pausePhotoShowForInput()
        let chain = ZoomRules(config:effectiveConfig,editingProfile:true).chain
        let subjects = viewerView.directionSubjects
        let editor = DirectorEditor(viewerView.contextSettings,
            keys:Set(chain.flatMap(\.parts).map(\.rawValue)).union(subjects)
                .union(active.priorities.keys).union([SubjectKind.face.rawValue]).sorted(),
            chain:chain.map(\.rawValue),
            review:viewerView.directionReview,
            allowsInserts:viewerView.montageOptions.panels <= 1 && viewerView.montageOptions.addsCloseUps) { [weak self] settings in
            self?.viewerView.configureContext(settings)
        }
        window.beginSheet(editor.sheet) { [editor] _ in withExtendedLifetime(editor) {} }
    }

    func makeSmartZoomPanel() -> SmartZoomPanel {
        let panel = SmartZoomPanel()
        panel.commitSetup = { [weak self] in
            self?.publishSetup(save: true)
            self?.toast.show("Viewing profile saved")
        }
        panel.restoreSetup = { [weak self] in
            guard let self, let activeSetup,
                  let saved = ViewingProfile.load(activeSetup.name, from: Settings.detectorPreferences, saved: true) else { return }
            saved.store(in: Settings.detectorPreferences)
            applyProfile(saved)
        }
        if MissionWorkspace.contextEditorEnabled {
            panel.contextViewer = viewerView
            panel.changeContext = { [weak self] settings in
                self?.pausePhotoShowForInput()
                self?.viewerView.configureContext(settings)
            }
        }
        panel.directorInput = { [weak self] in
            guard let self else { return nil }
            return DirectorComparison(config: effectiveConfig, boxes: session.entry.flatMap { session.subjectBoxes($0.url) },
                                      view: session.transform, browse: session.browse)
        }
        panel.source = { [weak self] in
            guard let self else { return .init(mode: .off, profile: "Vision", profiles: [], groups: [], selected: nil,
                kinds: [], options: .init(), size: 0.6, note: "No photo", showsBoxes: false) }
            let rules = ZoomRules(config: effectiveConfig, editingProfile: true)
            let unavailable = rules.detector != nil && !effectiveConfig.detectorSetup.detects
            let boxes = session.entry.flatMap { self.session.subjectBoxes($0.url) }
            let groups = boxes.map { b in rules.chain.filter { SubjectFraming.composition(b, kind: $0, options: rules.composition, imageSize: self.session.transform.imageSize) != nil } } ?? []
            let selected = session.browse.chain(rules.chain).first { groups.contains($0) }
            var crop = effectiveConfig.cinematicMotion ? viewerView.restingCrop : nil
            var note = boxes == nil ? (session.smartZoom.mode == .off ? "Choose Pan only or Auto framing to analyse subjects" : "Looking for subjects…") : selected.map { "Group: \($0.title)" } ?? "No complete group found"
            if let boxes, let selected, let c = SubjectFraming.composition(boxes, kind: selected, options: rules.composition, imageSize: self.session.transform.imageSize) {
                let resolved = c.resolve(session.transform, autoZoom: session.smartZoom.mode == .frame, size: rules.subjectSize)
                if !effectiveConfig.cinematicMotion, effectiveConfig.cinematicFinalCrop > 0, session.smartZoom.mode == .frame {
                    crop = FinalCrop(base: resolved.transform, composition: c, limit: c.maxZoom)
                }
                if resolved.transform.scale >= rules.composition.maxZoom - 1e-9 { note += " · Zoom limit reached" }
                if session.smartZoom.mode != .off {
                    let adjustment = session.smartFramingNote.flatMap { $0.photo == self.session.entry?.url ? $0.text : nil }
                        ?? resolved.adjustment.note
                    if let adjustment { note += "\n" + adjustment }
                }
            }
            if let preferred = session.browse.followed, !groups.contains(preferred) {
                note += "\nPreferred: \(preferred.title) (not found); temporary fallback: \(selected?.title ?? "none")"
            }
            if let boxes, let first = rules.chain.first, !groups.contains(first) {
                let missing = first.parts.filter { boxes.boxes($0).compactMap(SubjectFraming.validRect).isEmpty }
                if !missing.isEmpty { note += "\nFirst priority missing: " + missing.map(\.title).joined(separator: ", ") }
            }
            let kinds = Array(Set(rules.chain.flatMap(\.parts))).sorted { $0.rawValue < $1.rawValue }
            let learned = framingLearning?.policy() != nil
            if learned { note = "Learned \(framingLearning?.intent.title ?? "") framing · individual photos"
                + (session.smartZoom.mode == .off ? "\nManual view · learned profile retained" : "") }
            if unavailable { note = "Model unavailable. Vision is active. Choose a model in Tools." }
            var effectiveCrop: Int?
            if let crop, effectiveConfig.cinematicFinalCrop > 0, session.smartZoom.mode == .frame,
               effectiveConfig.cinematicMotion || !learned, crop.base.scale > 0 {
                let result = crop.applying(effectiveConfig.cinematicFinalCrop)
                effectiveCrop = Int(((result.scale / crop.base.scale - 1) * 100).rounded())
            }
            return .init(mode: session.smartZoom.mode, profile: rules.detector?.name ?? "Vision",
                profiles: ["Vision"] + effectiveConfig.detectorSetup.modes.map(\.name), groups: groups, selected: selected,
                kinds: kinds, options: rules.composition, size: rules.subjectSize, note: note,
                showsBoxes: viewerView.subjectOverlayView.isOn, modelPath: effectiveConfig.detectorSetup.model,
                models: detectorModels, modelLoading: detectorModelLoading || detectorCatalogLoading, modelNote: detectorModelNote, canEditProfile: rules.detector != nil, learned: learned,
                camera: viewerView.cinematicConfiguration, canPreview: canPreviewCinematicMotion,
                playing: viewerView.isCinematicRouteInProgress, followed: session.browse.followed, modelUnavailable: unavailable,
                cameraEdited: rules.detector.map { cameraDrafts[$0.name] != nil || priorityDrafts[$0.name] != nil } ?? false,
                sharingSetup: sharingSetup, profileEdited: profileEdited, savingProfile: smartZoomSaveInFlight,
                directorProfiles: Set(effectiveConfig.detectorSetup.modes.filter { $0.composition.hasDirectorStyle }.map(\.name)),
                effectiveCrop: effectiveCrop, profileChain: rules.chain,
                profileFraming: DetectorFraming(effectiveConfig.detectorSetup),
                montage: viewerView.montageOptions, montageAvailable: montageAvailable,
                montagePlaying: viewerView.cameraPlaying,
                montageModelPasses: effectiveConfig.detectorSetup.analysisPassSummary
                    + (rules.detector == nil || unavailable ? "\nActive profile: Vision. Custom hits are ignored in the montage." :
                        "\nActive profile uses the configured detector hits; a cached photo can reuse them."),
                montageAnalysis: viewerView.montageAnalysisSummary, transitionsAvailable: folder != nil,
                transition: effectiveConfig.photoTransition, preferredTransition: preferredPhotoTransition,
                transitionDuration: effectiveConfig.photoTransitionDurationMilliseconds)
        }
        panel.applyMontage = { [weak self] options in self?.applyMontageOptions(options) }
        panel.regenerateLayout = { [weak self] in self?.performMontageAction(.layout) }
        panel.advanceMontage = { [weak self] in self?.performMontageAction(.next) }
        panel.toggleMontage = { [weak self] in self?.performMontageAction(.play) }
        panel.chooseTransition = { [weak self] style in self?.choosePhotoTransition(style) }
        panel.setTransitionDuration = { [weak self] duration in
            guard let self, let folder, Config.photoTransitionDurationRange.contains(duration) else { return }
            if sharingSetup { setTabZoom("photo-transition-duration", String(duration)) }
            else { folderSettings.set("photo-transition-duration", String(duration), for: folder) }
            folderSlots?.refreshSmartZoom()
        }
        panel.editPriority = { [weak self] kind, hold, multiplier in
            guard let self, let name = effectiveConfig.selectedCameraProfile?.name, !smartZoomSaveInFlight else { return }
            let options = ZoomRules(config: effectiveConfig, editingProfile: true).composition
            var weights = hold ? options.holdWeights : options.finishWeights
            weights[kind] = multiplier == 1 ? nil : multiplier
            priorityDrafts[name, default: [:]][hold ? "hold-weights" : "finish-weights"] = CompositionOptions.priorityText(weights)
            publishSetup()
            updateEffectiveConfig()
            folderSlots?.refreshSmartZoom()
        }
        panel.applyRecipe = { [weak self] recipe, create in
            guard let self, !smartZoomSaveInFlight else { return }
            if create {
                openProfileEditor(creating: true, recipe: recipe)
            } else if let profile = effectiveConfig.selectedCameraProfile {
                sceneDrafts[profile.name] = recipe.priorities
                if recipe.priorities != nil { session.browse.followed = nil }
                cameraDrafts[profile.name, default: [:]].merge(recipe.values) { $1 }
                selectZoomWorkflow(.cinema)
                folderSlots?.refreshSmartZoom()
            }
        }
        panel.editCamera = { [weak self] key, value in
            guard let self else { return }
            pausePhotoShowForInput()
            guard let name = effectiveConfig.selectedCameraProfile?.name ?? activeSetup?.name else {
                Settings.shared.editConfigFile(.set(key: key, value: value))
                return
            }
            cameraDrafts[name, default: [:]][key] = value
            publishSetup()
            updateEffectiveConfig()
            folderSlots?.refreshSmartZoom()
        }
        panel.preview = { [weak self] in self?.previewCinematicMotion(nil) }
        panel.stop = { [weak self] in
            self?.pausePhotoShowForInput()
            self?.viewerView.cancelCinematicRoute()
        }
        panel.modelsRequested = { [weak self] in self?.refreshDetectorModels() }
        panel.chooseModel = { [weak self] in self?.chooseDetectorModel($0) }
        panel.newProfile = { [weak self] in self?.openProfileEditor(creating: true) }
        panel.editProfile = { [weak self] in self?.openProfileEditor(creating: false) }
        panel.chooseWorkflow = { [weak self] in self?.selectZoomWorkflow($0) }
        panel.chooseMode = { [weak self] in self?.setSmartZoomMode($0) }
        panel.chooseProfile = { [weak self] in self?.setDetector($0 == "Vision" ? nil : $0) }
        panel.chooseDirector = { [weak self] name in
            guard let self else { return }
            let playing = session.smartZoom.mode != .off && effectiveConfig.cinematicMotion
            setDetector(name)
            if playing && !sharingSetup { selectZoomWorkflow(.cinema) }
        }
        panel.chooseGroup = { [weak self] kind in
            guard let self else { return }; session.browse.followed = kind
            if session.smartZoom.mode == .off { setSmartZoomMode(preferredSmartMode) }
            viewerView.frameSubjectNow()
            folderSlots?.refreshSmartZoom()
        }
        panel.edit = { [weak self] key, value in
            guard let self else { return }
            let rules = ZoomRules(config: effectiveConfig, editingProfile: true)
            var profiles = effectiveConfig.smartZoomOptions
            let name = rules.detector?.name ?? "vision"
            var values = profiles[name] ?? [:]; values[key] = value; profiles[name] = values
            setTabZoom("smart-zoom-options", Config.smartZoomOptionsText(profiles))
            session.browse.forgetSizes()
            viewerView.frameSubjectNow()
        }
        panel.toggleBoxes = { [weak self] in self?.toggleSubjects(nil); self?.folderSlots?.refreshSmartZoom() }
        panel.saveFolder = { [weak self] in self?.saveZoomFolder(smart: true) }
        panel.saveProfile = { [weak self] in self?.saveSmartZoomProfile() }
        panel.saveCamera = { [weak self] in self?.saveSmartZoomProfile(cameraOnly: true) }
        panel.revertCamera = { [weak self] in
            guard let self, let profile = effectiveConfig.selectedCameraProfile else { return }
            cameraDrafts[profile.name] = nil
            sceneDrafts[profile.name] = nil
            priorityDrafts[profile.name] = nil
            publishSetup()
            updateEffectiveConfig()
            updateStatus()
        }
        panel.saveReference = { [weak self] intent, advance in self?.framingLearning?.save(intent: intent, advance: advance) }
        panel.learn = { [weak self] in self?.showFramingLearning(nil) }
        panel.chooseIntent = { [weak self] intent in self?.framingLearning?.selectIntent(intent) }
        panel.feedbackSettings = { [weak self] in self?.framingLibrary }
        return panel
    }

    private var smartZoomSaveInFlight = false

    private func saveSmartZoomProfile(cameraOnly: Bool = false) {
        let rules = ZoomRules(config: effectiveConfig, editingProfile: true)
        guard let mode = rules.detector else { toast.show("Choose a detector profile to save"); return }
        var values = effectiveConfig.profileCameraValues
        if sceneDrafts[mode.name] != nil {
            values["chain"] = rules.chain.map(\.rawValue).joined(separator: ", ")
            values["weights"] = rules.composition.values["weights"]
        }
        if !cameraOnly {
            values.merge(rules.composition.values, uniquingKeysWith: { _, new in new })
            values["size"] = "\(rules.subjectSize * 100)%"
        }
        values.merge(priorityDrafts[mode.name] ?? [:]) { $1 }
        writeProfileValues(values, name: mode.name)
    }

    private func writeProfileValues(_ values: [String: String], name: String) {
        guard !smartZoomSaveInFlight else { return }
        smartZoomSaveInFlight = true
        folderSlots?.refreshSmartZoom()
        Task { [weak self] in
            do {
                let setup = try await DetectorProfileFiles.edit(DetectorSetup.fileURL) { text in
                    guard let edited = DetectorSetup.settingValues(values, of: name, in: text) else { throw DetectorProfileDraft.Invalid.missing }
                    return edited
                }
                guard let self else { return }
                smartZoomSaveInFlight = false
                // Keep any edits made after this write was submitted.
                clearSavedCameraEdits(values, name: name)
                session.browse.forgetSizes()
                Settings.shared.adoptDetectorProfiles(setup)
                toast.show("SmartZoom profile saved")
            } catch {
                self?.smartZoomSaveInFlight = false
                self?.folderSlots?.refreshSmartZoom()
                self?.toast.show(error.localizedDescription)
            }
        }
    }

    private func clearSavedCameraEdits(_ values: [String: String], name: String) {
        // A late profile write must not publish stale state from an inactive window.
        let unchanged = activeSetup.map { $0 == ViewingProfile.load($0.name, from: Settings.detectorPreferences) } ?? false
        defer { if unchanged { publishSetup() } }
        for (key, value) in priorityDrafts[name] ?? [:] where values[key] == value { priorityDrafts[name]?[key] = nil }
        if priorityDrafts[name]?.isEmpty == true { priorityDrafts[name] = nil }
        if values["chain"] != nil { sceneDrafts[name] = nil }
        guard var edits = cameraDrafts[name] else { return }
        for (key, value) in values where edits[key] == value { edits[key] = nil }
        cameraDrafts[name] = edits.isEmpty ? nil : edits
    }

    private var profileEditor: DetectorProfileEditor?
    private var framingLearning: ViewerFramingLearning?
    private lazy var referenceSubjects: SubjectFinder = {
        let store = thumbnails
        return SubjectFinder(stored: { url in await store.subjects([url])[url] },
                             keep: { url, boxes in await store.keepSubjects([url: boxes]) })
    }()
    var framingLibrary: FramingLearningLibrary? {
        didSet {
            guard let library = framingLibrary else { return }
            func current(_ controller: ViewerWindowController) -> FramingProfile {
                let r = ZoomRules(config: controller.effectiveConfig)
                return .init(name: r.detector?.name ?? "vision", chain: r.chain, size: r.subjectSize, composition: r.composition)
            }
            let fallback = current(self)
            framingLearning = ViewerFramingLearning(library: library,
                profile: { [weak self] in self.map(current) ?? fallback }, source: { [weak self] in self?.session.entry?.url },
                capture: { [weak self] in
                    guard let self, let url = session.entry?.url, url == session.playlist?.current,
                          url.isFileURL, ArchivePath.split(url) == nil,
                          session.currentPages?.second == nil, session.appliesOrientation, let image = session.image,
                          session.entry?.pyramidIsSeeded == false, let stamp = session.entry?.sourceStamp else { throw FramingLearningError.capture }
                    let target = viewerView.settleForFramingReference()
                    let origin = FramingCaptureOrigin.forCapture(session.framingCaptureOrigin, source: url,
                        profile: current(self), shown: target)
                    let setup = effectiveConfig.detectorSetup, orientation = session.drawOrientation
                    return FramingCaptureRequest(origin: origin, target: target,
                        evidence: FramingEvidence(setup), expectedRevision: .init(bytes: Int64(stamp.size), modified: stamp.modified), boxes: { [referenceSubjects] in
                            await withCheckedContinuation { continuation in
                                referenceSubjects.requestFresh(url, image: image, orientation: orientation, applied: true,
                                    setup: setup) { continuation.resume(returning: $0) }
                            }
                        }, resumeAutomaticMode: session.smartZoom.mode != .off)
                }, apply: { [weak self] profile in
                    guard let self else { return }
                    var options = effectiveConfig.smartZoomOptions; options[profile.name] = profile.values
                    session.browse.forgetSizes(); session.browse.forgetLeft(); session.browse.followed = nil
                    setTabZoom("smart-zoom-options", Config.smartZoomOptionsText(options))
                }, reframe: { [weak self] in
                    guard let self, session.smartZoom.mode != .off, session.manualZoomPhoto != session.entry?.url else { return }
                    viewerView.frameSubjectNow()
                }, next: { [weak self] in _ = self?.viewerView.debugPerform(.next) },
                message: { [weak self] in self?.toast.show($0) }, stamp: { [weak self] in self?.session.entry?.sourceStamp },
                evidence: { [weak self] in FramingEvidence(self?.effectiveConfig.detectorSetup ?? DetectorSetup()) })
            framingLearning?.bindObjectFeedback(to: viewerView)
            folderSlots?.refreshObjectFeedbackBinding()
            framingLearning?.resumeForNext = { [weak self] behavior in self?.setSmartZoomMode(behavior == .auto ? .frame : .pan) }
            session.learnedFraming = { [weak self] input, boxes, _, behavior in
                guard let self else { return nil }
                return framingLearning?.predict(input: input, boxes: boxes,
                    evidence: FramingEvidence(effectiveConfig.detectorSetup), behavior: behavior)
            }
        }
    }
    @objc func undoFramingFeedback(_ sender: Any?) { framingLearning?.undoFeedback() }
    @objc func saveDetailCrop(_ sender: Any?) { framingLearning?.save(intent: .detail, advance: false) }
    @objc func saveOverviewCrop(_ sender: Any?) { framingLearning?.save(intent: .overview, advance: false) }
    @objc func saveDetailCropAndNext(_ sender: Any?) { framingLearning?.save(intent: .detail, advance: true) }
    @objc func saveOverviewCropAndNext(_ sender: Any?) { framingLearning?.save(intent: .overview, advance: true) }
    @objc func saveFramingReference(_ sender: Any?) {
        if let framingLearning { framingLearning.save(intent: framingLearning.intent, advance: false) }
    }
    @objc func showFramingLearning(_ sender: Any?) { framingLearning?.show() }
    private func openProfileEditor(creating: Bool, recipe: CameraRecipe? = nil) {
        if let editor = profileEditor { editor.window?.makeKeyAndOrderFront(nil); return }
        let rules = ZoomRules(config: effectiveConfig, editingProfile: true)
        guard let window else { return }
        let applyingToTab = !creating && rules.detector == nil
        let setup = effectiveConfig.detectorSetup
        var name = rules.detector?.name ?? (applyingToTab ? "Vision" : "custom")
        if creating {
            let stem = recipe.map { ($0.scene + "-" + $0.mood).lowercased() } ?? "custom"
            name = stem; var suffix = 2
            while setup.modes.contains(where: { $0.name == name }) { name = "\(stem)-\(suffix)"; suffix += 1 }
        }
        var draft = DetectorProfileDraft(name: name, chain: creating && recipe == nil ? [] : rules.chain)
        draft.size = rules.subjectSize; draft.composition = rules.composition
        recipe?.priorities?.apply(to: &draft.chain, options: &draft.composition)
        var categories = [SubjectKind]()
        for kind in (applyingToTab ? SubjectKind.vision : setup.kinds + SubjectKind.vision) where !categories.contains(kind) { categories.append(kind) }
        let editor = DetectorProfileEditor(draft: draft, categories: categories, creating: creating, applyingToTab: applyingToTab)
        editor.learn = { [weak self] in
            guard let self else { return }
            if let sheet = profileEditor?.window { self.window?.endSheet(sheet); profileEditor?.close() }
            showFramingLearning(nil)
        }
        profileEditor = editor
        folderSlots?.setSmartZoomEditing(true)
        editor.didClose = { [weak self] in
            self?.profileEditor = nil
            self?.folderSlots?.setSmartZoomEditing(false)
            self?.folderSlots?.refreshSmartZoom()
        }
        editor.save = { [weak self] draft, completion in
            guard let self, !smartZoomSaveInFlight else { completion(.failure(CocoaError(.userCancelled))); return }
            if applyingToTab {
                do {
                    let values = try draft.visionOverrides(in: effectiveConfig, mode: session.smartZoom.mode)
                    session.browse.forgetSizes()
                    setTabZoom(values)
                    viewerView.frameSubjectNow()
                    folderSlots?.refreshSmartZoom()
                    completion(.success(()))
                } catch { completion(.failure(error)) }
                return
            }
            smartZoomSaveInFlight = true
            let camera = effectiveConfig.profileCameraValues.merging(recipe?.values ?? [:]) { $1 }
            Task { [weak self] in
                do {
                    let setup = try await DetectorProfileFiles.edit(DetectorSetup.fileURL) {
                        try draft.writing(in: $0, creating: creating, camera: camera)
                    }
                    guard let self else { completion(.failure(CocoaError(.userCancelled))); return }
                    smartZoomSaveInFlight = false
                    clearSavedCameraEdits(camera, name: draft.normalizedName)
                    sceneDrafts[draft.normalizedName] = nil
                    priorityDrafts[draft.normalizedName] = nil
                    Settings.shared.adoptDetectorProfiles(setup)
                    var options = effectiveConfig.smartZoomOptions
                    if options.removeValue(forKey: draft.normalizedName) != nil {
                        let filtered = Config.smartZoomOptionsText(options)
                        if !sharingSetup, let folder { folderSettings.set("smart-zoom-options", filtered, for: folder) }
                        setTabZoom("smart-zoom-options", filtered)
                    }
                    session.browse.forgetSizes()
                    setDetector(draft.normalizedName, activate: false)
                    completion(.success(()))
                } catch { self?.smartZoomSaveInFlight = false; completion(.failure(error)) }
            }
        }
        if let sheet = editor.window { window.beginSheet(sheet) }
    }

    // MARK: Two-page keys (spread spec 2026-10-23)

    /// When `D` last turned two pages on (system uptime): a pair taken back within 2 s says why (`onSpreadRefusal`).
    private var spreadKeyTime: TimeInterval?

    /// `D`, `⇧D`, `⌥D`, as `L` / `⇧L`: without a photo there is no folder and they do nothing. `D` turns two pages on or
    /// off for the folder and `⌥D` shifts its pairs by a page (the folder's own values, even when they equal the
    /// inherited ones); `⇧D` saves the window's `spread` as loupe.conf's default. The session follows through
    /// `.folderSettingsChanged` (`updateEffectiveConfig` → `updateSpreadRules`).
    @discardableResult
    private func spreadKey(_ action: KeyAction) -> Bool {
        guard let folder else { return false }
        switch action {
        case .toggleSpread:
            let value = SpreadKeys.toggled(effectiveConfig)
            folderSettings.set(SpreadKeys.key, value, for: folder)   // the session follows at once
            spreadKeyTime = value == "yes" ? ProcessInfo.processInfo.systemUptime : nil
            toast.show(SpreadKeys.toast(on: value == "yes", refusal: session.spreadRefusal))
        case .saveSpread:
            saveAsDefault([SpreadKeys.key], from: folder, toast: SpreadKeys.savedToast(on: effectiveConfig.spread))
        case .shiftSpread:
            let value = SpreadKeys.toggledShift(effectiveConfig)
            folderSettings.set(SpreadKeys.shiftKey, value, for: folder)
            toast.show(SpreadKeys.toast(shift: value == "yes"))
        default:
            break
        }
        return true
    }

    // MARK: Pan indicator keys (M4b spec §5.4)

    /// `P`, `⇧P`: the session's mode for every window, and saved as the default; they need no photo.
    @discardableResult
    private func panIndicatorKey(_ action: KeyAction) -> Bool {
        let settings = Settings.shared
        switch action {
        case .cyclePanIndicators:
            settings.cyclePanIndicators()
            toast.show(PanIndicators.toast(for: settings.panIndicators))
        case .savePanIndicators:
            settings.savePanIndicators { [weak self] result in
                switch result {
                case .saved: self?.toast.show(PanIndicators.savedToast)
                case .failed: self?.showConfigWriteFailure()
                case .superseded: break
                }
            }
        default:
            break
        }
        return true
    }

    /// `S`: the next filter of the key the photo is drawn with at this zoom, recorded for `folder` (even when it equals
    /// the inherited value: the folder is pinned to it). The key is judged on the level the zoom needs, which the photo
    /// settles on, not on a coarser preview stretched meanwhile (that could say `upscale-high` for `upscale` at 200 %,
    /// or for `downscale` at fit): the toast names the filter of the sharp photo; the stats line says what is drawn.
    /// Nothing without a picture; at a nearest-neighbour zoom, which no filter key affects, it only says so. True when it
    /// switched the filter (the toggle haptic).
    private func cycleFilter(in folder: URL) -> Bool {
        guard let pyramid = session.image, pyramid.finestResidentLevel != nil else { return false }
        let scale = (session.zoomTarget ?? session.transform).scale   // the zoom a running animation settles on
        let level = TileGrid.level(forScale: scale, levelCount: pyramid.grid.levelCount)
        guard let key = ResampleSettings(config: effectiveConfig).activeKey(scale: scale, level: level) else {
            toast.show(ScalingKeys.toast(pixelArtPercent: effectiveConfig.pixelArtPercent))
            return false
        }
        let next = ScalingKeys.cycle(effectiveConfig, key: key)
        folderSettings.set(next.key, next.value, for: folder)
        toast.show(ScalingKeys.toast(key: next.key, setForFolder: next.value))
        return true
    }

    /// `⇧S` / `⇧A` / `⇧C` / `⇧V` / `⇧L`: the window's values of `keys` (its folder's own or inherited) into loupe.conf. They never change
    /// what the window draws (spec §4): `folder`'s own entry for a key goes only where the folder then gets the same
    /// value anyway, from an ancestor or the new loupe.conf (`ScalingKeys.keysToClear`); ancestors are never touched.
    /// A failed write changes nothing.
    /// `message` is the toast on success (the keys, by default).
    private func saveAsDefault(_ keys: [String], from folder: URL, toast message: String? = nil,
                               onSaved: (() -> Void)? = nil) {
        let config = effectiveConfig
        let values = Dictionary(uniqueKeysWithValues: keys.compactMap { key in config.text(forKey: key).map { (key, $0) } })
        let originalFolderValues = folderSettings.ownValues(for: folder)
        let originalTabValues = tabZoomValues
        Settings.shared.saveAsDefault(values) { [weak self] result in
            guard let self else { return }
            if result == .failed { showConfigWriteFailure() }
            guard result == .saved else { return }
            let own = folderSettings.ownValues(for: folder).filter { originalFolderValues[$0.key] == $0.value }
            let clear = ScalingKeys.keysToClear(saved: values, own: own,
                                                inheritedWithoutOwn: folderSettings.inheritedValues(for: folder))
            if !clear.isEmpty { folderSettings.clear(clear, for: folder) }
            // A later tab edit or folder change owns its own overrides.
            if self.folder == folder {
                let clearTab = keys.filter { tabZoomValues[$0] != nil && tabZoomValues[$0] == originalTabValues[$0] }
                for key in clearTab { tabZoomValues[key] = nil }
                if !clearTab.isEmpty { updateEffectiveConfig() }
            }
            onSaved?()
            toast.show(message ?? ScalingKeys.toast(savedAsDefault: keys))
        }
    }

    func showConfigWriteFailure() {
        toast.show(ScalingKeys.couldNotSave)
    }

    /// 70 % of the main screen's visible area, centred (`center()` places it afterwards).
    private static func initialFrame() -> NSRect {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSRect(x: screen.minX, y: screen.minY, width: (screen.width * 0.7).rounded(), height: (screen.height * 0.7).rounded())
    }
}

/// The window's content view; it tells the window controller when it lays out (a resize, full screen), so the info
/// panel, which is placed by frame rather than by constraints, keeps to its corner.
/// The viewer's window. It offers every key press to `onKeyDown` before any view sees it (true: taken), so a key Home's
/// grid would take as the first letter of a name can be the window's (`ViewerWindowController.windowKey`). A view's
/// `performKeyEquivalent` is no place for that: AppKit offers it only keys with ⌘ or ⌃.
private final class ViewerWindow: NSWindow {
    #if DEBUG
    // Like RevealTestWindow, allow the event replay to run without stealing desktop focus.
    var replayKeyWindow = false
    override var isKeyWindow: Bool { replayKeyWindow || super.isKeyWindow }
    #endif
    var tabOverview: (() -> TabOverviewController?)?
    private var escapeHeld = false
    var onCancelCoverageDrag: (() -> Bool)?
    var onKeyDown: ((NSEvent) -> Bool)?
    var onViewerInput: ((NSEvent) -> Bool)?
    var onPhotoShowInput: (() -> Void)?
    var onFileViewKey: ((NSEvent) -> Bool)?

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        if let overview = tabOverview?(), !overview.allowsFirstResponder(responder) { return false }
        return super.makeFirstResponder(responder)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isOwnedEscapeRepeat(event) { return true }
        if tabOverview?() != nil { return super.performKeyEquivalent(with: event) }
        pausePhotoShow(for: event)
        if cancelCoverageDrag(with: event) { return true }
        if onFileViewKey?(event) == true { return true }
        if onViewerInput?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if isOwnedEscapeRepeat(event) { return }
        if let overview = tabOverview?() {
            if !overview.handle(event) {
                super.sendEvent(event)
            } else if event.type == .keyDown, event.keyCode == 53, tabOverview?() == nil {
                escapeHeld = true
            }
            return
        }
        if event.type == .scrollWheel, let controller = windowController as? ViewerWindowController,
           controller.scrollMissionTabs(event) { return }
        if (event.type == .otherMouseDown || event.type == .otherMouseUp),
           (event.buttonNumber == 3 || event.buttonNumber == 4),
           let controller = windowController as? ViewerWindowController,
           controller.isShowingHome, controller.directFolder?.location == LibraryPage.location,
           MouseButtons.shared.otherMouse(event, down: event.type == .otherMouseDown) { return }
        if let controller = windowController as? ViewerWindowController {
            switch controller.routeLabelsInput(event) {
            case .drag: return
            case .controls: super.sendEvent(event); return
            case .other: break
            }
        }
        if event.type == .leftMouseDown {
            if MissionTitleAction.handle(event, in: self) { return }
            if MissionTitleAction.canDrag(event, in: self) {
                performDrag(with: event)
                return
            }
        }
        pausePhotoShow(for: event)
        if cancelCoverageDrag(with: event) { return }
        if onFileViewKey?(event) == true { return }
        if onViewerInput?(event) == true { return }
        if event.type == .keyDown, onKeyDown?(event) == true { return }
        super.sendEvent(event)
    }

    private func pausePhotoShow(for event: NSEvent) {
        switch event.type {
        case .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .smartMagnify, .beginGesture:
            onPhotoShowInput?()
        case .scrollWheel, .magnify, .rotate, .swipe:
            guard event.momentumPhase.isEmpty, event.phase.isDisjoint(with: [.ended, .cancelled, .mayBegin]) else { return }
            onPhotoShowInput?()
        default: break
        }
    }

    private func cancelCoverageDrag(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.keyCode == 53,
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
              onCancelCoverageDrag?() == true else { return false }
        escapeHeld = true
        return true
    }

    private func isOwnedEscapeRepeat(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown || event.type == .keyUp, event.keyCode == 53 else { return false }
        if event.type == .keyDown, event.isARepeat { return escapeHeld }
        escapeHeld = false
        return false
    }
}

private final class ViewerContainerView: NSView {
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }
}

/// Only ordinary clicks compete for the current viewer. Explicit tab and window opens finish independently.
@MainActor final class RecentCardOpens {
    private var current: Task<Void, Never>?
    private var currentKey: UUID?

    func cancel() {
        current?.cancel()
        current = nil
        currentKey = nil
    }

    @discardableResult
    func submit<Plan>(inCurrentTab: Bool, coalescing key: UUID? = nil, resolve: @escaping @MainActor () async -> Plan,
                      deliver: @escaping @MainActor (Plan) -> Void) -> Task<Void, Never> {
        if inCurrentTab {
            if let key, currentKey == key, let current { return current }
            cancel()
        }
        let task = Task {
            guard !Task.isCancelled else { return }
            let plan = await resolve()
            guard !Task.isCancelled else { return }
            if inCurrentTab {
                current = nil
                currentKey = nil
            }
            deliver(plan)
        }
        if inCurrentTab {
            current = task
            currentKey = key
        }
        return task
    }
}
