import CoreGraphics
import GridMetal
import Foundation
import LoupeCore
import LoupeRender
import Metal
import os
import QuartzCore
import simd

// Geometry advances on RenderLoop's presentation clock, regardless of available LOD.
final class Flight59: Sendable {
    static let enabled = ProcessInfo.processInfo.environment["LOUPE_TRACE59"] == "1"
    private let origin:Double
    private let id=UUID().uuidString
    private struct Event:Sendable {
        let name:String, frame:Int, time:Double, value:Int
    }
    private let events=OSAllocatedUnfairLock(initialState:[Event]())
    init(_ origin:Double) {
        self.origin=origin
        events.withLock { $0.reserveCapacity(1024) }
        mark("begin")
    }
    @discardableResult func mark(_ name:String,_ frame:Int = -1,_ time:Double = CACurrentMediaTime(),_ value:Int = -1)->Int {
        events.withLock { e in
            guard e.count<1024 else {return -2}
            let f=frame == -1 ? e.count : frame
            e.append(Event(name:name,frame:f,time:time-origin,value:value))
            return f
        }
    }
    func finish() {
        mark("end")
        DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+0.15) { [self] in
            let rows=events.withLock { $0 }
            for e in rows {print("TRACE59",id,e.frame,e.name,Int(e.time*1000000),e.value)}
        }
    }
}

struct GridFrame61: Sendable {
    let owner:UUID
    var focus: (CardSurface58, CGRect, Double)? = nil
    let prepared:PreparedGrid60
    let viewport:CGRect
    let presented:@MainActor @Sendable (Double)->Void
    let gpu:@MainActor @Sendable (Double)->Void
    var translation: CGPoint = .zero
    var scroll: GridScrollFrame?
    var slide: GridSlideFrame?
    var contentOpacity: Float = 1
    var decorations: Bool = true
}

struct GridSlideFrame: Sendable {
    let delivery: GridSlideDelivery
    let presented: @MainActor @Sendable (Double, GridSlideMotion.Sample) -> Void
}

struct GridScrollFrame: Sendable {
    let delivery: GridScrollDelivery
    var motion: GridScrollMotion { delivery.motion }
    let baseTop: CGFloat
    let coverage: ClosedRange<CGFloat>
    let presented: @MainActor @Sendable (Double, GridScrollMotion.Sample) -> Void
    let bench: (@Sendable (Double, Double, Double) -> Void)?
}

/// Each flight has one replaceable main-actor receipt, even when the main
/// queue is blocked while several Metal drawables continue to present.
final class GridScrollDelivery: Sendable {
    private struct Receipt: Sendable {
        let time: Double
        let sample: GridScrollMotion.Sample
        let action: @MainActor @Sendable (Double, GridScrollMotion.Sample) -> Void
    }
    private struct Mailbox {
        var pending: Receipt?
        var time = 0.0
        var queued = false
        var cancelled = false
    }
    let motion: GridScrollMotion
    private let mailbox = OSAllocatedUnfairLock(initialState: Mailbox())

    init(_ motion: GridScrollMotion) { self.motion = motion }

    func record(_ sample: GridScrollMotion.Sample, at time: Double,
                action: @escaping @MainActor @Sendable (Double, GridScrollMotion.Sample) -> Void) {
        let schedule = mailbox.withLock { box in
            guard !box.cancelled, time > box.time else { return false }
            motion.record(sample, at: time)
            box.time = time
            box.pending = Receipt(time: time, sample: sample, action: action)
            guard !box.queued else { return false }
            box.queued = true
            return true
        }
        if schedule { DispatchQueue.main.async { self.deliver() } }
    }

    @MainActor private func deliver() {
        let receipt = mailbox.withLock { box in
            let value = box.pending
            box.pending = nil
            box.queued = false
            return value
        }
        if let receipt { receipt.action(receipt.time, receipt.sample) }
    }

    @MainActor func cancel() -> CGFloat {
        let (receipt, top) = mailbox.withLock { box in
            box.cancelled = true
            let value = box.pending
            box.pending = nil
            return (value, motion.cancel())
        }
        // Input immediately consumes the last actual hit map, including a
        // pending receipt whose normal main-queue block has not executed yet.
        if let receipt { receipt.action(receipt.time, receipt.sample) }
        return top
    }
}

/// Sibling arrivals share a finite slide across successive atlas snapshots.
/// Retiring it freezes the last presented style and drains the actual hit map
/// before input is dispatched. Only one main-actor delivery can be pending.
final class GridSlideDelivery: Sendable {
    private struct Receipt: Sendable {
        let time: Double
        let sample: GridSlideMotion.Sample
        let action: @MainActor @Sendable (Double, GridSlideMotion.Sample) -> Void
    }
    private struct Mailbox {
        var pending: Receipt?
        var latest: GridSlideMotion.Sample?
        var time = 0.0
        var queued = false
        var cancelled = false
    }
    let motion: GridSlideMotion
    private let mailbox = OSAllocatedUnfairLock(initialState: Mailbox())

    init(_ motion: GridSlideMotion) { self.motion = motion }

    func wantsFrame(at time: Double) -> Bool {
        mailbox.withLock { !$0.cancelled && !motion.sample(at: time).finished }
    }

    func sample(at time: Double) -> GridSlideMotion.Sample {
        mailbox.withLock {
            $0.cancelled ? ($0.latest ?? motion.sample(at: motion.start)) : motion.sample(at: time)
        }
    }

    func record(_ sample: GridSlideMotion.Sample, at time: Double,
                action: @escaping @MainActor @Sendable (Double, GridSlideMotion.Sample) -> Void) {
        let schedule = mailbox.withLock { box in
            guard !box.cancelled, time > box.time else { return false }
            box.time = time
            box.latest = sample
            box.pending = Receipt(time: time, sample: sample, action: action)
            guard !box.queued else { return false }
            box.queued = true
            return true
        }
        if schedule { DispatchQueue.main.async { self.deliver() } }
    }

    @MainActor private func deliver() {
        let receipt = mailbox.withLock { box in
            let value = box.pending
            box.pending = nil
            box.queued = false
            return value
        }
        if let receipt { receipt.action(receipt.time, receipt.sample) }
    }

    @MainActor func cancel() {
        let receipt = mailbox.withLock { box in
            box.cancelled = true
            let value = box.pending
            box.pending = nil
            return value
        }
        if let receipt { receipt.action(receipt.time, receipt.sample) }
    }
}

final class Opening58: Sendable {
    private let terminalRetries = OSAllocatedUnfairLock(initialState: 0)
    func retryTerminalPresentation() -> Bool {
        terminalRetries.withLock { count in
            // Same bounded discarded-drawable policy as drawGrid61.
            guard count < 3 else { return false }
            count += 1
            return true
        }
    }
    let background62:GridFrame61?
    let reverse62:Double?

    private let presented: OSAllocatedUnfairLock<(time: Double, progress: Double)>
    func confirm62(_ p: Double, at time: Double) {
        presented.withLock { if time > $0.time { $0 = (time, p) } }
    }
    var last62: Double { presented.withLock { $0.progress } }
    private let motion: GridFlight
    private let takeover = OSAllocatedUnfairLock<(time: Double, progress: Double)?>(initialState: nil)
    var hasManualInput: Bool { takeover.withLock { $0 != nil } }
    func manualInput() {
        guard reverse62 == nil else { return }
        takeover.withLock { if $0 == nil { $0 = (CACurrentMediaTime(), last62) } }
    }
    let trace:Flight59?
    let tile:CardSurface58
    let owner:URL
    let source:CGRect
    let clip:CGRect
    let fill:Bool
    let shown:@MainActor @Sendable (Bool,CFTimeInterval,Bool)->Void
    private let start=OSAllocatedUnfairLock<CFTimeInterval?>(initialState:nil)
    init(origin:Double,background:GridFrame61?=nil,reverse:Double?=nil, resume: Double = 0, tile:CardSurface58,owner:URL,source:CGRect,clip:CGRect,fill:Bool,
         shown:@escaping @MainActor @Sendable (Bool,CFTimeInterval,Bool)->Void) {
        background62=background;reverse62=reverse
        motion = GridFlight(from: reverse ?? resume, to: reverse == nil ? 1 : 0)
        presented = OSAllocatedUnfairLock(initialState: (0, reverse ?? resume))
        trace=Flight59.enabled ? Flight59(origin):nil
        self.tile=tile;self.owner=owner;self.source=source;self.clip=clip;self.fill=fill;self.shown=shown
    }
    func fraction(_ now:Double)->Double {
        let origin=start.withLock { s in if let s {return s};s=now;return now }
        let normal = motion.progress(elapsed: now - origin)
        guard let input = takeover.withLock({ $0 }) else { return normal }
        // Keep processing the live transform immediately. Finish the surrounding
        // grid fade over the existing minimum reversal interval, without rewinding.
        let t = min(1, max(0, (now - input.time) / 0.06))
        return max(normal, input.progress + (1 - input.progress) * t)
    }
    func geometry(_ target:ViewTransform,_ p:Double)->(ViewTransform,CGRect,CGRect) {
        let size=target.viewSize
        let origin=target.viewPoint(forImage:.zero)
        let end=CGRect(origin:origin,size:CGSize(width:target.imageSize.width*target.drawnScale,height:target.imageSize.height*target.drawnScale))
        let box=source.applying(CGAffineTransform(scaleX:size.width,y:size.height))
        let cut=clip.applying(CGAffineTransform(scaleX:size.width,y:size.height))
        let sx=box.width/end.width,sy=box.height/end.height
        let k=fill ? max(sx,sy):min(sx,sy)
        let initial=CGRect(x:box.midX-end.width*k/2,y:box.midY-end.height*k/2,width:end.width*k,height:end.height*k)
        let rect=Motion56.mix(initial,end,p)
        let crop=Motion56.mix(initial.intersection(cut),end,p).intersection(CGRect(origin:.zero,size:size))
        var transform=target
        let factor=rect.width/end.width
        transform.stretch=ZoomStretch(factor:factor,anchor:.zero)
        transform.offset=CGVector(dx:target.offset.dx+rect.minX/factor-origin.x,dy:target.offset.dy+rect.minY/factor-origin.y)
        return (transform,rect,crop)
    }
}

/// One page of what `RenderLoop` shows: its image, turned by `orientation`, with its photo's colour cube (`ShownColor`, nil:
/// none), drawn into `rect`, a rectangle of the shared transform's image (`SpreadLayout.rects`). A single page's rect is
/// the transform's whole image; two pages of a spread share one virtual picture (`SpreadLayout.virtualSize`).
struct RenderPage: @unchecked Sendable {   // TiledImage is Sendable, ShownColor holds immutable cubes
    var image: TiledImage?
    var orientation: ImageOrientation
    var color: ShownColor<ColorLUT>?
    var rect: CGRect
    var orientedThumbnail: PixelSize?
    var viewReceipt: FileViewReceipt?
    weak var upscaleImage: TiledImage?
    var prefersNeuralUpscale = false
    var showsUpscaleAtFit = false
    var displayedImage: TiledImage? {
        (prefersNeuralUpscale || showsUpscaleAtFit ? upscaleImage : nil) ?? image
    }

    init(image: TiledImage?, orientation: ImageOrientation, color: ShownColor<ColorLUT>?, rect: CGRect,
         viewReceipt: FileViewReceipt? = nil, orientedThumbnail: PixelSize? = nil) {
        self.orientedThumbnail = orientedThumbnail
        self.viewReceipt = viewReceipt
        self.image = image
        self.orientation = orientation
        self.color = color
        self.rect = rect
    }
}

/// What `RenderLoop` shows: one page, or two left to right. A value of two fixed slots, so an `update` builds no array.
struct RenderPages: @unchecked Sendable {
    /// The page drawn first, which clears the frame; its image nil: no photo (only the background is drawn).
    var first: RenderPage
    var second: RenderPage?
    var montage: MontageFrame?
    var montageImages: [TiledImage]?
    var montageOrientations: [ImageOrientation]?
    var montageColors: [ShownColor<ColorLUT>]?

