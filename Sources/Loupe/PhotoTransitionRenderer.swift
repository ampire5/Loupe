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

/// Only identical stable redraws may prove visibility for the same successful
/// blit. A failed blit invalidates every receipt, in either callback order.
final class PhotoTransitionCaptureProof: Sendable {
    typealias Outcome = PhotoTransitionPresentation.Outcome
    private struct State {
        var original: Outcome?
        var visible: Outcome?
        var pending = 0
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    func submittedDuplicate() { state.withLock { $0.pending += 1 } }

    func completed(_ outcome: Outcome, duplicate: Bool = false) {
        state.withLock { s in
            if duplicate { s.pending -= 1 } else { s.original = outcome }
            if case .presented = outcome { s.visible = outcome }
        }
    }

    var outcome: Outcome? {
        state.withLock { s in
            guard let original = s.original else { return nil }
            if original == .failed { return .failed }
            return s.visible ?? (s.pending > 0 ? nil : original)
        }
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
        var space: CGColorSpace
        var transfer: PhotoTransfer?

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.epoch == rhs.epoch && lhs.width == rhs.width && lhs.height == rhs.height
                && lhs.space == rhs.space && (lhs.transfer == nil) == (rhs.transfer == nil)
        }
    }

    final class FlowState {
        let program: PhotoOpticalFlow
        let options: PhotoOpticalFlowOptions
        let presentation = PhotoTransitionCaptureProof()
        var submitted = false
        var result: PhotoOpticalFlow.Result?
        var pictures: (first: Bool, second: Bool, detail: Bool)?
        var transform: ViewTransform?

        init(program: PhotoOpticalFlow, options: PhotoOpticalFlowOptions) {
            self.program = program
            self.options = options
        }
    }

    struct Frame {
        let style: PhotoTransitionIntent.Style
        let outgoing: MTLTexture
        let transfer: PhotoTransfer?
        let fraction: Double
        let advancing: Bool
        let shift: Int
        let incoming: MTLTexture?
        let program: MTLRenderPipelineState?
        let flow: FlowState?

        var frozenPictures: (first: Bool, second: Bool, detail: Bool)? { flow?.pictures }
        func freeze(pictures: (first: Bool, second: Bool, detail: Bool), transform: ViewTransform) {
            guard let flow, flow.pictures == nil else { return }
            flow.pictures = pictures
            flow.transform = transform
        }

        var transitionClip: CGRect {
            CGRect(x: max(0, shift), y: 0, width: outgoing.width - abs(shift), height: outgoing.height)
        }

        func transform(_ original: ViewTransform) -> ViewTransform {
            if let frozen = flow?.transform { return frozen }
            guard shift != 0 else { return original }
            var shifted = original
            shifted.offset.dx += Double(shift) / (original.stretch?.factor ?? 1)
            return shifted
        }

        func encode(target: MTLTexture, commands: MTLCommandBuffer) -> Bool {
            // Endpoint frames stay reversible while held. Copy their exact pixels and defer
            // the optical-flow analysis until there is a fraction that actually needs it.
            if fraction == 0 {
                return PhotoTransitionComposite.encodeSlide(outgoing: outgoing, target: target,
                                                             shift: target.width, commands: commands)
            }
            if fraction == 1 {
                guard let incoming else { return true }
                return PhotoTransitionComposite.encodeSlide(outgoing: incoming, target: target,
                                                             shift: target.width, commands: commands)
            }
            switch style {
            case .instant: return false
            case .dissolve where transfer == nil:
                guard let pipeline = program else { return false }
                return PhotoTransitionComposite.encodeDissolve(outgoing: outgoing, target: target,
                    fraction: Float(fraction), pipeline: pipeline, commands: commands)
            case .morph, .dreamy, .crossWarp, .dissolve:
                guard let incoming, let program else { return false }
                return PhotoPort.encode(outgoing: outgoing, incoming: incoming, target: target,
                    fraction: Float(fraction), transfer: transfer, pipeline: program, commands: commands)
            case .opticalFlowSmooth, .opticalFlowRaw:
                guard let incoming, let flow else { return false }
                if flow.result == nil {
                    flow.result = flow.program.analyze(outgoing: outgoing, incoming: incoming,
                                                       options: flow.options, transfer: transfer, commands: commands)
                }
                guard let result = flow.result else { return false }
                return flow.program.encode(result, target: target, fraction: Float(fraction),
                                           raw: style == .opticalFlowRaw, commands: commands)
            case .slide:
                return PhotoTransitionComposite.encodeSlide(outgoing: outgoing, target: target,
                    shift: shift, commands: commands)
            }
        }
    }

