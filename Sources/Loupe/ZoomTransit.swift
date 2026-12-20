import LoupeCore
import AppKit
import QuartzCore

@MainActor final class ZoomTransit {
    private weak var view: ViewerView?
    private var veil: NSImageView?
    private weak var live: FolderPresentationView?
    private weak var page: NSView?

    // The native shell and the viewer share the window backing scale.
    private var browserLayer: CALayer? {
        if let parent = page?.superview as? FolderPresentationView, let layer = parent.layer { return layer }
        return page?.layer
    }

    func prepareCover() {
        guard result == "awaiting", let live, !live.isHidden else { return }
        live.beginCover()
    }

    private func releaseCover() {
        if let live, live.coveringViewer {
            live.finishCover()
            if page !== live { page?.isHidden = true }
            browserLayer?.removeAnimation(forKey: "gridFade")
        }
        live = nil
        page = nil
        veil?.removeFromSuperview()
        veil = nil
    }
    var nativeCrop:Bool?
    var wantsLift = false
    private(set) var lift = "off"
    private weak var raised: CALayer?
    private var previousZ: CGFloat = 0

    // The existing CAMetalLayer already contains the confirmed drawable. Move only
    // that surface above its browser sibling. Keep AppKit event ownership intact.
    private func raisePhoto(_ layer: CALayer) -> Bool {
        guard wantsLift, layer is CAMetalLayer, let parent = layer.superlayer,
              var branch = page?.layer else { return false }
        while let next = branch.superlayer, next !== parent { branch = next }
        guard branch !== layer, branch.superlayer === parent else { return false }
        previousZ = layer.zPosition
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.zPosition = max(previousZ, branch.zPosition) + 1
        CATransaction.commit()
        raised = layer
        return true
    }
    private var serial = 0
    private var visitStarted = false
    private var source = CGRect.zero
    private var clip = CGRect.zero
    private var started: CFTimeInterval = 0
    private var visited: URL?
    private weak var mask: CAShapeLayer?
    private(set) var receiptMS = -1
    private(set) var back = "idle"
    private(set) var geometry = "none"
    private(set) var result = "idle"

