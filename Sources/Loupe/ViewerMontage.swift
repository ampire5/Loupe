import Foundation
import LoupeCore
import LoupeRender
import QuartzCore

struct MontageTuning: Equatable, Sendable, Codable {
    var speed = 1.0
    var dwell = 1.0
    var zoom = 1.0

    var valid: Bool { (0.5...2).contains(speed) && (0.5...3).contains(dwell) && (0.6...2).contains(zoom) }
}

/// The middle of a split is the part with all panels visible. Stretch that
/// interval independently of entry and exit, retaining the source edit for seeks.
struct MontageTiming: Sendable {
    struct Segment: Sendable {
        let end, sourceEnd, rate: Double
    }
    let segments: [Segment]
    let duration: Double

    init(_ edit: MontageEdit, tuning: MontageTuning) {
        var tuning = tuning
        switch edit.scene.emphasis {
        case .wide: tuning.speed *= 0.85
        case .detail: tuning.dwell *= 1.25
        case .contrast: tuning.speed *= 1.22
        case .narrative: break
        }
        if let cue = edit.scene.action {
            tuning.speed *= cue.speed
            tuning.dwell *= cue.dwell
        }
        var list = [Segment]()
        var elapsed = 0.0
        var source = 0.0
        func append(_ length: Double, _ factor: Double) {
            elapsed += length * factor
            source += length
            list.append(Segment(end: elapsed, sourceEnd: source, rate: 1/factor))
        }
        for beat in edit.beats {
            if beat.kind == .still { append(beat.duration, tuning.dwell) }
            else if MontageEdit.splits.contains(beat.kind) {
                append(beat.duration * 0.34, 1/tuning.speed)
                append(beat.duration * 0.32, tuning.dwell)
                append(beat.duration * 0.34, 1/tuning.speed)
            } else { append(beat.duration, 1/tuning.speed) }
        }
        segments = list
        duration = elapsed
    }

    func sourceTime(_ time: Double) -> Double {
        guard let item = segments.first(where: { time <= $0.end }) else { return segments.last?.sourceEnd ?? 0 }
        return max(0,item.sourceEnd - (item.end - time)*item.rate)
    }

    func playbackTime(_ source: Double) -> Double {
        guard let item = segments.first(where: { source <= $0.sourceEnd }) else { return duration }
        return max(0,item.end - (item.sourceEnd-source)/item.rate)
    }
}

struct MontageOptions: Equatable, Sendable, Codable {
    var tuning = MontageTuning()
    static let changed = Notification.Name("Loupe.MontageOptions.changed")
    private static let key = "viewer.montage.options.v1"

    static func load(from defaults: UserDefaults) -> Self {
        guard let data = defaults.data(forKey: key),
              let options = try? JSONDecoder().decode(Self.self, from: data),
              options.tuning.valid, (0...5).contains(options.panels), (0...128).contains(options.softness) else { return Self() }
        return options
    }

    func save(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }

    var panels = 1
    var softness = 48.0
    var curved = true
    var flipped = false
    var pose = true
    var context = true
    var flow = false
    // Optional for compatibility with previously saved options.
    var keepLayout: Bool?
    var sharpReflections: Bool?
    var reflection: Reflection?

    enum Reflection: String, Codable, CaseIterable, Sendable {
        case edges, automatic, vertical, horizontal, quad

        func plan(_ scene: MontageEdit.Scene, crop: CGRect) -> MontageFold {
            switch self {
            case .edges: return .none
            case .vertical: return .vertical
            case .horizontal: return .horizontal
            case .quad: return .quad
            case .automatic: break
            }
            // Work in oriented photo space once per plan. Keep the subject on
            // the original side and prefer a clear gap near the middle.
            guard let lead = scene.semantic ?? scene.anchor ?? scene.body ?? scene.targets.first,
                  !lead.isEmpty, lead.intersects(crop) else { return .none }
            let protected = scene.protectedDetails + scene.members
            var best: MontageFold = .none
            var cost = CGFloat.infinity
            for vertical in [true, false] {
                let start = vertical ? crop.minX : crop.minY
                let extent = vertical ? crop.width : crop.height
                let lo = ((vertical ? lead.minX : lead.minY) - start) / extent
                let hi = ((vertical ? lead.maxX : lead.maxY) - start) / extent
                for keepLow in [true, false] {
                    let edge = keepLow ? hi : 1 - lo
                    // At least a fifth of the image must remain for the reflection.
                    guard edge < 0.77 else { continue }
                    for gap: CGFloat in [0.03, 0.07, 0.12, 0.19, 0.26] {
                        let cut = max(0.5, edge + gap)
                        guard cut <= 0.8 else { continue }
                        let axis = start + (keepLow ? cut : 1 - cut) * extent
                        guard axis > 0, axis < 1 else { continue }
                        var score = cut - 0.5
                        for box in protected {
                            let a = vertical ? box.minX : box.minY
                            let b = vertical ? box.maxX : box.maxY
                            if a - 0.015 * extent < axis && axis < b + 0.015 * extent { score = .infinity; break }
                            if keepLow ? a > axis : b < axis { score += 0.12 }
                        }
                        if score < cost {
                            cost = score
                            best = .subject(vertical:vertical, position:axis, keepLow:keepLow)
                        }
                    }
                }
            }
            return best
        }
    }

