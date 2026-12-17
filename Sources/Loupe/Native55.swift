import AppKit
import MetalKit
import LoupeRender
import WebKit
import HomeScreenWeb
import HomeScreenModel
import os

// No second viewport. Only visible card geometry and up to three resident JPEGs
// cross the boundary between two listings.
struct Motion56 {
    enum Route {
        case descend(CGRect)
        case ascend(String,[Cell55])
        case sideways(CGFloat)
        case layout([String:CGRect])
    }
    var route:Route
    var since=CACurrentMediaTime()
    var start:CFTimeInterval?
    var progress:CGFloat {
        guard let start else {return 0}
        let t=min(1,max(0,(CACurrentMediaTime()-start)/0.215))
        return t*t*(3-2*t)
    }
    static func slot(_ i:Int,in box:CGRect)->CGRect {
        let w=box.width/3
        if i==0 {return CGRect(x:box.minX,y:box.minY,width:box.width,height:box.height*0.72)}
        return CGRect(x:box.minX+CGFloat(i-1)*w,y:box.minY+box.height*0.72,width:w,height:box.height*0.28)
    }
    static func mix(_ a:CGRect,_ b:CGRect,_ t:CGFloat)->CGRect {
        CGRect(x:a.minX+(b.minX-a.minX)*t,y:a.minY+(b.minY-a.minY)*t,
               width:a.width+(b.width-a.width)*t,height:a.height+(b.height-a.height)*t)
    }
}

// A window owns one active folder viewport and the transition into its tiled Viewer.
// Only the bound page can release or update the surface.
@MainActor final class WindowScene55 {
    let transit = ZoomTransit()
    private weak var owner: WebFilePilot?
    private var surface: Native55?
    func grid(for page:WebFilePilot) -> Native55? { owner === page ? surface:nil }
    func detach(_ page:WebFilePilot) {
        guard owner === page else {return}
        surface?.off()
        surface=nil
        owner=nil
    }
    func present(_ page:WebFilePilot,_ payload:[String:Any],_ web:WKWebView)->Bool {
        if owner !== page {
            surface?.off()
            owner=page
            surface=Native55(page)
        }
        guard let surface, surface.configure(payload,web) else {detach(page);return false}
        return true
    }
}

private final class Canvas55: NSView {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    weak var grid: Native55?
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        grid?.pick(convert(e.locationInWindow,from:nil),e)
    }
    override func rightMouseDown(with e: NSEvent) { grid?.pick(convert(e.locationInWindow,from:nil),e) }
    override func keyDown(with e: NSEvent) {
        if grid?.key(e) != true { super.keyDown(with:e) }
    }
}