    private struct Capture {
        let owner: URL
        var output: Output
        let presentation: PhotoTransitionCaptureProof
        let stable: Bool
    }

    private struct Active {
        let intent: PhotoTransitionIntent
        let started: CFTimeInterval
        let incoming: MTLTexture?
        let program: MTLRenderPipelineState?
        let flow: FlowState?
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
    private var awaiting: UInt64?
    private var deferredFrames = 0

    // Presentation of a refinement can be reported just after the next drawable
    // arrives. Keep the last picture visible without blocking the render thread.
    func deferForPresentation(_ intent: PhotoTransitionIntent, output: Output) -> Bool {
        // A new step can arrive before the ordinary still has been drawn.
        // Reuse only the immutable, visibly presented incoming flow texture.
        if let old = active, old.intent.generation != intent.generation,
           old.intent.to == intent.from, capture?.output == output,
           let flow = old.flow, let incoming = old.incoming, flow.submitted,
           old.intent.scrub == nil {
            surface = incoming
            active = nil
            capture = Capture(owner: intent.from, output: output, presentation: flow.presentation, stable: false)
        }
        guard active == nil, attempted != intent.generation, let capture,
              capture.owner == intent.from, capture.output == output,
              capture.presentation.outcome == nil else { return false }
        if awaiting != intent.generation {
            awaiting = intent.generation
            deferredFrames = 0
        }
        guard deferredFrames < 2 else { return false }
        deferredFrames += 1
        return true
    }

    init(device: MTLDevice) { self.device = device }

    func interrupt() { end() }