    func fold(for scene: MontageEdit.Scene, crop: CGRect? = nil) -> MontageFold {
        if usesSymmetry(scene) { return .none }
        let choice = reflection ?? .edges
        return choice.plan(scene, crop: crop ?? CGRect(x:0,y:0,width:1,height:1))
    }

    func usesSymmetry(_ scene: MontageEdit.Scene) -> Bool {
        scene.emphasis == .contrast && (reflection == nil || reflection == .automatic)
    }

    func movingFold(for scene: MontageEdit.Scene) -> MontageFold {
        guard usesSymmetry(scene) else { return fold(for:scene) }
        guard let line = scene.symmetry() else { return .none }
        return .subject(vertical:line.vertical,position:line.axis,keepLow:line.keepLow)
    }

    var limit: Int { panels == 0 ? 5 : panels }
}

struct MontageFrame: Sendable, Equatable {
    var panels: [MontageTile]
    var softness: Double
    var curved: Bool
    var sharpReflections = false
    var fold: MontageFold = .none
    var foldOpacity: Float = 1
    private let viewport: CGSize

    mutating func applyFold(_ candidate: MontageFold, edit: MontageEdit, time: Double, options: MontageOptions) {
        fold = candidate
        foldOpacity = 1
        guard candidate != .none, options.usesSymmetry(edit.scene) else { return }
        fold = .none
        guard panels.count > 1, let panel = panels.first,
              case let .subject(vertical,axis,_) = candidate,
              let beat = edit.beats.last(where: { time >= $0.start }),
              [.fold,.turn,.relay].contains(beat.kind), beat.duration > 0 else { return }
        let phase = (time-beat.start)/beat.duration
        let pos = vertical ? (axis-panel.source.minX)/panel.source.width : (axis-panel.source.minY)/panel.source.height
        // Ease out before the landing and whenever the seam leaves the visible panel.
        let amount = min(1, (min(phase,1-phase)-0.08)/0.24, (min(pos,1-pos)-0.18)/0.16)
        guard amount > 0 else { return }
        fold = candidate
        foldOpacity = Float(amount*amount*(3-2*amount))
    }

    init(edit: MontageEdit, time: Double, view: ViewTransform, options: MontageOptions) {
        // The edit owns all moving lenses. In particular, never reassign
        // an overview as a seam crosses a projected-size threshold.
        let raw = edit.frame(time,size:view.viewSize,softness:options.softness,
                             curved:options.curved,zoom:options.tuning.zoom)
        self.init(raw,transform:view,maximumFitScale:edit.scene.maximumFitScale)
        sharpReflections = options.sharpReflections == true
    }

    init(_ raw: [SIMD4<Float>], transform: ViewTransform, zoom: Double = 1, scene: MontageEdit.Scene? = nil,
         maximumFitScale: CGFloat? = nil) {
        viewport = transform.viewSize
        var raw = raw
        if zoom != 1, let scene {
            for i in 0..<Int(raw[0].w) {
                let v = raw[i+6]
                let rect = CGRect(x:CGFloat(v.x),y:CGFloat(v.y),width:CGFloat(v.z),height:CGFloat(v.w))
                let shot = scene.tunedShot(rect,zoom:zoom)
                raw[i+6] = SIMD4(Float(shot.minX),Float(shot.minY),Float(shot.width),Float(shot.height))
            }
        }
        let maximumScale = (maximumFitScale ?? scene?.maximumFitScale).map { CGFloat(transform.fitScale) * $0 }
        let data = MontageEdit.limitPixels(consume raw, source: transform.imageSize, pixels: transform.viewSize,
                                           maximumScale: maximumScale)
        func rect(_ v: SIMD4<Float>) -> CGRect {
            CGRect(x: CGFloat(v.x), y: CGFloat(v.y), width: CGFloat(v.z), height: CGFloat(v.w))
        }
        panels = (0..<Int(data[0].w)).map { MontageTile(rect: rect(data[$0+1]), source: rect(data[$0+6])) }
        softness = abs(Double(data[0].z))
        curved = data[0].z < 0
        if panels.count > 1, let scene { widenRedundantInsert(scene) }
    }

