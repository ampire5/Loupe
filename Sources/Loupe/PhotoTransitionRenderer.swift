import CoreGraphics
import Foundation
import LoupeCore
import LoupeRender
import Metal
import os
import QuartzCore

/// The two callbacks may arrive in either order. A skipped drawable or a failed command buffer supplies
/// no visible output. The callbacks retain neither the drawable nor the command buffer.
final class PhotoTransitionPresentation: Sendable {
    enum Outcome: Equatable, Sendable {
        case presented(CFTimeInterval), skipped, failed
    }

    private struct Result: Sendable {
        var gpu: Bool?
        var time: CFTimeInterval?
        var outcome: Outcome?
    }

    private let result = OSAllocatedUnfairLock(initialState: Result())
    private let observe: (@Sendable (Outcome) -> Void)?

    init(commands: MTLCommandBuffer, drawable: CAMetalDrawable, observe: (@Sendable (Outcome) -> Void)? = nil) {
        self.observe = observe
        commands.addCompletedHandler { [self] buffer in
            let succeeded = buffer.status == .completed
            update { $0.gpu = succeeded }
        }
        drawable.addPresentedHandler { [self] shown in
            let at = shown.presentedTime
            update { $0.time = at }
        }
    }

    var outcome: Outcome? { result.withLock { $0.outcome } }

    private func update(_ change: @Sendable (inout Result) -> Void) {
        let completed = result.withLock { current -> Outcome? in
            guard current.outcome == nil else { return nil }
            change(&current)
            if current.gpu == false { current.outcome = .failed }
            if current.gpu == true, let time = current.time {
                current.outcome = time > 0 ? .presented(time) : .skipped
            }
            return current.outcome
        }
        if let completed { observe?(completed) }
    }
}

/// One private copy of the last eligible ordinary drawable. No source pyramid or drawable is retained.
/// Its texture is read only after both completion and actual presentation, and remains immutable through the effect.
/// All texture and playback state belongs to the render thread.
final class PhotoTransitionRenderer {
    struct Output: Equatable {
        let epoch: UInt64
        let width: Int
        let height: Int
        let space: CGColorSpace
    }

    struct Frame {
        let style: PhotoTransitionIntent.Style
        let outgoing: MTLTexture
        let fraction: Double
        let shift: Int

        var transitionClip: CGRect {
            CGRect(x: max(0, shift), y: 0, width: outgoing.width - abs(shift), height: outgoing.height)
        }

        func transform(_ original: ViewTransform) -> ViewTransform {
            guard shift != 0 else { return original }
            var shifted = original
            shifted.offset.dx += Double(shift) / (original.stretch?.factor ?? 1)
            return shifted
        }

        func encode(target: MTLTexture, commands: MTLCommandBuffer) -> Bool {
            switch style {
            case .instant: return false
            case .dissolve:
                guard let pipeline = PhotoTransitionRenderer.pipeline.withLock({ $0.state }) else { return false }
                return PhotoTransitionComposite.encodeDissolve(outgoing: outgoing, target: target,
                    fraction: Float(fraction), pipeline: pipeline, commands: commands)
            case .slide:
                return PhotoTransitionComposite.encodeSlide(outgoing: outgoing, target: target,
                    shift: shift, commands: commands)
            }
        }
    }

    private struct Capture {
        let owner: URL
        let output: Output
        let presentation: PhotoTransitionPresentation
    }

    private struct Active {
        let intent: PhotoTransitionIntent
        let started: CFTimeInterval
    }

    // The real Metal display link can discard the first three drawables on resume. This is the same
    // bounded presentation retry allowance as the file-view receipt, and stops at confirmed output.
    static let presentationRetryLimit = 16

    private let device: MTLDevice
    private var captureGeneration: Int?
    private var captureRetries = 0
    private var surface: MTLTexture?
    private var unavailableOutput: Output?
    private var capture: Capture?
    private var active: Active?
    private var attempted: UInt64?

