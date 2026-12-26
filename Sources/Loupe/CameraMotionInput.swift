import AppKit
import MouseClient
import MouseContract

/// Captures only a uniquely matching device. A single pending flush bounds UI work during fast spins.
@MainActor final class CameraMotionInput {
    private let capture = PointingMotionCapture()
    private let source: String
    private var pending: DispatchWorkItem?
    private var held = false
    private var travel = 0.0
    private var rate = PointingRate()
    private var escape: Any?
    private var active = false

    static func prepare() { PointingMotionCapture.prepare() }

    init?(source: String, profile: PointingProfile) {
        guard PointingMotionCapture.canCapture(source: source) else { return nil }
        self.source = source
        capture.profile = profile
    }

    func start(move: @escaping @MainActor (Double) -> Void, stop: @escaping @MainActor () -> Void) -> Bool {
        guard capture.start(sourceName: source, onMove: { [weak self] sample in
            guard let self, self.active, !self.held, sample.x != 0 else { return }
            // Default sensitivity preserves the existing one-second time step per 1200 input counts.
            let motion = sample.scaled(defaultSensitivity: 0.2, rate: &self.rate)
            self.travel += motion.travel * motion.sensitivity / 240
            guard self.pending == nil else { return }
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.active, !self.held else { return }
                self.pending = nil
                let delta = self.travel
                self.travel = 0
                if delta != 0 { move(delta) }
            }
            self.pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.008, execute: work)
        }, onDisconnect: stop) else { return false }
        active = true
        escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53 else { return event }
            stop()
            return nil
        }
        return true
    }

    func hold(_ value: Bool) {
        held = value
        pending?.cancel()
        pending = nil
        travel = 0
        rate = PointingRate()
        if !held && active { CGAssociateMouseAndMouseCursorPosition(0) }
    }

    func stop() {
        guard active else { return }
        active = false
        hold(true)
        capture.stop()
        if let escape { NSEvent.removeMonitor(escape) }
    }
}