    // Compare projected pixels after the native-resolution limit. Fade the
    // correction as a seam moves so a near-tie cannot flip the camera.
    private mutating func widenRedundantInsert(_ scene: MontageEdit.Scene) {
        guard let body = scene.body, !body.isEmpty, let hero = panels.max(by: {
            $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height
        }) else { return }
        func ramp(_ value: CGFloat) -> CGFloat {
            let x = min(1, max(0, value))
            return x*x*(3-2*x)
        }
        let area = hero.rect.width * hero.rect.height
        let scale = hero.rect.width / hero.source.width
        for i in panels.indices {
            let tile = panels[i], box = tile.rect, crop = tile.source
            let gain = box.width / crop.width / scale
            let weight = ramp((0.95 - box.width*box.height/area)/0.25) * ramp((1.18-gain)/0.16)
            guard weight > 0 else { continue }
            let overlap = crop.intersection(hero.source)
            let coverage = overlap.width * overlap.height / (crop.width * crop.height)
            let blend = weight * ramp((coverage - 0.58)/0.30)
            guard blend > 0 else { continue }
            let q = crop.width/crop.height
            let w = max(crop.width, min(max(body.width,body.height*q)*1.04, 1.15*min(1,q)))
            guard w > crop.width else { continue }
            func origin(_ center: CGFloat, _ length: CGFloat) -> CGFloat {
                length >= 1 ? (1-length)/2 : min(1-length,max(0,center-length/2))
            }
            let width = crop.width + (w-crop.width)*blend
            let x = crop.minX + (origin(body.midX,w)-crop.minX)*blend
            let y = crop.minY + (origin(body.midY,w/q)-crop.minY)*blend
            panels[i] = MontageTile(rect: box, source: CGRect(x:x,y:y,width:width,height:width/q))
            break
        }
    }

    // Run once per composition, never on the display clock. Each insert must
    // reveal another region, enlarge a visible detail, or establish context.
    static let minimumDetailGain: CGFloat = 1.4

    // Compare what survives native pixel limiting, including clipped margins.
    func repeatsView(in size: CGSize) -> Bool {
        let full = CGRect(x:0,y:0,width:1,height:1)
        func area(_ r: CGRect) -> CGFloat { r.isNull ? 0 : r.width*r.height }
        for (i,a) in panels.enumerated() where area(a.rect) >= size.width*size.height*0.06 {
            for b in panels.dropFirst(i+1) where area(b.rect) >= size.width*size.height*0.06 {
                let (small,big) = area(a.rect) < area(b.rect) ? (a,b) : (b,a)
                let crop = small.source.intersection(full), other = big.source.intersection(full)
                let overlap = area(crop.intersection(other))
                guard overlap > 0 else { continue }
                let gain = (small.rect.width/small.source.width)/(big.rect.width/big.source.width)
                if overlap >= 0.8 * (area(crop)+area(other)-overlap)
                    || (overlap >= 0.8 * area(crop) && gain < Self.minimumDetailGain) { return true }
            }
        }
        return false
    }

