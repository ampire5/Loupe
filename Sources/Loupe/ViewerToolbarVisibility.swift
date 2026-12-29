/// The desired viewer header from the current preference and pin. AppKit still owns reveal motion and transitions.
struct ViewerToolbarVisibility {
    enum Mode {
        case windowed(enabled: Bool)
        case fullScreen(enabled: Bool, tabsPinToolbar: Bool)
    }

    enum Surface { case viewer, fileView, comparison }

    enum FullScreenDecision: Equatable {
        case leaveUnchanged
        case apply(visible: Bool, autoHide: Bool)
    }

    let pinned: Bool
    let wanted: Bool
    let revealsInWindow: Bool
    private let isFullScreen: Bool

    init(_ mode: Mode, pinOverride: Bool?) {
        switch mode {
        case .windowed(let enabled):
            pinned = pinOverride ?? enabled
            wanted = pinOverride == true || enabled
            revealsInWindow = pinOverride == false && enabled
            isFullScreen = false
        case .fullScreen(let enabled, let tabsPinToolbar):
            pinned = pinOverride ?? (enabled && tabsPinToolbar)
            wanted = pinned || enabled
            revealsInWindow = false
            isFullScreen = true
        }
    }

    static func fullScreenDecision(for surface: Surface, selected: Bool,
                                   visibility: @autoclosure () -> ViewerToolbarVisibility) -> FullScreenDecision {
        guard selected else { return .leaveUnchanged }
        switch surface {
        case .viewer:
            let intent = visibility()
            return .apply(visible: intent.wanted, autoHide: !intent.pinned)
        case .fileView: return .apply(visible: true, autoHide: false)
        case .comparison: return .apply(visible: false, autoHide: !visibility().pinned)
        }
    }

    func showsStatus(requested: Bool, toolbarVisible: Bool?, toolbarArriving: Bool, allowsTogether: Bool) -> Bool {
        let toolbarShown = pinned || (!isFullScreen && (toolbarVisible ?? wanted))
        return !pinned && requested && (allowsTogether || (!toolbarShown && !toolbarArriving))
    }
}
