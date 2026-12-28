import AppKit
import LoupeCore
import LoupeRender

struct SequenceLabPlan: Sendable {

    struct Shot: Sendable {
        let url: URL
        let tags: [String]
        let focus: CGRect?
        let pace: Double
        var alternatives: [CGRect] = []
        var gridNumber = 0
        var faces = [CGRect]()
        var portraitBounds = [CGRect]()
        var standalone = false
        var aspect: CGFloat = 1
        var reserve = [CGRect]()
        var action: String?
        var actionSubject: String?
        // A grounded event may describe just one object. The director
        // distinguishes it from a shared region without changing event timing.
        var actionMembers:Int?
        var jointSubject:CGRect? {
            guard let actionSubject, let region = subjects[actionSubject], !region.isEmpty else { return nil }
            let count = actionMembers ?? actionSubject.split(separator:"+").count
            return count >= 2 ? region : nil
        }
        var protectedBand: CGRect?
        var nativeSize: CGSize?
        var planningLimit:DetailLimit?
        var planningSamples = [(CGRect,NativeDetail.Reading)]()

        func widthCrop(in screen:CGSize) -> CGRect? {
            let h = aspect*screen.height/screen.width
            guard standalone, aspect > 1, h >= 0.70, h < 1,
                  let nativeSize, nativeSize.width >= screen.width,
                  let band = protectedBand, band.height <= h else { return nil }
            let top = max(0,min(1-h,band.midY-h/2))
            return CGRect(x:0,y:top,width:1,height:h)
        }
        var regions = [Region]()
        var visual:DirectorFeatures?

        mutating func sampleVisual(_ grid:DirectorGrid, boxes:SubjectBoxes?) {
            var regions = subjects
            for key in closeSubjects.keys where regions[key] == nil {
                regions[key] = boxes?.detections.filter { $0.kind.rawValue == key && $0.score >= 0.65 }
                    .max(by:{ $0.score < $1.score })?.rect
            }
            for i in self.regions.indices { regions["\u{0}"+String(i)] = self.regions[i].box }
            var features = grid.sample(regions)
            for i in self.regions.indices {
                self.regions[i].vector = features.regions.removeValue(forKey:"\u{0}"+String(i)) ?? []
            }
            visual = features
        }
        var accentConfidence:Double = 0
        var attention = [String:Double]()
        var closeSubjects = [String:Double]()
        var subjects = [String:CGRect]()
        var featureKeys = [String]()
        var lenses: [CGRect] { targets + reserve }
        // Use the same bounded probe for ordinary stops and series inserts.
        var probeTargets:[CGRect] {
            var result = Array(targets.prefix(8))
            let keys = subjects.keys.sorted {
                let a = attention[$0] ?? 1, b = attention[$1] ?? 1
                return a == b ? $0 < $1 : a > b
            }
            for box in keys.compactMap({ subjects[$0] }) + reserve {
                if result.count == 8 { break }
                if !result.contains(box) { result.append(box) }
            }
            return result
        }
        var interaction: CGRect? { actionSubject.flatMap { subjects[$0] } }
        var targets: [CGRect] { [focus].compactMap { $0 } + alternatives }
        var trackKeys: [String] {
            if let actionSubject, interaction != nil { return [actionSubject] }
            return subjects.keys.sorted()
        }
        var protectedDetails = [CGRect]()
        struct Details:Sendable {
            var participants = [Int:Participant]()
            var instanceBands = [[CGRect]]()
            var instances:ForegroundMap?
            var foreground:ForegroundMap?
            var silhouette = [CGRect]()
            var quality:CropQuality?
        }
        var stored = Details()
        var storyDetails:StoryDetails?
        var maskFingerprint:Int?
        var qualityFingerprint:Int?
        private var details:Details { storyDetails?.details(for:self) ?? stored }
        var participants:[Int:Participant] { details.participants }
        var instanceBands:[[CGRect]] { details.instanceBands }
        var instances:ForegroundMap? { details.instances }
        var foreground:ForegroundMap? { details.foreground }
        var silhouette:[CGRect] {
            get { details.silhouette }
            set { stored.silhouette = newValue }
        }
        var quality:CropQuality? { details.quality }

        mutating func recordDetails(_ mask:ForegroundMap?,quality:CropQuality?,compact:Bool) {
            setQuality(quality)
            if compact {
                maskFingerprint = mask?.fingerprint
                qualityFingerprint = quality?.fingerprint
                stored.quality = nil
            } else {
                setForeground(mask)
            }
        }

        // An analysis refresh belongs to the next plan, never mix a new
        // segmentation or quality measurement with an earlier edit.
        func restored(_ mask:ForegroundMap?,_ quality:CropQuality?) -> Details {
            var local = self
            local.storyDetails = nil
            if let mask, mask.fingerprint == maskFingerprint { local.setForeground(mask) }
            if let quality, quality.fingerprint == qualityFingerprint { local.stored.quality = quality }
            return local.stored
        }

        var outlines = [[CGRect]]()
        var poseContext = [CGRect]()
        var gestures = [Gesture]()
        var reference:CropQuality.Sample?

        mutating func setQuality(_ map:CropQuality?, candidates:[CGRect]? = nil) {
            stored.quality = map
            guard let map else { reference = nil; return }
            let regions = (candidates ?? lenses).filter { !$0.isEmpty }.map { map.sample($0) }
            reference = map.sample(CGRect(x:0,y:0,width:1,height:1)).including(regions)
        }

        func legibilityLoss(_ target:CGRect) -> Double {
            guard let quality, let reference else { return 0 }
            return quality.sample(target).penalty(relativeTo:reference)
        }

        // Score the actual crop as well as the target. A bright background
        // must not conceal a soft or underexposed subject.
        func cropLoss(_ target:CGRect, crop:CGRect, pixels:CGSize) -> Double {
            let unit = CGRect(x:0,y:0,width:1,height:1)
            let visible = crop.intersection(unit)
            guard !visible.isEmpty, !target.isEmpty else { return 1 }
            var loss = 0.0
            if let quality, let reference {
                let region = quality.sample(target).blended(with:quality.sample(visible),weight:0.23)
                loss = region.penalty(relativeTo:reference)
            }
            if let nativeSize, nativeSize.width > 0, nativeSize.height > 0 {
                let available = min(nativeSize.width*crop.width/max(1,pixels.width),
                                    nativeSize.height*crop.height/max(1,pixels.height))
                if let limit = planningLimit, limit.level != .off, available > 0 {
                    let sample = planningSamples.first { SequenceLabPlan.similar($0.0,target,threshold:0.76) }?.1
                    let risk = zoomLoss(target,native:sample?.loss) ?? 0
                    let forecast = limit.forecast(image:nativeSize,pixels:pixels,target:target,loss:risk,reading:sample)
                    let deficit = max(0,forecast.threshold-forecast.score(1/available))/forecast.threshold
                    let widening = max(0,1-available*forecast.scale)
                    loss += max(deficit,0.65*widening)
                } else {
                    loss += 0.65*max(0,1-available)
                }
            }
            let overlap = target.intersection(visible)
            let clipped = overlap.isEmpty ? 1 : 1-overlap.width*overlap.height/(target.width*target.height)
            loss += 1.5*max(0,clipped)
            if let group = interaction, group.intersects(target), !group.isEmpty {
                let shared = visible.intersection(group)
                let fraction = shared.isEmpty ? 0 : shared.width*shared.height/(group.width*group.height)
                loss += 0.55*max(0,1-fraction)
            }
            return min(1,loss)
        }

        func ranked(_ targets:[CGRect], in cell:CGSize, zoom:CGFloat, pixels:CGSize) -> [Int] {
            guard quality != nil || nativeSize != nil else { return Array(targets.indices) }
            let scores = targets.enumerated().map { i,target -> Double in
                guard !target.isEmpty else { return -10 }
                let crop = detailCrop(target,in:cell,zoom:zoom)
                let loss = cropLoss(target,crop:crop,pixels:pixels)
                let priority = interaction == target ? 0.45 : (subjects[SequenceLabPlan.portraitKey] == target ? 0.29 : 0)
                let linked = instances?.owner(of:target).flatMap { participants[$0] }
                let context = (linked?.keys.count ?? 0) >= 2 ? 0.075 : 0
                return priority + context - 0.065*Double(i) - loss
            }
            return targets.indices.sorted { scores[$0] == scores[$1] ? $0 < $1 : scores[$0] > scores[$1] }
        }