    mutating func distribute(_ scene: MontageEdit.Scene, view: ViewTransform, zoom: Double, allowPatches: Bool = true) -> Bool {
        guard panels.count > 1, let hero = panels.first else { return true }
        let full = CGRect(x:0,y:0,width:1,height:1)
        let aspect = view.imageSize.width / view.imageSize.height
        let room = MontageEdit.headroom(view.imageSize, view.viewSize)
        let allowance = min(MontageEdit.pixelAllowance(view.imageSize,view.viewSize),
                            scene.maximumFitScale.map { view.fitScale * $0 } ?? .infinity)
        let main = hero.source.intersection(full)
        let group = scene.interactions.map(\.frame)
        let details = scene.panelDetails + scene.interactions.flatMap(\.members)
        let candidates = group + details + scene.targets + MontageEdit.interests(scene, aspect:aspect)
        let context = scene.body ?? candidates.reduce(CGRect.null) { $0.union($1) }
        let overview = context.isEmpty || context.width * context.height < 0.18 ? full : context
        func area(_ r: CGRect) -> CGFloat { r.isNull ? 0 : r.width*r.height }
        func scale(_ tile: MontageTile) -> CGFloat { tile.rect.width/tile.source.width }
        func fit(_ r: CGRect, in box: CGRect, wide: Bool) -> CGRect {
            let q = box.width/box.height/aspect
            let fit = max(r.width,r.height*q)
            let native = box.width / view.imageSize.width / allowance
            let padding = scene.insets.contains(r) ? max(1.35,1.7/zoom) : max(1.03,1.16/zoom)
            let requested = wide ? min(fit*1.03,1.15*min(1,q)) : fit*padding
            let w = max(native,requested)
            let h = w/q
            func origin(_ center: CGFloat, _ length: CGFloat) -> CGFloat {
                length >= 1 ? (1-length)/2 : min(1-length,max(0,center-length/2))
            }
            return CGRect(x:origin(r.midX,w),y:origin(r.midY,h),width:w,height:h)
        }
        var remaining = Array(panels.indices.dropFirst())
        var placed = [hero]
        var chosen = [CGRect]()
        func place(_ index: Int, _ crop: CGRect, _ subject: CGRect) {
            panels[index] = MontageTile(rect:panels[index].rect,source:crop)
            placed.append(panels[index])
            chosen.append(subject)
            remaining.removeAll { $0 == index }
        }
        // Put a single establishing shot in the cell that wastes least area.
        if area(overview.intersection(main)) < 0.74 * area(overview) {
            func cost(_ index: Int) -> CGFloat {
                let box = panels[index].rect
                return abs(log(box.width / box.height / aspect * overview.height / overview.width))
                    + area(box)/area(hero.rect)
            }
            if let i = remaining.min(by: { cost($0) < cost($1) }) {
                let crop = fit(overview,in:panels[i].rect,wide:true)
                if area(crop.intersection(main)) < 0.8 * area(crop.intersection(full)) {
                    place(i,crop,overview)
                }
            }
        }
        // Evaluate the final, clamped UVs. Disjoint detections can still
        // produce identical crops at an edge or on a low-resolution source.
        func merit(_ region: CGRect, _ box: CGRect, _ crop: CGRect) -> CGFloat? {
            let visible = crop.intersection(full)
            guard !visible.isEmpty, area(visible) >= 0.70 * area(crop) else { return nil }
            let px = box.width/crop.width
            if scene.insets.contains(region) {
                // Compare actual screen pixels, not normalized crop widths.
                guard room >= 2, px >= 1.6 * scale(hero),
                      min(region.width/crop.width,region.height/crop.height) >= 0.14,
                      placed.contains(where: { $0.source.contains(region) }) else { return nil }
            } else {
                for pair in scene.paired {
                    let covered = area(crop.intersection(pair))
                    if covered > 0.22 * min(area(crop),area(pair)),
                       !crop.insetBy(dx:-0.0001,dy:-0.0001).contains(pair) { return nil }
                }
            }
            var novelty: CGFloat = 1
            for old in placed {
                let prior = old.source.intersection(full)
                let overlap = area(visible.intersection(prior))
                let gain = px / scale(old)
                if overlap > 0.65 * max(area(visible),area(prior)) { return nil }
                if overlap > 0.80 * area(visible) && gain < Self.minimumDetailGain { return nil }
                if prior.contains(region) && gain < Self.minimumDetailGain { return nil }
                novelty = min(novelty, 1-overlap/area(visible))
            }
            let fill = min(1,area(region)/area(crop))
            return novelty + fill * 0.75
        }
        let ordered = remaining.sorted { area(panels[$0].rect) > area(panels[$1].rect) }
        let fallback = [(0.25,0.3),(0.75,0.7),(0.75,0.3),(0.25,0.7),(0.5,0.5)].map {
            CGRect(x:$0.0-0.1,y:$0.1-0.1,width:0.2,height:0.2)
        }
        var complete = true
        for i in ordered {
            let box = panels[i].rect
            var best: (CGRect,CGRect,CGFloat)?
            for pool in [candidates, scene.insets, scene.reserve, allowPatches ? fallback : []] {
                for (rank,r) in pool.enumerated() where !r.isEmpty && !scene.isIsolatedHand(r) {
                    guard !chosen.contains(where: {
                        area($0.intersection(r)) > 0.62 * max(area($0),area(r))
                    }) else { continue }
                    let crop = fit(r,in:box,wide:false)
                    guard let score = merit(r,box,crop) else { continue }
                    // Preserve a distinct face or contextual countershot before a
                    // second detail from the same region in a reduced grid.
                    let countershot: CGFloat = scene.role(r) == .face && !main.contains(r) ? 0.45 : 0
                    let value = score + 0.6 / CGFloat(rank+1) + countershot
                    if value > (best?.2 ?? -1) { best = (r,crop,value) }
                }
                if best != nil { break }
            }
            if let (target,crop,_) = best {
                place(i,crop,target)
            } else {
                // If the pixel budget defeats every enlargement, use a
                // continuous slice of the wide image, not another miniature.
                let size = view.viewSize
                let q = size.width / size.height / aspect
                let w = max(1,q, size.width / view.imageSize.width / allowance), h = w/q
                let slice = CGRect(x:(1-w)/2+box.minX/size.width*w, y:(1-h)/2+box.minY/size.height*h,
                                   width:box.width/size.width*w,height:box.height/size.height*h)
                place(i,slice,slice)
                complete = false
            }
        }
        return complete
    }

    mutating func adjust(at point: CGPoint, delta: CGPoint, factor: CGFloat, image: CGSize) {
        guard let i = panels.lastIndex(where: { $0.rect.contains(point) }) else { return }
        let tile = panels[i], r = tile.source, b = tile.rect
        let scale = max(b.width / image.width / r.width, b.height / image.height / r.height)
        let allowance = MontageEdit.landscapeAllowance(image,viewport) ?? 1
        let f = min(max(1, 3 / min(r.width,r.height)), max(factor, min(1,scale/allowance)))
        func origin(_ v: CGFloat, _ length: CGFloat) -> CGFloat {
            length >= 1 ? (1 - length)/2 : min(max(0,v),1-length)
        }
        var local = CGPoint(x:point.x-b.minX, y:point.y-b.minY)
        var drag = delta
        if i == 0 && panels.count > 1 {
            if (fold == .vertical || fold == .quad) && local.x > b.width / 2 {
                local.x = b.width - local.x
                drag.x.negate()
            }
            if (fold == .horizontal || fold == .quad) && local.y > b.height / 2 {
                local.y = b.height - local.y
                drag.y.negate()
            }
        }
        let x = r.minX + (local.x*(1-f)-drag.x)*r.width/b.width
        let y = r.minY + (local.y*(1-f)-drag.y)*r.height/b.height
        panels[i] = MontageTile(rect:b, source:CGRect(x:origin(x,r.width*f),y:origin(y,r.height*f),
                                                     width:r.width*f,height:r.height*f))
    }
}

