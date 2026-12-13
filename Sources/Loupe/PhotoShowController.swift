import Foundation
import LoupeCore
import QuartzCore

/// One window's explicit slideshow. Selection and rendering stay with the ordinary viewer.
@MainActor final class PhotoShowController {
    struct Context: Equatable {
        let navigation: UInt64
        let visit: CinematicController.Visit?
        let eligible: Bool
        let cameraExpected: Bool
    }

    struct Receipt: Equatable, Sendable {
        enum Kind: Equatable, Sendable { case first, final }
        let attempt: UInt64
        let visit: CinematicController.Visit
        let kind: Kind
        let expectedTransform: ViewTransform?
    }

    enum State: Equatable { case stopped, paused, playing }
    enum Advance { case advanced, end, blocked }

    struct Clock: Sendable {
        let now: @MainActor @Sendable () -> CFTimeInterval
        let sleep: @MainActor @Sendable (CFTimeInterval) async throws -> Void

        static let system = Clock(now: { CACurrentMediaTime() }, sleep: { deadline in
            try await Task.sleep(for: .seconds(max(0, deadline - CACurrentMediaTime())))
        })
    }

    private struct Frame {
        let visit: CinematicController.Visit
        var timing: PlaybackSequence.Timing
        var expectsCamera: Bool
        var finalTransform: ViewTransform?
        var request: Receipt?

        init(visit: CinematicController.Visit, expectsCamera: Bool) {
            self.visit = visit
            self.expectsCamera = expectsCamera
            timing = PlaybackSequence.Timing(waitsForCamera: expectsCamera)
        }
    }

    private enum WaitReason: Equatable {
        case advance(CFTimeInterval)
        case receipt(Receipt)
        case camera
    }

    // The enabled camera path can take two 6-second moves and a 3-second hold.
    private static let onScreenWaitLimit: CFTimeInterval = 20

    private let clock: Clock
    private var context = Context(navigation: 0, visit: nil, eligible: false, cameraExpected: false)
    private var attempt: UInt64 = 0
    private var expectedNavigation: UInt64?
    private var advancingFrom: UInt64?
    private var startsCurrentCamera = false
    private var frame: Frame?
    private var wait: Task<Void, Never>?
    private var waitID: UInt64 = 0
    private var waitReason: WaitReason?
    private(set) var state = State.stopped
    var hasScheduledAdvance: Bool { if case .advance? = waitReason { true } else { false } }
    var hasPendingWait: Bool { wait != nil }
    var minimumDwell: TimeInterval = 3 { didSet { if minimumDwell != oldValue { reconsider() } } }
    var onAdvance: (() -> Advance)?
    var onStartCurrentCamera: ((CinematicController.Visit) -> Bool)?
    var onRequestPresentation: ((Receipt) -> Void)?
    var onBecameInactive: (() -> Void)?
    #if DEBUG
    var onAcceptedPresentation: ((Receipt, CFTimeInterval) -> Void)?
    #endif

    init(clock: Clock = .system) { self.clock = clock }

    func play() {
        guard state != .playing, context.eligible else { return }
        attempt &+= 1
        state = .playing
        expectedNavigation = context.navigation
        startsCurrentCamera = true
        acceptCurrentFrame()
    }

    func pause() {
        if state == .playing { becomeInactive(.paused) }
    }

    func stop() {
        if state != .stopped { becomeInactive(.stopped) }
    }

    func update(_ next: Context) {
        context = next
        guard state == .playing else { return }
        guard next.eligible else { pause(); return }
        // Session navigation may notify its observers synchronously, including while retiring the old frame.
        if next.navigation == advancingFrom { return }
        guard next.navigation == expectedNavigation,
              frame == nil || frame?.visit == next.visit else { pause(); return }
        acceptCurrentFrame()
    }

    func presented(_ time: CFTimeInterval?, for receipt: Receipt) {
        guard matchesCurrent(receipt.visit, attempt: receipt.attempt), var current = frame,
              current.request == receipt else { return }
        guard let time, time.isFinite, time > 0 else { pause(); return }
        let accepted: Bool
        switch receipt.kind {
        case .first: accepted = current.timing.confirmFirstFrame(at: time)
        case .final: accepted = current.timing.confirmFinalFrame(at: time)
        }
        guard accepted else { pause(); return }
        cancelWait()
        current.request = nil
        if receipt.kind == .final { current.finalTransform = nil }
        frame = current
        #if DEBUG
        onAcceptedPresentation?(receipt, time)
        #endif
        requestFinalFrameIfReady()
        reconsider()
    }