    var input59:Double?
    private var opening:Opening58?
    // The browser key can differ from the normalized playlist URL (e.g. /private/var).
    private var originCard: String?
    private weak var originGrid62:Native55?
    private var last62:Opening58?
    private var windowSize62=CGSize.zero
    private var scale62:CGFloat=0
    func forget62() { originCard=nil;last62=nil;originGrid62=nil;visited=nil }
    private(set) var frames58=0
    private(set) var live58=0
    private(set) var first58=0
    func begin(grid:Native55?,cell:Cell55?,view: ViewerView, web: NSView, shot: NSImage?, live: FolderPresentationView?, source: [Double], url: URL, nativeRect: CGRect? = nil, cardID: String? = nil) {
        end()
        forget62()
        originCard = cardID
        lift = wantsLift ? "fallback" : "off"
        started = CACurrentMediaTime()
        receiptMS = -1
        back = "idle"
        geometry = "none"
        result = "no-snapshot"
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard live != nil || shot != nil, let host = view.superview, let window = view.window, web.window === window,
              web.superview != nil else { return }
        let target: (CGRect, CGRect)
        if let grid, let nativeRect {
            let clipped = nativeRect.intersection(grid.bounds)
            guard !clipped.isEmpty else { return }
            target = (grid.convert(nativeRect, to: view), grid.convert(clipped, to: view))
        } else if let mapped = Self.target(source, web, view) { target = mapped }
        else { return }
        let ticket = serial
        self.view = view
        let box = web.convert(web.bounds, to:host)
        (self.source, clip) = target
        if let live {
            self.live = live
            page = nativeRect == nil ? web : live
        } else if let shot {
            let shield = NSImageView(frame:box)
            shield.image = shot
            shield.imageScaling = .scaleAxesIndependently
            shield.wantsLayer = true
            host.addSubview(shield, positioned:.above, relativeTo:nil)
            veil = shield
        }
        result = "awaiting"
        view.zoomVisitChanged = { [weak self, weak view] in
            guard let self, self.serial == ticket, let view else { return }
            if view.session.playlist?.current == url {
                self.visitStarted = true
            } else if self.visitStarted {
                self.result = "superseded"
                self.end()
                return
            }
            if view.session.entry?.url == url, view.session.entry?.failure != nil {
                self.result = "failed"
                self.end()
            }
        }
        frames58=0;live58=0;first58=0
        if !reduceMotion, !view.session.spreadRules(url).on,
           live != nil,let cell,let tile=grid?.borrow(cell.key),view.bounds.width>0,view.bounds.height>0 {
            func normalized(_ r:CGRect)->CGRect {
                let size=view.bounds.size
                return CGRect(x:r.minX/size.width,y:(size.height-r.maxY)/size.height,width:r.width/size.width,height:r.height/size.height)
            }
            geometry="direct"
            let opening=Opening58(origin:input59 ?? started,background:grid?.confirmed62,tile:tile,owner:url,source:normalized(self.source),clip:normalized(clip),fill:cell.cover) { [weak self] done,time,live in
                guard let self,self.serial==ticket,let view=self.view else {return}
                guard view.session.playlist?.current==url else {result="superseded"; self.end();return}
                if frames58==0 {
                    first58=Int((time-started)*1000)
                    self.opening?.trace?.mark("reveal")
                    releaseCover()
                    self.opening?.trace?.mark("revealed")
                }
                frames58+=1
                if live {live58+=1}
                if done {
                    result=time>0 ? "presented":"fallback"
                    receiptMS=Int((time-started)*1000)
                    if live {visited=url}
                    let manual = self.opening?.hasManualInput == true
                    end()
                    if !manual && live && time > 0 { view.beginCinematicAfterGridOpening(url) }
                }
            }
            originGrid62=grid
            last62=opening
            windowSize62=window.frame.size
            scale62=window.backingScaleFactor
            self.opening=opening
            view.openScene(opening)
            return
        }
        view.zoomPrepared = { [weak self] preparedURL in
            guard let self, ticket == serial, preparedURL == url else { return }
            // A hidden window or a skipped drawable may never report an on-screen frame.
            DispatchQueue.main.asyncAfter(deadline:.now()+0.10) { [weak self] in
                guard let self, self.serial == ticket, self.result == "awaiting", let view = self.view else { return }
                guard view.session.playlist?.current == url, view.session.entry?.url == url else {
                    self.result = "superseded"; self.end(); return
                }
                // An active window can still present its first detailed drawable. Keep
                // the cover until that receipt.
                if view.window?.occlusionState.contains(.visible) == true { return }
                self.result = "texture-ready"
                self.reveal(ticket, view.session.transform, url)
            }
        }
        view.zoomReceipt = (url, RenderLoop.PhotoPresentationRequest(requiresFit: false, zoomDetail: false,
            zoomFrame: { [weak self] transform, time in
                guard let self, ticket == serial, result == "awaiting", let view = self.view else { return }
                guard view.session.playlist?.current == url, view.session.entry?.url == url,
                      view.session.transform == transform else { result = "superseded"; end(); return }
                result = "presented"
                receiptMS = Int((time - started) * 1000)
                reveal(ticket, transform, url)
            }, resolved: { _ in }))
    }

    private static func target(_ values: [Double], _ web: NSView, _ view: ViewerView) -> (CGRect, CGRect)? {
        guard [4, 8].contains(values.count), values.allSatisfy({ $0.isFinite }) else { return nil }
        func map(_ i: Int) -> CGRect {
            var r = CGRect(x: values[i], y: values[i+1], width: values[i+2], height: values[i+3])
            if !web.isFlipped { r.origin.y = web.bounds.height - r.maxY }
            return web.convert(r, to: view)
        }
        let source = map(0)
        let clip = values.count == 8 ? source.intersection(map(4)) : source
        guard !clip.isEmpty else { return nil }
        return (source, clip)
    }