        func detailCrop(_ target: CGRect, in frame: CGSize, zoom: CGFloat, imageAspect: CGFloat? = nil) -> CGRect {
            let ratio = imageAspect ?? aspect
            let fit = min(frame.width/ratio,frame.height)
            let safe = min(frame.width/(ratio*target.width),frame.height/target.height)*0.87
            // Pull back only when the detail is weak. Keep the same focal point.
            let loss = legibilityLoss(target)
            let adjusted = 1 + max(0,zoom-1)*(1-0.62*max(0,loss-0.08))
            let height = max(fit,min(safe,fit*adjusted))
            let w = frame.width/(ratio*height), h = frame.height/height
            func start(_ center: CGFloat,_ span: CGFloat) -> CGFloat {
                span >= 1 ? (1-span)/2 : max(0,min(1-span,center-span/2))
            }
            var area = target
            if let group = interaction, group.intersects(target) {
                let joined = group.union(target)
                // Use spare room to keep both participants in the frame.
                // Shift the shot only as far as needed to clear the seam.
                if joined.width <= w && joined.height <= h { area = joined }
            }
            func position(_ center:CGFloat,_ span:CGFloat,_ low:CGFloat,_ high:CGFloat) -> CGFloat {
                let room = max(0,min(0.055*span,(span-(high-low))/2))
                let shifted = max(high+room-span/2,min(low-room+span/2,center))
                return start(shifted,span)
            }
            let crop = CGRect(x:position(target.midX,w,area.minX,area.maxX),
                              y:position(target.midY,h,area.minY,area.maxY),width:w,height:h)
            return protect(crop,focus:area)
        }

        // A contact sheet reads across rows. Use the widest crop filling
        // the cell, with the same framing rule for lead and supporting views.
        func sheetCrop(_ target:CGRect, in cell:CGSize) -> CGRect {
            let ratio = cell.width / cell.height / aspect
            let w = min(1,ratio), h = min(1,1/ratio)
            let crop = CGRect(x:max(0,min(1-w,target.midX-w/2)),
                              y:max(0,min(1-h,target.midY-h/2)),width:w,height:h)
            return protect(crop,focus:target)
        }

        // Face rectangles miss hair and the back of a turned head. Keep this
        // envelope separate from the point of interest and raw face metadata.
        static func portrait(_ face:CGRect, poses:[[Int:CGPoint]]) -> CGRect {
            let w = face.width, h = face.height
            guard w > 0, h > 0 else { return face }
            var left = 0.30, right = 0.30, top = 0.49
            let matches = poses.filter { pose in
                guard let nose = pose[0] else { return false }
                return face.contains(nose)
            }
            if matches.count == 1, let pose = matches.first, let nose = pose[0] {
                let ears = [15,16].compactMap { pose[$0] }.filter {
                    face.insetBy(dx:-0.4*w,dy:-0.4*h).contains($0)
                }
                // A visible ear behind the nose shifts the skull envelope.
                // Avoid a horizontal correction for a reclining pose.
                if let ear = ears.first, ears.count == 1 {
                    let bias = max(-1,min(1,(ear.x-nose.x)/w))
                    left += max(0,-bias)*0.66
                    right += max(0,bias)*0.66
                }
                if let neck = pose[1] {
                    let dx = (neck.x-nose.x)/w, dy = (neck.y-nose.y)/h
                    if abs(dx) > abs(dy), abs(dx) > 0.5 {
                        left = max(left,dx > 0 ? 0.52 : 0.22)
                        right = max(right,dx < 0 ? 0.52 : 0.22)
                        top = max(top,0.55)
                    }
                }
            }
            return CGRect(x:face.minX-left*w,y:face.minY-top*h,
                          width:w*(1+left+right),height:h*(1+top+0.15))
                .intersection(CGRect(x:0,y:0,width:1,height:1))
        }

        // Normalized image coordinates, including the margins outside a fitted image.
        func protect(_ proposed: CGRect, focus: CGRect?) -> CGRect {
            let unit = CGRect(x:0,y:0,width:1,height:1)
            var crop = proposed
            guard !faces.isEmpty || !protectedDetails.isEmpty || !outlines.isEmpty || !instanceBands.isEmpty || !poseContext.isEmpty else { return proposed }
            var required = (focus ?? .null).intersection(unit)
            let occupancy = required.isEmpty ? 0 : required.width*required.height/(crop.width*crop.height)
            let tight = occupancy >= 0.18 || (!required.isEmpty &&
                max(required.width/crop.width,required.height/crop.height) >= 0.39 &&
                max(crop.width,crop.height) <= 0.48)
            // If a close insert only catches the edge of an unrelated head,
            // slide past it, preserving both the focal point and the scale.
            if tight {
                for (i,face) in faces.enumerated() where crop.intersects(face) && !crop.contains(face) {
                    let head = portraitBounds.indices.contains(i) ? portraitBounds[i] : face
                    guard !required.intersects(head) else { continue }
                    let offsets = [CGPoint(x:head.maxX-crop.minX+crop.width*0.04,y:0),
                                   CGPoint(x:head.minX-crop.maxX-crop.width*0.04,y:0),
                                   CGPoint(x:0,y:head.maxY-crop.minY+crop.height*0.04),
                                   CGPoint(x:0,y:head.minY-crop.maxY-crop.height*0.04)]
                    let safe = required.insetBy(dx:-crop.width*0.08,dy:-crop.height*0.08).intersection(unit)
                    for delta in offsets where abs(delta.x) < crop.width*0.18 && abs(delta.y) < crop.height*0.18 {
                        let moved = crop.offsetBy(dx:delta.x,dy:delta.y)
                        if unit.contains(moved), moved.contains(safe) { crop = moved; break }
                    }
                }
            }
            func include(_ region:CGRect) {
                required = required.union(region.intersection(unit))
                guard !required.isNull, !crop.insetBy(dx:-0.00001,dy:-0.00001).contains(required) else { return }
                let expansion = max(1,required.width/crop.width,required.height/crop.height)
                func origin(_ span: CGFloat, _ center: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
                    if span >= 1 { return (1-span)/2 }
                    return min(min(low,1-span),max(0,high-span,center-span/2))
                }
                let w = crop.width*expansion, h = crop.height*expansion
                crop = CGRect(x:origin(w,crop.midX,required.minX,required.maxX),
                              y:origin(h,crop.midY,required.minY,required.maxY),width:w,height:h)
            }
            if !outlines.isEmpty || !instanceBands.isEmpty || !poseContext.isEmpty || !protectedDetails.isEmpty {
                let context = contourContext(crop,focus:required,tight:tight)
                if context != required && !context.isEmpty { include(context) }
            }
            // A deliberate insert may isolate its subject. In a medium view
            // recover partially visible groups before protecting all faces.
            if !tight {
                for box in protectedDetails where !box.isEmpty && !crop.contains(box.insetBy(dx:-box.width*0.10,dy:-box.height*0.14)) {
                    let visible = box.intersection(proposed)
                    guard !visible.isEmpty, visible.width*visible.height >= box.width*box.height*0.32 else { continue }
                    let padded = box.insetBy(dx:-box.width*0.10,dy:-box.height*0.14).intersection(unit)
                    let union = required.union(padded)
                    guard union.width <= proposed.width*1.25, union.height <= proposed.height*1.25 else { continue }
                    include(padded)
                }
            }
            // A medium crop can miss the face entirely while cutting through
            // the hair or neck. Recover the nearby portrait, but never pull
            // a deliberate close-up back to a distant bystander.
            if !tight && !required.isEmpty {
                for head in portraitBounds where !head.isEmpty && !crop.contains(head) {
                    let near = crop.insetBy(dx:-crop.width*0.06,dy:-crop.height*0.09)
                    let joined = required.union(head)
                    if near.intersects(head), joined.width <= proposed.width*1.26,
                       joined.height <= proposed.height*1.26 { include(head) }
                }
            }
            var included = Set<Int>()
            for _ in 0..<faces.count {
                guard let index = faces.indices.first(where:{ !included.contains($0) && crop.intersects(faces[$0]) }) else { break }
                included.insert(index)
                let face = faces[index]
                let portrait = portraitBounds.indices.contains(index) && (!tight || focus?.intersects(face) == true)
                include(portrait ? portraitBounds[index] : face.insetBy(dx:-face.width*0.08,dy:-face.height*0.08))
            }
            return focus.map { slide(crop,toward:$0) } ?? crop
        }

        var candidate: SequenceDirector.Shot { .init(targets: targets, motif: motif) }
        var motif: String { tags.first ?? "" }
    }
    struct Beat: Sendable, Equatable {
        let lead: Int
        var panels: [Int]
        let seconds: Double
        let chapter: String
        var choices: [Int:Int] = [:]
        var leadShare = 0.67
        var inspection = false
        var studyExtra = false
        var overview = false
        var detailSource: Int?
        var columns = false
        enum Cut: Equatable, Sendable {
            case preview(String), arrival(String), series(String)
        }
        var cut: Cut?
        var matched = [Int:CGRect]()
        var layout = Layout.standard
        var reach = 0
        var detailCeilings = [Int:CGFloat]()
        var pageCrops = [Int:CGRect]()
        var soloFallback: CGRect?
        var settled = false
        var theme:String?
        var mirrorSides = false
        var companion:String?
        var destination: CGRect?
        var widthApproach = false
        var cameraTarget: CGRect?
        var chapterRole: String?
        var replay = false
        var sceneRole:SceneRole?
        var nativeCell:Int?
        // The decoder may need a wider patch. Never feed this back into editing.
        var projectedNativeCrop:CGRect?
        var phraseRole:PhraseRole?
        var phrase:Phrase?
        var spread: CardSpread?
        var lensBox: CGRect?
        var emphasisHold = 1.0
        var windowReason:String?
        var intent:Intent?
        var editorialNote:String?
        var framingScore:Framing?
        var skippedDetail:String?
        var originalFrames = Set<Int>()
        var directedFraming = false
        var quietStep = false
        var spotlight:Int?
        var episode:Episode?
        var cameraCue:CameraCue?
        var cameraTopic:String?

