import AppKit
import LoupeCore
import LoupeRender
import MouseClient
import MouseContract
import QuartzCore
import UniformTypeIdentifiers

/// The photo surface: an `NSView` backed by a `CAMetalLayer` that a `RenderLoop` draws into off the
/// main thread. The view keeps the layer's drawable size and the session's view size equal (both in
/// physical pixels), and forwards every session change to the render loop.
///
/// Input (spec §8, M1 subset) lands here and is turned into `ViewTransform` changes in physical
/// pixels: trackpad scroll, drag and pinch move the picture, the mouse wheel and the keys step through
/// the folder; a three-finger horizontal swipe does too; the right button held and dragged vertically
/// zooms; a horizontal scroll with a button held steps to the next or previous folder (`FolderScrollGesture`).
/// Releasing a left-button drag glides on (`DragInertia`, `drag-inertia`), and so does the right-button zoom if
/// `rmb-zoom-inertia` is on (`ZoomInertia`). With `rubber-band`, a pan held past an image edge stretches and a release
/// or a glide into the edge springs back (`PanRubber`, M4a spec §2.1). Pinch and right-button zoom halt at
/// the configured zoom stops (`ZoomStopGesture`, spec §8.4); with `zoom-rubber-band` they stretch past the zoom limits
/// and spring back on release (M4b spec §3). Zoom keys and smart zoom animate (`ZoomAnimation`, `zoom-animation`, M4b
/// spec §2). Each change goes through `session.transform`, whose `onChange` reaches the render loop.
@MainActor final class ViewerView: NSView {
    let session: ViewerSession
    private var renderLoop: RenderLoop!
    lazy var neighbors = NeighborOverview(self)
    func neighborFrame(_ frame: GridFrame61) { renderLoop.grid61(frame, browser: false) }
    func browser62(_ showing:Bool) {
        if showing && NeighborOverview.enabled { neighbors.cancel() }
        if showing, inertiaLink != nil || cinematic.visit != nil || montagePlaying { stopInertiaAtZoomTarget() }
        renderLoop.browser62(showing)
    }
    func finishReturn62(_ frame: GridFrame61) {
        gridOpening = nil
        renderLoop.finishReturn62(frame)
    }
    func grid61(_ frame:GridFrame61) {renderLoop.grid61(frame)}
    func removeGrid61(_ owner:UUID) {renderLoop.removeGrid61(owner)}
    private static let baselineReturn = CommandLine.arguments.contains("--native-folder-bench") &&
        ProcessInfo.processInfo.environment["LOUPE_RETURN_BASELINE"] == "1"