/// Immutable geometry and timing only. Textures and residency remain owned by RenderLoop.
final class MontageFlight: ViewerMotion {
    let owner: URL
    let presentation = ViewerMotionPresentation()
    let from: ViewTransform
    let edit: MontageEdit
    let started: CFTimeInterval
    let options: MontageOptions
    let offset: Double
    let velocity: Double
    let timing: MontageTiming
    let fold: MontageFold

    init(owner: URL, from: ViewTransform, edit: MontageEdit, options: MontageOptions,
         offset: Double, velocity: Double = 1, started: Double = CACurrentMediaTime()) {
        self.owner = owner
        self.from = from
        self.edit = edit
        fold = options.movingFold(for:edit.scene)
        self.options = options
        self.started = started
        self.offset = offset
        self.velocity = velocity
        timing = MontageTiming(edit,tuning:options.tuning)
    }

    // Integrate the release speed as it settles back to real time.
    func position(at time: Double) -> Double {
        let t = max(0,time-started)
        return min(timing.duration,max(0,offset+t+(velocity-1)*0.22*(1-exp(-t/0.22))))
    }
    func isFinished(at time: Double) -> Bool { position(at:time) >= timing.duration }
    func sample(at time: Double) -> ViewerMotionSample {
        .init(transform:from, finished:isFinished(at:time))
    }
    func frame(at time: Double) -> MontageFrame {
        let source = timing.sourceTime(position(at:time))
        var result = MontageFrame(edit:edit,time:source,view:from,options:options)
        result.applyFold(fold,edit:edit,time:source,options:options)
        return result
    }
}

@MainActor final class MontagePlayback {
    private(set) var owner: URL?
    private(set) var frame: MontageFrame?
    private(set) var flight: MontageFlight?
    private var wake: Task<Void,Never>?
    private var scene = MontageEdit.Scene()
    private var stagedScene: MontageEdit.Scene?
    func stageScene(_ value: MontageEdit.Scene) { stagedScene = value }

    private func adoptScene() {
        guard var updated = stagedScene else { return }
        stagedScene = nil
        updated.variant = variant
        updated.pixelRoom = scene.pixelRoom
        updated.maximumFitScale = scene.maximumFitScale
        if options.keepLayout == true { updated.layout = scene.layout }
        scene = updated
    }
    private var edit: MontageEdit? {
        didSet { timing = edit.map { MontageTiming($0,tuning:options.tuning) } }
    }
    private var options = MontageOptions()
    private var camera = CinematicController.Configuration()
    private var transform: ViewTransform?
    private var smart = false
    private var nextLayout = 0
    private var takeOffset = 0
    // Retain geometry only. Never carry detections or image coordinates between photos.
    private var template = [CGRect]()
    private var templateVariant = 0
    private var playbackLimit = 1
    private var variant = 0
    private var manual: CGPoint?
    private var phrase = 0
    private var elapsed = 0.0
    private var recent: [MontageEdit.SequenceStyle] = []
    private var past: [MontageEdit] = []
    private var future: [MontageEdit] = []
    private var analysis: SubjectBoxes?
    var analysisSummary: String? { analysis == nil ? nil : MontageEdit.analysisSummary(scene) }
    private var interacting = false
    func holdComposition() { interacting = true }

    var pending = false
    var dirty = false
    var onEnd: (() -> Void)?
    weak var render: RenderLoop?
    var playing: Bool { flight != nil }
    var timeline: Bool { edit != nil }
    private var timing: MontageTiming?
    var duration: Double { timing?.duration ?? 0 }

    func reset() {
        if options.keepLayout == true && template.isEmpty && scene.layout.count > 1 {
            // Analysis may never arrive for unsupported or uncached photos.
            template = scene.layout
            templateVariant = variant
        }
        stop()
        dirty = dirty || frame != nil
        frame = nil
        owner = nil
        transform = nil
        scene = .init()
        stagedScene = nil
        past.removeAll()
        future.removeAll()
        edit = nil
        pending = false
        manual = nil
        variant = 0
        takeOffset = 0
        analysis = nil
        interacting = false
    }