    init(device: MTLDevice) { self.device = device }

    func interrupt() { end() }

    func discard() {
        end()
        surface = nil
    }

    private func end() {
        active = nil
        capture = nil
    }

    func frame(through intent: PhotoTransitionIntent?, owner: URL?, output: Output?,
               at time: CFTimeInterval) -> Frame? {
        if let active, active.intent.generation != intent?.generation || capture?.output != output { end() }
        guard let intent, let output, owner == intent.to, let outgoing = surface else { return nil }
        if active == nil {
            guard attempted != intent.generation else { return nil }
            attempted = intent.generation
            guard let capture, capture.owner == intent.from, capture.output == output,
                  case .presented = capture.presentation.outcome,
                  intent.style != .dissolve || Self.pipeline.withLock({ $0.state != nil }) else { return nil }
            active = Active(intent: intent, started: time)
        }
        guard let active else { return nil }
        let fraction = PhotoBlend.fraction(elapsedMS: (time - active.started) * 1000, durationMS: Double(intent.durationMS))
        guard fraction < 1 else { end(); return nil }
        // The slide leaves and reaches rest gently while the dissolve keeps a linear-light mix.
        let travel = fraction * fraction * (3 - 2 * fraction)
        let shift = intent.style == .slide
            ? PhotoBlend.slideShift(width: output.width, fraction: travel, direction: intent.direction) : 0
        return Frame(style: intent.style, outgoing: outgoing, fraction: fraction, shift: shift)
    }

    /// The cap covers a 6016 × 3384 display at BGRA8 (77.7 MiB before row alignment).
    static func canCapture(_ target: MTLTexture) -> Bool {
        target.pixelFormat == .bgra8Unorm_srgb && target.width * target.height <= 6016 * 3384
    }

    func requestCaptureRetry(generation: Int) -> Bool {
        guard captureGeneration == generation, captureRetries < Self.presentationRetryLimit,
              capture?.presentation.outcome == .skipped else { return false }
        captureRetries += 1
        return true
    }

    /// Called only on an ordinary draw with resident, visible photo pixels. A failed or unpresented write can
    /// never lend its texture to a later effect.
    func record(owner: URL, output: Output, generation: Int, target: MTLTexture,
                commands: MTLCommandBuffer, drawable: CAMetalDrawable) -> Bool {
        capture = nil
        if captureGeneration != generation {
            captureGeneration = generation
            captureRetries = 0
        }
        guard unavailableOutput != output else { return false }
        if surface?.width != output.width || surface?.height != output.height {
            surface = nil
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: target.pixelFormat,
                width: output.width, height: output.height, mipmapped: false)
            descriptor.storageMode = .private
            descriptor.usage = .shaderRead
            surface = device.makeTexture(descriptor: descriptor)
            unavailableOutput = surface == nil ? output : nil
            surface?.label = "Photo transition previous output"
        }
        guard let surface, let blit = commands.makeBlitCommandEncoder() else { return false }
        blit.label = "Capture eligible photo output"
        blit.copy(from: target, to: surface)
        blit.endEncoding()
        capture = Capture(owner: owner, output: output,
                          presentation: PhotoTransitionPresentation(commands: commands, drawable: drawable) { outcome in
            DebugLog.log("photo transition capture \(generation) outcome \(outcome)")
        })
        return true
    }

    /// A single process-wide pipeline for the live layer's fixed format. Compilation is outside the first frame path.
    private struct PreparedPipeline {
        var requested = false
        var state: MTLRenderPipelineState?
    }

    private static let pipeline = OSAllocatedUnfairLock(uncheckedState: PreparedPipeline())

    static func prepareDissolve(_ context: MetalContext) {
        let requested = pipeline.withLock { ready -> Bool in
            guard !ready.requested else { return false }
            ready.requested = true
            return true
        }
        guard requested else { return }
        DispatchQueue.global(qos: .utility).async {
            do {
                let state = try PhotoTransitionComposite.makeDissolvePipeline(device: context.device,
                    pixelFormat: .bgra8Unorm_srgb)
                pipeline.withLockUnchecked { $0.state = state }
            } catch {
                DebugLog.log("photo dissolve unavailable: \(error)")
            }
        }
    }
}