    private weak var gridOpening: Opening58?
    func openScene(_ opening: Opening58?) {
        gridOpening = opening
        let clock = opening?.reverse62 != nil && !Self.baselineReturn
            ? displayLink(target: renderLoop!, selector: #selector(RenderLoop.tickReturn(_:))) : nil
        renderLoop.openScene(opening, clock: clock)
    }
    var zoomVisitChanged: (() -> Void)?
    var zoomPrepared: ((URL) -> Void)?
    var zoomReceipt: (URL, RenderLoop.PhotoPresentationRequest)? {
        didSet {
            if let previous = oldValue?.1, previous !== zoomReceipt?.1 {
                renderLoop.cancelPhotoPresentation(previous)
            }
            photoShowPresentationNeedsUpdate = true
        }
    }

    /// The pan position pills, drawn over the window's content rather than in this view's frames: the window controller
    /// puts the view in its container (`PanIndicatorsView`); this view hands it what it hands the render loop.
    let panIndicatorsView = PanIndicatorsView()
    /// Show Subjects (`⇧G`): over the picture, in this view's frame; the window controller turns it on and feeds it.
    let subjectOverlayView = SubjectOverlayView()
    /// What was last handed to the render loop, so session changes that do not affect the picture
    /// (a load starting, the playlist arriving) do not wake the display link for an identical frame.
    let neuralUpscale = ViewerUpscale()
    private weak var shownUpscaleImage: TiledImage?
    private weak var shownCompanionUpscale: TiledImage?
    private var companionAtFit = false
    private var companionPrefersUpscale = false
    private weak var shownLeadUpscale: TiledImage?
    var upscaleStatus: ImageStatus.Upscale? {
        if contextOwner != nil {
            return neuralUpscale.imageStatus(displaying: shownLeadUpscale, orientation: neuralUpscale.leadOrientation)
        }
        let displayed = showedUpscaleAtFit || showedNeuralUpscale
        return neuralUpscale.imageStatus(displaying: displayed ? shownUpscaleImage : nil,
                                         orientation: session.drawOrientation)
    }
    private var showedNeuralUpscale = false
    private var showedUpscaleAtFit = false
    private var permitsUpscale = true
    private var activeForUpscale = false
    private var visibleForUpscale = false
    private var shownImage: TiledImage?
    /// The photo `shownImage` is of (`session.entry`'s URL), nil without an image: a new image of the same photo (the
    /// decoded pyramid replacing a seeded thumbnail) is not a new photo (`imageDidChange`).
    private var shownPhoto: URL?
    private let historyClient = UUID()
    private let historyVisibility = FileViewVisibility()
    private var didTearDown = false
    private var didStopFileViewHistory = false
    var canRecordFileViews: () -> Bool = { true }
    private var historyWasVisible = false
    private var viewReceipts: [URL: FileViewReceipt] = [:]
    private var fileViewVisits: [URL: FileViewVisit] = [:]
    /// `shownImage.revision` when handed over: a level arriving in (or evicted from) the same image redraws.
    private var shownRevision: Int?
    private var shownTransform: ViewTransform?
    /// The orientation `shownImage` was handed over with (`ViewerSession.drawOrientation`): `exif-orientation` toggled
    /// on a photo whose size it keeps (a half turn, a mirror) redraws.
    private var shownOrientation: ImageOrientation?
    /// The colour cube handed over with `shownImage`, and the fade into it (`ShownColor`); nil while no image is shown.
    private var shownColor: ShownColor<ColorLUT>?
    /// The same of the pair's other page (`session.companionImage`), and where the pages sit (`session.shownLayout`).
    private var shownCompanion: TiledImage?
    private var shownCompanionRevision: Int?
    private var shownCompanionOrientation: ImageOrientation?
    private var shownCompanionColor: ShownColor<ColorLUT>?
    private var shownLayout: SpreadLayout?
    /// The page of a pair under the pointer (0 the first in reading order, 1 the second), nil outside the pages or for
    /// one page: the info panel is about it (`onPointerPageChanged`).
    private(set) var pointerPage: Int?
    var onPointerPageChanged: (() -> Void)?
    /// Where the pointer last was over the view (view pixels), nil since it left: a pair laid out anew or moved under a
    /// still pointer finds its page from here.
    private var lastPointer: CGPoint?
    /// `d`, `⇧D`, `⌥D` pressed (`toggleSpread`, `saveSpread`, `shiftSpread`); the window controller owns the folder's
    /// spread values.
    var onSpreadKey: ((KeyAction) -> Bool)?
    /// `i` pressed; the window controller owns the stats bar.
    var onToggleStats: (() -> Void)?
    var onDoubleTapStatus: (() -> Void)?
    var onShowToolbar: ((Bool) -> Void)?
    var onShowStrip: ((Bool) -> Void)?
    var onToggleToolbarPin: (() -> Void)?
    /// `t` pressed; the window controller owns the thumbnail strip.
    var onToggleStrip: (() -> Void)?
    var onToggleStripPlacement: (() -> Void)?
    /// `?` pressed, or a key pressed while the sheet is open; the window controller owns the cheat sheet.
    var onToggleCheatSheet: (() -> Void)?
    /// `s`, `⇧S`, `a`, `⇧A` pressed (`cycleFilter`, `saveFilters`, `toggleAntiring`, `saveAntiring`); the window
    /// controller owns the folder's scaling values. It answers whether the key did anything (false without a photo), as
    /// do the colour, zoom and pan indicator keys below: a toggle that did nothing gets no haptic.
    var onScalingKey: ((KeyAction) -> Bool)?
    /// `c`, `⇧C`, `v`, `⇧V` pressed (`toggleAutoColor`, `saveAutoColor`, `toggleVibrance`, `saveVibrance`); the window
    /// controller owns the folder's colour values.
    var onColourKey: ((KeyAction) -> Bool)?
    /// Global output grain; the controller owns persistence and its OSD.
    var onRendererWarning: ((String) -> Void)?
    var onEffectKey: ((KeyAction) -> Bool)?
    private var feedbackMenuTask: Task<Void, Never>?
    var onFramingFeedbackMenu: ((CGPoint?) async -> NSMenu?)?
    /// An optional action supplied by a feature for a completed plain right click.
    var onRightClick: ((NSEvent) -> Void)?
    /// `l`, `⇧L` and other zoom actions; the controller owns folder settings.
    var onZoomKey: ((KeyAction) -> Bool)?
    /// `p`, `⇧P` pressed (`cyclePanIndicators`, `savePanIndicators`); the window controller tells `Settings` and toasts.
    var onPanIndicatorKey: ((KeyAction) -> Bool)?
    /// `toggle-info-panel` (an input.conf key or a mouse button); the window controller owns the info panel (⌘I).
    var onToggleInfoPanel: (() -> Void)?
    /// `⇧G`: Show Subjects on or off (the window controller).
    var onToggleSubjects: (() -> Void)?
    /// `new-tab`, `new-window`, `close-tab`, `next-tab`, `previous-tab` (an input.conf key or a mouse button); the window
    /// controller does what its menu items do.
    var onTabAction: ((KeyAction) -> Void)?
    var onUnseenNavigation: ((PhotoProgress.UnseenDirection) -> Bool)?
    /// Home is over the picture: no hand cursor from here (this view's tracking area hears moves under it too).
    var isCovered: () -> Bool = { false }
    /// An `add <key> <step>` binding fired (input.conf): the folder value `key` changes by `step` × `steps` (a key press
    /// and each of its repeats is one step; a wheel or a move may give several). The window controller owns the
    /// folder's values.
    var onAdjust: ((String, Double, Int) -> Void)?
    var isCheatSheetOpen: () -> Bool = { false }
    /// The effective input map may explicitly bind Space to Next, even though its action matches the built-in.
    var usesDefaultLongImageSpace: () -> Bool = { true }
    /// Other surfaces that share the window and can take over its navigation.
    var isLongImageInputBlocked: () -> Bool = { false }
    /// A hold that reached the reading edge may not cross it. A fresh press re-arms the route.
    private var longImageRepeatAtEdge: Bool?
    /// The key that closed the cheat sheet, while it is held: its auto-repeat must not go on to act (an arrow would
    /// step photos right after the sheet went).
    /// Cursor position (view pixels) at the previous drag event; nil outside a drag.
    private var dragPoint: CGPoint?
    /// The transform when the left button went down, for a folder step to put back what the drag did.
    private var dragStart: ViewTransform?
    /// Whether the thumbnail strip holds a press of its own (scrub, resize); the window controller owns the strip.
    var isStripPressed: () -> Bool = { false }
    /// Right-button zoom in progress (nil outside one), with the press point and whether the cursor has
    /// travelled far enough to count as a drag rather than a click.
    private var rmbZoom: RMBZoom?
    private var rightPressWasPlaying = false
    private var rmbPress: CGPoint?
    private var rmbDragging = false
    private var rmbAxis = GestureAxisLock()
    private var scrollAxis = GestureAxisLock()
    private var scrollButtons = 0
    private var scrollModifiers: NSEvent.ModifierFlags?
    /// Zoom stops for the right-button zoom in progress, made at the press.
    var zoomStopMode = Settings.shared.config.zoomStopMode {
        didSet {
            guard zoomStopMode != oldValue else { return }
            resetContinuousZoom()
            if zoomCoast != nil { stopInertia() }
            if session.transform.stretch != nil { springBackZoom() }
        }
    }

    private var activeZoomStops: [ZoomStop] {
        zoomStopMode == .off ? [] : Settings.shared.config.zoomStops
    }

    private var rmbStops: ZoomStopGesture?
    /// Release velocity of the right-button zoom (doublings/s), and where the drag ended (cumulative travel, points).
    private var rmbVelocity = ZoomVelocityTracker()
    private var rmbDy = 0.0
    /// The mouse's haptics for the right-button zoom (its drag, then its coast); new at each right press.
    private var rmbBumps = ZoomBumps()
    /// Pinch in progress (phase began → ended): the stop rules, the scale the fingers alone ask for
    /// (accumulated from the gesture's start, so motion absorbed at a stop does not drift), and the
    /// transform it last set, to notice anything else changing the zoom meanwhile.
    private var pinch: Pinch?
    private var montagePinch: MontageZoomGesture?
    /// The thumb wheel's zoom gesture (`thumbWheelZoom`) and the transform it last showed.
    private var thumbZoom: (zoom: ThumbZoom, last: ViewTransform)?
    private var montageThumbZoom: (gesture:MontageZoomGesture, zoom:ThumbZoom)?
    private struct Pinch { var stops: ZoomStopGesture; var proposed: Double; var last: ViewTransform; var bumps = ZoomBumps() }
    /// A gesture zooming in towards the subject brings it to the centre (`zoom-anchor-center`, `SubjectCentring`): its
    /// image point, where it was on screen and the scale at the gesture's start, the framing's scale.
    private struct Centring { var image: CGPoint; var start: CGPoint; var startScale: Double; var target: Double }
    private var rmbCentring: Centring?
    /// Three-finger swipe recogniser, fed from raw touches (see "Three-finger swipe" below).
    private var threeFingerSwipe = ThreeFingerSwipe(allowsReversal: true)
    private var playbackThreeFingerSwipe = ThreeFingerSwipe(allowsReversal: true)
    /// Fingers on the trackpad right now (from the touch events), and the scroll filter that uses it: it
    /// stops a three-finger swipe from panning, and remembers where the picture was when the current
    /// scroll gesture began so the swipe can undo what the two earlier fingers already did.
    private var touchCount = 0
    private var primaryClickGestures = PrimaryClickGestures()
    private struct HeldTrackpadSwipe {
        enum Input { case touches, scroll }
        let button: Int
        var input: Input?
        var touches = ThreeFingerSwipe(allowsReversal: true)
        var travel = CGVector.zero
        var reversal: ThreeFingerSwipe.HorizontalReversal?
    }
    private var heldTrackpadSwipe: HeldTrackpadSwipe?
    private var trackpadButton: Int?
    private var ignoreTouchesUntilLift = false
    private var panFingerSign = 1.0
    private var scrollGuard = ScrollGestureGuard<ScrollStart>()
    private var longImageScroll = LongImageScrollOwnership()
    private var subjectPan = SubjectPanController()
    /// Cached boxes for the displayed source revision. Missing targets leave the gesture free.
    var subjectPanBoxes: (URL, TiledImage) -> SubjectBoxes? = { _, _ in nil }
    var subjectPanEnabled = false {
        didSet {
            guard subjectPanEnabled != oldValue else { return }
            cancelSubjectPan()
            subjectPan = SubjectPanController()
            setAccessibilityElement(subjectPanEnabled)
            if subjectPanEnabled {
                setAccessibilityRole(.image)
                setAccessibilityLabel("Photo")
            }
        }
    }
    private struct ScrollStart { var center: CGPoint; var mode: ZoomMode }
    /// Left-drag release velocity (fed in `mouseDown`/`mouseDragged`) and the glide that follows it. The
    /// display link exists only while a coast runs, so an idle viewer costs nothing.
    private var dragVelocity = DragVelocityTracker()
    private var coast: InertiaCoast?
    /// The zoom glide after a right-button release (`rmb-zoom-inertia`); shares the pan coast's display link,
    /// and the two never run together (every press and input stops both).
    private var zoomCoast: RMBZoomCoast?
    /// A zoom key, smart zoom or the zoom rubber band's spring-back playing out (M4b spec §2); shares the coast's display
    /// link and runs alone (`animateZoom` stops the other motions, every gesture stops it). `session.zoomTarget` is its
    /// `to` while it runs; a target the session changed (`settleZoom`) means it is over. `zoomFrames` counts its frames
    /// for the debug log.
    private var zoomAnimation: ZoomAnimation?
    private var zoomFlight: ZoomFlight?
    private var inertialFlight: InertialFlight?
    private var lastInertialPresentation: CFTimeInterval = 0
    private var zoomFrames = 0
    private var inertiaLink: CADisplayLink?
    private var inertiaLastTimestamp: CFTimeInterval?
    /// The rubber-band edge (`rubber-band`): the stretch of a pan held past an image edge and the spring back. It runs
    /// on the coast's display link; only the trackpad pan, the left-button drag and their glides go through it.
    private var rubber = PanRubber(enabled: true)
    /// Notched-wheel limiter: one photo step per display frame, and none until the last step's photo is on screen
    /// as `wheel-step` asks (fed in `sessionDidChange`). Its display link is created on the first notch and paused
    /// whenever a frame passes without one, so an idle wheel costs nothing.
    private var wheelGate = StepGate()
    private var wheelLink: CADisplayLink?
    /// The keyboard's previous / next, fresh presses and auto-repeats alike: no per-frame limit (a held key always
    /// stepped at the repeat rate), but none until the last step's photo is on screen as `key-step` asks. Separate
    /// from the wheel's gate, so neither holds the other.
    private var keyGate = StepGate(oncePerFrame: false)
    private var photoTransitionCadence = PhotoTransitionPolicy.Cadence()
    private var pendingPhotoReplacement: PhotoTransitionIntent?
    private struct MontageDrag {
        var zoomVelocity = ZoomVelocityTracker()
        enum Axis { case time, zoom }
        let url: URL
        let start: CGPoint
        var last: CGPoint
        var timestamp: Double
        var axis: Axis?
        var speed = 1.0
        var zoom: MontageZoomGesture?
    }
    private var montageDrag: MontageDrag?
    private var photoDrag: PhotoScrubGesture?
    private var photoScrub: PhotoScrub?
    private var scrubReturn: Task<Void, Never>?
    private var layoutDrag = false

    private func trackPhotoScrub(_ event: NSEvent) -> Bool {
        guard var gesture = photoDrag else { return false }
        let point = convert(event.locationInWindow, from: nil)
        let action = gesture.move(to: CGPoint(x: point.x, y: -point.y), layout: session.smartZoom.mode != .off && montageOptions.panels != 1)
        photoDrag = gesture
        switch action {
        case .pending: return true
        case .zoom: return layoutDrag
        case .layout(let delta):
            layoutDrag = true
            MouseButtons.shared.claimRightDrag()
            if delta != 0 {
                montage.rebuild(play: false, layoutDelta: delta)
                sessionDidChange()
            }
            return true
        case .scrub(let direction, let fraction):
            MouseButtons.shared.claimRightDrag()
            if let photoScrub {
                guard session.ownsPhotoScrub(photoScrub) else { return true }
                photoScrub.set(fraction)
                renderLoop.photoScrubChanged(photoScrub)
                return true
            }
            guard canRoutePhotoTransition, !folderScroll.hasFired, !reducePhotoMotion,
                  RenderLoop.allowsPhotoTransitions else { return true }
            let config = tunedTransition
            guard config.style != .instant && config.durationMS > 0 else { return true }
            onPhotoShowInput?()
            renderLoop.setPhotoTransitionStyle(config.style)
            let scrub = PhotoScrub(fraction: fraction)
            let step = PhotoTransitionIntent.Step(source: .mouseButton, configuration: config,
                                                  timestamp: event.timestamp, scrub: scrub)
            if session.beginPhotoScrub(direction, transition: step) {
                photoScrub = scrub
            }
            return true
        }
    }

    private func finishPhotoScrub(_ scrub: PhotoScrub, cancel: Bool) {
        guard session.ownsPhotoScrub(scrub) else { return }
        let value = scrub.fraction
        if !cancel && value >= 0.5 {
            scrub.release()
            renderLoop.photoScrubChanged(scrub)
            return
        }
        guard value > 0, !cancel, canRoutePhotoTransition, !reducePhotoMotion else {
            session.undoPhotoScrub(scrub)
            return
        }
        // Only the short snap-back uses a task. Held gestures wake solely on pointer movement.
        let started = CACurrentMediaTime()
        let duration = min(0.18, value * Double(photoTransitionConfiguration.durationMS) / 1000)
        scrubReturn?.cancel()
        scrubReturn = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, session.ownsPhotoScrub(scrub) else { return }
                let t = min(1, (CACurrentMediaTime() - started) / max(0.001, duration))
                scrub.set(value * (1-t) * (1-t))
                renderLoop.photoScrubChanged(scrub)
                if t >= 1 || !canRoutePhotoTransition { session.undoPhotoScrub(scrub); return }
                do { try await Task.sleep(for: .milliseconds(8)) } catch { return }
            }
        }
    }

    private var panelPan: CGPoint?
    private var panelCoast: PanelCoast?
    private let montage = MontagePlayback()
    private var montageVisit: CinematicController.Visit?
    private var explicitMontage: URL?
    var benchPanelRects: [CGRect] { montage.frame?.panels.map(\.rect) ?? [] }
    var montageAnalysisSummary: String? { montage.analysisSummary }
    var montageOptions = MontageOptions.load(from: Settings.effectPreferences) {
        didSet {
            guard oldValue != montageOptions else { return }
            if oldValue.flow != montageOptions.flow { singlePlayback = nil }
            let profileChanged = oldValue.context != montageOptions.context
            if profileChanged { eventIndex.reset() }
            contextCanvas?.update(montageOptions,profileChanged:profileChanged)
            session.smartZoomMagnification = montageOptions.tuning.zoom
            session.cameraContextEnabled = montageOptions.context
            if oldValue.tuning != montageOptions.tuning && !usesMontage {
                if oldValue.tuning.zoom != montageOptions.tuning.zoom, session.smartZoom.mode == .frame,
                   let url = session.entry?.url, let boxes = session.subjectBoxes(url),
                   let target = session.smartFraming(url, shown: session.transform, boxes: boxes) {
                    animateZoom(to: target)
                }
                return
            }
            if oldValue.panels != montageOptions.panels { explicitMontage = nil }
            if cinematic.visit != nil { cancelCinematicRoute() }
            if !usesMontage { montage.reset() }
            sessionDidChange()
        }
    }
    var montagePlaying: Bool { montage.playing || montage.pending }
    var cameraPlaying: Bool { contextCanvas?.playing ?? (montagePlaying || cinematic.visit != nil) }
    private var cinemaEnabled: Bool { !contextSettings.isClassic && cinematicConfiguration.enabled && session.smartZoom.mode != .off }
    var contextCinemaEnabled: Bool { cinemaEnabled && !reducePhotoMotion }
    var contextMotionAllowed: Bool { contextCinemaEnabled }
    private var activeMontageOptions: MontageOptions {
        var options = montageOptions
        if session.smartZoom.mode == .off || !cinematicConfiguration.enabled { options.flow = false }
        return options
    }

    var usesMontage: Bool {
        guard !contextSettings.isClassic else { return false }
        return (directorEnabled && contextSettings.mode == 0 && contextSettings.detail.explores
            && session.smartZoom.mode != .off) || montageOptions.panels != 1 || activeMontageOptions.flow || (cinemaEnabled && explicitMontage != nil)
    }

    func regenerateLayout() {
        if panelCoast != nil { stopInertiaLink() }
        if let contextCanvas { contextCanvas.newLayout(); return }
        montage.rebuild(play: montagePlaying, advance: true)
        sessionDidChange()
    }

    private var ballDelta = CGPoint.zero
    private var ballLink: CADisplayLink?
    private var ballZoom: TrackballZoom?
    private var ballOwner: URL?
    private var ballCell: MontageZoomGesture?
    private var ballPhoto: ViewTransform?
    private var ballAnchor = CGPoint.zero
    private var ballGlobal = false
    private var ballPublishing = false

    func cancelTrackballFrames() {
        ballPublishing = false
        ballLink?.invalidate()
        ballLink = nil
        ballDelta = .zero
        ballZoom = nil
        ballCell = nil
        ballOwner = nil
        ballPhoto = nil
    }

    private func wakeTrackball() {
        guard ballLink == nil else { return }
        ballOwner = session.entry?.url
        let link = displayLink(target: DisplayLinkTarget { [weak self] in self?.trackballFrame($0) },
                               selector: #selector(DisplayLinkTarget.tick(_:)))
        ballLink = link
        link.add(to:.main, forMode:.common)
    }

    func trackballPan(_ sample: PointingMotionSample) {
        guard !isCheatSheetOpen(), session.entry?.url == session.playlist?.current else { return }
        // Game Controller supplies positive Y upward. Keep fractional physical pixels.
        if ballLink == nil {
            stopInertia()
            cancelSubjectPan()
            invalidateSmartZoomRequest()
            session.cancelPhotoTransition()
            if montage.playing { montage.pause() }
        }
        let gain = Settings.shared.config.trackballPanSpeed
        ballDelta.x += sample.x * gain
        ballDelta.y -= sample.y * gain
        wakeTrackball()
    }

    private var displayedMontage: MontageFrame? {
        if let contextCanvas { return contextCanvas.displayedFrame }
        return montage.frame
    }

    private func canvasPoint(_ point: CGPoint) -> CGPoint {
        displayedMontage?.canvas?.imagePoint(forView:point) ?? point
    }

    var onTrackballRing: ((Int, TimeInterval, Bool) -> Void)?
    var trackballCaptured = false
    func trackballTurn(_ direction: Int, at time: TimeInterval) {
        guard !isCheatSheetOpen(), session.entry?.url == session.playlist?.current else { return }
        let config = Settings.shared.config
        let global = trackballCaptured
        let canvas = global ? displayedMontage?.canvasView(size:session.transform.viewSize) : nil
        let view = canvas ?? session.transform
        let point = global ? CGPoint(x:view.viewSize.width/2, y:view.viewSize.height/2) : cursorOrCentre()
        let panels = canvas == nil && (contextCanvas != nil || montage.frame != nil)
        let hit = panels ? panelZoom.zoomPanel(at:point) : nil
        if panels && hit == nil { return }
        if ballZoom == nil || ballOwner != session.entry?.url || global != ballGlobal ||
            ballCell?.panel != hit?.0.rect || ballCell?.owner != hit?.1 ||
            (panels ? ballCell?.viewSize != view.viewSize : ballPhoto != view) ||
            time - (ballZoom?.lastReport ?? time) > 0.4 {
            stopInertia()
            cancelSubjectPan()
            invalidateSmartZoomRequest()
            session.noteManualZoom()
            if montage.playing { montage.pause() }
            ballGlobal = global
            ballCell = panels ? beginMontageZoom(at:point,timestamp:time) : nil
            guard !panels || ballCell != nil else { return }
            ballPhoto = view
            ballZoom = TrackballZoom(view: view, cell: ballCell, stops: activeZoomStops,
                                     fixed: zoomStopMode == .fixed, breakaway: config.zoomStopBreakaway,
                                     time: time, mode: config.thumbZoomStops)
        }
        ballAnchor = point
        // Measured ring resolution is approximately 52 reports per revolution.
        let amount = Double(direction) * config.trackballZoomSpeed / 52
        switch ballZoom?.turn(config.thumbZoomInvert ? -amount : amount, at:time) {
        case .limit: MouseHaptics.shared.limit()
        case .stop: MouseHaptics.shared.zoomStop()
        case nil: break
        }
        wakeTrackball()
    }

    private func trackballFrame(_ link: CADisplayLink) {
        guard link === ballLink, !didTearDown, window?.isKeyWindow == true, !isCovered(),
              !isHiddenOrHasHiddenAncestor, !isCheatSheetOpen(), window?.attachedSheet == nil,
              ballOwner == session.entry?.url, ballOwner == session.playlist?.current else {
            cancelTrackballFrames()
            return
        }
        let delta = ballDelta
        ballDelta = .zero
        let previous = ballZoom?.shown
        ballZoom?.advance(to:link.targetTimestamp, immediate:reducePhotoMotion)
        let zooming = ballZoom?.shown != previous
        if delta != .zero { session.noteManualPan() }
        if contextCanvas != nil || montage.frame != nil {
            if trackballCaptured, var canvas = displayedMontage?.canvasView(size:session.transform.viewSize) {
                if zooming, let zoom = ballZoom {
                    guard ballGlobal, ballCell == nil, ballPhoto == canvas else { cancelTrackballFrames(); return }
                    canvas = canvas.zoomed(toScale:zoom.shown, anchor:ballAnchor)
                    if !zoom.moving { canvas = canvas.withFitMode(for:zoom.stop) }
                }
                if delta != .zero { canvas = canvas.panned(by:CGVector(dx:delta.x,dy:delta.y)) }
                ballPhoto = canvas
                if delta != .zero || zooming {
                    if let contextCanvas { contextCanvas.setCanvas(canvas) }
                    else { montage.setCanvas(canvas) }
                }
            } else {
                if zooming, let zoom = ballZoom {
                    guard var cell = ballCell, panelZoom.applyZoomScale(&cell,scale:zoom.shown) else {
                        cancelTrackballFrames()
                        return
                    }
                    ballCell = cell
                }
                if delta != .zero, let rect = displayedMontage?.panels.first?.rect {
                    panelZoom.adjust(at:CGPoint(x:rect.midX,y:rect.midY),delta:delta,factor:1)
                }
            }
            if contextCanvas == nil && (delta != .zero || zooming) { sessionDidChange() }
        } else {
            var next = session.transform
            if zooming, let zoom = ballZoom {
                guard ballCell == nil, ballPhoto == next else { cancelTrackballFrames(); return }
                next = next.zoomed(toScale:zoom.shown, anchor:ballAnchor)
                if !zoom.moving { next = next.withFitMode(for:zoom.stop) }
            }
            if delta != .zero { next = next.panned(by:CGVector(dx:delta.x,dy:delta.y)) }
            ballPhoto = next
            if next != session.transform {
                ballPublishing = true
                session.applyMotionFrame(next)
            }
        }
        if delta == .zero && ballZoom?.moving != true {
            link.invalidate()
            ballLink = nil
            if ballPublishing {
                ballPublishing = false
                session.finishMotion(at:session.transform)
            }
        }
    }

    private var timeInput: CameraMotionInput?
    private var timeOwner: URL?
    var timeScrubbing: Bool { timeInput != nil }

    func startTimeScrub(source: String, profile: PointingProfile = .empty) -> Bool {
        guard contextCinemaEnabled, let url = session.entry?.url,
              let input = CameraMotionInput(source: source, profile: profile) else { return false }
        if let contextCanvas {
            contextCanvas.pause()
        } else {
            guard canPreviewCinematicRoute || montage.timeline else { return false }
            if !montage.timeline { playMontage(advance: false) }
            guard montage.timeline else { return false }
            montage.pause()
        }
        guard input.start(move: { [weak self] seconds in
            guard let self else { return }
            guard contextCinemaEnabled, window?.isKeyWindow == true, session.entry?.url == timeOwner else {
                stopTimeScrub()
                return
            }
            if let contextCanvas { contextCanvas.scrub(seconds) }
            else { montage.seek(seconds) }
            sessionDidChange()
        }, stop: { [weak self] in self?.stopTimeScrub() }) else { return false }
        timeOwner = url
        timeInput = input
        return true
    }

    func holdTimeScrub(_ held: Bool) { timeInput?.hold(held) }
    func stopTimeScrub() {
        timeInput?.stop()
        timeInput = nil
        timeOwner = nil
    }

    func nextMontage() {
        guard contextCinemaEnabled else { regenerateLayout(); return }
        if let contextCanvas { contextCanvas.newLayout(); return }
        rememberSinglePlayback(true)
        playMontage(advance: true)
    }

    func toggleMontagePlayback() {
        guard contextCinemaEnabled else { return }
        if let contextCanvas {
            contextCanvas.togglePreview()
            onSmartZoomChanged?()
            return
        }
        rememberSinglePlayback(!cameraPlaying)
        if !usesMontage && cinemaEnabled {
            if cinematic.visit != nil { cancelCinematicRoute(); sessionDidChange() }
            else { previewCinematicRoute() }
        } else if montagePlaying {
            montage.pause()
            sessionDidChange()
        } else { playMontage(advance: false) }
        onSmartZoomChanged?()
    }

    private func playMontage(advance: Bool) {
        guard let url = session.entry?.url else { return }
        cancelCinematicRoute()
        stopInertiaAtZoomTarget()
        explicitMontage = url
        sessionDidChange()
        if advance || !montage.timeline { montage.rebuild(play: true, advance: advance) }
        else if session.hasPhotoTransition { montage.pending = true }
        else { montage.resume() }
        sessionDidChange()
    }

    func actionsReady(for url: URL) {
        guard session.entry?.url == url, montage.owner == url, let boxes = session.subjectBoxes(url) else { return }
        montage.stageScene(montageScene(boxes))
    }

    private func montageScene(_ supplied: SubjectBoxes) -> MontageEdit.Scene {
        guard let url = session.entry?.url else { return .init() }
        let rules = montageOptions.context ? session.cameraRules(url,boxes:supplied) : session.zoomRules(url)
        let view = session.transform
        var boxes = supplied
        if rules.detector == nil { boxes.detections = [] }
        var options = rules.composition
        options.sceneContext = montageOptions.context
        // Only the single-image camera uses weighted centering. Generate
        // collage candidates independently from pause and ending preferences.
        let plan = CinematicPath.plan(from: view, boxes: boxes, chain: session.browse.chain(rules.chain),
            options: montageOptions.panels == 1 ? options : options.layoutOptions, size: rules.subjectSize, maximumFitScale: cinematicConfiguration.maximumFitScale,
            intensity: cinematicConfiguration.intensity, director: true)
        let regions = plan.views.map { v in
            // A visible viewport includes margins and can be almost the whole image.
            // Refit the underlying subject to the actual panel instead.
            plan.finalCrop(for: v)?.subjectBounds ?? v.visibleRect.applying(CGAffineTransform(scaleX: 1/view.imageSize.width, y: 1/view.imageSize.height))
        }
        var scene = MontageEdit.analyze(boxes: boxes, plans: regions, options: options,
                                        pose: montageOptions.pose, aspect: view.imageSize.width/view.imageSize.height)
        if contextSettings.mode == 0, let (event,shot) = singleEvent, shot.url == url,
           event.accent || event.role == "Return" || event.role == "Development" {
            scene.eventTarget = shot.interaction ?? (event.accent ? shot.focus : nil)
        }
        return scene
    }

    private var lastSingleIndex: Int?
    private var singleTravel: CGFloat = 0
    // A photo owns its flight. Only an explicit transport action changes the
    // choice for subsequent Single photos. nil follows the camera/Flow profile.
    private var singlePlayback: Bool?
    private func rememberSinglePlayback(_ play: Bool) {
        if directorEnabled && contextSettings.mode == 0 { singlePlayback = play }
    }
    private var automaticCinemaEnabled: Bool { cinemaEnabled && singlePlayback != false }

    func singleCaption(_ sample: MontageReadout) -> DirectorCaption? {
        guard directorEnabled, contextSettings.mode == 0, session.entry?.url == session.playlist?.current,
              sample.playing || sample.panels > 1 || sample.beat != nil || montage.singleFrames.count > 1 else { return nil }
        let event = singleEvent?.0
        let stage = event?.stage ?? sample.sequence?.capitalized ?? "Montage"
        let form = sample.beat?.capitalized ?? DirectorCaption.form(.standard, tiles: montage.frame?.panels ?? [])
        return .init(arc: event.map { $0.scene + 1 }, stage: stage, layout: form,
                     theme: singleEvent?.1.motif, purpose: sample.sequence?.capitalized, panels: sample.panels, notes:event?.notes ?? [])
    }

    private func reportSingle() {
        guard directorEnabled, contextSettings.mode == 0 else { return }
        guard let list = session.playlist, montage.owner == list.current, !montage.singleFrames.isEmpty
        else { publishContext(nil); return }
        let guardReport = montage.guardReport
        guard contextDebug || montage.singleFrames.count > 1 || !guardReport.isEmpty else { publishContext(nil); return }
        var report = ContextReadout(numbers:[list.index+1], step:montage.singlePosition+1,total:montage.singleFrames.count)
        report.zoomGuard = guardReport
        if contextDebug, let frame = montage.frame {
            report.panels = frame.panels.enumerated().map { index,tile in
                let r = tile.source
                let aspect = session.transform.imageSize.width/session.transform.imageSize.height
                let zoom = tile.rect.width/r.width/min(tile.rect.width,tile.rect.height*aspect)
                let role = zoom <= 1.01 ? "Overview" : "Detail"
                return "\(index+1)   #\(list.index+1)   \(role)   " + String(format:"%.1f×   ·   %.0f%%, %.0f%%",zoom,r.midX*100,r.midY*100)
            }
        }
        if contextDebug, let (event,_) = singleEvent {
            report.panels.append("Arc \(event.scene+1) · " + event.role)
        }
        publishContext(report)
    }

    private func stepSingle(_ step: Int) -> Bool {
        guard contextSettings.mode == 0, let list = session.playlist, list.current == montage.owner,
              montage.stepSingle(step) else { return false }
        sessionDidChange()
        return true
    }

    private func prepareMontage(eligible: Bool) {
        defer { if directorEnabled { reportSingle() } }
        if !cinemaEnabled || explicitMontage != session.entry?.url { explicitMontage = nil }
        let view = session.transform
        guard usesMontage, eligible, let visit = session.cinematicVisit,
              view.imageSize.width > 0, view.imageSize.height > 0, view.viewSize.width > 0, view.viewSize.height > 0,
              !session.isLongImageFramingActive, !session.isLongImageAwaitingStripLayout else {
            montageVisit = nil
            if montage.owner != nil { montage.reset() }
            return
        }
        if !visit.sameMontagePhoto(as: montageVisit) {
            montage.reset()
            montageDrag = nil
            panelPan = nil
            if panelCoast != nil { stopInertiaLink() }
        }
        if montage.owner == nil, directorEnabled, contextSettings.mode == 0,
           let list = session.playlist, list.current == visit.url, eventIndex.deferComposition(list) { return }
        montageVisit = visit
        let url = visit.url
        montage.configure(url: url, view: view, smart: session.smartZoom.mode != .off, options: activeMontageOptions,
                          camera: cinematicConfiguration, singlePlayback: singlePlayback,
                          detail: directorEnabled && contextSettings.mode == 0 ? contextSettings.detail : nil,
                          coverage: contextSettings.mode == 0 ? contextSettings.coverage : nil,
                          guardLimit:detailLimit, quality: singleEvent?.1.quality, foreground:singleEvent?.1.instances,
                          nativeLosses: contextSettings.mode == 0 && directorEnabled
                              ? session.playlist.map { eventIndex.singleQuality($0,cache:session.cache) } ?? [] : [],
                          boxes: { session.subjectBoxes(url) }, analyze: montageScene)
        if let list = session.playlist, list.current == url, !montage.singleFrames.isEmpty {
            if lastSingleIndex == list.index+1 { _ = montage.stepSingle(montage.singleFrames.count-1) }
            lastSingleIndex = list.index
        } else { lastSingleIndex = nil }
        if reducePhotoMotion && montage.pending { montage.pause() }
        if contextCanvas == nil && montage.pending && !session.hasPhotoTransition && canRoutePhotoTransition && !isHiddenOrHasHiddenAncestor {
            montage.start()
        }
    }

    private let cinematic = CinematicController()
    private var cinematicRenderReceipt: (appearance: CinematicController.AppearanceRequest,
                                         receipt: RenderLoop.PhotoPresentationRequest)?
    private var photoShowPresentation: (request: PhotoShowController.Receipt, render: RenderLoop.PhotoPresentationRequest,
                                        armedAt: CFTimeInterval)?
    private var photoShowPresentationNeedsUpdate = false
    var onPhotoShowPresentation: ((CFTimeInterval?, PhotoShowController.Receipt) -> Void)?
    var onPhotoShowInput: (() -> Void)?
    private var cinematicNeedsSubjects = false
    private weak var cinematicObservedAppearance: CinematicController.AppearanceRequest?
    var onCinematicAppearanceRequested: ((CinematicController.AppearanceRequest) -> Void)?
    var onCinematicSubjectsRequested: ((CinematicController.Visit, Bool) -> Void)?
    var onCinematicRouteResolved: ((CinematicController.Visit, CinematicController.Outcome) -> Void)?
    var isCinematicRouteInProgress: Bool { cinematic.visit != nil }
    var cinematicConfiguration = CinematicController.Configuration() {
        didSet {
            if cinematicConfiguration != oldValue {
                if cinematicConfiguration.enabled != oldValue.enabled { singlePlayback = nil }
                cancelCinematicRoute()
                if cinematicConfiguration.emphasis != oldValue.emphasis ||
                   cinematicConfiguration.maximumFitScale != oldValue.maximumFitScale ||
                   cinematicConfiguration.intensity != oldValue.intensity {
                    eventIndex.reset()
                    contextCanvas?.profileChanged()
                }
                contextCanvas?.syncPlayback()
            }
        }
    }
    #if DEBUG
    var photoTransitionReduceMotionForBench: Bool? { didSet { photoAccessibilityChanged() } }
    #endif
    /// The matching generation and whether its unblended incoming photo actually presented.
    var onPhotoTransitionResolved: ((UInt64, Bool) -> Void)?
    private var tunedTransition: PhotoTransitionIntent.Configuration {
        var value = photoTransitionConfiguration
        if session.smartZoom.mode != .off && value.durationMS > 0 {
            value.durationMS = max(1, Int((Double(value.durationMS) / montageOptions.tuning.speed).rounded()))
        }
        return value
    }
    var photoTransitionConfiguration = PhotoTransitionIntent.Configuration.initial {
        didSet {
            guard photoTransitionConfiguration != oldValue else { return }
            cancelPhotoTransition()
            refreshPhotoTransitionCapture()
        }
    }
    /// `haptic-end`: one bump per push against an end of the folder, for previous / next by a wheel notch, a key or a
    /// mouse button (`folderEnd`); trackpad swipes and menu clicks do not vibrate the mouse.
    private var endBump = EndBump()
    /// The event time of the last wheel notch, stepped or dropped: a notch after `EndBump.wheelPause` is a new push.
    private var lastWheelNotch: TimeInterval?
    private var photoWheelInput = DiscreteWheelInput()
    /// Horizontal scroll while a mouse button is held: one folder step per press (see "Folder step by a held
    /// button" below). Once it fired, the held button neither pans nor zooms until every button is up.
    private var folderScroll = FolderScrollGesture()
    /// Hides the cursor over the picture once the mouse rests (see "Cursor" below).
    private let cursorAutohide = CursorAutohide()
    /// The cursor last set over the picture, so session changes (every frame of a drag) set it only when
    /// the shape changes.
    private var shownCursor: NSCursor?

    private var metalLayer: CAMetalLayer {
        guard let layer = layer as? CAMetalLayer else { fatalError("ViewerView: backing layer is not a CAMetalLayer") }
        return layer
    }

    /// `resampling`: the window's filters (loupe.conf with its folder's values on top).
    init(session: ViewerSession, resampling: ResampleSettings,
         directorEnabled: Bool = MissionWorkspace.contextEditorEnabled) {
        self.directorEnabled = directorEnabled
        contextSettings = directorEnabled ? ContextSettings.load(from: Settings.effectPreferences) : ContextSettings()
        pendingContextRestore = directorEnabled
        lastContextMode = directorEnabled ? ContextSettings.preferredMode(in: Settings.effectPreferences) : 0
        returnContextMode = directorEnabled ? ContextSettings.lastDirectorMode(in:Settings.effectPreferences) : 0
        self.session = session
        super.init(frame: .zero)
        session.smartZoomMagnification = montageOptions.tuning.zoom
        session.cameraContextEnabled = montageOptions.context
        wantsLayer = true   // calls makeBackingLayer
        // Content comes only from the render loop; AppKit should never redraw (or clear) the layer itself.
        layerContentsRedrawPolicy = .never
        // During a live resize the last frame stays on screen until the render thread draws the new size.
        // Centred and unscaled matches how the transform anchors the image (view centre), instead of
        // stretching it. AppKit derives the layer's contentsGravity from this placement.
        layerContentsPlacement = .center
        subjectOverlayView.frame = bounds
        addSubview(subjectOverlayView)
        renderLoop = RenderLoop(layer: metalLayer)
        montage.render = renderLoop
        montage.onTransportChange = { [weak self] in self?.transportChanged() }
        cinematic.onTransportChange = { [weak self] in self?.transportChanged() }
        montage.onEnd = { [weak self] in
            self?.sessionDidChange()
            self?.onSmartZoomChanged?()
        }
        renderLoop.onEffectWarning = { [weak self] in self?.onRendererWarning?($0) }
        renderLoop.onPhotoTransitionResolved = { [weak self] generation, presented in
            guard let self, session.hasPhotoTransition else { return }
            session.finishPhotoTransition(generation: generation)
            if !session.hasPhotoTransition {
                cinematic.transitionResolved(generation)
                onPhotoTransitionResolved?(generation, presented)
                if montage.pending { sessionDidChange() }
            }
        }
        renderLoop.onPhotoTransitionPressure = { [weak self] in self?.session.cancelPhotoTransition() }
        session.onPhotoTransition = { [weak self] event in
            guard let self else { return }
            switch event {
            case .replace(let intent): pendingPhotoReplacement = intent
            case .cancel(let generation):
                if pendingPhotoReplacement?.generation == generation { pendingPhotoReplacement = nil }
                renderLoop.cancelPhotoTransition(generation: generation)
                cinematic.transitionResolved(generation)
                onPhotoTransitionResolved?(generation, false)
            }
        }
        session.onCinematicArrival = { [weak self] visit, fit, boxes, arrival in
            guard let self, !usesMontage, automaticCinemaEnabled, canRouteCinematic else { return false }
            beginCinematic(visit, fit: fit, boxes: boxes, afterBurst: arrival == .afterBurst)
            return true
        }
        cinematic.onTransform = { [weak self] transform in
            guard let self, validateCinematicOwner() else { return }
            if cinematic.isMoving { session.applyMotionFrame(transform) }
            else { session.transform = transform }
        }
        cinematic.onFrames = { [weak self] flight, moving in
            guard let self else { return }
            if moving {
                #if DEBUG
                if !CommandLine.arguments.contains("--cadence-main-clock") { renderLoop.setViewerMotion(flight) }
                #else
                renderLoop.setViewerMotion(flight)
                #endif
                ensureInertiaLink()
            } else {
                renderLoop.clearViewerMotion(flight)
                if !cinematic.isMoving, coast == nil, zoomCoast == nil, zoomAnimation == nil, !rubber.isAnimating {
                    stopInertiaLink()
                }
            }
        }
        cinematic.onRetryAppearance = { [weak self] in
            guard let self, validateCinematicOwner(), cinematic.fit == session.transform else { return }
            sessionDidChange()
        }
        cinematic.onDetectionTimeout = { [weak self] visit in
            guard let self, session.cinematicVisit == visit, session.manualZoomPhoto != visit.url else { return }
            // The route expired at Fit. Ordinary SmartZoom may still receive the same photo's analysis.
            session.acceptOrdinaryFraming()
            subjectGlide = (visit.url, CACurrentMediaTime(), session.transform)
        }
        cinematic.onResolved = { [weak self] visit, outcome in
            guard let self else { return }
            releaseCinematicAppearance()
            onCinematicRouteResolved?(visit, outcome)
            onSmartZoomChanged?()
            if let render = photoShowPresentation?.render { queuePhotoShowPresentationUpdate(for: render) }
        }
        setBackground(Settings.shared.config.background)
        setResampling(resampling)
        setTransparency(TransparencySettings(config: Settings.shared.config))
        setPanIndicators(Settings.shared)
        rubber.enabled = Settings.shared.config.rubberBand
        // Raw trackpad touches for the three-finger swipe. Delivering them does not take anything away
        // from scroll, magnify or mouse events, which AppKit keeps synthesising from the same fingers.
        allowedTouchTypes = [.indirect]
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(photoAccessibilityChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        cursorAutohide.canHide = { [unowned self] in isMouseOverPicture && NSEvent.pressedMouseButtons == 0 }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func makeBackingLayer() -> CALayer {
        let layer = CAMetalLayer()
        layer.device = MetalContext.shared.device
        layer.pixelFormat = .bgra8Unorm_srgb   // TileRenderer returns linear light; the _srgb target encodes it
        layer.colorspace = CGColorSpace(name: CGColorSpace.displayP3)   // until an image retags it (render thread)
        // The resampling kernel is a compute pass that writes the drawable (spec §3.3), which needs `.shaderWrite`.
        layer.framebufferOnly = false
        if let count = RenderTuning.current.drawableCount { layer.maximumDrawableCount = count }   // spec §6.1
        layer.isOpaque = true
        layer.backgroundColor = Settings.shared.config.background.cgColor
        layer.contentsGravity = .center
        return layer
    }

    override var isOpaque: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}   // drawn by RenderLoop

    var contextChanged: ((Int) -> Void)?
    var contextOptionsChanged: (() -> Void)?
    var contextReportChanged: ((ContextReadout?) -> Void)?
    private let directorEnabled: Bool
    private(set) var contextSettings: ContextSettings
    private(set) var contextReport: ContextReadout?
    var contextMultipleSets: Bool { contextCanvas?.multipleSets == true }
    var contextEditTitle: String { contextMultipleSets ? "Compilation" : "Story" }
    var directionReview:DirectorReview? { contextCanvas?.review }
    var directionSubjects:[String] { contextCanvas?.directionSubjects ?? [] }
    var contextTags: [String] { contextCanvas?.tags ?? [] }
    var contextDebug = false {
        didSet { if contextDebug != oldValue { contextCanvas?.refreshReport(); reportSingle() } }
    }

    func publishContext(_ report: ContextReadout?) {
        guard contextReport != report else { return }
        contextReport = report
        contextReportChanged?(report)
    }

    var onContextPreference: (() -> Void)?
    private var lastContextMode: Int
    private var returnContextMode: Int

    func syncContextPreferences() {
        guard directorEnabled else { return }
        let defaults = Settings.effectPreferences
        var next = ContextSettings.load(from: defaults)
        next.stages = contextSettings.stages
        next.mode = contextSettings.mode
        let preferred = ContextSettings.preferredMode(in: defaults)
        if preferred != lastContextMode {
            lastContextMode = preferred
            pendingContextRestore = true
        }
        configureContext(next, remember: false)
        if pendingContextRestore, session.entry != nil { sessionDidChange() }
    }

    func configureContext(_ settings: ContextSettings, remember: Bool = true) {
        guard directorEnabled, settings != contextSettings else { return }
        let switching = settings.mode != contextSettings.mode
        let geometryChanged = settings.direction != contextSettings.direction
            || settings.referenceDirector != contextSettings.referenceDirector
            || settings.coverage != contextSettings.coverage || settings.width != contextSettings.width || settings.detail != contextSettings.detail
            || settings.closeRate != contextSettings.closeRate || settings.nativeRate != contextSettings.nativeRate
            || settings.mix != contextSettings.mix || settings.accent != contextSettings.accent
        let shapeChanged = settings.shape != contextSettings.shape
        let replayChanged = settings.bestMoments != contextSettings.bestMoments
        let guardChanged = settings.artifactLimit != contextSettings.artifactLimit || settings.zoomCeiling != contextSettings.zoomCeiling
        let playbackChanged = settings.cameraMotion != contextSettings.cameraMotion || settings.hold != contextSettings.hold
        let preferencesChanged = playbackChanged || guardChanged || geometryChanged || shapeChanged || replayChanged
        let timelineChanged = geometryChanged || replayChanged || settings.stages != contextSettings.stages
        contextSettings = settings
        if remember && preferencesChanged {
            settings.save(to:Settings.effectPreferences)
            if !switching { onContextPreference?() }
        }
        if switching { lastSingleIndex = nil; setPhotoContext(settings.mode, remember: remember) }
        else {
            if timelineChanged { contextCanvas?.configure(settings) }
            else if guardChanged || playbackChanged {
                contextCanvas?.refreshZoomGuard()
                if settings.mode == 0, let url = montage.owner {
                    montage.updateGuard(detailLimit,latest:eventIndex.refreshSingleQuality(url))
                }
            }
            else if shapeChanged { contextCanvas?.refreshReport() }
            if !settings.usesSequence { sessionDidChange() }
            contextOptionsChanged?()
        }
    }
    let eventIndex = ViewerEventIndex()
    private var contextCanvas: SequenceLab? {
        didSet { contextPanelCount = 0; transportChanged() }
    }
    func contextDisplayChanged() { contextCanvas?.displayChanged() }
    private var contextPanelCount = 0
    var onTransportChange: (() -> Void)?
    private var transportQueued = false

    // Stop/start pairs during a cut form one transport state. Never inspect a
    // partially mutated clock or run panel layout from inside an engine callback.
    func transportChanged() {
        guard !transportQueued, !didTearDown else { return }
        transportQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self, !didTearDown else { return }
            transportQueued = false
            onTransportChange?()
        }
    }

    func montageReadout(at now: Double) -> MontageReadout {
        if contextSettings.isClassic { return .init(playing:false,panels:1) }
        if let contextCanvas { return contextCanvas.readout(at: now, panels: contextPanelCount) }
        if cinematic.visit != nil { return cinematic.readout(at: now) }
        if usesMontage || montagePlaying { return montage.readout(at: now) }
        return .init(playing: false, panels: 1)
    }

    func invalidateEventMap() {
        guard directorEnabled else { return }
        eventIndex.reset()
        contextCanvas?.profileChanged()
    }

    func playBestMoments() {
        if contextSettings.mode != 2 { setPhotoContext(2,remember:false) }
        contextCanvas?.playHighlights()
    }

    private var singleEvent: (SequenceLabPlan.Event,SequenceLabPlan.Shot)? {
        guard let list = session.playlist, list.listingID == eventIndex.listingID, let snapshot = eventIndex.snapshot,
              let shot = eventIndex.shot(list.index+1), shot.url == list.current,
              let event = snapshot.plan.events[shot.gridNumber] else { return nil }
        return (event,shot)
    }
    var visiblePanelScale:CGFloat? {
        guard !cameraPlaying else { return nil }
        if let contextCanvas { return contextCanvas.singleScale }
        guard !contextSettings.isClassic, let frame = montage.frame, frame.panels.count == 1,
              let tile = frame.panels.first, tile.source.width > 0, session.transform.imageSize.width > 0 else { return nil }
        return tile.rect.width/(tile.source.width*session.transform.imageSize.width)
    }

    private var previewURLs = [URL]()
    private var previewRegions = [URL:[CGRect]]()
    private var maskStatus = [URL:ThumbnailStore.MaskStatus]()
    private var previewMasks = [URL:ForegroundMap]()
    private var previewTask:Task<Void,Never>?
    func refreshMasks(in directory:URL) {
        guard !didTearDown else { return }
        if let list = session.playlist, list.current.deletingLastPathComponent().path == directory.path {
            eventIndex.markAnalysisChanged(at:list.current)
            contextCanvas?.analysisChanged()
        }
        guard subjectOverlayView.isOn,
              previewURLs.contains(where:{ $0.deletingLastPathComponent().path == directory.path }) else { return }
        let current = previewURLs
        loadPreviewMasks(current,refresh:true)
    }

    private func loadPreviewMasks(_ urls:[URL],refresh:Bool = false) {
        guard refresh || urls != previewURLs else { return }
        previewURLs = urls
        previewTask?.cancel()
        if !refresh {
            maskStatus.removeAll()
            previewMasks.removeAll()
            previewRegions.removeAll()
        }
        guard subjectOverlayView.isOn, !urls.isEmpty else { return }
        let store = session.thumbnails
        let setup = session.zoomRules(urls[0]).detector == nil ? nil : Settings.shared.config.detectorSetup
        let registration = session.catalogRegistration
        previewTask = Task(priority:.utility) { [weak self] in
            guard await registration?.wait() != false else { return }
            guard !Task.isCancelled else { return }
            let unique = Array(Set(urls))
            // Do not wait for all catalog boxes to reveal already available masks.
            let maps = await store.foregroundMaps(unique)
            guard !Task.isCancelled else { return }
            if let self, !didTearDown, subjectOverlayView.isOn, previewURLs == urls,
               maps.keys.contains(where:{ self.previewMasks[$0] == nil }) {
                previewMasks = maps
                refreshSubjectPreview()
            }
            let missing = await store.missingMaskStatus(unique.filter { maps[$0] == nil })
            let boxes = await store.compositionSubjects(unique,setup:setup)
            guard !Task.isCancelled, let self, !didTearDown,
                  subjectOverlayView.isOn, previewURLs == urls else { return }
            previewRegions = boxes.mapValues { b in
                guard b.applied, b.version == SubjectBoxes.version else { return [] }
                return Array((b.faces + b.people + b.detections.map(\.rect) + b.objects).prefix(18))
            }
            maskStatus = missing
            previewMasks = maps
            refreshSubjectPreview()
        }
    }

    private var currentSubjectMask:ForegroundMap? {
        guard let url = session.entry?.url, session.appliesOrientation else { return nil }
        loadPreviewMasks([url])
        guard let list = session.playlist, list.listingID == eventIndex.listingID,
              let shot = eventIndex.shot(list.index+1), shot.url == url else { return previewMasks[url] }
        return shot.instances ?? previewMasks[url]
    }

    func refreshSubjectPreview() {
        if !subjectOverlayView.isOn { loadPreviewMasks([]) }
        if let contextCanvas { contextCanvas.refreshTextures() }
        else { shownTransform = nil; sessionDidChange() }
    }

    private var submittedPanels: ([URL], [MontageTile])?
    func examplePanels() -> [DirectorExample.Panel] {
        let view = session.transform
        guard view.viewSize.width > 0, view.viewSize.height > 0 else { return [] }
        let unit = CGRect(x:0,y:0,width:1,height:1)
        func normalized(_ rect:CGRect,_ size:CGSize) -> CGRect {
            rect.applying(.init(scaleX:1/size.width,y:1/size.height))
        }
        if contextCanvas != nil {
            guard let (urls,tiles) = submittedPanels else { return [] }
            return zip(urls,tiles).map { .init(source:$0,crop:$1.source,slot:normalized($1.rect,view.viewSize)) }
        }
        guard let url = session.entry?.url else { return [] }
        if montage.owner == url, let frame = montage.frame {
            return frame.panels.map { .init(source:url,crop:$0.source,slot:normalized($0.rect,view.viewSize)) }
        }
        guard view.imageSize.width > 0, view.imageSize.height > 0 else { return [] }
        return [.init(source:url,crop:normalized(view.visibleRect,view.imageSize),slot:unit)]
    }

    private(set) var contextOwner: URL?
    private var contextGeneration = UInt64.max

    func clearContextFrame(_ canvas: SequenceLab) {
        guard canvas === contextCanvas else { return }
        contextPanelCount = 0
        transportChanged()
        publishContext(nil)
        submittedPanels = nil
        contextOwner = nil
        shownTransform = nil
        renderLoop.update(pages:.none,transform:session.transform)
    }

    #if DEBUG
    var auditContextGeneration:UInt64 { contextGeneration }
    var auditCorrectedURLs:[URL] { contextColors.compactMap { $0.cube == nil ? nil : $0.url } }
    #endif
    private var contextColors = [ShownColor<ColorLUT>]()
    func endContextPhrase() { renderLoop.endPhrase() }
    func interruptContextTransition() {
        renderLoop.endContextTransition()
    }

    func upscaleDidChange() {
        if let canvas = contextCanvas, canvas.presented {
            canvas.refreshTextures()
        } else {
            sessionDidChange()
        }
    }

    func presentContext(_ canvas: SequenceLab, frame: MontageFrame, images: [TiledImage], urls:[URL],
                        owner: URL, direction: Int, animated: Bool, phrase:PhraseRequest? = nil) {
        guard canvas === contextCanvas, !didTearDown, let image = images.first,
              images.count == frame.panels.count else { return }
        if contextPanelCount != images.count || !canvas.playing {
            contextPanelCount = images.count
            transportChanged()
        }
        let size = image.grid.imageSize
        let view = ViewTransform(imageSize:CGSize(width:size.width,height:size.height),
                                 viewSize:session.transform.viewSize)
        let page = RenderPage(image:image,orientation:.up,color:nil,
                              rect:CGRect(origin:.zero,size:view.imageSize))
        var frame = frame
        if subjectOverlayView.isOn {
            canvas.annotate(&frame)
            loadPreviewMasks(urls)
            var supplemental = false
            for i in frame.panels.indices where urls.indices.contains(i) {
                let url = urls[i]
                if frame.panels[i].subjectPreview == nil, let map = previewMasks[url] {
                    frame.panels[i].subjectPreview = map
                    supplemental = true
                }
                if frame.panels[i].diagnosticBoxes.isEmpty, let boxes = previewRegions[url], !boxes.isEmpty {
                    frame.panels[i].diagnosticBoxes = boxes
                    supplemental = true
                }
            }
            let states = urls.enumerated().map { i,url -> String in
                if frame.panels.indices.contains(i), let map = frame.panels[i].subjectPreview {
                    return canvas.maskLabel(i,count:map.count)
                }
                switch maskStatus[url] {
                case .waiting: return "queued"
                case .empty: return "no subject"
                case .unregistered: return "unregistered"
                case .unavailable: return "unavailable"
                case nil: return "checking"
                }
            }
            subjectOverlayView.showMontage(frame,supplemental:supplemental,maskStates:states)
        }
        var pages = RenderPages(first:page,montage:frame)
        let scale = canvas.leadScale(owner, frame: frame)
        let enhanced = neuralUpscale.updateLead(owner, stamp: session.playlist?.stamps[owner],
            anchor: session.entry, cache: session.cache, scale: scale ?? 0,
            visible: permitsUpscale && visibleForUpscale && !session.isScrubbing && scale != nil,
            active: activeForUpscale)
        var sources = images
        shownLeadUpscale = nil
        if let enhanced {
            for i in sources.indices where urls[i] == owner && canvas.hasWholeSource(i, tile: frame.panels[i])
                && enhanced.colorSpace == sources[i].colorSpace {
                sources[i] = enhanced
                if neuralUpscale.leadOrientation != .up {
                    if pages.montageOrientations == nil {
                        pages.montageOrientations = Array(repeating: .up, count: sources.count)
                    }
                    pages.montageOrientations?[i] = neuralUpscale.leadOrientation
                }
                shownLeadUpscale = enhanced
            }
        }
        pages.first.image = sources.first
        pages.montageImages = sources
        let now = CACurrentMediaTime()
        contextColors = urls.map { url in
            .next(shown:contextColors.first { $0.url == url },url:url,cube:session.colorCube(for:url),
                  now:now,durationMs:Settings.shared.config.autoColorFadeMilliseconds)
        }
        pages.montageColors = contextColors
        var config = photoTransitionConfiguration
        if let duration = canvas.stepDurationMS { config.durationMS = min(config.durationMS, duration) }
        var transition: PhotoTransitionIntent?
        if animated, let previous = contextOwner, config.style != .instant, config.durationMS > 0,
           !reducePhotoMotion {
            contextGeneration &-= 1
            transition = PhotoTransitionIntent(generation:contextGeneration,direction:direction,
                style:config.style,durationMS:config.durationMS,timestamp:CACurrentMediaTime(),
                source:.wheel,from:previous,to:owner,flow:config.flow,fromSubmission:true)
        }
        let request = phrase.flatMap { p in
            transition != nil && submittedPanels?.0 == p.previous && frame.layoutMask == 0 &&
                !subjectOverlayView.isOn && RenderLoop.allowsPhotoTransitions ? p : nil
        }
        submittedPanels = (urls,frame.panels)
        contextOwner = owner
        shownTransform = nil
        renderLoop.update(pages:pages,transform:view,photoOwner:owner,replacing:transition,phrase:request,
                          cutContext:animated && canvas.stepDurationMS == 0)
    }

    private var pendingContextRestore: Bool

    @discardableResult
    func toggleDirector() -> Bool {
        guard directorEnabled, let current = session.playlist?.current,
              Playlist.imageExtensions.contains(current.pathExtension.lowercased()) else { return false }
        stopTimeScrub()
        holdSmartZoomView()
        if contextSettings.isClassic {
            setPhotoContext(returnContextMode, remember:false)
            if returnContextMode == 0, session.smartZoom.mode != .off { frameSubjectNow() }
        } else {
            returnContextMode = contextSettings.mode
            setPhotoContext(ContextSettings.classic, remember:false, plain:true)
        }
        return true
    }

    func setPhotoContext(_ index: Int, remember:Bool = true, plain:Bool = false) {
        guard directorEnabled else { return }
        // Closing the last photo or temporarily leaving for another media
        // type must not consume the preference for the next photo.
        pendingContextRestore = session.playlist == nil ||
            (!remember && session.playlist.map { !Playlist.imageExtensions.contains($0.current.pathExtension.lowercased()) } == true)
        if remember && index != ContextSettings.classic { returnContextMode = index }
        if remember {
            lastContextMode = index
            ContextSettings.rememberMode(index,in:Settings.effectPreferences)
            onContextPreference?()
        }
        resetContinuousZoom()
        lastSingleIndex = nil
        singlePlayback = nil
        singleTravel = 0
        endRMBZoom()
        panelPan = nil
        let lead = index != 2 ? contextCanvas?.timelineLead : nil
        contextCanvas?.close()
        contextCanvas = nil
        contextColors = []
        submittedPanels = nil
        contextOwner = nil
        if let lead { session.selectContextLead(lead) }
        renderLoop.cancelPhotoTransition(generation:contextGeneration)
        shownTransform = nil
        contextSettings.mode = session.playlist == nil && index != ContextSettings.classic ? 0 : index
        session.setPlainPhoto(contextSettings.isClassic && (plain || session.plainPhoto))
        refreshPhotoTransitionCapture()
        publishContext(nil)
        if contextSettings.isClassic {
            cancelCinematicRoute()
            explicitMontage = nil
            montage.reset()
            montageVisit = nil
            session.cancelPhotoTransition()
        }
        guard contextSettings.usesSequence, let list = session.playlist else {
            contextChanged?(contextSettings.mode)
            sessionDidChange()
            transportChanged()
            return
        }
        cancelCinematicRoute()
        montage.pause()
        session.cancelPhotoTransition()
        stopInertiaAtZoomTarget()
        let canvas = SequenceLab(frame: bounds)
        canvas.autoresizingMask = [.width, .height]
        contextCanvas = canvas
        addSubview(canvas)
        canvas.start(self, list: list, mode: index)
        contextChanged?(index)
    }

    /// Pushes the session's image, its orientation and the transform to the render thread when the image, its resident
    /// levels (`revision`), the orientation or the transform changed; called on every session change.
    func sessionDidChange() {
        if ballOwner != nil && ballOwner != session.entry?.url { cancelTrackballFrames() }
        if timeScrubbing && (timeOwner != session.entry?.url || !contextCinemaEnabled) { stopTimeScrub() }
        guard !didTearDown else { return }
        if pendingContextRestore, let list = session.playlist, list.files.count > 1 || lastContextMode == ContextSettings.classic,
           list.current.isFileURL, Playlist.imageExtensions.contains(list.current.pathExtension.lowercased()),
           session.entry?.url == list.current, contextChanged != nil {
            pendingContextRestore = false
            let preferred = ContextSettings.preferredMode(in:Settings.effectPreferences)
            if preferred != contextSettings.mode {
                setPhotoContext(preferred,remember:false)
                contextCanvas?.pause()
            }
        }
        if directorEnabled, !contextSettings.usesSequence {
            session.syncSingleColorSource()
            if let list = session.playlist, session.smartZoom.mode != .off,
               list.current.isFileURL, session.entry?.url == list.current, window?.isVisible == true {
                if eventIndex.needsPreparation(list) { eventIndex.prepare(list,viewer:self) }
                eventIndex.focus(list,viewer:self)
            } else if session.playlist?.listingID != eventIndex.listingID { eventIndex.reset() }
        }
        contextCanvas?.sync(session.playlist)
        zoomVisitChanged?()
        if NeighborOverview.enabled { neighbors.validate() }
        guard !didTearDown else { return }
        _ = validateCinematicOwner()
        if session.hasPhotoTransition, !canRoutePhotoTransition { cancelPhotoTransition() }
        refreshPhotoTransitionCapture()
        validateSubjectPanOwner()
        stepGatesPhotoShown()
        if let canvas = contextCanvas, canvas.presented {
            if contextColors.contains(where:{ $0.cube !== session.colorCube(for:$0.url) }) {
                canvas.refreshReport()
            }
            return
        }
        // Navigation updates the playlist before the incoming pyramid is admitted.
        // Keep the outgoing montage and its published snapshot until the replacement is ready.
        if session.awaitingPhotoTransitionDestination, montage.frame != nil,
           montage.owner == shownPhoto, shownPhoto == session.entry?.url,
           shownTransform?.viewSize == session.transform.viewSize {
            DebugLog.log("photo transition holding outgoing montage")
            return
        }
        if let url = session.entry?.url, url == session.playlist?.current, smartZoomArrival.observe(url) {
            session.manualZoomPhoto = nil
            subjectGlide = (url, CACurrentMediaTime(), session.zoomTarget ?? session.transform)
        }
        let image = session.image, revision = image?.revision, orientation = session.drawOrientation
        // The cube of the photo whose pyramid this is (`entry`, which still is the previous photo's until the next one
        // qualifies), so image and cube are always one photo's. A cube arriving or changing later, or a running fade,
        // is a change like a new level: it is handed over with the image in the same update.
        let color: ShownColor<ColorLUT>? = image.flatMap { _ in session.entry?.url }.map { url in
            .next(shown: shownColor, url: url, cube: session.colorCube(for: url), now: CACurrentMediaTime(),
                  durationMs: Settings.shared.config.autoColorFadeMilliseconds)
        }
        // The pair's other page, with its own orientation and cube (spread spec, «Цвет»).
        let layout = session.shownLayout
        let companion = layout == nil ? nil : session.companionImage
        let companionRevision = companion?.revision, companionOrientation = session.companionDrawOrientation
        let companionColor: ShownColor<ColorLUT>? = companion.flatMap { _ in session.shownCompanion?.url }.map { url in
            .next(shown: shownCompanionColor, url: url, cube: session.colorCube(for: url), now: CACurrentMediaTime(),
                  durationMs: Settings.shared.config.autoColorFadeMilliseconds)
        }
        let movie = session.entry?.info?.typeIdentifier == UTType.movie.identifier
        let upscaleVisible = permitsUpscale && visibleForUpscale && !session.isScrubbing
        let panelScale = montage.owner == session.entry?.url && !contextSettings.isClassic
            ? montage.frame?.panels.compactMap { $0.projectedScale(session.transform.imageSize) }.max() : nil
        let primaryScale = panelScale ?? session.drawnPage(session.entry?.url)?.scale ?? session.transform.drawnScale
        let enhanced = neuralUpscale.update(entry: session.entry, current: session.playlist?.current,
                                            scale: primaryScale, visible: upscaleVisible,
                                            active: activeForUpscale, excluded: movie)
        let otherURL = layout != nil && session.entry?.url == session.playlist?.current ? session.companionURL : nil
        let otherScale = session.drawnPage(otherURL)?.scale ?? session.transform.drawnScale
        let otherEnhanced = neuralUpscale.updateCompanion(entry: session.shownCompanion, current: otherURL,
                                                         scale: otherScale, visible: upscaleVisible, active: activeForUpscale)
        let enabled = neuralUpscale.isEnabled && !neuralUpscale.showsOriginal && permitsUpscale && !movie
        let prefersUpscale = enabled && primaryScale > 1
        let otherPrefers = enabled && otherScale > 1
        let prepareAtFit = neuralUpscale.autoSave || neuralUpscale.lookaheadDepth > 0
        let showsUpscaleAtFit = enhanced != nil && (enhanced === neuralUpscale.storedImage || prepareAtFit)
        let otherAtFit = otherEnhanced != nil && (otherEnhanced === neuralUpscale.companionStoredImage || prepareAtFit)
        let lookahead = neuralUpscale.isEnabled && upscaleVisible && activeForUpscale && !movie
        neuralUpscale.updateLookahead(lookahead ? session.upscaleLookahead(depth: neuralUpscale.lookaheadDepth) : [],
                                      cache: session.cache, eligible: lookahead)
        let primaryURL = image == nil ? nil : session.entry?.url
        let companionURL = companion == nil ? nil : session.shownCompanion?.url
        let historyVisible = window?.occlusionState.contains(.visible) == true && window?.isMiniaturized == false
            && !didStopFileViewHistory && !isHiddenOrHasHiddenAncestor && !session.isScrubbing && canRecordFileViews()
        if !historyVisible && historyVisibility.isVisible { session.fileViewHistory.cancelWait(for: historyClient) }
        historyVisibility.setVisible(historyVisible)
        let possibleURLs = Set([primaryURL, companionURL].compactMap { $0 })
        var visibleURLs = Set<URL>()
        if historyVisible {
            let visibleRect = session.transform.visibleRect
            if let layout, layout.rects.count == 2 {
                let primary = session.companionFirst ? 1 : 0
                for position in 0..<2 where layout.rects[position].intersects(visibleRect) {
                    if let url = layout.order[position] == primary ? primaryURL : companionURL { visibleURLs.insert(url) }
                }
            } else if CGRect(origin: .zero, size: session.transform.imageSize).intersects(visibleRect), let primaryURL {
                visibleURLs.insert(primaryURL)
            }
        }
        // An obscured visit keeps its identity while any pending presentation is retired.
        // An uncommitted scrub must leave the previous visit available when it returns.
        if !session.isScrubbing { fileViewVisits = fileViewVisits.filter { possibleURLs.contains($0.key) } }
        viewReceipts = viewReceipts.filter { historyVisible && possibleURLs.contains($0.key)
            && (!$0.value.isPending || visibleURLs.contains($0.key)) }
        let missing = visibleURLs.filter { viewReceipts[$0] == nil && fileViewVisits[$0]?.isConfirmed != true }
        if !missing.isEmpty {
            let urls = Array(missing)
            for url in urls where fileViewVisits[url] == nil { fileViewVisits[url] = FileViewVisit() }
            guard let receipts = session.fileViewHistory.presentations(for: urls, client: historyClient,
                visibility: historyVisibility, visits: fileViewVisits, retry: { [weak self] in
                    DispatchQueue.main.async { [weak self] in self?.sessionDidChange() }
                }) else { return }
            for (url, receipt) in zip(urls, receipts) { viewReceipts[url] = receipt }
        }
        prepareMontage(eligible: image != nil && !movie && layout == nil && !session.isScrubbing && gridOpening == nil)
        let changed = montage.dirty || cinematic.needsAppearance || photoShowPresentationNeedsUpdate
            || historyVisible != historyWasVisible || image !== shownImage || revision != shownRevision || session.transform != shownTransform
            || orientation != shownOrientation || color != shownColor
            || companion !== shownCompanion || companionRevision != shownCompanionRevision
            || companionOrientation != shownCompanionOrientation || companionColor != shownCompanionColor
            || layout != shownLayout || enhanced !== shownUpscaleImage || prefersUpscale != showedNeuralUpscale
            || showsUpscaleAtFit != showedUpscaleAtFit || otherEnhanced !== shownCompanionUpscale
            || otherPrefers != companionPrefersUpscale || otherAtFit != companionAtFit
        if changed {
            montage.dirty = false
            photoShowPresentationNeedsUpdate = false
            let outgoingPhoto = shownPhoto
            if image !== shownImage {
                let photo = image.flatMap { _ in session.entry?.url }
                imageDidChange(samePhoto: photo != nil && photo == shownPhoto)
                shownPhoto = photo
            }
            historyWasVisible = historyVisible
            shownImage = image
            shownRevision = revision
            shownTransform = session.transform
            shownOrientation = orientation
            shownColor = color
            shownCompanion = companion
            shownCompanionRevision = companionRevision
            shownCompanionOrientation = companionOrientation
            shownCompanionColor = companionColor
            shownLayout = layout
            let transform = session.transform
            shownCompanionUpscale = otherEnhanced
            companionPrefersUpscale = otherPrefers
            companionAtFit = otherAtFit
            shownUpscaleImage = enhanced
            showedNeuralUpscale = prefersUpscale
            showedUpscaleAtFit = showsUpscaleAtFit
            var page = RenderPage(image: image, orientation: orientation, color: color,
                                  rect: CGRect(origin: .zero, size: transform.imageSize),
                                  viewReceipt: primaryURL.flatMap { viewReceipts[$0] })
            page.orientedThumbnail = session.entry?.thumbnailPixelSize.map { orientation.orientedSize($0) }
            page.upscaleImage = enhanced
            page.prefersNeuralUpscale = prefersUpscale
            page.showsUpscaleAtFit = showsUpscaleAtFit
            session.handOffPhotoTransition(replacing: outgoingPhoto)
            let transition = pendingPhotoReplacement
            pendingPhotoReplacement = nil
            if let layout, layout.rects.count == 2 {
                // Two pages, left to right on screen, each in its rect of the virtual picture the transform shows.
                var other = RenderPage(image: companion, orientation: companionOrientation, color: companionColor,
                                       rect: .zero, viewReceipt: companionURL.flatMap { viewReceipts[$0] })
                other.orientedThumbnail = session.shownCompanion?.thumbnailPixelSize.map { companionOrientation.orientedSize($0) }
                other.upscaleImage = otherEnhanced
                other.prefersNeuralUpscale = otherPrefers
                other.showsUpscaleAtFit = otherAtFit
                let reading = session.companionFirst ? (other, page) : (page, other)
                var left = layout.order[0] == 0 ? reading.0 : reading.1
                var right = layout.order[0] == 0 ? reading.1 : reading.0
                left.rect = layout.rects[0]
                right.rect = layout.rects[1]
                let pages = RenderPages(first: left, second: right)
                releaseCinematicAppearance()
                cancelPhotoShowPresentation()
                renderLoop.update(pages: pages, transform: transform, photoOwner: primaryURL, replacing: transition,
                                  photoPresentation: zoomReceipt?.0 == primaryURL ? zoomReceipt?.1 : nil)
                panIndicatorsView.show(pages, transform: transform)
                subjectOverlayView.show(session.entry?.url, transform: transform)   // two pages: the source says so
            } else {
                // One page, the whole of the transform's image: drawn as a single photo always was.
                var display = montage.frame
                if subjectOverlayView.isOn, var frame = display {
                    let mask = currentSubjectMask
                    let shot = singleEvent?.1
                    let boxes = session.entry.flatMap { session.subjectBoxes($0.url) }
                    let regions = shot?.previewRegions ?? []
                    for i in frame.panels.indices {
                        frame.panels[i].subjectPreview = mask
                        frame.panels[i].diagnosticCrop = frame.panels[i].source
                        frame.panels[i].diagnosticBoxes = regions.isEmpty ? (boxes?.faces ?? []) + (boxes?.people ?? []) : regions
                        frame.panels[i].diagnosticTarget = shot?.interaction ?? shot?.focus
                    }
                    subjectOverlayView.showMontage(frame)
                    display = frame
                }
                let pages = RenderPages(first: page, montage: display)
                let appearance = cinematicAppearanceForSnapshot(transition)
                if let appearance {
                    if cinematicRenderReceipt?.appearance !== appearance {
                        let visit = appearance.visit
                        let presented = appearance.presented
                        let receipt = RenderLoop.PhotoPresentationRequest(requiresFit: false) { [weak self] time in
                            if let time, let self, let slideshow = photoShowPresentation, time >= slideshow.armedAt,
                               slideshow.request.kind == .first, slideshow.request.visit == visit {
                                finishPhotoShowPresentation(time, for: slideshow.request)
                            }
                            presented(time)
                        }
                        cinematicRenderReceipt = (appearance, receipt)
                    }
                } else {
                    releaseCinematicAppearance()
                }
                renderLoop.update(pages: pages, transform: transform, photoOwner: primaryURL, replacing: transition,
                                  photoPresentation: cinematicRenderReceipt?.receipt ?? ordinaryPhotoShowPresentation() ?? (zoomReceipt?.0 == primaryURL ? zoomReceipt?.1 : nil))
                if let prepared = zoomPrepared, let primaryURL, zoomReceipt?.0 == primaryURL, let image,
                   transform.viewSize.width > 0, transform.viewSize.height > 0,
                   transform.hasPhotoDetail(finest:image.finestResidentLevel, levels:image.grid.levelCount,
                                            orientedThumbnail:page.orientedThumbnail) {
                    zoomPrepared = nil
                    prepared(primaryURL)
                }
                if let appearance, cinematicObservedAppearance !== appearance {
                    cinematicObservedAppearance = appearance
                    onCinematicAppearanceRequested?(appearance)
                }
                panIndicatorsView.show(pages, transform: transform)
                if display == nil {
                    subjectOverlayView.show(image == nil ? nil : session.entry?.url, transform:transform,
                                            mask:subjectOverlayView.isOn ? currentSubjectMask : nil)
                }
            }
        }
        if cinematicNeedsSubjects, let visit = cinematic.visit {
            cinematicNeedsSubjects = false
            onCinematicSubjectsRequested?(visit, false)
        }
        // After `update`: the first image clears the expected space only once the loop has the image, so no frame in
        // between draws the bare background retagged back to P3.
        renderLoop.expectColorSpace(session.incomingColorSpace)
        if changed {
            refreshCursor()
            // The picture moved under a still pointer: the page under it, told with this change (the window controller
            // brings the info panel up to date right after this call).
            pointerPage = lastPointer.flatMap(page(at:))
        }
    }

    /// A new image object on screen. Another photo (or none) stops every motion, a zoom animation at its target (spec
    /// §2.3; `show` already settled it). The same photo in a new image (the decoded pyramid replacing the seeded
    /// thumbnail a step or a strip jump showed) stops a glide, the right-button coast and a pan spring, but a running
    /// zoom animation goes on to the mode its key asked for, its frame (and a spring-back's stretch) kept: its tick
    /// drops it itself if the image or view size changed under it.
    private func imageDidChange(samePhoto: Bool) {
        feedbackMenuTask?.cancel()
        guard samePhoto else {
            resetContinuousZoom()
            stopInertiaAtZoomTarget(keepingCinematicArrival: true)
            return
        }
        guard zoomAnimation != nil else { stopInertia(keepingCinematicArrival: true); return }
        coast = nil      // `animateZoom` already stopped these; the animation runs alone on the link
        zoomCoast = nil
        rubber.reset()
        DebugLog.log("image replaced for the same photo during a zoom animation: the animation goes on")
    }

    // MARK: Input

    /// Physical pixels per point of the window the view is in.
    private var pixelPitch = DetailLimit().pitch
    var detailLimit:DetailLimit { DetailLimit(level:contextSettings.artifactLimit ?? .normal,pitch:pixelPitch,ceiling:contextSettings.zoomCeiling ?? .automatic) }
    private var backing: CGFloat { window?.backingScaleFactor ?? 1 }

    /// Event location in the transform's space: physical pixels, origin top-left, y down.
    private func viewPoint(_ event: NSEvent) -> CGPoint {
        let p = convertToBacking(convert(event.locationInWindow, from: nil))
        return canvasPoint(CGPoint(x: p.x, y: session.transform.viewSize.height - p.y))
    }

    private var subjectPanOwner: SubjectPanController.Owner? {
        guard subjectPanEnabled, let window, window.isKeyWindow, window.isVisible,
              !window.isMiniaturized, !didTearDown, !isHiddenOrHasHiddenAncestor,
              window.attachedSheet == nil, NSApp.modalWindow == nil, !(window.firstResponder is NSTextInputClient),
              !isCovered(), !isCheatSheetOpen(), !isLongImageInputBlocked(), !session.isScrubbing,
              let image = session.image, let entry = session.entry, entry.url == session.playlist?.current,
              session.currentPages?.second == nil, session.shownLayout == nil,
              entry.info?.typeIdentifier != UTType.movie.identifier,
              PlaybackMedia.candidate(entry.url) != .video else { return nil }
        let transform = session.transform
        guard transform.canPan, transform.stretch == nil else { return nil }
        return SubjectPanController.Owner(url: entry.url, stamp: entry.sourceStamp, image: ObjectIdentifier(image),
                                          orientation: session.drawOrientation, transform: transform, backing: backing)
    }

    private func beginSubjectPan(_ input: SubjectPanController.Input, at time: TimeInterval?) {
        guard let owner = subjectPanOwner, let image = session.image,
              let boxes = subjectPanBoxes(owner.url, image) else { return }
        subjectPan.begin(input, owner: owner, boxes: boxes, transform: session.transform, at: time)
    }

    private func cancelSubjectPan() {
        guard subjectPan.owner != nil else { return }
        if subjectPan.ownsMouse { dragVelocity.reset() }
        subjectPan.cancel()
    }

    private func validateSubjectPanOwner() {
        if subjectPanEnabled, let owner = subjectPan.owner, owner != subjectPanOwner { cancelSubjectPan() }
    }

    private func panPhoto(by delta: CGVector, input: SubjectPanController.Input, at time: TimeInterval, elastic: Bool) {
        gridOpening?.manualInput()
        validateSubjectPanOwner()
        let before = session.transform
        guard subjectPanEnabled, let movement = subjectPan.move(input, delta: delta, transform: before, at: time) else {
            session.transform = elastic ? rubber.pan(by: delta, on: before) : before.panned(by: delta)
            return
        }
        let panned = elastic ? rubber.pan(by: movement.delta, on: before) : before.panned(by: movement.delta)
        let after = movement.placingHeldAxes(on: panned)
        if after != before { session.transform = after }
        if movement.captured {
            announceSubjectPan("Subject centered")
            switch input {
            case .mouse: MouseHaptics.shared.detent()
            case .scroll: navigationFeedback(for: "subject centered", pattern: .alignment)
            }
        }
    }

    private func announceSubjectPan(_ message: String) {
        onToast?(message)
        if let window {
            NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
                .announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ])
        }
    }

    /// Trackpad (and Magic Mouse) scrolling pans, momentum included, so the system's inertia carries the
    /// picture. `scrollingDeltaY` already follows the "natural scrolling" setting: positive means the
    /// content moves down on screen, which is `panned(by:)` with +dy, so the picture follows the fingers.
    /// With `rubber-band` the fingers stretch the picture past an edge and lifting them springs it back; the
    /// momentum bounces off an edge it reaches and is ignored on that axis for the rest of the gesture; fingers
    /// landing during a spring catch it (`PanRubber`). Momentum events leave the spring running.
    /// While three or more fingers are down, or after a three-finger swipe fired, precise scroll is ignored
    /// (`ScrollGestureGuard`): the swipe's first two fingers would otherwise pan before it is recognised.
    /// A notched wheel steps through the folder instead, one photo per notch: wheel down = next. At most
    /// one step per display frame, and with `wheel-step` none until the photo stepped to is on screen at that
    /// quality or a second passed (`StepGate`); notches in between are dropped, so a fast spin slows down to
    /// the speed the photos show at instead of skipping them.
    /// First of all, a mouse button held with a `+WHEEL` binding (and the tail of its scroll) takes the wheel
    /// (`MouseButtons`): nothing then pans, zooms or steps.
    func resetScrollGesture() {
        scrollAxis.reset()
        scrollModifiers = nil
        photoWheelInput.reset()
    }

    /// Axis locking applies to button gestures. Free scrolling goes straight to pan or photo stepping.
    private func lockedScrollDelta(_ event: NSEvent) -> GestureAxisLock.Delta? {
        let buttons = NSEvent.pressedMouseButtons
        let precise = event.hasPreciseScrollingDeltas
        guard buttons != 0 || (precise && MouseButtons.shared.hasWheelContext) else {
            if scrollModifiers != nil { resetScrollGesture() }
            return nil
        }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if buttons != scrollButtons || modifiers != scrollModifiers {
            scrollAxis.reset()
            scrollButtons = buttons
            scrollModifiers = modifiers
        }
        return scrollAxis.filter(x: event.scrollingDeltaX, y: event.scrollingDeltaY,
                                 precise: precise, momentum: !event.momentumPhase.isEmpty,
                                 began: event.phase.contains(.began), phased: !event.phase.isEmpty, at: event.timestamp)
    }

    override func scrollWheel(with event: NSEvent) {
        let phase = ScrollPhase(rawValue: event.phase.rawValue)
        let momentum = ScrollPhase(rawValue: event.momentumPhase.rawValue)
        let precise = event.hasPreciseScrollingDeltas
        let tracksReadingPan = session.isLongImageReadingEnabled && precise
        let acceptsReadingPan = !tracksReadingPan || longImageScroll.receives(phase: phase, momentum: momentum)
        let ignoresPreciseScroll = subjectPanEnabled && precise
            && subjectPan.ignoresScroll(phase: phase, momentum: momentum,
                                         otherGesture: dragPoint != nil || rmbZoom != nil || pinch != nil || isStripPressed())
        validateSubjectPanOwner()
        if subjectPanEnabled, precise,
           phase.contains(.cancelled) || momentum.contains(.cancelled) {
            let t = session.transform
            _ = scrollGuard.scroll(phase: phase, momentum: momentum, touches: touchCount,
                                   start: ScrollStart(center: t.center, mode: t.mode))
            scrollGuard.fingersLifted()
            subjectPan.cancelScroll(momentum: !momentum.isEmpty)
            if !ignoresPreciseScroll { releaseRubber() }
            return
        }
        if !acceptsReadingPan {
            if !ignoresPreciseScroll { cancelSubjectPan() }
            return
        }

        let scroll = lockedScrollDelta(event)
        if MouseButtons.shared.wheel(event, delta: scroll) {
            photoWheelInput.reset()
            if subjectPanEnabled, dragPoint == nil { cancelSubjectPan() }
            if MouseButtons.shared.rightZoomSuppressed { endRMBZoom() }
            if dragPoint == nil, !ignoresPreciseScroll { releaseRubber() }
            return
        }
        if !timeScrubbing, let direction = TrackballZoom.ringDirection(event) {
            photoWheelInput.reset()
            onTrackballRing?(direction, event.timestamp, TrackballZoom.completesStep(event))
            return
        }
        if ballOwner != nil { cancelTrackballFrames() }
        // A notched wheel can send extra events even on a slow step. Only an accepted
        // change of photo supersedes the camera or its pending SmartZoom request.
        if precise && !ignoresPreciseScroll {
            invalidateSmartZoomRequest()
            if momentum.isEmpty {
                stopInertia(catching: true)   // fingers on the pad catch a spring where it shows
            } else {
                // A zoom key pressed during the fingers' momentum took over: momentum events are ignored while the zoom
                // animation runs rather than fight it, and pan again once it is over.
                if zoomAnimation != nil { return }
                interruptInertialFlight()
                coast = nil                   // the momentum ends a glide, but not a spring of the fingers' gesture
                zoomCoast = nil
            }
        }
        let folderClaimed = folderScrollConsumed(event, delta: scroll) {
            if !precise || ignoresPreciseScroll { invalidateSmartZoomRequest() }
            if !precise { stopInertiaAtZoomTarget() }
        }
        if folderClaimed {
            photoWheelInput.reset()
            if subjectPanEnabled, dragPoint == nil { cancelSubjectPan() }
            releaseRubber()   // the held-button gesture never pans: a stretch it caught goes back
            return
        }
        guard photoWheelInput.acceptsStep(event) else { return }
        if let contextCanvas {
            let dy = scroll?.y ?? event.scrollingDeltaY
            if precise && abs(event.scrollingDeltaX) > abs(dy) {
                contextCanvas.adjust(at: viewPoint(event), delta: CGPoint(x: event.scrollingDeltaX * backing, y: 0))
            } else if dy != 0 {
                let next = Settings.shared.config.wheelDirection.isNext(deltaY: dy, invertedFromDevice: event.isDirectionInvertedFromDevice)
                if precise && (!phase.isEmpty || !momentum.isEmpty) {
                    contextCanvas.travel(next ? abs(dy) : -abs(dy), began: phase.contains(.began))
                } else { wheelStep(down:next, at:event.timestamp) }
            }
            return
        }
        if precise, contextSettings.mode == 0, contextSettings.detail.explores, !montage.singleFrames.isEmpty,
           !ignoresPreciseScroll, abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) {
            let dy = event.scrollingDeltaY
            if phase.contains(.began) { singleTravel = 0 }
            let next = Settings.shared.config.wheelDirection.isNext(deltaY:dy,invertedFromDevice:event.isDirectionInvertedFromDevice)
            singleTravel += next ? abs(dy) : -abs(dy)
            if abs(singleTravel) >= 55 {
                let step = singleTravel > 0 ? 1 : -1
                singleTravel.formTruncatingRemainder(dividingBy:55)
                if !stepSingle(step) {
                    _ = session.go(by:step) { renderLoop.endContextTransition(); cancelCinematicRoute() }
                }
            }
            return
        }
        if ignoresPreciseScroll {
            subjectPan.cancelScroll(momentum: !momentum.isDisjoint(with: [.ended, .cancelled]))
            return
        }
        if precise {
            if threeFingerSwipe.hasRecognizedSwipe || ignoreTouchesUntilLift {
                cancelSubjectPan()
                releaseRubber()
                return
            }
            if phase.contains(.began) { rubber.beginGesture() }
            let fingersOff = momentum.isEmpty ? !phase.isDisjoint(with: [.ended, .cancelled])
                                              : !momentum.isDisjoint(with: [.ended, .cancelled])
            let t = session.transform
            guard scrollGuard.scroll(phase: phase, momentum: momentum,
                                     touches: touchCount, start: ScrollStart(center: t.center, mode: t.mode)) else {
                DebugLog.log("scroll ignored (touches \(touchCount))")
                if subjectPanEnabled {
                    if touchCount >= 3 { cancelSubjectPan() }
                    if fingersOff, momentum.isEmpty { subjectPan.cancelScroll(momentum: false) }
                }
                if fingersOff { releaseRubber() }
                return
            }
            if event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 {
                cancelCinematicRoute()
                session.cancelPhotoTransition()
            }
            DebugLog.log("scroll pan \(event.scrollingDeltaX), \(event.scrollingDeltaY)\(momentum.isEmpty ? "" : " momentum")")
            if momentum.isEmpty {
                if tracksReadingPan, longImageScroll.beganPanning(phase: phase) {
                    session.supersedeLongImageBoundary()
                }
                if touchCount >= 2 {
                    panFingerSign = FingerDirection.sign(invertedFromDevice: event.isDirectionInvertedFromDevice)
                } else if phase.contains(.began) || phase.isEmpty {
                    panFingerSign = 1
                }
            }
            let k = backing * panFingerSign
            var delta = CGVector(dx: event.scrollingDeltaX * k, dy: event.scrollingDeltaY * k)
            if montage.frame != nil {
                if delta != .zero {
                    montage.adjust(at: viewPoint(event), delta: CGPoint(x: delta.dx, y: delta.dy))
                    sessionDidChange()
                }
                return
            }
            if subjectPanEnabled, momentum.isEmpty {
                if fingersOff {
                    delta = subjectPan.endPhysicalScroll(delta)
                } else if subjectPan.beginsScroll(phase: phase, at: event.timestamp) {
                    beginSubjectPan(.scroll, at: delta == .zero ? event.timestamp : nil)
                }
            }
            if !momentum.isEmpty {
                // Every momentum event, an empty one too, so the next one's speed is over the gap from this one.
                let allowed = subjectPanEnabled ? subjectPan.momentum(delta, phase: momentum) : delta
                let moved = rubber.momentum(allowed, at: event.timestamp, on: session.transform)
                if moved != session.transform { session.transform = moved }
            } else if delta != .zero {
                session.noteManualPan()
                // A device without gesture phases never says its fingers lifted, so it pans without stretching.
                panPhoto(by: delta, input: .scroll, at: event.timestamp, elastic: !phase.isEmpty)
            }
            // Fingers lifted (a spring of their stretch keeps going when the system's momentum follows), or the
            // momentum over; a bounce the momentum started runs on the link.
            if fingersOff { releaseRubber() } else if rubber.isAnimating { ensureInertiaLink() }
            return
        }
        let dy = scroll?.y ?? event.scrollingDeltaY
        guard dy != 0 else { return }
        let down = Settings.shared.config.wheelDirection.isNext(deltaY: dy,
                                                                invertedFromDevice: event.isDirectionInvertedFromDevice)
        wheelStep(down:down, at:event.timestamp, repeated:!momentum.isEmpty)
    }

    func wheelStep(down: Bool, at timestamp: TimeInterval, repeated: Bool = false) {
        if let contextCanvas {
            contextCanvas.discreteStep(down ? 1 : -1, at:timestamp, repeated:repeated)
            return
        }
        let fresh = EndBump.isFreshNotch(at: timestamp, previous: lastWheelNotch)
        lastWheelNotch = timestamp
        let waited = wheelGate.pending
        guard wheelGate.request(now: timestamp) else {
            if let waited, !wheelGate.isActive {
                DebugLog.log("wheel dropped (waiting for \(waited.wait) of "
                             + "\(session.playlist?.current.lastPathComponent ?? "-"))")
            } else {
                DebugLog.log("wheel dropped (already stepped this frame)")
            }
            return
        }
        if let waited { DebugLog.log("wheel gate open: \(waited.wait) not shown after \(StepGate.waitLimit) s") }
        DebugLog.log("wheel -> \(down ? "next" : "previous")")
        wakeWheelLink()
        navigateWheel(down: down, at: timestamp, repeated: repeated, fresh: fresh, gated: true)
    }

    /// Ring reports are already paced by physical travel. Advance the playlist
    /// synchronously even when its previous destination has not rendered yet.
    func ringStep(down: Bool, at timestamp: TimeInterval) {
        if let contextCanvas {
            contextCanvas.ringStep(down ? 1 : -1, at: timestamp)
            return
        }
        let fresh = EndBump.isFreshNotch(at: timestamp, previous: lastWheelNotch)
        lastWheelNotch = timestamp
        wheelGate.cancel()
        navigateWheel(down: down, at: timestamp, repeated: false, fresh: fresh, gated: false)
    }

    private func navigateWheel(down: Bool, at timestamp: TimeInterval, repeated: Bool, fresh: Bool, gated: Bool) {
        let step = down ? 1 : -1
        if stepSingle(step) { return }
        let motion = photoStep(gated ? .wheel : .ring, at: timestamp, repeated: repeated, direction: step)
        let wait = Settings.shared.config.wheelStep
        let moved = session.go(by: step, wait: wait, transition: motion.transition, cinematic: motion.cinematic) {
            invalidateSmartZoomRequest()
            stopInertiaAtZoomTarget()
        }
        if moved {
            photoTransitionCadence = motion.cadence
            if gated { wheelGate.stepped(waitFor: wait, now: timestamp) }
        }
        folderEnd(moved: moved, direction: step, fresh: fresh)
        // A step that went nowhere (an end of the folder) leaves the photo on screen: that may end the wait at once.
        stepGatesPhotoShown()
    }

    private struct PhotoStepMotion {
        var cadence = PhotoTransitionPolicy.Cadence()
        var transition: PhotoTransitionIntent.Step?
        var cinematic: ViewerSession.CameraArrival?
    }

    func advancePhotoShow(from position: ViewerSession.PhotoShowPosition) -> ViewerSession.PhotoShowAdvance {
        guard canRoutePhotoTransition, session.photoShowPosition == position else { return .blocked }
        let motion = photoStep(.slideshow, at: CACurrentMediaTime(), repeated: false)
        return session.advancePhotoShow(from: position, transition: motion.transition, cinematic: motion.cinematic)
    }

    var canPresentPhotoShow: Bool { canRoutePhotoTransition && session.photoShowPosition != nil }

    func limitCameraToSlideshow() { cinematic.limitToSlideshow() }

    func hasCinematicRoute(for visit: CinematicController.Visit) -> Bool {
        cinematic.visit == visit && canPreviewCinematicRoute
    }

    func requestPhotoShowPresentation(_ request: PhotoShowController.Receipt) {
        guard canPresentPhotoShow, session.cinematicVisit == request.visit,
              request.expectedTransform == nil || request.expectedTransform == session.transform else {
            onPhotoShowPresentation?(nil, request)
            return
        }
        cancelPhotoShowPresentation()
        let render = RenderLoop.PhotoPresentationRequest(requiresFit: false) { [weak self] time in
            self?.finishPhotoShowPresentation(time, for: request)
        }
        photoShowPresentation = (request, render, CACurrentMediaTime())
        queuePhotoShowPresentationUpdate(for: render)
    }

    private func queuePhotoShowPresentationUpdate(for render: RenderLoop.PhotoPresentationRequest) {
        guard !photoShowPresentationNeedsUpdate else { return }
        photoShowPresentationNeedsUpdate = true
        // The controller can request the frame while sessionDidChange is already submitting a snapshot.
        DispatchQueue.main.async { [weak self] in
            guard let self, photoShowPresentationNeedsUpdate, photoShowPresentation?.render === render else { return }
            sessionDidChange()
        }
    }

    func cancelPhotoShowPresentation() {
        guard let render = photoShowPresentation?.render else { return }
        photoShowPresentation = nil
        photoShowPresentationNeedsUpdate = false
        renderLoop.cancelPhotoPresentation(render)
    }

    private func ordinaryPhotoShowPresentation() -> RenderLoop.PhotoPresentationRequest? {
        guard let pending = photoShowPresentation, session.cinematicVisit == pending.request.visit else { return nil }
        if pending.request.kind == .first, cinematic.visit == pending.request.visit { return nil }
        if let expected = pending.request.expectedTransform, expected != session.transform {
            finishPhotoShowPresentation(nil, for: pending.request)
            return nil
        }
        return pending.render
    }

    private func finishPhotoShowPresentation(_ time: CFTimeInterval?, for request: PhotoShowController.Receipt) {
        guard photoShowPresentation?.request == request else { return }
        let current = canPresentPhotoShow && session.cinematicVisit == request.visit
            && (request.expectedTransform == nil || request.expectedTransform == session.transform)
        cancelPhotoShowPresentation()
        onPhotoShowPresentation?(current ? time : nil, request)
    }

    /// Only an admitted navigation replaces the outgoing transition. There is no timer, retry, or input queue.
    private func photoStep(_ source: PhotoTransitionIntent.Source, at timestamp: TimeInterval,
                           repeated: Bool, direction: Int? = nil) -> PhotoStepMotion {
        let config = tunedTransition
        let wantsTransition = config.style != .instant && config.durationMS > 0
        // The outgoing media, focus and viewport govern transition capture only.
        // The incoming visit checks its own eligibility in onCinematicArrival.
        let wantsCamera = !usesMontage && automaticCinemaEnabled
        guard wantsTransition || wantsCamera else { return .init() }
        // Evaluate against a copy. Only a successful change of file commits
        // this proposal, so a dropped event or a folder edge cannot extend a burst.
        var cadence = photoTransitionCadence
        let time = timestamp > 0 ? timestamp : ProcessInfo.processInfo.systemUptime
        let rapid = source != .slideshow && cadence.record(at: time, direction: direction,
                                                           debounceMS: config.debounceMS, resumeMS: config.resumeMS, ring: source == .ring)
        let cameraRapid = source != .slideshow && cadence.cameraRapid
        // Camera arrival keeps its own burst thresholds even with transition debounce disabled.
        let arrival: ViewerSession.CameraArrival = cameraRapid || repeated ? .afterBurst : .immediate
        var motion = PhotoStepMotion(cadence: cadence, cinematic: wantsCamera ? arrival : nil)
        let allowed = wantsTransition && PhotoTransitionPolicy.allows(durationMS: config.durationMS, repeated: repeated,
            scrubbing: session.isScrubbing,
            reduceMotion: reducePhotoMotion, rapid: rapid)
            && RenderLoop.allowsPhotoTransitions && canRoutePhotoTransition
        DebugLog.log("photo transition input \(source.rawValue) at \(timestamp) repeat \(repeated) rapid \(rapid)"
                     + " -> \(allowed ? "eligible" : "cut")")
        if allowed {
            renderLoop.setPhotoTransitionStyle(config.style)
            var paced = config
            if source != .slideshow {
                let mouse = source == .wheel || source == .mouseButton
                paced.durationMS = cadence.durationMS(limit: config.durationMS, reusableFlow: mouse && config.style.opticalFlow)
            }
            motion.transition = .init(source: source, configuration: paced, timestamp: timestamp)
        }
        return motion
    }

    private var canRoutePhotoTransition: Bool {
        guard !didTearDown, permitsUpscale, let window, window.isKeyWindow, window.isVisible,
              window.occlusionState.contains(.visible), !window.isMiniaturized, !isHiddenOrHasHiddenAncestor,
              !isCovered(), !isCheatSheetOpen(), !isLongImageInputBlocked(),
              !session.isScrubbing, !isStripPressed(),
              session.entry?.info?.typeIdentifier != UTType.movie.identifier else { return false }
        if let source = session.entry?.url, PlaybackMedia.candidate(source) == .video { return false }
        return window.attachedSheet == nil && NSApp.modalWindow == nil && !(window.firstResponder is NSTextInputClient)
    }

    func cancelPhotoTransition() {
        cancelCinematicRoute()
        session.cancelPhotoTransition()
    }

    private var canRouteCinematic: Bool {
        canRoutePhotoTransition && session.smartZoom.mode != .off
            && !session.isLongImageFramingActive && !session.isLongImageAwaitingStripLayout
    }

    var canPreviewCinematicRoute: Bool {
        canRouteCinematic && session.cinematicVisit != nil
            && session.transform.viewSize.width > 0 && session.transform.viewSize.height > 0
    }

    @discardableResult
    func previewCinematicRoute(slideshow: Bool = false) -> Bool {
        if let contextCanvas {
            guard !slideshow, contextMotionAllowed else { return false }
            contextCanvas.resume()
            return contextCanvas.playing
        }
        if usesMontage {
            guard !slideshow, contextCinemaEnabled else { return false }
            nextMontage()
            return montagePlaying
        }
        guard canPreviewCinematicRoute, let visit = session.cinematicVisit else { return false }
        cancelPhotoTransition()
        stopInertia()
        let ordinary = session.transform
        beginCinematic(visit, fit: ordinary, boxes: session.subjectBoxes(visit.url), slideshow: slideshow, preview: !slideshow)
        let asksUrgently = cinematicNeedsSubjects
        cinematicNeedsSubjects = false
        session.useCinematicFraming(for: visit, over: ordinary)
        sessionDidChange()
        if asksUrgently { onCinematicSubjectsRequested?(visit, true) }
        return true
    }

    func beginCinematicAfterGridOpening(_ url: URL) {
        guard !usesMontage, automaticCinemaEnabled, !reducePhotoMotion, canPreviewCinematicRoute,
              let visit = session.cinematicVisit, visit.url == url, !isCinematicRouteInProgress else { return }
        // Continue from the displayed transform. Never reset a zoomed landing to Fit.
        let landing = session.transform
        beginCinematic(visit, fit: landing, boxes: session.subjectBoxes(visit.url))
        let urgent = cinematicNeedsSubjects
        cinematicNeedsSubjects = false
        session.useCinematicFraming(for: visit, over: landing)
        sessionDidChange()
        if urgent { onCinematicSubjectsRequested?(visit, true) }
    }

    private func releaseCinematicAppearance() {
        guard let receipt = cinematicRenderReceipt?.receipt else { return }
        cinematicRenderReceipt = nil
        renderLoop.cancelPhotoPresentation(receipt)
        if let render = photoShowPresentation?.render { queuePhotoShowPresentationUpdate(for: render) }
    }

    var restingCrop: FinalCrop? {
        guard let saved = cinematic.restingCrop, saved.visit == session.cinematicVisit,
              saved.crop.base.viewSize == session.transform.viewSize,
              saved.crop.base.imageSize == session.transform.imageSize else { return nil }
        return saved.crop
    }

    func adjustRestingCrop() {
        guard let restingCrop else { return }
        let target = restingCrop.applying(cinematicConfiguration.finalCrop)
        if target != zoomBase { animateZoom(to: target) }
    }

    func cancelCinematicRoute() {
        contextCanvas?.pause()
        if montagePlaying {
            montage.pause()
            onSmartZoomChanged?()
        }
        let visit = cinematic.visit
        let presented = cinematic.flight.flatMap { $0.presentation.latest?.sample.transform }
        releaseCinematicAppearance()
        session.abandonCinematicArrival()
        cinematicNeedsSubjects = false
        cinematic.cancel()
        // A manual gesture takes over the picture actually shown by the render clock.
        if let visit, let presented, session.cinematicVisit == visit,
           presented.viewSize == session.transform.viewSize, presented.imageSize == session.transform.imageSize,
           session.zoomTarget == nil, presented != session.transform {
            session.transform = presented
        }
    }

    private func beginCinematic(_ visit: CinematicController.Visit, fit: ViewTransform, boxes: SubjectBoxes?, slideshow: Bool = false, preview: Bool = false,
                                afterBurst: Bool = false) {
        var configuration = cinematicConfiguration
        let tuning = montageOptions.tuning
        configuration.movementMS = Int((Double(configuration.movementMS) / tuning.speed).rounded())
        configuration.pauseMS = Int((Double(configuration.pauseMS) * tuning.dwell).rounded())
        if contextSettings.mode == 0, let (event,shot) = singleEvent, shot.url == visit.url {
            if event.accent || event.closing {
                configuration.pauseMS = Int(Double(configuration.pauseMS) * (event.climax ? 1.65 : 1.35))
            }
            if event.closing && configuration.ending == .automatic { configuration.ending = .overview }
        }
        configuration.panOnly = session.smartZoom.mode == .pan
        configuration.preview = preview
        configuration.afterBurst = afterBurst
        configuration.transitionMS = photoTransitionConfiguration.durationMS
        if slideshow || session.isPhotoShowNavigation { configuration.maximumStops = 2 }
        if reducePhotoMotion { configuration.movementMS = 0 }
        cinematic.begin(visit, fit: fit, configuration: configuration)
        cinematicNeedsSubjects = boxes == nil
        if let boxes { setCinematicTargets(for: visit, fit: fit, boxes: boxes) }
        onSmartZoomChanged?()
    }

    func cinematicSubjectsArrived(for visit: CinematicController.Visit, boxes: SubjectBoxes?) {
        guard cinematic.visit == visit, validateCinematicOwner(), let fit = cinematic.fit else { return }
        setCinematicTargets(for: visit, fit: fit, boxes: boxes)
    }

    private func setCinematicTargets(for visit: CinematicController.Visit, fit: ViewTransform, boxes: SubjectBoxes?) {
        let plan = boxes.map { boxes in
            let rules = montageOptions.context ? session.cameraRules(visit.url,boxes:boxes) : session.zoomRules(visit.url)
            return CinematicPath.plan(from: fit, boxes: boxes, chain: session.browse.chain(rules.chain),
                                         options: rules.composition, size: rules.subjectSize,
                                         maximumFitScale: cinematicConfiguration.maximumFitScale,
                                         intensity: cinematicConfiguration.intensity, mode: session.smartZoom.mode,
                                         closeUps: cinematicConfiguration.closeUps, attention: cinematicConfiguration.attention,
                                         director: cinematicConfiguration.style == .director)
        } ?? CinematicPlan(views: [])
        cinematic.setTargets(plan, for: visit, at: CACurrentMediaTime())
    }

    private func validateCinematicOwner() -> Bool {
        guard let visit = cinematic.visit, let fit = cinematic.fit else { return false }
        let now = session.transform
        guard session.cinematicVisit == visit, canRouteCinematic, now.imageSize == fit.imageSize,
              now.viewSize == fit.viewSize, now.fitUpscale == fit.fitUpscale,
              session.zoomTarget == nil else {
            cancelCinematicRoute()
            return false
        }
        return true
    }

    private func cinematicAppearanceForSnapshot(_ transition: PhotoTransitionIntent?) -> CinematicController.AppearanceRequest? {
        guard cinematic.fit == session.transform, validateCinematicOwner() else { return nil }
        return cinematic.appearanceForSnapshot(transition: transition?.generation)
    }

    private func refreshPhotoTransitionCapture() {
        let config = photoTransitionConfiguration
        let eligible = config.style != .instant && config.durationMS > 0 && canRoutePhotoTransition && !reducePhotoMotion
        renderLoop.setPhotoTransitionStyle(eligible ? config.style : .instant)
    }

    private var reducePhotoMotion: Bool {
        #if DEBUG
        if let photoTransitionReduceMotionForBench { return photoTransitionReduceMotionForBench }
        #endif
        return NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    @objc private func photoAccessibilityChanged() {
        contextCanvas?.syncPlayback()
        if reducePhotoMotion {
            interruptContextTransition()
            cancelPhotoTransition()
            if cameraPlaying {
                cancelCinematicRoute()
                sessionDidChange()
            }
        }
        refreshPhotoTransitionCapture()
    }

    /// Tells both step gates what the screen shows of the current photo, while a step waits for it.
    private func stepGatesPhotoShown() {
        guard wheelGate.isWaiting || keyGate.isWaiting else { return }
        let quality = session.shownQuality
        Self.photoShown(&wheelGate, "wheel", quality)
        Self.photoShown(&keyGate, "key", quality)
    }

    private static func photoShown(_ gate: inout StepGate, _ name: String, _ quality: ShownQuality?) {
        guard let pending = gate.pending else { return }
        gate.photoShown(quality)
        guard gate.pending == nil, let quality else { return }
        let ms = Int(((ProcessInfo.processInfo.systemUptime - pending.since) * 1000).rounded())
        DebugLog.log("\(name) gate open: \(quality) after \(ms) ms")
    }

    // MARK: Folder step by a held button

    // Trackpad: a physical click held with one finger while two others swipe sideways; mouse: the right button
    // held while the tilt or side wheel scrolls (⇧+wheel arrives as horizontal too). Direction by
    // `folder-scroll-direction` (`reversed`: fingers right, whatever "natural scrolling" says, and tilt left / ⇧+wheel
    // up = next; `natural`, the default, the other way, as the three-finger swipe and the vertical wheel: tilt right or
    // ⇧+wheel down = next). While a button is held, precise scroll only feeds the
    // gesture and never pans, so the folder step does not drag the picture first; it also skips the touch-count
    // guard, because the clicking finger may make the swipe look like three fingers. Which buttons count, the
    // momentum rule, the repeats while the button stays held and the press latch are `FolderScrollGesture`'s; this side reads the buttons, turns
    // the deltas into its sign convention, and suppresses or undoes what the held button did.

    /// The buttons held right now.
    private var heldButtons: LoupeCore.MouseButtons { LoupeCore.MouseButtons(rawValue: NSEvent.pressedMouseButtons) }

    /// True when the event belongs to the held-button folder gesture (it then must not pan or step photos).
    /// A press that the strip owns (a scrub, a resize of its top edge) is not the gesture's held button: a step
    /// would replace the playlist under the scrub.
    private func folderScrollConsumed(_ event: NSEvent, delta: GestureAxisLock.Delta?, onClaim: () -> Void = {}) -> Bool {
        let config = Settings.shared.config
        guard !isStripPressed() else { return false }
        let precise = event.hasPreciseScrollingDeltas
        if precise, heldTrackpadSwipe != nil {
            onClaim()
            scrollHeldTrackpad(event)
            return true
        }
        guard config.folderScrollGesture else { return false }
        if precise, trackpadButton != nil, !heldButtons.isEmpty {
            onClaim()
            return true
        }
        // Fingers and notches by `folder-scroll-direction` (`FolderScrollDirection.factor`).
        let k = config.folderScrollDirection.factor(precise: precise, invertedFromDevice: event.isDirectionInvertedFromDevice)
        let momentum = ScrollPhase(rawValue: event.momentumPhase.rawValue)
        let outcome = folderScroll.event(dx: k * (delta?.x ?? event.scrollingDeltaX),
                                         dy: k * (delta?.y ?? event.scrollingDeltaY), precise: precise,
                                         momentum: !momentum.isEmpty, began: event.phase.contains(.began),
                                         held: heldButtons, threshold: config.folderScrollThreshold,
                                         repeatAfter: Double(config.folderScrollRepeatMilliseconds) / 1000,
                                         at: event.timestamp)
        guard outcome != .pass else { return false }
        onClaim()
        if precise {
            // Keep the guard's view of the scroll gesture current (its verdict does not matter while held), so a
            // step can latch the rest of the gesture below.
            let t = session.transform
            _ = scrollGuard.scroll(phase: ScrollPhase(rawValue: event.phase.rawValue), momentum: momentum,
                                   touches: touchCount, start: ScrollStart(center: t.center, mode: t.mode))
        }
        DebugLog.log("held-button scroll \(event.scrollingDeltaX), \(event.scrollingDeltaY) buttons \(NSEvent.pressedMouseButtons)"
                     + " touches \(touchCount) momentum \(!momentum.isEmpty) -> \(outcome)")
        guard case .step(let step) = outcome else { return true }
        // The fingers may go on (and coast) after the button is let go: none of that may pan. A repeat in the same
        // press latches its own swipe the same way.
        _ = scrollGuard.swipeFired()
        // The held button's own action ends here: no zoom, no zoom glide, no pan, no drag glide; and what it already
        // did is undone: the next photo inherits the relative centre and mode, so a half zoom or a shift would show.
        if let zoom = rmbZoom, rmbDragging { restoreTransform(zoom.start) }
        endRMBZoom()
        if dragPoint != nil {
            if let dragStart { restoreTransform(dragStart) }
            dragPoint = nil
            dragVelocity.reset()
            refreshCursor()
        }
        switch step {
        case .next, .previous:
            goFolder(step == .next ? 1 : -1, from: "held-button scroll", trackpad: precise && touchCount > 0)
        case .up, .down:
            // Vertical by the fingers, whatever `folder-scroll-direction` did to the deltas (it turns dy with dx).
            let fingersDown = (step == .down) == (config.folderScrollDirection == .natural)
            _ = performTrackpad(fingersDown ? .clickDown : .clickUp, at: event.timestamp)
        }
        return true
    }

    /// A trackpad gesture's binding (`TP_3UP`, `TP_FORCE`… in input.conf), done as a button's tap; false when the
    /// gesture is unbound.
    @discardableResult
    private func performTrackpad(_ gesture: MouseButton, at timestamp: TimeInterval) -> Bool {
        guard let input = Settings.shared.inputMap.mouse(gesture, .tap) else { return false }
        DebugLog.log("trackpad \(gesture.rawValue) -> \(InputConf.text(of: input))")
        performMouse(input, steps: 1, fresh: true, at: timestamp, source: .trackpad)
        return true
    }

    private func beginHeldTrackpadPress(_ event: NSEvent) -> Bool {
        guard !event.modifierFlags.contains(.control), (1...3).contains(touchCount) else { return false }
        trackpadButton = event.buttonNumber
        guard touchCount == 3 else { return false }
        heldTrackpadSwipe = HeldTrackpadSwipe(button: event.buttonNumber)
        primaryClickGestures = PrimaryClickGestures()
        threeFingerSwipe.reset()
        resetScrollGesture()
        stopInertiaAtZoomTarget()
        window?.makeFirstResponder(self)
        cursorAutohide.activity()
        return true
    }

    private func endHeldTrackpadPress(_ event: NSEvent) -> Bool {
        if trackpadButton == event.buttonNumber { trackpadButton = nil }
        guard heldTrackpadSwipe?.button == event.buttonNumber else { return false }
        heldTrackpadSwipe = nil
        ignoreTouchesUntilLift = touchCount > 0
        folderScroll.buttonsReleased()
        _ = scrollGuard.swipeFired()
        return true
    }

    /// A physical press can produce a raw touch stream and a precise scroll stream.
    /// The first to recognize a direction owns the press. Only horizontal travel can reverse.
    private func scrollHeldTrackpad(_ event: NSEvent) {
        guard event.momentumPhase.isEmpty, touchCount == 3, var swipe = heldTrackpadSwipe,
              swipe.input != .touches else { return }
        if swipe.input == .scroll, swipe.reversal == nil { return }
        let sign = FingerDirection.sign(invertedFromDevice: event.isDirectionInvertedFromDevice)
        swipe.travel.dx += sign * event.scrollingDeltaX
        swipe.travel.dy += sign * event.scrollingDeltaY
        let x = swipe.travel.dx, y = swipe.travel.dy
        let threshold = Settings.shared.config.folderScrollThreshold
        let step: ThreeFingerSwipe.Step?
        if swipe.reversal != nil {
            step = swipe.reversal?.update(x: x, distance: threshold)
        } else if abs(x) >= threshold, abs(x) > abs(y) * ThreeFingerSwipe.dominance {
            let first: ThreeFingerSwipe.Step = x < 0 ? .next : .previous
            swipe.input = .scroll
            swipe.reversal = .init(x: x, first: first)
            step = first
        } else if abs(y) >= threshold, abs(y) > abs(x) * ThreeFingerSwipe.dominance {
            swipe.input = .scroll
            step = y < 0 ? .up : .down
        } else {
            step = nil
        }
        heldTrackpadSwipe = swipe
        if let step { performHeldTrackpadSwipe(step, at: event.timestamp) }
    }

    private func performHeldTrackpadSwipe(_ step: ThreeFingerSwipe.Step, at time: TimeInterval) {
        switch step {
        case .next, .previous:
            let config = Settings.shared.config
            guard config.folderScrollGesture else { return }
            let next = (step == .next) == (config.folderScrollDirection == .natural)
            goFolder(next ? 1 : -1, from: "held trackpad click", trackpad: true)
        case .up, .down:
            if !performTrackpad(step == .up ? .clickUp : .clickDown, at: time) {
                onShowToolbar?(step == .down)
                navigationFeedback(for: "toolbar")
            }
        case .tap, .doubleTap: break
        }
    }

    override func pressureChange(with event: NSEvent) {
        let force = primaryClickGestures.pressure(stage: event.stage)
        guard force, touchCount < 2, heldTrackpadSwipe == nil else { return }
        if Settings.shared.inputMap.mouse(.forceClick, .tap) == .action(.toggleInfoPanel) {
            onToggleInfoPanel?()
        } else {
            _ = performTrackpad(.forceClick, at: event.timestamp)
        }
    }

    /// A precise scroll over the thumbnail strip, which scrubs with it unless this says the gesture is spent: it stops a
    /// glide as a scroll on the picture does, and goes through the same folder gesture and scroll guard, so the guard
    /// sees every gesture begin (dropping its latch) and the strip does not scrub with the rest of one that a folder
    /// step or a three-finger swipe already used (the click let go while the fingers swipe or coast on), nor with
    /// three fingers down. Nothing pans here.
    func stripScrollIsSpent(_ event: NSEvent) -> Bool {
        cancelCinematicRoute()
        let scroll = lockedScrollDelta(event)
        if MouseButtons.shared.wheel(event, delta: scroll) { return true }   // a held button's wheel binding takes it
        stopInertiaAtZoomTarget()   // the strip scrubs photos
        if folderScrollConsumed(event, delta: scroll) { return true }
        if threeFingerSwipe.hasRecognizedSwipe || ignoreTouchesUntilLift { return true }
        let t = session.transform
        let free = scrollGuard.scroll(phase: ScrollPhase(rawValue: event.phase.rawValue),
                                      momentum: ScrollPhase(rawValue: event.momentumPhase.rawValue),
                                      touches: touchCount, start: ScrollStart(center: t.center, mode: t.mode))
        if free { session.cancelPhotoTransition() }
        else { DebugLog.log("strip scroll ignored (gesture spent, touches \(touchCount))") }
        return !free
    }

    /// Puts back a transform from the start of a press, unless the image or the view size changed since (then it
    /// is stale and would jump the picture).
    private func restoreTransform(_ start: ViewTransform) {
        let now = session.transform
        guard now.imageSize == start.imageSize, now.viewSize == start.viewSize else { return }
        session.transform = start
    }

    /// Spec §8.2: transitions do not queue, at most one per frame. The link ticks `wheelGate.frame()`;
    /// a tick that finds no step since the previous one pauses the link until the next notch.
    private func wakeWheelLink() {
        if wheelLink == nil {
            guard window != nil else { wheelGate.frame(); return }   // no link, no frame tick: never latch
            let link = displayLink(target: DisplayLinkTarget { [weak self] in self?.wheelTick($0) },
                                   selector: #selector(DisplayLinkTarget.tick(_:)))
            link.add(to: .main, forMode: .common)
            wheelLink = link
        }
        wheelLink?.isPaused = false
    }

    private func wheelTick(_ link: CADisplayLink) {
        guard link === wheelLink else { link.invalidate(); return }
        DebugLog.log("wheel frame")
        let stepped = wheelGate.isActive
        wheelGate.frame()
        if !stepped { link.isPaused = true }
    }

    func setColourBypass(_ on: Bool) { renderLoop.setColourBypass(on) }

    /// While `on`, frames draw only the background (`RenderLoop.hold`, `launch-reveal`).
    func holdReveal(_ on: Bool) {
        renderLoop.hold(on)
        panIndicatorsView.held = on
    }

    /// `background`: the picture's surround, drawn by the render loop and also the layer's own colour (what shows
    /// for a moment before the first frame or around a live resize).
    func setBackground(_ color: BackgroundColor) {
        renderLoop.setBackground(color)
        metalLayer.backgroundColor = color.cgColor
    }

    /// `upscale`, `downscale`, `lanczos-antiring`, `pixel-art`: the filters the render loop draws with.
    func setResampling(_ settings: ResampleSettings) { renderLoop.setResampling(settings) }

    /// `transparency`, `checker-size`, `checker-colors`: what shows through a photo's transparent pixels.
    func setTransparency(_ settings: TransparencySettings) { renderLoop.setTransparency(settings) }

    /// `pan-indicators` (with `P`'s session value), `pan-indicators-hide`, `pan-indicators-fade`,
    /// `pan-indicators-on-switch`: the position pills.
    func setPanIndicators(_ settings: Settings) {
        let config = settings.config
        panIndicatorsView.setMode(settings.panIndicators, hide: Double(config.panIndicatorsHideMilliseconds) / 1000,
                                  fade: Double(config.panIndicatorsFadeMilliseconds) / 1000,
                                  onSwitch: config.panIndicatorsOnSwitch)
    }

    /// Whether the render loop records frame times for the extended stats (off: no cost per frame).
    func setFrameStatsEnabled(_ on: Bool) { renderLoop.setFrameStatsEnabled(on) }

    /// `LOUPE_DEBUG`: logs `sharp <session> +<ms>` at the first frame from now drawn at the level the zoom wants
    /// (`RenderLoop.watchSharp`, windows spec §3.8).
    func watchSharp(session: Int) { renderLoop.watchSharp(session: session, since: CACurrentMediaTime()) }
    func setBenchPresentation(_ observe: (@Sendable (ViewTransform, CFTimeInterval, CFTimeInterval) -> Void)?) {
        renderLoop.setBenchPresentation(observe)
    }
    func frameStats() -> FrameStats { renderLoop.frameStats() }
    func setPhotoTransitionBenchPresentation(_ observe: RenderLoop.PhotoBenchPresentation?) {
        renderLoop.setPhotoTransitionBenchPresentation(observe)
    }
    #if DEBUG
    func setCinematicBenchTransformPresentation(_ observe: (@Sendable (ViewTransform, CFTimeInterval, CFTimeInterval) -> Void)?) {
        renderLoop.setBenchPresentation(observe)
    }

    var cinematicBenchTick: ((CFTimeInterval, Double) -> Void)?
    var isCinematicDisplayDriverIdle: Bool { inertiaLink == nil }
    #endif
    var isPausedForPhotoTransitionBench: Bool { renderLoop.isPausedForPhotoTransitionBench }

    /// Stops every display link the view owns, the render thread last, and lets the images shown go (their levels are
    /// graphics memory, which the cache frees with the window's session); the window controller calls it when the
    /// window closes.
    func setUpscaleVisibility(_ visible: Bool, active: Bool) {
        guard visible != visibleForUpscale || active != activeForUpscale else { return }
        if !visible || !active {
            cancelSubjectPan()
            cancelCinematicRoute()
            if zoomFlight != nil || inertialFlight != nil { stopInertiaAtZoomTarget() }
        }
        visibleForUpscale = visible
        activeForUpscale = active
        neuralUpscale.onChange?()
    }

    func setUpscaleCovered(_ covered: Bool) {
        guard permitsUpscale == covered else { return }
        permitsUpscale = !covered
        photoWheelInput.reset()
        if covered { cancelPhotoTransition() }
        refreshPhotoTransitionCapture()
        neuralUpscale.onChange?()
    }

    func stopFileViewHistory() {
        guard !didStopFileViewHistory else { return }
        didStopFileViewHistory = true
        historyVisibility.setVisible(false)
        session.fileViewHistory.cancelWait(for: historyClient)
        viewReceipts.removeAll()
        fileViewVisits.removeAll()
    }

    func teardown() {
        guard !didTearDown else { return }
        didTearDown = true
        cancelTrackballFrames()
        previewTask?.cancel()
        eventIndex.reset()
        contextCanvas?.close()
        contextCanvas = nil
        scrubReturn?.cancel()
        photoScrub = nil
        montage.reset()
        montage.render = nil
        cancelPhotoTransition()
        renderLoop.setPhotoTransitionStyle(.instant)
        session.onPhotoTransition = nil
        session.onCinematicArrival = nil
        stopFileViewHistory()
        neuralUpscale.close()
        feedbackMenuTask?.cancel()
        stopInertiaAtZoomTarget()
        stopWheelLink()
        cursorAutohide.stop()
        setFrameStatsEnabled(false)
        renderLoop.stop()
        shownImage = nil
        shownCompanion = nil
    }

    /// The wheel's link belongs to the window it was made for.
    private func stopWheelLink() {
        wheelLink?.invalidate()
        wheelLink = nil
        wheelGate.cancel()
        keyGate.cancel()
    }

    /// Pinch zooms around the cursor: the image point under it stays put. One gesture (phase began →
    /// ended) holds on nearby stops until the fingers push through. A fast sweep can bypass the hold. If something else
    /// changed the transform mid-pinch (a key, a new photo, a resize) the stops are recomputed from there.
    /// With `zoom-rubber-band` a pinch past a zoom limit stretches about the fingers (`ZoomStopGesture.stretch`), and
    /// lifting them springs back to the limit (M4b spec §3).
    override func magnify(with event: NSEvent) {
        if ballOwner != nil { cancelTrackballFrames() }
        cancelSubjectPan()
        let ended = event.phase.contains(.ended)
        if event.phase.contains(.cancelled) || (ended && montage.frame == nil && pinch?.last != session.transform) {
            let previous = pinch
            pinch = nil
            montagePinch = nil
            if let previous, previous.last == session.transform, previous.stops.stretch != 1 { springBackZoom() }
            return
        }
        if !ended || event.magnification != 0 {
            gridOpening?.manualInput()
            session.cancelPhotoTransition()
        }
        session.noteManualZoom()
        invalidateSmartZoomRequest()
        stopInertia()
        if contextCanvas != nil || montage.frame != nil {
            if event.phase.contains(.began) || montagePinch == nil {
                montagePinch = beginMontageZoom(at:viewPoint(event),timestamp:event.timestamp)
            }
            if var gesture = montagePinch {
                gesture.proposed *= max(0.01, 1+event.magnification)
                if let result = panelZoom.applyZoom(&gesture,at:event.timestamp) {
                    if result.justHit { zoomStopFeedback(justHit:true) }
                    else if result.bump == .limit { navigationFeedback(for:"zoom limit",pattern:.alignment) }
                    montagePinch = ended ? nil : gesture
                    sessionDidChange()
                } else { montagePinch = nil }
            }
            return
        }
        let t = session.transform
        let config = Settings.shared.config
        if event.phase.contains(.began) || pinch?.last != t {
            pinch = Pinch(stops: ZoomStopGesture(transform: t, stops: activeZoomStops, rubber: config.zoomRubberBand,
                                                fixed: zoomStopMode == .fixed, breakaway: config.zoomStopBreakaway),
                          proposed: t.scale, last: t)
        }
        guard var p = pinch else { return }
        p.proposed *= max(0.01, 1 + event.magnification)
        let r = p.stops.constrain(p.proposed, at: event.timestamp)
        let anchor = viewPoint(event)
        session.subjectZoom = false
        DebugLog.log("magnify \(event.magnification) -> \(r.scale)\(r.hitStop.map { " stop \($0)" } ?? "")"
                     + (p.stops.stretch == 1 ? "" : " stretch \(p.stops.stretch)"))
        session.transform = t.zoomed(toScale: r.scale, anchor: anchor)
            .withFitMode(for: r.hitStop)
            .withStretch(Self.zoomStretch(p.stops.stretch, anchor: anchor))
        let bump = p.bumps.frame(scale: r.scale, stretch: p.stops.stretch, limits: t.scaleLimits, landedOnStop: p.stops.justHit)
        if p.stops.justHit, config.zoomStopHaptics { zoomStopFeedback(justHit: true) }
        else if bump == .limit { navigationFeedback(for: "zoom limit", pattern: .alignment) }
        p.last = session.transform
        guard ended else {
            pinch = p
            return
        }
        pinch = nil
        if p.stops.stretch != 1 { springBackZoom() }
    }

    /// Smart zoom, a two-finger double tap (when the system's "Smart zoom" is on; M4a spec §2.3): `z` at the fingers,
    /// Fit ↔ 100 %, without zoom stops or haptics, like the `0` / `1` keys, and animated like them.
    override func smartMagnify(with event: NSEvent) {
        if Settings.shared.config.smartZoomGesture { _ = onZoomKey?(.toggleStepZoom); return }
        invalidateSmartZoomRequest()
        session.noteManualZoom()
        DebugLog.log("smart zoom")
        session.subjectZoom = false   // a gesture: leaves Zoom to Subject
        subjectZoomPress = nil
        animateZoom(to: zoomBase.toggledFitActual(anchor: viewPoint(event)))
        navigationFeedback(for: "fit / actual size")
    }

    /// A gesture's zoom stretch factor as the transform's stretch about `anchor`: none at 1 (inside the limits).
    private static func zoomStretch(_ factor: Double, anchor: CGPoint) -> ZoomStretch? {
        factor == 1 ? nil : ZoomStretch(factor: factor, anchor: anchor)
    }

    /// A pinch or right-button zoom released past a zoom limit: the stretch springs back to the limit about its anchor,
    /// animated like a zoom key (M4b spec §3).
    private func springBackZoom() {
        let t = session.transform
        guard t.stretch != nil else { return }
        DebugLog.log("zoom spring back from \(t.drawnScale) to \(t.scale)")
        animateZoom(to: t.withStretch(nil))
    }

    /// A tick on the trackpad when a gesture lands on a stop (once per landing), unless turned off.
    private func zoomStopFeedback(justHit: Bool) {
        guard justHit, Settings.shared.config.zoomStopHaptics else { return }
        trackpadFeedback(.alignment, for: "zoom stop")
    }

    private var panelZoom: any PanelZoomTarget {
        if let contextCanvas { return contextCanvas }
        return montage
    }

    private func beginMontageZoom(at point:CGPoint,timestamp:TimeInterval) -> MontageZoomGesture? {
        panelZoom.beginZoom(at:point,stops:activeZoomStops,mode:zoomStopMode,
                            breakaway:Settings.shared.config.zoomStopBreakaway,timestamp:timestamp)
    }

    private func navigationFeedback(for event: String, pattern: NSHapticFeedbackManager.FeedbackPattern = .generic) {
        guard Settings.shared.config.trackpadNavigationHaptics else { return }
        trackpadFeedback(pattern, for: event)
    }

    private func trackpadFeedback(_ pattern: NSHapticFeedbackManager.FeedbackPattern, for event: String) {
        let selected: NSHapticFeedbackManager.FeedbackPattern = switch Settings.shared.config.trackpadHapticPattern {
        case .automatic: pattern
        case .generic: .generic
        case .alignment: .alignment
        case .levelChange: .levelChange
        }
        DebugLog.log("trackpad haptic requested: \(event) (\(selected.rawValue))")
        NSHapticFeedbackManager.defaultPerformer.perform(selected, performanceTime: .now)
    }

    // MARK: Three-finger swipe

    // The system "swipe between pages" setting is off here (and three fingers may belong to other system
    // gestures), so `swipe(with:)` is not relied on: the gesture is recognised from raw touches by
    // `ThreeFingerSwipe`, which works at any zoom. These handlers only observe: they do not call super
    // and do not consume anything, so two-finger scroll, pinch and drags are untouched.
    // `wantsRestingTouches` stays false: fingers that rest on the pad (a palm, a thumb) are then not
    // delivered at all, which is what is wanted; swiping fingers are moving, never "resting".

    override func touchesBegan(with event: NSEvent) {
        if event.touches(matching: .touching, in: self).count >= 3 { onPhotoShowInput?() }
        trackTouches(event)
    }
    override func touchesMoved(with event: NSEvent) { trackTouches(event) }
    override func touchesEnded(with event: NSEvent) { trackTouches(event) }
    /// Cancelled touches never report their fingers lifting, so the recogniser would keep a stale latch or baseline.
    override func touchesCancelled(with event: NSEvent) {
        if subjectPanEnabled { subjectPan.cancelScroll(momentum: false) }
        resetTouches()
    }

    /// Touches stop arriving when the window loses key status or the view leaves its window, again without
    /// an "ended" for the fingers on the pad; drop whatever the recogniser remembered.
    override func viewDidHide() {
        super.viewDidHide()
        cancelLongImageInput()
        sessionDidChange()
    }
    override func viewDidUnhide() { super.viewDidUnhide(); sessionDidChange() }
    @objc private func historyVisibilityChanged(_ note: Notification) {
        sessionDidChange()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        pixelPitch = DetailLimit.pitch(on:window?.screen)
        cancelPhotoTransition()
        longImageRepeatAtEdge = nil
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        historyVisibility.setVisible(false)
        historyWasVisible = false
        session.fileViewHistory.cancelWait(for: historyClient)
        viewReceipts.removeAll(keepingCapacity: true)
        center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        center.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        center.removeObserver(self, name: NSWindow.didChangeScreenNotification, object: nil)
        center.removeObserver(self, name: NSWindow.willEnterFullScreenNotification, object: nil)
        center.removeObserver(self, name: NSWindow.willExitFullScreenNotification, object: nil)
        resetTouches()
        resetContinuousZoom()
        stopInertiaAtZoomTarget()   // the display link belongs to the window it was made for
        stopWheelLink()
        cursorAutohide.stop()
        refreshPhotoTransitionCapture()
        guard let window else { return }
        center.addObserver(self, selector: #selector(historyVisibilityChanged(_:)),
                           name: NSWindow.didChangeOcclusionStateNotification, object: window)
        center.addObserver(self, selector: #selector(windowDidResignKey(_:)),
                           name: NSWindow.didResignKeyNotification, object: window)
        center.addObserver(self, selector: #selector(windowDidBecomeKey(_:)),
                           name: NSWindow.didBecomeKeyNotification, object: window)
        center.addObserver(self, selector: #selector(windowDidChangePhotoScreen(_:)),
                           name: NSWindow.didChangeScreenNotification, object: window)
        if window.isKeyWindow { cursorAutohide.activity() }
        for name in [NSWindow.willEnterFullScreenNotification, NSWindow.willExitFullScreenNotification] {
            center.addObserver(self, selector: #selector(windowWillChangeFullScreen(_:)), name: name, object: window)
        }
    }

    @objc private func windowDidResignKey(_ notification: Notification) {
        photoWheelInput.reset()
        cancelPhotoTransition()
        refreshPhotoTransitionCapture()
        cancelLongImageInput()
        resetTouches()
        resetContinuousZoom()
        folderScroll.buttonsReleased()
        stopInertiaAtZoomTarget()   // a pinch or right-button release may never come: a held zoom stretch goes too
        cursorAutohide.stop()
    }

    /// A freshly opened or re-focused window hides a resting cursor too, without waiting for a move.
    @objc private func windowDidBecomeKey(_ notification: Notification) {
        refreshPhotoTransitionCapture()
        cursorAutohide.activity()
    }

    private func refreshDisplayLimit() {
        contextCanvas?.refreshZoomGuard(refreshSamples:false)
        if contextSettings.mode == 0 { montage.updateGuard(detailLimit) }
    }
    @objc private func windowDidChangePhotoScreen(_ notification: Notification) {
        pixelPitch = DetailLimit.pitch(on:window?.screen)
        cancelPhotoTransition()
        renderLoop.invalidatePhotoTransitionOutput()
        refreshDisplayLimit()
    }

    @objc private func windowWillChangeFullScreen(_ notification: Notification) {
        cancelPhotoTransition()
        resetContinuousZoom()
        stopInertiaAtZoomTarget()
    }

    /// Touches stopped being delivered without every finger being seen lifting.
    private func resetTouches() {
        threeFingerSwipe.reset()
        touchCount = 0
        heldTrackpadSwipe = nil
        trackpadButton = nil
        ignoreTouchesUntilLift = false
        primaryClickGestures = PrimaryClickGestures()
        panFingerSign = 1
        scrollGuard.fingersLifted()
        longImageScroll.fingersLifted()
    }

    func trackPlaybackNavigation(_ points: [CGPoint], at time: TimeInterval) {
        guard let step = playbackThreeFingerSwipe.update(touches: points, at: time) else { return }
        switch step {
        case .next, .previous:
            stepThreeFingerSwipe(next: step == .next)
        default:
            break
        }
    }

    func cancelPlaybackNavigation() { playbackThreeFingerSwipe.reset() }

    private func stepThreeFingerSwipe(next: Bool, motion: PhotoStepMotion = .init()) {
        if session.go(by: next ? 1 : -1, transition: motion.transition, cinematic: motion.cinematic,
                      beforeMove: cancelCinematicRoute) {
            photoTransitionCadence = motion.cadence
        } else if session.playlist != nil {
            navigationFeedback(for: "end of photo list", pattern: .alignment)
        }
    }

    private func trackTouches(_ event: NSEvent) {
        // `.touching` is the full set of fingers on the pad right now.
        let points = event.touches(matching: .touching, in: self).map(\.normalizedPosition)
        let time = event.timestamp
        touchCount = points.count
        if points.isEmpty { longImageScroll.fingersLifted() }
        let statusTap = primaryClickGestures.touches(points, at: time, interval: NSEvent.doubleClickInterval)
        if statusTap, !ignoreTouchesUntilLift, heldTrackpadSwipe == nil, !isStripPressed() {
            onDoubleTapStatus?()
            navigationFeedback(for: "status bar")
        }
        if ignoreTouchesUntilLift {
            if points.isEmpty {
                ignoreTouchesUntilLift = false
                scrollGuard.fingersLifted()
            }
            return
        }
        if heldTrackpadSwipe == nil, let button = trackpadButton, touchCount == 3,
           !heldButtons.isEmpty, !isStripPressed() {
            if let start = dragStart, dragPoint != nil { restoreTransform(start) }
            if let start = rmbZoom?.start, rmbDragging { restoreTransform(start) }
            if button == 1 { MouseButtons.shared.release(.right, at: time) }
            endRMBZoom()
            cancelSubjectPan()
            dragPoint = nil
            primaryClickGestures = PrimaryClickGestures()
            dragStart = nil
            dragVelocity.reset()
            heldTrackpadSwipe = HeldTrackpadSwipe(button: button)
            refreshCursor()
        }
        if var swipe = heldTrackpadSwipe {
            guard swipe.input != .scroll else { return }
            let step = swipe.touches.update(touches: points, at: time)
            if swipe.touches.hasRecognizedSwipe { swipe.input = .touches }
            heldTrackpadSwipe = swipe
            if let step { performHeldTrackpadSwipe(step, at: time) }
            return
        }
        if points.isEmpty { scrollGuard.fingersLifted() }
        // A click held while two fingers swipe is the folder gesture; with the clicking finger counted it would
        // also look like a three-finger photo swipe. Start the swipe afresh once the button is up.
        if Settings.shared.config.folderScrollGesture, !heldButtons.isDisjoint(with: FolderScrollGesture.buttons) {
            threeFingerSwipe.reset()
            return
        }
        let continuingSwipe = threeFingerSwipe.hasRecognizedSwipe
        guard let step = threeFingerSwipe.update(touches: points, at: time, doubleTapInterval: NSEvent.doubleClickInterval) else { return }
        onPhotoShowInput?()
        DebugLog.log("three fingers -> \(step)")
        if step == .tap {
            performTrackpad(.threeTap, at: time)
            return
        }
        stopInertiaAtZoomTarget()
        // The first two fingers already panned (scroll starts with two); put the picture back where that
        // gesture found it, so neither this photo nor the next (which inherits the centre) keeps the shift.
        if let start = scrollGuard.swipeFired() {
            var t = session.transform
            t.center = start.center
            t.mode = start.mode
            session.transform = t
        }
        switch step {
        case .next, .previous:
            let motion = photoStep(.trackpad, at: time, repeated: continuingSwipe, direction: step == .next ? 1 : -1)
            stepThreeFingerSwipe(next: step == .next, motion: motion)
        case .up, .down:
            if !performTrackpad(step == .up ? .threeUp : .threeDown, at: time) {
                onShowStrip?(step == .up)
                navigationFeedback(for: "filmstrip")
            }
        case .doubleTap:
            guard let target = zoomBase.toggledFitAxis() else { return }
            session.noteManualZoom()
            invalidateSmartZoomRequest()
            session.subjectZoom = false
            subjectZoomPress = nil
            animateZoom(to: target)
            navigationFeedback(for: "fit height / width")
        case .tap: break
        }
    }

    /// If the user turns on the system three-finger page swipe, AppKit sends this as well as the raw
    /// touches; the touches already navigated, so ignoring it keeps one gesture to one step.
    override func swipe(with event: NSEvent) {}

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Takes focus and remembers where a drag starts. Any press catches a moving picture
    /// and holds a rubber-band spring where it shows.
    override func mouseDown(with event: NSEvent) {
        if ballOwner != nil { cancelTrackballFrames() }
        cancelCinematicRoute()
        if beginHeldTrackpadPress(event) { return }
        resetScrollGesture()
        invalidateSmartZoomRequest()
        stopInertia(catching: true)
        window?.makeFirstResponder(self)
        cursorAutohide.activity()
        endStaleRMBZoom()
        // While the right button zooms, the left one is ignored until the right is released; after a held-button
        // folder step, until every button is up.
        let mayAct = folderScroll.press(.left, held: heldButtons)
        guard rmbZoom == nil, mayAct else {
            releaseRubber()
            return
        }
        let p = viewPoint(event)
        panelPan = montage.frame == nil && contextCanvas == nil ? nil : p
        if panelPan != nil {
            montage.holdComposition()
            if montage.dirty { sessionDidChange() }
        }
        dragPoint = p
        primaryClickGestures.mouseDown(at: clickPoint(event), time: event.timestamp, touching: touchCount > 0)
        dragStart = session.transform
        dragVelocity.reset()
        dragVelocity.add(p, at: event.timestamp)
        if subjectPanEnabled {
            subjectPan.cancel()
            beginSubjectPan(.mouse, at: event.timestamp)
        }
        refreshCursor()
    }

    /// Left-button drag grabs the picture: it moves by exactly how far the cursor moved, so the image point
    /// that was grabbed stays under the cursor (cursor position rather than `deltaX/Y`, which would drift
    /// from the cursor wherever the system scales or drops deltas); past an image edge it stretches under the
    /// rubber band's resistance instead. The release velocity is tracked from the same positions.
    override func mouseDragged(with event: NSEvent) {
        if heldTrackpadSwipe?.button == event.buttonNumber { return }
        primaryClickGestures.mouseDragged(to: clickPoint(event))
        cursorAutohide.activity()
        MouseButtons.shared.moved(event)
        updatePointerPage(at: viewPoint(event))   // a drag moves the pointer too: the info panel follows its page
        guard rmbZoom == nil, !folderScroll.hasFired else { return }
        let p = viewPoint(event)
        guard let last = dragPoint else { dragPoint = p; return }
        dragPoint = p
        if let panelPan, let contextCanvas {
            dragVelocity.add(p, at:event.timestamp)
            contextCanvas.adjust(at: panelPan, delta: CGPoint(x: p.x-last.x, y: p.y-last.y))
            return
        }
        if let panelPan, montage.frame != nil {
            dragVelocity.add(p, at: event.timestamp)
            montage.adjust(at: panelPan, delta: CGPoint(x: p.x-last.x, y: p.y-last.y))
            sessionDidChange()
            return
        }
        dragVelocity.add(p, at: event.timestamp)
        DebugLog.log("drag \(p.x - last.x), \(p.y - last.y)")
        guard p != last else { return }
        // viewPoint is already physical pixels, y down: a cursor moving down moves the content down (+dy).
        session.cancelPhotoTransition()
        session.noteManualPan()
        panPhoto(by: CGVector(dx: p.x - last.x, dy: p.y - last.y), input: .mouse, at: event.timestamp, elastic: true)
    }

    override func mouseUp(with event: NSEvent) {
        if endHeldTrackpadPress(event) { return }
        let browse = primaryClickGestures.mouseUp(at: clickPoint(event), interval: NSEvent.doubleClickInterval, systemPair: event.clickCount > 0 && event.clickCount.isMultiple(of: 2))
        let wasDragging = dragPoint != nil && panelPan == nil
        let releasedPanel = panelPan
        panelPan = nil
        validateSubjectPanOwner()
        let held = subjectPanEnabled ? subjectPan.endMouse() : []
        dragPoint = nil
        dragStart = nil
        cursorAutohide.activity()
        refreshCursor()
        endStaleRMBZoom()
        folderScroll.release(.left, held: heldButtons)
        if browse {
            releaseRubber()
            onTabAction?(.browse)
            return
        }
        if let releasedPanel, Settings.shared.config.dragInertia, !reducePhotoMotion {
            let velocity = dragVelocity.releaseVelocity(at: event.timestamp)
            dragVelocity.reset()
            let glide = InertiaCoast(velocity: velocity, decayPerMillisecond: Settings.shared.config.inertiaDeceleration)
            if window != nil, let motion = PanelCoast(panelZoom,at:releasedPanel,motion:.pan(glide)) {
                panelCoast = motion
                ensureInertiaLink()
            }
            return
        }
        guard wasDragging, rmbZoom == nil else {
            releaseRubber()
            return
        }
        // `drag-inertia=no`: no glide; a stretch still springs back, from rest.
        let velocity = Settings.shared.config.dragInertia ? dragVelocity.releaseVelocity(at: event.timestamp) : .zero
        let v = held.removing(from: velocity)
        dragVelocity.reset()
        DebugLog.log("drag release velocity \(v.dx), \(v.dy)")
        // An axis held past an edge springs back with the release velocity on it; the other one glides.
        let stretched = session.transform.offset
        releaseRubber(velocity: v)
        let glide = CGVector(dx: stretched.dx == 0 ? v.dx : 0, dy: stretched.dy == 0 ? v.dy : 0)
        if glide != .zero { startInertia(velocity: glide) }
    }

    private func clickPoint(_ event: NSEvent) -> CGPoint {
        // The image transform can change between the two presses.
        event.locationInWindow
    }

    // MARK: Cursor

    // An open hand over a picture that a drag can move (`canPan`), a closed one while the left button holds
    // it, the arrow otherwise; and `CursorAutohide` hides it once the mouse rests. The tracking area brings
    // `cursorUpdate` on entering the view and `mouseMoved` for the autohide countdown, in the key window only.

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .mouseMoved, .mouseEnteredAndExited,
                                                              .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    override func cursorUpdate(with event: NSEvent) {
        shownCursor = nil   // the system (a window edge, the title bar) may have set another one meanwhile
        refreshCursor()
    }

    /// Also re-checks the shape: leaving the thumbnail strip (which sets the arrow over the picture's lower edge)
    /// brings no `cursorUpdate` here, since this view's tracking area spans the strip too.
    override func mouseMoved(with event: NSEvent) {
        cursorAutohide.activity()
        refreshCursor()
        updatePointerPage(at: viewPoint(event))
        // A held button's travel comes from `MouseButtons`' own monitor of every mouse-moved event (M4c spec §12.2).
    }
    override func mouseEntered(with event: NSEvent) { cursorAutohide.activity() }
    override func mouseExited(with event: NSEvent) {
        shownCursor = nil
        updatePointerPage(at: nil)
    }

    /// The page of the pair under `point` (view pixels; nil: the pointer left), told when it changed.
    private func updatePointerPage(at point: CGPoint?) {
        lastPointer = point
        let page = point.flatMap(page(at:))
        guard page != pointerPage else { return }
        pointerPage = page
        onPointerPageChanged?()
    }

    /// The page of the pair on screen under `point` (view pixels), nil off the pages or for one page.
    private func page(at point: CGPoint) -> Int? {
        session.shownLayout?.page(at: session.transform.imagePoint(forView: point))
    }

    /// An overlay that takes the mouse (the cheat sheet, the info panel) opened or closed: the cursor is chosen afresh, since the
    /// remembered shape may no longer be the one on screen.
    func overlayDidChange(blocksSubjectPan: Bool = false) {
        if isCheatSheetOpen() { cancelPhotoTransition() }
        if blocksSubjectPan { cancelSubjectPan() } else { validateSubjectPanOwner() }
        shownCursor = nil
        refreshCursor()
    }

    /// The shape for the current state.
    private var pictureCursor: NSCursor {
        guard session.image != nil, session.transform.canPan else { return .arrow }
        return dragPoint != nil ? .closedHand : .openHand
    }

    /// Whether the cursor is over this view and not over something on top of it (the thumbnail strip, the info panel;
    /// the stats bar is never hit). Over the panel there is no hand and no autohide, and since the panel is a sibling on
    /// top, its clicks, drags and scrolls never reach this view.
    private var isMouseOverPicture: Bool {
        guard let window, window.isKeyWindow, let content = window.contentView else { return false }
        // hitTest takes a point in the receiver's superview, which for the content view is window space.
        let p = window.mouseLocationOutsideOfEventStream
        return content.hitTest(content.superview?.convert(p, from: nil) ?? p) === self
    }

    /// Sets `pictureCursor` when it changed and the cursor is over the picture. A drag that has left the
    /// view keeps its closed hand; released out there, it leaves the arrow behind (nothing else would
    /// replace the hand until the cursor reaches another tracking area).
    private func refreshCursor() {
        // Home covers the picture (its tracking area still hears every move): the cursor is Home's, an arrow.
        if isCovered() {
            if shownCursor != nil { NSCursor.arrow.set() }
            shownCursor = nil
            return
        }
        guard dragPoint != nil || isMouseOverPicture else {
            if shownCursor === NSCursor.closedHand { NSCursor.arrow.set() }
            shownCursor = nil
            return
        }
        let cursor = pictureCursor
        guard cursor !== shownCursor else { return }
        shownCursor = cursor
        cursor.set()
    }

    // MARK: Drag inertia

    // The render clock integrates the released glide and spring. The main link
    // observes presentations, updates the session, and delivers detent feedback.

    private func startInertia(velocity: CGVector) {
        interruptInertialFlight()
        coast = nil          // a spring released with it keeps running on the link
        zoomCoast = nil
        guard window != nil else { return }
        let c = InertiaCoast(velocity: velocity, decayPerMillisecond: Settings.shared.config.inertiaDeceleration)
        guard !c.isFinished else { return }
        coast = c
        ensureInertiaLink()
    }

    /// The right-button zoom keeps going after release, around the press anchor and under the drag's stops.
    private func startZoomInertia(_ z: RMBZoomCoast) {
        stopInertia()
        guard window != nil, !z.isFinished else { return }
        zoomCoast = z
        ensureInertiaLink()
    }

    private func startRenderInertiaIfNeeded() {
        guard inertialFlight == nil, zoomAnimation == nil, !cinematic.isMoving,
              gridOpening == nil, !session.hasPhotoTransition, window != nil, !isCovered(),
              let owner = session.entry?.url, owner == session.playlist?.current, session.image != nil else { return }
        let inertia: ViewerMotionSample.Inertia
        if let zoomCoast { inertia = .zoom(zoomCoast, landedOnStop: false) }
        else if coast != nil || rubber.isAnimating { inertia = .pan(coast, rubber) }
        else { return }
        let flight = InertialFlight(owner: owner, from: session.transform, inertia: inertia, started: CACurrentMediaTime())
        inertialFlight = flight
        lastInertialPresentation = 0
        renderLoop.setViewerMotion(flight)
    }

    private func ownsInertialFlight(_ flight: InertialFlight) -> Bool {
        session.entry?.url == flight.owner && session.playlist?.current == flight.owner
            && session.transform.imageSize == flight.from.imageSize && session.transform.viewSize == flight.from.viewSize
    }

    private func applyInertialSample(_ sample: ViewerMotionSample, settling: Bool) {
        switch sample.inertia {
        case .pan(let glide, let spring):
            coast = glide
            rubber = spring
        case .zoom(let glide, _):
            zoomCoast = sample.finished ? nil : glide
        case nil: return
        }
        if settling { session.finishMotion(at: sample.transform) }
        else { session.applyMotionFrame(sample.transform) }
        if case .zoom(let glide, let landed) = sample.inertia {
            zoomStopFeedback(justHit: landed)
            rmbZoomFeedback(scale: sample.transform.scale, stretch: 1, limits: glide.zoom.start.scaleLimits, justHit: landed)
        }
    }

    private func interruptInertialFlight() {
        guard let flight = inertialFlight else { return }
        let displayed = flight.presentation.latest
        inertialFlight = nil
        renderLoop.clearViewerMotion(flight)
        if ownsInertialFlight(flight), let displayed, displayed.time > lastInertialPresentation {
            applyInertialSample(displayed.sample, settling: true)
        }
    }

    private func advanceInertialPresentation(_ flight: InertialFlight) {
        guard ownsInertialFlight(flight), !isCovered(), window?.occlusionState.contains(.visible) == true,
              !isHiddenOrHasHiddenAncestor else {
            interruptInertialFlight()
            coast = nil
            zoomCoast = nil
            rubber.reset()
            stopInertiaLink()
            return
        }
        let displayed = flight.presentation.latest
        let latest = flight.latest
        if latest.finished {
            // A dropped final drawable must not leave the UI driver alive.
            // Committing the final transform also requests an ordinary frame.
            inertialFlight = nil
            stopInertiaLink()
            applyInertialSample(latest, settling: true)
            renderLoop.clearViewerMotion(flight)
        } else if let displayed, displayed.time > lastInertialPresentation {
            lastInertialPresentation = displayed.time
            applyInertialSample(displayed.sample, settling: false)
        }
    }

    // MARK: Zoom animation

    // M4b spec §2. A discrete zoom (a key, smart zoom, the spring-back of the zoom rubber band) plays out over
    // `zoom-animation` ms on the inertia link: each tick sets `ZoomAnimation.transform(at:)` for the frame's target
    // time, the last one the target itself. A new zoom key starts from the frame on screen; a gesture stops it on that
    // frame (`stopInertia`); a navigation, a resize or an orientation change jumps to the target first (`settleZoom`).

    /// The transform a zoom key or smart zoom computes its target from: the target of a running animation, so `+ + +`
    /// adds steps to the previous target rather than to a frame on the way (spec §2.3).
    private var zoomBase: ViewTransform { session.zoomTarget ?? session.transform }

    /// Animates the zoom to `target` (instantly with `zoom-animation=0`, then no target is set). It starts from the
    /// frame on screen (`session.transform`: a running animation's last tick, its offset and stretch included, so it
    /// goes on from where it is), and stops the other motions (a pan glide, the right-button coast, a pan spring)
    /// without settling.
    /// The photo on screen whose view late subjects may still move (smart zoom spec §5): when it came, and the view it
    /// came with (any zoom, pan or command since changes it, whatever the input).
    private var smartZoomArrival = SmartZoomArrival()
    private var subjectGlide: (url: URL, shownAt: CFTimeInterval, cameWith: ViewTransform)?

    /// The subjects of `url` are in: with `step-pan=subject`, a photo a step brought glides to them if it came within
    /// `SubjectGlide.window` and its view is still the one it came with (`SubjectGlide`); otherwise the view stays.
    func subjectsArrived(for url: URL, boxes: SubjectBoxes?) {
        if let boxes, montage.owner == url, session.cinematicVisit?.sameMontagePhoto(as: montageVisit) == true {
            montage.receive(boxes, analyze: montageScene)
            sessionDidChange()
            onSmartZoomChanged?()
            return
        }
        // A ⇧Z or 3 waiting for these boxes answers itself (`subjectZoomArrived`): no glide under it.
        guard !session.hasCinematicFraming, !session.isLongImageFramingActive, subjectZoomPress?.url != url, framePress?.photo != url,
              session.manualZoomPhoto != url, session.smartZoom.mode != .off else { return }
        // Both active modes own the point of interest, including slow results, until manual input cancels it.
        guard let boxes, let glide = subjectGlide,
              SubjectGlide.shouldGlide(shownAt: glide.shownAt, now: glide.shownAt,
                                       cameWith: glide.cameWith, now: session.zoomTarget ?? session.transform,
                                       samePhoto: glide.url == url && session.entry?.url == url) else { return }
        let rules = session.zoomRules(url)
        var target = session.zoomTarget ?? session.transform
        let framed = session.smartFraming(url, shown: target, boxes: boxes)
        if let framed {
            subjectGlide = nil
            if framed != target { animateZoom(to: framed) }
            return
        }
        let centre = PhotoSwitchView.subjectCentre(boxes, rules: rules, imageSize: target.imageSize, viewSize: target.viewSize)
        target.center = centre
        guard target.clamped.center != (session.zoomTarget ?? session.transform).clamped.center else { return }
        subjectGlide = nil   // once
        animateZoom(to: target)
    }

    /// A manual percentage overrides this photo without disabling the next photo's SmartZoom.
    func setManualZoom(percent: Double) {
        guard percent.isFinite, percent > 0, percent <= 6400, session.entry != nil else { return }
        if let contextCanvas { contextCanvas.setZoom(.actual(percent/100)); return }
        let base = zoomBase
        session.noteManualZoom()
        invalidateSmartZoomRequest()
        session.subjectZoom = false
        subjectZoomPress = nil
        animateZoom(to: base.withMode(.actual(percent / 100)))
    }

    func animateZoom(to target: ViewTransform) {
        gridOpening?.manualInput()
        cancelCinematicRoute()
        cancelSubjectPan()
        interruptInertialFlight()
        if let flight = zoomFlight {
            let displayed = flight.presentation.latest?.sample.transform
            renderLoop.clearViewerMotion(flight)
            zoomFlight = nil
            if let displayed, flight.owner == session.entry?.url,
               displayed.viewSize == session.transform.viewSize, displayed.imageSize == session.transform.imageSize {
                session.transform = displayed
            }
        }
        let now = CACurrentMediaTime()
        let from = session.transform
        zoomAnimation = nil
        stopInertiaLink()
        coast = nil
        zoomCoast = nil
        rubber.reset()   // the pan stretch on screen, if any, is in `from`: the animation takes it to the target
        let ms = Settings.shared.config.zoomAnimationMilliseconds
        let speed = session.smartZoom.mode == .off ? 1 : montageOptions.tuning.speed
        let animation = ZoomAnimation(from: from, to: target, start: now, duration: Double(ms) / 1000 / speed)
        guard window != nil, !animation.isFinished(at: now) else {
            session.transform = target
            session.zoomTarget = nil
            return
        }
        DebugLog.log("zoom animation \(from.drawnScale) -> \(target.scale) (\(target.mode)) in \(ms) ms")
        zoomAnimation = animation
        zoomFrames = 0
        session.zoomTarget = target
        if let owner = session.entry?.url, gridOpening == nil, !session.hasPhotoTransition {
            let flight = ZoomFlight(owner: owner, animation: animation)
            zoomFlight = flight
            renderLoop.setViewerMotion(flight)
        }
        ensureInertiaLink()
    }

    /// One frame of the zoom animation at the frame's target time. It is over when the session moved its target
    /// (`settleZoom`, or a gesture's `stopInertia`), or when the image or view size changed under it.
    private func zoomAnimationTick(at time: CFTimeInterval) {
        guard let a = zoomAnimation else { return }
        let now = session.transform
        guard session.zoomTarget == a.to, now.imageSize == a.to.imageSize, now.viewSize == a.to.viewSize else {
            zoomAnimation = nil
            clearZoomFlight()
            if session.zoomTarget == a.to { session.zoomTarget = nil }
            DebugLog.log("zoom animation dropped after \(zoomFrames) frames")
            return
        }
        zoomFrames += 1
        guard a.isFinished(at: time) else {
            session.applyMotionFrame(a.transform(at: time))
            return
        }
        let completed = zoomFlight
        zoomFlight = nil
        zoomAnimation = nil
        session.transform = a.to
        if let completed { renderLoop.clearViewerMotion(completed) }
        if zoomAnimation == nil, session.zoomTarget == a.to { session.zoomTarget = nil }
        DebugLog.log("zoom animation done in \(zoomFrames) frames, \(Int(((time - a.start) * 1000).rounded())) ms")
    }

    /// A gesture takes over: a running zoom animation stops on the frame on screen (its last tick), without the clamp
    /// residual (`offset`; the stored centre stays, so geometry reads it clamped, as `ZoomAnimation.settled`), and its
    /// stretch goes at once (a zoom gesture starts from none, as from offset 0). One the session already jumped to its
    /// target (or that a new image or view size made stale) is just dropped.
    private func stopZoomAnimation() {
        guard let a = zoomAnimation else { return }
        zoomAnimation = nil
        let displayed = zoomFlight.flatMap { flight in
            flight.owner == session.entry?.url ? flight.presentation.latest?.sample.transform : nil
        }
        clearZoomFlight()
        guard session.zoomTarget == a.to else { return }
        let now = displayed ?? session.transform
        if now.imageSize == a.to.imageSize, now.viewSize == a.to.viewSize {
            session.transform = now.withStretch(nil)   // zeroes the offset too
        }
        session.zoomTarget = nil
        DebugLog.log("zoom animation stopped by a gesture after \(zoomFrames) frames")
    }

    private func clearZoomFlight() {
        if let zoomFlight { renderLoop.clearViewerMotion(zoomFlight) }
        zoomFlight = nil
    }

    /// Starts the link unless it already runs (a spring and a glide share it).
    private func ensureInertiaLink() {
        startRenderInertiaIfNeeded()
        guard inertiaLink == nil, window != nil else { return }
        inertiaLastTimestamp = nil
        let link = displayLink(target: DisplayLinkTarget { [weak self] in self?.inertiaTick($0) },
                               selector: #selector(DisplayLinkTarget.tick(_:)))
        link.add(to: .main, forMode: .common)
        inertiaLink = link
    }

    private func stopInertiaLink() {
        panelCoast = nil
        inertiaLink?.invalidate()
        inertiaLink = nil
        inertiaLastTimestamp = nil
    }

    /// Ends a coast at once; a no-op when none runs. The single place that tears it down. A catching press
    /// (`catching`: a left press, fingers on the trackpad) holds a rubber-band stretch where it shows, for the drag or
    /// the release that follows; anything else drops the stretch at once (M4a spec §2.1: a zoom, a key, a step, a new
    /// photo start from offset 0). A zoom animation stops on its current frame (`stopZoomAnimation`): callers that
    /// are not gestures (a navigation, a resize) call `session.settleZoom()` first, so it ends at its target instead.
    private func stopInertia(catching: Bool = false, keepingCinematicArrival: Bool = false) {
        // Image adoption can have armed a route for the incoming photo. Its driver has not started yet.
        if !keepingCinematicArrival || cinematic.isMoving { cancelCinematicRoute() }
        interruptInertialFlight()
        stopInertiaLink()
        coast = nil
        zoomCoast = nil
        stopZoomAnimation()
        if catching { grabRubber() } else { dropStretch() }
    }

    /// `stopInertia` for what is not a gesture (a step, a folder step, the window losing focus or going full screen):
    /// a running zoom animation jumps to its target first (M4b spec §2.3), and a zoom stretch a gesture held when its
    /// release never came goes too.
    private func stopInertiaAtZoomTarget(keepingCinematicArrival: Bool = false) {
        if !keepingCinematicArrival { cancelCinematicRoute() }
        cancelSubjectPan()
        session.settleZoom()
        stopInertia(keepingCinematicArrival: true)
        let t = session.transform
        if t.stretch != nil { session.transform = t.withStretch(nil) }
    }

    /// An explicit save commits the requested zoom and stops coasting/elastic motion before capture.
    func settleForFramingReference() -> ViewTransform {
        stopInertiaAtZoomTarget()
        let target = session.transform.withStretch(nil).clamped
        if target != session.transform { session.transform = target }
        return target
    }

    private func inertiaTick(_ link: CADisplayLink) {
        if link === inertiaLink, let panel = panelCoast {
            guard !cameraPlaying, !isCovered(), !reducePhotoMotion,
                  window?.occlusionState.contains(.visible) == true else { stopInertiaLink(); return }
            let dt = link.targetTimestamp - (inertiaLastTimestamp ?? link.timestamp)
            inertiaLastTimestamp = link.targetTimestamp
            guard dt > 0 else { return }
            let running = panel.advance(panelZoom,dt:min(dt,0.05))
            if panel.landed {
                zoomStopFeedback(justHit:true)
                MouseHaptics.shared.zoomStop()
            }
            if !running { stopInertiaLink() }
            if contextCanvas == nil { sessionDidChange() }
            return
        }
        if link === inertiaLink, cinematic.isMoving {
            #if DEBUG
            let observe = cinematicBenchTick
            let cpu = observe == nil ? 0 : ThreadCPU.milliseconds()
            defer { observe?(link.targetTimestamp, ThreadCPU.milliseconds() - cpu) }
            #endif
            if validateCinematicOwner() { cinematic.tick(at: link.targetTimestamp) }
            return
        }
        if link === inertiaLink, zoomAnimation == nil {
            startRenderInertiaIfNeeded()
            if let flight = inertialFlight {
                advanceInertialPresentation(flight)
                return
            }
        }
        guard link === inertiaLink, coast != nil || zoomCoast != nil || zoomAnimation != nil || rubber.isAnimating else {
            link.invalidate()
            if link === inertiaLink { stopInertiaLink() }
            return
        }
        let last = inertiaLastTimestamp ?? link.timestamp
        inertiaLastTimestamp = link.targetTimestamp
        let dt = min(link.targetTimestamp - last, 0.05)
        guard dt > 0 else { return }
        if zoomAnimation != nil {
            zoomAnimationTick(at: link.targetTimestamp)
            if link === inertiaLink, zoomAnimation == nil, !cinematic.isMoving,
               coast == nil, zoomCoast == nil, !rubber.isAnimating { stopInertiaLink() }
            return
        }
        if zoomCoast != nil { zoomInertiaTick(dt: dt); return }
        let sample = ViewerMotionSample(transform: session.transform, finished: false, inertia: .pan(coast, rubber))
            .advancingInertia(dt: dt)
        applyInertialSample(sample, settling: sample.finished)
        if sample.finished { stopInertiaLink() }
    }

    // MARK: Debug: LOUPE_AUTOPAN

    /// A key's action, as `keyDown` performs it (`LOUPE_AUTOPAN_MODE=keys`).
    func debugPerform(_ action: KeyAction) {
        perform(action, at: ProcessInfo.processInfo.systemUptime, source: .keyboard)
    }

    /// A pinch held `factor` past the upper zoom limit about the view centre and released: the spring-back.
    func debugSpringBack(factor: Double) {
        let t = session.transform, centre = CGPoint(x: t.viewSize.width / 2, y: t.viewSize.height / 2)
        stopInertia()
        session.transform = t.zoomed(toScale: t.scaleLimits.upperBound, anchor: centre)
            .withStretch(ZoomStretch(factor: factor, anchor: centre))
        springBackZoom()
    }

    /// A drag by `delta` view px, as `mouseDragged` moves the picture (the rubber band included).
    func debugDrag(by delta: CGVector) {
        session.transform = rubber.pan(by: delta, on: session.transform)
    }

    /// A drag released at `velocity` view px/s, as `mouseUp`: a held stretch springs back, the rest glides.
    func debugRelease(velocity v: CGVector) {
        let stretched = session.transform.offset
        releaseRubber(velocity: v)
        let glide = CGVector(dx: stretched.dx == 0 ? v.dx : 0, dy: stretched.dy == 0 ? v.dy : 0)
        if glide != .zero { startInertia(velocity: glide) }
    }

    #if DEBUG
    func debugZoomRelease(velocity: Double, stops: [ZoomStop]) {
        let transform = session.transform
        let anchor = CGPoint(x: transform.viewSize.width / 2, y: transform.viewSize.height / 2)
        let zoom = RMBZoom(anchor: anchor, transform: transform, pointsPerDoubling: RMBZoom.pointsPerDoubling)
        startZoomInertia(RMBZoomCoast(zoom: zoom, stops: ZoomStopGesture(transform: transform, stops: stops),
                                      doublings: 0, velocity: velocity))
    }
    #endif

    // MARK: Rubber band

    /// Fingers lifted or the button released: a held stretch springs back with `velocity` (px/s) on its axis.
    private func releaseRubber(velocity: CGVector = .zero) {
        interruptInertialFlight()
        let t = session.transform
        let released = rubber.release(velocity: velocity, on: t)
        if released != t { session.transform = released }
        if rubber.isAnimating { ensureInertiaLink() }
    }

    /// A press or fingers during a spring: it stops where it shows (the link is already stopped).
    private func grabRubber() {
        guard rubber.isAnimating else { return }
        let t = session.transform
        let held = rubber.grab(on: t)
        if held != t { session.transform = held }
    }

    /// The stretch goes at once, without a spring.
    private func dropStretch() {
        rubber.reset()
        let t = session.transform
        if t.offset != .zero { session.transform = t.withOffset(.zero) }
    }

    /// `rubber-band` after a config reread: turned off, a stretch on screen goes at once.
    func setRubberBand(_ on: Bool) {
        guard rubber.enabled != on else { return }
        interruptInertialFlight()
        rubber.enabled = on
        if !on { dropStretch() }
        if coast != nil || rubber.isAnimating { ensureInertiaLink() }
    }

    private func zoomInertiaTick(dt: TimeInterval) {
        guard let z = zoomCoast else { return }
        // Like the drag, the glide is computed from the transform at the press: if the image or the view size
        // changed since, that transform is stale and writing it back would jump the picture.
        let now = session.transform
        guard now.imageSize == z.zoom.start.imageSize, now.viewSize == z.zoom.start.viewSize else {
            stopInertia()
            return
        }
        let sample = ViewerMotionSample(transform: now, finished: false, inertia: .zoom(z, landedOnStop: false))
            .advancingInertia(dt: dt)
        applyInertialSample(sample, settling: sample.finished)
        if sample.finished { stopInertia() }
    }

    // MARK: Right-button zoom

    // Spec §8.2: hold the right button and drag vertically; up zooms in, exponentially (`RMBZoom`), with
    // the image point under the press staying put.

    override func menu(for event: NSEvent) -> NSMenu? { nil }

    func showFramingFeedbackMenu(at event: NSEvent? = nil, isEnabled: @escaping () -> Bool = { true }) {
        guard isEnabled(), !isCovered(), session.image != nil, session.currentPages?.second == nil else { return }
        let location = convert(event?.locationInWindow ?? window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
        let pixels = convertToBacking(location)
        let t = settleForFramingReference()
        let image = t.imagePoint(forView: .init(x: pixels.x, y: t.viewSize.height - pixels.y))
        let point = CGPoint(x: image.x / t.imageSize.width, y: image.y / t.imageSize.height)
        guard let prepare = onFramingFeedbackMenu else { return }
        let source = session.entry?.url, stamp = session.entry?.sourceStamp
        let normalized = bounds.contains(location) ? point : nil
        feedbackMenuTask?.cancel()
        feedbackMenuTask = Task { [weak self] in
            let menu = await prepare(normalized)
            guard let self, !Task.isCancelled, let menu, isEnabled(), !isCovered(), window?.isKeyWindow == true,
                  window?.attachedSheet == nil, session.entry?.url == source, session.entry?.sourceStamp == stamp,
                  session.transform == t else { return }
            menu.popUp(positioning: nil, at: location, in: self)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if ballOwner != nil { cancelTrackballFrames() }
        rightPressWasPlaying = cameraPlaying
        cancelCinematicRoute()
        feedbackMenuTask?.cancel()
        if beginHeldTrackpadPress(event) { return }
        if let old = photoScrub {
            photoScrub = nil
            finishPhotoScrub(old, cancel:true)
        }
        resetScrollGesture()
        DebugLog.log("mouse button 1 down")
        MouseButtons.shared.press(.right, at: event.timestamp)   // the first button of a chord (`MBTN_RIGHT+…`)
        // A modifier by itself does not cancel or freeze pending composition.
        if MouseButtons.shared.rightZoomSuppressed {
            window?.makeFirstResponder(self)
            cursorAutohide.activity()
            return
        }
        // A left drag in progress holds a stretch; an ignored right press must not drop it. A press that starts the
        // zoom drops it below (the zoom starts from offset 0).
        stopInertia(catching: dragPoint != nil && heldButtons.contains(.left))
        window?.makeFirstResponder(self)
        cursorAutohide.activity()
        // A left-button drag already owns the picture; the right press is ignored until it ends
        // (unless its release was lost, and the left button is in fact up).
        if dragPoint != nil, !heldButtons.contains(.left) { dragPoint = nil }
        let mayAct = folderScroll.press(.right, held: heldButtons)
        guard dragPoint == nil, mayAct else { return }
        cancelSubjectPan()
        // The travel is measured from the pointer; only the zoom's anchor follows `zoom-anchor` (the subject or the
        // centre may be far from the pointer, and measuring from there jumped the zoom on the first move).
        let pointer = viewPoint(event)
        photoDrag = nil
        layoutDrag = false
        if contextCanvas != nil, let url = session.playlist?.current {
            montageDrag = MontageDrag(url: url, start: pointer, last: pointer, timestamp: event.timestamp,
                                      zoom:beginMontageZoom(at:pointer,timestamp:event.timestamp))
            return
        }
        if touchCount == 0, !cinemaEnabled, !montage.timeline, session.cinematicVisit != nil,
           !session.isLongImageFramingActive, !isStripPressed() {
            let location = convert(event.locationInWindow, from: nil)
            photoDrag = PhotoScrubGesture(start: CGPoint(x: location.x, y: -location.y), width: bounds.width)
        }
        if montage.frame != nil, let url = montage.owner, touchCount == 0 {
            montage.holdComposition()
            montageDrag = MontageDrag(url:url,start:pointer,last:pointer,timestamp:event.timestamp,
                                      zoom:beginMontageZoom(at:pointer,timestamp:event.timestamp))
            sessionDidChange()
            return
        }
        let p = gestureAnchor(pointer, leaving: false)   // a click or a chord is no zoom: it leaves on the drag
        let config = Settings.shared.config
        rmbZoom = RMBZoom(anchor: p, transform: session.transform,
                          pointsPerDoubling: RMBZoom.pointsPerDoubling(speed: config.rmbZoomSpeed),
                          inverted: config.rmbZoomInvert)
        rmbVelocity.reset()
        rmbDy = 0
        rmbStops = ZoomStopGesture(transform: session.transform, stops: activeZoomStops,
                                   rubber: config.zoomRubberBand, fixed: zoomStopMode == .fixed,
                                   breakaway: config.zoomStopBreakaway, at: event.timestamp)
        rmbAxis.reset()
        rmbPress = pointer
        rmbCentring = subjectCentring(session.transform)
        rmbDragging = false
        rmbBumps = ZoomBumps()
    }

    /// Zoom follows the cursor's *cumulative* vertical travel since the press (absolute positions, not
    /// chained per-event deltas), so it is exact and drifts nowhere. Screen y is down, so a cursor moving
    /// up gives a negative `dyPoints`, which zooms in (out with `rmb-zoom-invert`: the travel goes through
    /// `RMBZoom.doublings(dyPoints:)` for the zoom, its velocity and its glide alike). The press-to-release drag is
    /// one zoom-stop gesture.
    override func rightMouseDragged(with event: NSEvent) {
        if heldTrackpadSwipe?.button == event.buttonNumber { return }
        cursorAutohide.activity()
        MouseButtons.shared.moved(event)
        // After a right+button chord the right button does not zoom until it is released (spec §3.3).
        if MouseButtons.shared.rightZoomSuppressed {
            if rmbZoom != nil { endRMBZoom() }
            return
        }
        if trackPhotoScrub(event) { return }
        // Cinema also owns horizontal drags when a single-photo camera or a still
        // composition has no montage timeline yet. Start a take on the same photo.
        if montageDrag == nil, cinemaEnabled, !rmbDragging, let press = rmbPress,
           canPreviewCinematicRoute, !folderScroll.hasFired, touchCount == 0 {
            let p = viewPoint(event)
            _ = rmbAxis.project(x: (p.x - press.x) / backing, y: (p.y - press.y) / backing)
            if rmbAxis.axis == .horizontal, let url = session.entry?.url {
                MouseButtons.shared.claimRightDrag()
                endRMBZoom()
                explicitMontage = url
                sessionDidChange()
                if montage.owner == url, montage.frame != nil {
                    montage.pause()
                    montageDrag = MontageDrag(url: url, start: press, last: press, timestamp: event.timestamp)
                }
            }
        }
        if var drag = montageDrag {
            guard (contextCanvas != nil || drag.url == montage.owner), !folderScroll.hasFired else { return }
            let p = viewPoint(event)
            let x = (p.x - drag.start.x)/backing, y = (p.y - drag.start.y)/backing
            if drag.axis == nil {
                guard max(abs(x),abs(y)) >= RMBZoom.clickSlopPoints else { return }
                drag.axis = abs(x) > abs(y) && (contextCanvas != nil || montage.timeline || cinemaEnabled) ? .time : .zoom
                if drag.axis == .time {
                    MouseButtons.shared.claimRightDrag()
                    if contextCanvas == nil && !montage.timeline {
                        guard canPreviewCinematicRoute else { return }
                        montage.rebuild(play: true)
                        montage.pause()
                    }
                }
            }
            switch drag.axis {
            case .time:
                let seconds = (p.x - drag.last.x)/backing/145
                let dt = event.timestamp - drag.timestamp
                if dt > 0 { drag.speed = max(-5, min(6, seconds/dt)) }
                if let contextCanvas {
                    if contextCinemaEnabled { contextCanvas.scrub(seconds) }
                    else { contextCanvas.travel(seconds*145, began: drag.last == drag.start) }
                }
                else { montage.seek(seconds) }
            case .zoom:
                let config = Settings.shared.config
                let points = RMBZoom.pointsPerDoubling(speed:config.rmbZoomSpeed)
                guard var gesture = drag.zoom else { return }
                MouseButtons.shared.claimRightDrag()
                let cumulative = (p.y-drag.start.y)/backing
                let doublings = (config.rmbZoomInvert ? cumulative : -cumulative)/points
                if drag.last == drag.start { drag.zoomVelocity.add(0,at:drag.timestamp) }
                drag.zoomVelocity.add(doublings,at:event.timestamp)
                gesture.proposed = gesture.startScale*exp2(doublings)
                guard let result = panelZoom.applyZoom(&gesture,at:event.timestamp) else { montageDrag = nil; return }
                drag.zoom = gesture
                zoomStopFeedback(justHit:result.justHit)
                switch result.bump {
                case .limit: MouseHaptics.shared.limit()
                case .stop: MouseHaptics.shared.zoomStop()
                case nil: break
                }
            case nil: return
            }
            drag.last = p
            drag.timestamp = event.timestamp
            montageDrag = drag
            sessionDidChange()
            return
        }
        guard let zoom = rmbZoom, let press = rmbPress, var stops = rmbStops else { return }
        // The zoom is computed from the transform at the press. If the image or the view size changed since
        // (arrow key or wheel mid-drag, window resize, full screen), that transform is stale and writing it
        // back would jump the picture: end the zoom instead.
        let now = session.transform
        guard now.imageSize == zoom.start.imageSize, now.viewSize == zoom.start.viewSize else {
            endRMBZoom()
            return
        }
        let p = viewPoint(event)
        let k = backing
        if !rmbDragging {
            // Below the slop it is still a click: do nothing, so a shaky click never changes the zoom.
            let delta = rmbAxis.project(x: (p.x - press.x) / k, y: (p.y - press.y) / k)
            guard rmbAxis.axis == .vertical, abs(delta.y) >= RMBZoom.clickSlopPoints else { return }
            MouseButtons.shared.claimRightDrag()
            rmbDragging = true
            gridOpening?.manualInput()
            invalidateSmartZoomRequest()
            session.subjectZoom = false
        }
        session.cancelPhotoTransition()
        let dy = (p.y - press.y) / k
        let doublings = zoom.doublings(dyPoints: dy)
        let r = stops.constrain(zoom.scale(doublings: doublings), at: event.timestamp)
        rmbStops = stops
        rmbDy = dy
        rmbVelocity.add(doublings, at: event.timestamp)
        DebugLog.log("rmb zoom dy \(dy) pt -> \(r.scale)\(r.hitStop.map { " stop \($0)" } ?? "")"
                     + (stops.stretch == 1 ? "" : " stretch \(stops.stretch)"))
        // Past a zoom limit (`zoom-rubber-band`) the stretch is about the press anchor, where `RMBZoom` pins the image.
        let zoomed = rmbCentring.map { centred($0, zoom.start, scale: r.scale) } ?? zoom.transform(toScale: r.scale)
        session.noteManualZoom()
        session.transform = zoomed.withFitMode(for: r.hitStop)
            .withStretch(Self.zoomStretch(stops.stretch, anchor: zoom.anchor))
        zoomStopFeedback(justHit: stops.justHit)
        rmbZoomFeedback(scale: r.scale, stretch: stops.stretch, limits: zoom.start.scaleLimits, justHit: stops.justHit)
    }

    /// The mouse's answer to the right-button zoom (M4c spec §5, `ZoomBumps`), on top of the trackpad's tick:
    /// `haptic-limit` on getting to a zoom limit, `haptic-zoom-stop` on landing on a stop. A pinch never comes here.
    private func rmbZoomFeedback(scale: Double, stretch: Double, limits: ClosedRange<Double>, justHit: Bool) {
        switch rmbBumps.frame(scale: scale, stretch: stretch, limits: limits, landedOnStop: justHit) {
        case .limit: MouseHaptics.shared.limit()
        case .stop: MouseHaptics.shared.zoomStop()
        case nil: break
        }
    }

    /// With `rmb-zoom-inertia`, releasing a zoom drag that was still moving hands the press anchor, the stops and
    /// the release velocity to a coast (`RMBZoomCoast`); a click, a stale or slow release does not coast. A release
    /// past a zoom limit springs back instead, whatever the velocity (M4b spec §3).
    override func rightMouseUp(with event: NSEvent) {
        if endHeldTrackpadPress(event) { return }
        DebugLog.log("mouse button 1 up")
        cursorAutohide.activity()
        // The release of a right+button chord does nothing: no glide, no spring of a zoom the chord took over.
        let buttons = MouseButtons.shared
        let chorded = buttons.rightZoomSuppressed
        let gesture = photoDrag
        photoDrag = nil
        if photoScrub != nil || layoutDrag || gesture?.horizontal == true {
            let scrub = photoScrub
            photoScrub = nil
            layoutDrag = false
            buttons.release(.right, at: event.timestamp)
            folderScroll.release(.right, held: heldButtons)
            endRMBZoom()
            if let scrub {
                if let gesture {
                    scrub.set(gesture.fraction(at: convert(event.locationInWindow, from:nil)))
                }
                finishPhotoScrub(scrub, cancel: chorded || gesture == nil)
            }
            return
        }
        if let drag = montageDrag {
            montageDrag = nil
            let point = viewPoint(event)
            let clicked = drag.axis == nil && buttons.canCompleteRightClick && !folderScroll.hasFired &&
                max(abs(point.x-drag.start.x),abs(point.y-drag.start.y)) < RMBZoom.clickSlopPoints * backing
            buttons.release(.right, at: event.timestamp)
            folderScroll.release(.right, held: heldButtons)
            if drag.axis == .zoom {
                guard !chorded, !reducePhotoMotion, Settings.shared.config.rmbZoomInertia,
                      window != nil, let gesture = drag.zoom else { return }
                let speed = drag.zoomVelocity.releaseVelocity(at:event.timestamp)
                let glide = ZoomCoast(velocity:speed)
                if let motion = PanelCoast(panelZoom,at:gesture.point,motion:.zoom(gesture,glide)) {
                    panelCoast = motion
                    ensureInertiaLink()
                }
                return
            }
            if let contextCanvas {
                if !chorded, drag.axis == .time, contextCinemaEnabled, canRoutePhotoTransition {
                    let coast = Settings.shared.config.rmbZoomInertia && event.timestamp - drag.timestamp < 0.09
                    contextCanvas.resume(velocity:coast ? drag.speed : 1)
                }
                if clicked {
                    if contextCinemaEnabled {
                        if !rightPressWasPlaying && canRoutePhotoTransition { toggleMontagePlayback() }
                    } else { onRightClick?(event) }
                }
                return
            }
            guard !chorded, drag.url == montage.owner else { return }
            if drag.axis == nil && !clicked { return }
            if clicked && cinemaEnabled {
                rememberSinglePlayback(!rightPressWasPlaying)
                guard !rightPressWasPlaying, canRoutePhotoTransition, !reducePhotoMotion else { return }
                if montage.timeline {
                    montage.resume()
                    sessionDidChange()
                    onSmartZoomChanged?()
                } else { toggleMontagePlayback() }
                return
            }
            if contextCinemaEnabled && drag.axis != .zoom && montage.timeline && canRoutePhotoTransition {
                guard !reducePhotoMotion else { return }
                let coast = Settings.shared.config.rmbZoomInertia && event.timestamp - drag.timestamp < 0.09
                rememberSinglePlayback(true)
                montage.resume(velocity: coast ? drag.speed : 1)
                sessionDidChange()
                onSmartZoomChanged?()
            } else if drag.axis == nil {
                let point = viewPoint(event)
                if max(abs(point.x-drag.start.x),abs(point.y-drag.start.y)) < RMBZoom.clickSlopPoints * backing {
                    onRightClick?(event)
                }
            }
            return
        }
        let clickAction: ((NSEvent) -> Void)?
        if buttons.canCompleteRightClick, !rmbDragging, !folderScroll.hasFired, let press = rmbPress {
            let point = viewPoint(event)
            clickAction = max(abs(point.x - press.x), abs(point.y - press.y)) < RMBZoom.clickSlopPoints * backing
                ? (cinemaEnabled ? { [weak self] _ in
                    guard let self, canRoutePhotoTransition, !reducePhotoMotion else { return }
                    if rightPressWasPlaying { rememberSinglePlayback(false); return }
                    toggleMontagePlayback()
                } : onRightClick) : nil
        } else {
            clickAction = nil
        }
        buttons.release(.right, at: event.timestamp)
        if chorded {
            endRMBZoom()
            folderScroll.release(.right, held: heldButtons)
            return
        }
        let coasting = Settings.shared.config.rmbZoomInertia && rmbDragging
        let zoom = rmbZoom, stops = rmbStops
        let v = rmbVelocity.releaseVelocity(at: event.timestamp)
        let dy = rmbDy
        endRMBZoom()
        folderScroll.release(.right, held: heldButtons)
        if let stops, stops.stretch != 1 {
            springBackZoom()
            return
        }
        clickAction?(event)
        guard coasting, let zoom, let stops else { return }
        DebugLog.log("rmb zoom release velocity \(v) doublings/s")
        if v != 0 {
            startZoomInertia(RMBZoomCoast(zoom: zoom, stops: stops, doublings: zoom.doublings(dyPoints: dy), velocity: v))
        }
    }

    // MARK: Other mouse buttons (M4c spec §3.1)

    // The middle, back and forward buttons (`buttonNumber` 2, 3, 4) go to `MouseButtons`, which tells a tap from a long
    // press, a wheel or a move while held; what fires comes back through `performMouse`. Each event is logged for the
    // hardware session (a mouse utility such as BetterMouse may take the buttons before they reach the app).

    override func otherMouseDown(with event: NSEvent) {
        DebugLog.log("mouse button \(event.buttonNumber) down")
        cursorAutohide.activity()
        if !MouseButtons.shared.otherMouseDown(event) { super.otherMouseDown(with: event) }
    }

    override func otherMouseUp(with event: NSEvent) {
        DebugLog.log("mouse button \(event.buttonNumber) up")
        cursorAutohide.activity()
        if !MouseButtons.shared.otherMouseUp(event) { super.otherMouseUp(with: event) }
    }

    override func otherMouseDragged(with event: NSEvent) {
        cursorAutohide.activity()
        MouseButtons.shared.moved(event)
    }

    private func resetContinuousZoom() {
        pinch = nil
        montagePinch = nil
        if montageDrag?.zoom != nil && montageDrag?.axis != .time { montageDrag = nil }
        thumbZoom = nil
        montageThumbZoom = nil
        if rmbZoom != nil && photoScrub == nil { endRMBZoom() }
    }

    var canClaimPlaybackScrub: Bool {
        !rmbDragging && !folderScroll.hasFired && !MouseButtons.shared.rightZoomSuppressed && !isStripPressed()
    }

    func claimPlaybackScrub() {
        MouseButtons.shared.claimRightDrag()
        endRMBZoom()
        releaseRubber()
    }

    private func endRMBZoom() {
        photoDrag = nil
        layoutDrag = false
        montageDrag = nil
        rmbZoom = nil
        rmbCentring = nil
        rmbStops = nil
        rmbPress = nil
        rmbDragging = false
        rmbVelocity.reset()
    }

    /// If the right button's release was never delivered (window deactivated mid-drag), the zoom would
    /// block the left button for good; a left press while the right is not actually down clears it.
    private func endStaleRMBZoom() {
        guard !heldButtons.contains(.right) else { return }
        if let scrub = photoScrub {
            photoScrub = nil
            finishPhotoScrub(scrub, cancel: true)
        }
        if rmbZoom != nil || montageDrag != nil || photoDrag != nil { endRMBZoom() }
    }

    override func keyDown(with event: NSEvent) {
        if !handleKey(event) { super.keyDown(with: event) }
    }

    /// The menus show the viewer's plain keys as their items' key equivalents (`KeyMap.menuKey`: `T`, `S`, `0`, …), and
    /// AppKit offers a key press as a key equivalent before it sends `keyDown`: to the key window's views
    /// (`performKeyEquivalent`, walked through the whole view tree), then to the main menu, and only if neither takes
    /// it to the first responder's `keyDown`. So the view takes its keys here, while its window is the key window and
    /// it is the first responder (as `keyDown` needs): a key without ⌘ ⌃ that the table binds (or any key while the
    /// cheat sheet is open) goes through `handleKey`, the same dispatcher as `keyDown`, and is claimed, so the main menu
    /// never sees it and nothing fires twice. Its rules hold as before: a held one-shot key repeats into nothing, an
    /// open sheet takes ordinary keys. ⌘ / ⌃ keys and unbound ones go on to the menus. The menu items do their
    /// action by click (`performKeyAction`); the menu bar never matches a plain key in any window (`MainMenu`, and for
    /// the Zoom, Scaling and Colour menus `Settings.menuHasKeyEquivalent`).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, window?.isKeyWindow == true, window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }
        return handleKey(event) || super.performKeyEquivalent(with: event)
    }

    /// A Zoom, Scaling, Colour or View menu item made by `NSMenuItem.viewerKey(_:_:)`: the action its key does, by click. An
    /// open cheat sheet closes first, and
    /// Keyboard Shortcuts, which toggles the sheet, just closes it.
    @objc func performKeyAction(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String, let action = KeyAction(rawValue: name) else { return }
        onPhotoShowInput?()
        if isCheatSheetOpen() {
            onToggleCheatSheet?()
            if action == .cheatSheet { return }
        }
        perform(action, at: ProcessInfo.processInfo.systemUptime)   // NSEvent's clock
    }

    /// The viewer's one key dispatcher (`keyDown`, `performKeyEquivalent`): true when the key was the viewer's (done,
    /// or swallowed as a repeat), false for a key to pass on. Repeated for the same event it decides the same.
    func handleKey(_ event: NSEvent) -> Bool {
        // ⌘ ⌃ combinations belong to menu shortcuts; ⌥ and shift are the table's (⌥← / ⌥→ are folder steps, other ⌥
        // keys are unbound and fall through to the menus).
        let flags = event.modifierFlags
        guard flags.isDisjoint(with: [.command, .control]) else { return false }
        // The search field owns ordinary keys while the help is open.
        if isCheatSheetOpen() { return true }
        switch KeyboardLayout.viewerBinding(event) {
        case .action(let input):
            onPhotoShowInput?()
            if session.isLongImageReadingEnabled, input == .action(.next), event.keyCode == 49,
               flags.isDisjoint(with: [.option, .shift]), usesDefaultLongImageSpace(),
               stepLongImage(forward: true, repeatKey: event.isARepeat, at: event.timestamp) {
                return true
            }
            perform(input, at: event.timestamp, fresh: !event.isARepeat)
        case .ignoredRepeat: break                                      // a held f, i, z, folder key…: not beeped at
        case .unbound: return false
        }
        return true
    }

    /// What a binding (a key, a mouse button) does: a viewer action, or an `add` handed to the window controller (once
    /// per call, so a held key's repeats step it again). `ignore` never gets here: the lookup reports it unbound.
    /// A `toggle-*` / `cycle-*` action that did something answers with `haptic-toggle` here, on the key and button path
    /// only: a menu click (`performKeyAction`) does not vibrate the mouse. `fresh`: a new press, not a key's
    /// auto-repeat (for `haptic-end`, `EndBump`).
    func perform(_ input: InputAction, at timestamp: TimeInterval, fresh: Bool,
                 source: PhotoTransitionIntent.Source = .keyboard) {
        switch input {
        case .action(let bound):
            // Bindings have one meaning in both workflows.
            let action = bound
            if perform(action, at: timestamp, fresh: fresh, source: source), InputConf.isToggle(action) {
                MouseHaptics.shared.toggle()
            }
        case .add(let key, let step): onAdjust?(key, step, 1)
        case .zoomStep: zoomStep(1)
        case .ignore: break
        }
    }

    /// What a mouse button's binding does (`MouseButtons`). As with a key, an open cheat sheet only closes, and only on
    /// a press: a held button's wheel or move step (the panel held while the mouse moves) leaves it open. An `add`
    /// steps `steps` times at once (signed: a wheel or a move may give several, down subtracts); any other action is
    /// done once per fire, whatever the step count, except `next-folder` / `previous-folder` and `next-tab` /
    /// `previous-tab` on a held button's wheel or move, which go either way by the step's sign
    /// (`InputAction.folderStep`, `buttonFolderStep`; `tabStep`, `buttonTabStep`). `fresh`: the
    /// fire is a press (a tap, a long press, a chord), not a wheel or move step of a held button (for `haptic-end`,
    /// `EndBump`).
    func performMouse(_ input: InputAction, steps: Int, fresh: Bool, at timestamp: TimeInterval,
                      source: PhotoTransitionIntent.Source = .mouseButton) {
        if input != .ignore { onPhotoShowInput?() }
        if isCheatSheetOpen() {
            if fresh { onToggleCheatSheet?() }
            return
        }
        if !fresh, let step = input.folderStep(steps: steps) {
            buttonFolderStep(step, at: timestamp)
            return
        }
        if !fresh, let step = input.tabStep(steps: steps) {
            buttonTabStep(step, at: timestamp)
            return
        }
        switch input {
        case .add(let key, let step): onAdjust?(key, step, steps)
        case .zoomStep: zoomStep(steps)
        default: perform(input, at: timestamp, fresh: fresh, source: source)
        }
    }

    /// When the last held button's wheel / move step changed the folder (`buttonFolderStep`), on the events' clock.
    private var lastButtonFolderStep = -Double.infinity

    /// A folder step from a held button's wheel or move (built in: RMB + main wheel): at most one per
    /// `folder-scroll-repeat`, whatever the notches; the ones in between are
    /// dropped, not saved up, so a fast spin goes one folder per gap. A gap of 0 lets every step through.
    private func buttonFolderStep(_ step: Int, at timestamp: TimeInterval) {
        let gap = Double(Settings.shared.config.folderScrollRepeatMilliseconds) / 1000
        guard timestamp - lastButtonFolderStep >= gap else { return }
        lastButtonFolderStep = timestamp
        goFolder(step, from: "button wheel")
    }

    /// When the last held button's wheel / move step changed the tab (`buttonTabStep`), on the events' clock. One for
    /// all viewers: the step lands in another tab, whose view takes the next steps.
    private static var lastButtonTabStep = -Double.infinity

    /// A tab step from a held button's wheel or move (`next-tab` / `previous-tab`), throttled as `buttonFolderStep`: at
    /// most one per `folder-scroll-repeat`, the steps in between dropped.
    private func buttonTabStep(_ step: Int, at timestamp: TimeInterval) {
        let gap = Double(Settings.shared.config.folderScrollRepeatMilliseconds) / 1000
        guard timestamp - Self.lastButtonTabStep >= gap else { return }
        Self.lastButtonTabStep = timestamp
        DebugLog.log("button wheel tab step \(step)")
        onTabAction?(step > 0 ? .nextTab : .previousTab)
    }

    /// `zoom-step` (M4c spec §12.3; built in on the forward button + wheel): `steps` zoom steps at the pointer, in for
    /// positive, out for negative (`ViewTransform.zoomStepped`: the keys' √2 step that lands on a `zoom-stops` stop rather
    /// than jump over it). Like a zoom key it goes on from the target of a running animation (`zoomBase`) and animates
    /// with `zoom-animation`, so quick wheel steps retarget one animation instead of queueing. The mouse answers as for
    /// the right-button zoom (§5): `haptic-limit` at a zoom limit, else `haptic-zoom-stop` on landing on a stop; several
    /// steps in one event play one of them, the limit first.
    private func zoomStep(_ steps: Int) {
        guard steps != 0 else { return }
        if contextCanvas != nil || montage.frame != nil {
            guard var gesture = beginMontageZoom(at:cursorOrCentre(),timestamp:CACurrentMediaTime()) else { return }
            var cell = ViewTransform(imageSize:gesture.imageSize,viewSize:gesture.panel.size,mode:.actual(gesture.shown))
            var bumps = Set<ZoomStepBump>()
            for _ in 0..<abs(steps) {
                let result = cell.zoomStepped(up:steps > 0,anchor:.zero,stops:activeZoomStops)
                cell = result.transform
                if let bump = result.bump { bumps.insert(bump) }
            }
            guard panelZoom.applyZoomScale(&gesture,scale:cell.scale) else { return }
            if bumps.contains(.limit) { MouseHaptics.shared.limit() }
            else if bumps.contains(.stop) { MouseHaptics.shared.zoomStop() }
            if contextCanvas == nil { sessionDidChange() }
            return
        }
        invalidateSmartZoomRequest(); session.noteManualZoom()
        let start = zoomBase
        let anchor = gestureAnchor(cursorOrCentre())
        let stops = activeZoomStops
        var t = start
        var bumps: Set<ZoomStepBump> = []
        for _ in 0..<abs(steps) {
            let r = t.zoomStepped(up: steps > 0, anchor: anchor, stops: stops)
            t = r.transform
            if let bump = r.bump { bumps.insert(bump) }
        }
        DebugLog.log("zoom step \(steps): \(start.scale) -> \(t.scale) (\(t.mode))\(bumps.isEmpty ? "" : " \(bumps)")")
        if t != start { animateZoom(to: t) }
        if bumps.contains(.limit) {
            MouseHaptics.shared.limit()
        } else if bumps.contains(.stop) {
            MouseHaptics.shared.zoomStop()
        }
    }

    /// `thumb-wheel-zoom`: the MX Master's thumb wheel with no button held zooms at the pointer, `delta` wheel units of
    /// `stepsPerRevolution` per turn (the package's sign: left = positive on the MX Master 4), right = in unless
    /// `thumb-zoom-invert`, by `thumb-zoom-speed` doublings per turn, at once (no animation, as a pinch). A turn of the wheel (`began`) is a new gesture, as is one after something else changed the transform;
    /// `thumb-zoom-stops` says whether a stop briefly resists the turn or only ticks. The mouse answers as for `zoom-step`.
    func thumbWheelZoom(delta: Int, stepsPerRevolution: Int, began: Bool, ended: Bool, at timestamp: TimeInterval) {
        if ballOwner != nil { cancelTrackballFrames() }
        if began { thumbZoom = nil; montageThumbZoom = nil }
        defer { if ended { thumbZoom = nil; montageThumbZoom = nil } }
        guard !isCheatSheetOpen() else { return }
        let config = Settings.shared.config
        let doublings = ThumbZoom.doublings(delta: config.thumbZoomInvert ? delta : -delta,
                                            stepsPerRevolution: stepsPerRevolution, speed: config.thumbZoomSpeed)
        guard doublings != 0 else { return }
        cancelSubjectPan()
        session.noteManualZoom()
        invalidateSmartZoomRequest()
        stopInertia()
        if contextCanvas != nil || montage.frame != nil {
            if montageThumbZoom == nil, let gesture = beginMontageZoom(at:cursorOrCentre(),timestamp:timestamp) {
                let zoom = ThumbZoom(startScale:gesture.startScale,stops:gesture.marks,limits:gesture.limits,
                                     mode:config.thumbZoomStops,fixed:zoomStopMode == .fixed,breakaway:config.zoomStopBreakaway)
                montageThumbZoom = (gesture,zoom)
            }
            guard var state = montageThumbZoom else { return }
            let result = state.zoom.turn(doublings:doublings,at:timestamp)
            guard panelZoom.applyZoomScale(&state.gesture,scale:result.scale) else { montageThumbZoom = nil; return }
            montageThumbZoom = state
            sessionDidChange()
            switch result.bump {
            case .limit: MouseHaptics.shared.limit()
            case .stop: MouseHaptics.shared.zoomStop()
            case nil: break
            }
            return
        }
        let t = session.transform
        if thumbZoom?.last != t {
            thumbZoom = (ThumbZoom(transform: t, stops: activeZoomStops, mode: config.thumbZoomStops,
                                  fixed: zoomStopMode == .fixed, breakaway: config.zoomStopBreakaway), t)
        }
        guard var z = thumbZoom?.zoom else { return }
        let r = z.turn(doublings: doublings, at: timestamp)
        let shown = t.zoomed(toScale: r.scale, anchor: gestureAnchor(cursorOrCentre())).withFitMode(for: r.stop)
        DebugLog.log("thumb zoom \(delta)/\(stepsPerRevolution): \(t.scale) -> \(r.scale)"
                     + (r.stop.map { " stop \($0)" } ?? "") + (r.bump.map { " \($0)" } ?? ""))
        if shown != t { session.transform = shown }
        thumbZoom = (z, session.transform)
        switch r.bump {
        case .limit: MouseHaptics.shared.limit()
        case .stop: MouseHaptics.shared.zoomStop()
        case nil: break
        }
    }

    /// What a key (or its menu item) does; `timestamp` is the press's, on NSEvent's clock. Zoom keys animate
    /// (`animateZoom`) to a target computed from the previous one (`zoomBase`); they never stretch. False when it did
    /// nothing (Esc out of full screen, a folder key without a photo). `fresh` is for `haptic-end` (`keyStep`): nil for
    /// a menu click and the debug driver, which do not vibrate the mouse.
    @discardableResult
    private func perform(_ action: KeyAction, at timestamp: TimeInterval, fresh: Bool? = nil,
                         source: PhotoTransitionIntent.Source = .menu) -> Bool {
        let t = zoomBase
        if (contextCanvas != nil || montage.frame != nil) && (action == .zoomIn || action == .zoomOut) {
            zoomStep(action == .zoomIn ? 1 : -1)
            return true
        }
        if let contextCanvas {
            switch action {
            case .fit: contextCanvas.setZoom(.fit); return true
            case .fill: contextCanvas.setZoom(.fill); return true
            case .fitWidth: contextCanvas.setZoom(.fitWidth); return true
            case .fitHeight: contextCanvas.setZoom(.fitHeight); return true
            case .actual100: contextCanvas.setZoom(.actual(1)); return true
            case .actual200: contextCanvas.setZoom(.actual(2)); return true
            case .actual400: contextCanvas.setZoom(.actual(4)); return true
            case .toggleFitActual: contextCanvas.toggleFit(); return true
            case .first, .last:
                if contextCanvas.jumpToBoundary(last: action == .last) { return true }
            default: break
            }
        }
        if Self.zoomCommands.contains(action) { session.noteManualZoom(); invalidateSmartZoomRequest(); session.subjectZoom = false; subjectZoomPress = nil }
        switch action {
        case .toggleNeuralUpscale:
            guard permitsUpscale, session.image != nil || contextOwner != nil else { return false }
            neuralUpscale.setEnabled(!neuralUpscale.isEnabled)
            return true
        case .toggleUpscaleOriginal:
            guard permitsUpscale, session.image != nil || contextOwner != nil else { return false }
            neuralUpscale.setShowsOriginal(!neuralUpscale.showsOriginal)
            return true
        case .saveNeuralUpscale:
            guard permitsUpscale else { return false }
            neuralUpscale.saveModeAsDefault()
            let mode = neuralUpscale.isEnabled ? "on" : "off"
            onToast?("Neural Upscale default: \(mode)")
            return true
        case .showFramingFeedback: showFramingFeedbackMenu(); return true
        case .confirmDetail, .confirmOverview, .confirmDetailAndNext, .confirmOverviewAndNext,
             .undoFramingFeedback, .compareFraming, .toggleFramingIntent: return onZoomKey?(action) ?? false
        case .toggleDirector: return toggleDirector()
        case .zoomSubject, .toggleStepZoom, .toggleSmartZoom, .manualZoom: return onZoomKey?(action) ?? false
        case .cycleStepPan, .saveStepPan, .cycleZoomAnchor, .saveZoomAnchor, .toggleZoomSet, .cycleSubjectTarget,
             .cycleDetectorMode, .saveDetectorSize:
            return onZoomKey?(action) ?? false
        case .previousDetectorMode: return onZoomKey?(action) ?? false
        case .screenShare:
            // The zoom on screen becomes a free one, whose share of the screen the folder now keeps.
            session.subjectZoom = false
            stopInertiaAtZoomTarget()
            session.noteManualZoom()
            session.transform = t.withMode(.free(t.scale / t.fitScale))
            return onZoomKey?(action) ?? false
        case .fillSubject:
            guard let url = session.entry?.url else { return false }
            let rules = session.zoomRules(url)
            let boxes = session.subjectBoxes(url)
            var filled = t.withMode(.fill)
            filled.center = PhotoSwitchView.subjectCentre(boxes, rules: rules, imageSize: t.imageSize, viewSize: t.viewSize)
            animateZoom(to: filled)
            if boxes == nil, session.currentPages?.second == nil {
                // Not known yet: asked at once; the view moves onto the subject when they come, if untouched.
                subjectZoomPress = (url, filled, true)
                onSubjectZoom?(url)
            }
        case .panLeft: panByKey(dx: -Self.keyPanFraction, dy: 0)
        case .panRight: panByKey(dx: Self.keyPanFraction, dy: 0)
        case .panDown: panByKey(dx: 0, dy: Self.keyPanFraction)
        case .panUp: panByKey(dx: 0, dy: -Self.keyPanFraction)
        case .previous, .next:
            let motion = photoStep(source, at: timestamp, repeated: fresh == false, direction: action == .next ? 1 : -1)
            keyStep(action.rawValue, by: action == .next ? 1 : -1, now: timestamp, fresh: fresh, motion: motion)
        case .nextUnseen: return onUnseenNavigation?(.next) ?? false
        case .previousUnseen: return onUnseenNavigation?(.previous) ?? false
        case .firstUnseen: return onUnseenNavigation?(.first) ?? false
        case .nextReadingScreen, .previousReadingScreen:
            return stepLongImage(forward: action == .nextReadingScreen, repeatKey: fresh == false,
                                 at: timestamp, source: source)
        case .skipReadingFile, .skipReadingFileBack:
            return skipLongImage(forward: action == .skipReadingFile, at: timestamp, fresh: fresh, source: source)
        case .previousFolder: goFolder(-1)
        case .nextFolder: goFolder(1)
        case .first: go("first") { session.goFirst() }
        case .last: go("last") { session.goLast() }
        case .exitFullScreen:                                           // Esc leaves full screen, nothing else
            guard let window, window.styleMask.contains(.fullScreen) else { return false }
            window.toggleFullScreen(nil)
        case .fit:
            animateZoom(to: t.withMode(.fit))
        case .actual100: animateZoom(to: t.withMode(.actual(1)))
        case .actual200: animateZoom(to: t.withMode(.actual(2)))
        case .actual400: animateZoom(to: t.withMode(.actual(4)))
        case .fitWidth: animateZoom(to: t.withMode(.fitWidth))
        case .fitHeight: animateZoom(to: t.withMode(.fitHeight))
        case .fill: animateZoom(to: t.withMode(.fill))
        case .toggleFitActual:                                          // a key, not a gesture: at the view centre
            let size = t.viewSize
            animateZoom(to: t.toggledFitActual(anchor: CGPoint(x: size.width / 2, y: size.height / 2)))
        case .zoomIn: animateZoom(to: t.zoomedStep(1))
        case .zoomOut: animateZoom(to: t.zoomedStep(-1))
        case .toggleFullScreen: window?.toggleFullScreen(nil)
        case .cycleStats: onToggleStats?()
        case .toggleToolbarPin: onToggleToolbarPin?()
        case .toggleStrip: onToggleStrip?()
        case .toggleStripPlacement: onToggleStripPlacement?()
        case .cheatSheet: onToggleCheatSheet?()
        case .toggleInfoPanel: onToggleInfoPanel?()
        case .toggleSubjects: onToggleSubjects?()
        case .cycleFilter, .saveFilters, .toggleAntiring, .saveAntiring: return onScalingKey?(action) ?? false
        case .toggleAutoColor, .saveAutoColor, .toggleVibrance, .saveVibrance: return onColourKey?(action) ?? false
        case .toggleGrain, .saveGrain, .toggleDeband, .saveDeband, .togglePhotoTransition, .savePhotoTransition:
            return onEffectKey?(action) ?? false
        case .toggleKeepZoom, .saveKeepZoom, .toggleZoomCarry, .saveZoomCarry, .rememberZoom, .cycleZoomStops, .saveZoomStops:
            return onZoomKey?(action) ?? false
        case .cyclePanIndicators, .savePanIndicators: return onPanIndicatorKey?(action) ?? false
        case .toggleSpread, .saveSpread, .shiftSpread: return onSpreadKey?(action) ?? false
        case .newTab, .newWindow, .closeTab, .nextTab, .previousTab, .openInNewTab, .openInNewWindow, .home, .back,
             .reopenTab, .closeWindow, .browse, .showTabOverview:
            onTabAction?(action)
        }
        return true
    }

    private func subjectPanDestination(forward: Bool) -> CGPoint? {
        guard let owner = subjectPanOwner, let image = session.image,
              let boxes = subjectPanBoxes(owner.url, image) else { return nil }
        return SubjectPanController.discreteCenter(forward: forward, boxes: boxes, transform: zoomBase, backing: owner.backing)
    }

    func canCenterSubjectPan(forward: Bool) -> Bool { subjectPanDestination(forward: forward) != nil }

    @discardableResult
    func centerSubjectPan(forward: Bool) -> Bool {
        guard let center = subjectPanDestination(forward: forward) else { return false }
        var target = zoomBase.withOffset(.zero)
        target.center = center
        commitSubjectPan(target.clamped)
        announceSubjectPan("Subject centered")
        return true
    }

    private func subjectPanFineDestination(dx: Double, dy: Double) -> ViewTransform? {
        guard let owner = subjectPanOwner, dx.isFinite, dy.isFinite else { return nil }
        let before = zoomBase
        let after = before.panned(by: CGVector(dx: -dx * owner.backing, dy: -dy * owner.backing))
        return after.clamped.center == before.clamped.center ? nil : after
    }

    func canPanSubjectFine(dx: Double, dy: Double) -> Bool { subjectPanFineDestination(dx: dx, dy: dy) != nil }

    /// A discrete viewport move in window points, independent of subject capture radius and velocity.
    @discardableResult
    func panSubjectFine(dx: Double, dy: Double) -> Bool {
        guard let after = subjectPanFineDestination(dx: dx, dy: dy) else { return false }
        commitSubjectPan(after)
        NSAccessibility.post(element: self, notification: .valueChanged)
        return true
    }

    private func commitSubjectPan(_ transform: ViewTransform) {
        invalidateSmartZoomRequest()
        stopInertiaAtZoomTarget()
        session.noteManualPan()
        session.transform = transform
    }

    override func accessibilityValue() -> Any? {
        guard subjectPanEnabled, session.image != nil else { return super.accessibilityValue() }
        let center = session.transform.clamped.center
        let horizontal = Double(center.x).formatted(.percent.precision(.fractionLength(1)))
        let vertical = Double(center.y).formatted(.percent.precision(.fractionLength(1)))
        return "Horizontal \(horizontal), vertical \(vertical)"
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard subjectPanOwner != nil else { return super.accessibilityCustomActions() }
        var actions: [NSAccessibilityCustomAction] = []
        if canCenterSubjectPan(forward: true) {
            actions.append(NSAccessibilityCustomAction(name: "Center Next Subject") { [weak self] in
                self?.centerSubjectPan(forward: true) == true
            })
            actions.append(NSAccessibilityCustomAction(name: "Center Previous Subject") { [weak self] in
                self?.centerSubjectPan(forward: false) == true
            })
        }
        let directions: [(String, Double, Double)] = [
            ("Pan Left", -1, 0), ("Pan Right", 1, 0), ("Pan Up", 0, -1), ("Pan Down", 0, 1),
        ]
        for (name, dx, dy) in directions where canPanSubjectFine(dx: dx, dy: dy) {
            actions.append(NSAccessibilityCustomAction(name: name) { [weak self] in self?.panSubjectFine(dx: dx, dy: dy) == true })
        }
        return actions
    }

    /// Fraction of the view a ⇧+arrow pans by.
    private static let keyPanFraction = 0.1

    /// Like a zoom key, it goes on from the target of a running zoom animation.
    private func panByKey(dx: Double, dy: Double) {
        if let contextCanvas {
            contextCanvas.adjust(at: cursorOrCentre(), delta: CGPoint(x: -dx*bounds.width*backing, y: -dy*bounds.height*backing))
            return
        }
        gridOpening?.manualInput()
        invalidateSmartZoomRequest()
        stopInertiaAtZoomTarget()
        session.noteManualPan()
        session.transform = session.transform.pannedByViewFraction(dx: dx, dy: dy)
    }

    /// The mouse pointer in the transform's space (physical pixels, origin top-left); the view centre when
    /// the pointer is outside the view.
    /// The point a gesture zoom keeps in place (`zoom-anchor`, smart zoom spec §3.1): the pointer, the view's centre, or
    /// the centre of the subject's frame on screen (the pointer until the photo's subjects are in). A gesture zooms
    /// freely, so it also leaves Zoom to Subject.
    private func gestureAnchor(_ pointer: CGPoint, leaving: Bool = true) -> CGPoint {
        if leaving { session.subjectZoom = false }
        guard let url = session.entry?.url else { return pointer }
        let rules = session.zoomRules(url)
        let t = session.transform
        switch rules.anchor {
        case .pointer: return pointer
        case .center: return CGPoint(x: t.viewSize.width / 2, y: t.viewSize.height / 2)
        case .subject:
            guard let boxes = session.subjectBoxes(url),
                  let composition = rules.chain.lazy.compactMap({ SubjectFraming.composition(boxes, kind: $0, options: rules.composition, imageSize: t.imageSize) }).first else { return pointer }
            return t.viewPoint(forImage: CGPoint(x: composition.desiredCenter.x * t.imageSize.width, y: composition.desiredCenter.y * t.imageSize.height))
        }
    }

    /// `zoom-anchor-center` with `zoom-anchor=subject` and the subject known: what a gesture from `t` needs to bring it
    /// to the centre; nil otherwise (the gesture keeps its anchor in place).
    private func subjectCentring(_ t: ViewTransform) -> Centring? {
        guard Settings.shared.config.zoomAnchorCenter, let url = session.entry?.url else { return nil }
        let rules = session.zoomRules(url)
        guard rules.anchor == .subject, let boxes = session.subjectBoxes(url),
              let composition = rules.chain.lazy.compactMap({ SubjectFraming.composition(boxes, kind: $0, options: rules.composition, imageSize: t.imageSize) }).first,
              let framed = PhotoSwitchView.subjectTransform(t, boxes: boxes, rules: rules) else { return nil }
        let image = CGPoint(x: composition.desiredCenter.x * t.imageSize.width, y: composition.desiredCenter.y * t.imageSize.height)
        return Centring(image: image, start: t.viewPoint(forImage: image), startScale: t.scale, target: framed.scale)
    }

    /// `t` zoomed to `scale` with the subject where `SubjectCentring` puts it at that scale.
    private func centred(_ c: Centring, _ t: ViewTransform, scale: Double) -> ViewTransform {
        let centre = CGPoint(x: t.viewSize.width / 2, y: t.viewSize.height / 2)
        let at = SubjectCentring.point(start: c.start, centre: centre, scale: scale, startScale: c.startScale, targetScale: c.target)
        return t.zoomed(toScale: scale, placing: c.image, at: at)
    }

    /// The zoom commands other than Zoom to Subject: each leaves it.
    private static let zoomCommands: Set<KeyAction> = [.fit, .actual100, .actual200, .actual400, .fitWidth, .fitHeight,
                                                       .fill, .toggleFitActual, .zoomIn, .zoomOut, .fillSubject]

    /// `⇧Z` (smart zoom spec §3): on, the photo on screen zooms to its subject's frame once its subjects are known (the
    /// window asks for them at once, `onSubjectZoom`), and later photos open framed; off, back to the view before.
    /// Each press goes to the next of the photo's steps (`PhotoSwitchView.subjectSteps`), the first press to the one
    /// `subject-target` chooses; after the last, back to the view before the first press.
    /// Under framing while browsing (`step-zoom=subject`) there is no mode to turn on: each press follows the next kind
    /// found (`BrowseFraming.followNext`), round.
    private func toggleSubjectZoom() {
        guard let url = session.entry?.url, url == session.playlist?.current else { return }
        guard session.currentPages?.second == nil else { onToast?("Zoom to Subject: not in two-page view"); return }
        if session.isLongImageFramingActive { session.noteManualZoom() }
        if !session.subjectZoom { subjectZoomBefore = zoomBase }
        subjectZoomPress = (url, zoomBase, false)
        onSubjectZoom?(url)
    }

    /// Subject mode off, back to the view before the first ⇧Z.
    private func leaveSubjectZoom() {
        session.subjectZoom = false
        var back = zoomBase.withMode(subjectZoomBefore?.mode ?? .fit)
        if let before = subjectZoomBefore { back.center = before.center }
        session.acceptOrdinaryFraming()
        animateZoom(to: back)
        subjectZoomBefore = nil
        onToast?("Subject: off")
    }

    /// A step's name in its toast: Vision's kinds in words, the custom detector's by detector.conf's names ("dog+ball").
    private static func stepName(_ kind: SubjectKind) -> String {
        let names: [SubjectKind: String] = [.face: "face", .person: "person", .object: "object", .saliency: "where the eye goes"]
        return names[kind] ?? kind.rawValue
    }

    /// The photo on screen framed now as a step would frame it (the custom detector turned on or in another mode):
    /// at once when its subjects are known, else when they come; Fit when the chain finds nothing on it.
    func holdSmartZoomView() { stopZoomAnimation(); invalidateSmartZoomRequest() }

    func invalidateSmartZoomRequest() {
        cancelCinematicRoute()
        session.smartZoomRevision &+= 1
        framePress = nil
        subjectGlide = nil
        subjectZoomPress = nil
    }

    func frameSubjectNow() { applySmartZoom(cycleGroup: false) }

    /// Explicit commands re-arm composition; an Off command never changes the view.
    func applySmartZoom(cycleGroup: Bool = false, groupDirection: Int = 1) {
        invalidateSmartZoomRequest()
        session.manualZoomPhoto = nil
        guard !session.isLongImageFramingActive, session.smartZoom.mode != .off,
              let url = session.entry?.url, url == session.playlist?.current, session.currentPages?.second == nil else { return }
        if let boxes = session.subjectBoxes(url) {
            frameNow(url, boxes: boxes, cycleGroup: cycleGroup, groupDirection: groupDirection)
        } else {
            framePress = SmartZoomRequest(photo: url, revision: session.smartZoomRevision)
            frameCycle = cycleGroup
            frameCycleDirection = groupDirection
            onSubjectZoom?(url)
        }
    }

    private func frameNow(_ url: URL, boxes: SubjectBoxes, cycleGroup: Bool = false, groupDirection: Int = 1) {
        let now = zoomBase
        if cycleGroup {
            let rules = session.zoomRules(url)
            let kinds = rules.stepKinds.filter { SubjectFraming.composition(boxes, kind: $0, options: rules.composition, imageSize: now.imageSize) != nil }
            guard !kinds.isEmpty else { onToast?("No groups detected"); onSmartZoomChanged?(); return }
            do {
                let current = session.browse.chain(rules.chain).first { kinds.contains($0) }
                let index = ChoiceCycle.index(current: current.flatMap { kinds.firstIndex(of: $0) }, count: kinds.count, direction: groupDirection) ?? 0
                session.browse.followed = kinds[index]
                onToast?("Group: \(kinds[index].title) \(index + 1)/\(kinds.count)")
            }
        }
        let composition = session.smartFraming(url, shown: now, boxes: boxes)
        let framed = composition ?? (session.smartZoom.mode == .frame ? now.withMode(.fit) : now)
        if composition != nil || framed != now { session.acceptOrdinaryFraming() }
        if framed != now { animateZoom(to: framed) }
        onSmartZoomChanged?()
    }

    private var framePress: SmartZoomRequest?
    private var frameCycle = false
    private var frameCycleDirection = 1
    var onSmartZoomChanged: (() -> Void)?

    /// The subjects asked for by `⇧Z` are in: the zoom, if the photo and its view are still the ones of the press.
    func subjectZoomArrived(for url: URL, boxes: SubjectBoxes?) {
        if let request = framePress, request.photo == url {
            framePress = nil
            if request.matches(photo: session.entry?.url, revision: session.smartZoomRevision,
                               enabled: session.smartZoom.mode != .off), let boxes {
                frameNow(url, boxes: boxes, cycleGroup: frameCycle, groupDirection: frameCycleDirection)
            }
            return
        }
        guard let press = subjectZoomPress, press.url == url, session.entry?.url == url else { return }
        subjectZoomPress = nil
        let now = zoomBase
        guard now.mode == press.view.mode, now.center == press.view.center else { return }
        guard let boxes else { onToast?("Subjects could not be found"); return }
        let rules = session.zoomRules(url)
        if press.fill {
            var filled = now
            filled.center = PhotoSwitchView.subjectCentre(boxes, rules: rules, imageSize: now.imageSize, viewSize: now.viewSize)
            if filled.center != now.center { animateZoom(to: filled) }
            return
        }
        // Framing while browsing: ⇧Z chooses what it follows, this photo and the next ones.
        if !session.subjectZoom, rules.stepZoom == .subject {
            guard let step = session.browse.followNext(now, boxes: boxes, rules: rules) else { onToast?("No subject"); return }
            onToast?("Following: \(Self.stepName(step.kind)) \(step.index + 1)/\(step.count)")
            if let framed = session.browseFraming(url, shown: now, boxes: boxes) {
                session.acceptOrdinaryFraming()
                if framed != now { animateZoom(to: framed) }
            }
            return
        }
        // The steps from the one the chain chooses, round to the ones before it.
        var steps = PhotoSwitchView.subjectSteps(now, boxes: boxes, rules: rules)
        let chosen = rules.chain.first { !boxes.boxes($0).isEmpty }
        if let i = steps.firstIndex(where: { $0.kind == chosen }) { steps = Array(steps[i...] + steps[..<i]) }
        guard !steps.isEmpty else {
            if session.subjectZoom { leaveSubjectZoom() } else { onToast?("No subject") }
            return
        }
        var next = 0
        // On a step: the next one, or back after the last; a step's kind this photo lacks starts again.
        if session.subjectZoom, let i = steps.firstIndex(where: { $0.kind == session.subjectStep ?? chosen }) {
            guard i + 1 < steps.count else { leaveSubjectZoom(); return }
            next = i + 1
        }
        session.subjectZoom = true
        session.subjectStep = steps[next].kind
        onToast?("Subject: \(Self.stepName(steps[next].kind)) \(next + 1)/\(steps.count)")
        session.acceptOrdinaryFraming()
        animateZoom(to: steps[next].transform)
    }

    /// The view before `⇧Z`, which the second press goes back to; the press waiting for subjects.
    private var subjectZoomBefore: ViewTransform?
    private var subjectZoomPress: (url: URL, view: ViewTransform, fill: Bool)?
    /// `⇧Z` wants the subjects of the photo on screen now; a short message to show.
    var onSubjectZoom: ((URL) -> Void)?
    /// The zoom block's set, which the number keys follow.
    var onToast: ((String) -> Void)?

    private func cursorOrCentre() -> CGPoint {
        let size = session.transform.viewSize
        let centre = CGPoint(x: size.width / 2, y: size.height / 2)
        guard let window else { return centre }
        let local = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard bounds.contains(local) else { return centre }
        let p = convertToBacking(local)
        return canvasPoint(CGPoint(x: p.x, y: size.height - p.y))
    }

    func cancelLongImageInput() {
        cancelPhotoTransition()
        cancelSubjectPan()
        longImageRepeatAtEdge = nil
        longImageScroll.fingersLifted()
        session.cancelLongImageInput()
    }

    func setLongImageReading(enabled: Bool, overlap: Double) {
        if enabled != session.isLongImageReadingEnabled {
            longImageRepeatAtEdge = nil
            longImageScroll = LongImageScrollOwnership()
            invalidateSmartZoomRequest()
            stopInertiaAtZoomTarget()
        }
        session.setLongImageReading(enabled: enabled, overlap: overlap)
    }

    func longImageReadingUsesStripClearance(additionalBottomInset: CGFloat) -> Bool {
        guard session.isLongImageReadingEnabled else { return false }
        let drawable = session.transform.viewSize
        let height = additionalBottomInset > 0
            ? (max(0, bounds.height - additionalBottomInset) * backing).rounded()
            : drawable.height
        return session.longImageReadingUsesStripClearance(projectedHeight: height)
    }

    var canStepLongImage: Bool {
        guard session.canStepLongImage, !didTearDown, let window, window.isVisible, !window.isMiniaturized,
              !isHiddenOrHasHiddenAncestor, !isCovered(), !isCheatSheetOpen(), !isLongImageInputBlocked() else { return false }
        return window.attachedSheet == nil && NSApp.modalWindow == nil && !(window.firstResponder is NSTextInputClient)
    }

    /// A screen step within the photo, or a file step when the current photo is ordinary or at its reading edge.
    @discardableResult
    func stepLongImage(forward: Bool, repeatKey: Bool = false, at timestamp: TimeInterval? = nil,
                       source: PhotoTransitionIntent.Source = .keyboard) -> Bool {
        guard canStepLongImage else { return false }
        let now = timestamp ?? ProcessInfo.processInfo.systemUptime
        // A reading step can consume the press without changing files. Only actual movement supersedes the transition.
        let motion = photoStep(timestamp == nil ? .menu : source, at: now, repeated: repeatKey, direction: forward ? 1 : -1)
        if !repeatKey { longImageRepeatAtEdge = nil }
        guard !repeatKey || longImageRepeatAtEdge != forward else { return true }
        guard !longImageHasActiveGesture else { return true }
        session.supersedeLongImageBoundary()

        if session.isLongImageAwaitingStripLayout { return true }
        if session.longImageRoute != nil {
            invalidateSmartZoomRequest()
            session.subjectZoom = false
            cancelSubjectPan()
            stopInertia()
            if let page = session.longImageRoute?.page(overlap: session.longImageOverlap, forward: forward) {
                session.cancelPhotoTransition()
                longImageScroll.takeOver()
                if page.atEdge { longImageRepeatAtEdge = forward }
                session.transform = page.transform
                return true
            }
            longImageRepeatAtEdge = forward
            if repeatKey { return true }
        }

        keyStep(forward ? "next screen" : "previous screen", by: forward ? 1 : -1,
                now: now, fresh: timestamp.map { _ in !repeatKey }, motion: motion,
                longImageStep: longImageFileStep(edge: forward ? .start : .end))
        return true
    }

    /// Explicit file navigation stays available from any screen of a supported photo.
    @discardableResult
    func skipLongImage(forward: Bool, at timestamp: TimeInterval? = nil, fresh: Bool? = nil,
                       source: PhotoTransitionIntent.Source = .menu) -> Bool {
        guard canStepLongImage else { return false }
        let now = timestamp ?? ProcessInfo.processInfo.systemUptime
        let motion = photoStep(source, at: now, repeated: fresh == false, direction: forward ? 1 : -1)
        guard !longImageHasActiveGesture else { return true }
        longImageRepeatAtEdge = nil
        keyGate.cancel()
        keyStep(forward ? "skip next" : "skip previous", by: forward ? 1 : -1,
                now: now, fresh: fresh, motion: motion,
                longImageStep: longImageFileStep(edge: .start), endFeedback: false)
        return true
    }

    private var longImageHasActiveGesture: Bool {
        dragPoint != nil || rmbZoom != nil || pinch != nil || isStripPressed() || longImageScroll.hasFingerPan
    }

    private func longImageFileStep(edge: LongImageController.Edge) -> LongImageController.FileStep {
        LongImageController.FileStep(edge: edge, canRetry: { [weak self] in
            guard let self else { return false }
            return self.canStepLongImage && !self.longImageHasActiveGesture
        })
    }

    /// Navigation by key repeats while the key is held; loads are serialised and stale ones dropped.
    private func go(_ what: String, _ action: () -> Void) {
        DebugLog.log("key \(what)")
        cancelCinematicRoute()
        stopInertiaAtZoomTarget()
        action()
    }

    /// A previous / next key: a press or an auto-repeat steps once the last key step's photo is shown as `key-step`
    /// asks (`StepGate`), otherwise it is dropped, not queued, so a held key shows every photo instead of skipping
    /// the ones it did not wait for. The wait's limit runs on the event's clock, like the wheel's. A step that stopped
    /// at an end of the folder may answer with `haptic-end` when feedback is enabled and there is a key or mouse press.
    private func keyStep(_ what: String, by step: Int, now: TimeInterval, fresh: Bool?,
                         motion: PhotoStepMotion, longImageStep: LongImageController.FileStep? = nil,
                         endFeedback: Bool = true) {
        if let contextCanvas { contextCanvas.discreteStep(step,at:now,repeated:fresh == false); return }
        if abs(step) == 1 && stepSingle(step) { return }
        let waited = keyGate.pending
        guard keyGate.request(now: now) else {
            if !isCinematicRouteInProgress { stopInertiaAtZoomTarget(keepingCinematicArrival: true) }
            DebugLog.log("key \(what) dropped (waiting for \(waited?.wait.rawValue ?? "-") of "
                         + "\(session.playlist?.current.lastPathComponent ?? "-"))")
            return
        }
        if let waited { DebugLog.log("key gate open: \(waited.wait) not shown after \(StepGate.waitLimit) s") }
        if longImageStep != nil { longImageScroll.takeOver() }
        let wait = Settings.shared.config.keyStep
        DebugLog.log("key \(what)")
        // Keep the current visit alive until navigation has actually found a destination.
        if !isCinematicRouteInProgress { stopInertiaAtZoomTarget(keepingCinematicArrival: true) }
        let moved = session.go(by: step, wait: wait, longImageStep: longImageStep,
                               transition: motion.transition, cinematic: motion.cinematic,
                               beforeMove: cancelCinematicRoute)
        if moved { photoTransitionCadence = motion.cadence; keyGate.stepped(waitFor: wait, now: now) }
        if endFeedback, let fresh { folderEnd(moved: moved, direction: step, fresh: fresh) }
        // A step that went nowhere (an end of the folder) leaves the photo on screen: that may end the wait at once.
        stepGatesPhotoShown()
    }

    /// A previous / next step by a wheel notch, a key or a mouse button was tried (not one the step gate dropped):
    /// `haptic-end` once per push against an end (`EndBump`). Without a folder there is no end to bump against.
    private func folderEnd(moved: Bool, direction: Int, fresh: Bool) {
        guard session.playlist != nil else { return }
        if endBump.stepped(moved: moved, direction: direction, fresh: fresh) {
            DebugLog.log("folder end: \(direction > 0 ? "next" : "previous") stopped")
            MouseHaptics.shared.end()
        }
    }

    private func goFolder(_ step: Int, from source: String = "key", trackpad: Bool = false) {
        DebugLog.log("\(source) \(step > 0 ? "next" : "previous") folder")
        cancelCinematicRoute()
        stopInertiaAtZoomTarget()
        if trackpad {
            session.goFolder(by: step, reversingTrackpadSwipe: true) { [weak self] in
                guard let self, self.window?.isKeyWindow == true else { return }
                self.navigationFeedback(for: "folder changed")
            }
        } else {
            session.goFolder(by: step)
        }
    }

    override func layout() {
        super.layout()
        syncDrawableSize()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncDrawableSize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        pixelPitch = DetailLimit.pitch(on:window?.screen)
        syncDrawableSize()
        refreshDisplayLimit()
    }

    /// The backing scale the render loop last got (`syncDrawableSize`); 0 before the first.
    private var backingScaleSent: CGFloat = 0

    /// Sets the drawable size and the transform's view size together, in physical pixels, so the render
    /// thread never draws a transform made for another size (it skips the one frame where they disagree).
    private func syncDrawableSize() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
        let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        if metalLayer.contentsScale != scale { metalLayer.contentsScale = scale }
        if backingScaleSent != scale {   // checker cells are points, so their pixel size follows the screen
            cancelSubjectPan()
            cancelPhotoTransition()
            backingScaleSent = scale
            renderLoop.setBackingScale(Double(scale))
        }
        if size.width >= 1, size.height >= 1, metalLayer.drawableSize != size { metalLayer.drawableSize = size }
        if session.transform.viewSize != size {
            if NeighborOverview.enabled { neighbors.resized() }
            cancelSubjectPan()
            cancelPhotoTransition()
            session.settleZoom()   // a resize starts from the target of a zoom animation (M4b spec §2.3)
            rubber.reset()   // the new size zeroes the offset; a spring would only find it gone
            session.resizeViewport(to: size)   // notifies -> sessionDidChange
        }
    }
}

@MainActor extension NSMenuItem {
    /// A menu item for a viewer key's action: it shows the key (`showKey`) and does the action by click, through the key
    /// window's viewer (`ViewerView.performKeyAction`, no target); without a viewer window the item is disabled.
    static func viewerKey(_ title: String, _ action: KeyAction) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(ViewerView.performKeyAction(_:)), keyEquivalent: "")
        item.showKey(of: action)                    // also the action `performKeyAction` reads (`representedObject`)
        return item
    }

    /// Shows the effective keys again (`showKey`) on every item of `menu` and its submenus that shows a viewer key
    /// (`viewerKey` items, Thumbnail Strip, Stats Bar): input.conf was read again. Other items' `representedObject`
    /// (pan indicator modes, colour methods, scaling picks) never reads as a `KeyAction`.
    static func refreshShownKeys(in menu: NSMenu) {
        for item in menu.items {
            if let name = item.representedObject as? String, let action = KeyAction(rawValue: name) {
                item.showKey(of: action)
            }
            if let submenu = item.submenu { refreshShownKeys(in: submenu) }
        }
    }

    /// Shows `action`'s viewer key in the effective layout (`Settings.inputMap`, `KeyMap.menuKey`) as this item's key
    /// equivalent, or none when input.conf left the action without a key (the item still works by click). Only shows
    /// it: the viewer takes the key before the menu could (`ViewerView.performKeyEquivalent`) and the menu bar never
    /// matches a plain key (`MainMenu`), so the key does its action once, by the viewer's rules. The action goes into
    /// `representedObject`, where `refreshShownKeys` finds it when input.conf changes.
    func showKey(of action: KeyAction, using keys: KeyMap? = nil) {
        representedObject = action.rawValue
        guard let key = (keys ?? Settings.shared.inputMap.keys).menuKey(action) else {
            keyEquivalent = ""
            keyEquivalentModifierMask = []
            return
        }
        keyEquivalent = key.keyEquivalent
        var mask: NSEvent.ModifierFlags = []
        if key.modifiers.contains(.shift) { mask.insert(.shift) }
        if key.modifiers.contains(.option) { mask.insert(.option) }
        keyEquivalentModifierMask = mask
    }
}

/// Target for a view's display links. `CADisplayLink` retains its target, so pointing it at the view
/// itself would keep the view (and its session) alive for as long as the link runs; this holds the view
/// weakly through the handler instead.
final class DisplayLinkTarget: NSObject {
    private let handler: (CADisplayLink) -> Void?
    init(_ handler: @escaping (CADisplayLink) -> Void?) { self.handler = handler }
    /// A nil result means the view is gone: the link has nothing left to drive.
    @objc func tick(_ link: CADisplayLink) { if handler(link) == nil { link.invalidate() } }
}

extension MontageTile {
    func projectedScale(_ size: CGSize) -> CGFloat? {
        guard source.width > 0, source.height > 0, size.width > 0, size.height > 0 else { return nil }
        let scale = max(rect.width / (source.width * size.width), rect.height / (source.height * size.height))
        return scale.isFinite && scale > 0 ? scale : nil
    }
}