        func wantsDetail(_ id:Int,cell:Int,mode:Int,position:Int,variation:Int,ids:[Int]) -> Bool {
            if detailSource == id || (inspection && cell > 0) || id < 0 { return true }
            guard (mode == 2 || cell == 0), !ids.contains(~id) else { return false }
            // A distant insert must not flip every following crop.
            if directedFraming { return matched[id] != nil || !variation.isMultiple(of:2) }
            return (position-cell+variation) % 2 == 1
        }

        func cameraCrop(from start:CGRect, phase:Double) -> CGRect {
            guard let end = destination, start.width >= end.width*(widthApproach ? 1.12 : 1.35),
                  abs(start.width*end.height-start.height*end.width) < 0.001 else { return start }
            let t = min(1,max(0,(phase-0.08)/0.66))
            let u = t*t*(3-2*t)
            func mix(_ a:CGFloat,_ b:CGFloat) -> CGFloat { a+(b-a)*u }
            return CGRect(x:mix(start.minX,end.minX),y:mix(start.minY,end.minY),
                          width:mix(start.width,end.width),height:mix(start.height,end.height))
        }

        var dwell: Double {
            if destination != nil { return 3.2 }
            if case .preview = cut { return 1.65 }
            if case .arrival = cut { return 2.9 }
            if panels.count >= 4 { return 3.4 }
            if inspection { return 2.6 }
            return 2.2
        }

        static func lensZoom(_ ceiling: CGFloat, study: Bool, cell: Int) -> CGFloat {
            study && cell > 1 ? max(1,ceiling / 1.35) : ceiling
        }
    }
    struct Event: Sendable {
        let scene: Int
        let role: String
        let score: Double
        var climax = false
        var act: Act?
        var stage: String {
            if climax { return "Climax" }
            if phase == .peak { return "Peak" }
            if closing { return role }
            return phase?.rawValue.capitalized ?? role
        }
        typealias Phase = SequenceEvidence.Phase
        var phase:Phase?
        var accent: Bool { phase == .peak || (phase == nil && role == "Accent") }
        var closing: Bool { role == "Close" || role == "Final close" }
    }
    private(set) var shots: [Shot]

    // Snapshot evidence on the planning worker. Late probes may refine a
    // future frame, but cannot reorder an edit already being viewed.
    mutating func prepareQuality(_ limit:DetailLimit, samples:DetailHistory.Evidence) {
        zoomGuard = limit
        for i in shots.indices {
            shots[i].planningLimit = limit
            shots[i].planningSamples = samples[shots[i].url] ?? []
        }
    }
    var useShotSearch = true
    var taste = DirectorTaste()
    var plannedHold = ContextSettings.Hold.normal
    var direction:ContextSettings.Direction?
    var events = [Int:Event]() // Grid numbers survive changes to the local index.
    var viewport = CGSize(width:1600,height:900)
    var zoom: CGFloat = 2.7
    var screenPixels: CGSize?
    var zoomGuard = DetailLimit()
    var allowsCloseUps = true
    var prefersDetail = false
    var emphasis: CompositionOptions.Emphasis = .narrative
    var editorial = true
    var coverage:ContextSettings.Coverage?
    var closeRate = ContextSettings.CloseRate.normal
    var nativeRate = ContextSettings.NativeRate.normal
    var mix = ContextSettings.Mix.balanced
    var accent = ContextSettings.Accent.automatic
    var holdFactor: Double {
        switch emphasis {
        case .wide: 1/0.85
        case .detail: 1.25
        case .contrast: 1/1.22
        case .narrative: 1
        }
    }

    // Inset bit 4 enables inward feathering. The low bits mark the
    // left, top, right and bottom edges nearest protected subjects.
    static func insetMask(crop:CGRect, regions:[CGRect]) -> Int32 {
        guard crop.width > 0, crop.height > 0 else { return 2 }
        var mask:Int32 = 16
        for region in regions where region.intersects(crop) {
            if region.minX-crop.minX < crop.width*0.12 { mask |= 1 }
            if region.minY-crop.minY < crop.height*0.12 { mask |= 2 }
            if crop.maxX-region.maxX < crop.width*0.12 { mask |= 4 }
            if crop.maxY-region.maxY < crop.height*0.12 { mask |= 8 }
        }
        return mask
    }

    static func neighborhood(anchor: Int, count: Int, radius: Int) -> Range<Int> {
        max(0,anchor-radius)..<min(count,anchor+radius+1)
    }

    @concurrent static func index(_ list: Playlist, range: Range<Int>, store: ThumbnailStore, rules: ZoomRules,
                                  setup: DetectorSetup?, maximum: Double, intensity: Double, viewport: CGSize, pinned: [URL:Shot] = [:], compact:Bool = false) async throws -> Self {
        let framing = setup.map { DetectorFraming($0) } ?? SubjectFraming.detector
        var shots = [Shot]()
        for start in stride(from: range.lowerBound, to: range.upperBound, by: 32) {
            try Task.checkCancellation()
            let entries = list.files[start..<range.upperBound].prefix(32).indices.filter {
                let url = list.files[$0]
                return url.isFileURL && Playlist.imageExtensions.contains(url.pathExtension.lowercased())
            }
            let urls = entries.map { list.files[$0] }
            let missing = urls.filter { pinned[$0] == nil }
            let boxes = await store.compositionSubjects(missing,setup:setup)
            let quality = await store.qualityMaps(missing)
            let masks = await store.foregroundMaps(missing)
            let headers = await store.headerFacts(missing)
            let dimensions = headers.compactMapValues { facts -> CGSize? in
                guard let width = facts.width, let height = facts.height, width > 0, height > 0 else { return nil }
                return CGSize(width:width,height:height)
            }
            var stamps = [URL: FileStamp]()
            for url in missing { stamps[url] = list.stamps[url] }
            let grids = await store.directorGrids(stamps)
            let cues = await store.cameraActions(stamps)
            for (gridIndex,url) in zip(entries,urls) {
                try Task.checkCancellation()
                if var saved = pinned[url] {
                    saved.gridNumber = gridIndex+1
                    shots.append(saved)
                    continue
                }
                var shot = plannedShot(quality:quality[url],url:url,gridIndex:gridIndex,dimensions:dimensions[url],boxes:boxes[url],
                                         cues:cues[url] ?? [],rules:rules,maximum:maximum,intensity:intensity,viewport:viewport,framing:framing,instances:masks[url])
                if let grid = grids[url] { shot.sampleVisual(grid,boxes:boxes[url]) }
                shot.recordDetails(masks[url],quality:quality[url],compact:compact)
                shots.append(shot)
            }
            await Task.yield()
        }
        blendReferences(&shots,excluding:pinned)
        return Self(shots: shots)
    }

    static func blendReferences(_ shots:inout [Shot], excluding:[URL:Shot] = [:]) {
        let raw = shots.map(\.reference)
        for i in shots.indices {
            guard let base = raw[i], excluding[shots[i].url] == nil else { continue }
            var local = base
            var count = 1
            for j in [i-1,i+1] where shots.indices.contains(j) {
                guard let peer = raw[j], abs(shots[j].gridNumber-shots[i].gridNumber) == 1,
                      shots[j].action == shots[i].action,
                      shots[j].url.deletingLastPathComponent() == shots[i].url.deletingLastPathComponent() else { continue }
                count += 1
                local = local.blended(with:peer,weight:1/Double(count))
            }
            shots[i].reference = base.blended(with:local,weight:0.5)
        }
    }

