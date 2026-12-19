import os
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import LoupeRender
import MetalKit
import QuartzCore

struct Cell55: Sendable {
    let key: String
    var jpeg: Data?
    var rect: CGRect
    var caption: CGRect
    let title: String
    let selected: Bool
    let folder: Bool
    let cover: Bool
    var mediaBadges: [String] = []
    var detail: String = ""
    var detailRect: CGRect = .zero
    var unseen: Bool = false
    var last: Bool = false
    var paired: Bool = false
    var state: String = ""
    var dimmed: Bool = false
    var progress: Double = 0
    var active: Bool = false
    var folderCount: Int? = nil
    var opacity:Float = 1
    var plain=false
    var overlay=false
    var glassCaption = false
    var mosaic: CGImage? = nil
    var hasImage: Bool { jpeg != nil || mosaic != nil }
}

enum GridBadgeText {
    static let padding: CGFloat = 4
    static let verticalPadding: CGFloat = 2

    static func line(_ title: String, fontSize: CGFloat) -> CTLine {
        let font = CTFontCreateUIFontForLanguage(.system, fontSize, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)
        let attributes = [kCTFontAttributeName: font,
                          kCTForegroundColorAttributeName: CGColor(gray: 1, alpha: 1)] as CFDictionary
        return CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, title as CFString, attributes))
    }

    static func inkBounds(_ line: CTLine) -> CGRect {
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        if !bounds.isEmpty { return bounds }
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        return CGRect(x: 0, y: -descent, width: width, height: ascent + descent)
    }

    static func size(_ line: CTLine, fontSize: CGFloat, scale: CGFloat) -> CGSize {
        let ink = inkBounds(line)
        return CGSize(width: ceil(ink.width + 2 * padding * scale) / scale,
                      height: ceil(max(fontSize * scale, ink.height) + 2 * verticalPadding * scale) / scale)
    }

    static func origin(_ line: CTLine, in size: CGSize) -> CGPoint {
        let ink = inkBounds(line)
        return CGPoint(x: size.width * 0.5 - ink.midX, y: size.height * 0.5 - ink.midY)
    }
}

fileprivate struct Quad60 {
    var box: SIMD4<Float>
    var uv: SIMD4<Float>
    var fill: SIMD4<Float>
    var style: SIMD4<Float>
}

fileprivate struct QuadRun60 {
    let texture: MTLTexture?
    let firstQuad: Int
    var count: Int
}

struct PreparedGrid60: @unchecked Sendable {
    let size: CGSize
    let readyCount: Int
    let retainedBytes: Int
    let hasDeferredText: Bool
    fileprivate let quadBuffer: MTLBuffer?
    fileprivate let runs: [QuadRun60]
    fileprivate let pipeline: MTLRenderPipelineState
    fileprivate let placeholder: MTLTexture
    fileprivate let visibleCards: [String: CardSurface58]

    func borrow(_ key: String) -> CardSurface58? { visibleCards[key] }