@MainActor final class Native55: NSView {
    override var isFlipped: Bool { true }
    private let scroller = NSScrollView()
    private let doc = Canvas55()
    private let owner61=UUID()
    private(set) var confirmed62:GridFrame61?
    func valid62(_ url:URL)->Bool {
        guard let page,gen==page.generation,abs(shownTop-topOffset)<1,
              let item=shown.first(where:{ $0.1==url.path }) else {return false}
        return page.matches55(item.0,item.1,String(url.path.hashValue))
    }
    private weak var viewer61:ViewerView?
    private let cutout61=CAShapeLayer()
    private var exposed61=CGRect.null
    private var lastPresentation61=0.0
    private var visibleObserver61:NSObjectProtocol?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let visibleObserver61 {NotificationCenter.default.removeObserver(visibleObserver61)}
        visibleObserver61=nil
        guard let window else {detach61();return}
        visibleObserver61=NotificationCenter.default.addObserver(
            forName:NSWindow.didChangeOcclusionStateNotification,object:window,queue:.main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.invalidateFrame() }
        }
    }
    private weak var masked61:CALayer?
    private func detach61() {
        confirmed62=nil
        viewer61?.removeGrid61(owner61)
        viewer61=nil
        if let masked61, masked61.mask === cutout61 {masked61.mask=nil}
        masked61=nil
        exposed61 = .null
        layer?.backgroundColor=NSColor(calibratedWhite:0.085,alpha:1).cgColor
    }
    private func expose61() {
        guard let layer,let web=page?.web.layer,web.mask==nil || web.mask === cutout61 else {return}
        let box=web.convert(layer.bounds,from:layer)
        guard box.intersects(web.bounds) else {return}
        if masked61 === web,web.mask === cutout61,exposed61==box,cutout61.frame==web.bounds {return}
        exposed61=box
        let path=CGMutablePath()
        path.addRect(web.bounds)
        path.addRect(box.intersection(web.bounds))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cutout61.frame=web.bounds
        cutout61.fillRule = .evenOdd
        cutout61.path=path
        web.mask=cutout61
        masked61=web
        layer.backgroundColor=nil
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
        if new.deletingLastPathComponent().path==old.deletingLastPathComponent().path {
            return Motion56(route:.sideways(old.lastPathComponent.localizedStandardCompare(new.lastPathComponent) == .orderedAscending ? 1:-1))
        }
        return nil
    }
    private func project(_ cells:inout [Cell55],_ ids:inout [(Int,String,CGRect)]) {
        guard var plan=motion else {return}
        if plan.start==nil {
            if CACurrentMediaTime()-plan.since>0.55 {motion=nil;return}
            plan.start=CACurrentMediaTime()
            played+=1
            motion=plan
        }
        let p=plan.progress
        guard p<1,!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {motion=nil;return}
        dirty=true
        let n=min(cells.count,ids.count)
        for i in 0..<n {
            let target=cells[i].rect
            var box=target
            switch plan.route {
            case .descend(let origin):
                if i<3 {
                    box=Motion56.mix(Motion56.slot(i,in:convert(origin,from:nil)),target,p)
                } else { cells[i].opacity=Float(p) }
            case .ascend:
                cells[i].opacity=Float(0.18+0.82*p)
            case .sideways(let sign):
                box=target.offsetBy(dx:sign*(1-p)*min(66,bounds.width*0.09),dy:0)
                cells[i].opacity=Float(0.25+0.75*p)
            case .layout(let previous):
                if let r=previous[ids[i].1] {box=Motion56.mix(r,target,p)}
                else {cells[i].opacity=Float(p)}
            }
            cells[i].rect=box
            ids[i].2=box
            let dx=box.minX-target.minX,dy=box.maxY-target.maxY
            cells[i].caption=cells[i].caption.offsetBy(dx:dx,dy:dy)
            cells[i].detailRect=cells[i].detailRect.offsetBy(dx:dx,dy:dy)
            if case .layout=plan.route {
                cells[i].plain=box.width<target.width*0.9
            } else {cells[i].plain=p<0.8}
        }
        if case .ascend(let id,let outgoing)=plan.route,
           let target=ids.first(where:{$0.1==id})?.2 {
            for (i,old) in outgoing.enumerated() {
                var c=old
                c.rect=Motion56.mix(convert(old.rect,from:nil),Motion56.slot(i,in:target),p)
                c.opacity=Float(1-p*p)
                c.plain=true;c.overlay=true
                cells.append(c)
            }
        }
    }
    private var previousSection:Bool?
    private var foldedTop:Double?
    private var statusPending=false
    private let heading=NSTextField(labelWithString:"")
    func jump() {scroll(previousSection==true ? 0:max(0,top+photoY-32));invalidateFrame()}

    private let atlas = Atlas55()
    private weak var page: WebFilePilot?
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
    private var square = false, captions = true, metadata = false
    private var pad = 0.0, top = 0.0, photoY = 0.0, extent = 0.0
    private struct Layout {
        var cols = 1, w = 1.0, h = 1.0, row = 1.0
        init(_ values: [Double]) {
            cols = Int(values[0]); w = values[1]; h = values[2]; row = values[3]
        }
    }
    private var photos = Layout([1,1,1,1]), dirs = Layout([1,1,1,1])
    private var mounted=false
    private var active: Bool { mounted && !paused && !isHidden }
    private(set) var frames = 0, ready = 0, memory = 0, skipped = 0
    private var gpuMS = 0.0, peakLag = 0.0, missing = 0, expected = 0, drawn = 0
    private let receipts = OSAllocatedUnfairLock(initialState: [Double]())
    private var path: (start:Double, from:Double, to:Double, duration:Double)?
    var topOffset: Double { scroller.contentView.bounds.minY }
    var report: [String:Any] {
        let times = receipts.withLock { $0 }
        return ["transitions":played,"moving":motion != nil,"mode":"RenderLoop61","total":total,"first":visible.first ?? -1,"n":visible.count,"ready":ready,"top":topOffset,
                "frames":frames,"shown":times.count,"gpu":gpuMS,"bytes":memory,"lag":abs(shownTop-topOffset),"peakLag":peakLag,"jpegFrames":jpegFrames,"missing":missing,"expected":expected,"drawn":drawn,
                "skipped":skipped,"busy":working,"link":display != nil,"width":bounds.width,"height":bounds.height,
                "gaps":zip(times,times.dropFirst()).map { ($1-$0)*1000 }.suffix(180).map{$0}]
    }
    init(_ page: WebFilePilot) {
        self.page = page
        super.init(frame:.zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(calibratedWhite:0.085,alpha:1).cgColor
        heading.font = .systemFont(ofSize:13,weight:.semibold)
        heading.textColor = .labelColor
        addSubview(heading)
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
    // The parked window already owns its last presented drawable. Leave the
    // aperture intact, stop demand, and release the snapshot and image textures.
    // Retain bounded caption masks for the first frame when the tab returns.
    private static weak var captionPark63: Native55?
    private(set) var frozen63=false
    func park63() {
        guard confirmed62 != nil, !isHidden, mounted, masked61?.mask === cutout61 else {
            pause(true)
            return
        }
        pause(false)
        frozen63=true
        viewer61?.removeGrid61(owner61)
        confirmed62=nil
        if let previous = Self.captionPark63, previous !== self {
            previous.atlas.clear()
        }
        Self.captionPark63 = self
        atlas.clear(keepingCaptions: true)
        lastWindow=[]
    }
    func pause(_ release: Bool) {
        motion=nil;recent=[]
        paused = true
        revision &+= 1
        path = nil
        stop()
        if release {
            if Self.captionPark63 === self { Self.captionPark63 = nil }
            frozen63=false; shown=[]; detach61(); isHidden = true; atlas.clear(); lastWindow=[]
        }
    }
    func expireHold() {
        let ticket=revision
        DispatchQueue.main.asyncAfter(deadline:.now()+0.18) { [weak self] in
            guard let self,revision==ticket,paused else {return}
            detach61()
            isHidden=true
            atlas.clear()
        }
    }
    func off() {
        pause(true)
        mounted=false; removeFromSuperview()
    }
    func configure(_ m: [String:Any], _ web: WKWebView) -> Bool {
        guard
              let box=m["box"] as? [Double], box.count == 4,
              let g=m["g"] as? [Double],g.count == 12, (box+g).allSatisfy({$0.isFinite && abs($0)<1000000000}),
              g[0]>=1,g[4]>=1,g[3]>0,g[7]>0,box[2]>1,box[3]>1,
              let page, let parent=web.superview else { return false }
        let reshaping = mounted && !paused && gen==page.generation && (abs(photos.w-g[1])>0.5 || abs(photos.h-g[2])>0.5 || abs(dirs.w-g[5])>0.5 || abs(dirs.h-g[6])>0.5)
        if frozen63 && (m["changed"] as? Bool == true || page.generation != gen && page.total55 != total) {
            pause(true)
        }
        if let pending=page.pending56 {
            motion=pending
            page.pending56=nil
        } else if reshaping && !shown.isEmpty && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            motion=Motion56(route:.layout(Dictionary(shown.map{($0.1,$0.2)},uniquingKeysWith:{a,_ in a})))
        }
        let oldTop = topOffset, oldFirst = visible.first
        let before = oldFirst.map { rect($0).minY-oldTop } ?? 0
        let initial = !mounted || m["changed"] as? Bool == true
        paused=true
        if superview !== parent { parent.addSubview(self,positioned:.above,relativeTo:web) }
        isHidden=false
        let area=CGRect(x:box[0],y:web.isFlipped ? box[1] : web.bounds.height-box[1]-box[3],width:box[2],height:box[3])
        frame=web.convert(area,to:parent)
        scroller.frame=bounds
        let oldFolded=first>0
        if m["changed"] as? Bool == true { foldedTop=nil;shown=[] }
        gen=page.generation
        if Self.captionPark63 === self { Self.captionPark63 = nil }
        frozen63=false
        mounted=true
        photos=Layout(Array(g[0...3])); dirs=Layout(Array(g[4...7]))
        pad=g[8];top=g[9];photoY=g[10];extent=max(bounds.height,g[11])
        total=page.total55;folders=page.count55;first=page.first55
        square=m["square"] as? Bool ?? false
        photoOverlay = m["photoOverlay"] as? Bool ?? false
        folderOverlay = m["folderOverlay"] as? Bool ?? false
        captions=m["captions"] as? Bool ?? true
        metadata=m["meta"] as? Bool ?? false
        doc.frame=CGRect(x:0,y:0,width:bounds.width,height:extent)
        var y=oldTop
        if initial || m["restore"] as? Bool == true { y=m["y"] as? Double ?? 0 }
        else if let oldFirst,oldFirst>=first,oldFirst<total { y=rect(oldFirst).minY-before }
        if !initial, oldFolded != (first>0), m["changed"] as? Bool != true {
            if first>0 {foldedTop=oldTop;y=0} else {y=foldedTop ?? 0;foldedTop=nil}
        }
        heading.stringValue=(total-folders==1 ? "Photo  " : "Photos  ")+String(total-folders)
        heading.isHidden=total<=folders
        previousSection=nil
        revision &+= 1;lastWindow=[];path=nil
        scroll(y)
        motionTop=topOffset
        paused=false
        invalidateFrame()
        return true
    }
    private func rect(_ i:Int) -> CGRect {
        let folder=i<folders, l=folder ? dirs : photos, n=folder ? i : i-folders
        return CGRect(x:pad+Double(n%l.cols)*(l.w+12),y:top+(folder ? 0:photoY)+Double(n/l.cols)*l.row,width:l.w,height:l.h)
    }
    private func indices(_ lo:Double,_ hi:Double) -> [Int] {
        var result:[Int]=[]
        func add(_ base:Int,_ count:Int,_ origin:Double,_ l:Layout) {
            let a=max(0,Int(floor((lo-origin)/l.row)))*l.cols
            let b=min(count,Int(ceil((hi-origin)/l.row))*l.cols)
            if b>a { result.append(contentsOf:(base+a)..<(base+b)) }
        }
        if first==0 { add(0,folders,top,dirs) }
        add(folders,total-folders,top+photoY,photos)
        return result
    }
    private func scroll(_ y:Double) {
        scroller.contentView.scroll(to:NSPoint(x:0,y:max(0,min(extent-bounds.height,y))))
        scroller.reflectScrolledClipView(scroller.contentView)
    }
    func seek(_ fraction:Double, seconds:Double=0) {
        let dest=max(0,extent-bounds.height)*fraction
        if seconds>0 { path=(CACurrentMediaTime(),topOffset,dest,seconds) }
        else { path=nil;scroll(dest) }
        invalidateFrame()
    }
    @objc private func changed() { if active { if motion != nil && abs(motionTop-topOffset)>0.5 {motion=nil; revision &+= 1};invalidateFrame() } }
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
        if let p=path {
            let t=min(1,(CACurrentMediaTime()-p.start)/p.duration)
            scroll(p.from+(p.to-p.from)*t)
            if t>=1 {path=nil}
        }
        if working { skipped+=1; return }
        if !dirty { if path==nil {stop()};return }
        dirty=false
        let y=topOffset, h=bounds.height, size=bounds.size
        let now=Array(indices(y,y+h).prefix(240))
        let prior=Set(now)
        let ahead=y>=shownTop ? indices(y+h,y+h*2) : indices(y-h,y).reversed().map{$0}
        let warm=Array(ahead.filter{!prior.contains($0)}.prefix(240-now.count))
        let soon=Set(warm)
        let extra=warm+indices(y-h,y+h*2).filter{!prior.contains($0) && !soon.contains($0)}
        let demand=now+extra.prefix(240-now.count)
        if demand != lastWindow || visible != now {
            lastWindow=Array(demand)
            visible=now
            page.demand55(lastWindow,now.count+warm.count,photos.w,dirs.w)
        }
        if let i=now.first {page.anchor55(i,y,rect(i).minY-y)}
        var cells=(now+warm).compactMap { i -> Cell55? in
            let box=rect(i).offsetBy(dx:0,dy:-y)
            guard var cell = page.cell55(i,box,showName:captions,meta:metadata,cover:square||i<folders) else { return nil }
            if captions && (cell.folder ? folderOverlay : photoOverlay) {
                cell.caption.origin.y = box.maxY - 21
                cell.detailRect.origin.y = box.maxY + 6
            }
            return cell
        }
        var ids=now.compactMap { i in page.id55(i).map { (i,$0,rect(i).offsetBy(dx:0,dy:-y)) } }
        if let motion,motion.start==nil, CACurrentMediaTime()-motion.since<0.08,
           cells.prefix(ids.count).allSatisfy({$0.jpeg==nil}) {dirty=true;return}
        project(&cells,&ids)
        let scene=VisibleGrid60(generation:gen, revision:revision, top:y, size:size,
                                scale:window.backingScaleFactor, cells:cells, hits:ids)
        working=true
        Task { @MainActor [weak self,atlas] in
            let result=await atlas.prepare(size:scene.size,scale:scene.scale,cells:scene.cells,text:true)
            guard let self else {return}
            self.working=false
            guard self.accepts(scene),let grid=result, let owner=page.labOwner,
                  owner.isShowingHome,let window=self.window,owner.viewerView.window === window else {return}
            if owner.zoomTransit.returning61 {owner.zoomTransit.waitingGrid61=self;return}
            // Keep a stationary drawable while the missing captions are built.
            // Scroll and layout motion still present the latest prepared geometry.
            if grid.hasDeferredText, self.attempts < max(12, min(48, scene.cells.count)), self.motion == nil, self.path == nil,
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
            viewer.grid61(GridFrame61(owner:self.owner61,prepared:grid,viewport:viewport,
                presented:{ [weak self] time in
                    guard let self, self.active, self.revision==ticket,
                          time>self.lastPresentation61 else {return}
                    self.lastPresentation61=time
                    self.confirmed62=GridFrame61(owner:self.owner61,prepared:grid,viewport:viewport,
                        presented:{_ in},gpu:{_ in})
                    self.atlas.accept(grid)
                    self.shown=hits
                    self.shownTop=offset
                    self.receipts.withLock { if $0.count>=600 {$0.removeFirst(300)};$0.append(time) }
                    self.expose61()
                },gpu:{ [weak self] ms in self?.gpuMS += ms }))
            self.record61(scene,grid,page)
        }
    }
    private func record61(_ scene:VisibleGrid60,_ grid:PreparedGrid60,_ page:WebFilePilot) {
            let drawCells=scene.cells,drawIDs=scene.hits,y=scene.top,h=scene.size.height
            let loaded=grid.readyCount,cost=grid.retainedBytes
            CATransaction.begin();CATransaction.setDisableActions(true)
            heading.frame=CGRect(x:pad,y:top+photoY-y-24,width:bounds.width-pad,height:19)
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
            jpegFrames+=drawCells.filter{!$0.overlay && $0.jpeg != nil && $0.rect.intersects(bounds)}.count
            missing+=max(0,wanted-loaded);expected=wanted;drawn+=wanted
            recent=Array(drawCells.prefix(min(3,drawIDs.count)))
            frames+=1; memory=cost; ready=loaded
            if grid.hasDeferredText ||
                loaded < drawCells.filter({ !$0.overlay && $0.jpeg != nil && $0.rect.intersects(bounds) }).count {
                retry61(drawCells.count)
            }
    }
    private func retry61(_ cellCount: Int) {
        guard attempts < max(12, min(48, cellCount)) else { return }
        attempts += 1
        dirty = true
    }
    func destination(_ key:String,web:WKWebView) -> [Double]? {
        guard let page, let (i,id,r)=shown.first(where: {page.matches55($0.0,$0.1,key)}) else {return nil}
        guard page.matches55(i,id,key) else {return nil}
        guard abs(shownTop-topOffset)<1 else {return nil}
        let full=convert(r,to:web), crop=convert(r.intersection(bounds),to:web)
        guard !crop.isEmpty else {return nil}
        return [full.minX,full.minY,full.width,full.height,crop.minX,crop.minY,crop.width,crop.height]
    }
    func borrow(_ key:String)->CardSurface58? {atlas.borrow(key)}
    func selectedRect(_ key:String)->CGRect? {shown.first{$0.1==key}?.2}
    func testPick(){
        if let n=shown.firstIndex(where:{$0.2.midY>0 && $0.2.midY<bounds.height}){activate(n,double:true)}
    }
    func activate(_ n:Int, double:Bool, flags:NSEvent.ModifierFlags = [], menu:Bool=false) {
        guard active, gen==page?.generation,shown.indices.contains(n) else {return}
        let (i,key,r)=shown[n]
        guard page?.id55(i)==key else {return}
        page?.pick55(i,r,cover:square,double:double,flags:flags,menu:menu)
    }
    func pick(_ point:CGPoint,_ event:NSEvent) {
        let p=CGPoint(x:point.x,y:point.y-topOffset)
        if let n=shown.firstIndex(where:{ item in
            let layout=item.0<folders ? dirs:photos
            var hit=item.2
            hit.size.height=max(hit.height,layout.row-10)
            return hit.contains(p)
        }) {
            activate(n,double:event.clickCount==2,flags:event.modifierFlags,menu:event.type == .rightMouseDown)
        }
    }
    func key(_ e:NSEvent)->Bool {
        guard let page else {return false}
        let i=page.primary55 ?? visible.first ?? 0
        if e.modifierFlags.contains(.command) && e.keyCode==126 {page.up55();return true}
        if e.keyCode==36 || (e.keyCode==125 && e.modifierFlags.contains(.command)),let n=shown.firstIndex(where:{$0.0==i}){activate(n,double:true);return true}
        let cols=i<folders ? dirs.cols : photos.cols
        guard let step=[123:-1,124:1,125:cols,126:-cols][Int(e.keyCode)] else {return false}
        let j=i+step
        if j>=first && j<total {
            let b=rect(j)
            if b.minY<topOffset || b.maxY>topOffset+bounds.height {scroll(b.minY)}
            page.select55(j); invalidateFrame()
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
