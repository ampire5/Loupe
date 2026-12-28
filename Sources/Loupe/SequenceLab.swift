import AppKit
import LoupeCore
import LoupeRender

@MainActor final class SequenceLab: NSView, PanelZoomTarget {
    private weak var viewer: ViewerView?
    private var plan = SequenceLabPlan(shots: [])
    private var indices = [URL:Int]()
    private(set) var directionSubjects = [String]()
    private(set) var tags = [String]()
    private(set) var multipleSets = false
    private var stages = [String]()
    private var detail = ContextSettings.Detail.balanced
    private var beats = [SequenceLabPlan.Beat]()
    // Playback keeps every phase. A quiet phase belongs to the preceding
    // manual stop. Index once per edit, never on each camera frame.
    struct ViewPositions: Sendable {
        let replayStart: Int?
        private let steps: [Int]

        init(_ pages: [SequenceLabPlan.Beat]) {
            replayStart = pages.firstIndex(where: \.replay)
            var step = 0
            steps = pages.enumerated().map { index, page in
                if index == 0 || page.replay != pages[index-1].replay { step = 1 }
                else if !page.quietStep { step += 1 }
                return step
            }
        }

        subscript(index: Int) -> ContextReadout {
            let start = replayStart ?? steps.count
            let replay = index >= start
            return ContextReadout(replay:replay,step:steps[index],total:steps[(replay ? steps.count : start)-1])
        }
    }
    private var positions = ViewPositions([])
    private var replayStart: Int? { positions.replayStart }
    private func install(_ pages: [SequenceLabPlan.Beat], positions: ViewPositions? = nil) {
        beats = pages
        self.positions = positions ?? ViewPositions(pages)
    }
    var review:DirectorReview? {
        guard !plan.shots.isEmpty else { return nil }
        let count = viewer?.session.playlist?.files.count ?? plan.shots.count
        let anchors = mode == 1 ? SequenceLabPlan.WindowSchedule(index:gridIndex,count:count,width:width).anchors : nil
        return DirectorReview(plan:plan,stages:stages,limit:limit,replay:replayWidth,anchors:anchors,cold:coldAnchors)
    }
    private var position = 0
    private var elapsed = 0.0
    private var enterFromEnd = false
    private var framing = [Int: CGRect]()
    private var maximumZoom = 2.0
    private var variation = 0
    private var preset: ZoomMode?
    private var preview: Task<Void,Never>? {
        didSet { if (preview == nil) != (oldValue == nil) { viewer?.transportChanged() } }
    }
    private var hold: (start:Double,elapsed:Double,rate:Double,span:Double)?
    private var route:SequenceLabPlan.CameraRoute?
    private var joinOrigin:MontageTile?
    private var routeStart = 0.0
    private var routeRate:Double {
        guard let route, beats.indices.contains(position) else { return 1 }
        guard route.minimum > 0 else { return 1 }
        let minimum = route.minimum * (viewer?.contextSettings.hold.factor ?? 1)
        return min(1,max(0.001,duration(position)-routeStart)/minimum)
    }
    private var readyForMotion = false
    // nil means no staged cut. Keep the old drawable until the whole
    // composition can be submitted, including the optional native patch.
    private var stagedAnimation:Bool?
    private var failedQuality = Set<Int>()
    private var continuous = false
    private(set) var playing = false {
        didSet { if oldValue != playing { viewer?.transportChanged() } }
    }
    func readout(at now: Double, panels: Int) -> MontageReadout {
        guard beats.indices.contains(position), readyForMotion, !loading else {
            return .init(playing: playing, panels: panels)
        }
        let phase = hold.map { $0.elapsed + max(0, now - $0.start) * $0.rate } ?? elapsed
        return .init(playing: playing, panels: panels, elapsed: phase,
                     span: hold?.span ?? duration(position), rate: hold?.rate ?? routeRate * tuning.speed / tuning.dwell,
                     advancing: playing && preview != nil)
    }
    // Remain in manual control across asynchronous anchor loads. Flow is a
    // playback preference, not a command to restart on every wheel tick.
    private var manualTravel = false {
        didSet {
            if !manualTravel {
                stepDurationMS = nil
                stepCadence = .init()
            }
        }
    }
    // A notch is a discrete cut request even when automatic playback stays paused.
    private var manualStepTransition = false
    private var preciseTravel = 0.0
    private var width = 7
    private var mode = 1
    private var anchor: URL?
    private var gridIndex = 0
    private var listingID: UUID?
    private var coldAnchors = Set<Int>()
    private var includesReplay = false
    private var playReplayWhenReady = false
    private var replayWidth: Int? { includesReplay || playReplayWhenReady ? width : nil }
    var timelineLead: Int? {
        guard mode == 2, listingID == viewer?.session.playlist?.listingID else { return nil }
        guard displayedURL != nil else { return nil }
        return plan.shots[beats[position].lead].gridNumber-1
    }
    var displayedURL: URL? {
        guard presented, beats.indices.contains(position) else { return nil }
        return plan.shots[beats[position].lead].url
    }
    private var scripts = SequenceLabPlan.WindowScript()
    // Retain one preceding metadata batch for a reversal across the
    // boundary. Never keep decoded images here.
    private var restoreStoryURL: URL?
    private var previousShots = [SequenceLabPlan.Shot]()
    #if DEBUG
    var displayedTiles: [MontageTile] { geometry.keys.sorted().compactMap { geometry[$0] } }
    #endif
    private var previousPanels = [MontageTile]()
    private var previousTiles = [URL:MontageTile]()
    private var previousLayout = SequenceLabPlan.Layout.standard
    private var loading = false
    private var indexing: Task<Void,Never>?
    private var work: Task<Void,Never>?
    // Eight slots and at most two upcoming sources. See the wheel benchmark
    // in docs/bench/2026-12-22-montage.md for the measured working set.
    nonisolated private static let lookahead = 2
    private static let imageLimit = 8 + lookahead
    private var images = [Int: TiledImage]()
    private var indexedStamps = [URL:FileStamp]()
    private var running = [Int:Task<Void,Never>]()
    private var waiting = [Request]()
    private var nativeRequest:NativeRequest?
    private var regionTask:Task<Void,Never>?
    private var nativePatch:(request:NativeRequest,image:TiledImage,source:CGRect)?
    private func cancelQuality() {
        stageRegion(nil,visible:false)
        for task in running.values { task.cancel() }
        running.removeAll()
        waiting.removeAll()
        pendingQuality.removeAll()
    }
    private var workingSpace = CGColorSpace(name:CGColorSpace.sRGB)!
    private var sourceSizes = [URL:CGSize]()
    private var sharp = [Int:TiledImage]()
    #if DEBUG
    static func motionTexture(_ url:URL,edge:Int) async -> TiledImage? {
        await decoded(url,edge:edge,resident:nil)?.0
    }

    static func measureDecodes(_ files:[URL]) async throws {
        guard files.count >= 8 else { throw CocoaError(.fileReadUnknown) }
        for count in [1,3,8] {
            let start = CACurrentMediaTime()
            var keep = [TiledImage]()
            let jobs = (0..<count).map { i in
                Request(id:i,url:files[i],edge:count == 1 ? 1920 : count == 8 ? 2304 : [3379,6221,6221][i])
            }
            await batch(jobs) { _,image,_ in keep.append(image) }
            guard keep.count == count else { throw CocoaError(.fileReadCorruptFile) }
            print("decoded",count,"ms",Int((CACurrentMediaTime()-start)*1000))
        }
    }
    private var auditingCuts = false
    // Exercise the real decode, retention and lookahead paths without a window.
    func auditCuts(_ script:[SequenceLabPlan.Beat], plan:SequenceLabPlan, path:[Int]) async throws -> [Int] {
        auditingCuts = true
        self.plan = plan
        install(script)
        readyForMotion = true
        defer { close(); auditingCuts = false }
        let size = plan.screenPixels ?? plan.viewport
        var misses = [Int]()
        for step in path where script.indices.contains(step) {
            warm?.cancel()
            direction = step >= position ? 1 : -1
            position = step
            let beat = script[step]
            let slots = pageSlots(beat,ids:beat.panels,layout:beat.layout,size:size)
            var tiles = [MontageTile]()
            for (j,key) in beat.panels.enumerated() {
                let id = SequenceLabPlan.source(key)
                if images[id] == nil {
                    guard let (image,_) = await Self.decoded(plan.shots[id].url,edge:1920,resident:nil) else {
                        throw CocoaError(.fileReadUnknown)
                    }
                    images[id] = image
                }
                let unit = CGRect(x:0,y:0,width:1,height:1)
                tiles.append(MontageTile(rect:slots[j],source:beat.pageCrops[key] ?? unit))
            }
            geometry = Dictionary(zip(beat.panels,tiles),uniquingKeysWith:{ first,_ in first })
            let start = CACurrentMediaTime()
            let retained = sharp.mapValues { max($0.grid.imageSize.width,$0.grid.imageSize.height) }
            refine(ids:beat.panels,tiles:tiles)
            let requests = pendingQuality.map { [$0.id+1,$0.edge] }
            misses.append(requests.count)
            prefetch()
            while !pendingQuality.isEmpty && CACurrentMediaTime()-start < 8 {
                try await Task.sleep(for:.milliseconds(5))
            }
            print("CUT",step+1,"resident",retained.map { [$0.key+1,$0.value] }.sorted { $0[0]<$1[0] },
                  "requests",requests,"ms",Int((CACurrentMediaTime()-start)*1000))
            try await Task.sleep(for:.milliseconds(1200))
        }
        return misses
    }

    // Simulate an archive that becomes unreadable after the navigation pass.
    func auditStagePreview(_ view:ViewerView, url:URL, preview:TiledImage, onSubmit:() throws -> Void) async throws -> Int {
        auditingCuts = true
        defer { auditingCuts = false }
        viewer = view
        plan = SequenceLabPlan(shots:[.init(url:url,tags:[],focus:nil,pace:1,gridNumber:1)])
        install([.init(lead:0,panels:[0],seconds:1,chapter:"")])
        images[0] = preview
        loading = false
        beginStaging(false)
        let deadline = ContinuousClock.now + .seconds(3)
        while submitted == nil && !pendingQuality.isEmpty && ContinuousClock.now < deadline {
            try await Task.sleep(for:.milliseconds(5))
        }
        if submitted != nil { try onSubmit() }
        while !pendingQuality.isEmpty && ContinuousClock.now < deadline { try await Task.sleep(for:.milliseconds(5)) }
        return (sharp[0] ?? images[0])?.grid.imageSize.width ?? 0
    }

    var auditPending:Int { pendingQuality.count }
    var auditNative:String {
        guard beats.indices.contains(position),let request = regionRequest(beats[position]) else { return "none" }
        return nativePatch?.request == request ? "ready" : "waiting"
    }
    var auditFrame:MontageFrame? { submitted?.frame }
    func auditOverlayDrag(_ drag:()->Void) -> Bool {
        guard beats.indices.contains(position), beats[position].panels.count == 2,
              bounds.height > 0 else { return false }
        let saved = beats[position]
        defer {
            beats[position] = saved
            framing.removeAll()
            drawBeat(animated:false)
        }
        var page = saved
        page.spread = .init(aspect:bounds.width/bounds.height,
                            boxes:[CGRect(x:0,y:0,width:1,height:1),CGRect(x:0,y:0,width:0.31,height:0.37)],
                            crops:[:],mask:34,reason:"")
        page.layout = .framing
        page.pageCrops = [:]
        beats[position] = page
        drawBeat(animated:false)
        guard let start = auditFrame, start.layoutMask == 34, start.panels.count == 2 else { return false }
        drag()
        guard let end = auditFrame, end.layoutMask == start.layoutMask,
              end.panels.map(\.rect) == start.panels.map(\.rect),
              end.panels[1] == start.panels[1] else { return false }
        let a = start.panels[0].source, b = end.panels[0].source
        return a != b && abs(a.width*b.height-b.width*a.height) < 0.0001
    }
    // Use real decoded pixels with deterministic neutral subject metadata.
    func auditCameraSetup() {
        pause()
        let id = beats[position].lead
        var shots = plan.shots
        shots[id].subjects = ["ball":CGRect(x:0.31,y:0.38,width:0.12,height:0.16)]
        shots[id].attention = ["ball":1]
        plan = SequenceLabPlan(shots:shots,direction:.init(enabled:true))
        var single = SequenceLabPlan.Beat(lead:id,panels:[id],seconds:5,chapter:"Test")
        single.originalFrames = [id]
        single.directedFraming = true
        install([single])
        position = 0
        elapsed = 0
        show(transition:false)
    }

    var auditIndexing: Task<Void,Never>? { indexing }
    var auditLoading: Bool { loading }
    var auditPosition: Int { position }
    var auditElapsed: Double { elapsed }
    var auditStepState:String {
        "index \(position) loading \(loading) ready \(readyForMotion) staging \(stagedAnimation != nil) pending \(pendingQuality.count) running \(running.count) failed \(failedQuality.count) patch \(auditNative)"
    }
    var auditAtEnd:Bool { position == beats.count-1 }
    var auditReady:Bool { readyForMotion && stagedAnimation == nil }
    var auditRetained:Int { sharp.values.reduce(0){ $0 + $1.byteCount } }
    var displayedLeadWidth: Int { beats.indices.contains(position) ? (sharp[beats[position].lead] ?? images[beats[position].lead])?.availableSize.width ?? 0 : 0 }
    #endif
    private var proxies = Set<Int>()
    private var detailHistory = SequenceLabPlan.DetailHistory()
    private var nativeProbe:Task<Void,Never>?

    // Probe borrowed original or half-size and finer textures. A late result can inform a future
    // stop but never redraws or edits the running timeline.
    private func inspectNative(_ ids:[Int]) {
        guard nativeProbe == nil, canLoadPanels, readyForMotion, !loading else { return }
        var batch = [(URL,TiledImage,CGSize,[CGRect])]()
        for id in ids where plan.shots.indices.contains(id) {
            let shot = plan.shots[id]
            if let measured = viewer?.eventIndex.native[shot.url] {
                detailHistory.samples[shot.url] = measured
                continue
            }
            guard !shot.lenses.isEmpty || !shot.subjects.isEmpty,
                  let size = shot.nativeSize ?? sourceSizes[shot.url],
                  let image = [sharp[id],images[id]].compactMap({ $0 }).first(where:{
                      let available = $0.availableSize
                      return max(available.width,available.height)*2 >= Int(max(size.width,size.height))
                  }) else { continue }
            let available = image.availableSize
            if detailHistory.samples[shot.url] != nil,
               available.width != Int(size.width) || available.height != Int(size.height) { continue }
            batch.append((shot.url,image,size,shot.probeTargets))
            if batch.count == Self.lookahead { break }
        }
        guard !batch.isEmpty else { return }
        nativeProbe = Task(priority:.utility) { [weak self,batch] in
            defer { if !Task.isCancelled { self?.nativeProbe = nil } }
            for (url,image,size,targets) in batch {
                guard !Task.isCancelled, self?.canLoadPanels == true else { return }
                if let losses = await NativeDetail.shared.losses(image,native:size,targets:targets,allowReduced:true),
                   !Task.isCancelled {
                    let measured = zip(targets,losses).filter { $0.1.sampleScale == 1 || $0.1.signal == .soft }
                    self?.detailHistory.samples[url] = measured
                    if losses.first?.sampleScale == 1 { self?.viewer?.eventIndex.native[url] = measured }
                }
            }
        }
    }
    private var deferredWarm = false
    private var deferredRefinement = false
    private var maskRequest:Task<Void,Never>?
    private var warm: Task<Void,Never>?
    // The forecast changes on every step. A blocking ImageIO call cannot
    // stop mid-decode. Keep useful requests across changes of forecast.
    private final class Flight {
        let request:Request
        let promotion = DecodePool.Promotion(pool:Decoder.pool)
        let task:Task<(TiledImage,CGSize?)?,Never>
        init(_ request:Request,resident:Resident?) {
            self.request = request
            task = Task(priority:.utility) { [promotion] in
                guard !Task.isCancelled else { return nil }
                // Avoid App Nap halfway through a cut. Only a visible
                // request can promote the flight to the reserved lane.
                let activity = ProcessInfo.processInfo.beginActivity(options:.userInitiatedAllowingIdleSystemSleep,
                                                                      reason:"Prepare next director panel")
                defer { ProcessInfo.processInfo.endActivity(activity) }
                return await SequenceLab.decoded(request.url,edge:request.edge,resident:resident,promotion:promotion)
            }
        }
    }
    private var flights = [Int:Flight]()
    private func retainFlights(_ ids:Set<Int>) {
        for (id,flight) in flights where !ids.contains(id) {
            flight.task.cancel()
            flights[id] = nil
        }
    }

    private func startFlight(_ request:Request) -> Flight {
        if let active = flights[request.id] { return active }
        let active = Flight(request,resident:resident)
        flights[request.id] = active
        return active
    }

    private var pendingRingOffset = 0
    private var stepCadence = PhotoTransitionPolicy.Cadence()
    private(set) var stepDurationMS: Int?
    private var pendingStep = 0
    private var preparationNotice:Task<Void,Never>?

    // A held drawable can otherwise look like an ignored navigation key.
    private func preparing(_ label:String) {
        preparationNotice?.cancel()
        preparationNotice = Task { [weak self] in
            try? await Task.sleep(for:.seconds(1))
            guard !Task.isCancelled, let self, canLoadPanels else { return }
            viewer?.onToast?(label)
        }
    }