    init(first: RenderPage, second: RenderPage? = nil, montage: MontageFrame? = nil) {
        self.first = first
        self.second = second
        self.montage = montage
    }

    /// No photo.
    static let none = RenderPages(first: RenderPage(image: nil, orientation: .up, color: nil, rect: .zero))

    /// The first page's image, else the second's: the photo the layer is tagged for when the pair needs no conversion
    /// (`PairColorSpace`).
    var leadImage: TiledImage? { first.image ?? second?.image }

    /// Whether two page sets show the same images (by identity), page for page.
    func samePictures(as other: RenderPages) -> Bool {
        if montageImages != nil || other.montageImages != nil {
            guard let a = montageImages, let b = other.montageImages,
                  a.elementsEqual(b, by: { $0 === $1 }) else { return false }
        }
        return first.image === other.first.image && (second == nil) == (other.second == nil)
            && second?.image === other.second?.image
    }

    /// Whether either page's colour fade is still running at `now`.
    func colorRunning(at now: Double) -> Bool {
        (montageColors?.contains { $0.isRunning(at: now) } ?? false) || (first.color?.isRunning(at: now) ?? false) || (second?.color?.isRunning(at: now) ?? false)
    }
}

/// Draws frames on a dedicated thread, driven by a `CAMetalDisplayLink`, and only while something
/// changes: the main thread hands over what to show with `update`, the next display-link callback
/// draws it, and once nothing has changed for `IdlePolicy.grace` the link pauses (spec §3: idle ≈ 0 % CPU).
/// It does not pause on the first quiet callback: during a drag in full screen that callback fires just
/// before each event, and the resume round-trip would cost the frame.
///
/// Late latch: the callback does not read the snapshot at once but waits until half a refresh period
/// away from where input events have been arriving (`InputPhase`). In full screen, drag and scroll
/// events land within a millisecond of the callback, some before it and some after, so reading at the
/// callback gave some frames no event and others two (judder at a steady frame rate). Each callback
/// comes a frame or more before its deadline and the GPU needs about a millisecond, so the wait is
/// affordable; without a stream of input (keys, loads) there is no wait. It adds no input-to-photon
/// latency: the frame's presentation time is fixed when the callback fires, and reading later only lets
/// the events of the wait reach this frame instead of the next one.
///
/// Threads: `update` may be called from any thread (the app calls it from main). Everything else —
/// the `TileRenderer` (single-threaded by contract), the display link, the layer's colour-space tag —
/// is touched only on the render thread, so the main thread never waits for the GPU or a drawable.
/// `stop` ends that thread when the window closes.
final class RenderLoop: NSObject, CAMetalDisplayLinkDelegate, @unchecked Sendable {
    @MainActor var onEffectWarning: ((String) -> Void)?
    @MainActor var onPhotoTransitionResolved: ((UInt64, Bool) -> Void)?
    @MainActor var onPhotoTransitionPressure: (() -> Void)?

    struct PhotoBenchFrame: Sendable {
        let owner: URL?
        let encodedAt: CFTimeInterval
        let size: CGSize
        let captured: Bool
        let fraction: Double?
        let shift: Int
        let visible: Bool
        let sharp: Bool
        let montagePanels: Int
        var stationaryLeadIn = false
    }

    typealias PhotoBenchPresentation = @Sendable (PhotoBenchFrame, PhotoTransitionPresentation.Outcome) -> Void

    /// The caller binds this request to a visit. Only an unblended photo on a presented drawable satisfies it.
    final class PhotoPresentationRequest: Sendable {
        let requiresFit: Bool
        let zoomDetail: Bool
        let zoomFrame: (@MainActor @Sendable (ViewTransform, CFTimeInterval) -> Void)?
        let resolved: @MainActor @Sendable (CFTimeInterval?) -> Void

        init(requiresFit: Bool, zoomDetail: Bool = false, zoomFrame: (@MainActor @Sendable (ViewTransform, CFTimeInterval) -> Void)? = nil, resolved: @escaping @MainActor @Sendable (CFTimeInterval?) -> Void) {
            self.requiresFit = requiresFit
            self.zoomDetail = zoomDetail
            self.zoomFrame = zoomFrame
            self.resolved = resolved
        }
    }

    private struct RequestedPhotoPresentation: Sendable {
        let request: PhotoPresentationRequest
        let registration: Int
        var attempts = 0
        var inFlight = false
        var finished = false
    }

    private struct PhotoPresentationFrame: Sendable {
        let registration: Int
        let owner: URL
        let image: ObjectIdentifier
        let transform: ViewTransform
        let epoch: UInt64

        func matches(_ snapshot: Snapshot) -> Bool {
            snapshot.photoOwner == owner && snapshot.pages.leadImage.map(ObjectIdentifier.init) == image
                && snapshot.transform == transform && snapshot.transitionEpoch == epoch
        }
    }

    // Only the active photo view can own a transition surface, including when several viewer windows are open.
    @MainActor private static weak var capturingPhotoTransition: RenderLoop?
    @MainActor private static var photoTransitionPressure = false
    @MainActor static var allowsPhotoTransitions: Bool { !photoTransitionPressure }
    @MainActor private var requestedTransitionStyle = PhotoTransitionIntent.Style.instant
    /// What the main thread wants on screen, swapped atomically. `generation` counts updates, so the
    /// render thread can tell "changed since my last frame" without comparing images or transforms.
    private struct Snapshot: @unchecked Sendable {   // TiledImage is Sendable; CFRunLoop is safe to pass
        /// One or two pages, left to right, each with its image, orientation and colour cube (`RenderPage`). A page's cube
        /// is set in the same change as its image, so a frame never draws a photo with another photo's cube.
        var pages = RenderPages.none
        /// Laid out at the size of the picture the pages make: one page's oriented size, or a spread's virtual one.
        var transform = ViewTransform(imageSize: .zero, viewSize: .zero)
        var viewerMotion: (any ViewerMotion)?
        /// `background`, in linear light (the `_srgb` drawable encodes it).
        var background = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        /// The resampling keys (`upscale`, `downscale`, `lanczos-antiring`, `pixel-art`).
        var resample = ResampleSettings()
        /// The transparency keys (`transparency`, `checker-size`, `checker-colors`) and the window's backing scale.
        var transparency = TransparencySettings()
        var backingScale = 1.0
        /// The colour space of the photo on its way while no image is drawn (`expectColorSpace`); nil: none known.
        var expected: CGColorSpace?
        /// The photo is held back (`hold`): frames draw only the background, the layer already tagged for `image`.
        var held = false
        var bypassColour = false
        var generation = 0
        var photoOwner: URL?
        var requestedPhotoPresentation: RequestedPhotoPresentation?
        var browser62=false
        var grid61:GridFrame61?
        var gridRetries61=0
        var gridSerial64:UInt64=0
        var opening:Opening58?
        var transitionStyle = PhotoTransitionIntent.Style.instant
        var transitionEpoch: UInt64 = 0
        var transition: PhotoTransitionIntent?
        var transitionRetries = 0
        var transitionReleaseQueued = false
        var photoBench: PhotoBenchPresentation?
        var benchPresentation: (@Sendable (ViewTransform, CFTimeInterval, CFTimeInterval) -> Void)?
        /// When the newest `update` arrived, for the input→present measurement (`LOUPE_DEBUG`).
        var inputTime: CFTimeInterval = 0
        /// Owned by the render thread: whether the link is (about to be) paused, and whether a wake-up
        /// block is already queued, so a burst of updates (a live resize) queues one wake-up, not hundreds.
        var paused = false
        var wakeQueued = false
        var runLoop: CFRunLoop?
        /// When recent `update`s arrived, for the late latch.
        var inputPhase = InputPhase()
        /// Set by `stop`: no change is taken any more and the render thread is on its way out.
        var stopped = false
        /// `LOUPE_DEBUG` only (windows spec §3.8): the session whose activation waits for its first sharp frame
        /// (`watchSharp`) and when it was activated; the generation of the last frame drawn at the level its zoom
        /// wants, nil when that frame was not.
        var sharpWatch: (session: Int, since: CFTimeInterval)?
        var sharpGeneration: Int?
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: Snapshot())
    private let montageWarmRequested = OSAllocatedUnfairLock(initialState: false)

    private func prepareMontageIfNeeded() {
        let request = montageWarmRequested.withLock { requested in
            guard !requested else { return false }
            requested = true
            return true
        }
        guard request else { return }
        context.prepareMontagePipelines(pixelFormat: layer.pixelFormat) { [weak self] in
            self?.changeIfNeeded { s in
                s.pages.montage != nil || s.viewerMotion is MontageFlight
            }
        }
    }

    /// Frame statistics for the extended stats bar. Recorded only while `enabled` (the UI sets it while the
    /// bar is extended), so at rest and with the bar hidden or compact no presented handler is even added.
    private struct Measured {
        var enabled = false
        var stats = FrameStats()
        /// Presentation time of the previous presented frame; 0 until one is seen since enabling.
        var lastPresented: CFTimeInterval = 0
    }
    private let measured = OSAllocatedUnfairLock(initialState: Measured())
    private let layer: CAMetalLayer
    private let context: MetalContext

    // Render thread only.
    private var renderer: TileRenderer?
    private var link: CAMetalDisplayLink?
    private var drawnGeneration = -1   // the first callback always draws (clears whatever the layer had)
    /// The last drawn frame was in the middle of a colour fade (`mix` < 1): the next callback draws again, whatever
    /// the generation, so the frame at the fade's end (`mix` 1) is drawn too and the link idles only after it.
    private var drawnColorRunning = false
    private var drawnPhotoTransitionRunning = false
    private var drawnMotionRunning = false
    // Render-thread only. Keep the settled page through the wake tick.
    private weak var primedPhrase:PhraseFlight?
    private var phraseEpoch:Double?
    private var phraseWarmup = 0
    private var photoTransitions: PhotoTransitionRenderer?
    private var idlePolicy = IdlePolicy()
    private var returnClock: CADisplayLink?
    /// `pairColorSpace`'s last answer and the two spaces it was for.
    private var pairSpaces: (first: CGColorSpace, second: CGColorSpace, pair: PairColorSpace)?
    private var openingSpace: (source: CGColorSpace, matrix: simd_float3x3?)?
    private var tagGate = TagGate<CGColorSpace>()
    private var framePeriod = FramePeriod()
    /// Set by the stop block (`stop`): the thread leaves its run loop.
    private var finished = false
    /// The latch never waits past this long before the callback's `targetTimestamp`, leaving time to
    /// encode and commit.
    private static let latchMargin: TimeInterval = 0.004
    /// Shorter latch delays are not worth a sleep.
    private static let minLatch: TimeInterval = 0.0005
    private static let noImageColorSpace = CGColorSpace(name: CGColorSpace.displayP3)!

