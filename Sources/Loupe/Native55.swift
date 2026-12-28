import AppKit
import LoupeCore
import MetalKit
import LoupeRender
import HomeScreenModel
import GridMetal
import os

// A window owns one active folder viewport and the transition into its tiled Viewer.
// Only the bound page can release or update the surface.
@MainActor final class WindowScene55 {
    let transit = ZoomTransit()
    private weak var owner: NativeFolderPresentation?
    private var surface: Native55?
    func grid(for page:NativeFolderPresentation) -> Native55? { owner === page ? surface:nil }
    func detach(_ page:NativeFolderPresentation) {
        guard owner === page else {return}
        surface?.off()
        surface=nil
        owner=nil
    }
    func present(_ page:NativeFolderPresentation,_ layout: FolderGridPresentation,_ parent: NSView)->Bool {
        if owner !== page {
            surface?.off()
            owner=page
            surface=Native55(page)
        }
        guard let surface, surface.configure(layout,parent) else {detach(page);return false}
        return true
    }
}

struct FolderGridPresentation: Equatable {
    let bounds: CGRect
    let preferences: FolderGridLayout.Preferences
    let generation: Int
    let count: Int
    let folders: Int
    let folded: Bool
    let referenceWidth: CGFloat
    let hoverMetadata: Bool
    let squareHover: SquareHoverMode
    let zen: Bool
}

private final class Canvas55: NSView {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    weak var grid: Native55?
    private var press: NSEvent?
    private var lastX: CGFloat?
    private var downX: CGFloat?
    private var dragged = false
    override func mouseDown(with e: NSEvent) {
        grid?.cancelAutonomousGridMotion()
        window?.makeFirstResponder(self)
        if grid?.overview == true || grid?.previewingChapter == true {
            downX = e.locationInWindow.x
            lastX = downX
            dragged = false
            return
        }
        grid?.pick(convert(e.locationInWindow,from:nil),e)
    }
    override func otherMouseDown(with e: NSEvent) {
        if e.buttonNumber == 2 { grid?.pick(convert(e.locationInWindow,from:nil),e) }
        else { super.otherMouseDown(with:e) }
    }
    override func mouseDragged(with e: NSEvent) {
        guard let x = lastX, let start = downX, let grid else { return }
        let next = e.locationInWindow.x
        guard dragged || abs(start - next) >= 4 else { return }
        if grid.overview { grid.moveOverview(x - next, ended: false, drag: true) }
        else { grid.chapterInput(x - next, ended: false, phased: true, fresh: !dragged) }
        lastX = next
        dragged = true
    }
    override func mouseUp(with e: NSEvent) {
        guard lastX != nil else { return }
        lastX = nil
        downX = nil
        if dragged {
            if grid?.overview == true { grid?.moveOverview(0, ended: true, drag: true) }
            else { grid?.chapterInput(0, ended: true) }
        }
        else if grid?.previewingChapter == true {
            grid?.clickChapter(at: e.locationInWindow)
        }
        else if grid?.overview == true { grid?.clickOverview(at: e.locationInWindow) }
    }
    override func rightMouseDown(with e: NSEvent) {
        grid?.cancelAutonomousGridMotion()
        grid?.interruptReturn()
        if grid?.canOverview == true {
            window?.makeFirstResponder(self)
            press = e
            grid?.beginOverview(at: e.locationInWindow)
        }
        else { grid?.pick(convert(e.locationInWindow,from:nil),e) }
    }
    override func rightMouseDragged(with e: NSEvent) {
        guard let press else { return }
        grid?.previewOverview(press.locationInWindow.y - e.locationInWindow.y)
    }
    override func rightMouseUp(with e: NSEvent) {
        guard let down = press else { return }
        press = nil
        let delta = down.locationInWindow.y - e.locationInWindow.y
        if grid?.finishOverview(delta) == false && abs(delta) < 4 {
            grid?.pick(convert(down.locationInWindow,from:nil),down)
        }
    }
    func clearPress() { press = nil; lastX = nil; downX = nil; dragged = false }
    override func keyDown(with e: NSEvent) {
        if grid?.key(e) != true { super.keyDown(with:e) }
    }
}

@MainActor final class Native55: NSView {
    override var isFlipped: Bool { true }
    private let scroller = ChapterScrollView()
    private let chapter = FolderChapter()
    private let carousel = FolderCarousel()
    var overviewNeighborCount: Int { carousel.neighborCount }
    var overviewSelection: URL? { carousel.selected }

    func stepOverview(_ sign: Int) { if overview { carousel.step(sign) } }
    var chapterPresentation: FolderGridPresentation? { presentation }

    func moveOverview(_ delta: CGFloat, ended: Bool, drag: Bool) {
        guard overview else { return }
        carousel.move(delta, width: bounds.width, ended: ended, drag: drag)
    }
    fileprivate func clickOverview(at point: CGPoint) {
        if carousel.click(convert(point, from: nil), size: bounds.size) { openOverviewSelection() }
    }
    private func openOverviewSelection() {
        if let target = carousel.selected, let page, let source = page.chapterSource {
            page.openChapter(target, from: source)
        } else { leaveOverview() }
    }
    private func startOverview() {
        if let page, let source = page.chapterSource { carousel.start(page, source: source) }
    }
    func gatedChapterDelta(_ delta: CGFloat, entering: Bool) -> CGFloat {
        chapter.gatedDelta(delta, entering: entering)
    }
    func settleChapter() { chapter.settle() }
    fileprivate func clickChapter(at point: CGPoint) { chapter.click(convert(point, from: nil)) }
    var chapterSamples: Int { chapter.sampleCount }

    private(set) var overview = false
    private var overviewDepth: CGFloat = 0
    private var settlingDepth: (from: CGFloat, to: CGFloat, start: Double)?
    private var pressedFolder: URL?
    private var inwardID: String?
    private var inwardAmount: CGFloat = 0
    var previewingChapter: Bool { chapter.active }
    var chapterReady: Bool { chapter.canConfirm }
    var chapterAtDivider: Bool { chapter.atDivider }

    @discardableResult func confirmChapter() -> Bool { chapter.confirm() }

    var canOverview: Bool {
        NeighborOverview.enabled && active && page?.chapterSource != nil
    }

    fileprivate func beginOverview(at point: CGPoint) {
        clearHover()
        inwardID = nil
        let local = convert(point, from: nil)
        pressedFolder = overview ? carousel.folder(at: local, size: bounds.size) : nil
        guard !overview, !chapter.active else { return }
        inwardID = shown.first(where: { $0.2.contains(local) })?.1
    }

    fileprivate func previewOverview(_ distance: CGFloat) {
        guard canOverview, !chapter.active else { return }
        settlingDepth = nil
        inwardAmount = !overview && inwardID != nil ? min(1, max(0, -distance / 105)) : 0
        if distance > 4 && !overview { startOverview() }
        if overview && distance < 0 && pressedFolder != page?.chapterSource {
            // Keep the side card in place until the gesture commits.
            overviewDepth = 1
        } else {
            overviewDepth = FolderCarousel.gestureDepth(distance, overview: overview)
        }
        invalidateFrame()
    }