    nonisolated static func resolveSteps(_ offset:Int,from position:Int,count:Int) -> (index:Int,remainder:Int) {
        let target = min(max(0,position+offset),max(0,count-1))
        return (target,offset-(target-position))
    }
    nonisolated static func readableSteps(_ offset:Int,from position:Int,in pages:[SequenceLabPlan.Beat]) -> (index:Int,remainder:Int) {
        var index = position, left = offset
        let stride = offset.signum()
        while left != 0 && pages.indices.contains(index+stride) {
            index += stride
            if !pages[index].quietStep { left -= stride }
        }
        return (index,left)
    }
    private var pendingTravel = 0.0
    private var geometry = [Int: MontageTile]()
    var displayedFrame: MontageFrame? { submitted?.frame }
    private var submitted:(frame:MontageFrame,sources:[Int],urls:[URL],owner:URL)?
    private var submittedKeys = [Int]()

    // Texture completion is not an editing event. Keep even the resolved
    // panel exclusions, masks, camera phase and manual framing verbatim.
    var singleScale:CGFloat? {
        guard let submitted, submitted.frame.panels.count == 1, let tile = submitted.frame.panels.first,
              let id = submitted.sources.first, plan.shots.indices.contains(id),
              let width = plan.shots[id].nativeSize?.width, width > 0, tile.source.width > 0 else { return nil }
        return tile.rect.width/(tile.source.width*width)
    }

    func maskLabel(_ panel:Int,count:Int) -> String {
        guard let submitted, submitted.sources.indices.contains(panel),
              plan.shots.indices.contains(submitted.sources[panel]) else { return "–" }
        let shot = plan.shots[submitted.sources[panel]]
        if shot.instances == nil { return "\(count) preview" }
        return shot.silhouette.isEmpty ? "\(count) unassigned" : "\(count) linked"
    }

    func annotate(_ frame:inout MontageFrame) {
        guard let submitted, beats.indices.contains(position), submittedKeys.count == frame.panels.count,
              submitted.frame.panels.count == frame.panels.count else { return }
        let beat = beats[position]
        for (j,key) in submittedKeys.enumerated() {
            let id = SequenceLabPlan.source(key), shot = plan.shots[id]
            let pick = beat.choices[id] ?? 0
            let target = beat.matched[key] ?? (beat.inspection && j > 0 && shot.lenses.indices.contains(pick)
                ? shot.lenses[pick] : shot.interaction ?? shot.focus)
            frame.panels[j].diagnosticCrop = submitted.frame.panels[j].source
            frame.panels[j].diagnosticBoxes = shot.previewRegions
            frame.panels[j].diagnosticTarget = target
            frame.panels[j].subjectPreview = shot.instances
        }
    }

    func leadScale(_ owner: URL, frame: MontageFrame) -> CGFloat? {
        guard let submitted, submitted.owner == owner else { return nil }
        var scale: CGFloat?
        for (i, id) in submitted.sources.enumerated() where submitted.urls[i] == owner {
            guard plan.shots.indices.contains(id), frame.panels.indices.contains(i),
                  frame.panels[i].source == submitted.frame.panels[i].source,
                  let size = plan.shots[id].nativeSize ?? sourceSizes[owner] else { continue }
            let tile = frame.panels[i]
            if let value = tile.projectedScale(size) { scale = max(scale ?? 0, value) }
        }
        return scale
    }

    func hasWholeSource(_ index: Int, tile: MontageTile) -> Bool {
        guard let submitted, submitted.frame.panels.indices.contains(index) else { return false }
        return submitted.frame.panels[index].source == tile.source
    }

    func refreshTextures() {
        guard readyForMotion, !loading, let submitted else { return }
        var images = submitted.sources.compactMap { sharp[$0] ?? self.images[$0] }
        guard images.count == submitted.sources.count else { return }
        var frame = submitted.frame
        bindRegion(&frame,&images,urls:submitted.urls)
        viewer?.presentContext(self,frame:frame,images:images,urls:submitted.urls,
                               owner:submitted.owner,direction:direction,animated:false)
    }
    private var direction = 1
    private(set) var presented = false
    private var tuning = MontageTuning()
    private var reversedLayout = false
    private var limit = 0
    private let progress = CALayer()

    func start(_ view: ViewerView, list: Playlist, mode: Int) {
        viewer = view
        // Bind one RGB working space for the lifetime of this canvas.
        // The layer follows the lead pyramid. All foreign profiles must be
        // converted before the renderer can sample multiple sources.
        if let entry = view.session.entry, !entry.pyramidIsSeeded, entry.url == list.current,
           let space = entry.pyramid?.colorSpace, space.model == .rgb, space.supportsOutput {
            workingSpace = space
        }
        self.mode = mode
        includesReplay = view.contextSettings.bestMoments
        if mode == 2 { restoreStoryURL = list.current }
        width = view.contextSettings.width
        stages = view.contextSettings.stages
        detail = view.contextSettings.planningDetail
        let options = view.montageOptions
        tuning = options.tuning
        reversedLayout = options.flipped
        limit = options.panels == 1 ? 0 : options.panels
        anchor = list.current
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = true
        progress.backgroundColor = NSColor.systemTeal.cgColor
        progress.zPosition = 11
        layer?.addSublayer(progress)
        load(list)
    }

    func profileChanged() {
        guard let list = viewer?.session.playlist else { return }
        if mode == 2, beats.indices.contains(position) { restoreStoryURL = plan.shots[beats[position].lead].url }
        previousShots = []
        load(list,invalidateAnalysis:true)
    }

    private var plannedAspect:CGFloat = 0
    private var resizeStop:(url:URL,index:Int,count:Int)?

    // Replan once on a committed display transition, never during the
    // animation, texture refinement or ordinary scrolling.
    func displayChanged() {
        guard let list = viewer?.session.playlist, bounds.width > 0, bounds.height > 0,
              abs(bounds.width/bounds.height-plannedAspect) > 0.005 else { return }
        if mode == 2, beats.indices.contains(position), !loading {
            plannedAspect = bounds.width/bounds.height
            plan.screenPixels = convertToBacking(bounds).size
            updateProjection()
            recompose(position,elapsed)
        } else {
            if mode == 1, !loading, beats.indices.contains(position) {
                resizeStop = (list.current,position,beats.count)
            }
            load(list)
        }
    }

    private var staleAnalysis = false
    func analysisChanged() { staleAnalysis = true }

    private func load(_ list: Playlist, invalidateAnalysis:Bool = false) {
        maskRequest?.cancel()
        retainFlights([])
        previousStep = nil
        pacedSteps = false
        cancelQuality()
        nativeProbe?.cancel()
        nativeProbe = nil
        if listingID != list.listingID || invalidateAnalysis { detailHistory = .init() }
        guard let view = viewer else { return }
        stopClock()
        stagedAnimation = nil
        failedQuality.removeAll()
        readyForMotion = false
        warm?.cancel()
        work?.cancel()
        indexing?.cancel()
        loading = true
        preparing("Planning sequence…")
        syncPlayback()
        if listingID != list.listingID || invalidateAnalysis { coldAnchors.removeAll() }
        listingID = list.listingID
        gridIndex = list.index
        let sharedTask = view.eventIndex.prepare(list,viewer:view)
        let available = view.eventIndex.snapshot
        let schedule = SequenceLabPlan.WindowSchedule(index:list.index,count:list.files.count,width:width)
        let range = mode == 1 ? schedule.metadata : list.files.indices
        let projection = bounds.size
        let windowed = mode == 1
        let options = view.contextSettings
        let tasteProfile = (view.window?.windowController as? ViewerWindowController)?.directorProfileName
        let zoomGuard = view.detailLimit
        let knownDetail = view.eventIndex.native
        let coldVisits = Set(schedule.anchors.compactMap { coldAnchors.contains($0+1) ? $0+1 : nil })
        let priorStamps = indexedStamps
        let retained = windowed && !invalidateAnalysis && !staleAnalysis ? (previousShots + plan.shots).filter {
            priorStamps[$0.url] == list.stamps[$0.url]
        } : []
        staleAnalysis = false
        let cap = limit, magnification = tuning.zoom, closeUps = view.montageOptions.addsCloseUps
        let preference = view.montageOptions.preferCloseUps
        var localRules = view.session.zoomRules(list.current)
        localRules.composition.sceneContext = localRules.composition.sceneContext && view.montageOptions.context
        let rules = localRules, store = view.session.thumbnails
        let camera = view.cinematicConfiguration
        let setup = rules.detector == nil ? nil : Settings.shared.config.detectorSetup
        let registration = view.session.catalogRegistration
        let pixels = window != nil && !bounds.isEmpty ? convertToBacking(bounds).size : view.session.transform.viewSize
        let viewport = CGSize(width:max(1,pixels.width),height:max(1,pixels.height))
        plannedAspect = viewport.width/viewport.height
        maximumZoom = max(1,camera.maximumFitScale)
        indexing = Task(priority: .userInitiated) { @concurrent [weak self] in
            guard !Task.isCancelled else { return }
            var plan: SequenceLabPlan
            if !windowed {
                guard await registration?.wait() != false, !Task.isCancelled,
                      let snapshot = await sharedTask.value, !Task.isCancelled,
                      let story = try? await snapshot.story(store:store), !Task.isCancelled else {
                    await self?.loadFailed(); return
                }
                plan = story
            } else if let available {
                guard let local = try? await available.window(range,store:store), !Task.isCancelled else {
                    await self?.loadFailed(); return
                }
                plan = local
            } else {
                // A cold window must never wait for the end of a long set.
                let pinned = Dictionary(retained.map { ($0.url,$0) },uniquingKeysWith:{ _,current in current })
                guard await registration?.wait() != false else { await self?.loadFailed(); return }
                guard !Task.isCancelled, let local = try? await SequenceLabPlan.index(list,range:range,store:store,rules:rules,
                    setup:setup,maximum:camera.maximumFitScale,intensity:camera.intensity,viewport:viewport,pinned:pinned),
                    !Task.isCancelled else { await self?.loadFailed(); return }
                plan = local
            }
            #if DEBUG
            if windowed && CommandLine.arguments.contains("--photo-transition-bench") &&
                CommandLine.arguments.contains("--wide-window") {
                var fixtures = plan.shots
                for i in fixtures.indices {
                    let number = fixtures[i].gridNumber
                    fixtures[i].subjects = ["ball":CGRect(x:0.05+0.10*Double(number%7),y:0.25,width:0.20,height:0.25)]
                }
                plan = SequenceLabPlan(shots:fixtures)
            }
            #endif
            let tags = Set(plan.shots.flatMap(\.tags)).sorted()
            var keys = Set<String>()
            for shot in plan.shots {
                keys.formUnion(shot.subjects.keys)
                keys.formUnion(shot.closeSubjects.keys)
            }
            var map = [URL:Int]()
            for (i,shot) in plan.shots.enumerated() { map[shot.url] = i }
            var prepared = SequenceLabPlan.WindowScript()
            plan.prepareQuality(zoomGuard,samples:knownDetail)
            plan.direction = options.activeDirection
            plan.plannedHold = options.hold
            if let tasteProfile, plan.direction != nil {
                plan.taste = DirectorTaste.load(tasteProfile,mode:options.mode)
            }
            plan.editorial = options.referenceDirector != true
            plan.coverage = options.coverage
            plan.closeRate = options.closeRate
            plan.nativeRate = options.nativeRate
            plan.mix = options.mix
            plan.accent = options.accent
            plan.emphasis = camera.emphasis
            plan.prefersDetail = closeUps && (preference ?? (camera.emphasis == .detail))
            plan.allowsCloseUps = closeUps
            plan.screenPixels = viewport
            plan.viewport = projection.width > 0 && projection.height > 0 ? projection : viewport
            plan.zoom = max(1,camera.maximumFitScale)*magnification
            if windowed {
                guard let script = try? await plan.windowScript(anchors:schedule.anchors,width:options.width,
                    limit:cap,detail:options.planningDetail,coldAnchors:coldVisits) else { await self?.loadFailed(); return }
                prepared = script
            }
            let multiple = !windowed && plan.spansFolders
            await self?.ready(plan, map, tags, keys.sorted(), prepared, multiple, list.stamps)
        }
    }

    private func loadFailed() {
        guard !Task.isCancelled else { return }
        loading = false
        apply([], positions:ViewPositions([]))
    }

    private func ready(_ result: SequenceLabPlan, _ map: [URL:Int], _ names: [String], _ subjects:[String], _ prepared: SequenceLabPlan.WindowScript, _ multiple:Bool, _ stamps:[URL:FileStamp]) {
        guard !Task.isCancelled else { return }
        loading = false
        indexing = nil
        scripts = prepared
        // A shifted neighborhood reuses local indices for different files.
        // Retain only images whose source is still present.
        func remap(_ id:Int) -> Int? {
            let url = plan.shots[id].url
            return indexedStamps[url] == stamps[url] ? map[url] : nil
        }
        func retained(_ old:[Int:TiledImage]) -> [Int:TiledImage] {
            var kept = [Int:TiledImage]()
            for (id,image) in old { if let updated = remap(id) { kept[updated] = image } }
            return kept
        }
        proxies = Set(proxies.compactMap { remap($0) })
        images = retained(images)
        sharp = retained(sharp)
        sourceSizes = sourceSizes.filter { map[$0.key] != nil && indexedStamps[$0.key] == stamps[$0.key] }
        indexedStamps = stamps
        if mode == 1 { previousShots = plan.emphasis == result.emphasis && plan.zoom == result.zoom ? plan.shots : [] }
        plan = result
        updateProjection()
        indices = map
        multipleSets = multiple
        directionSubjects = subjects
        tags = names
        viewer?.contextOptionsChanged?()
        rebuild()
    }

    func sync(_ list: Playlist?) {
        syncPlayback()
        if let list, listingID != list.listingID {
            if mode == 2 {
                let prior = anchor == list.current ? restoreStoryURL ?? displayedURL : nil
                restoreStoryURL = prior ?? list.current
            }
            anchor = list.current
            load(list,invalidateAnalysis:true)
            return
        }
        guard anchor != list?.current else {
            if deferredRefinement, canLoadPanels, stagedAnimation != nil, readyForMotion, beats.indices.contains(position) {
                deferredRefinement = false
                stageRegion(regionRequest(beats[position]),visible:true)
                finishStaging()
            }
            if deferredRefinement, canLoadPanels, readyForMotion, !loading, beats.indices.contains(position), let submitted {
                deferredRefinement = false
                stageRegion(regionRequest(beats[position]),visible:true)
                refine(ids:submittedKeys,tiles:submitted.frame.panels)
                prefetch()
            }
            // Session updates publish newly resident pyramid levels. Stop a
            // competing refinement as soon as the borrowed level is sufficient.
            if readyForMotion, beats.indices.contains(position), let id = list.flatMap({ indices[$0.current] }) {
                inspectNative([id])
            }
            guard readyForMotion, !pendingQuality.isEmpty else { return }
            let complete = pendingQuality.filter { job in
                guard let size = (sharp[job.id] ?? images[job.id]).map({ qualitySize($0) }) else { return false }
                return max(size.width,size.height) >= job.edge-1
            }
            guard !complete.isEmpty else { return }
            pendingQuality.removeAll { complete.contains($0) }
            waiting.removeAll { complete.contains($0) }
            for job in complete { running.removeValue(forKey:job.id)?.cancel() }
            refreshTextures()
            pumpQuality()
            finishStaging()
            return
        }
        guard let list, list.current.isFileURL,
              Playlist.imageExtensions.contains(list.current.pathExtension.lowercased()) else {
            viewer?.setPhotoContext(0,remember:false)
            return
        }
        if mode == 2 {
            // A selection in the same listing is a seek, not an exit from Story.
            // Never send the previous timeline lead back to the session here.
            anchor = list.current
            gridIndex = list.index
            pendingStep = 0
            pendingRingOffset = 0
            pendingTravel = 0
            pause()
            if !loading, indexing == nil, let i = indices[list.current],
               let stop = beats.firstIndex(where:{ $0.lead == i && !$0.inspection && !$0.replay }) {
                position = stop
                elapsed = 0
                show(transition:false)
            } else {
                restoreStoryURL = list.current
                if !loading { rebuild() }
            }
            return
        }
        enterFromEnd = list.index < gridIndex
        direction = enterFromEnd ? -1 : 1
        gridIndex = list.index
        anchor = list.current
        playing = continuous && !manualTravel
        if loading || indices[list.current].flatMap({ scripts[$0] }) == nil {
            load(list)
        } else { rebuild() }
    }

    private func updateProjection() {
        if bounds.width > 0 && bounds.height > 0 { plan.viewport = bounds.size }
        plan.zoom = maximumZoom * tuning.zoom
    }