    static func plannedShot(quality:CropQuality? = nil, url:URL, gridIndex:Int, dimensions:CGSize?, boxes:SubjectBoxes?,
                            cues:[CameraAction], rules:ZoomRules, maximum:Double, intensity:Double, viewport:CGSize, framing:DetectorFraming = SubjectFraming.detector, instances:ForegroundMap? = nil) -> Shot {
        let aspect = dimensions.map { $0.width/$0.height }
        let signals = rules.composition.sceneContext ? cues : []
        let confidence = signals.filter(\.signalsAccent).map(\.confidence).max() ?? 0
        var tags = [String]()
        var subjects = [String:CGRect]()
        for cue in cues where !tags.contains(cue.label) { tags.append(cue.label) }
        var cue: CameraAction?
        var pair: MontageEdit.Interaction?
        var faces = [CGRect]()
        var standalone = false
        var band: CGRect?
        var focus: CGRect?
        var alternatives = [CGRect]()
        var reserve = [CGRect]()
        var protectedDetails = [CGRect]()
        var attention = [String:Double]()
        var closeSubjects = [String:Double]()
        let oriented = boxes.flatMap { $0.applied && $0.version == SubjectBoxes.version ? $0 : nil }
        if var b = oriented {
            if rules.detector == nil { b.detections = [] }
            for hit in b.detections where hit.score >= 0.65 && !tags.contains(hit.kind.rawValue) {
                tags.append(hit.kind.rawValue)
            }
            protectedDetails = b.detections.compactMap { hit -> CGRect? in
                let r = hit.rect
                guard hit.score >= 0.65, !r.isEmpty, max(r.width,r.height) < 0.62,
                      framing.panelDetails.contains(hit.kind) || framing.directorRear.contains(hit.kind)
                        || framing.pairedKinds.contains(hit.kind) || framing.panelReserve.contains(hit.kind)
                else { return nil }
                return r
            }.prefix(12).map { $0 }
            faces = Array(b.faces.prefix(8))
            if faces.isEmpty {
                faces = b.detections.filter { $0.score >= 0.65 && framing.heads.contains($0.kind) }
                    .prefix(8).map(\.rect)
            }
            if faces.count == 1 { subjects[SubjectKind.face.rawValue] = faces[0] }
            else if faces.count > 1 {
                let parts = b.detections.filter { $0.score >= 0.65 && framing.portraitCompanions.contains($0.kind) }.map(\.rect)
                let linked = faces.filter { portraitGroup(face:$0,parts:instances?.companions(of:$0,among:parts) ?? parts,poses:b.poses ?? []) != nil }
                if linked.count == 1 { subjects[SubjectKind.face.rawValue] = linked[0] }
            }
            // Visibility controls solo inserts only. Preserve the original
            // detections for interaction inference and edge protection.
            let featured = framing.featuredDetails.union(framing.portraitCompanions)
            func eligible(_ kind:SubjectKind,_ rect:CGRect) -> Bool {
                !framing.visibilityRequired.contains(kind) || readable(rect,on:quality)
            }
            for hit in b.detections where hit.score >= 0.65 && (rules.chain.contains(hit.kind) || featured.contains(hit.kind)) {
                guard eligible(hit.kind,hit.rect) else { continue }
                let box = hit.rect
                guard !box.isEmpty else { continue }
                let key = hit.kind.rawValue
                // A finished close view is evidence for editing, never a request to zoom again.
                if max(box.width,box.height) >= 0.65 {
                    let floor = featured.contains(hit.kind) ? (framing.visibilityRequired.contains(hit.kind) ? 3.8 : 2.8) : 0
                    let weight = max(floor,rules.composition.weights[hit.kind] ?? 1)
                    closeSubjects[key] = max(closeSubjects[key] ?? 0, weight)
                    continue
                }
                if let old = subjects[key], old.width*old.height >= box.width*box.height { continue }
                if subjects.count >= 8 && !featured.contains(hit.kind) { continue }
                subjects[key] = box
            }
            // The profile supplies priorities. Saliency is a weak spatial
            // hint, never a gaze direction or an action label.
            for kind in rules.chain + [.face] {
                let key = kind.rawValue
                guard let rect = subjects[key] else { continue }
                let signal = b.saliency.contains { $0.contains(CGPoint(x:rect.midX,y:rect.midY)) }
                let weight = rules.composition.weights[kind] ?? 1
                attention[key] = weight * (signal ? 1.18 : 1) * (kind == .face ? 1.08 : 1)
            }
            for kind in featured where subjects[kind.rawValue] != nil {
                let floor = framing.visibilityRequired.contains(kind) ? 3.8 : 2.8
                attention[kind.rawValue] = max(floor,attention[kind.rawValue] ?? 0)
            }
            // Edge-to-edge detections without a wider pose often describe
            // a photograph that is already a close shot.
            standalone = faces.isEmpty && (b.poses ?? []).isEmpty && b.detections.contains {
                $0.score >= 0.65 && $0.rect.width >= 0.94 && $0.rect.height >= 0.94
            }
            if standalone {
                // Ignore the whole-frame box as a framing constraint.
                // Preserve interior subjects. Edge fragments already
                // truncated by the photographer do not set the band.
                let regions = b.detections.filter { hit in
                    let r = hit.rect
                    return hit.score >= 0.65 && r.minX > 0.01 && r.maxX < 0.99 &&
                        r.minY >= 0 && r.maxY <= 1 && r.width*r.height > 0.003
                }.map(\.rect)
                if !regions.isEmpty {
                    band = regions.reduce(CGRect.null) { $0.union($1) }.insetBy(dx:0,dy:-0.01)
                }
            }
            if !b.faces.isEmpty { tags.append("Portrait") }
            if b.people.count > 1 { tags.append("Group") }
            let view = ViewTransform(imageSize:dimensions ?? viewport,viewSize:viewport)
            var local = rules
            local.composition.actions = []
            local.applyActions(cues,boxes:b,framing:framing)
            cue = local.composition.actions.first
            if cue == nil && local.composition.sceneContext && !b.detections.isEmpty {
                // Geometry can justify a joint crop, never an action label.
                let scene = MontageEdit.analyze(boxes:b,plans:[],options:local.composition,
                                                pose:false,aspect:aspect,framing:framing)
                pair = scene.interactions.first { $0.members.count >= 2 }
                if let pair {
                    subjects[pair.name] = pair.frame
                    alternatives.append(pair.frame)
                }
            }
            if let cue, let area = cue.interactionBounds {
                subjects[cue.subject.rawValue] = area
                alternatives.append(area)
            }
            if let action = cue?.subject.rawValue ?? pair?.name, subjects[action] != nil {
                attention[action] = max(6,attention[action] ?? 0)
            } else if faces.count == 1, let face = faces.first, b.people.count <= 1 {
                let parts = b.pairedForFraming(framing).detections.filter {
                    $0.score >= 0.65 && framing.portraitCompanions.contains($0.kind)
                }.map(\.rect)
                if let joint = portraitGroup(face:face,parts:instances?.companions(of:face,among:parts) ?? parts,poses:b.poses ?? []) {
                    subjects[portraitKey] = joint
                    attention[portraitKey] = 5
                    alternatives.insert(joint,at:0)
                    for kind in framing.heads.union([.face]) { attention[kind.rawValue] = 0.8 }
                }
            }
            b.detections.removeAll { !eligible($0.kind,$0.rect) }
            let plan = CinematicPath.plan(from: view, boxes: b, chain: local.chain,
                options: local.composition, size: local.subjectSize, maximumFitScale: maximum,
                intensity: intensity, director: true, framing:framing)
            let candidates = plan.views.compactMap { plan.finalCrop(for: $0)?.subjectBounds }
                + b.faces + b.saliency + b.people + b.objects
            let supplemental = b.detections.filter {
                $0.score >= 0.65 && rules.chain.contains($0.kind)
            }.map(\.rect)
            let featuredRects = framing.featuredDetails.compactMap { subjects[$0.rawValue] }.sorted {
                ($0.minY,$0.minX,$0.width,$0.height) < ($1.minY,$1.minX,$1.width,$1.height)
            }
            for rect in candidates + featuredRects + supplemental where !rect.isEmpty {
                // A face can protect a crop without becoming a separate
                // shot. Keep the participants together in detail cells.
                if let area = cue?.interactionBounds ?? pair?.frame {
                    let shared = rect.intersection(area)
                    if shared.isNull || shared.width*shared.height < area.width*area.height*0.85 { continue }
                }
                guard !alternatives.contains(where: {
                    let overlap = rect.intersection($0)
                    return !overlap.isNull && overlap.width * overlap.height > 0.65 * max(rect.width * rect.height, $0.width * $0.height)
                }) else { continue }
                alternatives.append(rect)
                if alternatives.count == 8 { break }
            }
            reserve = Array(alternatives.dropFirst(4))
            alternatives = Array(alternatives.prefix(4))
            if !alternatives.isEmpty { focus = alternatives.removeFirst() }
        }
        if let aspect = aspect { tags.append(aspect > 1 ? "Landscape format" : "Portrait format") }
        return Shot(url: url, tags: tags, focus: focus, pace: (cue?.dwell ?? 1)/(cue?.speed ?? 1), alternatives: alternatives, gridNumber:gridIndex+1,
                          faces:faces, portraitBounds:faces.map { Shot.portrait($0,poses:boxes?.poses ?? []) }, standalone:standalone, aspect:aspect ?? 1,reserve:reserve,
                          action:cue?.label ?? signals.first(where:{ !$0.signalsAccent })?.label,
                          actionSubject:cue?.subject.rawValue ?? pair?.name,
                          actionMembers:cue.map { $0.subject.parts.count } ?? pair?.members.count,protectedBand:band,nativeSize:dimensions,
                          regions:Region.collect(oriented,subjects:subjects,faces:faces),
                          accentConfidence:confidence,attention:attention,closeSubjects:closeSubjects,subjects:subjects,
                          featureKeys:framing.portraitCompanions.union(framing.featuredDetails).map(\.rawValue)
                              .filter { subjects[$0] != nil }.sorted(),protectedDetails:protectedDetails,
                          outlines:oriented?.outlines ?? [],
                          poseContext:Shot.poseBands(oriented?.poses ?? [],aspect:aspect ?? 1),
                          gestures:(oriented?.poses ?? []).prefix(8).compactMap(Gesture.init))
    }