    private func settleOverview(_ target: CGFloat) {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || abs(target - overviewDepth) < 0.01 {
            if target == 0 { carousel.reset() }
            overviewDepth = target
            settlingDepth = nil
        } else {
            settlingDepth = (overviewDepth, target, CACurrentMediaTime())
        }
        invalidateFrame()
    }

    fileprivate func finishOverview(_ distance: CGFloat) -> Bool {
        defer { inwardID = nil; inwardAmount = 0; pressedFolder = nil }
        guard canOverview else { leaveOverview(); return true }
        if chapter.active {
            if distance < -50 { confirmChapter() }
            else if distance > 50 { cancelChapter() }
            return true
        }
        if !overview, distance <= -62 {
            // The pointer may now be over a different card. Open only the
            // original hit, and only while it still belongs to this listing.
            if let id = inwardID, valid62(id), let n = shown.firstIndex(where: { $0.1 == id }) {
                activate(n, double: true)
            }
            settleOverview(0)
            return true
        }
        if overview && distance <= -70 {
            guard let target = pressedFolder, let page, let source = page.chapterSource else {
                settleOverview(1)
                return true
            }
            if target == source { leaveOverview() }
            else { page.openChapter(target, from: source) }
            return true
        }
        let wasOverview = overview
        if overview && distance >= 70 {
            leaveOverview()
            page?.up55()
            return true
        }
        overview = overview ? distance > -70 : distance >= 70
        if overview { startOverview() }
        settleOverview(overview ? 1 : 0)
        return wasOverview || overview
    }
    fileprivate func leaveOverview() {
        cancelChapter()
        overview = false
        settleOverview(0)
    }

    @discardableResult
    func chapterInput(_ delta: CGFloat, ended: Bool, phased: Bool = false, fresh: Bool = false) -> Bool {
        guard active, let page, gen == page.generation,
              overview || chapter.active || (delta > 0 ? topOffset + scroller.contentSize.height >= extent - 1 : topOffset <= 1),
              let source = page.chapterSource else { return false }
        return chapter.input(delta, ended: ended, phased: phased, page: page, source: source, height: bounds.height, fresh: fresh)
    }

    func cancelChapter() {
        let visible = chapter.active
        chapter.reset()
        guard visible else { return }
        revision &+= 1
        invalidateFrame()
    }