    private func rebuild() {
        updateProjection()
        stopClock()
        stagedAnimation = nil
        failedQuality.removeAll()
        readyForMotion = false
        warm?.cancel()
        work?.cancel()
        position = 0
        elapsed = 0
        install([])
        if mode == 1, let anchor, let i = indices[anchor] {
            var pages = scripts[i] ?? []
            // An unfinished set scan must not reframe a previously seen stop.
            let number = plan.shots[i].gridNumber
            if plan.events.isEmpty, let snapshot = viewer?.eventIndex.snapshot {
                plan.events = snapshot.plan.events
            }
            if let event = plan.events[number], !coldAnchors.contains(number) {
                plan.directEvent(event,at:i,steps:&pages,limit:limit,detail:detail)
            } else { coldAnchors.insert(number) }
            install(pages)
            if enterFromEnd { position = max(0,beats.count-1) }
            enterFromEnd = false
            if let stop = resizeStop, stop.url == anchor, !beats.isEmpty {
                position = stop.index > 0 && stop.index == stop.count-1 ? beats.count-1 : min(stop.index,beats.count-1)
            }
            resizeStop = nil
            show()
        } else if mode == 2 {
            indexing?.cancel()
            indexing = Task(priority: .userInitiated) { @concurrent [weak self, plan, stages, limit, detail, replayWidth] in
                let result = plan.timeline(stages: stages, limit: limit, detail:detail,replayWidth:replayWidth)
                if !Task.isCancelled { await self?.apply(result, positions:ViewPositions(result)) }
            }
        } else {
            preparationNotice?.cancel()
            viewer?.onToast?("No local photo · Select Single")
            needsLayout = true
        }
    }
    private func apply(_ result: [SequenceLabPlan.Beat], positions: ViewPositions,
                       resumeAt: (index:Int,time:Double)? = nil) {
        guard !Task.isCancelled else { return }
        indexing = nil
        install(result, positions:positions)
        if let resumeAt {
            position = max(0,min(resumeAt.index,result.count-1))
            elapsed = result.isEmpty ? 0 : min(resumeAt.time,duration(position))
        }
        if playReplayWhenReady {
            playReplayWhenReady = false
            restoreStoryURL = nil
            if let first = replayStart {
                position = first
                playing = viewer?.contextMotionAllowed == true
                viewer?.onSmartZoomChanged?()
            }
        } else if let url = restoreStoryURL {
            restoreStoryURL = nil
            let selected = beats.firstIndex { !$0.inspection && plan.shots[$0.lead].url == url }
            position = selected ?? beats.firstIndex { plan.shots[$0.lead].url == anchor } ?? 0
        }
        if beats.isEmpty {
            pendingRingOffset = 0
            pendingStep = 0
            pendingTravel = 0
            viewer?.clearContextFrame(self)
            pause()
            preparationNotice?.cancel()
            viewer?.onToast?("No matching photos")
            needsLayout = true
        } else { show() }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(_ settings: ContextSettings) {
        includesReplay = settings.bestMoments
        let editing = plan.plannedHold != settings.hold || plan.direction != settings.activeDirection || plan.editorial != (settings.referenceDirector != true) || plan.coverage != settings.coverage || plan.mix != settings.mix || plan.accent != settings.accent
            || plan.closeRate != settings.closeRate || plan.nativeRate != settings.nativeRate
        if let viewer { plan.zoomGuard = viewer.detailLimit }
        plan.plannedHold = settings.hold
        plan.direction = settings.activeDirection
        plan.editorial = settings.referenceDirector != true
        plan.coverage = settings.coverage
        plan.closeRate = settings.closeRate
        plan.nativeRate = settings.nativeRate
        let resize = width != settings.width || detail != settings.planningDetail || editing
        plan.mix = settings.mix
        plan.accent = settings.accent
        let changedThemes = stages != settings.stages
        if resize || changedThemes { detailHistory.resetEdit() }
        width = settings.width
        detail = settings.planningDetail
        stages = settings.stages
        if resize && (mode == 1 || loading), let list = viewer?.session.playlist { load(list); return }
        guard !loading else { return }
        if mode == 2 && !changedThemes && beats.indices.contains(position) {
            pause()
            recompose(position,elapsed)
        } else { rebuild() }
    }

    func update(_ options: MontageOptions, profileChanged:Bool = false) {
        let zoomChanged = options.tuning.zoom != tuning.zoom
        tuning = options.tuning
        reversedLayout = options.flipped
        updateProjection()
        let newLimit = options.panels == 1 ? 0 : options.panels
        let prefer = options.prefersDetail(plan.emphasis)
        let changed = newLimit != limit || options.addsCloseUps != plan.allowsCloseUps || prefer != plan.prefersDetail
        if changed || zoomChanged { detailHistory.resetEdit() }
        plan.prefersDetail = prefer
        plan.allowsCloseUps = options.addsCloseUps
        limit = newLimit
        // Apply all options before starting the single replacement load. A retained
        // plan is still visible during loading but cannot replace the pending one.
        if profileChanged {
            self.profileChanged()
        } else if mode == 1 || loading, changed || zoomChanged, let list = viewer?.session.playlist {
            load(list)
        } else if !loading && changed && !plan.shots.isEmpty {
            recompose(position,elapsed)
        } else { drawBeat(animated:false) }
    }

    private func recompose(_ previous: Int, _ time: Double) {
        indexing?.cancel()
        let oldLead = beats.indices.contains(previous) ? beats[previous].lead : nil
        let wasReplay = beats.indices.contains(previous) && beats[previous].replay
        indexing = Task(priority: .userInitiated) { @concurrent [weak self, plan, stages, limit, detail, replayWidth] in
            let result = plan.timeline(stages: stages, limit: limit, detail:detail,replayWidth:replayWidth)
            let positions = ViewPositions(result)
            let target = result.firstIndex { $0.lead == oldLead && !$0.inspection && $0.replay == wasReplay }
                ?? result.firstIndex { $0.lead == oldLead && !$0.inspection }
            await self?.apply(result,positions:positions,resumeAt:(target ?? previous,time))
        }
    }

    func syncPlayback() {
        let flow = viewer?.contextCinemaEnabled == true && viewer?.montageOptions.flow == true
        guard continuous != flow else {
            if viewer?.contextCinemaEnabled != true && playing { pause() }
            return
        }
        continuous = flow
        if flow && mode == 1 { resume() } else { pause() }
    }

    private func stopClock() {
        hold = nil
        preview?.cancel()
        preview = nil
    }

    func pause() {
        // A static frame sleeps until its cut. Account for time already
        // spent holding when the user grabs the timeline mid-shot.
        if let hold {
            elapsed = min(hold.span,hold.elapsed+(CACurrentMediaTime()-hold.start)*hold.rate)
        }
        stopClock()
        guard playing else { return }
        playing = false
        viewer?.endContextPhrase()
        viewer?.onSmartZoomChanged?()
    }

    private func duration(_ i:Int) -> Double {
        let beat = beats[i]
        if beat.replay { return beat.seconds }
        let config = viewer?.photoTransitionConfiguration
        let entry = config?.style == .instant ? 0 : Double(config?.durationMS ?? 0)/1000
        return plan.readingTime(beat,story:mode == 2,hold:viewer?.contextSettings.hold ?? .normal,
                                pause:Double(viewer?.cinematicConfiguration.pauseMS ?? 0)/1000,entry:entry)
    }

    func playHighlights() {
        guard mode == 2 else { return }
        pause()
        manualTravel = false
        if let start = replayStart {
            position = start
            elapsed = 0
            direction = 1
            playing = viewer?.contextMotionAllowed == true
            viewer?.onSmartZoomChanged?()
            show(transition:false)
        } else {
            playReplayWhenReady = true
            if !loading { rebuild() }
        }
    }

    func togglePreview() {
        guard viewer?.contextCinemaEnabled == true else { pause(); return }
        if playing { pause(); drawBeat(animated:false) }
        else if mode == 2, position == beats.count-1, beats.indices.contains(position), elapsed >= duration(position) {
            manualTravel = false
            position = 0
            elapsed = 0
            playing = true
            viewer?.onSmartZoomChanged?()
            direction = 1
            show()
        } else { resume() }
    }

    func scrub(_ seconds:Double) {
        takeManualControl()
        seek(seconds * tuning.speed / tuning.dwell, wrapping:continuous && mode == 1)
    }

    func resume(velocity:Double = 1) {
        guard viewer?.contextMotionAllowed == true else { return }
        manualTravel = false
        if !playing {
            playing = true
            viewer?.onSmartZoomChanged?()
        }
        guard readyForMotion, stagedAnimation == nil, !loading, beats.indices.contains(position), preview == nil else { return }
        let span = duration(position)
        let beat = beats[position]
        if elapsed >= span { elapsed = 0; route = nil; drawBeat(animated:false) }
        let motion = viewer?.contextSettings.cameraMotion ?? .explore
        if route == nil, beat.directedFraming, !beat.replay, preset == nil, framing[beat.lead] == nil,
           let submitted, submitted.sources == [beat.lead], let tile = submitted.frame.panels.first {
            let shot = plan.shots[beat.lead]
            if let image = shot.nativeSize ?? sourceSizes[shot.url] {
                routeStart = elapsed
                route = plan.cameraRoute(beat,from:tile.source,pixels:tile.rect.size,image:image,motion:motion) {
                    detailHistory.reading(grid:shot.gridNumber,step:position,url:shot.url,target:$0)
                }
                if route != nil { refine(ids:submittedKeys,tiles:submitted.frame.panels) }
            }
        }
        let legacy = !beat.directedFraming && (mode == 2 || beat.destination != nil)
        let moving = (route?.minimum ?? 0) > 0 || legacy || (beat.replay && beat.cameraTarget != nil) || velocity != 1
        // Stretch only an actual move. Keep the edit clock in its original
        // units so seeking and pause/resume use the same timeline.
        let rate = routeRate
        let start = CACurrentMediaTime()
        if !moving { hold = (start,elapsed,tuning.speed/tuning.dwell,span) }
        var previous = 0.0
        preview = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                guard window?.occlusionState.contains(.visible) == true, !isHiddenOrHasHiddenAncestor,
                      viewer?.contextMotionAllowed == true, viewer?.isCovered() == false else { pause(); return }
                let t = CACurrentMediaTime()-start
                let time = t+(velocity-1)*0.22*(1-exp(-t/0.22))
                elapsed = min(span,max(0,elapsed + (time-previous)*rate*tuning.speed/tuning.dwell))
                previous = time
                if elapsed >= span {
                    hold = nil
                    guard (continuous && !beats[position].replay) || (mode == 2 && position+1 < beats.count) else {
                        pause(); drawBeat(animated:false); return
                    }
                    // Only manual navigation changes the grid anchor.
                    if beats.count == 1 {
                        // A solitary composition has no cut to hide a reset.
                        pause()
                        drawBeat(animated:false)
                        return
                    }
                    elapsed = 0
                    direction = 1
                    let next = (position+1)%beats.count
                    let same = next > position && beats[next].lead == beat.lead && submitted?.sources == [beat.lead]
                    let origin = same && preset == nil && framing.isEmpty ? submitted?.frame.panels.first : nil
                    position = next
                    show(origin:origin)
                    return
                }
                if moving { drawBeat(animated:false,refining:true) }
                let delay = moving ? 0.016 : (span-elapsed)*tuning.dwell/tuning.speed
                try? await Task.sleep(for:.seconds(delay))
            }
        }
    }

    func newLayout() {
        pause()
        variation += 1
        reversedLayout.toggle()
        framing.removeAll()
        drawBeat(animated: true)
    }

    func jumpToBoundary(last: Bool) -> Bool {
        guard mode == 2 else { return false }
        guard !beats.isEmpty else { return true }
        pause()
        position = last ? beats.count-1 : 0
        elapsed = last ? duration(position) : 0
        show()
        return true
    }

    private func takeManualControl(stepping: Bool = false) {
        // A discrete step needs the last presented frame as its transition source.
        if !stepping && (!manualTravel || manualStepTransition) { viewer?.interruptContextTransition() }
        manualTravel = true
        manualStepTransition = stepping
        pause()
    }

    func ringStep(_ direction: Int, at time: TimeInterval) {
        discreteStep(direction, at:time, ring:true)
    }

    // Manual cuts follow input cadence, including reversals. A long editorial
    // phrase belongs to playback and must not run across successive notches.
    func discreteStep(_ direction:Int, at time:TimeInterval, repeated:Bool = false, ring:Bool = false) {
        takeManualControl(stepping:true)
        if let config = viewer?.photoTransitionConfiguration {
            let rapid = stepCadence.record(at:time > 0 ? time : ProcessInfo.processInfo.systemUptime,
                direction:direction, debounceMS:config.debounceMS, resumeMS:config.resumeMS, ring:ring)
            stepDurationMS = rapid || repeated ? 0 : stepCadence.durationMS(limit:config.durationMS)
        }
        guard ring else { advanceStep(direction); return }
        guard loading || (beats.isEmpty && indexing != nil) else {
            advanceStep(direction)
            return
        }
        if mode == 1 {
            // The new window has no usable beats yet. Move its playlist anchor
            // now instead of replaying a stray step when preparation finishes.
            pendingStep = 0
            viewer?.session.go(by:direction)
        } else {
            // While the story is being indexed, remember one net displacement.
            // Opposite reports cancel and the finished timeline draws only once.
            pendingStep = 0
            pendingRingOffset += direction
        }
    }

    func step(_ direction: Int, manual:Bool = false, animateStep:Bool = true) {
        if manual { takeManualControl(stepping:animateStep) }
        else { manualTravel = false; pause() }
        stepDurationMS = nil
        stepCadence = .init()
        advanceStep(direction)
    }

    private var previousStep:TimeInterval?
    private var pacedSteps = false

    // Keep the scan debounce for bursts. A sustained navigation cadence
    // needs the entire interval for ImageIO (director-coverage.md).
    nonisolated static func pacedInterval(_ interval:TimeInterval) -> Bool {
        (0.180...1.5).contains(interval)
    }

    private func advanceStep(_ direction: Int) {
        let now = CACurrentMediaTime()
        pacedSteps = previousStep.map { Self.pacedInterval(now-$0) } ?? false
        previousStep = now
        if loading || (beats.isEmpty && indexing != nil) {
            pendingRingOffset = 0
            pendingStep += direction.signum()
            preparing("Planning sequence…  \(pendingStep > 0 ? "+" : "")\(pendingStep)")
            return
        }
        guard !beats.isEmpty, direction != 0 else { return }
        self.direction = direction.signum()
        let move = Self.readableSteps(self.direction,from:position,in:beats)
        let next = move.index
        if move.remainder == 0 {
            if mode == 1 { playing = continuous && !manualTravel }
            position = next
            // Land on the readable part of a cut. Continuous input can seek
            // back into the handoff, including the first instant of the shot.
            elapsed = mode == 2 ? duration(next) * 0.5 : 0
            show()
        } else if mode == 1 {
            viewer?.session.go(by: direction.signum())
            if continuous && !manualTravel { resume() }
        } else {
            elapsed = direction > 0 ? duration(position) : 0
            drawBeat(animated: false)
        }
    }

    func travel(_ points: Double, began: Bool) {
        takeManualControl()
        if began { preciseTravel = 0 }
        preciseTravel += points
        if mode == 2 {
            seek(points / 145 * tuning.speed / tuning.dwell)
        } else if abs(preciseTravel) >= 55 {
            step(preciseTravel > 0 ? 1 : -1,manual:true,animateStep:false)
            preciseTravel.formTruncatingRemainder(dividingBy: 55)
        }
    }

    // Keep the exact projected tile, including automatic face protection,
    // as the starting transform for manual zoom. All coordinates are pixels.
    private func panel(at point: CGPoint) -> (Int, MontageTile, URL, ViewTransform)? {
        guard !loading, beats.indices.contains(position), let viewer else { return nil }
        let hit: Int?
        if previousLayout.customSpread, let spread = beats[position].spread {
            hit = beats[position].panels.last(where:{ id in
                guard let rect = geometry[id]?.rect else { return false }
                guard let index = beats[position].panels.firstIndex(of:id) else { return false }
                if index == 1, spread.matteCrop != nil, let matte = spread.matte, let crop = geometry[id]?.source {
                    let x = crop.minX+(point.x-rect.minX)/rect.width*crop.width
                    let y = crop.minY+(point.y-rect.minY)/rect.height*crop.height
                    return rect.contains(point) && matte.contains(CGPoint(x:x,y:y))
                }
                return index == 0 ? rect.contains(point) : spread.contains(point,in:rect,index:index)
            })
        } else if previousLayout == .diagonal || previousLayout == .arc {
            let size = viewer.session.transform.viewSize
            let x = (point.x/size.width-0.5)*(reversedLayout ? -1.0 : 1.0)
            let y = point.y/size.height-0.5
            let offset = previousLayout == .arc ? 0.055-0.44*y*y : y*0.12
            hit = x+offset >= 0 ? beats[position].lead : beats[position].panels.last
        } else if previousLayout == .lens || previousLayout == .rounded,
                  let id = beats[position].panels.last, let cell = geometry[id]?.rect {
            hit = previousLayout.contains(point,in:cell) ? id : beats[position].lead
        } else {
            hit = beats[position].panels.last(where:{ geometry[$0]?.rect.contains(point) == true })
        }
        guard let id = hit else { return nil }
        return panel(id:id)
    }

    private func panel(id:Int) -> (Int, MontageTile, URL, ViewTransform)? {
        guard let viewer, let tile = geometry[id] else { return nil }
        let source = SequenceLabPlan.source(id)
        guard plan.shots.indices.contains(source), let image = images[source] else { return nil }
        let size = image.grid.imageSize
        let view = ViewTransform(imageSize:plan.shots[source].nativeSize ?? sourceSizes[plan.shots[source].url] ?? CGSize(width:CGFloat(size.width),height:CGFloat(size.height)),
                                 viewSize:viewer.session.transform.viewSize)
        return (id,tile,plan.shots[source].url,view)
    }

    func holdComposition() { pause() }

    func zoomPanel(at point: CGPoint) -> (MontageTile,URL,ViewTransform)? {
        guard let (_,tile,url,view) = panel(at:point) else { return nil }
        return (tile,url,view)
    }

    func setCanvas(_ view: ViewTransform) {
        pause()
        submitted?.frame.canvas = view
        refreshTextures()
    }

    func adjust(at point: CGPoint, delta: CGPoint = .zero, factor: CGFloat = 1) {
        guard let (id,tile,_,view) = panel(at:point) else { return }
        pause()
        var projection = MontageFrame(panels:[tile],softness:0,curved:false)
        projection.adjust(at:point,delta:delta,factor:factor,view:view)
        // A manual gesture owns the already submitted composition. Re-running
        // layout here could reintroduce a rejected insert or move the seam.
        guard let index = submittedKeys.firstIndex(of:id), var frozen = submitted,
              frozen.frame.panels.indices.contains(index), frozen.frame.panels[index] == tile else { return }
        var adjusted = projection.panels[0]
        adjusted.boundary = tile.boundary
        framing[id] = adjusted.source
        geometry[id] = adjusted
        frozen.frame.panels[index] = adjusted
        frozen.frame.entry.removeAll()
        submitted = frozen
        previousTiles[frozen.urls[index]] = adjusted
        refreshTextures()
        refine(ids:submittedKeys,tiles:frozen.frame.panels)
    }

    func setZoom(_ value: ZoomMode) {
        pause()
        framing.removeAll()
        preset = value
        drawBeat(animated: false)
    }
    func toggleFit() { setZoom(preset == .fit ? .actual(1) : .fit) }

    func seek(_ delta: Double, wrapping:Bool = false) {
        if loading || (beats.isEmpty && indexing != nil) { pendingTravel += delta; return }
        guard beats.indices.contains(position) else { return }
        let old = position
        elapsed += delta
        if wrapping && (elapsed < 0 || elapsed >= duration(position)) {
            let total = beats.indices.reduce(0.0) { $0 + duration($1) }
            elapsed += (0..<position).reduce(0.0) { $0 + duration($1) }
            elapsed.formTruncatingRemainder(dividingBy:total)
            if elapsed < 0 { elapsed += total }
            position = 0
        }
        while elapsed < 0 && position > 0 {
            position -= 1
            elapsed += duration(position)
        }
        while position+1 < beats.count && elapsed >= duration(position) {
            elapsed -= duration(position)
            position += 1
        }
        elapsed = max(0,min(elapsed,duration(position)))
        if old != position {
            direction = old < position ? 1 : -1
            show(transition:mode == 2 && abs(position-old) == 1)
        }
        else { drawBeat(animated: false) }
    }

    private var framingSize = CGSize.zero
    override func layout() {
        super.layout()
        if bounds.size != framingSize {
            route = nil
            framingSize = bounds.size
            framing.removeAll()
        }
        drawBeat(animated: false)
    }
    private func prepareGuard(_ viewer:ViewerView,refresh:Bool) {
        let page = beats[position]
        let slots = pageSlots(page,ids:page.panels,layout:page.layout,size:convertToBacking(bounds).size)
        detailHistory.prepare(&beats[position],step:position,shots:plan.shots,slots:slots,
                              limit:viewer.detailLimit,refresh:refresh)
    }

    func refreshZoomGuard(refreshSamples:Bool = true) {
        if let viewer { plan.zoomGuard = viewer.detailLimit }
        guard readyForMotion, !loading, beats.indices.contains(position), let viewer, !bounds.isEmpty else { return }
        let restart = playing
        if restart { pause() }
        route = nil
        prepareGuard(viewer,refresh:refreshSamples)
        stageRegion(regionRequest(beats[position]),visible:true)
        drawBeat(animated:false)
        if restart { resume() }
    }

    func refreshReport() { if readyForMotion { drawBeat(animated:false) } }

    func close() {
        preparationNotice?.cancel()
        stagedAnimation = nil
        readyForMotion = false
        maskRequest?.cancel()
        viewer?.session.setContextSources([],space:nil)
        retainFlights([])
        cancelQuality()
        nativeProbe?.cancel()
        nativeProbe = nil
        sharp.removeAll()
        pause()
        indexing?.cancel()
        warm?.cancel()
        work?.cancel()
        removeFromSuperview()
    }
    nonisolated private static let decoder = Decoder()
    // See docs/bench/2026-12-22-montage.md for the measured three- and
    // eight-source batches. One pool bounds blocking work across windows.
    nonisolated private static let workerCount = min(3,max(1,Machine.physicalCores/4))
    private struct Request: Equatable, Sendable {
        let id:Int
        let url:URL
        let edge:Int
    }
    private var pendingQuality = [Request]()

    // A weak cache backing can disappear between this check and the
    // render thread. A new cut needs a retained level of its own.
    private func qualitySize(_ image:TiledImage) -> PixelSize {
        stagedAnimation == nil ? image.availableSize : image.grid.imageSize
    }

    private struct Resident: Sendable {
        let cache: ImageCache<MetalPyramidLoader>
        let stamps: [URL:FileStamp]
        let space: CGColorSpace

        func texture(_ url:URL, edge:Int) async -> (TiledImage,CGSize)? {
            guard !Task.isCancelled, let entry = await cache.entry(url),
                  let stamp = entry.sourceStamp, stamps[url] == nil || stamps[url] == stamp,
                  !entry.pyramidIsSeeded, entry.info?.orientation == .up,
                  let image = entry.pyramid, image.colorSpace == space,
                  let finest = image.finestResidentLevel else { return nil }
            let size = image.grid.levelSize(finest)
            let available = min(edge,max(size.width,size.height))
            guard let snapshot = image.snapshot(maxEdge:available), !snapshot.hasAlpha else { return nil }
            #if DEBUG
            if CommandLine.arguments.contains("--context-resolution") {
                print("resident texture",snapshot.grid.imageSize.width)
            }
            #endif
            let native = image.grid.imageSize
            return (snapshot,CGSize(width:native.width,height:native.height))
        }

        func bytes(_ url:URL) async -> Data? {
            let stamp: FileStamp?
            if let listed = stamps[url] { stamp = listed }
            else { stamp = await cache.entry(url)?.sourceStamp }
            guard let stamp, let data = await cache.cachedBytes(url,stamp:stamp),
                  data.count == stamp.size else { return nil }
            #if DEBUG
            if CommandLine.arguments.contains("--context-resolution") { print("resident bytes",data.count) }
            #endif
            return data
        }
    }

    private var resident: Resident? {
        guard let session = viewer?.session else { return nil }
        return Resident(cache:session.cache,stamps:session.playlist?.stamps ?? [:],space:workingSpace)
    }

    private static func batch(_ jobs:[Request], resident:Resident? = nil,
                              receive: @MainActor (Int,TiledImage,CGSize?) -> Void) async {
        await withTaskGroup(of:(Int,Int,TiledImage?,CGSize?).self) { group in
            var next = 0
            func submit(_ lane:Int, to group:inout TaskGroup<(Int,Int,TiledImage?,CGSize?)>) {
                guard next < jobs.count, !Task.isCancelled else { return }
                let job = jobs[next], decoder = Self.decoder
                next += 1
                group.addTask {
                    guard !Task.isCancelled, let (pixels,native) = await decoder.read(job.url,edge:job.edge,resident:resident),
                          !Task.isCancelled else { return (lane,job.id,nil,nil) }
                    let image = try? await TiledImage.make(from:pixels)
                    return (lane,job.id,image,native)
                }
            }
            for lane in 0..<workerCount { submit(lane,to:&group) }
            for await (lane,id,image,native) in group {
                guard !Task.isCancelled else { group.cancelAll(); break }
                if let image { receive(id,image,native) }
                submit(lane,to:&group)
            }
        }
    }
    private struct Decoder: Sendable {
        // Blocking codec and file calls run on dispatch workers. One slot
        // stays available to visible work when prefetch is in progress.
        nonisolated static let pool = DecodePool(slots:SequenceLab.workerCount,reserved:1)
        func read(_ url: URL, edge:Int = 1920, resident:Resident? = nil, coldDelay:Int = 0, foreground:Bool = true, navigation:Bool = true,
                  promotion:DecodePool.Promotion? = nil) async -> (DecodedImage,CGSize?)? {
            guard !Task.isCancelled else { return nil }
            // Keep the user-requested decode responsive through an AppKit
            // occlusion change. A shared flight scopes its own activity.
            let activity = foreground && url.pathExtension.lowercased() == "jxl"
                ? ProcessInfo.processInfo.beginActivity(options:.userInitiatedAllowingIdleSystemSleep,
                                                        reason:"Prepare visible JPEG XL panel") : nil
            defer { if let activity { ProcessInfo.processInfo.endActivity(activity) } }
            var bytes = await resident?.bytes(url)
            if bytes == nil && coldDelay > 0 {
                do { try await Task.sleep(for:.milliseconds(coldDelay)) } catch { return nil }
                bytes = await resident?.bytes(url)
            }
            guard !Task.isCancelled else { return nil }
            return try? await Self.pool.runCancellable(forCurrent:foreground,rank:edge,promotion:promotion) { [bytes] cancellation in
                autoreleasepool {
                    Self.decode(url,edge:edge,bytes:bytes,space:resident?.space,navigation:navigation && coldDelay == 0,
                                cancellation:cancellation)
                }
            }
        }
        // Archive member URLs are catalog keys. Resolve them on the decode
        // worker only on a cache miss. Ordinary files can still stream via ImageIO.
        static func sourceBytes(_ url: URL, cached: Data?) throws -> Data? {
            if let cached { return cached }
            guard ArchivePath.isArchiveEntryOnDisk(url) else { return nil }
            return try ArchiveReader.shared.read(url).data
        }

        private static func decode(_ url:URL,edge:Int,bytes cached:Data?,space:CGColorSpace?,navigation:Bool,
                                   cancellation:DecodePool.Cancellation) -> (DecodedImage,CGSize?)? {
            let bytes: Data?
            do { bytes = try sourceBytes(url,cached:cached) }
            catch { return nil }
            guard !cancellation.isCancelled else { return nil }
            // The navigation pass only needs a screen preview. For large
            // JPEG XL sources use the embedded 1:8 level before refinement.
            if navigation, edge <= 1920, url.pathExtension.lowercased() == "jxl", JXLSetting.shared.options.dcPreview,
               let data = bytes ?? (try? Data(contentsOf:url,options:.mappedIfSafe)), !cancellation.isCancelled {
                let decoder = JXLDecoder(role:.other)
                if let info = try? decoder.probe(data), info.orientation == .up,
                   (1920*7...1920*8).contains(max(info.pixelSize.width,info.pixelSize.height)),
                   !cancellation.isCancelled, let preview = try? decoder.firstLook(data,info:info),
                   edge == 1920 || max(preview.image.pixelSize.width,preview.image.pixelSize.height) >= edge,
                   !cancellation.isCancelled, let pixels = converted(preview.image,space:space) {
                    return (pixels,CGSize(width:info.pixelSize.width,height:info.pixelSize.height))
                }
            }
            guard !cancellation.isCancelled, let src = bytes.flatMap({ CGImageSourceCreateWithData($0 as CFData,nil) })
                    ?? CGImageSourceCreateWithURL(url as CFURL,nil) else { return nil }
            guard !cancellation.isCancelled, let image = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: edge,
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary), !cancellation.isCancelled else { return nil }
            guard let pixels = Self.convert(image,space:space), !cancellation.isCancelled else { return nil }
            var native: CGSize?
            if let info = CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [CFString:Any],
               let width = info[kCGImagePropertyPixelWidth] as? Int,
               let height = info[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 {
                let swapped = (info[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
                native = swapped ? CGSize(width:height,height:width) : CGSize(width:width,height:height)
            }
            return (pixels,native)
        }
        nonisolated static func converted(_ pixels:DecodedImage,space:CGColorSpace?) -> DecodedImage? {
            guard !pixels.hasAlphaChannel else { return nil }
            if let space, pixels.colorSpace == space { return pixels }
            guard let context = CGContext(data:pixels.buffer.bytes,width:pixels.pixelSize.width,
                  height:pixels.pixelSize.height,bitsPerComponent:8,bytesPerRow:pixels.bytesPerRow,
                  space:pixels.colorSpace,bitmapInfo:CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue),
                  let cg = context.makeImage() else { return nil }
            return convert(cg,space:space)
        }

        nonisolated static func convert(_ image: CGImage, space: CGColorSpace?) -> DecodedImage? {
            // All slots in one Metal pass share the output transfer curve.
            // Apply EXIF once above and normalize embedded profiles here.
            let size = PixelSize(width:image.width,height:image.height)
            let row = DecodedImage.bytesPerRow(width:size.width)
            guard let space = space ?? CGColorSpace(name:CGColorSpace.sRGB),
                  let buffer = try? PageAlignedBuffer(minimumLength:row*size.height),
                  let context = CGContext(data:buffer.bytes,width:size.width,height:size.height,
                      bitsPerComponent:8,bytesPerRow:row,space:space,
                      bitmapInfo:CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue)
            else { return nil }
            context.draw(image,in:CGRect(x:0,y:0,width:size.width,height:size.height))
            return DecodedImage(pixelSize:size,bytesPerRow:row,buffer:buffer,colorSpace:space,hasAlphaChannel:false)
        }
    }

    // Speculative tasks are already running. Use the normal bounded preview
    // batch for the other sources before joining them. Only retry failed flights.
    static func loadPanels<Pending>(missing:[Int], incoming:[(Int,Pending)],
                                    load:@MainActor ([Int]) async -> Void, join:@MainActor (Int,Pending) async -> Bool) async {
        let pending = Set(incoming.map { $0.0 })
        let independent = missing.filter { !pending.contains($0) }
        if !Task.isCancelled, !independent.isEmpty { await load(independent) }
        var retry = [Int]()
        for (id,active) in incoming {
            guard !Task.isCancelled else { return }
            if !(await join(id,active)), missing.contains(id) { retry.append(id) }
        }
        if !Task.isCancelled, !retry.isEmpty { await load(retry) }
    }

    private func show(transition:Bool = true,origin:MontageTile? = nil) {
        joinOrigin = origin
        let animate = transition && (!manualTravel || manualStepTransition)
        stopClock()
        stagedAnimation = nil
        failedQuality.removeAll()
        readyForMotion = false
        route = nil
        submitted = nil
        preset = nil
        warm?.cancel()
        work?.cancel()
        guard beats.indices.contains(position), let store = viewer?.session.thumbnails else { return }
        if pendingRingOffset != 0 {
            direction = pendingRingOffset.signum()
            position = Self.readableSteps(pendingRingOffset,from:position,in:beats).index
            pendingRingOffset = 0
            elapsed = duration(position) * 0.5
        }
        if pendingStep != 0 {
            direction = pendingStep.signum()
            let move = Self.readableSteps(pendingStep,from:position,in:beats)
            position = move.index
            pendingStep = 0
            elapsed = mode == 2 ? duration(position)*0.5 : 0
            if mode == 1, move.remainder != 0 {
                pendingStep = move.remainder-direction
                if viewer?.session.go(by:direction) == true { return }
                pendingStep = 0
            }
        } else if pendingTravel != 0 {
            let travel = pendingTravel
            pendingTravel = 0
            let previous = position
            seek(travel)
            if previous != position || loading { return }
        }
        if let cache = plan.shots[beats[position].lead].storyDetails {
            let visible = beats[position].sourceSet.map { plan.shots[$0] }
            if !cache.contains(visible) {
                work = Task(priority:.userInitiated) { [weak self] in
                    let page = await cache.load(visible)
                    guard !Task.isCancelled else { return }
                    cache.pin(page)
                    self?.show(transition:transition,origin:origin)
                }
                return
            }
        }
        let view = positions[position]
        preparing("Loading · #\(plan.shots[beats[position].lead].gridNumber) · \(view.step)/\(view.total)")
        if let viewer, !bounds.isEmpty { prepareGuard(viewer,refresh:false) }
        let beat = beats[position]
        let current = regionRequest(beat)
        // A speculative patch can span one or two intervening stops.
        if current != nil || (nativeRequest != nil && !forecast().contains(where:{ regionRequest($0) == nativeRequest })) {
            stageRegion(current,visible:true)
        }
        framing.removeAll()
        var sources = [Int]()
        for id in beat.panels.map(SequenceLabPlan.source) where !sources.contains(id) { sources.append(id) }
        for job in pendingQuality where !sources.contains(job.id) {
            running.removeValue(forKey:job.id)?.cancel()
        }
        pendingQuality.removeAll { !sources.contains($0.id) }
        waiting.removeAll { !sources.contains($0.id) }
        // Keep the visible panels and nearby reversals. Never retain a full playlist.
        // Refinement reserves visible demand first. Reversals can use the
        // rest of that same budget, including photos absent for one cut.
        let nearby = images.keys.filter { !sources.contains($0) }.sorted {
            abs($0-beat.lead) < abs($1-beat.lead)
        }
        for key in nearby.dropFirst(max(0,Self.imageLimit-sources.count)) { images[key] = nil }
        proxies = proxies.filter { images[$0] != nil }
        if !flights.isEmpty {
            let near = forecast().prefix(Self.lookahead).flatMap { $0.sourceSet }
            retainFlights(Set(sources).union(near))
        }
        // A later close-up must never hold up a fully resident overview.
        // Retained lookahead can return to utility while still queued.
        let incoming = sources.compactMap { id -> (Int,Flight)? in
            guard let candidate = flights[id] else { return nil }
            if let size = (sharp[id] ?? images[id])?.grid.imageSize,
               CGFloat(max(size.width,size.height)) >= projection(id,next:beat).edge { return nil }
            return (id,candidate)
        }
        for (id,flight) in flights {
            flight.promotion.setVisible(incoming.contains { $0.0 == id })
        }
        let missing = sources.filter { images[$0] == nil }
        if missing.isEmpty && incoming.isEmpty {
            beginStaging(animate)
            return
        }
        let resident = self.resident
        work = Task(priority:.userInitiated) { [weak self, plan] in
            await Self.loadPanels(missing:missing,incoming:incoming) { missing in
                // A disk-cache hit can fill the whole composition before any network read.
                for id in missing where self?.images[id] == nil {
                    guard !Task.isCancelled else { return }
                    let url = plan.shots[id].url
                    if let (image,native) = await resident?.texture(url,edge:1920) {
                        guard !Task.isCancelled else { return }
                        self?.images[id] = image
                        self?.sourceSizes[url] = native
                        self?.proxies.insert(id)
                        continue
                    }
                    guard let cell = await store.cell(plan.shots[id].url,maxPixel:512),
                          !Task.isCancelled, let pixels = await Self.proxy(cell,space:resident?.space),
                          !Task.isCancelled, let image = try? await TiledImage.make(from:pixels),
                          !Task.isCancelled else { continue }
                    self?.images[id] = image
                    self?.proxies.insert(id)
                }
                guard !Task.isCancelled else { return }
                // A catalog proxy can go straight to the projected size. Only
                // unindexed sources need a separate navigation preview.
                let cold = missing.filter { self?.images[$0] == nil }
                let jobs = cold.map { id in
                    let edge = self?.projection(id,next:beat).edge ?? 1920
                    return Request(id:id,url:plan.shots[id].url,edge:Int(min(1920,ceil(edge))))
                }
                await Self.batch(jobs,resident:resident) { [weak self] id,image,native in
                    self?.images[id] = image
                    self?.sourceSizes[plan.shots[id].url] = native
                }
            } join: { id,active in
                let result = await active.task.value
                guard !Task.isCancelled, let self, self.flights[id] === active else { return false }
                self.flights[id] = nil
                if let (image,native) = result {
                    if let native { self.sourceSizes[active.request.url] = native }
                    let edge = max(image.grid.imageSize.width,image.grid.imageSize.height)
                    let before = (self.sharp[id] ?? self.images[id])?.grid.imageSize
                    if edge > max(before?.width ?? 0,before?.height ?? 0) {
                        if edge > 1920 {
                            self.sharp[id] = image
                            if self.images[id] == nil { self.images[id] = image.snapshot(maxEdge:1920) }
                        } else { self.images[id] = image }
                        self.proxies.remove(id)
                    }
                }
                return self.images[id] != nil
            }
            guard let self, !Task.isCancelled else { return }
            if sources.contains(where:{ images[$0] == nil }) {
                pause()
                preparationNotice?.cancel()
                viewer?.onToast?("Preview unavailable")
                geometry.removeAll()
                if !presented { viewer?.clearContextFrame(self) }
                return
            }
            beginStaging(animate)
        }
    }

    private func beginStaging(_ animate:Bool) {
        readyForMotion = true
        stagedAnimation = animate
        drawBeat(animated:animate)
        if stagedAnimation == nil && submitted != nil {
            if playing { resume() }
            prefetch()
        }
    }

    private func finishStaging() {
        guard let animate = stagedAnimation, readyForMotion, !loading,
              beats.indices.contains(position), pendingQuality.isEmpty else { return }
        guard canLoadPanels else { deferredRefinement = true; return }
        if let request = regionRequest(beats[position]), request == nativeRequest, nativePatch == nil { return }
        beginStaging(animate)
    }

    @concurrent private static func proxy(_ image: CGImage,space: CGColorSpace?) async -> DecodedImage? {
        try? await Decoder.pool.run(forCurrent:true,rank:0) { Decoder.convert(image,space:space) }
    }

    private static func decoded(_ url: URL, edge:Int, resident:Resident?, promotion:DecodePool.Promotion? = nil) async -> (TiledImage,CGSize?)? {
        if let hit = await resident?.texture(url,edge:edge) {
            let retained = hit.0.grid.imageSize
            if max(retained.width,retained.height) >= edge-1 { return hit }
        }
        guard !Task.isCancelled, let (pixels,native) = await decoder.read(url,edge:edge,resident:resident,foreground:false,promotion:promotion),
              !Task.isCancelled, let image = try? await TiledImage.make(from:pixels) else { return nil }
        return (image,native)
    }

    private var canLoadPanels: Bool {
        #if DEBUG
        if auditingCuts { return true }
        if CommandLine.arguments.contains("--photo-transition-bench") &&
           CommandLine.arguments.contains("--context-audit") { return true }
        #endif
        return window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor
    }

    // Estimate each source at its first upcoming use. Share the aggregate
    // pixel budget as active refinement, including outstanding uploads.
    private static let qualityBudget:CGFloat = 2*8192*8192
    // Forecast and presentation must agree on the panel aspect. Otherwise
    // a warmed image can require another decode immediately after the cut.
    private func pageSlots(_ beat:SequenceLabPlan.Beat, ids:[Int], layout:SequenceLabPlan.Layout, size:CGSize) -> [CGRect] {
        if layout.customSpread, let spread = beat.spread, beat.panels == ids { return spread.slots(size) }
        if case .series = beat.cut, layout == .standard {
            let order = ids.sorted()
            let width = size.width/CGFloat(ids.count)
            return ids.map { CGRect(x:CGFloat(order.firstIndex(of:$0) ?? 0)*width,y:0,width:width,height:size.height) }
        }
        if let custom = layout.slots(ids,size:size) {
            return custom
        } else if mode == 2, !beat.inspection, (2...3).contains(ids.count), beat.cut == nil {
            let aspects = ids.map { id -> CGFloat in
                let source = SequenceLabPlan.source(id)
                let shot = plan.shots[source]
                if let native = shot.nativeSize ?? sourceSizes[shot.url] { return native.width/native.height }
                if let image = images[source] {
                    return CGFloat(image.grid.imageSize.width)/CGFloat(image.grid.imageSize.height)
                }
                return shot.aspect
            }
            return Self.storySlots(aspects:aspects,size:size,share:beat.leadShare)
        } else {
            return Self.slots(count:ids.count,size:size,share:beat.leadShare,
                               fraction:1,nested:mode == 2 && !beat.inspection,columns:beat.columns)
        }
    }

    nonisolated static func storyLeadEdge(cell:CGSize,aspect:CGFloat,zoom:CGFloat) -> CGFloat {
        guard aspect > 0, aspect.isFinite else { return max(cell.width,cell.height) }
        let fit = min(cell.width,cell.height*aspect)
        let fill = max(cell.width,cell.height*aspect)
        return (fill <= fit*min(1.35,zoom) ? fill : fit) / min(1,aspect)
    }

    nonisolated static func smallPanel(_ cell:CGSize,screen:CGSize) -> Bool {
        guard min(cell.width,cell.height,screen.width,screen.height) > 0 else { return false }
        return 3*cell.width*cell.height <= screen.width*screen.height+1
    }

    struct PanelProjection {
        var edge:CGFloat
        let small:Bool
        // Preserve a single decode for an imminent promotion. More distant
        // enlargements can wait until they enter the two-stop lookahead.
        mutating func include(_ later:Self,stepsAhead:Int) {
            if !small || stepsAhead <= SequenceLab.lookahead { edge = max(edge,later.edge) }
        }
    }

    private func projection(_ id:Int, next:SequenceLabPlan.Beat) -> PanelProjection {
        guard let screen = plan.screenPixels else { return PanelProjection(edge:1920,small:false) }
        let layout = next.layout.styled(viewer?.contextSettings.shape ?? .automatic,count:next.panels.count)
        let cells = pageSlots(next,ids:next.panels,layout:layout,size:screen)
        let shot = plan.shots[id]
        let native = shot.nativeSize ?? sourceSizes[shot.url]
        let aspect = native.map { $0.width / max(1,$0.height) } ?? shot.aspect
        var desired:CGFloat = 0, small = true
        for (j,key) in next.panels.enumerated() where SequenceLabPlan.source(key) == id {

            var size = cells[j].size
            if layout == .lens, j == 1, let box = next.lensBox {
                size = CGSize(width:box.width*screen.width,height:box.height*screen.height)
            }
            let compact = Self.smallPanel(size,screen:screen)
            small = small && compact
            if next.nativeCell == j, regionRequest(next) != nil {
                desired = max(desired,1920)
                continue
            }
            let fit = min(size.width,size.height*aspect)
            // A planned crop already defines the projection, including
            // margins. Do not expand it to a hypothetical inspection lens.
            if compact, next.destination == nil, next.cameraTarget == nil, native != nil {
                if next.originalFrames.contains(key) {
                    desired = max(desired,fit,fit/aspect)
                    continue
                }
                if layout == next.layout, let crop = next.pageCrops[key], crop.height > 0,
                   abs(crop.width*aspect/crop.height-size.width/size.height) < 0.005 {
                    let rect = CGRect(origin:.zero,size:size)
                    desired = max(desired,Self.cellDemand(rect:rect,crop:crop,end:crop,native:native))
                    continue
                }
            }
            var projected = max(fit,fit/aspect)
            // Before the first header arrives the unit aspect is a placeholder.
            // A landscape overview uses slot width, even above fit.
            if shot.nativeSize == nil || (next.overview && aspect > 1) {
                projected = max(projected,size.width,size.height)
            }
            if mode == 2, j == 0, !next.inspection, !next.replay, !shot.standalone {
                projected = max(projected,Self.storyLeadEdge(cell:size,aspect:aspect,zoom:plan.zoom))
            }
            if j > 0 || next.destination != nil || next.matched[key] != nil {
                let pick = next.choices[id] ?? 0
                let target = next.matched[key] ?? (shot.lenses.indices.contains(pick) ? shot.lenses[pick] : nil)
                if let target {
                    let crop = shot.detailCrop(target,in:size,zoom:next.detailCeilings[key] ?? plan.zoom)
                    projected = max(size.width/crop.width,size.height/crop.height)
                } else { projected = max(size.width,size.height)*max(aspect,1/aspect) }
            }
            if let crop = next.pageCrops[key] {
                projected = max(projected,size.width/crop.width,size.height/crop.height)
            }
            desired = max(desired,projected)
        }
        // A lead can become a supporting cell on the next cut. Cover the
        // same 12% allowance used by the renderer for non-tight fill.
        if native == nil {
            desired *= 1.12
            // With no header the lead's unit aspect is provisional. Cover
            // the same bounded fill allowed at presentation, once only.
            if mode == 2, (2...3).contains(next.panels.count), id == next.lead, !next.inspection, !next.replay, !shot.standalone,
               let cell = cells.first {
                desired = max(desired,max(cell.width,cell.height)*min(1.35,plan.zoom))
            }
        } else if let native {
            desired = min(desired,max(native.width,native.height))
        }
        return PanelProjection(edge:small ? max(1,desired) : max(1920,desired),small:small)
    }

    // Budget one level in pixels, with the same bound for the full set of
    // retained pyramids. Unknown headers conservatively reserve a square.
    private func pixelRatio(_ id:Int) -> CGFloat {
        let shot = plan.shots[id]
        guard let size = shot.nativeSize ?? sourceSizes[shot.url], min(size.width,size.height) > 0 else { return 1 }
        return min(size.width,size.height)/max(size.width,size.height)
    }

    // Keep the reverse cut available even while warming the next page.
    private var adjacentSources:Set<Int> {
        var ids = Set<Int>()
        for index in [position-1,position+1] where beats.indices.contains(index) {
            ids.formUnion(beats[index].sourceSet)
        }
        return ids
    }

    private func warmEdge(_ id:Int, next:SequenceLabPlan.Beat, desired:CGFloat, reserving:Bool = false, reservedPixels:CGFloat = 0) -> Int {
        var used = sharp.reduce(CGFloat.zero) { sum,entry in
            guard entry.key != id else { return sum }
            let size = entry.value.grid.imageSize
            return sum+CGFloat(size.width*size.height)
        }
        let committed = pendingQuality.reduce(nativeRequest?.cost ?? 0) {
            let old = sharp[$1.id]?.grid.imageSize
            let replaced = CGFloat((old?.width ?? 0)*(old?.height ?? 0))
            return $0 + max(0,CGFloat($1.edge)*ceil(CGFloat($1.edge)*pixelRatio($1.id))-replaced)
        }
        let ratio = pixelRatio(id)
        let edge = min(ceil(desired),8192)
        let required = edge*ceil(edge*ratio)
        if let image = sharp[id] ?? images[id] {
            let size = image.grid.imageSize
            if CGFloat(max(size.width,size.height)) >= edge { return Int(edge) }
        }
        if reserving && used+committed+required > Self.qualityBudget {
            let visible = Set(beats[position].panels.map(SequenceLabPlan.source))
            let adjacent = adjacentSources
            // If both cuts cannot fit, retain the more expensive one.
            let stale = sharp.keys.filter { old in
                guard !visible.contains(old), old != id, !next.sourceSet.contains(old),
                      let size = sharp[old]?.grid.imageSize else { return false }
                return !adjacent.contains(old) || CGFloat(max(size.width,size.height)) < edge-1
            }.sorted {
                if adjacent.contains($0) != adjacent.contains($1) { return !adjacent.contains($0) }
                return (abs($0-id),$0) > (abs($1-id),$1)
            }
            for old in stale {
                guard let size = sharp.removeValue(forKey:old)?.grid.imageSize else { continue }
                used -= CGFloat(size.width*size.height)
                if used+committed+required <= Self.qualityBudget { break }
            }
            // A larger reverse panel used to crowd out the next stop even
            // when only a small amount was missing. Retain its next mip.
            for old in adjacent.sorted(by:{ (abs($0-id),$0) > (abs($1-id),$1) })
                where used+committed+required > Self.qualityBudget && !visible.contains(old) &&
                      !next.sourceSet.contains(old) && old != id {
                guard let prior = sharp[old] else { continue }
                let size = prior.grid.imageSize
                let half = (max(size.width,size.height)+1)/2
                guard half >= 1920, let lower = prior.snapshot(maxEdge:half) else { continue }
                sharp[old] = lower
                used -= CGFloat(size.width*size.height-lower.grid.imageSize.width*lower.grid.imageSize.height)
            }
            // Following a manual 1:1 view a single oversized retained image
            // can consume the entire spare budget. Keep the smallest mip that
            // still covers all of its visible cells, never the preview alone.
            if preset == nil && !playing {
                for current in visible.sorted() where used+committed+required > Self.qualityBudget {
                    guard let old = sharp[current] else { continue }
                    let edge = max(old.grid.imageSize.width,old.grid.imageSize.height)
                    let need = geometry.filter { SequenceLabPlan.source($0.key) == current }.values.reduce(CGFloat(1920)) {
                        max($0,$1.rect.width/$1.source.width,$1.rect.height/$1.source.height)
                    }
                    guard CGFloat(edge/2) >= need, let lower = old.snapshot(maxEdge:(edge+1)/2) else { continue }
                    sharp[current] = lower
                    used -= CGFloat(old.grid.imageSize.width*old.grid.imageSize.height)
                    used += CGFloat(lower.grid.imageSize.width*lower.grid.imageSize.height)
                }
            }
        }
        let free = max(0,Self.qualityBudget-used-committed-reservedPixels)
        var remaining = min(8192,floor(sqrt(free/ratio)))
        if remaining*ceil(remaining*ratio) > free { remaining -= 1 }
        return Int(min(desired.rounded(.up),max(reservedPixels > 0 ? 0 : 1920,remaining.rounded(.down))))
    }

    private func forecast() -> [SequenceLabPlan.Beat] {
        guard beats.indices.contains(position) else { return [] }
        let ordinary = duration(position)*tuning.dwell/max(0.01,tuning.speed) >= 2 ? 3 : 2
        let horizon = beats[position].episode?.horizon(direction:direction,minimum:ordinary) ?? ordinary
        return SequenceLabPlan.upcoming(beats,at:position,direction:direction,count:horizon,
                                        scripts:mode == 1 ? scripts : [:])
    }

    private func prefetch() {
        guard canLoadPanels else { return }
        deferredWarm = false
        let future = forecast()
        var upcoming = [Int]()
        var demand = [Int:SequenceLabPlan.Beat]()
        var forecasts = [Int:PanelProjection]()
        var urgent = Set<Int>()
        let screen = viewer?.session.transform.viewSize ?? plan.screenPixels ?? .zero
        let visible = beats[position].sourceSet
        let currentLarge = Set(geometry.compactMap { key,tile in
            Self.smallPanel(tile.rect.size,screen:screen) ? nil : SequenceLabPlan.source(key)
        })
        let currentSmall = visible.subtracting(currentLarge)
        for (offset,page) in future.enumerated() {
            var seen = Set<Int>()
            for key in page.panels {
                let id = SequenceLabPlan.source(key)
                guard seen.insert(id).inserted else { continue }
                let projected = projection(id,next:page)
                if forecasts[id] != nil {
                    forecasts[id]?.include(projected,stepsAhead:offset+1)
                } else {
                    // A small cell already on screen needs no speculative
                    // upgrade for a distant return.
                    if currentSmall.contains(id), offset >= Self.lookahead { continue }
                    if offset == 0 {
                        let size = (sharp[id] ?? images[id])?.grid.imageSize
                        if CGFloat(max(size?.width ?? 0,size?.height ?? 0)) < projected.edge {
                            urgent.insert(id)
                        }
                    }
                    demand[id] = page
                    upcoming.append(id)
                    forecasts[id] = projected
                }
            }
        }
        let edges = forecasts.mapValues(\.edge)
        if let viewer, viewer.session.isKeyWindow {
            let beat = beats[position]
            let radius = min(11,max(1,beat.reach/2))
            let nearby = (1...radius).flatMap { [beat.lead+$0*direction,beat.lead-$0*direction] }
            let order = beat.panels.map(SequenceLabPlan.source) + upcoming + nearby
            let valid = order.filter { plan.shots.indices.contains($0) }
            let visibleURLs = valid.map { plan.shots[$0].url }
            let masks = valid.filter { plan.shots[$0].instances == nil }.map { plan.shots[$0].url }
            maskRequest?.cancel()
            let store = viewer.session.thumbnails, owner = viewer.session.thumbnailWindowID
            maskRequest = Task(priority:.utility) {
                await store.prioritizeContext(window:owner,masks:masks,previews:visibleURLs)
            }
        }
        if regionRequest(beats[position]) == nil {
            let next = future.prefix(Self.lookahead).lazy.compactMap { self.regionRequest($0) }.first
            let used = sharp.values.reduce(CGFloat.zero) { sum,image in
                let size = image.grid.imageSize
                return sum + CGFloat(size.width*size.height)
            }
            if pendingQuality.isEmpty, used + (next?.cost ?? 0) <= Self.qualityBudget {
                stageRegion(next,visible:false)
            } else if next != nil && !pendingQuality.isEmpty { deferredWarm = true }
        }
        #if DEBUG
        if CommandLine.arguments.contains("--context-paced") { print("ahead",mode,position,upcoming,pendingQuality.count) }
        #endif
        inspectNative(visible.sorted()+upcoming)
        var wanted = [Int]()
        // New sources first. A retained source may need far more pixels for
        // the next close-up than for its currently visible overview.
        // A later upgrade of an already ready cell cannot evict the reverse cut.
        // Warm the imminent cut first, then the next cut and the peak.
        // Already resident sources cost no slot. The rest of the episode
        // still informs projected size and the compressed preview queue.
        let near = Set(future.prefix(Self.lookahead).flatMap { $0.sourceSet })
        let peak = future.first { $0.episode?.role == .peak }?.lead
        let ordered = [true,false].flatMap { immediate in
            let group = upcoming.filter { urgent.contains($0) == immediate }
            return group.filter { !visible.contains($0) } + group.filter { visible.contains($0) }
        }
        let ranked = ordered.filter { near.contains($0) } +
            ordered.filter { !near.contains($0) && $0 == peak } +
            ordered.filter { !near.contains($0) && $0 != peak }
        for id in ranked where !wanted.contains(id) && !pendingQuality.contains(where:{ $0.id == id }) {
            guard let first = demand[id], let desired = edges[id] else { continue }
            let edge = warmEdge(id,next:first,desired:desired,reserving:urgent.contains(id))
            if CGFloat(edge) < desired && !pendingQuality.isEmpty { deferredWarm = true }
            // An undersized speculative JXL costs a full decode and can
            // block the next close-up. Wait for space on the next cut.
            if !urgent.contains(id), plan.shots[id].url.pathExtension.lowercased() == "jxl",
               CGFloat(edge) < min(8192,projection(id,next:first).edge) { continue }
            if let image = sharp[id] ?? images[id] {
                let size = image.grid.imageSize
                if max(size.width,size.height) >= edge-1 { continue }
            }
            wanted.append(id)
            if wanted.count == Self.lookahead { break }
        }
        retainFlights(Set(wanted))
        guard !wanted.isEmpty else { return }
        warm = Task(priority:.utility) { [weak self,plan,demand,edges] in
            defer {
                if !Task.isCancelled, let self {
                    self.warm = nil
                    self.resumeDeferredWarm()
                }
            }
            // On an unknown cadence or a burst, let short stops pass before
            // spending a full JXL decode on lookahead.
            if self?.playing == false, self?.pacedSteps != true,
               wanted.contains(where:{ plan.shots[$0].url.pathExtension.lowercased() == "jxl" }) {
                do { try await Task.sleep(for:.milliseconds(180)) } catch { return }
            }
            if let self, !Task.isCancelled, canLoadPanels, pendingQuality.isEmpty,
               Self.workerCount >= 3, wanted.count == 2, wanted.allSatisfy(near.contains),
               let first = demand[wanted[0]], let second = demand[wanted[1]],
               let target = edges[wanted[0]], let nextTarget = edges[wanted[1]] {
                let a = wanted[0], b = wanted[1]
                let edge = flights[a]?.request.edge ?? warmEdge(a,next:first,desired:target)
                let cost = CGFloat(edge)*ceil(CGFloat(edge)*pixelRatio(a))
                let other = warmEdge(b,next:second,desired:nextTarget,reservedPixels:cost)
                // Only overlap full requests. Leave a foreground slot free
                // and fall back to serial admission under memory pressure.
                if CGFloat(edge) >= min(target,8192), CGFloat(other) >= min(nextTarget,8192) {
                    #if DEBUG
                    if CommandLine.arguments.contains("--context-paced") { print("PAIR",a,edge,b,other) }
                    #endif
                    _ = startFlight(Request(id:a,url:plan.shots[a].url,edge:edge))
                    _ = startFlight(Request(id:b,url:plan.shots[b].url,edge:other))
                }
            }
            for id in wanted {
                guard !Task.isCancelled, self?.canLoadPanels == true,
                      let first = demand[id], let desired = edges[id],
                      let edge = self?.warmEdge(id,next:first,desired:desired) else { return }
                let url = plan.shots[id].url
                #if DEBUG
                if CommandLine.arguments.contains("--context-paced") { print("warm edge",id,edge) }
                let started = CACurrentMediaTime()
                defer {
                    if CommandLine.arguments.contains("--context-paced") {
                        print("WARMED",id,edge,Int((CACurrentMediaTime()-started)*1000),Task.isCancelled)
                    }
                }
                #endif
                guard let active = self?.startFlight(Request(id:id,url:url,edge:edge)) else { return }
                let result = await active.task.value
                guard !Task.isCancelled, self?.flights[id] === active else { return }
                self?.flights[id] = nil
                guard let (image,native) = result,
                      !Task.isCancelled, let self, canLoadPanels else { continue }
                if images[id] == nil, images.count >= Self.imageLimit,
                   let victim = images.keys.filter({ !visible.contains($0) && !upcoming.contains($0) })
                    .max(by:{ abs($0-id) < abs($1-id) }) {
                    images[victim] = nil
                    sharp[victim] = nil
                }
                guard images[id] != nil || images.count < Self.imageLimit else { continue }
                if let prior = (sharp[id] ?? images[id])?.grid.imageSize,
                   max(prior.width,prior.height) >= max(image.grid.imageSize.width,image.grid.imageSize.height) { continue }
                let actual = max(image.grid.imageSize.width,image.grid.imageSize.height)
                if actual > 1920 {
                    if actual <= warmEdge(id,next:first,desired:max(desired,CGFloat(actual))) { sharp[id] = image }
                    if images[id] == nil { images[id] = image.snapshot(maxEdge:1920) }
                } else { images[id] = image }
                proxies.remove(id)
                if let native { sourceSizes[url] = native }
                // Finish a shared decode before deciding on a larger one.
                // Header dimensions can remove the forecast's safety margin.
                if active.request.edge < edge, urgent.contains(id), url.pathExtension.lowercased() == "jxl",
                   CGFloat(actual+1) < min(CGFloat(edge),projection(id,next:first).edge) {
                    deferredWarm = true
                    break
                }
                inspectNative([id])
                // A future crop might not have had any resident bytes when
                // lookahead started. Retry once after its preview arrives.
                if nativeRequest == nil, let page = demand[id], let request = regionRequest(page),
                   request.url == url, mayReadRegion(request), beats.indices.contains(position),
                   regionRequest(beats[position]) == nil {
                    let used = sharp.values.reduce(CGFloat.zero) { sum,item in
                        let size = item.grid.imageSize
                        return sum + CGFloat(size.width*size.height)
                    }
                    if used+request.cost <= Self.qualityBudget { stageRegion(request,visible:false) }
                }
            }
        }
    }

    nonisolated static func redundantInsert(main:MontageTile,rect:CGRect,crop:CGRect,target:CGRect?) -> Bool {
        let gain = rect.width/crop.width/(main.rect.width/main.source.width)
        if gain < MontageFrame.minimumDetailGain { return true }
        guard let target, main.source.contains(target) else { return false }
        let occupancy = target.width*target.height/(crop.width*crop.height)
        let span = max(target.width/crop.width,target.height/crop.height)
        return (gain < 1.85 && occupancy < 0.10) ||
            (gain < 2.25 && occupancy < 0.055 && span < 0.35)
    }

    private func drawBeat(animated: Bool, excluded: Set<Int> = [], refining:Bool = false, plainPair:Bool = false) {
        guard readyForMotion, !loading, beats.indices.contains(position), let viewer else { return }
        let beat = beats[position]
        let ids = beat.panels.filter { images[SequenceLabPlan.source($0)] != nil && !excluded.contains($0) }
        guard ids.first == beat.lead else { return }
        let fraction = mode == 2 ? elapsed / duration(position) : 0

        let w = bounds.width, h = bounds.height
        if mode == 2 {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            progress.frame = CGRect(x:0,y:0,width:w*(Double(position)+fraction)/Double(beats.count),height:3)
            CATransaction.commit()
        }
        guard w > 0, h > 0 else { return }
        let options = viewer.montageOptions
        var layout: SequenceLabPlan.Layout = !plainPair && ids.count == beat.panels.count
            ? beat.layout.styled(viewer.contextSettings.shape,count:ids.count) : .standard
        if layout.customSpread, let spread = beat.spread, abs(w/h-spread.aspect) > 0.005 {
            layout = .standard
        }
        let backing = window?.backingScaleFactor ?? 1
        let size = viewer.session.transform.viewSize
        guard size.width > 0, size.height > 0 else { return }
        var tiles = [MontageTile]()
        var plannedLead:MontageTile?
        var sources = [TiledImage]()
        var urls = [URL]()
        geometry.removeAll(keepingCapacity:true)
        var report = positions[position]
        let displayed = plan.shots[beat.lead]
        report.leadIndex = displayed.gridNumber-1
        report.leadSize = displayed.nativeSize ?? sourceSizes[displayed.url]
        var mirror = reversedLayout != (mode == 1 && ids.count == 2 && layout == .standard &&
            beat.cut == nil && plan.shots[beat.lead].gridNumber.isMultiple(of:2))
        if layout.overlay && !layout.customSpread, let subject = plan.shots[beat.lead].interaction ?? plan.shots[beat.lead].focus {
            mirror = reversedLayout != (subject.midX < 0.5)
        }
        if layout.customSpread { mirror = false }
        let slots = pageSlots(beat,ids:ids,layout:layout,size:bounds.size)
        for (j,id) in ids.enumerated() {
            let source = SequenceLabPlan.source(id)
            guard let image = images[source] else { continue }
            var frame = slots[j]
            guard frame.width > 0, frame.height > 0 else { continue }
            if mirror { frame.origin.x = w - frame.maxX }
            if j == 1, layout == .lens, let main = tiles.first {
                let planned = beat.lensBox.map { CGRect(x:$0.minX*w,y:$0.minY*h,width:$0.width*w,height:$0.height*h) }
                let frozen = planned.flatMap { abs($0.width-$0.height) < 1 && framing[beat.lead] == nil && preset == nil ? $0 : nil }
                guard let box = frozen ?? plan.shots[beat.lead].lensFrame(crop:main.source,screen:bounds.size,preferRight:mirror) else {
                    drawBeat(animated:animated,excluded:excluded,refining:refining,plainPair:true)
                    return
                }
                frame = CGRect(x:box.minX,y:h-box.maxY,width:box.width,height:box.height)
            }
            let shot = plan.shots[source]
            let targets = beat.inspection && (detail == .study || plan.prefersDetail) ? shot.lenses : shot.targets
            let variant = variation + (beat.choices[source] ?? 0)
            let focus = beat.matched[id] ?? (targets.isEmpty ? nil : targets[variant % targets.count])
            let native = shot.nativeSize ?? sourceSizes[shot.url]
            let iw = native?.width ?? CGFloat(image.grid.imageSize.width)
            let ih = native?.height ?? CGFloat(image.grid.imageSize.height)
            let fit = min(frame.width/iw, frame.height/ih)
            let fill = max(frame.width/iw,frame.height/ih)
            let cap = fit * maximumZoom * tuning.zoom
            var scale = min(fill,max(fit,cap))
            if let f = focus, !f.isEmpty {
                let safe = min(frame.width/(iw*f.width),frame.height/(ih*f.height)) * 0.87
                let close = beat.wantsDetail(id,cell:j,mode:mode,position:position,variation:variation,ids:ids)
                let wanted = close ? safe : max(fill,fit * 1.12)
                scale = max(fit,min(safe,wanted,cap))
            }
            if shot.standalone || (j == 0 && (layout.overlay || beat.inspection || beat.overview || ids.contains(~id))) { scale = fit }
            if !beat.replay && j == 0 && layout == .standard && (beat.overview || (position == 0 && mode == 2)) && !shot.standalone &&
                iw > ih && frame.width/iw <= fit*1.4 {
                scale = frame.width/iw
            }
            if !beat.directedFraming && mode == 2 && j == 0 && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                scale = fit + (scale - fit) * (0.5 - 0.5*cos(.pi*fraction))
            }
            if let preset {
                switch preset {
                case .fit: scale = fit
                case .fitWidth: scale = frame.width/iw
                case .fitHeight: scale = frame.height/ih
                case .fill: scale = fill
                case .actual(let ratio): scale = ratio / backing
                case .free(let ratio): scale = fit * ratio
                }
            }
            func offset(_ length: CGFloat,_ span: CGFloat,_ center: CGFloat) -> CGFloat {
                span <= length ? (length-span)/2 : min(0,max(length-span,length/2-center*span))
            }
            let crop = CGRect(x:offset(frame.width,iw*scale,focus?.midX ?? 0.5),
                              y:offset(frame.height,ih*scale,1-(focus?.midY ?? 0.5)),
                              width:iw*scale,height:ih*scale)
            let destination = CGRect(x:frame.minX/w*size.width,y:(h-frame.maxY)/h*size.height,
                                     width:frame.width/w*size.width,height:frame.height/h*size.height)
            var normalized = CGRect(x:-crop.minX/crop.width,y:(crop.maxY-frame.height)/crop.height,
                                    width:frame.width/crop.width,height:frame.height/crop.height)
            if let manual = framing[id] {
                normalized = manual
                scale = frame.width/(iw*manual.width)
            } else if preset == nil && beat.originalFrames.contains(id) {
                scale = fit
                let dx = frame.width/(iw*fit), dy = frame.height/(ih*fit)
                normalized = CGRect(x:(1-dx)/2,y:(1-dy)/2,width:dx,height:dy)
            } else if preset == nil {
                let safe: CGRect
                if ids.count == 1, !excluded.isEmpty, let fallback = beat.soloFallback,
                   abs(fallback.width*iw/(fallback.height*ih) - frame.width/frame.height) < 0.005 {
                    safe = fallback
                } else if layout == beat.layout, ids == beat.panels, let page = beat.pageCrops[id],
                   abs(page.width*iw/(page.height*ih) - frame.width/frame.height) < 0.005 {
                    safe = page
                } else if layout.overlay && !layout.customSpread && j == 0 {
                    let span = frame.width/(iw*fit)
                    safe = CGRect(x:(1-span)/2,
                                  y:(1-frame.height/(ih*fit))/2,width:span,height:frame.height/(ih*fit))
                } else if !beat.replay, ids.count == 1, let wide = shot.widthCrop(in:size) {
                    safe = wide
                } else if layout == .sheet, let target = beat.matched[id] {
                    safe = shot.sheetCrop(target,in:frame.size)
                } else if let target = beat.matched[id] {
                    safe = shot.detailCrop(target,in:frame.size,zoom:beat.detailCeilings[id] ?? maximumZoom*tuning.zoom,imageAspect:iw/ih)
                } else if j == 0, beat.overview, ids == [id,~id], let group = shot.interaction,
                          let framed = shot.contextOverview(in:frame.size,aspect:iw/ih) {
                    safe = shot.protect(framed,focus:group)
                } else if mode == 2, !beat.replay, j == 0, !shot.standalone,
                          !beat.inspection, fill <= min(fit*1.35,cap,1/backing),
                          (focus?.width ?? 0)*iw*fill <= frame.width,
                          (focus?.height ?? 0)*ih*fill <= frame.height, scale < fill {
                    let x = offset(frame.width,iw*fill,focus?.midX ?? 0.5)
                    let y = offset(frame.height,ih*fill,1-(focus?.midY ?? 0.5))
                    safe = shot.protect(CGRect(x:-x/(iw*fill),y:-y/(ih*fill),
                                               width:frame.width/(iw*fill),height:frame.height/(ih*fill)),focus:focus)
                } else if beat.cut != nil && j == 0 {
                    safe = CGRect(x:(1-frame.width/(iw*fit))/2,y:(1-frame.height/(ih*fit))/2,
                                  width:frame.width/(iw*fit),height:frame.height/(ih*fit))
                } else if beat.inspection, j > 0, let focus, !focus.isEmpty, !shot.standalone {
                    let ceiling = beat.detailCeilings[id] ?? SequenceLabPlan.Beat.lensZoom(maximumZoom*tuning.zoom,study:detail == .study,cell:j)
                    safe = shot.detailCrop(focus,in:frame.size,zoom:ceiling,imageAspect:iw/ih)
                } else if j > 0 && limit == 0 && !shot.standalone && mode == 1 &&
                    normalized.intersection(CGRect(x:0,y:0,width:1,height:1)).width > 0.7,
                    let target = targets.first(where:{ max($0.width,$0.height) < 0.5 }) {
                    safe = shot.detailCrop(target,in:frame.size,zoom:beat.detailCeilings[id] ?? maximumZoom*tuning.zoom,imageAspect:iw/ih)
                } else {
                    safe = shot.protect(normalized,focus:focus)
                }
                if beat.replay, let target = beat.cameraTarget, viewer.contextMotionAllowed {
                    var camera = beat
                    let ceiling = min(maximumZoom*tuning.zoom,1/(fit*backing))
                    camera.destination = shot.detailCrop(target,in:frame.size,zoom:ceiling,imageAspect:iw/ih)
                    normalized = camera.cameraCrop(from:safe,phase:max(0,(fraction-0.16)/0.78))
                    scale = frame.width/(iw*normalized.width)
                } else if !beat.directedFraming, mode == 1, j == 0, elapsed > 0, viewer.contextMotionAllowed,
                   ids == beat.panels, beat.destination != nil {
                    // The catalog may not yet know the native aspect, or the
                    // window may have resized since the reel was indexed.
                    var camera = beat
                    if !beat.widthApproach, let target = beat.cameraTarget, let planned = beat.destination,
                       abs(safe.width*planned.height-safe.height*planned.width) >= 0.001 {
                        let ceiling = min(maximumZoom*tuning.zoom,plan.prefersDetail ? 2.65 : 2.25,1/(fit*backing))
                        let end = shot.detailCrop(target,in:frame.size,zoom:ceiling,imageAspect:iw/ih)
                        camera.destination = shot.faces.allSatisfy {
                            end.insetBy(dx:-0.001,dy:-0.001).contains($0)
                        } ? end : nil
                    }
                    normalized = camera.cameraCrop(from:safe,phase:elapsed / duration(position))
                    scale = frame.width/(iw*normalized.width)
                } else if let goal = plan.coverage, ids.count == 1, beat.destination == nil,
                          !beat.inspection, !beat.replay, beat.nativeCell == nil, beat.pageCrops[id] == nil {
                    normalized = shot.fillOverview(safe,screen:CGSize(width:frame.width*backing,height:frame.height*backing),
                                                   goal:goal,zoom:maximumZoom*tuning.zoom)
                    scale = frame.width/(iw*normalized.width)
                } else if safe != normalized {
                    normalized = safe
                    scale = frame.width/(iw*safe.width)
                }
            }
            // The samples are frozen on entry. Moving seams, overlays registered
            // to a silhouette and manually framed cells must keep their geometry.
            if beat.directedFraming, preset == nil, framing[id] == nil, ids == [beat.lead],
               beat.cameraCue == .establish || beat.cameraCue == .rest ||
               beat.cameraCue == .pull || beat.cameraCue == .push {
                let dx = frame.width/(iw*fit), dy = frame.height/(ih*fit)
                normalized = CGRect(x:(1-dx)/2,y:(1-dy)/2,width:dx,height:dy)
                scale = fit
            }
            if preset == nil, framing[id] == nil, !layout.customSpread,
               viewer.detailLimit.level != .off, let native, scale > fit {
                let focus = focus ?? normalized.intersection(CGRect(x:0,y:0,width:1,height:1))
                let originalLoss = detailHistory.reading(grid:plan.shots[beat.lead].gridNumber,step:position,
                                              url:shot.url,target:focus)
                let loss = shot.zoomLoss(focus,native:originalLoss?.loss)
                let pixels = CGSize(width:frame.width*backing,height:frame.height*backing)
                let proposed = normalized
                normalized = viewer.detailLimit.adjusted(proposed,image:native,pixels:pixels,loss:loss ?? 0,target:focus,reading:originalLoss)
                report.zoomGuard.record(cell:j,planned:proposed,shown:normalized,image:native,pixels:pixels,loss:loss,reading:originalLoss,limit:viewer.detailLimit,target:focus)
                scale = frame.width/(iw*normalized.width)
            }
            // Resolve both endpoints before the quality gate. The incoming
            // crop is the one actually shown, including the previous zoom guard.
            if stagedAnimation != nil, route == nil, playing, elapsed == 0, !manualTravel,
               viewer.contextMotionAllowed, beat.directedFraming, ids == [beat.lead],
               preset == nil, framing.isEmpty, let native {
                let motion = viewer.contextSettings.cameraMotion ?? .explore
                routeStart = 0
                if motion != .still, let origin = joinOrigin, origin.rect == destination,
                   beat.cameraCue == .approach || beat.cameraCue == .withdraw,
                   SequenceLabPlan.scaleChange(origin.source,normalized) {
                    route = .init(start:origin.source,focus:normalized,finish:nil,joined:true,spotlight:beat.spotlight != nil)
                } else {
                    route = plan.cameraRoute(beat,from:normalized,pixels:destination.size,image:native,motion:motion) {
                        detailHistory.reading(grid:shot.gridNumber,step:position,url:shot.url,target:$0)
                    }
                }
            }
            if let route, j == 0, preset == nil, framing[id] == nil, viewer.contextMotionAllowed {
                report.zoomGuard.cameraStart = true
                normalized = route.crop(at:(elapsed-routeStart)/max(0.001,duration(position)-routeStart))
                scale = frame.width/(iw*normalized.width)
            }
            if j == 0 { plannedLead = MontageTile(rect:destination,source:normalized) }
            // Compare the magnification the viewer will actually see.
            // Reflow once without an inset that only shrinks the same image.
            if id < 0, layout != .parallel, beat.spread?.mask != 38, limit == 0, preset == nil, framing[id] == nil,
               let main = plannedLead, Self.redundantInsert(main:main,rect:destination,crop:normalized,target:focus) {
                if layout.masked {
                    drawBeat(animated:animated,excluded:excluded,refining:refining,plainPair:true)
                    return
                }
                drawBeat(animated:animated,excluded:excluded.union([id]),refining:refining)
                return
            }
            var tile = MontageTile(rect:destination,source:normalized)
            if beat.mirrorSides, ids.count == 3, !layout.overlay, !layout.isFilm,
               let key = beat.theme, let subject = shot.subjects[key],
               abs(destination.midX-bounds.width/2) > bounds.width*0.20 {
                tile.mirrorImage = (subject.midX-normalized.midX)*(destination.midX-bounds.width/2) > 0
            }
            if j == 1, layout.customSpread, let spread = beat.spread {
                if let matte = spread.matte { tile.boundary = matte.bits }
                else if spread.curve.count == 33 { tile.boundary = spread.curve.withUnsafeBytes { Data($0) } }
            }
            geometry[id] = tile
            let number = shot.gridNumber
            if !report.numbers.contains(number) { report.numbers.append(number) }
            if viewer.contextDebug {
                let role = scale <= fit*1.01 ? "Overview" : j == 0 ? "Lead" : "Detail"
                let center = "\(Int(normalized.midX*100))%, \(Int(normalized.midY*100))%"
                let zoom = beat.nativeCell == j ? String(format:"%.0f%% target",100*scale*backing) : String(format:"%.1f×",scale/fit)
                report.panels.append("\(j+1)   #\(number)   \(role)   \(zoom)   ·   \(center)")
            }
            tiles.append(tile)
            sources.append(sharp[source] ?? image)
            urls.append(shot.url)
        }
        guard !tiles.isEmpty else { return }
        if let animate = stagedAnimation {
            guard canLoadPanels else { deferredRefinement = true; return }
            refine(ids:ids,tiles:tiles)
            let patch = regionRequest(beat)
            guard pendingQuality.isEmpty, patch == nil || patch != nativeRequest || nativePatch != nil else {
                geometry.removeAll()
                return
            }
            guard tiles.count == ids.count else {
                geometry.removeAll()
                pause()
                preparationNotice?.cancel()
                viewer.onToast?("Preview unavailable")
                return
            }
            // Every panel has a texture. Commit the complete layout even if
            // an upgrade failed, then let the normal delayed refinement retry
            // once with fresh session bytes. Never restart the dwell clock.
            stagedAnimation = nil
            failedQuality.removeAll()
            if animate != animated {
                drawBeat(animated:animate,excluded:excluded,refining:refining,plainPair:plainPair)
                return
            }
            sources = ids.compactMap { sharp[SequenceLabPlan.source($0)] ?? images[SequenceLabPlan.source($0)] }
        }
        preparationNotice?.cancel()
        preparationNotice = nil
        var frame = MontageFrame(panels:tiles,softness:options.softness,curved:options.curved)
        frame.mirrorContextMargins = options.mirrorContextMargins == true
        frame.sharpReflections = options.sharpReflections ?? false
        if layout == .sheet || layout == .parallel || layout == .bands || layout == .strip || layout.isFilm {
            frame.softness = min(frame.softness,Double(min(size.width/4,size.height/2))*0.012)
        }
        if layout.customSpread, let spread = beat.spread {
            frame.layoutMask = spread.mask == 37 && spread.matteCrop == nil ? 39 : spread.mask
        }
        if layout == .diagonal { frame.layoutMask = reversedLayout ? -1 : 1 }
        if layout == .inset, tiles.count == 2, ids.count == 2 {
            let shot = plan.shots[SequenceLabPlan.source(ids[1])]
            frame.layoutMask = options.softness > 0
                ? SequenceLabPlan.insetMask(crop:tiles[1].source, regions:shot.faces + Array(shot.subjects.values))
                : 2
        }
        if layout == .arc { frame.layoutMask = reversedLayout ? -3 : 3 }
        if layout == .lens { frame.layoutMask = 4 }
        if layout == .rounded { frame.layoutMask = 5 }
        if layout == .soft && options.softness > 0 { frame.softness = min(128,options.softness*1.4) }
        if beat.nativeCell == nil, mode == 1, animated, presented, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
           viewer.photoTransitionConfiguration.style == .dissolve, tiles.count == 2,
           !layout.masked, !previousLayout.masked,
           tiles[0].rect.height == size.height, tiles[1].rect.height == size.height {
            let urls = ids.map { plan.shots[SequenceLabPlan.source($0)].url }
            if let old = previousTiles[urls[0]], old.rect.height == size.height, old.rect.width < size.width,
               old.rect.minX == tiles[0].rect.minX || old.rect.maxX == tiles[0].rect.maxX {
                let split = old.rect.minX == 0 ? old.rect.maxX : old.rect.minX
                let side = CGRect(x:old.rect.minX == 0 ? split : 0,y:0,width:size.width-old.rect.width,height:size.height)
                if side.width > 0 {
                    frame.entry = [old,MontageTile(rect:side,source:previousTiles[urls[1]]?.source ?? tiles[1].source)]
                }
            } else if let old = previousTiles[urls[0]], old.rect == CGRect(origin:.zero,size:size) {
                let left = tiles[0].rect.minX == 0
                let edge = max(1,tiles[1].rect.width*0.08)
                frame.entry = [MontageTile(rect:CGRect(x:left ? 0 : edge,y:0,width:size.width-edge,height:size.height),source:old.source),
                    MontageTile(rect:CGRect(x:left ? size.width-edge : 0,y:0,width:edge,height:size.height),source:tiles[1].source)]
            }
        }
        let oldPanels = previousPanels
        previousPanels = tiles
        previousTiles.removeAll(keepingCapacity:true)
        for (id,tile) in zip(ids,tiles) where id >= 0 { previousTiles[plan.shots[id].url] = tile }
        let wasMasked = previousLayout.masked
        previousLayout = layout
        if !refining {
            var seen = Set<Int>()
            let visible = ids.map(SequenceLabPlan.source).filter { seen.insert($0).inserted }
            viewer.session.setContextSources(visible.map { plan.shots[$0].gridNumber-1 },space:workingSpace,
                                             images:visible.compactMap { images[$0] })
        }
        submittedKeys = ids
        submitted = (frame,ids.map(SequenceLabPlan.source),urls,plan.shots[beat.lead].url)
        bindRegion(&frame,&sources,urls:urls)
        var request:PhraseRequest?
        let backwards = direction < 0
        let edge = backwards ? (beats.indices.contains(position+1) ? beats[position+1].phrase : nil) : beat.phrase
        if animated && presented, let edge, ids == (backwards ? edge.before : edge.after),
           preset == nil, framing.isEmpty, !layout.masked, !wasMasked, stepDurationMS == nil {
            let previous = (backwards ? edge.after : edge.before).map { plan.shots[SequenceLabPlan.source($0)].url }
            let available = duration(position)*tuning.dwell/max(tuning.speed,0.01)
            let transition = Double(viewer.photoTransitionConfiguration.durationMS)/1000
            let span:Double
            let from = backwards ? tiles : oldPanels, to = backwards ? oldPanels : tiles
            if edge.kind == .roll, from.count == edge.before.count, to.count == edge.after.count, !to.isEmpty {
                let steps = edge.rollGeometry(from,to).3
                span = min(available*0.70,edge.rollDuration(steps:steps,transition:transition))
            } else {
                span = min(0.32*available,min(1.15,max(0.5,transition)))
            }
            if span >= 0.12 {
                request = PhraseRequest(phrase:edge,previous:previous,reverse:backwards,duration:span)
            }
        }
        #if DEBUG
        if (CommandLine.arguments.contains("--context-fullscreen") || CommandLine.arguments.contains("--context-paced")), !refining {
            for (j,image) in sources.enumerated() {
                let source = SequenceLabPlan.source(ids[j])
                let original = plan.shots[source].nativeSize ?? sourceSizes[urls[j]]
                let actual = image.grid.imageSize
                let tile = frame.panels[j]
                let projected = max(tile.rect.width/tile.source.width,tile.rect.height/tile.source.height)
                let needed = min(projected, max(original?.width ?? projected,original?.height ?? projected))
                print("CELL",j,Int(ceil(needed)),max(actual.width,actual.height),beat.nativeCell == j)
            }
        }
        #endif
        viewer.presentContext(self, frame:frame, images:sources, urls:urls, owner:plan.shots[beat.lead].url,
                              direction:direction, animated:animated && presented && route?.joined != true,phrase:request)
        presented = true
        if refining, let prior = viewer.contextReport, prior.step == report.step, prior.numbers == report.numbers,
           prior.caption?.panels == tiles.count {
            report.caption = prior.caption
        } else {
            report.caption = .context(beat, event: plan.events[plan.shots[beat.lead].gridNumber],
                                      layout: layout, tiles: tiles, seconds: duration(position) * tuning.dwell / tuning.speed)
        }
        if let route {
            let time = routeStart + max(0,duration(position)-routeStart)/routeRate
            report.caption?.seconds = time*tuning.dwell/tuning.speed
            let note = beat.cameraCue.map { "Camera · " + $0.rawValue } ??
                (route.finish == nil ? "Camera · One subject" : "Camera · Two subjects")
            if report.caption?.notes.last != note { report.caption?.notes.append(note) }
        }
        if viewer.contextDebug { report.panels += report.caption?.notes ?? [] }
        if viewer.contextDebug, mode == 2, !beat.chapter.isEmpty {
            report.panels.append((multipleSets ? "Theme · " : "Scene · ") + beat.chapter + " · " + layout.rawValue)
            report.panels.append((beat.chapterRole ?? "Detail") + String(format:" · %.1f s",report.caption?.seconds ?? duration(position)*tuning.dwell/tuning.speed))
        }
        if viewer.contextDebug, let event = plan.events[plan.shots[beat.lead].gridNumber] {
            report.panels.append("Arc \(event.scene+1) · " + event.role + (event.phase.map { " · " + $0.rawValue } ?? "") + (event.climax ? " · Climax" : ""))
        }
        if viewer.contextDebug && mode == 1 {
            report.panels.append("Window \(beat.reach) · " + layout.rawValue)
            if let theme = beat.theme {
                report.panels.append("Theme · " + theme + (beat.companion.map { " → " + $0 } ?? ""))
            }
            if beat.settled { report.panels.append(beat.overview ? "Hold · Overview" : "Hold · Detail") }
        }
        if viewer.contextDebug {
            report.panels.append("Profile · " + plan.emphasis.rawValue + (plan.prefersDetail ? " · Prefer close" : ""))
        }
        if viewer.contextDebug, let cut = beat.cut {
            switch cut {
            case .preview(let label): report.panels.append("Next · " + label)
            case .arrival(let label): report.panels.append("New scene · " + label)
            case .series(let label): report.panels.append("Series · " + label)
            }
        }
        viewer.publishContext(report)
        if !refining { refine(ids:ids,tiles:tiles) }
    }

    // Visible sources have priority over retained reversals. A repeated
    // source needs one decode at the largest projected size of its cells.
    nonisolated static func cellDemand(rect:CGRect,crop:CGRect,end:CGRect,native:CGSize?) -> CGFloat {
        let pixels = max(rect.width/min(crop.width,end.width),rect.height/min(crop.height,end.height))
        guard pixels.isFinite, pixels > 0 else { return 0 }
        return min(8192,pixels,native.map { max($0.width,$0.height) } ?? pixels)
    }

    nonisolated static func refinementEdge(_ demand:CGFloat,compactOnly:Bool,native:CGSize?) -> Int {
        let floor = compactOnly ? 0 : min(1920,max(native?.width ?? 1920,native?.height ?? 1920))
        return max(Int(floor),Int(ceil(demand)))
    }

    private func refine(ids:[Int], tiles:[MontageTile]) {
        deferredRefinement = !canLoadPanels
        guard !deferredRefinement else {
            cancelQuality()
            return
        }
        var needs = [Int:CGFloat]()
        var minimum = [Int:CGFloat]()
        var order = [Int]()
        let screen = viewer?.session.transform.viewSize ?? plan.screenPixels ?? .zero
        var standardFloor = Set<Int>()
        for (id,tile) in zip(ids,tiles) {
            let source = SequenceLabPlan.source(id)
            let crop = tile.source
            guard crop.width > 0, crop.height > 0 else { continue }
            var end = mode == 1 && playing && id == ids.first ? beats[position].destination ?? crop : crop
            if let route, id == ids.first {
                end = [route.start,route.focus,route.finish ?? route.focus].min { $0.width < $1.width } ?? crop
            }
            if beats[position].replay, let target = beats[position].cameraTarget {
                end = plan.shots[source].detailCrop(target,in:tile.rect.size,zoom:maximumZoom*tuning.zoom)
            }
            // Keep the ordinary overview usable if a patch fails. Avoid
            // scheduling a second full decode for the same native insert.
            let patched = nativeRequest != nil && ids == beats[position].panels &&
                regionRequest(beats[position]) == nativeRequest &&
                (beats[position].projectedNativeCrop ?? beats[position].pageCrops[id]) == crop && nativeRequest?.url == plan.shots[source].url &&
                beats[position].nativeCell.map { beats[position].panels[$0] == id } == true
            if patched { continue }
            let size = sourceSizes[plan.shots[source].url] ?? plan.shots[source].nativeSize
            if !Self.smallPanel(tile.rect.size,screen:screen) { standardFloor.insert(source) }
            let demand = Self.cellDemand(rect:tile.rect,crop:crop,end:end,native:size)
            guard demand > 0 else { continue }
            if needs[source] == nil { order.append(source) }
            needs[source] = max(needs[source] ?? 0,demand)
            let floor = min(demand,max(tile.rect.width,tile.rect.height))
            minimum[source] = max(minimum[source] ?? 0,floor)
        }
        // Retaining a sharper source across a cut must still fit the
        // original aggregate budget. Drop surplus scale only under pressure.
        let budget = Self.qualityBudget - (nativeRequest?.cost ?? 0)
        let requested = needs.reduce(CGFloat.zero) {
            $0 + ceil($1.value)*ceil(ceil($1.value)*pixelRatio($1.key))
        }
        // Preserve cell-scale detail before sharing spare pixels among
        // zoomed crops. Only solve the small allocation under pressure.
        if requested > budget {
            var low:CGFloat = 0, high:CGFloat = 1
            func cost(_ factor:CGFloat) -> CGFloat {
                order.reduce(0) { total,id in
                    let edge = ceil(max(minimum[id] ?? 0,(needs[id] ?? 0)*factor))
                    return total + edge*ceil(edge*pixelRatio(id))
                }
            }
            if cost(0) > budget {
                low = sqrt(budget/requested)
            } else {
                for _ in 0..<14 {
                    let mid = (low+high)/2
                    if cost(mid) <= budget { low = mid } else { high = mid }
                }
            }
            let fits = cost(0) <= budget
            for id in order {
                let edge = (needs[id] ?? 0)*low
                needs[id] = fits ? max(minimum[id] ?? 0,edge) : edge
            }
        }
        var remaining = max(0,budget-requested)
        for id in order {
            guard let size = sharp[id]?.grid.imageSize, let edge = needs[id] else { continue }
            let target = ceil(edge)
            let excess = max(0,CGFloat(size.width*size.height)-target*ceil(target*pixelRatio(id)))
            if excess > remaining { sharp[id] = nil }
            else { remaining -= excess }
        }
        let active = Set(order)
        let adjacent = adjacentSources
        let recent = sharp.keys.filter { !active.contains($0) }.sorted {
            if adjacent.contains($0) != adjacent.contains($1) { return adjacent.contains($0) }
            // Rounding a requested edge up by one pixel can put the
            // combined set just over budget. Sacrifice the smaller level.
            if let a = sharp[$0]?.grid.imageSize, let b = sharp[$1]?.grid.imageSize,
               a.width*a.height != b.width*b.height { return a.width*a.height > b.width*b.height }
            let lead = beats[position].lead
            return (abs($0-lead),$0) < (abs($1-lead),$1)
        }
        for id in recent {
            guard let size = sharp[id]?.grid.imageSize else { continue }
            let area = CGFloat(size.width*size.height)
            if images[id] == nil || area > remaining { sharp[id] = nil }
            else { remaining -= area }
        }
        var jobs = [Request]()
        for source in order {
            guard let edge = needs[source], let image = sharp[source] ?? images[source] else { continue }
            let size = qualitySize(image)
            let native = sourceSizes[plan.shots[source].url] ?? plan.shots[source].nativeSize
            let wanted = Self.refinementEdge(edge,compactOnly:!standardFloor.contains(source),native:native)
            #if DEBUG
            if CommandLine.arguments.contains("--context-paced"), wanted > max(size.width,size.height)+1 {
                print("need edge",source,wanted,max(size.width,size.height))
            }
            #endif
            if wanted > max(size.width,size.height)+1 && !failedQuality.contains(source) {
                jobs.append(Request(id:source,url:plan.shots[source].url,edge:wanted))
            }
        }
        guard jobs != pendingQuality else { pumpQuality(); return }
        // A cut can replace one cell while the others are still decoding.
        // Reuse exactly matching requests and cancel only obsolete ones.
        for job in pendingQuality where !jobs.contains(job) {
            running.removeValue(forKey:job.id)?.cancel()
        }
        pendingQuality = jobs
        waiting = jobs.filter { running[$0.id] == nil }
        pumpQuality()
    }

    // A completed visible request frees budget, but a useful background
    // decode may still be in flight. Finish that batch before trying again.
    private func resumeDeferredWarm() {
        if pendingQuality.isEmpty, deferredWarm, readyForMotion, !loading, beats.indices.contains(position),
           warm == nil || warm?.isCancelled == true {
            prefetch()
        }
    }

    private func pumpQuality() {
        if stagedAnimation == nil { resumeDeferredWarm() }
        while running.count < Self.workerCount, !waiting.isEmpty {
            let job = waiting.removeFirst()
            let id = job.id
            #if DEBUG
            if CommandLine.arguments.contains("--director-steps") {
                print("JOB",position,id,job.edge,CACurrentMediaTime())
                fflush(nil)
            }
            #endif
            let delay = stagedAnimation != nil ? 0 : (proxies.contains(id) ? 120 : 300)
            running[id] = Task(priority:.userInitiated) { [weak self,resident] in
                defer {
                    if !Task.isCancelled, let self {
                        if !canLoadPanels { deferredRefinement = true }
                        if canLoadPanels,
                           let size = (sharp[id] ?? self.images[id]).map({ self.qualitySize($0) }) {
                            let native = sourceSizes[job.url] ?? self.plan.shots[id].nativeSize
                            let limit = native.map { Int(max($0.width,$0.height)) } ?? job.edge
                            if max(size.width,size.height)+1 < min(limit,job.edge) { failedQuality.insert(id) }
                        }
                        #if DEBUG
                        if CommandLine.arguments.contains("--director-steps") {
                            print("DONE",position,id,job.edge,(sharp[id] ?? self.images[id])?.grid.imageSize.width ?? 0,CACurrentMediaTime())
                            fflush(nil)
                        }
                        #endif
                        running[id] = nil
                        pendingQuality.removeAll { $0.id == id }
                        inspectNative([id])
                        pumpQuality()
                        finishStaging()
                    }
                }
                guard !Task.isCancelled else { return }
                guard self?.canLoadPanels == true else { self?.deferredRefinement = true; return }
                // The cache can finish a native level during a cold read, CPU
                // decode or GPU upload. Never cover that level with a smaller copy.
                @MainActor func reuse() async -> Bool {
                    guard !Task.isCancelled, let self, canLoadPanels else { return true }
                    if let current = (sharp[id] ?? self.images[id]).map({ self.qualitySize($0) }),
                       max(current.width,current.height) >= job.edge-1 {
                        refreshTextures()
                        return true
                    }
                    guard let (hit,native) = await resident?.texture(job.url,edge:job.edge) else { return false }
                    guard !Task.isCancelled, canLoadPanels else { return true }
                    let size = qualitySize(hit)
                    if let previous = (sharp[id] ?? self.images[id]).map({ self.qualitySize($0) }),
                       max(size.width,size.height) > max(previous.width,previous.height) {
                        sharp[id] = hit
                        sourceSizes[job.url] = native
                        refreshTextures()
                    }
                    return max(size.width,size.height) >= job.edge-1
                }
                guard !(await reuse()),
                      let (pixels,native) = await Self.decoder.read(job.url,edge:job.edge,resident:resident,coldDelay:delay,navigation:false),
                      !Task.isCancelled, !(await reuse()),
                      let image = try? await TiledImage.make(from:pixels),
                      !Task.isCancelled, let self, canLoadPanels else { return }
                if let native { sourceSizes[job.url] = native }
                if let current = (sharp[id] ?? self.images[id]).map({ self.qualitySize($0) }),
                   max(current.width,current.height) >= max(image.grid.imageSize.width,image.grid.imageSize.height) {
                    refreshTextures()
                    return
                }
                if max(image.grid.imageSize.width,image.grid.imageSize.height) <= 1920 {
                    images[id] = image
                    proxies.remove(id)
                    sharp[id] = nil
                } else {
                    sharp[id] = image
                }
                refreshTextures()
            }
        }
    }

    /// Each new compilation shot takes space from the previous composition
    /// as a whole. At zero travel the old slots are exactly where they were.
    // Rank complete layouts before cropping. Keep a prominent lead, then minimise
    // the area that would need either mirrored margins or a destructive crop.
    nonisolated static func storySlots(aspects:[CGFloat],size:CGSize,share:CGFloat) -> [CGRect] {
        let count = aspects.count
        var best = slots(count:count,size:size,share:share,fraction:1,nested:true)
        guard (2...3).contains(count), size.width > 0, size.height > 0 else { return best }
        let area = size.width*size.height
        func score(_ cells:[CGRect]) -> CGFloat {
            var filled:CGFloat = 0
            for (i,cell) in cells.enumerated() {
                let ratio = cell.width/cell.height/max(0.01,aspects[i])
                filled += cell.width*cell.height*min(ratio,1/ratio)
            }
            return filled/area - 0.24*abs(cells[0].width*cells[0].height/area-share)
        }
        var high = score(best)
        let ideal = aspects[0]*size.height/size.width
        for portion in [share,0.5,0.65,max(count == 2 ? 0.45 : 0.36,min(0.72,ideal))] {
            for columns in (count == 3 ? [false,true] : [false]) {
                let cells = slots(count:count,size:size,share:portion,fraction:1,nested:false,columns:columns)
                let value = score(cells)
                if value > high+0.01 { high = value; best = cells }
            }
        }
        return best
    }

    nonisolated static func slots(count: Int, size: CGSize, share: CGFloat, fraction: CGFloat,
                                  nested: Bool, columns: Bool = false) -> [CGRect] {
        var remaining = CGRect(origin:.zero,size:size)
        guard count > 1 else { return [remaining] }
        if !nested {
            let side = size.width * (1-share)
            if columns && count == 3 {
                return [CGRect(x:side,y:0,width:size.width-side,height:size.height),
                        CGRect(x:side/2,y:0,width:side/2,height:size.height),
                        CGRect(x:0,y:0,width:side/2,height:size.height)]
            }
            let row = size.height / CGFloat(count-1)
            var result = [CGRect(x:side,y:0,width:size.width-side,height:size.height)]
            for i in 1..<count {
                result.append(CGRect(x:0,y:size.height-CGFloat(i)*row,width:side,height:row))
            }
            return result
        }
        var result = [CGRect]()
        for n in stride(from:count, through:2, by:-1) {
            let portion = n == count ? share*fraction : SequenceLabPlan.share(n)
            let vertical = n.isMultiple(of:2)
            let cut = remaining.divided(atDistance:(vertical ? remaining.width : remaining.height)*portion,
                                        from:vertical ? .maxXEdge : .maxYEdge)
            result.append(cut.slice)
            remaining = cut.remainder
        }
        result.append(remaining)
        return result
    }
}