    // Project the same oriented photo used by the drawable, in layer points.
    private func animate(_ view: ViewerView, _ t: ViewTransform, reverse: Bool) -> Bool {
        guard let layer = view.layer, layer.mask == nil, t.viewSize.width > 0, t.viewSize.height > 0 else { return false }
        let bounds = layer.bounds
        let p = t.viewPoint(forImage: .zero)
        let sx = bounds.width / t.viewSize.width, sy = bounds.height / t.viewSize.height
        let w = t.imageSize.width * t.drawnScale * sx, h = t.imageSize.height * t.drawnScale * sy
        let photo = CGRect(x: p.x*sx, y: bounds.height-p.y*sy-h, width: w, height: h)
        guard w > 0, h > 0, bounds.insetBy(dx: -1, dy: -1).contains(photo) else { return false }
        if let nativeCrop {
            let factor = nativeCrop ? max(source.width/w,source.height/h) : min(source.width/w,source.height/h)
            source=CGRect(x:source.midX-w*factor/2,y:source.midY-h*factor/2,width:w*factor,height:h*factor)
            clip=source.intersection(clip)
        }
        let k = min(source.width/w, source.height/h)
        guard k.isFinite, k > 0, k < 1.01, abs(source.width - k*w) < 3, abs(source.height - k*h) < 3 else { return false }
        let ax = layer.anchorPoint.x*bounds.width, ay = layer.anchorPoint.y*bounds.height
        let offset = CATransform3DMakeTranslation(source.midX-ax-k*(photo.midX-ax), source.midY-ay-k*(photo.midY-ay), 0)
        let start = NSValue(caTransform3D: CATransform3DScale(offset,k,k,1))
        let rest = NSValue(caTransform3D: CATransform3DIdentity)
        let crop = CGRect(x: photo.midX+(clip.minX-source.midX)/k, y: photo.midY+(clip.minY-source.midY)/k,
                          width: clip.width/k, height: clip.height/k).intersection(photo)
        guard !crop.isEmpty else { return false }
        geometry = source == clip ? "fit" : "crop"
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let front = raisePhoto(layer)
        if front { lift = reverse ? "back" : "front" }
        let finalClip = front ? photo : bounds
        let clipLayer = CAShapeLayer()
        clipLayer.frame = bounds
        clipLayer.path = CGPath(rect: finalClip, transform: nil)
        layer.mask = clipLayer
        mask = clipLayer
        func move(_ key: String, _ a: Any, _ b: Any) -> CABasicAnimation {
            let animation = CABasicAnimation(keyPath: key)
            animation.fromValue = reverse ? b : a
            animation.toValue = reverse ? a : b
            animation.duration = reverse ? 0.23 : 0.25
            animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.30,0.08,0.24,1)
            animation.fillMode = .forwards
            animation.isRemovedOnCompletion = false
            return animation
        }
        clipLayer.add(move("path", CGPath(rect: crop, transform: nil), CGPath(rect: finalClip, transform: nil)), forKey: "crop")
        layer.add(move("transform", start, rest), forKey: "zoomLab")
        return true
    }

    private(set) var firstReturnTime: Double?
    private(set) var returning61=false
    private weak var returnPage: NativeFolderPresentation?
    var hasReturn: Bool { returning61 || pendingReturn != nil }
    var activeProgress: Double? { opening?.last62 }
    func cancelReturn() {
        returnPage?.cancelReturnCard()
        returnPage = nil
        guard hasReturn else { return }
        back = "interrupted"
        end()
    }

    /// The viewer is still mounted underneath this return. Keep its current
    /// session, zoom and cache instead of opening the file a second time.
    func reopen(_ owner: ViewerWindowController) -> Bool {
        guard hasReturn, owner.isShowingHome, let native = waitingGrid61,
              let window = owner.window, window === native.window,
              let url = owner.session.playlist?.current, owner.session.entry?.url == url,
              let id = owner.directFolder?.browserTab.collection.selection.primaryID,
              BrowseTarget.location(for: url).select == id else { return false }
        let previous = opening
        let progress = previous?.last62 ?? 1
        cancelReturn()
        owner.hideHome()
        let view = owner.viewerView
        guard let previous, previous.owner == url, previous.reverse62 != nil,
              progress < 1, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            result = "presented"
            return true
        }
        let ticket = serial
        self.view = view
        originCard = id
        originGrid62 = native
        windowSize62 = window.frame.size
        scale62 = window.backingScaleFactor
        result = "awaiting"
        view.zoomVisitChanged = { [weak self, weak view] in
            guard let self, serial == ticket else { return }
            if view?.session.playlist?.current != url || view?.session.entry?.failure != nil {
                result = "superseded"
                end()
            }
        }
        let forward = Opening58(origin: CACurrentMediaTime(), background: previous.background62,
                                resume: progress, tile: previous.tile, owner: url,
                                source: previous.source, clip: previous.clip, fill: previous.fill) { [weak self] done, time, _ in
            guard let self, serial == ticket, done else { return }
            result = time > 0 ? "presented" : "fallback"
            end()
        }
        last62 = forward
        opening = forward
        view.openScene(forward)
        return true
    }

    weak var waitingGrid61:Native55?
    func returnToGrid(view: ViewerView, folder: DirectFolderHost, url: URL) {
        firstReturnTime = nil
        let grid = folder.page.native55
        let document = grid?.superview ?? folder.container
        defer { forget62() }
        let key = originCard ?? url.path
        let returnID: String?
        if case .folder = folder.location, url.isFileURL, !PDFFile.matches(url), view.session.playlist?.current == url {
            returnID = BrowseTarget.location(for: url).select
        } else { returnID = nil }
        if let returnID {
            returnPage = folder.page
            folder.page.requestReturnCard(returnID)
        }
        if Flight59.enabled, let old = last62 {
            print("Reverse conditions", old.owner == url, old.background62 != nil,
                  originGrid62?.valid62(key) == true, view.window === document.window,
                  view.window?.frame.size == windowSize62, view.window?.backingScaleFactor == scale62,
                  view.session.playlist?.current == url, old.last62)
        }
        if let old=last62,old.owner==url,let grid=old.background62,
           let native=originGrid62,native.valid62(key),view.window===document.window,
           view.window?.frame.size==windowSize62, view.window?.backingScaleFactor==scale62,
           view.session.playlist?.current==url,old.last62>0,
           !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            startReturn(view, native, grid, old.tile, url, old.source, old.clip, old.fill, from: old.last62)
            return
        }
        // A step or a resize invalidates the old geometry. The browser can
        // restore the current identity as soon as its new layout is known.
        if let returnID {
            back = "restore"
            if !(last62?.owner == url && last62?.last62 == 0),
               view.session.entry?.url == url, view.session.image != nil,
               view.session.shownLayout == nil, !view.session.spreadRules(url).on,
               !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                pendingReturn = (returnID, url)
                waitingGrid61 = grid
                let ticket = serial
                // Listing and thumbnail work stay asynchronous. Bound the visual
                // hold; the page keeps the identity-based scroll request after it.
                // Replayed returns took up to 303 ms to first reverse presentation
                // (docs/bench/2026-12-20-continuous-navigation.md).
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                    guard let self, serial == ticket, pendingReturn != nil else { return }
                    end()
                }
            }
            return
        }
        if last62 != nil {back="restore";return}
        guard self.view == nil, visited == url, view.session.entry?.url == url,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let cover = (document.superview as? FolderPresentationView)?.layer ?? document.layer, document.window === view.window else { return }
        guard let grid, let target = grid.destination(key, in: view) else { back = "unavailable"; return }
        let ticket = serial
        self.view = view
        page = document
        returning61 = true
        (source, clip) = target
        guard animate(view, view.session.transform, reverse: true) else { back = "instant"; end(); return }
        back = "animated"
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.23
        fade.timingFunction = CAMediaTimingFunction(name:.easeInEaseOut)
        cover.add(fade, forKey: "gridBack")
        DispatchQueue.main.asyncAfter(deadline: .now()+0.24) { [weak self] in
            guard let self, serial == ticket else { return }
            end()
        }
    }

    private(set) var pendingReturn: (id: String, url: URL)?

    /// Use the texture and geometry from one prepared destination. Never
    /// combine a newly loaded thumbnail with a previous frame's hit map.
    func acceptDestination(_ frame: GridFrame61, scene: VisibleGrid60, native: Native55, view: ViewerView) -> Bool {
        guard let pending = pendingReturn else { return false }
        guard view.session.entry?.url == pending.url, view.session.shownLayout == nil,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              native.chapterPage === returnPage, view.session.playlist?.current == pending.url,
              view.window === native.window else {
            end()
            return false
        }
        waitingGrid61 = native
        guard abs(scene.top - native.topOffset) < 1,
              let hit = scene.hits.first(where: { $0.1 == pending.id }),
              returnPage?.currentCard(hit.0, pending.id) == true,
              let cell = scene.cells.first(where: { !$0.folder && $0.rect == hit.2 }),
              view.bounds.width > 0, view.bounds.height > 0 else {
            // A names-only or older layout can arrive before the target is
            // visible. Keep the request for the next confirmed destination.
            return true
        }
        guard let tile = frame.prepared.borrow(cell.key) else {
            // A thumbnail arrival or the bounded deadline wakes the grid.
            return true
        }
        let crop = hit.2.intersection(native.bounds)
        guard !crop.isEmpty else { end(); return false }
        func normalized(_ rect: CGRect) -> CGRect {
            let box = native.convert(rect, to: view), size = view.bounds.size
            return CGRect(x: box.minX / size.width, y: (size.height - box.maxY) / size.height,
                          width: box.width / size.width, height: box.height / size.height)
        }
        pendingReturn = nil
        startReturn(view, native, frame, tile, pending.url, normalized(hit.2), normalized(crop), cell.cover, from: 1)
        return true
    }

    private func startReturn(_ view: ViewerView, _ native: Native55, _ grid: GridFrame61,
                             _ tile: CardSurface58, _ url: URL, _ source: CGRect, _ clip: CGRect,
                             _ fill: Bool, from progress: Double) {
        let ticket = serial
        self.view = view
        returning61 = true
        waitingGrid61 = native
        let windowSize = view.window?.frame.size
        let scale = view.window?.backingScaleFactor
        back = "metal-running"
        let reverse = Opening58(origin: CACurrentMediaTime(), background: grid, reverse: progress,
                                tile: tile, owner: url, source: source, clip: clip, fill: fill) { [weak self] done, time, _ in
            guard let self, serial == ticket, returning61 else { return }
            guard self.view?.window?.frame.size == windowSize,
                  self.view?.window?.backingScaleFactor == scale,
                  self.view?.session.playlist?.current == url else {
                // A new viewport invalidates this frozen flight. The page
                // still reveals the current photo in the new layout.
                if self.view?.session.playlist?.current == url { end() } else { cancelReturn() }
                return
            }
            if time > 0, firstReturnTime == nil { firstReturnTime = time }
            guard done else { return }
            back = time > 0 ? "metal" : "fallback"
            if time > 0 {
                grid.presented(time)
                self.view?.finishReturn62(grid)
                opening?.trace?.finish()
                opening = nil
            }
            end()
        }
        opening = reverse
        view.openScene(reverse)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { [weak self] in
            guard let self, serial == ticket, returning61 else { return }
            back = "timeout"
            end()
        }
    }

    private func reveal(_ ticket: Int, _ transform: ViewTransform, _ url: URL) {
        guard let view, let cover = browserLayer ?? veil?.layer else { end(); return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            end()
            return
        }
        let reversible = view.session.shownLayout == nil && animate(view, transform, reverse: false)
        let direct = live != nil
        if !reversible { geometry = "fade" }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = reversible ? 0.25 : 0.16
        fade.timingFunction = CAMediaTimingFunction(name:.easeInEaseOut)
        fade.fillMode = .forwards
        fade.isRemovedOnCompletion = false
        cover.add(fade, forKey: "gridFade")
        DispatchQueue.main.asyncAfter(deadline: .now() + fade.duration) { [weak self] in
            guard let self, self.serial == ticket else { return }
            self.releaseCover()
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.28) { [weak self] in
            guard let self, self.serial == ticket else { return }
            // An early return must not jump to the final scale and replay the zoom.
            if reversible && direct && self.view?.session.entry?.url == url { visited = url }
            end()
        }
    }
    func end(caller: StaticString = #function) {
        if result == "awaiting" {
            if Flight59.enabled { print("Flight cancelled", caller) }
            result = "cancelled"
        }
        serial &+= 1
        visitStarted = false
        opening?.trace?.finish()
        if opening != nil {view?.openScene(nil);opening=nil}
        view?.zoomVisitChanged = nil
        view?.zoomPrepared = nil
        view?.zoomReceipt = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view?.layer?.removeAnimation(forKey:"zoomLab")
        raised?.zPosition = previousZ
        raised = nil
        if let mask, view?.layer?.mask === mask { view?.layer?.mask = nil }
        mask = nil
        browserLayer?.removeAnimation(forKey: "gridBack")
        releaseCover()
        CATransaction.commit()
        view = nil
        pendingReturn = nil
        if back == "metal-running" { back = "interrupted" }
        returning61=false
        waitingGrid61?.invalidateFrame()
        waitingGrid61=nil
    }
}