    func configure(url: URL, view: ViewTransform, smart: Bool, options: MontageOptions,
                   camera: CinematicController.Configuration, boxes: () -> SubjectBoxes?,
                   analyze: (SubjectBoxes) -> MontageEdit.Scene) {
        let changed = owner != url || transform?.imageSize != view.imageSize || self.smart != smart
            || self.options.pose != options.pose || self.options.context != options.context
            || self.camera != camera
        let sizeChanged = view.viewSize != transform?.viewSize
        if !changed && !sizeChanged && options == self.options { return }
        var retimed = self.options
        retimed.sharpReflections = options.sharpReflections
        retimed.reflection = options.reflection
        retimed.tuning.speed = options.tuning.speed
        retimed.tuning.dwell = options.tuning.dwell
        if !changed && !sizeChanged && !playing && retimed == options {
            // The displayed frame may be a hand-adjusted crop, not a sample of the edit.
            let phase = timing?.sourceTime(elapsed) ?? 0
            self.options = options
            let crop = edit == nil ? frame?.panels.first?.source : nil
            if let edit {
                frame?.applyFold(options.movingFold(for:edit.scene),edit:edit,time:phase,options:options)
            } else {
                frame?.fold = options.fold(for: scene, crop: crop)
            }
            frame?.sharpReflections = options.sharpReflections == true
            dirty = true
            timing = edit.map { MontageTiming($0,tuning:options.tuning) }
            elapsed = timing?.playbackTime(phase) ?? 0
            return
        }
        if options.keepLayout != true || options.panels != self.options.panels || options.flipped != self.options.flipped {
            template = []
            scene.layout = []
        }
        if !changed && !sizeChanged && options.panels == self.options.panels &&
            options.flow == self.options.flow && options.flipped == self.options.flipped && options.keepLayout == self.options.keepLayout && edit != nil {
            let moving = playing || pending
            pause()
            let phase = timing?.sourceTime(elapsed) ?? 0
            let zoomChanged = self.options.tuning.zoom != options.tuning.zoom
            self.options = options
            if zoomChanged, var current = edit {
                validateSplits(&current)
                edit = current
            }
            if !zoomChanged { timing = edit.map { MontageTiming($0,tuning:options.tuning) } }
            elapsed = timing?.playbackTime(phase) ?? 0
            sample()
            pending = moving
            return
        }
        let resume = self.smart == smart && self.camera.enabled == camera.enabled && (playing || pending) && (options.flow || !self.options.flow)
        let enableFlow = options.flow && !self.options.flow
        if changed {
            let samePhoto = owner == url
            let savedVariant = variant, savedTake = takeOffset
            reset()
            if samePhoto { takeOffset = savedTake }
            self.owner = url
            variant = !template.isEmpty ? templateVariant : samePhoto ? savedVariant : nextLayout
            if !samePhoto { nextLayout = (nextLayout + 1) % 6 }
            self.smart = smart
            self.camera = camera
            if let b = boxes() { scene = analyze(b); analysis = b }
        }
        self.options = options
        transform = view
        let automaticCamera = smart && camera.enabled && (camera.style == .director || camera.emphasis != .narrative)
        rebuild(play: resume || enableFlow || (changed && (options.flow || automaticCamera)))
    }

    func receive(_ b: SubjectBoxes, analyze: (SubjectBoxes) -> MontageEdit.Scene) {
        guard analysis != b else { return }
        let updated = analyze(b)
        analysis = b
        // Once presented, a phrase owns its geometry until a cut or an explicit rebuild.
        if interacting || manual != nil || (timeline && !pending) {
            stageScene(updated)
            return
        }
        stagedScene = nil
        scene = updated
        rebuild(play:pending)
    }