extension SequenceLab {
    private struct NativeRequest:Equatable,Sendable {
        let url:URL
        let size:PixelSize
        let crop:CGRect
        var rect:CGRect { crop.applying(.init(scaleX:CGFloat(size.width),y:CGFloat(size.height))) }
        // Include alignment space for the JPEG decoder. Debit in-flight
        // regions against the same budget as ordinary context refinements.
        var cost:CGFloat { (ceil(rect.width)+128)*(ceil(rect.height)+8) }
    }

    private func regionRequest(_ beat:SequenceLabPlan.Beat) -> NativeRequest? {
        guard let j = beat.nativeCell, beat.panels.indices.contains(j) else { return nil }
        let id = beat.panels[j], shot = plan.shots[SequenceLabPlan.source(id)]
        guard let size = shot.nativeSize, max(size.width,size.height) > 8192,
              let crop = beat.projectedNativeCrop ?? beat.pageCrops[id], CGRect(x:0,y:0,width:1,height:1).contains(crop) else { return nil }
        let request = NativeRequest(url:shot.url,size:PixelSize(width:Int(size.width),height:Int(size.height)),crop:crop)
        return request.cost <= Self.qualityBudget/2 ? request : nil
    }

    // Patch coordinates belong to the texture only. Keep the viewport, manual
    // controls and submitted geometry in original normalized photo space.
    private func bindRegion(_ frame:inout MontageFrame,_ sources:inout [TiledImage],urls:[URL]) {
        guard let patch = nativePatch, beats.indices.contains(position),
              let j = beats[position].nativeCell, urls.indices.contains(j),
              urls[j] == patch.request.url, frame.panels[j].source == patch.request.crop,
              frame.entry.isEmpty else { return }
        let tile = frame.panels[j]
        frame.panels[j] = MontageTile(rect:tile.rect,source:patch.source)
        frame.panels[j].mirrorImage = tile.mirrorImage
        sources[j] = patch.image
    }

