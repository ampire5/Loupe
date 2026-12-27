#if DEBUG
import AppKit
import QuartzCore
import Testing
import os
import LoupeCore
import LoupeRender
@testable import Loupe

/// Opt-in visual replay on a real drawable. Source files stay local. Only
/// timestamps, anonymous set and step numbers and aggregate timing leave it.
@MainActor final class PhraseMotionBench {
    typealias Plan = SequenceLabPlan
    let offscreen:Bool
    let roots:[String]
    let size = CGSize(width:6144,height:3456)
    let window:NSWindow
    let layer = CAMetalLayer()
    lazy var loop = RenderLoop(layer:layer)
    let rounds:Int
    let filter:Set<String>
    var seen = Set<Plan.Phrase.Kind>()
    var visited = Set<Int>()
    static func make(_ env:[String:String]) throws -> PhraseMotionBench? {
        guard let path = env["LOUPE_MOTION_ROOTS"] else { return nil }
        let dirs = try JSONDecoder().decode([String].self,from:Data(contentsOf:URL(fileURLWithPath:path)))
        return PhraseMotionBench(dirs,env:env)
    }
    init(_ roots:[String],env:[String:String]) {
        offscreen = env["LOUPE_MOTION_OFFSCREEN"] == "1"
        self.roots = roots
        self.rounds = max(1,min(8,Int(env["LOUPE_MOTION_ROUNDS"] ?? "") ?? 2))
        self.filter = Set((env["LOUPE_MOTION_PICK"] ?? "").split(separator:",").map(String.init))
        let app = NSApplication.shared
        if !offscreen { app.setActivationPolicy(.accessory) }
        let fullscreen = env["LOUPE_MOTION_FULLSCREEN"] == "1" && !offscreen
        let rect = fullscreen ? NSScreen.main!.frame : CGRect(x:0,y:0,width:1536,height:864)
        window = NSWindow(contentRect:rect,styleMask:[.borderless],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        if fullscreen { window.setFrame(rect,display:false) } else { window.center() }
        window.collectionBehavior.insert(.canJoinAllSpaces)
        window.level = fullscreen ? .screenSaver : .floating
        layer.frame = CGRect(origin:.zero,size:rect.size)
        layer.device = MetalContext.shared.device
        layer.pixelFormat = .bgra8Unorm_srgb
        layer.colorspace = CGColorSpace(name:CGColorSpace.displayP3)
        layer.framebufferOnly = false
        layer.isOpaque = true
        layer.contentsGravity = .resize
        let host = NSView(frame:rect)
        host.layer = layer
        host.wantsLayer = true
        window.contentView = host
        layer.drawableSize = size
    }
    func close() { if !offscreen { loop.stop() }; window.close() }

    func run(_ plan:Plan,_ beats:[Plan.Beat],set:Int,story:Bool,names:[String]) async throws {
        try #require(roots.indices.contains(set))
        let mode = story ? "story" : "window"
        let root = URL(fileURLWithPath:roots[set])
        for i in beats.indices where i > 0 {
            guard let phrase = beats[i].phrase else { continue }
            let id = "\(set)-\(mode)-\(i+1)"
            if !filter.isEmpty {
                if !filter.contains(id) { continue }
            } else if seen.contains(phrase.kind) && visited.contains(set) &&
                        !(story && phrase.film && phrase.kind == .roll) { continue }
            let a = beats[i-1], b = beats[i]
            let sources = a.sourceSet.union(b.sourceSet)
            var textures = [Int:TiledImage]()
            let start = CACurrentMediaTime()
            for k in sources.sorted() {
                try #require(!names[k].contains("/") && names[k] != "..")
                let url = root.appendingPathComponent(names[k])
                let texture = await SequenceLab.motionTexture(url,edge:6144)
                guard let texture else { throw CocoaError(.fileReadUnknown) }
                textures[k] = texture
            }
            let load = CACurrentMediaTime()-start
            func frame(_ beat:Plan.Beat) -> RenderPages {
                let cells = plan.visits(beat,screen:size,story:story)
                let images = cells.map { textures[$0.source]! }
                let tiles = cells.map { v in
                    let r = v.slot
                    let box = CGRect(x:r.minX,y:size.height-r.maxY,width:r.width,height:r.height)
                    let q = r.width/r.height/plan.shots[v.source].aspect
                    let w = max(v.crop.width,v.crop.height*q), h = w/q
                    let crop = CGRect(x:v.crop.midX-w/2,y:v.crop.midY-h/2,width:w,height:h)
                    return MontageTile(rect:box,source:crop)
                }
                let page = RenderPage(image:images[0],orientation:.up,color:nil,rect:CGRect(origin:.zero,size:size))
                var pages = RenderPages(first:page,montage:MontageFrame(panels:tiles,softness:4,curved:false))
                pages.montageImages = images
                pages.montageColors = cells.map { .next(shown:nil,url:plan.shots[$0.source].url,cube:nil,now:0,durationMs:0) }
                return pages
            }
            let from = frame(a), to = frame(b)
            let view = ViewTransform(imageSize:size,viewSize:size)
            let duration = phrase.kind == .roll ? min(1.15,max(0.6,0.28*Double(b.panels.count))) : 0.6
            if offscreen {
                try await measure(id,phrase,from:from,to:to,view:view,owner:plan.shots[b.lead].url,duration:duration,load:load)
                seen.insert(phrase.kind)
                visited.insert(set)
                continue
            }
            layer.drawableSize = size
            window.orderFrontRegardless()
            window.displayIfNeeded()
            if ProcessInfo.processInfo.environment["LOUPE_MOTION_FULLSCREEN"] == "1" {
                print("DISPLAY",window.frame,window.screen!.frame,window.convertToBacking(window.contentView!.bounds))
                try #require(window.frame == window.screen?.frame && window.convertToBacking(window.contentView!.bounds).size == size)
            }
            layer.drawableSize = size
            print("LAYER",layer.superlayer != nil,layer.frame,window.screen?.maximumFramesPerSecond ?? 0,window.contentView?.layer === layer)
            CATransaction.flush()
            loop.update(pages:from,transform:view,photoOwner:plan.shots[a.lead].url)
            try await Task.sleep(for:.milliseconds(550))
            for j in 0..<rounds {
                let reverse = !j.isMultiple(of:2)
                let target = reverse ? from : to
                let owner = plan.shots[reverse ? a.lead : b.lead].url
                let leadIn = OSAllocatedUnfairLock(initialState:0.0)
                let times = OSAllocatedUnfairLock(initialState:[Double]())
                loop.setFrameStatsEnabled(false)
                loop.setFrameStatsEnabled(true)
                loop.setPhotoTransitionBenchPresentation { frame,outcome in
                    if case .presented(let time) = outcome, frame.visible, frame.size.width == 6144, frame.size.height == 3456 {
                        if frame.stationaryLeadIn { leadIn.withLock { $0 = time } }
                        else { times.withLock { $0.append(time) } }
                    }
                }
                let stamp = CACurrentMediaTime()
                loop.update(pages:target,transform:view,photoOwner:owner,
                    phrase:PhraseRequest(phrase:phrase,previous:[],reverse:reverse,duration:duration))
                try await Task.sleep(for:.seconds(duration+0.22))
                loop.setPhotoTransitionBenchPresentation(nil)
                print("SURFACE",window.isVisible,window.occlusionState.rawValue,layer.drawableSize,loop.isPausedForPhotoTransitionBench)
                let sample = times.withLock { $0.sorted() }
                if let first = sample.first, leadIn.withLock({ $0 }) > 0 {
                    print("HOLD",id,j,Int((first-leadIn.withLock { $0 })*1e6))
                }
                let stats = loop.frameStats()
                let delta = zip(sample.dropFirst(),sample).map { Int((($0-$1)*1e6).rounded()) }
                print("MOTION",id,phrase.kind.rawValue.replacingOccurrences(of:" ",with:"_"),j,Int(load*1000),
                      Int(duration*1000),Int(((sample.first ?? stamp)-stamp)*1000),stats.gpuP50 ?? -1,stats.gpuP90 ?? -1,
                      delta.map(String.init).joined(separator:","))
                try #require(sample.count >= 3,"No animated 6K drawable for \(id)")
            }
            window.orderOut(nil)
            seen.insert(phrase.kind)
            visited.insert(set)
        }
    }
}
#endif

#if DEBUG
extension PhraseMotionBench {
    // No drawable while the display is asleep. Sample the same flight into a
    // real 6K colour attachment, without claiming presentation timestamps.
    func measure(_ id:String,_ phrase:Plan.Phrase,from:RenderPages,to:RenderPages,view:ViewTransform,
                 owner:URL,duration:Double,load:Double) async throws {
        let context = MetalContext.shared
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm_srgb,width:6144,height:3456,mipmapped:false)
        desc.usage = [.renderTarget,.shaderRead,.pixelFormatView]
        desc.storageMode = .shared
        let target = try #require(context.device.makeTexture(descriptor:desc))
        await withCheckedContinuation { continuation in
            context.prepareMontagePipelines(pixelFormat:target.pixelFormat) { continuation.resume() }
        }
        let renderer = TileRenderer(context:context,pixelFormat:target.pixelFormat)
        let steps = Int((duration*60).rounded())
        for j in 0..<rounds {
            let reverse = !j.isMultiple(of:2), next = reverse ? from : to
            let flight = try #require(PhraseFlight(owner:owner,from:view,phrase:phrase,
                previous:reverse ? to : from,next:next,start:0,duration:duration,reverse:reverse))
            let identities = (from.montageImages ?? []) + (to.montageImages ?? [])
            var samples = [Int](), changes = [Int](), previous = [UInt8]()
            for k in -1...steps {
                let frame = k < 0 ? (reverse ? to : from) : flight.pages(next,at:duration*Double(k)/Double(steps))
                let image = try #require(frame.first.image)
                let montage = try #require(frame.montage)
                let cb = try #require(context.queue.makeCommandBuffer())
                let painted = renderer.encodeMontage(image:image,orientation:.up,panels:montage.panels,
                    softness:montage.softness,curved:false,panelImages:frame.montageImages,
                    layout:montage.layoutMask,into:cb,target:target)
                try #require(painted != nil)
                await withCheckedContinuation { continuation in
                    cb.addCompletedHandler { _ in continuation.resume() }
                    cb.commit()
                }
                try #require(cb.status == .completed)
                // Sparse colour differences quantify endpoint discontinuities.
                // No stills, pixel values or source names are exported.
                var values = [UInt8]()
                var scan = [UInt8](repeating:0,count:6144*4)
                for y in stride(from:48,to:3456,by:96) {
                    scan.withUnsafeMutableBytes { raw in
                        target.getBytes(raw.baseAddress!,bytesPerRow:6144*4,from:MTLRegionMake2D(0,y,6144,1),mipmapLevel:0)
                    }
                    for x in stride(from:48,to:6144,by:96) { values.append(scan[x*4+1]) }
                }
                if k >= 0 {
                    if j == 0, let layers = frame.montageImages {
                        let pose = zip(montage.panels,layers).map { tile,texture in
                            let index = identities.firstIndex { $0 === texture } ?? -1
                            let r = tile.rect, c = tile.source
                            let geometry = [r.minX/6144,r.minY/3456,r.width/6144,r.height/3456,c.minX,c.minY,c.width,c.height]
                            return ([index] + geometry.map { Int(($0*10000).rounded()) }).map(String.init).joined(separator:",")
                        }
                        print("POSE",id,k,pose.joined(separator:" "))
                    }
                    samples.append(Int((cb.gpuEndTime-cb.gpuStartTime)*1e6))
                    var delta = 0
                    for i in values.indices { delta += abs(Int(values[i])-Int(previous[i])) }
                    changes.append(delta*100/values.count)
                }
                previous = values
            }
            print("OFFSCREEN",id,phrase.kind.rawValue.replacingOccurrences(of:" ",with:"_"),j,Int(load*1000),
                  samples.map(String.init).joined(separator:","),changes.map(String.init).joined(separator:","))
        }
    }
}
#endif