    func window(_ i: Int, size: Int, limit: Int) -> Beat {
        let first = max(0, min(i - size / 2, shots.count - size))
        let range = first..<min(shots.count, first + size)
        let lead = shots[i]
        func cost(_ j: Int) -> Double {
            let other = shots[j]
            let penalty = other.motif == lead.motif ? 0.0 : 3.0
            return penalty + Double(abs(j-i)) + abs((other.focus?.midX ?? 0.5) - (lead.focus?.midX ?? 0.5))
        }
        let ranked = range.filter { $0 != i && (limit > 0 || !fullPage($0)) }.sorted { cost($0) < cost($1) }
        let count = limit > 0 ? limit : min(4, 2 + ranked.filter { cost($0) < 3 }.count / 2)
        return Beat(lead: i, panels: [i] + ranked.prefix(count-1), seconds: 0, chapter: lead.motif)
    }

    // A second panel of an existing source uses the complement of its
    // index. Its layer moves independently and shares the decoded image.
    static func source(_ id: Int) -> Int { id < 0 ? ~id : id }

    func passage(_ i: Int, size: Int, limit: Int, detail: ContextSettings.Detail = .balanced) -> [Beat] {
        let reach = min(size, shots.count)
        let lead = shots[i]
        let opening = window(i,size:size,limit:limit)
        if lead.standalone && limit == 0 {
            let whole = Beat(lead:i,panels:[i],seconds:0,chapter:lead.motif,overview:true)
            guard reach > 1 else { return [whole] }
            let peer = i > 0 ? i-1 : i+1
            let tail = i == shots.count-2 && i > 0 ? [i+1] : []
            let bridge = Beat(lead:i,panels:[i,peer]+tail,seconds:0,chapter:lead.motif,
                              leadShare:lead.aspect < 1 ? 0.43 : 0.65,overview:true)
            return detail == .quick ? [bridge] : [bridge,whole]
        }
        let ranked = window(i,size:size,limit:reach).panels.filter { $0 == i || limit > 0 || !fullPage($0) }
        let ids = ranked.sorted()
        let story = reach >= 5 && detail != .quick && limit != 1
        let cue = story ? sceneChange(at:i,ids:ids) : nil
        let change = cue?.index
        let route = SequenceDirector.route(ids.map { shots[$0].candidate })
        guard route.count == ids.count else { return [opening] }
        let choices = Dictionary(uniqueKeysWithValues:zip(ids,route))
        let annotated = ids.contains { !shots[$0].targets.isEmpty }
        let neighbors = ranked.dropFirst().filter { limit > 0 || !shots[$0].standalone || abs($0-i) == 1 }
        let budget = detail.windowStops(reach)
        var result = [Beat]()
        var used = Set<Int>()
        for phase in 0..<budget {
            let last = phase == budget-1
            // On entry keep the preceding shot, on exit introduce the next.
            // A standalone neighbor participates only as a complete view.
            let bridge = phase == 0 ? i-1 : i+1
            var pool = neighbors.filter { !used.contains($0) }
            if neighbors.contains(bridge) && (phase == 0 || last) && (phase == 0 || !used.contains(bridge)) {
                pool.removeAll { $0 == bridge }
                pool.insert(bridge,at:0)
            }
            pool += neighbors.filter { used.contains($0) }
            let addInset = phase % 2 == 1 && detail == .balanced && !lead.standalone &&
                lead.targets.contains { max($0.width,$0.height) < 0.55 }
            if addInset { pool.insert(~i,at:limit == 2 ? 0 : min(1,pool.count)) }
            let auto = addInset ? 3 : last && phase > 0 ? 2 : annotated && phase == 0 ? 2 : opening.panels.count
            var panels = [i] + pool.prefix(max(0,(limit > 0 ? limit : auto)-1))
            // The last photo has no successor to carry it into another view.
            if phase == 0, limit == 0, i == shots.count-2, neighbors.contains(i+1), !panels.contains(i+1) {
                panels.append(i+1)
            }
            var cut: Beat.Cut?
            if let change, let action = cue?.label {
                if change == i && phase == 0 {
                    cut = .arrival(action)
                } else if change > i {
                    // Let the active event resolve before introducing the next chapter.
                    let event = events[lead.gridNumber]
                    let reserve = limit == 0 && (event?.climax == true || event?.phase == .peak ||
                        event?.phase == .onset || event?.act?.peak == lead.gridNumber)
                    if last && !reserve && (limit == 0 || limit == 2) {
                        panels = [i,change]
                        cut = .preview(action)
                    } else if limit == 0 {
                        panels.removeAll { $0 >= change }
                    }
                }
            }
            guard !result.contains(where:{ Set($0.panels) == Set(panels) }) else { continue }
            used.formUnion(panels)
            var picks = choices
            let support = panels.dropFirst().first { $0 >= 0 && !shots[$0].targets.isEmpty }
            if let support, let index = shots[support].targets.firstIndex(where:{ max($0.width,$0.height) < 0.5 }) {
                picks[support] = index
            }
            if addInset, let index = lead.targets.firstIndex(where:{ max($0.width,$0.height) < 0.55 }) {
                picks[i] = index
            }
            var share: CGFloat = panels.count == 2 ? (lead.aspect < 1 ? 0.46 : 0.65) : 0.60
            if case .preview = cut { share = lead.aspect < 1 ? 0.55 : 0.73 }
            if case .arrival = cut { share = lead.aspect < 1 ? 0.54 : 0.70 }
            result.append(Beat(lead:i,panels:panels,seconds:0,chapter:lead.motif,choices:picks,
                               leadShare:share,overview:phase == 0 || addInset || cut != nil,
                               detailSource:cut != nil || addInset ? nil : support,cut:cut))
            if case .preview(let label) = cut, let change, !shots[change].standalone,
               let target = shots[change].subjects[shots[change].actionSubject ?? label] {
                result[result.count-1].matched[change] = target
            }
        }
        // Keep later actions out of the inspections preceding the preview.
        let boundary = change.flatMap { $0 > i ? $0 : nil } ?? shots.count
        let local = ids.filter { $0 < boundary }
        let localChoices = choices.filter { $0.key < boundary }
        // Compare targets in a common slot. Different slot shapes can make
        // an identical detail pass the projected-overlap check twice.
        var opened = [Int:CGRect]()
        if limit == 0, let first = result.first, first.panels.count == 2,
           let peer = first.detailSource, let pick = first.choices[peer],
           shots[peer].targets.indices.contains(pick) {
            let region = shots[peer].targets[pick]
            opened[peer] = region
        }
        if detail.explores {
            // Keep the same distributed pass at both depths. Study then exhausts
            // unused lenses of this anchor and its nearest eligible partner.
            let groupSize = limit == 2 ? 1 : min(3,max(2,size/2))
            let group = (lead.gridNumber-1)/groupSize
            let peers = local.filter { (shots[$0].gridNumber-1)/groupSize == group && !shots[$0].standalone }
            let partner = neighbors.first { $0 < boundary && !shots[$0].standalone && !shots[$0].lenses.isEmpty }
            let pair = [i] + (limit == 2 ? [] : [partner].compactMap { $0 })
            let inserts = inspections(lead:i,candidates:peers,choices:localChoices,limit:limit,chapter:lead.motif,
                                      distribute:true,study:detail == .study,opened:opened,extraCandidates:pair)
            result.insert(contentsOf:inserts,at:max(1,result.count-1))
        }
        if story && detail.explores && change == nil {
            let matches = series(at:i,ids:local,limit:limit,study:detail == .study)
            result.insert(contentsOf:matches,at:max(1,result.count-1))
        }
        return result
    }

    // An action needs two consecutive supporting photos. Introduce it only
    // when the second enters reach, then give it the lead at the boundary.
    private func sceneChange(at i: Int, ids: [Int]) -> (index:Int,label:String)? {
        guard let first = ids.first, let last = ids.last else { return nil }
        func begins(_ k: Int) -> String? {
            guard k > first, k < last, shots[k].gridNumber+1 == shots[k+1].gridNumber,
                  shots[k-1].gridNumber+1 == shots[k].gridNumber else { return nil }
            if let action = shots[k].action {
                guard action != shots[k-1].action, shots[k+1].action == action else { return nil }
                return action
            }
            // Without an action cue require evidence on both sides of the
            // cut. An unanalysed photograph is not evidence of absence.
            guard k-2 >= first, shots[k-2].gridNumber+2 == shots[k].gridNumber,
                  !shots[k-2].subjects.isEmpty, !shots[k-1].subjects.isEmpty else { return nil }
            let fresh = shots[k].subjects.keys.filter { key in
                shots[k+1].subjects[key] != nil && shots[k-1].subjects[key] == nil &&
                    shots[k-2].subjects[key] == nil
            }
            return fresh.sorted().max { a,b in
                func weight(_ key: String) -> CGFloat {
                    guard let r = shots[k].subjects[key] else { return 0 }
                    return r.width*r.height
                }
                return weight(a) < weight(b)
            }
        }
        if let label = begins(i) { return (i,label) }
        // Remind the viewer immediately before the change even when its
        // first preview was several anchors earlier in a wide window.
        if ids.count >= 7, let label = begins(i+1) { return (i+1,label) }
        let next = i+ids.count/2-1
        guard next > i, let label = begins(next),
              (i..<next).allSatisfy({ shots[$0].action == shots[i].action && shots[$0].subjects[label] == nil })
        else { return nil }
        return (next,label)
    }