    func rebuild(play: Bool, advance: Bool = false, layoutDelta: Int = 0) {
        guard let view = transform else { return }
        stop()
        interacting = false
        adoptScene()
        if advance || layoutDelta != 0 { template = [] }
        if advance {
            variant = (variant + 1) % 6
            takeOffset = (takeOffset + 1) % MontageEdit.Take.allCases.count
        }
        if layoutDelta != 0 { variant = (variant + layoutDelta % 6 + 6) % 6 }
        let aspect = view.imageSize.width/view.imageSize.height
        let room = MontageEdit.headroom(view.imageSize,view.viewSize)
        scene.pixelRoom = room * (MontageEdit.landscapeAllowance(view.imageSize,view.viewSize) ?? 1)
        scene.maximumFitScale = smart ? camera.maximumFitScale : nil
        scene.variant = variant
        let flip = options.flipped
        scene.layout = template
        let automatic = options.panels == 0
        // Choose the subject before estimating how much space remains for inserts.
        if smart && template.isEmpty && options.panels != 1 {
            scene.anchor = scene.closeLead(aspect:aspect,screen:view.viewSize) ?? scene.anchor
        }
        var count = automatic ? (template.isEmpty ? MontageEdit.autoCount(scene,aspect:aspect) : template.count) : options.panels
        let edge = MontageEdit.seam(options.softness,view.viewSize.height,0.04)
        scene.plannedInserts = []
        var still: MontageFrame
        while true {
            let grid = MontageEdit.grid(scene, aspect:aspect, size:view.viewSize, count:count,
                                        smart:smart, flip:flip, feather:options.curved ? -edge : edge)
            still = MontageFrame(grid,transform:view,zoom:options.tuning.zoom,scene:scene)
            if automatic, template.isEmpty, count > 1, scene.emphasis == .wide, let hero = still.panels.first {
                let visible = hero.source.intersection(CGRect(x:0,y:0,width:1,height:1))
                if visible.width * visible.height < 0.75 * hero.source.width * hero.source.height {
                    count = 1
                    continue
                }
            }
            let complete = still.distribute(scene,view:view,zoom:options.tuning.zoom,allowPatches:!automatic || !template.isEmpty)
            if !automatic || !template.isEmpty || count <= 1 ||
                (complete && !still.repeatsView(in:view.viewSize)) { break }
            count -= 1
        }
        if count > 1 {
            let size = view.viewSize
            scene.layout = still.panels.map {
                CGRect(x:$0.rect.minX/size.width,y:$0.rect.minY/size.height,
                       width:$0.rect.width/size.width,height:$0.rect.height/size.height)
            }
            scene.plannedInserts = still.panels.dropFirst().map(\.source)
            if options.keepLayout == true && template.isEmpty && analysis != nil {
                template = scene.layout
                templateVariant = variant
            }
        }
        past.removeAll()
        future.removeAll()
        elapsed = 0
        manual = nil
        phrase = 0
        playbackLimit = automatic ? count : options.limit
        pending = play
        dirty = true
        if play {
            var subjects = scene.targets
            if smart, playbackLimit > 1, let lead = scene.closeLead(aspect:aspect,screen:view.viewSize) {
                subjects.removeAll { $0 == lead }
                subjects.insert(lead,at:0)
            }
            var next = MontageEdit(subjects,imageAspect:aspect,screen:view.viewSize,limit:playbackLimit,
                                   flip:flip,framing:camera.finalCrop > 0 ? 2 : camera.finalCrop < 0 ? 1 : 0,
                                   profilePace:pace,take:scene.openingTake.advanced(takeOffset),scene:scene)
            next.rhythm.move = Double(camera.movementMS)/1000
            next.rhythm.pause = Double(camera.pauseMS)/1000
            next.rhythm.strength = camera.intensity
            next.sequenceHistory = recent
            validateSplits(&next)
            edit = next
            sample()
        } else {
            edit = nil
            still.fold = options.fold(for: scene, crop: still.panels.first?.source)
            still.sharpReflections = options.sharpReflections == true
            frame = still
        }
    }

    // Never make a discrete assignment decision on the render thread. Keep
    // the authored move if its lenses remain distinct across the open split.
    private func validateSplits(_ edit: inout MontageEdit) {
        edit.assignments.removeAll()
        guard options.panels == 0, playbackLimit > 1, template.isEmpty,
              let view = transform else { return }
        let size = view.viewSize, aspect = view.imageSize.width/view.imageSize.height
        func assignment(_ frame: MontageFrame) -> [MontageEdit.AssignedPanel] {
            let normalize = CGAffineTransform(scaleX:1/size.width,y:1/size.height)
            return frame.panels.map { .init(box:$0.rect.applying(normalize),crop:$0.source) }
        }
        for beat in edit.beats where MontageEdit.splits.contains(beat.kind) {
            var count = 0
            for phase in [0.5, 0.32, 0.68, 0.2, 0.8] {
                let frame = MontageFrame(edit:edit,time:beat.start+phase*beat.duration,view:view,options:options)
                if frame.repeatsView(in:size) { count = min(playbackLimit,frame.panels.count); break }
            }
            guard count > 1 else { continue }
            var proposal = scene
            proposal.layout = []
            proposal.plannedInserts = []
            proposal.variant = (variant + phrase + 1) % 6
            if !beat.subject.isEmpty, scene.targets.contains(beat.subject), !scene.isIsolatedHand(beat.subject) {
                proposal.anchor = beat.subject
            }
            while count > 1 {
                let raw = MontageEdit.grid(proposal,aspect:aspect,size:size,count:count,smart:smart,
                                           flip:beat.reverse,feather:0)
                var frame = MontageFrame(raw,transform:view,zoom:options.tuning.zoom,scene:proposal)
                if frame.distribute(proposal,view:view,zoom:options.tuning.zoom,allowPatches:false),
                   !frame.repeatsView(in:size) {
                    edit.assignments[beat.start] = assignment(frame)
                    break
                }
                count -= 1
            }
            if count == 1 {
                // A failed alternative must not turn a stationary montage
                // into several seconds of a frozen full-screen frame.
                if beat.from == beat.to, scene.layout.count > 1 {
                    let raw = MontageEdit.grid(scene,aspect:aspect,size:size,count:scene.layout.count,
                                               smart:smart,flip:options.flipped,feather:0)
                    var still = MontageFrame(raw,transform:view,zoom:options.tuning.zoom,scene:scene)
                    if still.distribute(scene,view:view,zoom:options.tuning.zoom,allowPatches:false),
                       !still.repeatsView(in:size) {
                        edit.assignments[beat.start] = assignment(still)
                        continue
                    }
                }
                let full = CGRect(x:0,y:0,width:1,height:1)
                edit.assignments[beat.start] = [.init(box:full,crop:beat.to)]
            }
        }
    }