    @discardableResult
    func encode(into buffer: MTLCommandBuffer, target: MTLTexture, viewport: CGRect, fade: Double = 0, lifted: MTLTexture? = nil, background: MTLClearColor? = nil) -> Bool {
        guard target.pixelFormat == .bgra8Unorm_srgb else { return false }
        let clip=viewport.intersection(CGRect(x:0,y:0,width:target.width,height:target.height)).integral
        guard !clip.isEmpty, viewport.width>0, viewport.height>0 else {return false}
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        let grid = MTLClearColorMake(0.007, 0.0075, 0.0097, 1)
        let backdrop = background ?? grid
        let strength = min(1, max(0, fade))
        pass.colorAttachments[0].clearColor = MTLClearColorMake(
            grid.red + (backdrop.red - grid.red) * strength,
            grid.green + (backdrop.green - grid.green) * strength,
            grid.blue + (backdrop.blue - grid.blue) * strength, 1)
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
        // Metal viewport and scissor use top-left physical pixels.
        encoder.setViewport(MTLViewport(originX:viewport.minX,originY:viewport.minY,
            width:viewport.width,height:viewport.height,znear:0,zfar:1))
        encoder.setScissorRect(MTLScissorRect(x:Int(clip.minX),y:Int(clip.minY),
            width:Int(clip.width),height:Int(clip.height)))
        encoder.setRenderPipelineState(pipeline)
        var pointSize = SIMD2(Float(size.width), Float(size.height))
        encoder.setVertexBytes(&pointSize, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
        if let quadBuffer {
            encoder.setVertexBuffer(quadBuffer, offset: 0, index: 0)
            encoder.setFragmentBuffer(quadBuffer, offset: 0, index: 0)
            for run in runs {
                if let lifted, run.texture === lifted { continue }
                encoder.setFragmentTexture(run.texture ?? placeholder, index: 0)
                // The vertex ID carries the first quad's index without rebinding the buffer.
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: run.firstQuad * 4,
                                       vertexCount: 4, instanceCount: run.count)
            }
        }
        if fade>0 {
            var shade=Quad60(box:SIMD4(0,0,pointSize.x,pointSize.y),uv:SIMD4(0,0,1,1),
                             fill:SIMD4(Float(backdrop.red),Float(backdrop.green),Float(backdrop.blue),Float(strength)),style:SIMD4(0,0,0,1))
            encoder.setVertexBytes(&shade,length:MemoryLayout<Quad60>.stride,index:0)
            encoder.setFragmentBytes(&shade,length:MemoryLayout<Quad60>.stride,index:0)
            encoder.setFragmentTexture(placeholder,index:0)
            encoder.drawPrimitives(type:.triangleStrip,vertexStart:0,vertexCount:4)
        }
        encoder.endEncoding()

        return true
    }
}

@MainActor final class Atlas55 {
    private let worker = AtlasWorker55()

    private var visibleCards: [String: CardSurface58] = [:]
    private var generation: UInt64 = 0

    func prepare(size: CGSize, scale: CGFloat, cells: [Cell55], text: Bool) async -> PreparedGrid60? {
        let ticket = generation
        let grid: PreparedGrid60? = await withCheckedContinuation { continuation in
            worker.enqueue(size: size, scale: scale, cells: cells, text: text, type: GridTextSize.current) { grid, _ in
                continuation.resume(returning: grid)
            }
        }
        guard generation == ticket, !Task.isCancelled else { return nil }
        return grid
    }

    func accept(_ grid: PreparedGrid60) { visibleCards = grid.visibleCards }

    func borrow(_ key: String) -> CardSurface58? { visibleCards[key] }

    func clear(keepingCaptions: Bool = false) {
        generation &+= 1
        visibleCards.removeAll()
        worker.clear(keepingCaptions: keepingCaptions)
    }
}

private final class AtlasWorker55: @unchecked Sendable {
    private struct CaptionKey: Hashable {
        var title: String
        var width: Int
        var height: Int
        var scale: CGFloat
        var fontSize: CGFloat
        var isBadge: Bool = false
    }

    private enum TextureKey: Hashable {
        case image(String)
        case caption(CaptionKey)
    }

    private struct Entry {
        let texture: MTLTexture?
        let bytes: Int
        var frame: UInt64
    }

    private let work = DispatchQueue(label: "zoom55.atlas", qos: .userInitiated)
    private let device = MetalContext.shared.device

    private var pipeline: MTLRenderPipelineState?
    private lazy var placeholder = device.makeTexture(descriptor: .texture2DDescriptor(
        pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false
    ))
    private var entries: [TextureKey: Entry] = [:]
    private var bytes = 0
    private var frame: UInt64 = 0
    // Reuse the Zoom Lab 5.3 texture ceiling. The entry limit also bounds failed lookups.
    private let byteLimit = 48 * 1024 * 1024
    private let entryLimit = 512