    // Prefer a local peak in subject movement or size change. Comparing
    // adjacent candidate centers keeps the same strip out of the next step.
    private func series(at i: Int, ids: [Int], limit: Int, study: Bool) -> [Beat] {
        let lead = shots[i]
        guard !lead.subjects.isEmpty, limit <= 3, let first = ids.first, let last = ids.last,
              first < i, i < last else { return [] }
        func contrast(_ k: Int, _ key: String) -> CGFloat {
            guard first < k, k < last,
                  let a = shots[k-1].subjects[key], let b = shots[k].subjects[key],
                  let c = shots[k+1].subjects[key] else { return 0 }
            func distance(_ x: CGRect, _ y: CGRect) -> CGFloat {
                hypot(x.midX-y.midX,x.midY-y.midY) + abs(x.width-y.width) + abs(x.height-y.height)
            }
            return distance(a,b)+distance(b,c)
        }
        let count = limit == 2 ? 2 : 3
        func strongest(_ k: Int) -> CGFloat {
            shots[k].trackKeys.map { contrast(k,$0) }.max() ?? 0
        }
        let peak = strongest(i)
        guard peak >= 0.12, peak > strongest(i-1), peak >= strongest(i+1) else { return [] }
        let keys = lead.trackKeys.filter { key in
            let score = contrast(i,key)
            return score >= 0.12 && score > contrast(i-1,key) && score >= contrast(i+1,key)
        }.sorted { a,b in
            let left = contrast(i,a), right = contrast(i,b)
            return left == right ? a < b : left > right
        }
        var result = [Beat]()
        var prior = [Int:CGRect]()
        for key in keys {
            let left = i-1, right = i+1
            guard (left...right).allSatisfy({ !shots[$0].standalone && shots[$0].action == lead.action }),
                  shots[left].gridNumber+2 == shots[right].gridNumber else { continue }
            let panels = count == 2 ? [i,right] : [i,left,right]
            let share = 1/CGFloat(count)
            let slots = SequenceLab.slots(count:count,size:viewport,share:share,fraction:1,nested:false,columns:true)
            var matched = [Int:CGRect]()
            for (j,k) in panels.enumerated() {
                guard let target = shots[k].subjects[key] else { continue }
                let crop = shots[k].detailCrop(target,in:slots[j].size,zoom:zoom)
                let visible = crop.intersection(CGRect(x:0,y:0,width:1,height:1))
                guard visible.width*visible.height < 0.72,
                      visible.width*visible.height >= crop.width*crop.height*0.75,
                      min(target.width/crop.width,target.height/crop.height) >= 0.12,
                      prior[k].map({ !Self.similar($0,crop,threshold:0.6) }) ?? true else { continue }
                matched[k] = target
            }
            guard matched.count == count else { continue }
            result.append(Beat(lead:i,panels:panels,seconds:0,chapter:lead.motif,
                               leadShare:share,columns:true,cut:.series(key),matched:matched))
            if !study || result.count == 2 { break }
            for (j,k) in panels.enumerated() {
                if let target = matched[k] { prior[k] = shots[k].detailCrop(target,in:slots[j].size,zoom:zoom) }
            }
        }
        return result
    }

    // One overview anchors the viewer while the side cells spend their
    // budget on previously unseen targets. Never pair two details of the
    // same source in one composition. Missing evidence adds no extra stop.
    func inspections(lead:Int, candidates:[Int], choices:[Int:Int], limit:Int, chapter:String,
                     distribute:Bool = false, study:Bool = false, opened:[Int:CGRect] = [:],
                     extraCandidates:[Int]? = nil) -> [Beat] {
        let seen = opened.mapValues { [$0] }
        var base = inspectionPass(lead:lead,candidates:candidates,choices:choices,limit:limit,chapter:chapter,
                                  distribute:distribute,study:false,seen:seen)
        guard study, allowsCloseUps else { return base }
        var covered = seen
        for j in base.indices {
            for id in base[j].panels.dropFirst() {
                let source = Self.source(id)
                guard let pick = base[j].choices[source], shots[source].lenses.indices.contains(pick) else { continue }
                covered[source,default:[]].append(shots[source].lenses[pick])
                base[j].detailCeilings[id] = zoom
            }
        }
        let extras = inspectionPass(lead:lead,candidates:extraCandidates ?? candidates,choices:choices,
                                    limit:limit,chapter:chapter,distribute:false,study:true,seen:covered)
        return base + extras
    }

    private func inspectionPass(lead:Int,candidates:[Int],choices:[Int:Int],limit:Int,chapter:String,
                                distribute:Bool,study:Bool,seen initial:[Int:[CGRect]]) -> [Beat] {
        let capacity = (limit == 0 ? 3 : limit) - 1
        guard allowsCloseUps, capacity > 0 else { return [] }
        var pending = [(Int,[Int])]()
        let panelWidth = viewport.width * (prefersDetail ? 0.64 : 0.45)
        let rows = max(1,min(capacity,candidates.count))
        let slot = CGSize(width:panelWidth,height:viewport.height/CGFloat(rows))
        var seen = initial
        func seenBefore(_ id: Int, _ box: CGRect) -> Bool {
            (seen[id] ?? []).contains { prior in
                let common = CGSize(width:panelWidth,height:viewport.height)
                let a = shots[id].detailCrop(prior,in:common,zoom:zoom)
                let b = shots[id].detailCrop(box,in:common,zoom:zoom)
                return Self.similar(a,b) || (hypot(a.midX-b.midX,a.midY-b.midY) < 0.045 &&
                    max(a.width,b.width) < min(a.width,b.width)*1.4)
            }
        }
        for (ordinal,id) in candidates.enumerated() {
            if shots[id].standalone { continue }
            let targets = study || prefersDetail ? shots[id].lenses : shots[id].targets
            var selected = [Int]()
            var viewed = [CGRect]()
            let scale = (screenPixels?.width ?? viewport.width)/max(1,viewport.width)
            let pixels = CGSize(width:slot.width*scale,height:slot.height*scale)
            for index in shots[id].ranked(targets,in:slot,zoom:zoom,pixels:pixels) {
                let box = targets[index]
                guard !box.isEmpty, max(box.width,box.height) < 0.75 else { continue }
                let projected = shots[id].detailCrop(box,in:slot,zoom:zoom)
                let visible = projected.intersection(CGRect(x:0,y:0,width:1,height:1))
                guard visible.width*visible.height < 0.85 else { continue }
                guard !viewed.contains(where: { other in
                    Self.similar(visible,other)
                }) else { continue }
                viewed.append(visible)
                selected.append(index)
            }
            if study && id != lead && selected.count > 1 {
                // Stagger neighboring shots so two portraits do not occupy
                // the supporting cells at the same point of a run.
                selected.append(selected.removeFirst())
            }
            if distribute {
                selected = selected.enumerated().compactMap { offset, target in
                    candidates[(ordinal + offset) % candidates.count] == lead ? target : nil
                }
            }
            selected.removeAll { seenBefore(id,targets[$0]) }
            if !selected.isEmpty { pending.append((id,selected)) }
        }
        var result = [Beat]()
        var history = [Int:[CGRect]]()
        while !pending.isEmpty {
            var panels = [lead], picks = choices
            for _ in 0..<min(capacity,pending.count) {
                var (source,targets) = pending.removeFirst()
                panels.append(source == lead ? ~lead : source)
                picks[source] = targets.removeFirst()
                if !targets.isEmpty { pending.append((source,targets)) }
            }
            // Spend a spare cell on a contextual match instead of stretching
            // a single detail into a narrow full-height strip.
            if (distribute || study) && panels.count == 2 && panels[1] < 0 && capacity > 1 {
                let peers = choices.keys.filter { $0 != lead && !shots[$0].standalone }
                    .sorted { (abs($0-lead),$0) < (abs($1-lead),$1) }
                for peer in peers {
                    if distribute && result.last?.panels.contains(peer) == true { continue }
                    let lenses = study || prefersDetail ? shots[peer].lenses : shots[peer].targets
                    guard let pick = lenses.indices.first(where: { index in
                        let target = lenses[index]
                        guard max(target.width,target.height) < 0.55, !seenBefore(peer,target) else { return false }
                        let view = shots[peer].detailCrop(target,in:slot,zoom:zoom)
                        if distribute, let leadPick = picks[lead], shots[lead].targets.indices.contains(leadPick),
                           Self.similar(view,shots[lead].detailCrop(shots[lead].targets[leadPick],in:slot,zoom:zoom),threshold:0.60) { return false }
                        return !(history[peer] ?? []).contains { Self.similar($0,view) }
                    }) else { continue }
                    picks[peer] = pick
                    panels.append(peer)
                    break
                }
            }
            let columns = shots[lead].aspect <= 1 && panels.count == 3
            let share = columns ? 0.37 : prefersDetail && panels.count == 2 ? 0.36 : 0.55
            var views = [Int:CGRect]()
            // Recalculate after assignment. Removing one slot changes the aspect
            // and effective magnification of all remaining slots.
            while panels.count > 1 {
                views.removeAll(keepingCapacity:true)
                let slots = SequenceLab.slots(count:panels.count,size:viewport,share:share,
                                              fraction:1,nested:false,columns:columns)
                var rejected: Int?
                for (j,id) in panels.enumerated().dropFirst() {
                    let source = Self.source(id)
                    let shot = shots[source]
                    let lenses = study || prefersDetail ? shot.lenses : shot.targets
                    guard let pick = picks[source], lenses.indices.contains(pick) else { continue }
                    let ceiling = Beat.lensZoom(zoom,study:study,cell:j)
                    func projected(_ index: Int) -> CGRect {
                        shot.detailCrop(lenses[index],in:slots[j].size,zoom:ceiling)
                    }
                    var crop = projected(pick)
                    if study && id >= 0 {
                        // The same pose on adjacent photos often puts matching
                        // details in identical positions. Prefer a countershot.
                        func repeated(_ v: CGRect) -> Bool {
                            (history[source] ?? []).contains { Self.similar($0,v,threshold:0.62) } ||
                                views.values.contains { Self.similar($0,v,threshold:0.50) }
                        }
                        if repeated(crop) {
                            guard let other = lenses.indices.first(where: {
                                max(lenses[$0].width,lenses[$0].height) < 0.65 && !repeated(projected($0))
                            }) else {
                                rejected = j
                                break
                            }
                            picks[source] = other
                            crop = projected(other)
                        }
                    }
                    let visible = crop.intersection(CGRect(x:0,y:0,width:1,height:1))
                    let overviewWidth = min(slots[0].width,slots[0].height*shot.aspect)
                    if limit == 0 && id < 0 && slots[j].width/crop.width < MontageFrame.minimumDetailGain*overviewWidth {
                        rejected = j
                        break
                    }
                    views[source] = visible
                }
                guard let rejected else { break }
                panels.remove(at:rejected)
            }
            guard panels.count > 1, views.contains(where: { source,crop in
                !(history[source] ?? []).contains { old in
                    Self.similar(crop,old)
                }
            }) else { continue }
            for (source,crop) in views {
                history[source,default:[]].append(crop)
                if let pick = picks[source] { seen[source,default:[]].append(shots[source].lenses[pick]) }
            }
            // Only side cells carry an inspection target. The overview has no lens.
            picks = picks.filter { panels.dropFirst().contains($0.key) || panels.dropFirst().contains(~$0.key) }
            result.append(Beat(lead:lead,panels:panels,seconds:1.8*shots[lead].pace,chapter:chapter,
                               choices:picks,leadShare:share,inspection:true,studyExtra:study,columns:columns))
        }
        return result
    }

