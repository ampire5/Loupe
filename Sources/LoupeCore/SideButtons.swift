import MouseContract
/// `mx-side-buttons` is the legacy configuration key for routing managed Back and Forward controls.
/// A pointer utility may capture the normal system events. MouseService can still observe supported controls.
///
/// - `watch` (default): MouseService listens; the system and the utility still get the buttons. While
///   the service confirms the watch, AppKit's events of these buttons are dropped
///   (`AppKitButtonFilter`): they would double the press. Another mouse's back / forward are dropped with them then.
/// - `take`: MouseService diverts them while Loupe is in front; AppKit sees none.
/// - `system`: AppKit's events only, as before §12.
public enum SideButtonsMode: String, Sendable, CaseIterable {
    case watch, take, system

    /// The logical controls to observe through MouseService.
    public var watchedControls: Set<PointerControl> { self == .watch ? Self.sideControls : [] }

    /// The logical controls to divert through MouseService.
    public var divertedControls: Set<PointerControl> { self == .take ? Self.sideControls : [] }

    private static let sideControls = Set(MouseButton.allCases.compactMap(\.sideControl))
}

extension MouseButton {
    /// The logical control for a side button that macOS also reports; nil for the others. Kept apart from `control`, the controls a
    /// binding diverts: the side buttons are diverted only by `mx-side-buttons=take`.
    public var sideControl: PointerControl? {
        switch self {
        case .back: .back
        case .forward: .forward
        default: nil
        }
    }

    /// Maps a logical managed control onto the existing input bindings.
    public init?(control: PointerControl) {
        guard let b = Self.allCases.first(where: { $0.control == control || $0.sideControl == control }) else { return nil }
        self = b
    }
}

/// Which presses reach the button recogniser when the same side button can come two ways (M4c spec §12.1): as AppKit's
/// other-mouse events and as LogiMouse's events (watched or diverted).
///
/// - AppKit: a side button LogiMouse hears (its control ID in `heard`, i.e. `LogiMouse.watching`) comes from the
///   mouse's own events, so its AppKit press is dropped. A release goes where its press went: one whose press reached the
///   recogniser before the watch was confirmed still does (or the press would stay held), one whose press was dropped
///   stays dropped.
/// - LogiMouse: the watch can be confirmed by the very press it reports (or its reply comes after AppKit's events), so
///   AppKit's press may already have passed: a mouse press of a side button whose AppKit press passed less than
///   `duplicateWindow` ago, or is still held, is the same press and is dropped. A watched press also counts only while
///   the pointer is over one of Loupe's windows: the system delivers the button to the window under the pointer too,
///   and back over Finder must not also step Loupe's stats. A dropped mouse press drops its release. The `MX_*`
///   buttons (and a side button taken with `mx-side-buttons=take`) are diverted: they always pass.
public struct AppKitButtonFilter: Sendable {
    /// How long after AppKit's press of a side button the mouse's report of a press is taken for the same press.
    public static let duplicateWindow = 0.1

    /// The buttons AppKit pressed and whether each press was passed on.
    private var held: [MouseButton: Bool] = [:]
    /// When AppKit's last passed press of each side button came (NSEvent's clock).
    private var passedAt: [MouseButton: Double] = [:]
    /// The mouse presses dropped, whose releases are dropped too.
    private var mouseDropped: Set<MouseButton> = []

    public init() {}

    /// Whether an AppKit event of `b` is dropped right now: LogiMouse brings that button itself.
    public static func drops(_ b: MouseButton, heard: Set<PointerControl>) -> Bool {
        b.sideControl.map(heard.contains) ?? false
    }

    /// An AppKit button down at `t` (NSEvent's clock): true when it goes to the recogniser.
    public mutating func down(_ b: MouseButton, heard: Set<PointerControl>, at t: Double) -> Bool {
        let pass = !Self.drops(b, heard: heard)
        held[b] = pass
        if pass { passedAt[b] = t }
        return pass
    }

    /// An AppKit button up: true when it goes to the recogniser.
    public mutating func up(_ b: MouseButton, heard: Set<PointerControl>) -> Bool {
        held.removeValue(forKey: b) ?? !Self.drops(b, heard: heard)
    }

    /// A press from LogiMouse's events at `t` (the same clock as `down`). `watched`: LogiMouse hears the button without
    /// taking it (the system gets it too); `overOwnWindow`: the pointer is over one of Loupe's windows. True when it
    /// goes to the recogniser.
    public mutating func mousePress(_ b: MouseButton, at t: Double, watched: Bool, overOwnWindow: Bool) -> Bool {
        var pass = true
        if b.sideControl != nil {
            let duplicate = held[b] == true || passedAt[b].map { t - $0 < Self.duplicateWindow } ?? false
            pass = !duplicate && (!watched || overOwnWindow)
        }
        if pass { mouseDropped.remove(b) } else { mouseDropped.insert(b) }
        return pass
    }

    /// A release from LogiMouse's events: true when it goes to the recogniser (its press did).
    public mutating func mouseRelease(_ b: MouseButton) -> Bool { mouseDropped.remove(b) == nil }

    /// Whether any passed AppKit press is still held here: when none is, `lostReleases` has nothing to report and the
    /// caller need not read `NSEvent.pressedMouseButtons`.
    public var hasHeld: Bool { held.values.contains(true) }

    /// The passed AppKit presses whose button is up in fact (`pressedButtons`: `NSEvent.pressedMouseButtons`, bit n for
    /// AppKit's button n): their release went where Loupe does not hear it (a tab that was switched away, another app's
    /// window). Each is reported once and forgotten here; the caller drops it from the recogniser, so a held button that
    /// is no longer held cannot take the plain wheel. LogiMouse's presses are not AppKit's and never show here.
    public mutating func lostReleases(pressedButtons: Int) -> [MouseButton] {
        let lost = [(MouseButton.middle, 2), (.back, 3), (.forward, 4)].filter { b, number in
            held[b] == true && pressedButtons & (1 << number) == 0
        }.map(\.0)
        for b in lost { held.removeValue(forKey: b) }
        return lost
    }

    /// Forgets the presses in flight (with the recogniser's `cancelAll`).
    public mutating func reset() {
        held = [:]
        passedAt = [:]
        mouseDropped = []
    }
}