    // M4 Max, 10k/100k scripted sweeps, see Zoom5/native report for the serial baseline.
    private let lanes = min(3, max(1, (AtlasWorker55.sysctlPhysicalCores() ?? 1) / 4))
    private static func sysctlPhysicalCores() -> Int? {
        var value:Int32=0
        var size=MemoryLayout<Int32>.size
        return sysctlbyname("hw.physicalcpu",&value,&size,nil,0)==0 ? Int(value) : nil
    }
    private final class Upload: @unchecked Sendable {
        let key:TextureKey
        let jpeg:Data?
        let mosaic:CGImage?
        var ready=false
        var texture:MTLTexture?
        init(_ key:TextureKey,_ cell:Cell55) {self.key=key;self.jpeg=cell.jpeg;self.mosaic=cell.mosaic}
    }
    private func prepare(_ cells:[Cell55]) {
        var keys: Set<TextureKey> = []
        // Lazy collection indices can evaluate compactMap more than once.
        // Deduplicate in one pass before handing immutable slots to the lanes.
        var batch:[Upload]=[]
        for cell in cells {
            let key=TextureKey.image(cell.key)
            guard entries[key]==nil, cell.hasImage, keys.insert(key).inserted else {continue}
            batch.append(Upload(key,cell))
            if batch.count==16 {break}
        }
        let todo=batch
        guard !todo.isEmpty else {return}
        let width=min(lanes,todo.count)
        let deadline=CACurrentMediaTime()+0.006
        // Each lane owns its own indices. Only the submitting queue touches the LRU.
        DispatchQueue.concurrentPerform(iterations:width) { [self] lane in
            for i in stride(from:lane,to:todo.count,by:width) {
                if i>=width && CACurrentMediaTime()>=deadline {break}
                let job=todo[i]
                if let mosaic = job.mosaic { job.texture = upload(mosaic) }
                else if let jpeg = job.jpeg { job.texture = image(jpeg) }
                job.ready=true
            }
        }
        for job in todo where job.ready {
            _=cached(job.key){ .some(job.texture) }
        }
    }