    func cameraResolved(_ visit: CinematicController.Visit, outcome: CinematicController.Outcome,
                        transform: ViewTransform) {
        guard matchesCurrent(visit, attempt: attempt), var current = frame, current.expectsCamera else { return }
        if !outcome.needsTerminalPresentation { pause(); return }
        guard current.timing.cameraSettled() else { return }
        current.expectsCamera = false
        current.finalTransform = transform
        frame = current
        requestFinalFrameIfReady()
    }

    private func acceptCurrentFrame() {
        guard frame == nil, let visit = context.visit else { return }
        let playAttempt = attempt
        let startsCamera = startsCurrentCamera
        startsCurrentCamera = false
        frame = Frame(visit: visit, expectsCamera: startsCamera || context.cameraExpected)
        if startsCamera {
            let started = onStartCurrentCamera?(visit) ?? false
            guard matchesCurrent(visit, attempt: playAttempt) else { return }
            if !started {
                frame?.expectsCamera = false
                frame?.timing.useOrdinaryFrame()
            }
        }
        requestPresentation(.first, transform: nil)
    }

    private func requestFinalFrameIfReady() {
        guard state == .playing, let current = frame, current.request == nil,
              current.timing.firstPresentedAt != nil, let transform = current.finalTransform else { return }
        requestPresentation(.final, transform: transform)
    }

    private func requestPresentation(_ kind: Receipt.Kind, transform: ViewTransform?) {
        guard let current = frame, let onRequestPresentation else { pause(); return }
        let receipt = Receipt(attempt: attempt, visit: current.visit, kind: kind, expectedTransform: transform)
        frame?.request = receipt
        schedule(.receipt(receipt), until: clock.now() + Self.onScreenWaitLimit, visit: current.visit)
        onRequestPresentation(receipt)
    }

    private func matchesCurrent(_ visit: CinematicController.Visit, attempt proposed: UInt64) -> Bool {
        state == .playing && context.eligible && attempt == proposed && context.visit == visit
            && expectedNavigation == visit.navigation && frame?.visit == visit
    }

    private var dwell: TimeInterval {
        minimumDwell.isFinite ? min(max(minimumDwell, 1), 30) : 3
    }

    private func reconsider() {
        guard let current = frame, matchesCurrent(current.visit, attempt: attempt) else { return }
        let deadline: CFTimeInterval
        switch current.timing.decision(visible: context.eligible, playing: state == .playing, now: clock.now(), dwell: dwell) {
        case .waiting:
            if current.expectsCamera, current.request == nil, current.timing.firstPresentedAt != nil {
                schedule(.camera, until: clock.now() + Self.onScreenWaitLimit, visit: current.visit)
            } else if hasScheduledAdvance {
                cancelWait()
            }
            return
        case .waitUntil(let time): deadline = time
        case .advance:
            guard let first = current.timing.firstPresentedAt else { return }
            deadline = first + dwell
        }
        schedule(.advance(deadline), until: deadline, visit: current.visit)
    }

    private func schedule(_ reason: WaitReason, until deadline: CFTimeInterval, visit: CinematicController.Visit) {
        guard waitReason != reason else { return }
        cancelWait()
        waitReason = reason
        let timestamp = waitID, playAttempt = attempt, clock = self.clock
        wait = Task { [weak self] in
            guard !Task.isCancelled else { return }
            do { try await clock.sleep(deadline) }
            catch { return }
            guard !Task.isCancelled, let self, waitID == timestamp,
                  matchesCurrent(visit, attempt: playAttempt) else { return }
            wait = nil
            waitReason = nil
            switch reason {
            case .advance: advanceWhenReady()
            case .receipt(let receipt):
                if frame?.request == receipt { pause() }
            case .camera:
                if frame?.expectsCamera == true { pause() }
            }
        }
    }

    private func advanceWhenReady() {
        guard let current = frame, matchesCurrent(current.visit, attempt: attempt) else { return }
        guard current.timing.decision(visible: context.eligible, playing: state == .playing,
                                      now: clock.now(), dwell: dwell) == .advance else { reconsider(); return }
        let playAttempt = attempt
        advancingFrom = current.visit.navigation
        expectedNavigation = current.visit.navigation &+ 1
        frame = nil
        let result = onAdvance?() ?? .blocked
        guard state == .playing, attempt == playAttempt else { return }
        advancingFrom = nil
        switch result {
        case .advanced: update(context)
        case .end: stop()
        case .blocked: pause()
        }
    }

    private func becomeInactive(_ next: State) {
        state = next
        attempt &+= 1
        expectedNavigation = nil
        advancingFrom = nil
        startsCurrentCamera = false
        frame = nil
        cancelWait()
        onBecameInactive?()
    }

    private func cancelWait() {
        waitID &+= 1
        wait?.cancel()
        wait = nil
        waitReason = nil
    }
}