    private let doc = Canvas55()
    private let owner61=UUID()
    private(set) var confirmed62:GridFrame61?
    func valid62(_ id: String) -> Bool {
        guard let page, gen == page.generation, abs(shownTop-topOffset) < 1,
              let item = shown.first(where: { $0.1 == id }) else { return false }
        return page.currentCard(item.0, id)
    }
    private weak var viewer61:ViewerView?
    private(set) var lastPresentation61=0.0
    private var visibleObserver61:NSObjectProtocol?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if let visibleObserver61 {NotificationCenter.default.removeObserver(visibleObserver61)}
        visibleObserver61=nil
        guard let window else {detach61();return}
        NotificationCenter.default.addObserver(self, selector: #selector(clearHover),
            name: NSWindow.didResignKeyNotification, object: window)
        visibleObserver61=NotificationCenter.default.addObserver(
            forName:NSWindow.didChangeOcclusionStateNotification,object:window,queue:.main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                if self?.window?.occlusionState.contains(.visible) == false {
                    self?.cancelAutonomousGridMotion()
                    self?.clearHover()
                    self?.selectionCue = nil
                    self?.stop()
                } else { self?.invalidateFrame() }
            }
        }
    }
    private func detach61() {
        confirmed62=nil
        viewer61?.removeGrid61(owner61)
        viewer61=nil
        layer?.backgroundColor = NSColor(calibratedWhite: 0.085, alpha: 1).cgColor
    }
    private func pixelViewport(in viewer: ViewerView, scale: CGFloat) -> CGRect {
        let r = convert(bounds, to: viewer)
        return CGRect(x: round(r.minX * scale),
                      y: round((viewer.isFlipped ? r.minY : viewer.bounds.height - r.maxY) * scale),
                      width: round(bounds.width * scale), height: round(bounds.height * scale))
    }
    private func expose61() {
        guard layer?.backgroundColor != nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = nil
        CATransaction.commit()
    }
    private var motion:Motion56?
    private var motionTop:CGFloat = 0
    private var recent:[Cell55]=[]
    private var played=0
    func departure(_ oldURL:URL,_ newURL:URL)->Motion56? {
        let old=oldURL.quicklyStandardized, new=newURL.quicklyStandardized
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,active else {return nil}
        if new.deletingLastPathComponent().path==old.path,
           let r=shown.first(where:{$0.1==new.path || ($0.0<folders && ($0.1 as NSString).lastPathComponent==new.lastPathComponent)})?.2 {
            return Motion56(route:.descend(convert(r,to:nil)))
        }
        if old.deletingLastPathComponent().path==new.path {
            return Motion56(route:.ascend(old.path,recent.map{ cell in
                var c=cell;c.rect=convert(c.rect,to:nil);return c
            }))
        }
        if chapter.committing?.quicklyStandardized == new {
            return Motion56(route: .chapter(chapter.staged.mapValues { card in
                var c = card
                c.rect = convert(card.rect, to: nil)
                return c
            }))
        }
        if new.deletingLastPathComponent().path==old.deletingLastPathComponent().path {
            return Motion56(route:.sideways(old.lastPathComponent.localizedStandardCompare(new.lastPathComponent) == .orderedAscending ? 1:-1))
        }
        return nil
    }
    private func project(_ cells:inout [Cell55],_ ids:inout [(Int,String,CGRect)]) {
        guard var plan=motion else {return}
        if case .sideways = plan.route {
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                cancelAutonomousGridMotion()
                motion = nil
            } else if plan.start == nil && CACurrentMediaTime()-plan.since > 0.55 {
                motion = nil
            }
            return
        }
        if plan.start==nil {
            if CACurrentMediaTime()-plan.since>0.55 {motion=nil;return}
            plan.start=CACurrentMediaTime()
            played+=1
            motion=plan
        }
        let p=plan.progress
        guard p<1,!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {motion=nil;return}
        dirty=true
        plan.project(&cells, hits: &ids, width: bounds.width, progress: p) { convert($0, from: nil) }
    }
    private var previousSection:Bool?
    private var foldedTop:Double?
    private var statusPending=false
    private let heading=NSTextField(labelWithString:"")
    func jump() {scroll(previousSection==true ? 0:max(0,top+photoY-32));invalidateFrame()}

    private let atlas = Atlas55()
    var chapterPage: NativeFolderPresentation? { page }
    private weak var page: NativeFolderPresentation?
    private var display: CADisplayLink?
    private var revision = 0, attempts = 0
    private var working = false, dirty = false, paused = false
    private var visible: [Int] = []
    private var lastWindow: [Int] = []
    private var shown: [(Int,String,CGRect)] = []
    private var jpegFrames=0
    private var shownTop = 0.0
    private var gen = -1, total = 0, folders = 0, first = 0
    private var photoOverlay = false, folderOverlay = false
    private var tracking: NSTrackingArea?
    private var hoverDelay: Task<Void, Never>?
    private var hover = SquareHover() {
        didSet {
            if oldValue.id != hover.id || oldValue.mode != hover.mode {
                hoverDelay?.cancel()
                hoverDelay = nil
            }
        }
    }
    private var selectionCue: (id: String, start: Double)?

    private func cueSelection(_ id: String) {
        guard active, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              !chapter.active, !overview, motion == nil, path == nil else { return }
        selectionCue = (id, CACurrentMediaTime())
        invalidateFrame()
    }
    private var scrollEndedAfter = 0.0

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow,
            .mouseMoved, .mouseEnteredAndExited], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseExited(with event: NSEvent) { leaveCard() }

    private func leaveCard() {
        if page?.folderScrub != nil { page?.folderScrub = nil; invalidateFrame() }
        guard hover.id != nil else { return }
        hover.leave(at: CACurrentMediaTime())
        invalidateFrame()
    }

    @objc private func clearHover() {
        if page?.folderScrub != nil { page?.folderScrub = nil; invalidateFrame() }
        guard hover.id != nil || hover.departing != nil else { return }
        hover = SquareHover()
        invalidateFrame()
    }

    override func mouseMoved(with event: NSEvent) {
        guard active, window?.isKeyWindow == true, !overview, overviewDepth == 0, !chapter.active,
              path == nil, motion == nil, CACurrentMediaTime() >= scrollEndedAfter,
              NSEvent.pressedMouseButtons == 0 else { clearHover(); return }
        let point = convert(event.locationInWindow, from: nil)
        guard let (index, id, box) = shown.first(where: { $0.2.contains(point) }),
              valid62(id), box.width > 0, box.height > 0 else { leaveCard(); return }
        if index < folders, box.width >= 192, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fraction = min(1, max(0, (point.x - box.minX) / box.width))
            if page?.folderScrub?.id != id || abs((page?.folderScrub?.fraction ?? 0) - fraction) > 0.01 {
                page?.folderScrub = (id, fraction)
                invalidateFrame()
            }
        } else if page?.folderScrub != nil { page?.folderScrub = nil; invalidateFrame() }
        let crop = square && index >= folders && VideoCardScale(box.size).allowsSkim && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let mode = crop ? presentation?.squareHover ?? .expand : .off
        guard mode != .off || presentation?.hoverMetadata == true else {
            if index >= folders { leaveCard() } else if hover.id != nil { hover.leave(at: CACurrentMediaTime()); invalidateFrame() }
            return
        }
        guard hover.move(to: id, mode: mode, now: CACurrentMediaTime()) else { return }
        invalidateFrame()
        guard mode != .off else { return }
        hoverDelay = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let self, self.hover.id == id, self.active,
                  self.window?.isKeyWindow == true, self.valid62(id),
                  !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            self.hover.begin(at: CACurrentMediaTime())
            self.invalidateFrame()
        }
    }

    private var square = false, captions = true, metadata = false
    private var pad = 0.0, top = 0.0, photoY = 0.0, extent = 0.0
    private struct Layout {
        var cols = 1, w = 1.0, h = 1.0, row = 1.0
    }
    private struct DateGroup {
        let title: String
        let start, count: Int
        let y: Double
    }
    private var groups: [DateGroup] = []
    private var photos = Layout(), dirs = Layout()
    private var keyboardLayout: FolderGridLayout?
    private var presentation: FolderGridPresentation?
    var inputView67: NSView { doc }
    var focused: Bool { active && window?.firstResponder === doc }
    func focus() { if active { window?.makeFirstResponder(doc) } }
    func reveal(_ index: Int, offset: Double = 0) {
        guard active, index >= first, index < total else { return }
        scroll(rect(index).minY - offset)
        invalidateFrame()
    }
    func revealReturn(_ index: Int) {
        guard active, index >= first, index < total else { return }
        // A photo return owns its destination. A previous folder or layout
        // animation must not move the target after it has been positioned.
        cancelAutonomousGridMotion()
        if motion != nil { revision &+= 1 }
        motion = nil
        let box = rect(index)
        if box.minY < topOffset || box.maxY > topOffset + bounds.height {
            scroll(box.midY - bounds.height / 2)
        }
        invalidateFrame()
        // The asynchronous listing reset already coalesced layout. Start the
        // first demand here instead of spending a display period on a blank tick.
        if display != nil, !working, page?.labOwner?.zoomTransit.pendingReturn != nil { tick() }
    }
    func editorFrame(_ index: Int) -> CGRect? {
        guard active, index >= first, index < total else { return nil }
        var box = rect(index).offsetBy(dx: 0, dy: -topOffset)
        if !bounds.intersects(box) {
            reveal(index)
            box = rect(index).offsetBy(dx: 0, dy: -topOffset)
        }
        let width = min(bounds.width, max(160, box.width))
        return CGRect(x: min(box.minX, bounds.width-width), y: min(bounds.height-26, max(0, box.maxY)),
                      width: width, height: 26)
    }
    private var mounted=false
    private var active: Bool { mounted && !paused && !isHidden }
    private(set) var frames = 0, ready = 0, memory = 0, skipped = 0
    private var gpuMS = 0.0, peakLag = 0.0, missing = 0, expected = 0, drawn = 0
    private let receipts = OSAllocatedUnfairLock(initialState: [Double]())
    private var path: GridScrollMotion?
    private var pathDelivery: GridScrollDelivery?
    private var slideDelivery: GridSlideDelivery?
    private var pathBase: CGFloat?
    private var lastAcceptedScene: UUID?
    private var applyingMotionScroll = false
    var motionBenchReceipt: (@Sendable (Double, Double, Double) -> Void)?
    var autonomousScrollForBench: Bool { path != nil }
    var topOffset: Double { scroller.contentView.bounds.minY }
    private(set) var confirmedVisibleFolderCovers = (visible: 0, ready: 0)
    var hoveredCardForBench: String? { hover.id }
    func presentationTimes() -> [Double] { receipts.withLock { $0 } }
    var report: [String:Any] {
        let times = receipts.withLock { $0 }
        return ["transitions":played,"moving":motion != nil,"mode":"RenderLoop61","total":total,"first":visible.first ?? -1,"n":visible.count,"ready":ready,"top":topOffset,
                "frames":frames,"shown":times.count,"gpu":gpuMS,"bytes":memory,"lag":abs(shownTop-topOffset),"peakLag":peakLag,"jpegFrames":jpegFrames,"missing":missing,"expected":expected,"drawn":drawn,
                "skipped":skipped,"busy":working,"link":display != nil,"width":bounds.width,"height":bounds.height,
                "gaps":zip(times,times.dropFirst()).map { ($1-$0)*1000 }.suffix(180).map{$0}]
    }
    init(_ page: NativeFolderPresentation) {
        self.page = page
        super.init(frame:.zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(calibratedWhite:0.085,alpha:1).cgColor
        heading.font = .systemFont(ofSize:13,weight:.semibold)
        heading.textColor = .labelColor
        addSubview(heading)
        NotificationCenter.default.addObserver(self, selector: #selector(gridTextChanged),
            name: GridTextSize.changed, object: nil)
        chapter.grid = self
        carousel.grid = self
        scroller.grid = self
        scroller.drawsBackground = false
        scroller.hasVerticalScroller = true
        scroller.scrollerStyle = .overlay
        scroller.horizontalScrollElasticity = .none
        scroller.verticalScrollElasticity = .none
        doc.grid = self
        scroller.documentView = doc
        addSubview(scroller)
        scroller.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self,selector:#selector(changed),name:NSView.boundsDidChangeNotification,object:scroller.contentView)
    }
    required init?(coder: NSCoder) { fatalError() }
    // Only the latest parked window keeps a confirmed frame and its caption masks.
    private static weak var captionPark63: Native55?
    private(set) var frozen63=false
    func park63() {
        guard confirmed62 != nil, !isHidden, mounted, layer?.backgroundColor == nil else {
            pause(true)
            return
        }
        pause(false)
        frozen63=true
        // Keep a single warm parked surface across windows. The compositor may
        // discard a drawable on occlusion, so a rendered frame must survive too.
        if let previous = Self.captionPark63, previous !== self {
            // Resume marks the page running synchronously. Its configure pass is
            // queued, so frozen63 alone cannot distinguish resume from eviction.
            let ticket = previous.revision
            DispatchQueue.main.async { [weak previous] in
                guard let previous, previous.revision == ticket, previous.frozen63,
                      previous.page?.running != true, Self.captionPark63 !== previous else { return }
                previous.detach61()
                previous.atlas.clear()
            }
        }
        Self.captionPark63 = self
        atlas.clear(keepingCaptions: true)
        lastWindow=[]
    }
    private var holdDeadline: CFTimeInterval?
    func pause(_ release: Bool) {
        cancelAutonomousGridMotion()
        hover = SquareHover()
        selectionCue = nil
        doc.clearPress()
        scroller.resetInput()
        carousel.reset()
        overview = false
        overviewDepth = 0
        settlingDepth = nil
        inwardID = nil
        inwardAmount = 0
        chapter.reset()
        holdDeadline = nil
        motion=nil;recent=[]
        paused = true
        revision &+= 1
        stop()
        if release {
            if Self.captionPark63 === self { Self.captionPark63 = nil }
            frozen63=false; shown=[]; detach61(); isHidden = true; atlas.clear(); lastWindow=[]
        }
    }
    func expireHold() {
        // Reuse the existing disconnected-share deadline. No redraw until a thumbnail
        // arrives or the deadline fires. Stale pixels must never be selectable.
        shown = []
        let deadline = CACurrentMediaTime() + 0.18
        holdDeadline = deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            guard let self, holdDeadline == deadline else { return }
            holdDeadline = nil
            if paused {
                detach61()
                isHidden = true
                atlas.clear()
            } else {
                invalidateFrame()
            }
        }
    }
    func off() {
        pause(true)
        mounted=false; removeFromSuperview()
    }
    func configure(_ input: FolderGridPresentation, _ parent: NSView) -> Bool {
        guard let page, input.bounds.width > 1, input.bounds.height > 1 else { return false }
        if active && input == presentation && superview === parent { return true }
        cancelAutonomousGridMotion()
        if gen != input.generation || bounds.size != input.bounds.size {
            chapter.reset()
            doc.clearPress()
            scroller.resetInput()
            carousel.reset()
            lastPressedCard = nil
            overview = false
            overviewDepth = 0
            settlingDepth = nil
            inwardID = nil
            inwardAmount = 0
        }
        hover = SquareHover()
        selectionCue = nil
        let options = input.preferences
        let layout = FolderGridLayout(viewportSize: input.bounds.size, totalCount: input.count,
                                      folderCount: input.folders, folded: input.folded,
                                      preferences: options, referenceWidth: input.referenceWidth)
        let changed = page.nativePlaceChanged
        let reshaping = mounted && !paused && gen == input.generation &&
            (photos.w != layout.photos.width || photos.h != layout.photos.media ||
             dirs.w != layout.folders.width || dirs.h != layout.folders.media)
        keyboardLayout = layout
        presentation = input
        if frozen63 {
            if !changed, (page.generation == gen || page.retainedGridRevision),
               page.total55 == total, bounds == input.bounds, let frame = confirmed62,
               let viewer61, let window, let parentView = superview, parentView === parent,
               frame.viewport == pixelViewport(in: viewer61, scale: window.backingScaleFactor) {
                viewer61.grid61(frame)
                expireHold()
            } else {
                pause(true)
            }
        }
        if let pending=page.pending56 {
            motion=pending
            page.pending56=nil
        } else if reshaping && !shown.isEmpty && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            motion=Motion56(route:.layout(Dictionary(shown.map{($0.1,$0.2)},uniquingKeysWith:{a,_ in a})))
        }
        let pointer = window.map { convert($0.mouseLocationOutsideOfEventStream, from: nil) }
        let pinned = pointer.flatMap { p in shown.first(where: { $0.2.contains(p) }) }
        let oldTop = topOffset, oldFirst = visible.first
        page.folderScrub = nil
        let before = oldFirst.map { rect($0).minY-oldTop } ?? 0
        let initial = !mounted || changed
        paused=true
        if superview !== parent { parent.addSubview(self) }
        isHidden=false
        frame = input.bounds
        scroller.frame=bounds
        let oldFolded=first>0
        if changed { foldedTop=nil;shown=[] }
        gen=page.generation
        if Self.captionPark63 === self { Self.captionPark63 = nil }
        frozen63=false
        mounted=true
        photos = Layout(cols: layout.photos.columns, w: layout.photos.width, h: layout.photos.media, row: layout.photos.row)
        dirs = Layout(cols: layout.folders.columns, w: layout.folders.width, h: layout.folders.media, row: layout.folders.row)
        pad = layout.pad
        top = layout.top
        photoY = layout.photoY
        extent = max(bounds.height, layout.extent)
        total = input.count
        folders = input.folders
        first = input.folded ? folders : 0
        square = options.square
        photoOverlay = layout.photos.overlay
        folderOverlay = layout.folders.overlay
        captions = options.captionPlacement != .off
        metadata = options.metadata
        var y=oldTop
        if initial { y=0 }
        else if let oldFirst,oldFirst>=first,oldFirst<total { y=rect(oldFirst).minY-before }
        if !initial, oldFolded != (first>0), !changed {
            if first>0 {foldedTop=oldTop;y=0} else {y=foldedTop ?? 0;foldedTop=nil}
        }
        groups.removeAll(keepingCapacity: true)
        var start = 0, origin = top + photoY
        for group in page.dateGroups55 where group.count > 0 {
            groups.append(DateGroup(title: group.title, start: start, count: group.count, y: origin))
            start += group.count
            origin += Double((group.count + photos.cols - 1) / photos.cols) * photos.row + 32
        }
        if start != total { groups.removeAll() }
        if !groups.isEmpty { extent = max(bounds.height, origin - 32 + pad) }
        if reshaping, !initial, let pinned, pinned.0 >= first, pinned.0 < total, let pointer {
            let focus = GridFocus(frame: pinned.2, pointerY: pointer.y, scrollY: 0)
            y = focus.offset(for: rect(pinned.0))
        }
        doc.frame = CGRect(x: 0, y: 0, width: bounds.width, height: extent)
        heading.stringValue = page.heading55 ?? ((total-folders==1 ? "Photo  " : "Photos  ")+String(total-folders))
        heading.isHidden = total <= folders || !groups.isEmpty
        previousSection=nil
        revision &+= 1;lastWindow=[]
        scroll(y)
        motionTop=topOffset
        paused=false
        invalidateFrame()
        return true
    }
    private func rect(_ i:Int) -> CGRect {
        if let group = groups.last(where: { $0.start <= i }) {
            let offset = i - group.start
            return CGRect(x: pad + Double(offset % photos.cols) * (photos.w + (keyboardLayout?.photoGap ?? FolderGridLayout.gap)),
                          y: group.y + Double(offset / photos.cols) * photos.row, width: photos.w, height: photos.h)
        }
        let folder=i<folders, l=folder ? dirs : photos, n=folder ? i : i-folders
        return CGRect(x:pad+Double(n%l.cols)*(l.w + ((folder ? keyboardLayout?.folderGap : keyboardLayout?.photoGap) ?? FolderGridLayout.gap)),y:top+(folder ? 0:photoY)+Double(n/l.cols)*l.row,width:l.w,height:l.h)
    }
    private func indices(_ lo:Double,_ hi:Double) -> [Int] {
        var result:[Int]=[]
        func add(_ base:Int,_ count:Int,_ origin:Double,_ l:Layout) {
            let a=max(0,Int(floor((lo-origin)/l.row)))*l.cols
            let b=min(count,Int(ceil((hi-origin)/l.row))*l.cols)
            if b>a { result.append(contentsOf:(base+a)..<(base+b)) }
        }
        if !groups.isEmpty {
            for group in groups {
                if group.y >= hi { break }
                add(group.start, group.count, group.y, photos)
            }
            return result
        }
        if first==0 { add(0,folders,top,dirs) }
        add(folders,total-folders,top+photoY,photos)
        return result
    }
    private func scroll(_ y:Double) {
        if !applyingMotionScroll { cancelAutonomousGridMotion() }
        scroller.contentView.scroll(to:NSPoint(x:0,y:max(0,min(extent-bounds.height,y))))
        scroller.reflectScrolledClipView(scroller.contentView)
    }
    private func syncScrollMotion(_ top: CGFloat) {
        applyingMotionScroll = true
        scroll(top)
        applyingMotionScroll = false
    }

    func cancelAutonomousGridMotion() {
        if let slide = slideDelivery {
            slide.cancel()
            slideDelivery = nil
            if motion?.start == slide.motion.start { motion = nil }
            revision &+= 1
            invalidateFrame()
        }
        guard let flight = path else { return }
        let offset = pathDelivery?.cancel() ?? flight.cancel()
        pathDelivery = nil
        path = nil
        pathBase = nil
        // A previous flight can finish an in-progress atlas upload, but cannot
        // install geometry after a new input has taken ownership.
        revision &+= 1
        syncScrollMotion(offset)
        if let first = shown.min(by: { $0.0 < $1.0 }) {
            page?.anchor55(first.0, offset, rect(first.0).minY-offset)
        }
        invalidateFrame()
    }

    private func startScrollMotion(to target: CGFloat, duration: Double) {
        cancelAutonomousGridMotion()
        let destination = max(0, min(extent - bounds.height, target))
        guard duration > 0, duration.isFinite, destination.isFinite,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              abs(destination - topOffset) > 0.5 else {
            scroll(destination)
            invalidateFrame()
            return
        }
        if motion != nil { motion = nil; revision &+= 1 }
        cancelChapter()
        hover = SquareHover()
        selectionCue = nil
        let flight = GridScrollMotion(from: topOffset, to: destination, duration: duration)
        path = flight
        pathDelivery = GridScrollDelivery(flight)
        pathBase = nil
        revision &+= 1
        invalidateFrame()
    }

    func seek(_ fraction:Double, seconds:Double=0) {
        guard fraction.isFinite else { return }
        startScrollMotion(to: max(0, extent-bounds.height)*fraction, duration: seconds)
    }
    @objc private func changed() {
        guard active, !applyingMotionScroll else { return }
        // AppKit has already applied this input (e.g. scrollbar drag). Preserve
        // its requested position while invalidating the autonomous flight.
        let requested = topOffset
        if path != nil || slideDelivery != nil {
            cancelAutonomousGridMotion()
            syncScrollMotion(requested)
        }
        hover = SquareHover()
        selectionCue = nil
        scrollEndedAfter = CACurrentMediaTime() + 0.12
        if motion != nil && abs(motionTop-topOffset) > 0.5 { motion = nil; revision &+= 1 }
        // A scrollbar, keyboard jump or accessibility scroll starts a new edge visit.
        if chapter.active && !paused { cancelChapter() }
        invalidateFrame()
    }
    @objc private func gridTextChanged() {
        guard active else { return }
        revision &+= 1
        invalidateFrame()
    }

    func invalidateFrame() {
        guard active, let window, window.occlusionState.contains(.visible) else { return }
        dirty=true; attempts=0
        if display == nil {
            let d=window.displayLink(target:self,selector:#selector(tick))
            display=d;d.add(to:.main,forMode:.common)
        }
    }
    private func stop(){display?.invalidate();display=nil;dirty=false}
    private func accepts(_ scene:VisibleGrid60)->Bool {
        active && revision==scene.revision && scene.generation==gen &&
        gen==page?.generation && scene.size==bounds.size && scene.scale==window?.backingScaleFactor
    }
    @objc private func tick() {
        guard active, let window, window.occlusionState.contains(.visible),let page,gen==page.generation else { stop();return }
        if let transit=page.labOwner?.zoomTransit,transit.returning61 {
            transit.waitingGrid61=self
            stop()
            return
        }
        if let path, let base = pathBase, abs(path.current.top - base) >= bounds.height / 2 {
            dirty = true
        }
        if let tween = settlingDepth {
            let t = min(1, (CACurrentMediaTime() - tween.start) / 0.16)
            overviewDepth = tween.from + (tween.to - tween.from) * t * (2 - t)
            dirty = true
            if t >= 1 {
                settlingDepth = nil
                if tween.to == 0 { carousel.reset() }
            }
        }
        if chapter.active && chapter.advance(page) { return }
        if working { skipped+=1; return }
        if !dirty { if path==nil {stop()};return }
        dirty=false
        let flight=path, delivery=pathDelivery
        // NSClipView can round its offset to a backing pixel. Use the precise
        // presented top as the geometry anchor, so new coverage always includes
        // the old motion sample even for slow, subpixel travel.
        let y=Double(flight?.latest?.sample.top ?? CGFloat(topOffset)), h=bounds.height, size=bounds.size
        let direction = flight.map { $0.to >= $0.from } ?? (y >= shownTop)
        // A full additional viewport in the direction of travel contains every
        // card, including placeholders outside the media-demand limit. The
        // renderer never samples an offset beyond this interval.
        let lower = flight == nil || direction ? y : max(0, y-h)
        let upper = flight == nil || !direction ? y : max(y, min(extent-h, y+h))
        let viewCoverage = CGRect(x: 0, y: lower-y, width: size.width, height: upper-lower+h)
        let motionCoverage = CGFloat(lower)...CGFloat(upper)
        if flight != nil { pathBase = y }
        // BrowserImageDemand accepts up to 512 IDs. Native mosaics do not
        // consume the 240 encoded photo slots, including on wide displays.
        let visibleIndices = indices(y,y+h)
        let folderSlots = visibleIndices.prefix { $0 < folders }.count
        let limit = min(512, 240 + folderSlots)
        let now = Array(visibleIndices.prefix(limit))
        let prior=Set(now)
        let ahead=direction ? indices(y+h,y+h*2) : indices(y-h,y).reversed().map{$0}
        let warm=Array(ahead.filter{!prior.contains($0)}.prefix(limit-now.count))
        let soon=Set(warm)
        let extra=warm+indices(y-h,y+h*2).filter{!prior.contains($0) && !soon.contains($0)}
        let demand=now+extra.prefix(limit-now.count)
        if !page.benchControlsDemand && (demand != lastWindow || visible != now) {
            guard page.demand55(demand, now.count, photos.w, dirs.w, dirs.w/max(1,dirs.h)) else {
                // A queued listing reset can reject this request. Never record it
                // as fulfilled or wait for the next scroll to repeat it.
                retry61(demand.count)
                return
            }
            lastWindow = demand
            visible = now
        }
        if let i=now.first {page.anchor55(i,y,rect(i).minY-y)}
        if overviewDepth > 0 || chapter.active || path != nil || motion != nil { hover = SquareHover() }
        let elapsed = selectionCue.map { CACurrentMediaTime() - $0.start } ?? 1
        if elapsed >= 0.12 || motion != nil || path != nil || chapter.active || overviewDepth > 0 {
            selectionCue = nil
        }
        let hoverTime = CACurrentMediaTime()
        hover.expire(at: hoverTime)
        var lifted: Cell55?
        var returning: Cell55?
        var waitingTexture: String?
        let hoverID = hover.id
        let hoverOnly = presentation?.hoverMetadata == true
        let automatic = presentation?.preferences.captionPlacement == .auto
        let renderIndices = flight == nil ? now+warm : now + indices(lower, upper+h).filter { !prior.contains($0) }
        var cells=renderIndices.compactMap { i -> Cell55? in
            let box=rect(i).offsetBy(dx:0,dy:-y)
            let cardID = hoverID != nil || hover.departing != nil ? page.id55(i, allowUndemanded: flight != nil) : nil
            let pointed = hoverID != nil && cardID == hoverID
            let contextual = hoverOnly && pointed
            let scale = VideoCardScale(box.size)
            let overlay = i < folders ? folderOverlay : photoOverlay
            let showName = captions && (!automatic || scale.showsName)
            let showFacts = metadata && (!automatic || scale.showsMetadata)
            guard var cell = page.cell55(i,box,showName:showName || contextual,meta:showFacts || contextual,cover:square,overlayName:overlay, allowUndemanded: flight != nil) else { return nil }
            cell.photoStyle = true
            if cell.selected, let cue = selectionCue, page.id55(i) == cue.id {
                cell.selectionMotionStart = cue.start
            }
            if hoverOnly && automatic && square && !pointed && !cell.selected {
                cell.title = ""
                cell.caption = .zero
            }
            if contextual || (showFacts && overlay) {
                // Never add a row to the layout on pointer movement.
                cell.inlineDetail = cell.detail.isEmpty ? cell.folderCount.map { String($0) } ?? "" : cell.detail
                cell.detail = ""
                cell.detailRect = .zero
                cell.folderCount = nil
            }
            if !cell.title.isEmpty && ((contextual && !showName) || (showName && overlay)) {
                cell.caption.origin.y = box.maxY - 21
                cell.detailRect.origin.y = box.maxY + 6
            }
            if let cardID, !cell.folder, cell.hasImage, let sample = hover.sample(for: cardID, at: hoverTime) {
                guard let texture = confirmed62?.prepared.borrow(cell.key)?.texture else {
                    if pointed { waitingTexture = cell.key }
                    return cell
                }
                let aspect = CGFloat(texture.width) / CGFloat(texture.height)
                if sample.mode == .pan && texture.width == texture.height { return cell }
                if sample.animating { dirty = true }
                sample.apply(to: &cell, aspect: aspect, viewport: bounds)
                if sample.mode == .expand && cell.rect != box {
                    if pointed { lifted = cell } else { returning = cell }
                    return nil
                }
            }
            return cell
        }
        let hitIndices = flight == nil ? now : renderIndices
        var ids=hitIndices.compactMap { i in page.id55(i, allowUndemanded: flight != nil).map { (i,$0,rect(i).offsetBy(dx:0,dy:-y)) } }
        if let motion,motion.start==nil, CACurrentMediaTime()-motion.since<0.08,
           cells.prefix(ids.count).allSatisfy({!$0.hasImage}) {dirty=true;return}
        project(&cells,&ids)
        for group in groups where group.y >= lower && group.y - 32 < upper + h {
            cells.append(Cell55(key: "date-\(group.start)", jpeg: nil, rect: .zero,
                caption: CGRect(x: pad, y: group.y - y - 26, width: max(1, size.width - 2 * pad), height: 20),
                title: group.title, selected: false, folder: false, cover: false, overlay: true))
        }
        if inwardAmount > 0, let id = inwardID, let n = ids.firstIndex(where: { $0.1 == id }),
           cells.indices.contains(n), !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let box = cells[n].rect
            cells[n].rect = box.insetBy(dx: -min(5, box.width * 0.04) * inwardAmount,
                                        dy: -min(5, box.height * 0.04) * inwardAmount)
            cells[n].active = true
        }
        if overviewDepth > 0 { carousel.project(&cells, size: size, depth: overviewDepth) }
        if chapter.active { chapter.project(&cells, size: size) }
        // Paint expanded photos last without changing the layout or the hit map.
        if let returning { cells.append(returning) }
        if let lifted { cells.append(lifted) }
        let pendingTexture = waitingTexture
        if presentation?.zen == true {
            for i in cells.indices {
                cells[i].plain = true
            }
        }
        let scene=VisibleGrid60(generation:gen, revision:revision, top:y, size:size,
                                scale:window.backingScaleFactor, cells:cells, hits:ids)
        working=true
        Task { @MainActor [weak self,atlas] in
            let result=await atlas.prepare(size:scene.size,scale:scene.scale,cells:scene.cells,text:true, coverage: viewCoverage)
            guard let self else {return}
            self.working=false
            guard self.accepts(scene),let grid=result, let owner=page.labOwner,
                  owner.isShowingHome,let window=self.window,owner.viewerView.window === window else {return}
            guard self.path === flight else { return }
            if let flight, !motionCoverage.contains(flight.current.top) {
                self.invalidateFrame()
                return
            }
            if owner.zoomTransit.returning61 {owner.zoomTransit.waitingGrid61=self;return}
            if let deadline = self.holdDeadline, self.motion == nil, grid.readyCount == 0,
               CACurrentMediaTime() < deadline { return }
            self.holdDeadline = nil
            // Keep a stationary drawable while the missing captions are built.
            // Scroll and layout motion still present the latest prepared geometry.
            if owner.zoomTransit.pendingReturn == nil, !self.chapter.active, grid.hasDeferredText, self.attempts < max(12, min(48, scene.cells.count)), self.motion == nil, self.path == nil,
               abs(scene.top - self.topOffset) < 0.5,
               (self.confirmed62 == nil || abs(scene.top - self.shownTop) < 0.5) {
                self.retry61(scene.cells.count)
                return
            }
            let viewer=owner.viewerView
            let r=self.convert(self.bounds,to:viewer)
            let viewport=CGRect(x:round(r.minX*scene.scale),
                y:round((viewer.isFlipped ? r.minY : viewer.bounds.height-r.maxY)*scene.scale),
                width:scene.pixels.width,height:scene.pixels.height)
            guard !viewport.isEmpty,viewport.minX.isFinite,viewport.minY.isFinite else {return}
            self.viewer61=viewer
            let ticket=scene.revision
            let hits=scene.hits, offset=scene.top
            var slide: GridSlideDelivery?
            if var plan = self.motion, case .sideways(let direction) = plan.route {
                if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    self.slideDelivery?.cancel()
                    self.slideDelivery = nil
                    self.motion = nil
                } else if plan.start == nil {
                    plan.start = CACurrentMediaTime()
                    self.played += 1
                    self.motion = plan
                }
                if self.motion != nil, let start = plan.start {
                    if self.slideDelivery?.motion.start != start {
                        self.slideDelivery = GridSlideDelivery(
                            GridSlideMotion(start: start, width: scene.size.width, direction: direction))
                    }
                    slide = self.slideDelivery
                }
            }
            let slideOwner = slide
            let sceneID = UUID()
            let confirm: @MainActor @Sendable (Double, CGFloat, GridSlideMotion.Sample?, Bool) -> Void = { [weak self] time, top, slideSample, finished in
                guard let self, self.active, self.revision==ticket,
                      self.path === flight, self.slideDelivery === slideOwner, time>self.lastPresentation61,
                      self.window?.occlusionState.contains(.visible) == true else {return}
                let firstForScene = self.lastAcceptedScene != sceneID
                self.lastAcceptedScene = sceneID
                self.lastPresentation61=time
                self.receipts.withLock { if $0.count>=600 {$0.removeFirst(300)};$0.append(time) }
                if flight == nil && slideSample == nil && !firstForScene { return }
                let offsetY = offset - top
                let offsetX = slideSample?.offset.x ?? 0
                self.confirmed62=GridFrame61(owner:self.owner61,prepared:grid,viewport:viewport,
                    presented:{_ in},gpu:{_ in}, translation: CGPoint(x: offsetX, y: offsetY),
                    contentOpacity: slideSample?.opacity ?? 1, decorations: slideSample?.decorations ?? true)
                if firstForScene {
                    self.atlas.accept(grid)
                    if let pendingTexture, grid.borrow(pendingTexture) != nil, self.hover.id == hoverID {
                        self.invalidateFrame()
                    }
                }
                if self.folders > 0 && (firstForScene || finished) {
                    let covers = scene.cells.filter { $0.folder && !$0.overlay && $0.rect.offsetBy(dx:offsetX,dy:offsetY).intersects(self.bounds) }
                    self.confirmedVisibleFolderCovers = (covers.count, covers.filter { grid.borrow($0.key) != nil }.count)
                }
                self.shown = flight == nil && slideSample == nil ? hits : hits.compactMap { item in
                    let rect = item.2.offsetBy(dx: offsetX, dy: offsetY)
                    let row = item.0 < self.folders ? self.dirs.row : self.photos.row
                    return rect.minY + row >= 0 && rect.minY < scene.size.height ? (item.0,item.1,rect) : nil
                }
                self.shownTop=top
                if flight != nil || slideSample != nil {
                    self.recent = scene.cells.lazy.filter {
                        !$0.overlay && $0.rect.offsetBy(dx: offsetX, dy: offsetY).intersects(self.bounds)
                    }.prefix(3).map {
                        var card = $0
                        card.rect = card.rect.offsetBy(dx: offsetX, dy: offsetY)
                        return card
                    }
                }
                if flight != nil {
                    self.syncScrollMotion(top)
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    self.heading.frame.origin.y = self.top+self.photoY-top-24
                    CATransaction.commit()
                    if finished {
                        self.path = nil
                        self.pathDelivery = nil
                        self.pathBase = nil
                        self.invalidateFrame()
                    }
                }
                if slideSample?.finished == true, self.slideDelivery === slideOwner {
                    self.slideDelivery = nil
                    self.motion = nil
                    self.invalidateFrame()
                }
                if firstForScene || finished {
                    self.expose61()
                    self.page?.nativeFramePresented()
                }
            }
            var frame = GridFrame61(owner:self.owner61,prepared:grid,viewport:viewport,
                presented:{ time in confirm(time, offset, nil, false) },gpu:{ [weak self] ms in self?.gpuMS += ms })
            if let delivery {
                frame.scroll = GridScrollFrame(delivery: delivery, baseTop: offset, coverage: motionCoverage,
                    presented: { time, sample in confirm(time, sample.top, nil, sample.finished) },
                    bench: self.motionBenchReceipt)
            }
            if let slideOwner {
                frame.slide = GridSlideFrame(delivery: slideOwner,
                    presented: { time, sample in confirm(time, offset, sample, sample.finished) })
            }
            if owner.zoomTransit.acceptDestination(frame, scene: scene, native: self, view: viewer) { return }
            viewer.grid61(frame)
            self.record61(scene,grid,page)
        }
    }
    private func record61(_ scene:VisibleGrid60,_ grid:PreparedGrid60,_ page:NativeFolderPresentation) {
            let drawCells=scene.cells,drawIDs=scene.hits,y=scene.top,h=scene.size.height
            let loaded=grid.readyCount,cost=grid.retainedBytes
            CATransaction.begin();CATransaction.setDisableActions(true)
            heading.alphaValue = max(0, 1 - chapter.progress - carousel.visibleDepth(overviewDepth))
            heading.frame=CGRect(x:pad,y:top+photoY-(path == nil ? y : topOffset)-24+chapter.shift,width:bounds.width-pad,height:19)
            let atPhotos=y>0 && (y>=top+photoY-34 || y+h>=extent-1)
            if previousSection != atPhotos || !statusPending {
                previousSection=atPhotos
                statusPending=true
                page.sceneStatus(atPhotos)
                DispatchQueue.main.asyncAfter(deadline:.now()+0.25) { [weak self] in
                    guard let self else {return}
                    statusPending=false
                    if active, let section=previousSection { self.page?.sceneStatus(section) }
                }
            }
            CATransaction.commit()
            let wanted=drawCells.filter{!$0.overlay && $0.rect.intersects(bounds)}.count
            peakLag=max(peakLag,abs(y-topOffset))
            jpegFrames+=drawCells.filter{!$0.overlay && $0.hasImage && $0.rect.intersects(bounds)}.count
            missing+=max(0,wanted-loaded);expected=wanted;drawn+=wanted
            recent=Array(drawCells.prefix(min(3,drawIDs.count)))
            frames+=1; memory=cost; ready=loaded
            if grid.hasDeferredText ||
                loaded < drawCells.filter({ !$0.overlay && $0.hasImage && $0.rect.intersects(bounds) }).count {
                retry61(drawCells.count)
            }
    }
    private func retry61(_ cellCount: Int) {
        guard attempts < max(12, min(48, cellCount)) else { return }
        attempts += 1
        dirty = true
    }
    func destination(_ id: String, in view: NSView) -> (CGRect, CGRect)? {
        guard valid62(id), let rect = selectedRect(id) else { return nil }
        let crop = rect.intersection(bounds)
        guard !crop.isEmpty else { return nil }
        return (convert(rect, to: view), convert(crop, to: view))
    }
    func borrow(_ key:String)->CardSurface58? {atlas.borrow(key)}
    func selectedRect(_ key:String)->CGRect? {shown.first{$0.1==key}?.2}
    fileprivate func interruptReturn() { page?.labOwner?.zoomTransit.cancelReturn() }

    private func reopen() -> Bool {
        guard let owner = page?.labOwner else { return false }
        return owner.zoomTransit.reopen(owner)
    }

    func navigate(_ direction: NavigationPinch.Direction, at windowPoint: CGPoint) {
        cancelAutonomousGridMotion()
        if direction != .inward && reopen() { return }
        interruptReturn()
        guard active, let page, gen == page.generation, motion == nil else { return }
        if direction == .inward { page.up55(); return }
        let point = convert(windowPoint, from: nil)
        guard let index = shown.firstIndex(where: { $0.2.contains(point) }),
              valid62(shown[index].1) else { return }
        activate(index, double: true)
    }

    func testPick(){
        if let n=shown.firstIndex(where:{$0.2.midY>0 && $0.2.midY<bounds.height}){activate(n,double:true)}
    }
    func activate(_ n:Int, double:Bool, flags:NSEvent.ModifierFlags = [], menuPoint: CGPoint? = nil, middle:Bool=false) {
        guard active, gen==page?.generation,shown.indices.contains(n) else {return}
        let (i,key,r)=shown[n]
        guard page?.currentCard(i,key) == true else {return}
        if !double && menuPoint == nil && !middle && page?.primary55 != i { cueSelection(key) }
        page?.pick55(i,r,cover:square,double:double,flags:flags,menuPoint:menuPoint,middle:middle, expectedID:key)
    }
    private var lastPressedCard: String?
    func pick(_ point:CGPoint,_ event:NSEvent) {
        cancelAutonomousGridMotion()
        clearHover()
        if page?.labOwner?.zoomTransit.hasReturn == true, event.type == .leftMouseDown,
           event.modifierFlags.intersection([.control, .command, .shift, .option]).isEmpty {
            // A single press on a moving image must never pick an old grid cell.
            if event.clickCount > 0, event.clickCount.isMultiple(of: 2) { _ = reopen() }
            return
        }
        interruptReturn()
        if chapter.active { cancelChapter(); return }
        let p=convert(event.locationInWindow, from: nil)
        if let n=shown.firstIndex(where:{ item in
            let layout=item.0<folders ? dirs:photos
            var hit=item.2
            hit.size.height=max(hit.height,layout.row-10)
            return hit.contains(p)
        }) {
            let plain = event.type == .leftMouseDown && event.modifierFlags.intersection([.control,.command,.shift,.option]).isEmpty
            let paired = event.clickCount == 2 || (event.clickCount > 2 && event.clickCount.isMultiple(of: 2) && lastPressedCard == shown[n].1)
            lastPressedCard = plain && !paired ? shown[n].1 : nil
            let contextual = event.type == .rightMouseDown || event.modifierFlags.contains(.control)
            activate(n, double: paired, flags: event.modifierFlags, menuPoint: contextual ? p : nil,
                     middle: event.type == .otherMouseDown)
        }
    }
    func key(_ e:NSEvent)->Bool {
        if (e.keyCode == 36 || e.keyCode == 76), !e.isARepeat,
           e.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty, reopen() { return true }
        if (123...126).contains(e.keyCode) {
            cancelAutonomousGridMotion()
            clearHover()
            interruptReturn()
        }
        guard let page else {return false}
        if chapter.active {
            if e.keyCode == 36 || e.keyCode == 76 { confirmChapter(); return true }
            cancelChapter()
            if e.keyCode == 53 { return true }
        }
        if overview {
            switch e.keyCode {
            case 53: leaveOverview()
            case 36, 76: openOverviewSelection()
            case 123, 124: moveOverview(bounds.width * (e.keyCode == 123 ? -0.54 : 0.54), ended: true, drag: true)
            default: return false
            }
            return true
        }
        let i=page.primary55 ?? visible.first ?? 0
        if e.modifierFlags.contains(.command) && e.keyCode==126 {page.up55();return true}
        if e.keyCode==36 || e.keyCode==76 || (e.keyCode==125 && e.modifierFlags.contains(.command)) {
            let wasMoving = path != nil
            cancelAutonomousGridMotion()
            if let n=shown.firstIndex(where:{$0.0==i}) {activate(n,double:true);return true}
            if wasMoving, let id=page.id55(i, allowUndemanded: true) {
                page.pick55(i, rect(i).offsetBy(dx:0,dy:-topOffset), cover:square, double:true,
                            flags:[], menuPoint:nil, middle:false, expectedID:id)
                return true
            }
        }
        if page.nativeShortcut(e) { return true }
        let direction: FolderGridLayout.Direction
        switch e.keyCode {
        case 123: direction = .left
        case 124: direction = .right
        case 125: direction = .down
        case 126: direction = .up
        default: return false
        }
        if i >= first, i < total, let j = keyboardLayout?.destination(from: i, moving: direction,
            midpoint: rect(i).midX, available: { page.isAvailable($0) }) {
            let b=rect(j)
            if b.minY<topOffset || b.maxY>topOffset+bounds.height {
                let destination = b.minY < topOffset ? b.minY : b.maxY - bounds.height
                startScrollMotion(to: destination, duration: 0.16)
            }
            if let id = page.id55(j) { cueSelection(id) }
            page.select55(j, extending: e.modifierFlags.contains(.shift)); invalidateFrame()
        }
        return true
    }
}



/// Frozen geometry and card attributes for one viewport. Only 'hits' accepts input.
/// Additional cells include prefetch and noninteractive transition overlays.
struct VisibleGrid60: Sendable {
    let generation:Int
    let revision:Int
    let top:CGFloat
    let size:CGSize
    let scale:CGFloat
    let cells:[Cell55]
    let hits:[(Int,String,CGRect)]
    var pixels:CGSize { CGSize(width:round(size.width*scale),height:round(size.height*scale)) }
}