    private let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct Quad { float4 box, uv, fill, style; };
    struct Vertex { float4 pos [[position]]; float2 uv; uint quadIndex [[flat]]; };
    vertex Vertex atlasV(uint i [[vertex_id]], uint instance [[instance_id]],
                         device const Quad *quads [[buffer(0)]],
                         constant float2 &viewport [[buffer(1)]]) {
        uint quadIndex = (i >> 2) + instance;
        device const Quad &q = quads[quadIndex];
        float2 uv = float2(i & 1, (i >> 1) & 1);
        float2 position = (q.box.xy + uv * q.box.zw) / viewport;
        return {float4(position * float2(2,-2) + float2(-1,1), 0, 1), uv, quadIndex};
    }
    fragment float4 atlasF(Vertex v [[stage_in]], device const Quad *quads [[buffer(0)]],
                           texture2d<float> tex [[texture(0)]]) {
        device const Quad &q = quads[v.quadIndex];
        constexpr sampler filter(coord::normalized, filter::linear, address::clamp_to_edge);
        float4 color = q.fill;
        if (q.style.z == 2) {
            float alpha = tex.sample(filter, v.uv).r * q.fill.a;
            return float4(color.rgb * alpha, alpha);
        }
        float radius = min(q.style.x, min(q.box.z, q.box.w) * 0.5);
        float2 p = (v.uv - 0.5) * q.box.zw;
        float2 d = abs(p) - q.box.zw * 0.5 + radius;
        float distance = length(max(d, 0.0)) + min(max(d.x, d.y), 0.0) - radius;
        float aa = 0.5 / q.style.w;
        float coverage = 1.0 - smoothstep(-aa, aa, distance);
        if (abs(q.style.z) == 1) {
            float2 uv = q.uv.xy + v.uv * q.uv.zw;
            if (all(uv >= 0.0) && all(uv <= 1.0)) color = float4(tex.sample(filter, uv).rgb * (q.style.z < 0 ? 0.45 : 1.0), 1);
        }
        if (q.style.y > 0.0) {
            float outline = smoothstep(-q.style.y-aa, -q.style.y+aa, distance);
            color.rgb = mix(color.rgb, q.style.y > 1.5 ? float3(0.10, 0.38, 1.0) : float3(0.32, 0.43, 0.60), outline);
        }
        // Attachment blending is premultiplied. Apply the fade once to
        // alpha as well as RGB, even when this quad is a solid background.
        return float4(color.rgb, 1.0) * coverage * q.fill.a;
    }
    """

    func clear(keepingCaptions: Bool) {
        let (schedule, pending) = mailbox.withLock { state in
            let pending = state.pending
            state.pending = nil
            if state.clear != .all {
                state.clear = keepingCaptions ? .images : .all
            }
            let schedule = !state.running
            state.running = true
            return (schedule, pending)
        }
        pending?.discard()
        if schedule { scheduleNext() }
    }

    private typealias Preparation = @Sendable () -> Void

    private struct Pending {
        let run: Preparation
        let discard: Preparation
    }

    private enum Clear {
        case images
        case all
    }

    private struct Mailbox {
        var running = false
        var clear: Clear?
        var pending: Pending?
    }

    private let mailbox = OSAllocatedUnfairLock(initialState: Mailbox())

    func enqueue(size: CGSize, scale: CGFloat, cells: [Cell55], text: Bool, type: GridTextSize,
                 completion: @escaping @Sendable (PreparedGrid60?, Int) -> Void) {
        let request = Pending(run: { [self] in
            autoreleasepool {
                let grid = makeGrid(size: size, scale: scale, cells: cells, text: text, type: type)
                completion(grid, bytes)
            }
        }, discard: { completion(nil, 0) })
        let (schedule, superseded) = mailbox.withLock { state in
            let superseded = state.pending
            state.pending = request
            let schedule = !state.running
            state.running = true
            return (schedule, superseded)
        }
        superseded?.discard()
        if schedule { scheduleNext() }
    }

    private func scheduleNext() {
        work.async { [self] in
            let (clear, request) = mailbox.withLock { state in
                let clear = state.clear
                let request = state.pending
                state.clear = nil
                state.pending = nil
                if clear == nil && request == nil { state.running = false }
                return (clear, request)
            }
            switch clear {
            case .images:
                entries = entries.filter { key, _ in
                    if case .caption = key { return true }
                    return false
                }
                bytes = entries.values.reduce(0) { $0 + $1.bytes }
            case .all:
                entries.removeAll()
                bytes = 0
            case nil:
                break
            }
            request?.run()
            if clear != nil || request != nil { scheduleNext() }
        }
    }

    private func makeGrid(size: CGSize, scale: CGFloat, cells: [Cell55],
                          text: Bool, type: GridTextSize) -> PreparedGrid60? {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
              scale.isFinite, scale > 0, let pipeline = renderPipeline(), let placeholder else { return nil }

        frame &+= 1
        let viewport = CGRect(origin: .zero, size: size)
        var quads: [Quad60] = []
        var runs: [QuadRun60] = []
        quads.reserveCapacity(cells.count * (text ? 4 : 1))
        runs.reserveCapacity(cells.count)
        func append(_ quad: Quad60, texture: MTLTexture?) {
            // Maintain painter order, including overlapping decorations and the lifted card.
            if let last = runs.indices.last, runs[last].texture === texture {
                runs[last].count += 1
            } else {
                runs.append(QuadRun60(texture: texture, firstQuad: quads.count, count: 1))
            }
            quads.append(quad)
        }
        var visibleCards=[String:CardSurface58]()
        var ready = 0
        // Bound cold texture work per interactive frame. Hits do not consume this budget.
        prepare(cells)
        var captionDeadline: CFTimeInterval?
        var captionAttempts = 0
        var deferred = false
        let fullUV = SIMD4<Float>(0, 0, 1, 1)
        var decorationOpacity: Float = 1
        func solid(_ rect: CGRect, radius: Float, color: SIMD4<Float>) {
            guard rect.width > 0, rect.height > 0 else { return }
            var adjusted = color
            adjusted.w *= decorationOpacity
            append(Quad60(box: box(rect), uv: fullUV, fill: adjusted,
                          style: SIMD4(radius, 0, 0, Float(scale))), texture: nil)
        }
        func textTexture(_ key: CaptionKey, required: Bool) -> MTLTexture? {
            cached(.caption(key), build: {
                let now = CACurrentMediaTime()
                if captionDeadline == nil { captionDeadline = now + 0.006 }
                guard captionAttempts < 16, let captionDeadline, now < captionDeadline else {
                    if required { deferred = true }
                    return nil
                }
                captionAttempts += 1
                return .some(caption(key))
            })
        }
        func label(_ title: String, in rect: CGRect, fontSize: CGFloat, color: SIMD4<Float>, isBadge: Bool = false) {
            guard let key = captionKey(title, in: rect, viewport: viewport,
                                       scale: scale, fontSize: fontSize, isBadge: isBadge),
                  let texture = textTexture(key, required: true) else { return }
            let textureRect = CGRect(origin: rect.origin, size: CGSize(
                width: CGFloat(key.width) / scale, height: CGFloat(key.height) / scale
            ))
            append(Quad60(box: box(textureRect), uv: fullUV, fill: color,
                          style: SIMD4(0, 0, 2, 1)), texture: texture)
        }
        let primary = SIMD4<Float>(0.76, 0.78, 0.82, 1)
        let secondary = SIMD4<Float>(0.37, 0.40, 0.46, 1)
        for cell in cells {
            decorationOpacity = cell.opacity
            let media = cell.rect
            if media.width > 0, media.height > 0, media.intersects(viewport) {
                let texture = !cell.hasImage ? nil : cached(.image(cell.key)) { nil }
                if let texture,!cell.overlay {
                    visibleCards[cell.key]=CardSurface58(texture:texture,pipeline:pipeline)
                    ready+=1
                }
                var fill: SIMD4<Float> = cell.folder
                    ? SIMD4(0.032, 0.046, 0.069, 1) : SIMD4(0.023, 0.024, 0.029, 1)
                fill.w=cell.opacity
                let uv = texture.map { imageUV($0, in: media, cover: cell.cover) } ?? fullUV
                append(Quad60(box: box(media), uv: uv, fill: fill,
                              style: SIMD4(!cell.folder && cell.cover && !cell.overlay ? 5 : 7, cell.selected ? 2 : (cell.active ? 1 : 0),
                                           texture == nil ? 0 : (cell.dimmed ? -1 : 1),
                                           Float(scale))), texture: texture)
                if text && !cell.plain {
                    if cell.folder && texture == nil {
                        let side = min(36, min(media.width, media.height) * 0.5)
                        let x = media.midX - side * 0.5
                        let y = media.midY - side * 0.4
                        let color = SIMD4<Float>(0.15, 0.30, 0.54, 1)
                        solid(CGRect(x: x, y: y, width: side * 0.45, height: side * 0.30),
                              radius: 2, color: color)
                        solid(CGRect(x: x, y: y + side * 0.17, width: side, height: side * 0.62),
                              radius: 3, color: color)
                    }
                    if cell.unseen && media.width >= 18 && media.height >= 18 {
                        solid(CGRect(x: media.maxX - 13, y: media.minY + 6, width: 7, height: 7),
                              radius: 3.5, color: SIMD4(0.14, 0.50, 1, 1))
                    }
                    if cell.progress.isFinite && cell.progress > 0 && media.width >= 16 && media.height >= 16 {
                        let track = CGRect(x: media.minX + 5, y: media.maxY - 8,
                                           width: media.width - 10, height: 3)
                        solid(track, radius: 1.5, color: SIMD4(0.035, 0.042, 0.057, 1))
                        let fill = CGRect(x: track.minX, y: track.minY,
                                          width: track.width * min(1, cell.progress), height: track.height)
                        solid(fill, radius: 1.5, color: cell.progress >= 1
                              ? SIMD4(0.09, 0.56, 0.25, 1) : SIMD4(0.09, 0.35, 0.92, 1))
                    }
                }
            }
            guard text && !cell.plain else { continue }
            let onImage = !cell.caption.isEmpty && media.intersects(cell.caption)
            // Keep the scrim clear of the rounded selection stroke on every side.
            let titleHeight = type.nameSize + 6
            let titleRect = onImage ? CGRect(x: media.minX + 6, y: media.maxY - titleHeight - (cell.progress > 0 ? 13 : 7),
                                              width: max(0, media.width - 12), height: titleHeight) : cell.caption
            if onImage && !cell.title.isEmpty && media.height >= 38 {
                solid(titleRect, radius: 5, color: SIMD4(0.005, 0.006, 0.01, 0.74))
            }
            if cell.glassCaption && !cell.title.isEmpty {
                solid(titleRect, radius: 6, color: SIMD4(0.005, 0.006, 0.01, 0.84))
            }
            var titleColor = onImage ? SIMD4<Float>(0.97, 0.97, 0.98, 1) : primary
            if cell.glassCaption { titleColor = SIMD4(0.949, 0.949, 0.969, 1) }
            titleColor.w = cell.opacity
            if !onImage || media.height >= 38 {
                label(cell.title, in: titleRect, fontSize: cell.overlay && media.isEmpty && cell.caption.height >= 32 ? 23 : type.nameSize, color: titleColor)
            }
            let detail = cell.detail.isEmpty ? cell.folderCount.map { String($0) } ?? "" : cell.detail
            var detailColor = secondary
            detailColor.w = cell.opacity
            label(detail, in: cell.detailRect, fontSize: type.detailSize, color: detailColor)
            guard media.width >= 42, media.height >= 26, media.intersects(viewport) else { continue }
            var y = media.minY + 6
            let left = media.minX + 6
            let right = media.maxX - (cell.unseen ? 20 : 6)
            let bottom = onImage ? titleRect.minY - 4 : media.maxY - (cell.progress > 0 ? 10 : 6)
            let badgeWidth = right - left
            let badgeFont = type.badgeSize
            var x = left
            var rowHeight: CGFloat = 0
            for value in cell.mediaBadges {
                let size = badgeSize(value, fontSize: badgeFont, scale: scale)
                guard size.width <= badgeWidth else { continue }
                if x + size.width > right {
                    x = left
                    y += rowHeight + 3
                    rowHeight = 0
                }
                guard y + size.height <= bottom else { break }
                let rect = CGRect(origin: CGPoint(x: x, y: y), size: size)
                solid(rect, radius: 4, color: SIMD4(0.007, 0.007, 0.008, 0.82))
                label(value, in: rect, fontSize: badgeFont,
                      color: SIMD4(0.8, 0.82, 0.85, cell.opacity), isBadge: true)
                x += size.width + 4
                rowHeight = max(rowHeight, size.height)
            }
            if rowHeight > 0 { y += rowHeight + 3 }
            func badge(_ title: String, color: SIMD4<Float>) {
                let size = badgeSize(title, fontSize: badgeFont, scale: scale)
                guard y + size.height <= bottom, badgeWidth > 2 * GridBadgeText.padding else { return }
                let rect = CGRect(x: left, y: y, width: min(badgeWidth, size.width), height: size.height)
                solid(rect, radius: 4, color: color)
                label(title, in: rect, fontSize: badgeFont,
                      color: SIMD4(0.91, 0.93, 0.97, cell.opacity), isBadge: true)
                y += size.height + 3
            }
            if cell.last { badge("Last viewed", color: SIMD4(0.07, 0.24, 0.62, 1)) }
            if cell.paired { badge("Paired", color: SIMD4(0.24, 0.13, 0.44, 1)) }
            if cell.dimmed || !cell.state.isEmpty {
                badge(cell.state.isEmpty ? "Unavailable" : cell.state,
                      color: cell.dimmed ? SIMD4(0.34, 0.14, 0.055, 1) : SIMD4(0.09, 0.12, 0.17, 1))
            }
        }
        if text && !deferred {
            // Use only the remaining caption budget on the offscreen demand
            // already supplied by Native55. Prefetch cannot require another frame.
            let nearby = viewport.insetBy(dx: 0, dy: -viewport.height)
            for cell in cells where !cell.plain && !cell.overlay {
                guard captionAttempts < 16, bytes < byteLimit, entries.count < entryLimit,
                      captionDeadline.map({ CACurrentMediaTime() < $0 }) ?? true else { break }
                if !cell.caption.intersects(viewport),
                   let key = captionKey(cell.title, in: cell.caption, viewport: nearby, scale: scale, fontSize: type.nameSize) {
                    _ = textTexture(key, required: false)
                }
                if !cell.detailRect.intersects(viewport) {
                    let detail = cell.detail.isEmpty ? cell.folderCount.map { String($0) } ?? "" : cell.detail
                    if let key = captionKey(detail, in: cell.detailRect, viewport: nearby, scale: scale, fontSize: type.detailSize) {
                        _ = textTexture(key, required: false)
                    }
                }
            }
        }
        prune()
        // The immutable grid owns this buffer. Metal also retains it through command completion.
        let quadBuffer = quads.withUnsafeBytes { data -> MTLBuffer? in
            guard !data.isEmpty, let address = data.baseAddress else { return nil }
            return device.makeBuffer(bytes: address, length: data.count, options: .storageModeShared)
        }
        guard quads.isEmpty || quadBuffer != nil else { return nil }
        return PreparedGrid60(size: size, readyCount: ready, retainedBytes: bytes,
                              hasDeferredText: deferred, quadBuffer: quadBuffer, runs: runs, pipeline: pipeline,
                              placeholder: placeholder, visibleCards: visibleCards)
    }

    private func renderPipeline() -> MTLRenderPipelineState? {
        if let pipeline { return pipeline }
        guard let library = try? device.makeLibrary(source: shader, options: nil) else { return nil }
        let config = MTLRenderPipelineDescriptor()
        config.vertexFunction = library.makeFunction(name: "atlasV")
        config.fragmentFunction = library.makeFunction(name: "atlasF")
        let color = config.colorAttachments[0]!
        color.pixelFormat = .bgra8Unorm_srgb
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .one
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.sourceAlphaBlendFactor = .one
        color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        pipeline = try? device.makeRenderPipelineState(descriptor: config)
        return pipeline
    }

    private func cached(_ key: TextureKey, build: () -> MTLTexture??) -> MTLTexture? {
        if var entry = entries[key] {
            entry.frame = frame
            entries[key] = entry
            return entry.texture
        }
        // Outer nil defers work to a later frame. Inner nil remembers a failed decode.
        guard let texture = build() else { return nil }
        let cost = texture?.allocatedSize ?? 0
        entries[key] = Entry(texture: texture, bytes: cost, frame: frame)
        bytes += cost
        return texture
    }

    private func prune() {
        guard bytes > byteLimit || entries.count > entryLimit else { return }
        // Keep the caption masks needed by the next grid attempt while
        // allowing older masks and images to compete under the same limits.
        func isCurrentCaption(_ key: TextureKey, _ entry: Entry) -> Bool {
            if case .caption = key { return entry.frame == frame }
            return false
        }
        for (key, entry) in entries.sorted(by: { lhs, rhs in
            let leftCaption = isCurrentCaption(lhs.key, lhs.value)
            let rightCaption = isCurrentCaption(rhs.key, rhs.value)
            if leftCaption != rightCaption { return !leftCaption }
            return lhs.value.frame < rhs.value.frame
        }) {
            entries.removeValue(forKey: key)
            bytes -= entry.bytes
            if bytes <= byteLimit && entries.count <= entryLimit { break }
        }
    }

    private func box(_ rect: CGRect) -> SIMD4<Float> {
        SIMD4(Float(rect.minX), Float(rect.minY), Float(rect.width), Float(rect.height))
    }

    private func imageUV(_ texture: MTLTexture, in rect: CGRect, cover: Bool) -> SIMD4<Float> {
        let ratio = Float(rect.width / rect.height) * Float(texture.height) / Float(texture.width)
        let extent = cover ? SIMD2(min(1, ratio), min(1, 1 / ratio))
                           : SIMD2(max(1, ratio), max(1, 1 / ratio))
        return SIMD4((1 - extent.x) * 0.5, (1 - extent.y) * 0.5, extent.x, extent.y)
    }

    private func image(_ jpeg: Data) -> MTLTexture? {
        let decode = [kCGImageSourceShouldCache: false] as CFDictionary
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 512,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, decode),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return upload(thumbnail)
    }

    private func upload(_ thumbnail: CGImage) -> MTLTexture? {
        // Normalize ImageIO channel order and profile before sampling on the sRGB surface.
        let factor = min(1, 512 / CGFloat(max(thumbnail.width, thumbnail.height)))
        let w = max(1, Int((CGFloat(thumbnail.width) * factor).rounded()))
        let h = max(1, Int((CGFloat(thumbnail.height) * factor).rounded()))
        let format=CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let space=CGColorSpace(name:CGColorSpace.sRGB),
              let context=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,space:space,bitmapInfo:format),
              let pixels=context.data else {return nil}
        context.draw(thumbnail,in:CGRect(x:0,y:0,width:w,height:h))
        let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm_srgb,width:w,height:h,mipmapped:false)
        d.usage = .shaderRead
        d.storageMode = .shared
        guard let texture=device.makeTexture(descriptor:d) else {return nil}
        texture.replace(region:MTLRegionMake2D(0,0,w,h),mipmapLevel:0,withBytes:pixels,bytesPerRow:context.bytesPerRow)
        return texture
    }

    private struct BadgeSizeKey: Hashable {
        let title: String
        let fontSize: CGFloat
        let scale: CGFloat
    }
    private var badgeSizes: [BadgeSizeKey: CGSize] = [:]

    private func badgeSize(_ title: String, fontSize: CGFloat, scale: CGFloat) -> CGSize {
        let key = BadgeSizeKey(title: title, fontSize: fontSize, scale: scale)
        if let size = badgeSizes[key] { return size }
        let size = GridBadgeText.size(GridBadgeText.line(title, fontSize: fontSize * scale), fontSize: fontSize, scale: scale)
        if badgeSizes.count >= entryLimit { badgeSizes.removeAll(keepingCapacity: true) }
        badgeSizes[key] = size
        return size
    }

    private func captionKey(_ title: String, in rect: CGRect, viewport: CGRect,
                            scale: CGFloat, fontSize: CGFloat, isBadge: Bool = false) -> CaptionKey? {
        let width = rect.width * scale, height = rect.height * scale
        guard !title.isEmpty, rect.intersects(viewport), width >= 1, height >= 1,
              width <= 4096, height <= 128 else { return nil }
        return CaptionKey(title: title, width: Int(width.rounded()),
                          height: Int(height.rounded()), scale: scale, fontSize: fontSize, isBadge: isBadge)
    }

    private func caption(_ key: CaptionKey) -> MTLTexture? {
        guard let context = CGContext(data: nil, width: key.width, height: key.height, bitsPerComponent: 8,
                                      bytesPerRow: key.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let pixels = context.data else { return nil }
        context.clear(CGRect(x: 0, y: 0, width: key.width, height: key.height))
        let size = key.fontSize * key.scale
        func makeLine(_ string: String) -> CTLine {
            GridBadgeText.line(string, fontSize: size)
        }
        let line = makeLine(key.title)
        let padding = key.isBadge ? GridBadgeText.padding : 3
        let width = Double(key.width) - 2 * padding * key.scale
        guard width > 0 else { return nil }
        let rendered: CTLine
        if key.isBadge {
            let ellipsis = makeLine("…")
            if GridBadgeText.inkBounds(line).width <= width + 0.5 {
                rendered = line
            } else if let truncated = CTLineCreateTruncatedLine(line, width, .end, ellipsis) {
                rendered = truncated
            } else {
                rendered = ellipsis
            }
        } else {
            rendered = CTLineCreateTruncatedLine(line, width, .end, makeLine("…")) ?? line
        }
        if key.isBadge {
            context.textPosition = GridBadgeText.origin(rendered, in: CGSize(width: key.width, height: key.height))
        } else {
            var ascent: CGFloat = 0, descent: CGFloat = 0
            CTLineGetTypographicBounds(rendered, &ascent, &descent, nil)
            context.textPosition = CGPoint(x: 3 * key.scale,
                                           y: (CGFloat(key.height) - ascent + descent) * 0.5)
        }
        CTLineDraw(rendered, context)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm,
                                                                  width: key.width, height: key.height,
                                                                  mipmapped: false)
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, key.width, key.height), mipmapLevel: 0,
                        withBytes: pixels, bytesPerRow: context.bytesPerRow)
        return texture
    }
}