    static func similar(_ a: CGRect, _ b: CGRect, threshold: CGFloat = 0.78) -> Bool {
        let unit = CGRect(x:0,y:0,width:1,height:1)
        let a = a.intersection(unit), b = b.intersection(unit)
        let overlap = a.intersection(b)
        return !overlap.isNull && overlap.width*overlap.height > threshold*max(a.width*a.height,b.width*b.height)
    }

    static func share(_ count: Int) -> CGFloat {
        count == 2 ? 0.58 : count == 3 ? 0.52 : 0.46
    }

    var spansFolders: Bool {
        guard let root = shots.first?.url.deletingLastPathComponent() else { return false }
        return shots.contains { $0.url.deletingLastPathComponent() != root }
    }

    // A story uses contiguous scenes. Reappearing labels must never pull a
    // later photograph back into an earlier scene. A theme filters the story.
    private func storyChapters(_ stages:[String]) -> [(String,[Int])] {
        var chapters = [(String,[Int])]()
        let wanted = Set(stages)
        var previous = -2
        for i in shots.indices {
            if Task.isCancelled { return [] }
            let shot = shots[i]
            guard wanted.isEmpty || !wanted.isDisjoint(with:shot.tags) else { continue }
            let key = shot.action ?? shot.motif
            let confirmed = i+1 < shots.count && (shots[i+1].action ?? shots[i+1].motif) == key
            let boundary = i > 0 && (shots[i-1].url.deletingLastPathComponent() != shot.url.deletingLastPathComponent()
                || (shot.gridNumber > 0 && shots[i-1].gridNumber+1 != shot.gridNumber))
            if i != previous+1 || boundary || (confirmed && key != chapters.last?.0) {
                chapters.append((key,[]))
            }
            chapters[chapters.count-1].1.append(i)
            previous = i
        }
        return chapters
    }

    // Each value belongs to a grid position, independently of panel counts,
    // context width, playback time and the order in which photos are visited.
    func eventMap() -> [Int:Event] {
        var result = [Int:Event]()
        var seen = Set<String>()
        var maximum = 0.12
        var strongest: Int?
        let chapters = storyChapters([])
        for (scene,item) in chapters.enumerated() {
            let (name,ids) = item
            let returning = !seen.insert(name).inserted
            var peak: Int?
            var high = 0.12
            for id in ids {
                if Task.isCancelled { return [:] }
                let shot = shots[id]
                let change = Double(movement(at:id))
                let energy = change + max(0,1-shot.pace) + (shot.interaction == nil ? 0 : min(change,0.35))
                if id != ids.first && id != ids.last && energy > high {
                    peak = id
                    high = energy
                    if energy > maximum { maximum = energy; strongest = shot.gridNumber }
                }
                let role = id == ids.last ? (scene == chapters.count-1 ? "Final close" : "Close")
                    : id == ids.first ? (returning ? "Return" : "Opening") : "Development"
                result[shot.gridNumber] = Event(scene:scene,role:role,score:energy)
            }
            if let peak { result[shots[peak].gridNumber] = Event(scene:scene,role:"Accent",score:high) }
        }
        // A global score can time a cut, but cannot supply a crop. Confirm two
        // observations within three frames, bridging one missed observation.
        // A sustained label is one event, not a new peak on every photograph.
        let runs = SequenceEvidence.runs(count:shots.count,continuous:{ i in
            shots[i].gridNumber == shots[i-1].gridNumber+1 &&
                shots[i].url.deletingLastPathComponent() == shots[i-1].url.deletingLastPathComponent()
        },confidence:{ shots[$0].accentConfidence })
        for run in runs {
            for i in run.range {
                result[shots[i].gridNumber]?.phase = i == run.peak ? .peak : i < run.peak ? .onset : .release
            }
        }
        if let best = runs.max(by:{ $0.strength < $1.strength }) { strongest = shots[best.peak].gridNumber }
        if let strongest { result[strongest]?.climax = true }
        groupChapters(chapters, events:&result)
        return result
    }

    // Select one fixed, ordered pool from the actual edit. Repeated detail
    // screens never give a source extra votes. Favor a new scene first,
    // then a genuinely different view, with stable ties in playback order.
    func highlights(_ edit:[Beat], width:Int, detail:ContextSettings.Detail) -> [Beat] {
        let map = events.isEmpty ? eventMap() : events
        let ids = edit.compactMap { !$0.inspection && !$0.replay ? $0.lead : nil }
        guard !ids.isEmpty else { return [] }
        let sceneCount = Set(ids.compactMap { map[shots[$0].gridNumber]?.scene }).count
        let adaptive = ContextSettings.widths.first { $0 >= sceneCount } ?? 11
        let capacity = min(width == 0 ? adaptive : width, ids.count)
        var selected = Set<Int>(), scenes = Set<Int>()
        var chosen = [Int]()
        for _ in 0..<capacity {
            var winner: Int?
            var best = -Double.infinity
            for id in ids where !selected.contains(id) {
                if Task.isCancelled { return [] }
                let shot = shots[id]
                guard let event = map[shot.gridNumber] else { continue }
                let target = shot.interaction ?? shot.focus
                let repeated = chosen.contains { prior in
                    let other = shots[prior]
                    guard map[other.gridNumber]?.scene == event.scene else { return false }
                    if let target, let area = other.interaction ?? other.focus {
                        return Self.similar(target,area,threshold:0.72)
                    }
                    return abs(shot.gridNumber-other.gridNumber) < 3
                }
                if repeated { continue }
                var score = min(1,event.score)
                if !scenes.contains(event.scene) { score += 5 }
                if event.climax { score += 1 }
                if event.accent { score += 0.8 }
                if shot.interaction != nil { score += 1 }
                if target != nil { score += 0.5 }
                if emphasis == .wide && event.closing { score += 1.2 }
                if emphasis == .detail && shot.interaction != nil { score += 1 }
                if let target {
                    let crop = shot.detailCrop(target,in:viewport,zoom:zoom)
                    score -= 1.6*shot.cropLoss(target,crop:crop,pixels:screenPixels ?? viewport)
                }
                if score > best { best = score; winner = id }
            }
            guard let id = winner, let event = map[shots[id].gridNumber] else { break }
            chosen.append(id)
            selected.insert(id)
            scenes.insert(event.scene)
        }
        let ordered = ids.filter { selected.contains($0) }
        let seconds: Double = switch detail {
        case .quick: 4
        case .balanced: 5
        case .detailed: 6
        case .study: 7
        }
        return ordered.map { id in
            let shot = shots[id]
            var beat = Beat(lead:id,panels:[id],seconds:seconds,chapter:shot.action ?? shot.motif,
                            overview:true,chapterRole:"Best moments",replay:true)
            if !shot.standalone && allowsCloseUps {
                beat.cameraTarget = shot.interaction ?? shot.focus
            }
            return beat
        }
    }