    private func mayReadRegion(_ request:NativeRequest) -> Bool {
        guard let id = indices[request.url], images[id] != nil, pendingQuality.isEmpty,
              readyForMotion, !loading else { return false }
        return forecast().prefix(2).contains { regionRequest($0) == request }
    }

    private func stageRegion(_ request:NativeRequest?,visible:Bool) {
        if request == nativeRequest {
            // A speculative snapshot retains only a small mip. If its weak
            // level-zero backing was evicted, materialize the region now.
            guard visible, let request, let nativePatch, nativePatch.source == request.crop,
                  nativePatch.image.availableSize != request.size else { return }
        }
        regionTask?.cancel()
        regionTask = nil
        nativeRequest = nil
        nativePatch = nil
        guard let request, canLoadPanels, let resident else { return }
        nativeRequest = request
        regionTask = Task(priority:visible ? .userInitiated : .utility) { [weak self] in
            defer {
                if !Task.isCancelled {
                    if let self, !canLoadPanels, nativeRequest == request { nativeRequest = nil }
                    self?.finishStaging()
                }
            }
            if let (cached,_) = await resident.texture(request.url,edge:1920),
               cached.availableSize == request.size, !Task.isCancelled,
               let self, nativeRequest == request {
                nativePatch = (request,cached,request.crop)
                if submitted?.urls.contains(request.url) == true { refreshTextures() }
                return
            }
            let bytes = await resident.bytes(request.url)
            guard !Task.isCancelled, self?.canLoadPanels == true else { return }
            // Only use a cold speculative read if the source already has
            // a preview and no decode is competing with it for the file.
            if bytes == nil && !visible && self?.mayReadRegion(request) != true {
                self?.nativeRequest = nil
                if let self, beats.indices.contains(position), regionRequest(beats[position]) == request {
                    stageRegion(request,visible:true)
                }
                return
            }
            defer {
                if !Task.isCancelled, let self, nativeRequest == request, nativePatch == nil {
                    nativeRequest = nil
                    if beats.indices.contains(position), regionRequest(beats[position]) == request,
                       let submitted, canLoadPanels {
                        refine(ids:beats[position].panels,tiles:submitted.frame.panels)
                    }
                }
            }
            guard let patch = try? await Decoder.pool.runCancellable(forCurrent:visible,rank:request.size.width,{ cancellation in
                let data = try Decoder.sourceBytes(request.url,cached:bytes) ?? Data(contentsOf:request.url,options:.mappedIfSafe)
                try cancellation.check()
                let (pixels,box) = try request.url.pathExtension.lowercased() == "jxl"
                    ? JXLDecoder(role:visible ? .current : .other).region(data,size:request.size,rect:request.rect)
                    : TurboJPEGDecoder().region(data,size:request.size,rect:request.rect)
                let source = CGRect(x:(request.rect.minX-box.minX)/box.width,y:(request.rect.minY-box.minY)/box.height,
                                    width:request.rect.width/box.width,height:request.rect.height/box.height)
                try cancellation.check()
                guard let converted = Decoder.converted(pixels,space:resident.space) else { throw DecodeError.unreadable }
                return (converted,source)
            }), !Task.isCancelled, let texture = try? await TiledImage.make(from:patch.0),
                !Task.isCancelled, let self, canLoadPanels, nativeRequest == request else { return }
            nativePatch = (request,texture,patch.1)
            if let submitted, submitted.urls.contains(request.url) { refreshTextures() }
        }
    }
}