    /// Starts the render thread. The `TileRenderer` is created on it (for `layer.pixelFormat`, which must
    /// be an `_srgb` format), so the renderer never leaves that thread.
    init(layer: CAMetalLayer, context: MetalContext = .shared) {
        self.layer = layer
        self.context = context
        super.init()
        let thread = Thread { [self] in run() }
        thread.name = "Loupe render"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// Shows `pages` (one or two, left to right; `.none`: no photo) with `transform`, laid out at the size of the picture they
    /// make (one page: its oriented size and a rect of all of it, which draws as a single photo always has; two: the
    /// spread's virtual size), each page turned by its orientation and through its photo's colour cube (with the fade
    /// into it; nil: none), from the next display refresh on. Images and colours are one change, so no frame pairs a
    /// photo with another photo's cube. `transform.viewSize` must be the layer's `drawableSize` (set both together); a
    /// frame whose drawable still has the old size is skipped rather than drawn misregistered. Cheap and non-blocking: a
    /// lock-protected store plus, when the link is paused, one block queued on the render thread's run loop to resume it.
    func update(pages: RenderPages, transform: ViewTransform, photoOwner: URL? = nil,
                replacing transition: PhotoTransitionIntent? = nil, photoPresentation: PhotoPresentationRequest? = nil,
                phrase:PhraseRequest? = nil, cutContext:Bool = false) {
        if pages.montage != nil { prepareMontageIfNeeded() }
        let now = CACurrentMediaTime()
        // Only the retained run-loop handle leaves the lock. CFRunLoopPerformBlock/WakeUp support cross-thread
        // control; rendering remains on its own thread. Use checked locking when CFRunLoop gains Sendable in the SDK.
        let wake: CFRunLoop? = state.withLockUnchecked { s in
            guard !s.stopped else { return nil }
            // A new manual stop can have the same owner URL as the previous
            // crop. Invalidate its animation atomically with the new panels.
            if cutContext {
                if s.viewerMotion is PhraseFlight { s.viewerMotion = nil }
                s.transition = nil
                s.transitionRetries = 0
                s.transitionEpoch &+= 1
            }
            var replacement = transition
            if let phrase, let photoOwner, s.transform.viewSize == transform.viewSize,
               let flight = PhraseFlight(owner:photoOwner,from:transform,phrase:phrase.phrase,
                    previous:s.pages,next:pages,start:now,duration:phrase.duration,reverse:phrase.reverse) {
                s.viewerMotion = flight
                replacement = nil
                s.transition = nil
                s.transitionEpoch &+= 1
            } else if s.viewerMotion is PhraseFlight && (transition != nil ||
                        pages.montage?.panels != s.pages.montage?.panels || pages.montage?.layoutMask != 0) {
                s.viewerMotion = nil
            }
            s.pages = pages
            if s.transform.viewSize != transform.viewSize { s.transitionEpoch &+= 1 }
            if let flight = s.viewerMotion,
               (flight.owner != photoOwner || flight.from.viewSize != transform.viewSize || flight.from.imageSize != transform.imageSize) {
                s.viewerMotion = nil
            }
            if s.viewerMotion == nil { s.inputPhase.recordInput(at: now) }
            s.transform = transform
            if let replacement {
                s.transition = replacement
                s.transitionRetries = 0
            } else if s.photoOwner != photoOwner {
                s.transition = nil
            }
            s.photoOwner = photoOwner
            if s.requestedPhotoPresentation?.request !== photoPresentation {
                s.requestedPhotoPresentation = photoPresentation.map {
                    RequestedPhotoPresentation(request: $0, registration: s.generation)
                }
            }
            s.generation += 1
            s.inputTime = now
            guard s.paused, !s.wakeQueued, let runLoop = s.runLoop else { return nil }
            s.wakeQueued = true
            return runLoop
        }
        DebugLog.log("update gen \(state.withLock { $0.generation }) wake=\(wake != nil)")
        guard let wake else { return }
        CFRunLoopPerformBlock(wake, CFRunLoopMode.defaultMode.rawValue) { [self] in resume() }
        CFRunLoopWakeUp(wake)
    }

    func setViewerMotion(_ flight: any ViewerMotion) {
        if flight is MontageFlight { prepareMontageIfNeeded() }
        changeIfNeeded { s in
            guard s.viewerMotion !== flight else { return false }
            s.viewerMotion = flight
            s.inputPhase = InputPhase()
            return true
        }
    }

    func clearViewerMotion(_ flight: any ViewerMotion, keeping montage: MontageFrame? = nil) {
        changeIfNeeded { s in
            guard s.viewerMotion === flight else { return false }
            if let montage { s.pages.montage = montage }
            s.viewerMotion = nil
            s.inputPhase = InputPhase()
            return true
        }
    }

    @MainActor func setPhotoTransitionStyle(_ style: PhotoTransitionIntent.Style) {
        guard requestedTransitionStyle != style else { return }
        requestedTransitionStyle = style
        if style == .instant {
            if Self.capturingPhotoTransition === self { Self.capturingPhotoTransition = nil }
        } else if Self.capturingPhotoTransition !== self {
            Self.capturingPhotoTransition?.setPhotoTransitionStyle(.instant)
            Self.capturingPhotoTransition = self
        }
        publishPhotoTransitionStyle()
    }

    @MainActor static func setPhotoTransitionPressure(_ level: MemoryPressure) {
        let constrained = level != .normal
        guard photoTransitionPressure != constrained else { return }
        photoTransitionPressure = constrained
        if constrained { capturingPhotoTransition?.onPhotoTransitionPressure?() }
        capturingPhotoTransition?.publishPhotoTransitionStyle()
    }

    @MainActor private func publishPhotoTransitionStyle() {
        let style: PhotoTransitionIntent.Style = Self.photoTransitionPressure ? .instant : requestedTransitionStyle
        PhotoTransitionRenderer.prepare(style, context: context)
        var newEpoch: UInt64?
        changeIfNeeded { s in
            guard s.transitionStyle != style else { return false }
            s.transitionStyle = style
            s.transitionEpoch &+= 1
            newEpoch = s.transitionEpoch
            return true
        }
        if let newEpoch { DebugLog.log("photo transition renderer style \(style), epoch \(newEpoch)") }
        if style == .instant { releasePhotoTransitionSurface() }
    }

    /// A held transition spends no display ticks between input updates.
    func photoScrubChanged(_ scrub: PhotoScrub) {
        changeIfNeeded { s in
            guard s.transition?.scrub === scrub else { return false }
            s.inputTime = CACurrentMediaTime()
            return true
        }
    }

    // Discard both pending intent and an already submitted dissolve. A new
    // montage step may have the same URL as the old one.
    func endPhrase() {
        changeIfNeeded { s in
            guard s.viewerMotion is PhraseFlight else { return false }
            s.viewerMotion = nil
            return true
        }
    }

    func endContextTransition() {
        changeIfNeeded { s in
            guard s.pages.montage != nil else { return false }
            if s.viewerMotion is PhraseFlight { s.viewerMotion = nil }
            s.transition = nil
            s.transitionRetries = 0
            s.transitionEpoch &+= 1
            return true
        }
    }

    func cancelPhotoTransition(generation: UInt64) {
        changeIfNeeded { s in
            guard s.transition?.generation == generation else { return false }
            s.transition = nil
            return true
        }
    }

    func browser62(_ showing:Bool) {
        changeIfNeeded { s in
            guard s.browser62 != showing else {return false}
            s.browser62=showing
            if !showing {s.grid61=nil}
            if showing { s.viewerMotion = nil }
            return true
        }
    }
    func finishReturn62(_ frame:GridFrame61) {
        switchReturnClock(nil)
        change { s in
            s.opening=nil
            if s.browser62 {s.grid61=frame;s.gridRetries61=0;s.gridSerial64 &+= 1}
        }
    }
    func grid61(_ frame:GridFrame61, browser: Bool = true) {
        changeIfNeeded { state in
            guard state.browser62 == browser,state.opening == nil else {return false}
            state.gridSerial64 &+= 1
            state.grid61=frame
            state.gridRetries61=0
            return true
        }
    }
    func removeGrid61(_ owner:UUID) {
        changeIfNeeded { s in
            guard s.grid61?.owner==owner else {return false}
            s.grid61=nil
            return true
        }
    }
    func openScene(_ opening: Opening58?, clock: CADisplayLink?) {
        if clock != nil || state.withLock({ $0.opening?.reverse62 != nil }) {
            switchReturnClock(clock)
        }
        opening?.trace?.mark("enqueue")
        change { if opening != nil { $0.grid61=nil }; $0.opening=opening }
    }

    /// A CAMetalDisplayLink exclusively owns the layer's drawable queue.
    /// Release it on its own run loop before taking any direct drawable.
    /// Cancellation and successful completion both restore the normal driver.
    private func switchReturnClock(_ clock: CADisplayLink?) {
        let loop = state.withLockUnchecked { $0.runLoop }
        if let loop {
            CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) { [self] in
                guard !finished else { clock?.invalidate(); return }
                let replacing = returnClock != nil
                returnClock?.invalidate()
                returnClock = clock
                if let clock {
                    link?.invalidate()
                    link = nil
                    clock.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
                    clock.add(to: .current, forMode: .default)
                } else if replacing {
                    installMetalClock()
                    resume()
                }
            }
            CFRunLoopWakeUp(loop)
        } else { clock?.invalidate() }
    }
    func cancelPhotoPresentation(_ request: PhotoPresentationRequest) {
        state.withLock { s in
            if s.requestedPhotoPresentation?.request === request { s.requestedPhotoPresentation = nil }
        }
    }

    func invalidatePhotoTransitionOutput() {
        changeIfNeeded { s in
            guard s.transitionStyle != .instant else { return false }
            s.transitionEpoch &+= 1
            return true
        }
    }

    func setPhotoTransitionBenchPresentation(_ observe: PhotoBenchPresentation?) {
        state.withLock { $0.photoBench = observe }
    }

    var isPausedForPhotoTransitionBench: Bool { state.withLock { $0.paused } }

    /// A hidden layer can stop lending drawables before the next callback. Free its transition surface on
    /// the render thread even in that case, with a single queued block per loss of eligibility.
    private func releasePhotoTransitionSurface() {
        let wake: CFRunLoop? = state.withLockUnchecked { s in
            guard !s.transitionReleaseQueued, let runLoop = s.runLoop else { return nil }
            s.transitionReleaseQueued = true
            return runLoop
        }
        guard let wake else { return }
        CFRunLoopPerformBlock(wake, CFRunLoopMode.defaultMode.rawValue) { [self] in
            let release = state.withLock { s in
                s.transitionReleaseQueued = false
                return s.transitionStyle == .instant
            }
            if release { photoTransitions = nil; drawnPhotoTransitionRunning = false }
        }
        CFRunLoopWakeUp(wake)
    }

    /// Draws only the background while `on`, the image kept for when it is let go (`launch-reveal`: a launch into
    /// full screen shows the photo once the window has settled, not during the system's animation). Any thread.
    func hold(_ on: Bool) {
        changeIfNeeded { s in
            guard s.held != on else { return false }
            s.held = on
            s.transitionEpoch &+= 1
            return true
        }
    }

    /// Temporarily suppress the final correction LUT on both pages. Retain the
    /// live cubes so edits or asynchronous colour analysis survive release.
    func setColourBypass(_ on: Bool) {
        changeIfNeeded { snapshot in
            guard snapshot.bypassColour != on else { return false }
            snapshot.bypassColour = on
            return true
        }
    }

    /// The colour around the picture from the next display refresh on (`background`). Any thread.
    func setBackground(_ color: BackgroundColor) {
        let c = color.linear
        change { $0.background = MTLClearColor(red: c.red, green: c.green, blue: c.blue, alpha: 1) }
    }

    /// The colour space of the photo being loaded while there is no image to draw (nil: none known). With no image the
    /// layer is tagged with it instead of Display P3, so when the pixels arrive the layer already carries their tag
    /// and they are drawn at once, not a refresh later (`retagIfNeeded`). Only the background is drawn meanwhile, in
    /// the space it would have next to the photo anyway. Any thread.
    func expectColorSpace(_ space: CGColorSpace?) {
        // Only the retained run-loop handle leaves the lock. CFRunLoopPerformBlock/WakeUp support cross-thread
        // control; rendering remains on its own thread. Use checked locking when CFRunLoop gains Sendable in the SDK.
        let wake: CFRunLoop? = state.withLockUnchecked { s in
            guard !s.stopped, s.expected != space else { return nil }
            s.expected = space
            guard s.pages.leadImage == nil else { return nil }   // ignored while an image is drawn: no new frame
            s.generation += 1
            guard s.paused, !s.wakeQueued, let runLoop = s.runLoop else { return nil }
            s.wakeQueued = true
            return runLoop
        }
        guard let wake else { return }
        CFRunLoopPerformBlock(wake, CFRunLoopMode.defaultMode.rawValue) { [self] in resume() }
        CFRunLoopWakeUp(wake)
    }