    func timeline(stages:[String], limit:Int, detail:ContextSettings.Detail, replayWidth:Int?) -> [Beat] {
        let edit = compilation(stages:stages,limit:limit,detail:detail)
        guard let replayWidth, !Task.isCancelled else { return edit }
        return edit + highlights(edit,width:replayWidth,detail:detail)
    }

    func compilation(stages: [String], limit: Int, detail: ContextSettings.Detail = .balanced) -> [Beat] {
        var chapters = [(String, [Int])]()
        let anthology = spansFolders
        if !anthology {
            chapters = storyChapters(stages)
        } else if stages.isEmpty {
            var order = [String](), groups = [String: [Int]]()
            for i in shots.indices {
                let key = shots[i].motif
                if groups[key] == nil { order.append(key) }
                groups[key, default: []].append(i)
            }
            for key in order { chapters.append((key, groups[key] ?? [])) }
        } else {
            var used = Set<Int>()
            for stage in stages {
                let ids = shots.indices.filter { shots[$0].tags.contains(stage) && used.insert($0).inserted }
                if !ids.isEmpty { chapters.append((stage, ids)) }
            }
        }
        let map = events.isEmpty ? eventMap() : events
        var result = [Beat]()
        var lastStrip = -8
        var lastFeature = -6
        var opened = Set<String>()
        for (chapterIndex, item) in chapters.enumerated() {
            let (chapter,ids) = item
            let returning = !opened.insert(chapter).inserted
            let route = SequenceDirector.route(ids.map { shots[$0].candidate })
            guard route.count == ids.count else { return [] }
            var run = [Int]()
            var inspected = Set<Int>()
            let peak = ids.dropFirst().dropLast().filter { map[shots[$0].gridNumber]?.accent == true }
                .max { (map[shots[$0].gridNumber]?.score ?? 0) < (map[shots[$1].gridNumber]?.score ?? 0) }
            var usedStrip = false
            for (p, i) in ids.enumerated() {
                if Task.isCancelled { return [] }
                let shot = shots[i]
                let end = p == ids.count - 1
                let cap = limit > 0 ? limit : detail == .quick ? 2 : (shot.pace < 1 ? 4 : 3)
                let event = map[shot.gridNumber]
                let featured = i == peak || event?.phase == .peak || event?.climax == true
                if limit == 0 && fullPage(i) {
                    run.removeAll()
                    result.append(Beat(lead:i,panels:[i],seconds:3*shot.pace,chapter:chapter,overview:true,
                                       pageCrops:[i:CGRect(x:0,y:0,width:1,height:1)],settled:true))
                    continue
                }
                let solo = limit == 0 && (shot.standalone || featured)
                if run.count >= cap || end || solo || (limit == 0 && run.last.map({ shots[$0].standalone }) == true) { run = [] }
                run.append(i)
                let weight: Double
                if end { weight = chapterIndex == chapters.count-1 ? 1.8 : 1.55 }
                else if event?.phase == .peak { weight = event?.climax == true ? 1.85 : 1.5 }
                else if p == 0 { weight = returning ? 1.1 : 1.3 }
                else if i == peak { weight = map[shot.gridNumber]?.climax == true ? 1.65 : 1.35 }
                else { weight = run.count > 1 ? 0.76 : 1 }
                var choices = [Int:Int]()
                for (distance,id) in run.reversed().enumerated() { choices[id] = route[p-distance] }
                let share = Self.share(run.count)
                let tempo = switch detail {
                case .quick: 1.6
                case .balanced: 2.4
                case .detailed: 2.7
                case .study: 3.2
                }
                var primary = Beat(lead:i,panels:run.reversed(),seconds:tempo*weight*shot.pace,
                                   chapter:chapter,choices:choices,leadShare:share)
                primary.overview = p == 0 || end
                primary.chapterRole = end ? "Close" : p == 0 ? "Opening" : i == peak ? "Accent" : "Development"
                if limit == 0, detail != .quick, p == 1, run.count == 2,
                   let target = shots[run[0]].interaction, let subject = shot.interaction,
                   (subject.minX > 0.40 || subject.maxX < 0.60) {
                    primary.layout = .rounded
                    primary.matched[run[0]] = target
                }
                if p == 0 && chapterIndex > 0 {
                    primary.cut = .arrival(chapter)
                    if returning && !end { primary.chapterRole = "Return" }
                }
                if featured, !end, !shot.standalone, detail != .quick,
                   emphasis != .wide || prefersDetail, let area = shot.interaction {
                    primary.matched[i] = area
                }
                if let phase = event?.phase, !end {
                    primary.chapterRole = phase.rawValue
                    if phase == .peak && shot.interaction == nil { primary.overview = true }
                }
                if end && !anthology && chapterIndex == chapters.count-1 { primary.chapterRole = "Final close" }
                // Story can only quote shots already introduced in this chapter.
                let history = min(p,7)
                if limit == 0, detail.explores, !usedStrip, !end, !featured, !anthology, p >= 4,
                   result.count-lastStrip >= 8, ids[p-4] == i-4,
                   let comparison = filmPage(i,reach:history+1,history:(i-history)...i) ?? comparison(i,reach:5,detail:detail,history:(i-4)...i),
                   comparison.panels.count >= 3 {
                    usedStrip = true
                    lastStrip = result.count
                    primary.panels = comparison.panels
                    primary.layout = comparison.layout
                    primary.pageCrops = comparison.pageCrops
                    primary.cut = comparison.cut
                    primary.matched = comparison.matched
                    primary.detailCeilings = comparison.detailCeilings
                }
                if limit == 0, detail.explores, run.count == 3, !usedStrip, result.count-lastStrip >= 8,
                   (screenPixels == nil || p < 2 || ids.count < 6) {
                    // A comparison belongs after all three shots are known.
                    // Align the same subject across the run when possible.
                    let keys = shot.trackKeys.filter { key in
                        run.allSatisfy { shots[$0].subjects[key] != nil && shots[$0].action == shot.action }
                    }
                    if let key = keys.first(where:{ key in
                        let boxes = run.compactMap { shots[$0].subjects[key] }
                        return boxes.dropFirst().contains { !Self.similar(boxes[0],$0,threshold:0.65) }
                    }) {
                        usedStrip = true
                        lastStrip = result.count
                        primary.layout = .strip
                        primary.cut = .series(key)
                        for id in run { primary.matched[id] = shots[id].subjects[key] }
                    }
                }
                result.append(primary)
                if (detail == .detailed || detail == .study) && (end || featured || run.count == cap || p == ids.count-2 || (limit == 0 && shots[ids[p+1]].standalone)) {
                    let fresh = run.reversed().filter { id in
                        inspected.insert(id).inserted && !(primary.matched[id] != nil && shots[id].interaction != nil)
                    }
                    var inserts = inspections(lead:i,candidates:fresh,choices:choices,limit:limit,chapter:chapter,study:detail == .study)
                    if limit == 0, !end, !primary.isCollection, result.count-lastFeature >= 6,
                       let insert = spotlight([i],excluding:inserts+[primary],chapter:chapter) {
                        inserts.append(insert)
                        lastFeature = result.count
                    }
                    if limit == 0 { promoteDetail(&inserts,avoiding:inserts.last?.matched[~i]) }
                    // The detail layout already includes the lead overview.
                    // Leave the clean final photograph as the single closing beat.
                    result.insert(contentsOf:inserts,at:end ? result.count-1 : result.count)
                    run.removeAll()
                }
            }
        }
        if limit == 0 {
            var memory = EditMemory()
            vary(&result,memory:&memory)
            editDetails(&result,mode:.story,detail:detail)
            finishPages(&result, map:anthology ? [:] : map, story:true, detail:detail)
            if direction != nil { result = phrases(finalStops(directed(result,window:nil)),story:true) }
        }
        return result
    }
}