/// Dissolve blends in the tagged surface's linear RGB. Slide copies exact, already tagged output pixels.
enum PhotoTransitionComposite {
    static func makeDissolvePipeline(device: MTLDevice, pixelFormat: MTLPixelFormat) throws -> MTLRenderPipelineState {
        let source = """
            #include <metal_stdlib>
            using namespace metal;
            vertex float4 photoTransitionVertex(uint index [[vertex_id]]) {
                return float4(index == 1 ? 3.0f : -1.0f, index == 2 ? 3.0f : -1.0f, 0.0f, 1.0f);
            }
            fragment float4 photoTransitionDissolve(float4 position [[position]],
                                                    texture2d<float, access::read> outgoing [[texture(0)]],
                                                    constant float& opacity [[buffer(0)]]) {
                return float4(outgoing.read(uint2(position.xy)).rgb, opacity);
            }
            """
        let library = try device.makeLibrary(source: source, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Linear photo dissolve"
        descriptor.vertexFunction = library.makeFunction(name: "photoTransitionVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "photoTransitionDissolve")
        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = pixelFormat
        attachment.isBlendingEnabled = true
        attachment.sourceRGBBlendFactor = .sourceAlpha
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.writeMask = [.red, .green, .blue]    // keep the already opaque target alpha
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }

    static func encodeDissolve(outgoing: MTLTexture, target: MTLTexture, fraction: Float,
                               pipeline: MTLRenderPipelineState, commands: MTLCommandBuffer) -> Bool {
        guard fraction.isFinite, (0...1).contains(fraction), matches(outgoing, target) else { return false }
        if fraction == 1 { return true }
        if fraction == 0 { return encodeSlide(outgoing: outgoing, target: target, shift: target.width, commands: commands) }
        let descriptor = MTLRenderPassDescriptor()
        let attachment = descriptor.colorAttachments[0]!
        attachment.texture = target
        attachment.loadAction = .load
        attachment.storeAction = .store
        guard let render = commands.makeRenderCommandEncoder(descriptor: descriptor) else { return false }
        render.label = "Dissolve previous photo"
        render.setRenderPipelineState(pipeline)
        render.setFragmentTexture(outgoing, index: 0)
        var opacity = 1 - fraction
        render.setFragmentBytes(&opacity, length: MemoryLayout<Float>.size, index: 0)
        render.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        render.endEncoding()
        return true
    }

    /// A positive shift moves the incoming photo right and the outgoing photo left.
    static func encodeSlide(outgoing: MTLTexture, target: MTLTexture, shift: Int, commands: MTLCommandBuffer) -> Bool {
        guard matches(outgoing, target), (-target.width...target.width).contains(shift) else { return false }
        if shift == 0 { return true }
        guard let blit = commands.makeBlitCommandEncoder() else { return false }
        blit.label = "Slide previous photo"
        blit.copy(from: outgoing, sourceSlice: 0, sourceLevel: 0,
                  sourceOrigin: MTLOrigin(x: shift > 0 ? outgoing.width - shift : 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: abs(shift), height: target.height, depth: 1),
                  to: target, destinationSlice: 0, destinationLevel: 0,
                  destinationOrigin: MTLOrigin(x: shift > 0 ? 0 : target.width + shift, y: 0, z: 0))
        blit.endEncoding()
        return true
    }

    private static func matches(_ outgoing: MTLTexture, _ target: MTLTexture) -> Bool {
        outgoing.width == target.width && outgoing.height == target.height && outgoing.pixelFormat == target.pixelFormat
    }
}