    /// The layer still retags and defers. Keep the confirmed source only when
    /// the replacement uses the exact same RGB matrix and transfer curves.
    func retag(for intent: PhotoTransitionIntent?, space: CGColorSpace) {
        guard let intent, active == nil, let source = capture, source.owner == intent.from,
              ICCDescription.sameMatrix(source.output.space, space) else { discard(); return }
        capture?.output.space = space
    }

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
                  case .presented = capture.presentation.outcome else { return nil }
            let (program, flowProgram) = Self.pipeline.withLockUnchecked {
                (output.transfer == nil ? $0.states[intent.style] : $0.tableStates[intent.style], $0.flow)
            }
            let flow: FlowState?
            if intent.style.opticalFlow {
                guard let flowProgram else { return nil }
                flow = FlowState(program: flowProgram, options: intent.flow)
            } else {
                guard !intent.style.blends || program != nil else { return nil }
                flow = nil
            }
            var incoming: MTLTexture?
            if intent.style.samplesBoth || (intent.style == .dissolve && output.transfer != nil) {
                // Draw the new page directly here. No extra full-screen copy per tick.
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb,
                    width: output.width, height: output.height, mipmapped: false)
                d.storageMode = .private
                d.usage = [.shaderRead, .renderTarget, .pixelFormatView]
                guard let texture = device.makeTexture(descriptor: d) else { return nil }
                incoming = texture
            }
            active = Active(intent: intent, started: time, incoming: incoming, program: program, flow: flow)
        }
        guard let active else { return nil }
        let progress = intent.scrub?.sample(at: time, durationMS: Double(intent.durationMS))
        let fraction = progress?.fraction ?? PhotoBlend.fraction(elapsedMS: (time - active.started) * 1000,
                                                                 durationMS: Double(intent.durationMS))
        let advancing = progress?.held != true
        if advancing && fraction >= 1 { end(); return nil }
        // The slide leaves and reaches rest gently while the dissolve keeps a linear-light mix.
        let travel = fraction * fraction * (3 - 2 * fraction)
        let shift = intent.style == .slide
            ? PhotoBlend.slideShift(width: output.width, fraction: travel, direction: intent.direction) : 0
        return Frame(style: intent.style, outgoing: outgoing, transfer: output.transfer, fraction: fraction,
                     advancing: advancing, shift: shift, incoming: active.incoming,
                     program: active.program, flow: active.flow)
    }

    /// One BGRA8 surface for the 6144 × 3456 backing store of a scaled
    /// 3072 × 1728 desktop. The earlier 6016 × 3384 cutoff excluded full-screen steps.
    static func fitsSurface(width: Int, height: Int) -> Bool {
        width > 0 && height > 0 && width <= (81 * 1024 * 1024 / 4) / height
    }

    static func canCapture(_ target: MTLTexture) -> Bool {
        target.pixelFormat == .bgra8Unorm_srgb && fitsSurface(width: target.width, height: target.height)
    }

    func requestCaptureRetry(generation: Int) -> Bool {
        guard captureGeneration == generation, captureRetries < Self.presentationRetryLimit,
              capture?.presentation.outcome == .skipped else { return false }
        captureRetries += 1
        return true
    }

    /// Requires visible, resident photo pixels, including a completed grid opening. A failed or unpresented write can
    /// never lend its texture to a later effect.
    func record(owner: URL, output: Output, generation: Int, stable: Bool, target: MTLTexture,
                commands: MTLCommandBuffer, drawable: CAMetalDrawable) -> Bool {
        // Presentation retries of the same static generation have identical pixels.
        // Replacing their receipt with an in-flight one would turn an immediate
        // key press into a cut. Never reuse across refinement, motion or retag.
        if stable, captureGeneration == generation, let capture, capture.stable,
           capture.owner == owner, capture.output == output {
            switch capture.presentation.outcome {
            case .presented: return true
            case nil:
                let proof = capture.presentation
                proof.submittedDuplicate()
                _ = PhotoTransitionPresentation(commands: commands, drawable: drawable) { outcome in
                    proof.completed(outcome, duplicate: true)
                }
                return true
            case .skipped, .failed: break
            }
        }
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
            descriptor.usage = [.shaderRead, .pixelFormatView]
            surface = device.makeTexture(descriptor: descriptor)
            unavailableOutput = surface == nil ? output : nil
            surface?.label = "Photo transition previous output"
        }
        guard let surface, let blit = commands.makeBlitCommandEncoder() else { return false }
        blit.label = "Capture eligible photo output"
        blit.copy(from: target, to: surface)
        blit.endEncoding()
        let proof = PhotoTransitionCaptureProof()
        capture = Capture(owner: owner, output: output, presentation: proof, stable: stable)
        _ = PhotoTransitionPresentation(commands: commands, drawable: drawable) { outcome in
            proof.completed(outcome)
            DebugLog.log("photo transition capture \(generation) outcome \(outcome)")
        }
        return true
    }

    /// Compile once per selected blend outside the frame path.
    private struct PreparedPipeline {
        var requested: Set<PhotoTransitionIntent.Style> = []
        var states: [PhotoTransitionIntent.Style: MTLRenderPipelineState] = [:]
        var tableStates: [PhotoTransitionIntent.Style: MTLRenderPipelineState] = [:]
        var flow: PhotoOpticalFlow?
    }

    private static let pipeline = OSAllocatedUnfairLock(uncheckedState: PreparedPipeline())

    static func prepare(_ style: PhotoTransitionIntent.Style, context: MetalContext) {
        let requested = style.opticalFlow ? PhotoTransitionIntent.Style.opticalFlowSmooth : style
        guard requested.blends, pipeline.withLock({ $0.requested.insert(requested).inserted }) else { return }
        DispatchQueue.global(qos: .utility).async {
            do {
                if style.opticalFlow {
                    let flow = try PhotoOpticalFlow(device: context.device)
                    pipeline.withLockUnchecked { $0.flow = flow }
                    return
                }
                let state: MTLRenderPipelineState
                switch style {
                case .instant, .slide, .opticalFlowSmooth, .opticalFlowRaw: return
                case .dissolve:
                    state = try PhotoTransitionComposite.makeDissolvePipeline(device: context.device,
                        pixelFormat: .bgra8Unorm_srgb)
                case .morph: state = try PhotoPort.morph.makePipeline(device: context.device)
                case .dreamy: state = try PhotoPort.dreamy.makePipeline(device: context.device)
                case .crossWarp: state = try PhotoPort.crossWarp.makePipeline(device: context.device)
                }
                pipeline.withLockUnchecked { $0.states[style] = state }
                let table: MTLRenderPipelineState
                switch style {
                case .dissolve: table = try PhotoPort.makeTableDissolve(device: context.device)
                case .morph: table = try PhotoPort.morph.makePipeline(device: context.device, table: true)
                case .dreamy: table = try PhotoPort.dreamy.makePipeline(device: context.device, table: true)
                case .crossWarp: table = try PhotoPort.crossWarp.makePipeline(device: context.device, table: true)
                default: return
                }
                pipeline.withLockUnchecked { $0.tableStates[style] = table }
            } catch {
                DebugLog.log("photo transition unavailable: \(error)")
            }
        }
    }
}