    private var pace: Double { min(2,max(0.55,Double(camera.movementMS)/1400)) }

    private func sample() {
        guard let edit, let transform else { return }
        frame = MontageFrame(edit:edit,time:timing?.sourceTime(elapsed) ?? elapsed,view:transform,options:options)
        frame?.applyFold(options.movingFold(for:edit.scene),edit:edit,time:timing?.sourceTime(elapsed) ?? elapsed,options:options)
        dirty = true
    }

    private func stop() {
        wake?.cancel()
        wake = nil
        if let flight { render?.clearViewerMotion(flight) }
        flight = nil
        pending = false
    }

    func pause() {
        if let flight {
            elapsed = flight.position(at:flight.presentation.latest?.time ?? CACurrentMediaTime())
            sample()
        }
        stop()
    }

    func start(velocity: Double = 1) {
        guard let owner, let transform, let edit, flight == nil else { return }
        pending = false
        interacting = false
        let leg = MontageFlight(owner:owner,from:transform,edit:edit,options:options,offset:elapsed,velocity:velocity)
        flight = leg
        render?.setViewerMotion(leg)
        schedule(leg)
    }

    private func schedule(_ leg: MontageFlight) {
        // Find the actual end once, including a backwards throw. Never poll the last second.
        var low = 0.0, high = duration + abs(leg.velocity-1)*0.22
        for _ in 0..<20 {
            let middle = (low+high)/2
            if leg.isFinished(at:leg.started+middle) { high = middle } else { low = middle }
        }
        let delay = max(0.001,leg.started+high-CACurrentMediaTime())
        wake = Task { [weak self, weak leg] in
            do { try await Task.sleep(for:.seconds(delay)) } catch { return }
            guard let self, let leg, self.flight === leg else { return }
            if !leg.isFinished(at:CACurrentMediaTime()) { self.schedule(leg); return }
            self.stop()
            self.elapsed = self.duration
            if self.options.flow { self.advance(); self.pending = true }
            self.sample()
            self.onEnd?()
        }
    }

    private func advance() {
        guard var next = edit, let last = next.beats.last else { return }
        past.append(next)
        // One cycle for reverse scrubbing. Keep geometry only, never rendered frames.
        if past.count > 6 { past.removeFirst() }
        if let saved = future.popLast() { next = saved; scene = saved.scene }
        else {
            if stagedScene != nil {
                adoptScene()
                next.scene = scene
            }
            next.continueFrom(last,index:phrase,regions:scene.targets,limit:playbackLimit,
                              layout:0,flip:options.flipped != (phrase % 2 == 1),profile:pace)
            validateSplits(&next)
        }
        recent = next.sequenceHistory
        edit = next
        phrase += 1
        elapsed = 0
    }

    func seek(_ seconds: Double) {
        guard let edit else { return }
        manual = nil
        let time = elapsed + seconds
        if time < 0, let previous = past.popLast() {
            future.append(edit)
            scene = previous.scene
            self.edit = previous
            phrase -= 1
            elapsed = max(0,duration+time)
        } else if time > duration && options.flow {
            let remaining = time-duration
            advance()
            elapsed = min(duration,remaining)
        } else { elapsed = min(duration,max(0,time)) }
        sample()
    }

    func adjust(at point: CGPoint, delta: CGPoint = .zero, factor: CGFloat = 1) {
        guard let transform else { return }
        manual = point
        frame?.adjust(at:point,delta:delta,factor:factor,image:transform.imageSize)
        dirty = true
    }

    func resume(velocity: Double = 1) {
        if let point = manual, let selected = frame?.panels.last(where: { $0.rect.contains(point) }),
           let ratio = edit?.ratio {
            let source = selected.source
            let width = max(source.width, source.height * ratio)
            let crop = CGRect(x:source.midX-width/2,y:source.midY-width/ratio/2,width:width,height:width/ratio)
            let subject = scene.targets.min {
                hypot($0.midX-source.midX,$0.midY-source.midY) < hypot($1.midX-source.midX,$1.midY-source.midY)
            } ?? source
            edit?.guide(crop,subject:subject)
            future.removeAll()
            elapsed = 0
            manual = nil
        } else if edit == nil || elapsed >= duration { rebuild(play:true) }
        start(velocity:velocity)
    }
}

extension CinematicController.Visit {
    // The SmartZoom request revision also advances on mouse-down, pinch and pan.
    // It invalidates an asynchronous framing request, not the displayed photo.
    func sameMontagePhoto(as other: Self?) -> Bool {
        guard let other else { return false }
        return navigation == other.navigation && url == other.url && source == other.source
            && image == other.image && appliesOrientation == other.appliesOrientation
    }
}