    /// The resampling filters from the next display refresh on (a config reload changes them mid-session). Any thread.
    func setResampling(_ settings: ResampleSettings) {
        change { $0.resample = settings }
    }

    /// What shows through transparent pixels from the next display refresh on (a config reload changes it). Any thread.
    func setTransparency(_ settings: TransparencySettings) {
        change { $0.transparency = settings }
    }

    /// The window's backing scale (drawable px per point), for the checkerboard's cell size. Any thread.
    func setBackingScale(_ scale: Double) {
        change {
            $0.backingScale = scale
            $0.transitionEpoch &+= 1
        }
    }

    /// Applies `body` to the snapshot as a new generation and wakes the paused link to draw it.
    private func change(_ body: (inout Snapshot) -> Void) {
        changeIfNeeded { body(&$0); return true }
    }

    /// `change`, but when `body` returns false (nothing changed) no new generation and no wake-up.
    private func changeIfNeeded(_ body: (inout Snapshot) -> Bool) {
        // Only the retained run-loop handle leaves the lock. CFRunLoopPerformBlock/WakeUp support cross-thread
        // control; rendering remains on its own thread. Use checked locking when CFRunLoop gains Sendable in the SDK.
        let wake: CFRunLoop? = state.withLockUnchecked { s in
            guard !s.stopped, body(&s) else { return nil }
            s.generation += 1
            guard s.paused, !s.wakeQueued, let runLoop = s.runLoop else { return nil }
            s.wakeQueued = true
            return runLoop
        }
        guard let wake else { return }
        CFRunLoopPerformBlock(wake, CFRunLoopMode.defaultMode.rawValue) { [self] in resume() }
        CFRunLoopWakeUp(wake)
    }

    /// `LOUPE_DEBUG` (windows spec §3.8): logs `sharp <session> +<ms>` when the first frame drawn at the level the zoom
    /// wants is on glass, ms from `since`; `+0 ms (on screen)` when the frame on screen already is and nothing changed
    /// since. Adds no frame. Any thread.
    func watchSharp(session: Int, since: CFTimeInterval) {
        let onScreen = state.withLock { s -> Bool in
            guard !s.stopped else { return false }
            // Its levels may have been evicted in place since that frame (the cache's `evict(finerThan:)`).
            if s.sharpGeneration == s.generation, s.pages.leadImage != nil, !s.held,
               Self.isSharp(s.pages, s.transform) {
                s.sharpWatch = nil
                return true
            }
            s.sharpWatch = (session, since)
            return false
        }
        if onScreen { DebugLog.log("sharp \(session) +0 ms (on screen)") }
    }

    /// `isSharp` of every page with an image, each at its own scale.
    private static func isSharp(_ pages: RenderPages, _ transform: ViewTransform) -> Bool {
        if pages.second == nil, let montage = pages.montage, let image = pages.first.image {
            return montage.panels.enumerated().allSatisfy { index, tile in
                let source = pages.montageImages?[index] ?? image
                let orientation = pages.montageOrientations?[index] ?? pages.first.orientation
                let oriented = orientation.orientedSize(source.grid.imageSize)
                let size = CGSize(width: oriented.width, height: oriented.height)
                let finest = source.finestResidentLevel
                guard tile.source.width > 0, tile.source.height > 0 else { return true }
                let scale = max(tile.rect.width / (tile.source.width * size.width),
                                tile.rect.height / (tile.source.height * size.height))
                let local = ViewTransform(imageSize: size, viewSize: tile.rect.size, mode: .actual(scale))
                return local.hasPhotoDetail(finest: finest, levels: source.grid.levelCount,
                                            orientedThumbnail: pages.first.orientedThumbnail)
            }
        }
        func sharp(_ page: RenderPage) -> Bool {
            guard let image = page.image else { return true }
            let local = placement(page, image, transform)?.transform ?? transform
            return local.hasPhotoDetail(finest: image.finestResidentLevel, levels: image.grid.levelCount,
                                        orientedThumbnail: page.orientedThumbnail)
        }
        return sharp(pages.first) && (pages.second.map(sharp) ?? true)
    }

    /// Where a page of a spread is drawn (`PagePlacement`); nil for a page whose rect is the transform's whole image,
    /// drawn with the transform itself, as a single photo always was.
    private static func placement(_ page: RenderPage, _ image: TiledImage, _ transform: ViewTransform) -> PagePlacement? {
        guard page.rect != CGRect(origin: .zero, size: transform.imageSize) else { return nil }
        let size = page.orientation.orientedSize(image.grid.imageSize)
        return PagePlacement(rect: page.rect, pageSize: CGSize(width: size.width, height: size.height), shared: transform)
    }

    /// Starts or stops recording per-frame GPU time and presentation intervals (`frameStats()`); the window
    /// starts empty each time it is turned on. Any thread.
    func setFrameStatsEnabled(_ on: Bool) {
        measured.withLock {
            guard $0.enabled != on else { return }
            $0 = Measured(enabled: on)
        }
    }

    func setBenchPresentation(_ observe: (@Sendable (ViewTransform, CFTimeInterval, CFTimeInterval) -> Void)?) {
        state.withLock { $0.benchPresentation = observe }
    }

    /// A copy of the last 240 presented frames' statistics. Any thread.
    func frameStats() -> FrameStats { measured.withLock { $0.stats } }

    /// Ends the render thread (the window closes): from here on changes are ignored, and a block queued on the thread's
    /// run loop takes the display link off it, lets the renderer and the last snapshot go and leaves the loop, so the
    /// thread exits. Does not wait for that: a frame in flight finishes first on the render thread, which never waits
    /// for main. Any thread; a second call does nothing.
    func stop() {
        // Cross-thread run-loop control only; no renderer or display-link state escapes the render thread.
        let runLoop: CFRunLoop? = state.withLockUnchecked { s in
            guard !s.stopped else { return nil }
            s.stopped = true
            s.pages = .none
            s.requestedPhotoPresentation = nil
            return s.runLoop   // nil: the thread has not reached its loop yet and sees `stopped` there
        }
        guard let runLoop else { return }
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) { [self] in shutDown() }
        CFRunLoopWakeUp(runLoop)
    }

    // MARK: Render thread

    private func installMetalClock() {
        let link = CAMetalDisplayLink(metalLayer: layer)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        if let latency = RenderTuning.current.frameLatency { link.preferredFrameLatency = Float(latency) }
        DebugLog.log("frame latency \(link.preferredFrameLatency), drawables \(layer.maximumDrawableCount)")
        link.delegate = self
        link.add(to: .current, forMode: .default)
        self.link = link
    }

    private func run() {
        renderer = TileRenderer(context: context, pixelFormat: layer.pixelFormat)
        renderer?.log = { DebugLog.log($0) }
        renderer?.effectWarning = { [weak self] message in
            Task { @MainActor [weak self] in self?.onEffectWarning?(message) }
        }
        installMetalClock()
        // In the same critical section as `stop`'s check: either it finds the run loop and queues the stop block, or
        // the thread finds `stopped` here and ends at once.
        let stopped = state.withLock { s -> Bool in
            if !s.stopped { s.runLoop = CFRunLoopGetCurrent() }
            return s.stopped
        }
        if stopped { shutDown() }
        // A port keeps the run loop alive even if the link's source were removed: `run(mode:before:)` returns at
        // once on a run loop without sources, and this loop would then spin.
        RunLoop.current.add(NSMachPort(), forMode: .default)
        while !finished { _ = RunLoop.current.run(mode: .default, before: .distantFuture) }
        DebugLog.log("render thread done")
    }

    /// The render thread's part of `stop`: the link off the run loop, the renderer and snapshot let go, the loop left
    /// (`CFRunLoopStop` ends the current `run(mode:before:)`, and `finished` the `while` around it).
    private func shutDown() {
        returnClock?.invalidate()
        returnClock = nil
        link?.invalidate()
        link = nil
        renderer = nil
        photoTransitions = nil
        state.withLock { s in
            s.pages = .none
            s.runLoop = nil
        }
        finished = true
        CFRunLoopStop(CFRunLoopGetCurrent())
    }

    private func resume() {
        state.withLock {
            $0.wakeQueued = false
            $0.paused = false
        }
        if returnClock == nil { link?.isPaused = false }
        DebugLog.log("resume")
    }

    // During a Space switch Core Animation can dispatch a deferred update from
    // the main transaction flush while the render thread is encoding a frame.
    // Reject it before even reading the clocks. The owning link will sample the
    // pending generation on its next tick without retaining a stale drawable.
    private var acceptsDisplayTick: Bool {
        state.withLock { !$0.stopped && $0.runLoop === CFRunLoopGetCurrent() }
    }

    #if DEBUG
    /// Exercise the same entry gate from both threads without needing a visible drawable.
    func probeDisplayClockOwner(_ done: @escaping @Sendable (Bool) -> Void) -> Bool {
        guard let loop = state.withLockUnchecked({ $0.runLoop }) else { return false }
        let rejectsMain = !acceptsDisplayTick
        CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) { @Sendable [self] in
            done(rejectsMain && acceptsDisplayTick)
        }
        CFRunLoopWakeUp(loop)
        return true
    }
    #endif

    @objc func tickReturn(_ clock: CADisplayLink) {
        guard acceptsDisplayTick, returnClock === clock else { return }
        let snapshot = state.withLock { $0 }
        guard !snapshot.stopped, let opening = snapshot.opening, opening.reverse62 != nil,
              snapshot.generation != drawnGeneration || drawnPhotoTransitionRunning else { return }
        let now = CACurrentMediaTime()
        guard let drawable = layer.nextDrawable(), state.withLock({ !$0.stopped && $0.opening === opening }) else { return }
        draw(snapshot, drawable: drawable, timing: (now, CACurrentMediaTime()),
             photoTime: clock.targetTimestamp, allowTransition: true, directPeriod: clock.targetTimestamp - clock.timestamp)
    }

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        guard acceptsDisplayTick, returnClock == nil, link === self.link else { return }
        // Late latch: wait (on this dedicated thread) until half a period away from the input phase, but
        // never closer than `latchMargin` to the deadline. The log line carries the callback's own time.
        let callbackTime = CACurrentMediaTime()
        let target = update.targetTimestamp
        let presentationTime = update.targetPresentationTimestamp
        let period = framePeriod.record(targetTimestamp: target)
        // The snapshot as of the callback is kept too (read only, no state change): this callback's
        // drawable has the drawableSize of this moment, which a resize during the latch may change.
        let (wanted, early) = state.withLock { s -> (TimeInterval, Snapshot) in
            // Autonomous geometry is sampled at the drawable's presentation time.
            // Waiting for a main-thread input phase can only spend render budget.
            (s.viewerMotion == nil && s.grid61?.scroll == nil && s.grid61?.slide == nil ? s.inputPhase.latchDelay(callbackAt: callbackTime, period: period) : 0, s)
        }
        let latch = min(wanted, target - Self.latchMargin - callbackTime)
        let latching = latch >= Self.minLatch
        DebugLog.log(String(format: "callback target %.4f present %.4f period %.2f ms latch %.1f ms",
                            target, update.targetPresentationTimestamp, period * 1000, latching ? latch * 1000 : 0))
        if latching { Self.wait(until: callbackTime + latch) }

        // Only after the latch is the snapshot read. The change check, the policy's decision and the
        // `paused` flag are one critical section: an `update` either lands before it (and is seen as a
        // change) or after it (and, if the policy said pause, sees `paused` and queues `resume`, which
        // runs on this thread after us). No change is ever missed, and `paused` is only ever set when the
        // link is really about to pause. During the latch `paused` is false, so an `update` then queues
        // no wake-up and is simply seen here.
        let (snapshot, action) = state.withLock { s -> (Snapshot?, IdlePolicy.Action) in
            guard !s.stopped else { return (nil, .skip) }   // stopped during the latch: the stop block comes next
            let scrubHeld = s.transition?.scrub?.isHeld == true
            let retry = !scrubHeld && !s.browser62 && s.grid61 == nil && !s.held && (s.pages.first.viewReceipt?.requestPresentationRetry() == true
                || s.pages.second?.viewReceipt?.requestPresentationRetry() == true)
            let retryCapture = !scrubHeld && !s.browser62 && s.grid61 == nil && s.transitionStyle != .instant && !s.held
                && photoTransitions?.requestCaptureRetry(generation: s.generation) == true
            let action = idlePolicy.frame(changed: s.generation != drawnGeneration || drawnColorRunning
                || drawnPhotoTransitionRunning || drawnMotionRunning || drawnGridMotionRunning
                || s.grid61.map { $0.prepared.animationEndTime > presentationTime ||
                    $0.slide.map { $0.delivery.wantsFrame(at: presentationTime) } == true ||
                    $0.scroll.map { $0.motion.wantsFrame(in: $0.coverage) } == true } == true
                || (s.transition == nil && s.viewerMotion.map { !$0.isFinished(at: presentationTime) } == true)
                || retry || retryCapture, at: target)
            if action == .pause { s.paused = true }
            return (action == .draw ? s : nil, action)
        }
        DebugLog.log(latching ? String(format: "latched %.2f ms late: ", (CACurrentMediaTime() - callbackTime - latch) * 1000) + "\(action)"
                              : "latched: \(action)")
        switch action {
        case .draw:
            guard let snapshot else { break }
            // A detached/parked grid is still a browser. Never expose the
            // retained viewer page while its replacement scene is pending.
            if snapshot.browser62 && snapshot.grid61==nil && snapshot.opening==nil {
                drawnGeneration=snapshot.generation
                drawnColorRunning=false
                drawnPhotoTransitionRunning=false
                drawnMotionRunning=false
                drawnGridMotionRunning=false
                break
            }
            let drawable = update.drawable
            let timing = snapshot.opening?.trace != nil || (DebugLog.isEnabled && snapshot.benchPresentation != nil)
                ? (callback: callbackTime, drawable: CACurrentMediaTime()) : nil
            if let grid=snapshot.grid61 {
                let key=(serial:snapshot.gridSerial64,attempt:snapshot.gridRetries61,
                         width:drawable.texture.width,height:drawable.texture.height)
                let moving = grid.prepared.animationEndTime > presentationTime ||
                    grid.slide.map { $0.delivery.wantsFrame(at: presentationTime) } == true ||
                    grid.scroll.map { $0.motion.wantsFrame(in: $0.coverage) } == true
                if let previousGrid64, previousGrid64==key, !moving, !drawnGridMotionRunning {
                    drawnGeneration=snapshot.generation
                    break
                }
                drawGrid61(grid,drawable,snapshot.generation,key,time:presentationTime, moving:moving)
                break
            }
            drawnGridMotionRunning=false
            let choice = LatchedFrame.choose(
                drawable: CGSize(width: drawable.texture.width, height: drawable.texture.height),
                latched: snapshot.transform.viewSize,
                early: latching ? early.transform.viewSize : nil,
                earlyIsNew: early.generation != drawnGeneration)
            if choice == .early {
                // Drawn now, the latched one next callback (`drawnGeneration` stays behind it).
                DebugLog.log("resized during latch: drawing pre-latch gen \(early.generation), not gen \(snapshot.generation)")
            }
            draw(choice == .early && !early.browser62 && !snapshot.browser62 && early.grid61 == nil ? early : snapshot, drawable: drawable, timing: timing,
                 photoTime:presentationTime,allowTransition:choice == .latched,displayPeriod:period)
        case .skip:
            break   // stay awake: a change within the grace period is drawn by the next callback
        case .pause:
            link.isPaused = true
            DebugLog.log("idle: display link paused")
        }
    }

    /// Blocks this (dedicated) thread until `deadline` on the `CACurrentMediaTime` clock, to within
    /// about 0.1 ms. The kernel lets a timed wait of a non-real-time thread wake late by a share of its
    /// length (measured: 12 % in the app, 25 % from a terminal, so an 8 ms wait woke 1–2 ms late), so
    /// this waits for 80 % of what remains, again and again: each step lands at or before the deadline
    /// and the remainder shrinks geometrically (one or two extra wake-ups).
    private static func wait(until deadline: CFTimeInterval) {
        while true {
            let remaining = deadline - CACurrentMediaTime()
            guard remaining > 0.0001 else { return }
            mach_wait_until(mach_absolute_time() + UInt64(remaining * 0.8 * ticksPerSecond))
        }
    }

    private static let ticksPerSecond: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return 1e9 * Double(info.denom) / Double(info.numer)
    }()

    // Changes to the retained viewer do not invalidate identical grid pixels.
    // A new viewport, destination size or explicit retry must still be drawn.
    private var previousGrid64:(serial:UInt64,attempt:Int,width:Int,height:Int)?
    private var drawnGridMotionRunning = false
    private static let gridSpace61=CGColorSpace(name:CGColorSpace.sRGB)!
    private func drawGrid61(_ grid:GridFrame61,_ drawable:CAMetalDrawable,_ generation:Int,
                            _ key:(serial:UInt64,attempt:Int,width:Int,height:Int), time: Double, moving: Bool) {
        guard retagIfNeeded(for:Self.gridSpace61) else {return}
        drawnColorRunning=false
        drawnPhotoTransitionRunning=false
        drawnMotionRunning=false
        photoTransitions=nil
        drawnGeneration=generation
        drawnGridMotionRunning=moving
        var sample: GridScrollMotion.Sample?
        var translation = grid.translation
        let slideSample = grid.slide?.delivery.sample(at: time)
        let opacity = slideSample?.opacity ?? grid.contentOpacity
        let decorations = slideSample?.decorations ?? grid.decorations
        if let slideSample { translation.x += slideSample.offset.x }
        if let scroll = grid.scroll {
            guard let current = scroll.motion.sample(at: time, in: scroll.coverage) else {
                drawnGridMotionRunning=false
                return
            }
            sample = current
            translation.y += scroll.baseTop - current.top
        }
        guard let buffer=context.queue.makeCommandBuffer(),
              grid.prepared.encode(into:buffer,target:drawable.texture,viewport:grid.viewport,
                                   fade:grid.focus?.2 ?? 0, lifted:grid.focus?.0.texture, offset:translation, time:time, contentOpacity:opacity, decorations:decorations) else {return}
        if let (card, rect, _) = grid.focus {
            guard card.encode(rect, crop:rect.intersection(grid.viewport), target:drawable.texture,
                              commands:buffer, preserve:true) else { return }
        }
        previousGrid64=key
        buffer.label="Visible grid"
        context.frames.track(buffer)
        let report=grid.presented, gpu=grid.gpu
        let scroll = grid.scroll, scrollSample = sample, slide = grid.slide
        drawable.addPresentedHandler { [weak self] d in
            let t=d.presentedTime
            if t>0 {
                if let scroll, let scrollSample {
                    scroll.delivery.record(scrollSample, at: t, action: scroll.presented)
                    scroll.bench?(time, t, scrollSample.top)
                } else if let slide, let slideSample {
                    slide.delivery.record(slideSample, at: t, action: slide.presented)
                } else {
                    DispatchQueue.main.async {report(t)}
                }
            } else {
                // On resume the first three submitted drawables can be discarded
                // (surface61/test1 and unified60/live/netSky). Only retry the latest.
                self?.changeIfNeeded { state in
                    guard state.gridSerial64==key.serial, state.gridRetries61==key.attempt, state.grid61 != nil,
                          state.gridRetries61<3 else {return false}
                    state.gridRetries61+=1
                    return true
                }
            }
        }
        buffer.addCompletedHandler { cb in
            let duration=max(0,cb.gpuEndTime-cb.gpuStartTime)*1000
            DispatchQueue.main.async {gpu(duration)}
        }
        buffer.present(drawable)
        buffer.commit()
    }

    private func draw(_ supplied: Snapshot, drawable: CAMetalDrawable,
                      timing: (callback: CFTimeInterval, drawable: CFTimeInterval)?, photoTime: CFTimeInterval,
                      allowTransition: Bool, directPeriod: Double? = nil, displayPeriod:Double? = nil) {
        var motionTime = photoTime.isFinite && photoTime > 0 ? photoTime : CACurrentMediaTime()
        let viewerMotion: (any ViewerMotion)?
        if !supplied.browser62, supplied.opening == nil, supplied.transition == nil,
           let flight = supplied.viewerMotion, flight.owner == supplied.photoOwner {
            viewerMotion = flight
        } else { viewerMotion = nil }
        if viewerMotion == nil { drawnMotionRunning = false }
        // At 6K the first presented drawable after wake often spans two
        // refreshes. Wait for a real receipt, bounded to four ticks if the
        // system discards the opening drawable. Only rebase the phrase clock.
        if let phrase = viewerMotion as? PhraseFlight, let period = displayPeriod,
           supplied.transform.viewSize.width * supplied.transform.viewSize.height >= 6144 * 3456 {
            if primedPhrase !== phrase {
                primedPhrase = phrase
                phraseWarmup = 4
                phraseEpoch = nil
            }
            if phraseWarmup > 0, phrase.presentation.latest == nil {
                phraseWarmup -= 1
                motionTime = phrase.start
            } else {
                let origin = phraseEpoch ?? motionTime - period
                phraseEpoch = origin
                motionTime = phrase.start + (motionTime-origin)
            }
        }
        let motionSample = viewerMotion?.sample(at: motionTime)
        let snapshot: Snapshot
        if let motionSample {
            var sampled = supplied
            sampled.transform = motionSample.transform
            if let montage = viewerMotion as? MontageFlight {
                sampled.pages.montage = montage.frame(at: motionTime)
            } else if let phrase = viewerMotion as? PhraseFlight {
                sampled.pages = phrase.pages(supplied.pages,at:motionTime)
                if motionSample.finished {
                    state.withLock { s in
                        if s.viewerMotion === phrase { s.viewerMotion = nil }
                    }
                }
            }
            snapshot = sampled
        } else { snapshot = supplied }
        if snapshot.browser62 && (snapshot.opening == nil || !allowTransition) {return}
        previousGrid64=nil
        let viewSize = snapshot.transform.viewSize
        guard viewSize.width >= 1, viewSize.height >= 1 else {
            drawnGeneration = snapshot.generation   // no view yet (before the first layout): nothing to draw
            drawnColorRunning = false
            drawnPhotoTransitionRunning = false
            drawnMotionRunning = false
            photoTransitions = nil
            return
        }
        // Before anything else: a retag defers this callback (see `retagIfNeeded`).
        // One tag per layer: a pair in two spaces is shown in the one `PairColorSpace` picks, the other page converted.
        let flight=snapshot.opening?.trace
        let seq=flight?.mark("callback",-1,timing?.callback ?? CACurrentMediaTime()) ?? -1
        flight?.mark("drawable",seq,timing?.drawable ?? CACurrentMediaTime())
        let pair = pairColorSpace(snapshot.pages)
        let progress62 = snapshot.opening?.fraction(photoTime>0 ? photoTime:CACurrentMediaTime()) ?? 1
        let mix62 = snapshot.opening?.background62 != nil && progress62 < 0.82
        let outputSpace = snapshot.opening != nil && (mix62 || snapshot.photoOwner != snapshot.opening?.owner || snapshot.pages.first.image?.finestResidentLevel == nil)
            ? Self.gridSpace61 : (pair.layer ?? snapshot.pages.leadImage?.colorSpace ?? snapshot.expected ?? Self.noImageColorSpace)
        guard retagIfNeeded(for: outputSpace) else {
            flight?.mark("retag",seq)
            photoTransitions?.retag(for: snapshot.transition, space: outputSpace)
            return
        }
        let target = drawable.texture
        guard target.width == Int(viewSize.width), target.height == Int(viewSize.height) else {
            flight?.mark("resize",seq)
            // A resize is in flight: this drawable predates the new drawableSize. Stay dirty; the next
            // callback gets a drawable of the right size.
            photoTransitions?.discard()
            DebugLog.log("skip: drawable \(target.width)x\(target.height) != view \(viewSize)")
            return
        }
        let intent = allowTransition ? snapshot.transition : nil
        let output = allowTransition ? transitionOutput(snapshot, space: outputSpace, target: target) : nil
        if let intent, let output, snapshot.opening == nil, snapshot.transitionRetries == 0,
           snapshot.photoOwner == intent.to, intent.style == snapshot.transitionStyle,
           photoTransitions?.deferForPresentation(intent, output: output) == true {
            drawnPhotoTransitionRunning = true
            DebugLog.log("photo transition waiting for outgoing presentation")
            return
        }
        flight?.mark("queue",seq)
        guard let renderer, let commands = context.queue.makeCommandBuffer() else {
            if let intent = snapshot.transition {
                photoTransitions?.discard()
                drawnPhotoTransitionRunning = false
                photoTransitionOutcome(.failed, generation: intent.generation, terminal: false,
                                       retries: snapshot.transitionRetries)
            }
            return
        }
        commands.label = "frame \(snapshot.generation)"
        context.frames.track(commands)   // uploads yield to it
        renderer.background = snapshot.background
        renderer.resample = snapshot.resample
        renderer.transparency = snapshot.transparency
        renderer.backingScale = snapshot.backingScale
        let drawTime = CACurrentMediaTime()
        // Held: tagged for the image above all the same, so no retag on reveal; only the background is drawn.
        let shown = snapshot.held ? nil : snapshot.pages.leadImage
        if output != nil, photoTransitions == nil { photoTransitions = PhotoTransitionRenderer(device: context.device) }
        if output == nil { photoTransitions = nil }
        let clock = photoTime.isFinite && photoTime > 0 ? photoTime : drawTime
        if let opening=snapshot.opening,allowTransition {
            let p=progress62
            let reverse=opening.reverse62 != nil
            if reverse { flight?.mark("reverse",seq) }
            let final=reverse ? p<=0 : p>=1
            // Keep the same projected rectangle as the thumbnail becomes the
            // viewer image. The surroundings have their own independent fade.
            let fade = min(1, p / 0.82)
            var composed=false
            if mix62,let grid=opening.background62 {
                composed=grid.prepared.encode(into:commands,target:target,viewport:grid.viewport,
                    fade:fade*fade*(3-2*fade),lifted:p==0 ? nil:opening.tile.texture, background: snapshot.background, offset: grid.translation, time: clock, contentOpacity:grid.contentOpacity, decorations:grid.decorations)
            }
            flight?.mark("target",seq,clock,Int(p*10000))
            let current=snapshot.photoOwner==opening.owner && snapshot.pages.second==nil && snapshot.pages.first.image != nil
            let hasGeometry=current && snapshot.transform.imageSize.width>0 && snapshot.transform.imageSize.height>0
            let targetTransform=hasGeometry ? snapshot.transform : ViewTransform(
                imageSize:CGSize(width:opening.tile.texture.width,height:opening.tile.texture.height),
                viewSize:viewSize,fitUpscale:true)
            let (projected,frame,clip)=opening.geometry(targetTransform,p)
            var live=false
            let level=hasGeometry ? snapshot.pages.first.image?.finestResidentLevel : nil
            flight?.mark("encode",seq,CACurrentMediaTime(),level ?? -1)
            var conversion = pair.first
            var compatible = true
            if mix62, let space = snapshot.pages.first.image?.colorSpace, space != Self.gridSpace61 {
                if openingSpace?.source != space {
                    openingSpace = (space, PairColorSpace.matrix(from: space, to: Self.gridSpace61))
                }
                conversion = openingSpace?.matrix
                compatible = conversion != nil
            }
            let sharpness = min(1, max(0, (p - 0.08) / 0.46))
            if sharpness > 0, compatible, !snapshot.held, hasGeometry, !clip.isEmpty, level != nil {
                let picture = drawPage(snapshot.pages.first, first: !composed, conversion: conversion,
                    shared: final ? targetTransform : projected, bypassColour: snapshot.bypassColour,
                    at: drawTime, into: commands, target: target, openingCrop: final ? nil : clip)
                live = picture.painted
                flight?.mark(picture.detail ? "detail":"page",seq,CACurrentMediaTime(),renderer.encodedLevel ?? -1)
            }
            let thumbnail = live ? 1 - sharpness * sharpness * (3 - 2 * sharpness) : 1
            if thumbnail > 0, !(composed && p == 0),
               !opening.tile.encode(frame, crop: clip, target: target, commands: commands,
                                    preserve: composed || live, opacity: Float(thumbnail), background: snapshot.background) {
                commands.commit()
                if reverse {
                    DispatchQueue.main.async { opening.shown(true,0,false) }
                } else {
                    // A failed thumbnail encoding must not expose an empty viewer.
                    // Keep the last drawable and retry on the next image update.
                    drawnGeneration = snapshot.generation
                    drawnPhotoTransitionRunning = false
                    drawnColorRunning = false
                }
                return
            }
            if let flight {
                flight.mark("encoded",seq)
                commands.addCompletedHandler { cb in
                    if cb.gpuStartTime>0 {flight.mark("gpuStart",seq,cb.gpuStartTime)}
                    if cb.gpuEndTime>0 {flight.mark("gpuEnd",seq,cb.gpuEndTime)}
                }
            }
            // The first step can arrive on the same main-queue turn that releases
            // the grid. Its terminal live drawable is already the full photo.
            // Reuse the ordinary capture proof and never sample a tile or a fade.
            if final, !reverse, live, let output, let owner = snapshot.photoOwner {
                _ = photoTransitions?.record(owner: owner, output: output, generation: snapshot.generation,
                                             stable: !snapshot.pages.colorRunning(at: drawTime),
                                             target: target, commands: commands, drawable: drawable)
            }
            let completed=final && (live || reverse)
            let sharp=live
            drawable.addPresentedHandler { [weak self] d in
                let time=d.presentedTime
                flight?.mark("receipt",seq)
                if time <= 0 { flight?.mark("discarded",seq) }
                if time>0 {
                    opening.confirm62(p, at: time)
                    flight?.mark("present",seq,time)
                    DispatchQueue.main.async {
                        flight?.mark("main",seq)
                        opening.shown(completed,time,sharp)
                    }
                } else if completed {
                    // A dropped last drawable has no subsequent animation tick to wake us.
                    self?.changeIfNeeded { state in
                        !state.stopped && state.opening === opening && opening.retryTerminalPresentation()
                    }
                }
            }
            // Only a directly acquired drawable permits a presentation time.
            // The offset is relative to this display's period. See bench/zoom70.md.
            if let period = directPeriod, period > 0, period < 0.05 {
                commands.present(drawable, atTime: clock + period * 0.88)
            } else {
                commands.present(drawable)
            }
            flight?.mark("commit",seq)
            commands.commit()
            flight?.mark("sent",seq)
            drawnGeneration=snapshot.generation
            drawnPhotoTransitionRunning = !final
            drawnColorRunning=false
            return
        }
        let shouldAnimate = snapshot.transitionRetries == 0 && intent?.style == snapshot.transitionStyle
        var motion = photoTransitions?.frame(through: shouldAnimate ? intent : nil,
                                            owner: snapshot.photoOwner, output: output, at: clock, commands: commands)
        if motion != nil, !hasCurrentTransition(snapshot) {
            photoTransitions?.interrupt()
            motion = nil
        }
        let transform = motion?.transform(snapshot.transform) ?? snapshot.transform
        let pictures = motion?.frozenPictures ?? drawPages(snapshot, transform: transform, pair: pair, at: drawTime, fraction: motion?.fraction ?? 1,
                                                             into: commands, target: motion?.incoming ?? target)
        if let frame = motion, let intent {
            let clip = frame.transitionClip
            let expectedFirst = frame.fraction > 0 && photoPixelsVisible(snapshot.pages.first, pictureDrawn: true,
                                                                        transform: transform, within: clip,
                                                                        montage: snapshot.pages.montage, shift: frame.shift)
            let expectedSecond = frame.fraction > 0 && photoPixelsVisible(snapshot.pages.second, pictureDrawn: true,
                                                                         transform: transform, within: clip)
            let lostPictures = (expectedFirst && !pictures.first) || (expectedSecond && !pictures.second)
            let flowNeedsPixels = (frame.fraction > 0 || frame.prewarmFlow) && frame.fraction < 1 && frame.flow != nil
                && frame.frozenPictures == nil && !pictures.first && !pictures.second
            if lostPictures || flowNeedsPixels {
                retryWithoutComposite(commands, generation: intent.generation, retries: snapshot.transitionRetries)
                return
            }
            if !hasCurrentTransition(snapshot) || !frame.encode(target: target, commands: commands) {
                motion = nil
                if frame.shift != 0 || frame.incoming != nil {
                    retryWithoutComposite(commands, generation: intent.generation, retries: snapshot.transitionRetries)
                    return
                }
                photoTransitions?.interrupt()
            } else if pictures.first || pictures.second {
                frame.freeze(pictures: pictures, transform: transform)
                if let flow = frame.flow, frame.prewarmFlow, frame.fraction == 0, flow.result != nil,
                   flow.preparation.proof.outcome == nil || flow.preparation.proof.outcome == .skipped,
                   let duplicate = flow.preparation.registerFrame() {
                    let proof = flow.preparation.proof
                    _ = PhotoTransitionPresentation(commands:commands,drawable:drawable) { outcome in
                        proof.completed(outcome,duplicate:duplicate)
                    }
                }
                if let flow = frame.flow, frame.fraction > 0, intent.scrub == nil,
                   flow.presentation.outcome == nil || flow.presentation.outcome == .skipped {
                    let proof = flow.presentation
                    let duplicate = flow.submitted
                    flow.submitted = true
                    if duplicate { proof.submittedDuplicate() }
                    _ = PhotoTransitionPresentation(commands: commands, drawable: drawable) { outcome in
                        proof.completed(outcome, duplicate: duplicate)
                    }
                }
            }
        }
        let captured: Bool
        if motion == nil, intent?.scrub?.isHeld != true, let output, let owner = snapshot.photoOwner,
           photoPixelsVisible(snapshot.pages.first, pictureDrawn: pictures.first, transform: transform, within: nil,
                              montage: snapshot.pages.montage)
            || photoPixelsVisible(snapshot.pages.second, pictureDrawn: pictures.second, transform: transform, within: nil) {
            captured = photoTransitions?.record(owner: owner, output: output, generation: snapshot.generation,
                                                stable: snapshot.opening == nil && viewerMotion == nil && !snapshot.pages.colorRunning(at: drawTime),
                                                target: target, commands: commands, drawable: drawable) == true
        } else {
            captured = false
            if motion == nil { photoTransitions?.interrupt() }
        }
        if snapshot.transitionStyle != .instant {
            DebugLog.log("photo transition frame \(snapshot.generation) style \(snapshot.transitionStyle)"
                         + " output \(output != nil) captured \(captured) fraction \(String(describing: motion?.fraction))"
                         + " drawn \(pictures.first)/\(pictures.second)")
        }
        let encodedAt = timing.map { _ in CACurrentMediaTime() }
        let incoming = motion.map { $0.fraction > 0 && !$0.transitionClip.isEmpty } ?? true
        if shown != nil, incoming, let observe = snapshot.benchPresentation {
            let transform = snapshot.transform, input = viewerMotion == nil ? snapshot.inputTime : motionTime
            drawable.addPresentedHandler { presented in
                observe(transform, input, presented.presentedTime)
            }
        }
        if let viewerMotion, let motionSample, (pictures.first || pictures.second), motion == nil, !snapshot.held {
            drawable.addPresentedHandler { [presentation = viewerMotion.presentation] presented in
                presentation.record(motionSample, at: presented.presentedTime)
            }
        }
        let painted: Bool
        if let intent = intent, !snapshot.held {
            let clip = motion?.transitionClip
            let first = incoming && photoPixelsVisible(snapshot.pages.first, pictureDrawn: pictures.first,
                                                        transform: transform, within: clip, montage: snapshot.pages.montage,
                                                        shift: motion?.shift ?? 0)
            let second = incoming && photoPixelsVisible(snapshot.pages.second, pictureDrawn: pictures.second,
                                                         transform: transform, within: clip)
            let firstReceipt = first ? snapshot.pages.first.viewReceipt : nil
            let secondReceipt = second ? snapshot.pages.second?.viewReceipt : nil
            painted = first || second
            let terminal = motion == nil && intent.scrub?.isHeld != true
            let retries = snapshot.transitionRetries
            let generation = intent.generation
            _ = PhotoTransitionPresentation(commands: commands, drawable: drawable) { [weak self] outcome in
                if case .presented(let at) = outcome {
                    guard painted else {
                        // Presentation of backdrop alone neither confirms a visit nor releases a successful
                        // completion to the next owner. The ordinary draw has a bounded chance to show pixels.
                        self?.photoTransitionOutcome(.skipped, generation: generation, terminal: terminal, retries: retries)
                        return
                    }
                    let date = Date(timeIntervalSinceNow: at - CACurrentMediaTime())
                    firstReceipt?.presented(at: date)
                    secondReceipt?.presented(at: date)
                }
                self?.photoTransitionOutcome(outcome, generation: generation, terminal: terminal, retries: retries)
            }
        } else {
            painted = shown != nil
            if !snapshot.held {
                func observe(_ page: RenderPage, pictureDrawn: Bool, montage: MontageFrame? = nil) {
                    guard pictureDrawn, page.image != nil, let receipt = page.viewReceipt, receipt.isPending else { return }
                    let visible = photoPixelsVisible(page, pictureDrawn: pictureDrawn, transform: snapshot.transform,
                                                     within: nil, montage: montage)
                    guard visible else { return }
                    drawable.addPresentedHandler { presented in
                        guard presented.presentedTime > 0 else { return }
                        receipt.presented(at: Date(timeIntervalSinceNow: presented.presentedTime - CACurrentMediaTime()))
                    }
                }
                observe(snapshot.pages.first, pictureDrawn: pictures.first, montage: snapshot.pages.montage)
                if let second = snapshot.pages.second { observe(second, pictureDrawn: pictures.second) }
            }
        }
        if let observe = snapshot.photoBench {
            let frame = PhotoBenchFrame(owner: snapshot.photoOwner, encodedAt: drawTime, size: viewSize, captured: captured,
                fraction: motion?.fraction, shift: motion?.shift ?? 0, visible: painted,
                sharp: painted && pictures.detail, montagePanels: snapshot.pages.montage?.panels.count ?? 0,
                stationaryLeadIn: (viewerMotion as? PhraseFlight)?.start == motionTime)
            _ = PhotoTransitionPresentation(commands: commands, drawable: drawable) { observe(frame, $0) }
        }
        if allowTransition, motion == nil, transform == snapshot.transform,
           let presentation = snapshot.requestedPhotoPresentation, !presentation.finished, !presentation.inFlight,
           (!presentation.request.zoomDetail || pictures.detail),
           !snapshot.held, let owner = snapshot.photoOwner, let image = snapshot.pages.leadImage,
           (snapshot.pages.second == nil || presentation.request.zoomFrame != nil),
           (photoPixelsVisible(snapshot.pages.first, pictureDrawn: pictures.first, transform: transform, within: nil,
                              montage: snapshot.pages.montage)
            || snapshot.pages.second.map { photoPixelsVisible($0, pictureDrawn: pictures.second,
                                                               transform: transform, within: nil) } == true) {
            let frame = PhotoPresentationFrame(registration: presentation.registration, owner: owner,
                image: ObjectIdentifier(image), transform: transform, epoch: snapshot.transitionEpoch)
            observePhotoPresentation(presentation.request, frame: frame, commands: commands, drawable: drawable)
        }
        if DebugLog.isEnabled {
            // The first frame at the level the zoom wants after an activation (`watchSharp`).
            let generation = snapshot.generation
            let sharp = painted && Self.isSharp(snapshot.pages, snapshot.transform)
            // The watch as it is now, under the same lock: one set since this snapshot was taken is not missed.
            let watch = state.withLock { s in
                s.sharpGeneration = sharp ? generation : nil
                return sharp ? s.sharpWatch : nil
            }
            if let watch {
                drawable.addPresentedHandler { [state] presented in
                    let at = presented.presentedTime
                    guard at > 0 else { return }   // not shown: a later frame reports
                    let first = state.withLock { s -> Bool in
                        guard s.sharpWatch?.since == watch.since else { return false }
                        s.sharpWatch = nil
                        return true
                    }
                    if first { DebugLog.log(String(format: "sharp \(watch.session) +%.0f ms", (at - watch.since) * 1000)) }
                }
            }
        }
        if DebugLog.isEnabled {
            let generation = snapshot.generation
            commands.addCompletedHandler { cb in
                DebugLog.log(String(format: "gpu done gen \(generation) %.2f ms", (cb.gpuEndTime - cb.gpuStartTime) * 1000))
                if timing != nil {
                    DebugLog.log("pan-trace gpu gen=\(generation) encode_start=\(drawTime) start=\(cb.gpuStartTime) end=\(cb.gpuEndTime)")
                }
            }
        }
        if DebugLog.isEnabled {
            // Input→present (spec §6.1): from the newest `update` in this snapshot to the drawable on glass.
            let generation = snapshot.generation, input = snapshot.inputTime
            drawable.addPresentedHandler { presented in
                let at = presented.presentedTime
                DebugLog.log(at > 0 ? String(format: "latency gen \(generation): input→present %.2f ms present %.4f", (at - input) * 1000, at)
                                    : "latency gen \(generation): not presented")
                if timing != nil {
                    DebugLog.log("pan-trace presented gen=\(generation) encode_start=\(drawTime) at=\(at)")
                }
            }
        }
        if measured.withLock({ $0.enabled }) {
            let period = framePeriod.period, input = snapshot.inputTime
            // The GPU time goes through a box filled by the completed handler, which Metal hands the buffer: the presented
            // handler must not hold `commands` (buffer → drawable → handler → buffer, a cycle broken on another thread
            // while Metal completes the buffer). A frame on glass before its completion is seen has 0, as before.
            let gpuTime = OSAllocatedUnfairLock(initialState: 0.0)
            commands.addCompletedHandler { cb in
                let ms = (cb.gpuEndTime - cb.gpuStartTime) * 1000
                gpuTime.withLock { $0 = ms }
            }
            drawable.addPresentedHandler { [measured] presented in
                let at = presented.presentedTime
                guard at > 0 else { return }   // not shown
                let gpuMs = gpuTime.withLock { $0 }
                measured.withLock { m in
                    guard m.enabled else { return }
                    let previous = m.lastPresented
                    let gap = previous > 0 ? at - previous : 0
                    m.lastPresented = at   // also for a frame without GPU times, so the next interval is one frame
                    guard gpuMs > 0 else { return }
                    // Its update arrived before the previous frame was on glass: it waited across the whole gap, so a
                    // long gap is a stall rather than the link idling (FrameStats.activeGap).
                    m.stats.record(gpuMs: gpuMs, interval: max(gap, 0), period: period, pending: previous > 0 && input < previous)
                }
            }
        }
        // Always committed after encode: the renderer's instance ring is released by completion handlers.
        // Browser ownership can change while a viewer command buffer is encoded.
        // Retire those commands without publishing a late photo over the browser.
        guard !state.withLock({ $0.browser62 || $0.grid61 != nil }) else {
            commands.commit()
            return
        }
        commands.present(drawable)
        commands.commit()
        if let timing, let encodedAt {
            DebugLog.log("pan-trace submitted gen=\(snapshot.generation) update=\(snapshot.inputTime) callback=\(timing.callback)"
                         + " drawable=\(timing.drawable) encode_start=\(drawTime) encode_end=\(encodedAt) commit_end=\(CACurrentMediaTime())"
                         + " sharp=\(Self.isSharp(snapshot.pages, snapshot.transform))")
        }
        drawnGeneration = snapshot.generation
        drawnColorRunning = !snapshot.bypassColour && snapshot.pages.colorRunning(at: drawTime)
        drawnPhotoTransitionRunning = motion?.advancing == true
        drawnMotionRunning = motionSample.map { !$0.finished } ?? false
        let t = snapshot.transform
        DebugLog.log("frame \(snapshot.generation): \(target.width)x\(target.height) scale \(t.scale) mode \(t.mode) "
                     + String(format: "center %.4f,%.4f", t.center.x, t.center.y)
                     + " image \(Int(t.imageSize.width))x\(Int(t.imageSize.height))" + (snapshot.held ? " held" : ""))
    }

    private func transitionOutput(_ snapshot: Snapshot, space: CGColorSpace,
                                  target: MTLTexture) -> PhotoTransitionRenderer.Output? {
        guard snapshot.transitionStyle != .instant, snapshot.photoOwner != nil, !snapshot.held,
              PhotoTransitionRenderer.canCapture(target) else { return nil }
        var output = PhotoTransitionRenderer.Output(epoch: snapshot.transitionEpoch,
            width: target.width, height: target.height, space: space)
        if space.name != CGColorSpace.sRGB, space.name != CGColorSpace.displayP3 {
            guard let image = snapshot.pages.leadImage, image.colorSpace == space, let curve = image.curve else { return nil }
            if case .table = curve {
                guard let transfer = image.photoTransfer else { return nil }
                output.transfer = transfer
            }
        }
        return output
    }

    private func hasCurrentTransition(_ snapshot: Snapshot) -> Bool {
        state.withLock { s in
            !s.stopped && s.transitionEpoch == snapshot.transitionEpoch && s.transitionRetries == 0
                && s.transition?.generation == snapshot.transition?.generation
        }
    }

    private func observePhotoPresentation(_ request: PhotoPresentationRequest, frame: PhotoPresentationFrame,
                                          commands: MTLCommandBuffer, drawable: CAMetalDrawable) {
        let transform = frame.transform
        if request.requiresFit {
            guard transform.mode == .fit, transform.center == CGPoint(x: 0.5, y: 0.5),
                  transform.offset == .zero, transform.stretch == nil else { return }
        }
        let observing = state.withLock { s in
            guard !s.stopped, !s.held, var pending = s.requestedPhotoPresentation,
                  pending.registration == frame.registration, pending.request === request, frame.matches(s),
                  !pending.inFlight, !pending.finished else { return false }
            pending.inFlight = true
            pending.attempts += 1
            s.requestedPhotoPresentation = pending
            return true
        }
        guard observing else { return }
        _ = PhotoTransitionPresentation(commands: commands, drawable: drawable) { [weak self] outcome in
            self?.finishPhotoPresentation(request, frame: frame, outcome: outcome)
        }
    }

    private func finishPhotoPresentation(_ request: PhotoPresentationRequest, frame: PhotoPresentationFrame,
                                         outcome: PhotoTransitionPresentation.Outcome) {
        let time: CFTimeInterval?
        if case .presented(let at) = outcome { time = at } else { time = nil }
        var notify = false
        changeIfNeeded { s in
            guard var pending = s.requestedPhotoPresentation, pending.registration == frame.registration,
                  pending.request === request, pending.inFlight else { return false }
            pending.inFlight = false
            pending.finished = time != nil || !frame.matches(s) || pending.attempts > PhotoTransitionRenderer.presentationRetryLimit
            s.requestedPhotoPresentation = pending
            notify = pending.finished
            return !pending.finished && !s.held
        }
        if notify {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let eligibility = state.withLock { s in
                    (current: !s.stopped && !s.held && s.requestedPhotoPresentation?.registration == frame.registration
                        && s.requestedPhotoPresentation?.request === request, geometry: frame.matches(s))
                }
                // A resize between submission and presentation can invalidate even
                // a successful drawable. Re-arm only this visit, within the same retry budget.
                if request.zoomFrame != nil && eligibility.current && !eligibility.geometry {
                    changeIfNeeded { s in
                        guard !s.held, s.photoOwner == frame.owner, var pending = s.requestedPhotoPresentation,
                              pending.registration == frame.registration, pending.request === request,
                              pending.finished, pending.attempts <= PhotoTransitionRenderer.presentationRetryLimit
                        else { return false }
                        pending.finished = false
                        s.requestedPhotoPresentation = pending
                        return true
                    }
                    return
                }
                if eligibility.current {
                    if eligibility.geometry, let time, let zoom = request.zoomFrame { zoom(frame.transform, time) }
                    else { request.resolved(eligibility.geometry ? time : nil) }
                }
            }
        }
    }

    private func retryWithoutComposite(_ commands: MTLCommandBuffer, generation: UInt64, retries: Int) {
        photoTransitions?.interrupt()
        drawnPhotoTransitionRunning = false
        // Finish already encoded work to release the tile ring slots, without presenting this incomplete frame.
        commands.commit()
        photoTransitionOutcome(.failed, generation: generation, terminal: false, retries: retries)
    }

    private func photoTransitionOutcome(_ outcome: PhotoTransitionPresentation.Outcome, generation: UInt64,
                                        terminal: Bool, retries: Int) {
        guard terminal || outcome == .failed else { return }
        var finished: Bool?
        changeIfNeeded { s in
            guard s.transition?.generation == generation else { return false }
            if s.transition?.scrub?.isHeld == true {
                // Failed work can fall back while the pointer still owns the transition. Keep the
                // intent live so the user can continue or cancel, and avoid a retry loop at zero.
                if outcome == .failed, retries == 0, s.transitionRetries == 0 {
                    s.transitionRetries = 1
                    s.transitionEpoch &+= 1
                    return true
                }
                return false
            }
            switch outcome {
            case .presented:
                finished = true
            case .skipped, .failed:
                guard s.transitionRetries == retries else { return false }
                let retryLimit = outcome == .skipped ? PhotoTransitionRenderer.presentationRetryLimit : 1
                if retries < retryLimit {
                    s.transitionRetries += 1
                    if retries == 0 { s.transitionEpoch &+= 1 }
                    return true
                }
                finished = false
            }
            s.transition = nil
            return false
        }
        if let finished {
            DispatchQueue.main.async { [weak self] in self?.onPhotoTransitionResolved?(generation, finished) }
        }
    }

    /// A visible sliver of the incoming drawable can be all backdrop. Only its actual photo pixels count.
    private func photoPixelsVisible(_ page: RenderPage?, pictureDrawn: Bool, transform: ViewTransform,
                                    within clip: CGRect?, montage: MontageFrame? = nil, shift: Int = 0) -> Bool {
        guard pictureDrawn, let page, page.image != nil else { return false }
        if let montage, !montage.panels.isEmpty {
            let screen = CGRect(origin: .zero, size: transform.viewSize)
            let visible = clip.map { screen.intersection($0) } ?? screen
            return montage.panels.contains { tile in
                var rect = tile.rect
                if montage.panels.count == 1 {
                    let crop = tile.source
                    guard crop.width > 0, crop.height > 0 else { return false }
                    var imageRect = CGRect(x: rect.minX - crop.minX * rect.width / crop.width,
                                           y: rect.minY - crop.minY * rect.height / crop.height,
                                           width: rect.width / crop.width, height: rect.height / crop.height)
                    imageRect = imageRect.intersection(rect)
                    rect = imageRect
                }
                return rect.offsetBy(dx: CGFloat(shift), dy: 0).intersects(visible)
            }
        }
        let viewport = PagePlacement(rect: page.rect, pageSize: page.rect.size, shared: transform).viewport
        return !(clip.map { viewport.intersection($0) } ?? viewport).isEmpty
    }

    /// The pages into `target`, each through its own colour cube: the first clears it to the background; a page of a
    /// spread is cut to its viewport (`PagePlacement`), and one after the first draws only there, the target loaded, so a
    /// page off screen or without an image leaves its part to the background (the first page off screen only clears).
    /// A single page draws as it always has. No pages, or held: just the background.
    private func drawPages(_ snapshot: Snapshot, transform: ViewTransform, pair: PairColorSpace,
                           at now: Double, fraction: Double, into commands: MTLCommandBuffer,
                           target: MTLTexture) -> (first: Bool, second: Bool, detail: Bool) {
        guard let renderer else { return (false, false, false) }
        guard !snapshot.held else {
            renderer.color = nil
            renderer.conversion = nil
            renderer.encode(image: nil, transform: transform, into: commands, target: target)
            return (false, false, false)
        }
        if snapshot.opening == nil, snapshot.pages.second == nil,
           let montage = snapshot.pages.montage, let image = snapshot.pages.first.displayedImage {
            let page = snapshot.pages.first
            renderer.color = snapshot.bypassColour ? nil : colorFrame(page.color, at: now)
            renderer.conversion = pair.first
            // The slide transition translates the incoming photo in drawable coordinates.
            let original = snapshot.transform.viewPoint(forImage: .zero)
            let moved = transform.viewPoint(forImage: .zero)
            let tiles = moved == original ? montage.presentation(fraction) : montage.panels.map {
                MontageTile(rect: $0.rect.offsetBy(dx: moved.x - original.x, dy: moved.y - original.y),
                            source: $0.source)
            }
            if let levels = renderer.encodeMontage(image: image, orientation: page.orientation, panels: tiles,
                                                   softness: montage.softness, curved: montage.curved, canvas: montage.canvas,
                                                   panelImages: snapshot.pages.montageImages,
                                                   panelOrientations: snapshot.pages.montageOrientations,
                                                   panelColors: snapshot.bypassColour ? nil : snapshot.pages.montageColors?.map { colorFrame($0,at:now) },
                                                   mirrorContextMargins: montage.mirrorContextMargins,
                                                   sharpReflections: montage.sharpReflections, fold: montage.fold, foldOpacity: montage.foldOpacity, layout: montage.layoutMask,
                                                   into: commands, target: target) {
                let detail = levels.enumerated().allSatisfy { index, level in
                    let source = snapshot.pages.montageImages?[index] ?? image
                    return level.transform.hasPhotoDetail(finest: level.level, levels: source.grid.levelCount,
                                                orientedThumbnail: page.orientedThumbnail)
                }
                return (true, false, detail)
            }
        }
        let first = drawPage(snapshot.pages.first, first: true, conversion: pair.first, shared: transform,
                             bypassColour: snapshot.bypassColour, at: now, into: commands, target: target)
        let second = snapshot.pages.second.map {
            drawPage($0, first: false, conversion: pair.second, shared: transform,
                     bypassColour: snapshot.bypassColour, at: now, into: commands, target: target)
        }
        return (first.painted, second?.painted ?? false, first.detail && (second?.detail ?? true))
    }

    /// One page of `drawPages`.
    private func drawPage(_ page: RenderPage, first: Bool, conversion: simd_float3x3?, shared: ViewTransform,
                          bypassColour: Bool, at now: Double, into commands: MTLCommandBuffer, target: MTLTexture, openingCrop: CGRect? = nil) -> (painted: Bool, detail: Bool) {
        guard let renderer else { return (false, false) }
        var transform = shared, viewport: CGRect?
        let neural = page.prefersNeuralUpscale
        let enhanced = neural || page.showsUpscaleAtFit ? page.upscaleImage : nil
        let image = enhanced ?? page.image
        let orientation = page.orientation
        if let enhanced {
            let size = orientation.orientedSize(enhanced.grid.imageSize)
            let place = PagePlacement(rect: page.rect, pageSize: CGSize(width: size.width, height: size.height),
                                      shared: transform)
            transform = place.transform
            viewport = place.viewport
            if !first, place.viewport.isEmpty { return (false, false) }
        } else if let image, let place = Self.placement(page, image, transform) {
            transform = place.transform
            viewport = place.viewport
            if !first, place.viewport.isEmpty { return (false, false) }
        } else if !first, image == nil {
            return (false, false)
        }
        let saved = renderer.resample
        if let enhanced, let original = page.image {
            renderer.grainSourceScale = Double(enhanced.grid.imageSize.width) / Double(original.grid.imageSize.width)
        }
        if openingCrop != nil {
            // While moving, avoid compiling or dispatching a new resampling kernel
            // for each scale. The settled frame always uses the viewer settings.
            var moving = saved
            moving.upscale = .bilinear
            moving.upscaleHigh = .bilinear
            moving.downscale = .bilinear
            renderer.resample = moving
        } else if neural {
            var settings = saved
            settings.upscale = .metalfx
            settings.upscaleHigh = .metalfx
            settings.pixelArtPercent = 0
            renderer.resample = settings
        }
        defer {
            if neural || openingCrop != nil { renderer.resample = saved }
            renderer.grainSourceScale = 1
        }
        renderer.color = bypassColour ? nil : colorFrame(page.color, at: now)
        renderer.conversion = conversion
        renderer.encode(image: image, transform: transform, orientation: orientation, into: commands,
                        target: target, viewport: openingCrop ?? viewport, clears: first)
        guard renderer.drawnMode != nil, let image else { return (false, false) }
        let sharp = transform.hasPhotoDetail(finest: renderer.encodedLevel, levels: image.grid.levelCount,
                                             orientedThumbnail: enhanced == nil ? page.orientedThumbnail : nil)
        return (true, sharp)
    }

    /// The pair's colour space (`PairColorSpace`), kept while the two pages' spaces are the same objects: worked out
    /// (a few colour conversions) only when a page of another space comes. Render thread only.
    private func pairColorSpace(_ pages: RenderPages) -> PairColorSpace {
        guard let a = pages.first.image?.colorSpace, let b = pages.second?.image?.colorSpace else { return .none }
        if let cached = pairSpaces, cached.first === a, cached.second === b { return cached.pair }
        let pair = PairColorSpace(first: a, second: b)
        pairSpaces = (a, b, pair)
        return pair
    }

    /// The cube of one frame at `now`: nil when the photo is shown uncorrected (no cube and no fade out running), the
    /// pipelines of before M3c. A fade to no cube goes to `ColorLUT.identity`; one from no cube starts at the identity
    /// (`from` nil, `ColorFrame`). Past its end a fade is a plain `mix` 1 frame, so `from` is dropped.
    private func colorFrame(_ shown: ShownColor<ColorLUT>?, at now: Double) -> ColorFrame? {
        guard let shown else { return nil }
        let running = shown.isRunning(at: now)
        guard shown.cube != nil || running else { return nil }
        return ColorFrame(lut: shown.cube ?? ColorLUT.identity(context: context), from: running ? shown.from : nil,
                          mix: Float(shown.mix(at: now)))
    }

    /// Pixels are stored in the image's own colour space (spec §4.3), so the layer is tagged with it;
    /// with no image, with the coming photo's (`expectColorSpace`), else Display P3. Returns whether the layer already carried the
    /// tag, i.e. whether this callback's drawable may be drawn into (`TagGate` says why it may not
    /// otherwise: drawables keep the colour space they were vended with). When it returns false the
    /// snapshot stays undrawn (`drawnGeneration` is untouched), so the next callback counts it as a change
    /// again: the idle policy does not pause and that callback's drawable is vended after the retag.
    private func retagIfNeeded(for space: CGColorSpace) -> Bool {
        guard tagGate.decide(required: space) == .retagAndDefer else { return true }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.colorspace = space
        CATransaction.commit()
        DebugLog.log("colour space: \(space.name.map { $0 as String } ?? "unnamed ICC")")
        DebugLog.log("colour space changed → redraw next frame")
        return false
    }
}
