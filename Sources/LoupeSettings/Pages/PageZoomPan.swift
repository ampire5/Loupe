import LoupeCore
import SettingsKit
import SwiftUI

extension SettingsPanel {
    /// Zoom & Pan (spec §5): zoom, right-button zoom, pan and inertia, pan indicators.
    static let zoomPan = SettingsPage("zoom-pan", "Zoom & Pan", symbol: "plus.magnifyingglass", sections: [
        SettingsSection("Opening & Navigation", rows: [
            .choice("default-zoom-mode", "Default zoom", [
                (word: "fit", title: "Fit"), (word: "fit-width", title: "Fit width"),
                (word: "fit-height", title: "Fit height"), (word: "fill", title: "Fill"),
                (word: "50%", title: "50 %"), (word: "100%", title: "100 %"), (word: "200%", title: "200 %"),
            ], symbol: "arrow.up.left.and.down.right.magnifyingglass",
            description: "Applies when opening a photo at launch or from Finder, and when Keep Manual zoom is off. "
                + "The default is Fit. You can also set a custom percentage in loupe.conf."),
            .toggle("keep-zoom-position", "Keep Manual zoom and position", symbol: "lock",
                    description: "Remember zoom and position for each aspect ratio in this tab as you browse. "
                        + "Turn this off to use Default zoom. L switches it for the current tab."),
            .choice("keep-zoom-as", "Keep the same", [
                (word: "share", title: "Fraction of the photo"), (word: "scale", title: "Pixel scale"),
                (word: "screen", title: "Area on screen"),
            ], symbol: "arrow.left.and.right.square",
            description: "Controls what stays consistent when you go to the next photo after a manual zoom. "
                + "Press K to switch choices for this tab."),
            .choice("smart-zoom", "SmartZoom", [(word: "off", title: "Manual"), (word: "pan", title: "Pan only"),
                (word: "frame", title: "Auto framing")], symbol: "camera.metering.center.weighted",
                description: "⇧Z always applies Auto. ⌥S switches Manual / SmartZoom without changing the view. N selects the next complete group; M changes profile."),
            .toggle("fit-upscale", "Enlarge small photos in Fit", symbol: "arrow.up.left.and.arrow.down.right",
                    description: "Fill more of the window when a photo is smaller than it. Turn this off to show it at 100%, centred."),
        ]),
        SettingsSection("Long Images", rows: [
            .toggle("long-image-reading", "Read long images one screen at a time", symbol: "rectangle.portrait",
                    description: "Start at the edge of a long image. The default Space key advances one screen."),
            .number("long-image-overlap", "Screen overlap", unit: "%", step: 5, symbol: "square.on.square.intersection.dashed",
                    description: "How much of the previous screen stays visible after each step. Default 10%."),
        ]),
        SettingsSection("Zoom Stops", rows: [
            .choice("zoom-stop-mode", "Zoom stop mode", [
                (word: "fixed", title: "Fixed"), (word: "adaptive", title: "Adaptive"), (word: "off", title: "Off"),
            ], symbol: "dot.scope",
                    description: "Fixed holds at each mark in the approach direction. Adaptive lets you push through. "
                        + "U cycles modes for this tab. Shift+U saves the current mode as default.",
                    nested: [ZoomStopStrength.row], off: ["fixed", "off"]),
            .custom("Standard zoom stops", searchTexts: { ["Zoom stops", "Fit width", "Fit height", "100%"] }) {
                StandardZoomStops()
            },
            .group("Custom zoom stops", symbol: "scope", description: "Add percentages or edit the complete list.", expands: [
                .text("zoom-stops", "Zoom stop list", placeholder: "fit-width,fit-height,100%",
                      description: "Separate stops with commas. For example, fit-width,75%,100%. Enter none to clear all stops."),
            ]),
            .toggle("zoom-stop-haptics", "Haptic click at a stop", symbol: "hand.tap",
                    description: "A light trackpad click when the zoom reaches a stop. Default on."),
        ]),
        SettingsSection("Gesture & Pan Settings", rows: [
            .group("SmartZoom", symbol: "camera.viewfinder",
                   description: "Choose subject detection and double-tap behaviour.", expands: [
                .toggle("smart-zoom-gesture", "Double tap applies auto framing", symbol: "hand.tap.fill",
                    description: "Two-finger double tap switches Fit / 100% by default. Turn this on to apply Auto instead."),
                .text("subject-target", "Subject", placeholder: "face,person,object,saliency", symbol: "person.crop.rectangle",
                      description: "Where a subject is looked for, the first one found wins: face, person, object "
                          + "(animals and things in front), saliency (where the eye goes). Default all four in that order."),
                .toggle("subject-recheck", "Look again in the crop", symbol: "rectangle.dashed.badge.record",
                        description: "With Show Subjects (⇧G): once a zoomed view rests, the visible part alone is looked "
                            + "at again and what is found there is drawn in orange, as the subject may change with the "
                            + "crop. Nothing moves the view by it. Default off."),
                .choice("subject-analysis", "Subject analysis scheduling", [
                    (word: "ahead", title: "Ahead"), (word: "on-demand", title: "When asked"), (word: "off", title: "SmartZoom requests only"),
                ], symbol: "sparkle.magnifyingglass",
                description: "Ahead: the photo on screen and the next few are looked at in the background. When asked: "
                    + "only the photo on screen, only while it is needed. SmartZoom requests only: no pre-analysis. "
                    + "With SmartZoom off, Hold at subject centres can look at the current photo with Ahead or When asked. Default Ahead."),
            ]),
            .group("Gesture Zoom", symbol: "hand.pinch",
                   description: "Adjust the zoom anchor, animation and gesture limits.", expands: [
                .choice("zoom-anchor", "Gesture zoom towards", [
                    (word: "pointer", title: "The pointer"), (word: "center", title: "The centre"),
                    (word: "subject", title: "The subject"),
                ], symbol: "dot.viewfinder",
                description: "The point a pinch, wheel or right-button zoom keeps in place: the spot under the pointer, "
                    + "the window's centre, or the photo's subject (the pointer until it is found). ⌥Z cycles it for the "
                    + "folder. Default The pointer."),
                .toggle("zoom-anchor-center", "Bring the subject to the centre", symbol: "target",
                        description: "With Gesture zoom towards The subject: zooming in moves the subject to the middle "
                            + "of the window, there at Subject size (within one doubling when already closer); zooming "
                            + "out leaves it where it was. Off: it stays where it is on screen. Default on."),
                .number("subject-size", "Subject size", unit: "%", step: 5, symbol: "viewfinder.rectangular",
                        description: "How much of the window the subject takes under Zoom to Subject (⇧Z): 20–100 %; "
                            + "default 60."),
                .number("zoom-animation", "Zoom animation", unit: "ms", step: 10, symbol: "timer",
                        description: "Zoom changes by keys, menu and double click ease around the point that stays. "
                            + "0–1000 ms, 0 = instant; default 150."),
                .toggle("zoom-rubber-band", "Rubber band at the zoom limits",
                        symbol: "arrow.up.and.down.and.arrow.left.and.right",
                        description: "Pinch and right-button zoom go past the limits (up to ×1.25) with resistance and "
                            + "spring back. Default on."),
            ]),
            .group("Right-Button Zoom", symbol: "computermouse.fill",
                   description: "Adjust drag speed, direction and inertia.", expands: [
                .number("rmb-zoom-speed", "Speed", unit: "×", step: 0.25, symbol: "speedometer",
                        description: "Drag up or down with the right button: 1 doubles in 200 pt, 1.5 in ~133 pt, 3 in "
                            + "~67 pt. 0.25–5, default 1.5."),
                .toggle("rmb-zoom-inertia", "Inertia", symbol: "wind",
                        description: "Let go while moving and the zoom coasts for ~2 s, up to the next stop or limit; a "
                            + "click, wheel, key or photo switch stops it. Default off."),
                .toggle("rmb-zoom-invert", "Invert", symbol: "arrow.up.arrow.down",
                        description: "Drag down to zoom in (the inertia follows). Default off."),
            ]),
            .group("Pan & Inertia", symbol: "move.3d",
                   description: "Adjust how the photo moves while panning and after release.", expands: [
                .toggle("subject-pan-detents", "Hold at subject centres", symbol: "viewfinder.circle",
                        description: "When panning slowly, the view holds as a detected subject reaches the centre. "
                            + "Continue panning to move past it. Default off."),
                .toggle("drag-inertia", "Inertia after a drag", symbol: "hand.draw",
                        description: "A photo thrown with the left button keeps sliding. Default on.",
                        nested: [
                            .number("inertia-deceleration", "Deceleration", step: 0.001,
                                    description: "Speed kept per millisecond: 0.99 short, 0.998 as in iOS (default), "
                                        + "0.999 long. 0.99–0.999."),
                        ]),
                .toggle("rubber-band", "Rubber band at the edges", symbol: "rectangle.dashed",
                        description: "Past the edge the photo stretches with resistance and springs back; inertia "
                            + "overshoots by at most a third of the window. Default on."),
            ]),
            .group("Pan Indicators", symbol: "rectangle.center.inset.filled",
                   description: "Choose when the indicators appear and how quickly they fade.", expands: [
                .choice("pan-indicators", "Pan indicators", [
                    (word: "auto", title: "Auto"), (word: "always", title: "Always"), (word: "no", title: "Off"),
                ], symbol: "rectangle.inset.filled",
                description: "Bars at the window's edges when the photo is larger than the window. Auto: while panning "
                    + "and zooming. P cycles them, ⇧P saves. Default Auto.",
                nested: [
                    .number("pan-indicators-hide", "Hide after", unit: "ms", step: 50,
                            description: "Auto: how long the bars stay after the last move. 0–5000 ms, default 400."),
                    .number("pan-indicators-fade", "Fade", unit: "ms", step: 50,
                            description: "Auto: how long they take to fade. 0–2000 ms, default 250."),
                    .toggle("pan-indicators-on-switch", "Show on photo switch",
                            description: "Also when switching photos with a kept zoom; off: only when panning or zooming "
                                + "the same photo. Default off."),
                ], off: ["no"]),
            ]),
        ]),
    ])
}

private struct ZoomStopStrength: View {
    @Environment(SettingsModel.self) private var model
    @FocusState private var exactFocused: Bool
    private static let key = "zoom-stop-breakaway"
    static let row = SettingsRow(key: key, kind: .custom(
        searchTexts: { ["Zoom stop breakaway", "Adaptive stop", "Exact stop strength"] },
        view: { AnyView(ZoomStopStrength()) }), title: "Zoom stop strength")
    private static let options = [
        (title: "Light", value: "0.02"), (title: "Standard", value: "0.04"),
        (title: "Firm", value: "0.08"),
    ]

    var body: some View {
        if model.value("zoom-stop-mode") == "adaptive" {
            let key = Self.key
            let current = Double(model.value(key))
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("Zoom stop strength")
                    Spacer()
                    ForEach(Self.options, id: \.value) { option in
                        let selected = current == Double(option.value)
                        Button(option.title) {
                            model.cancelEditing(key)
                            model.set(key, option.value)
                        }
                        .buttonStyle(.bordered)
                        .tint(selected ? .accentColor : .secondary)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                HStack(spacing: 8) {
                    Text("Higher values require more gesture travel to leave a stop.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("Exact")
                    TextField("Exact stop strength", text: Binding(
                        get: { model.draft(key) ?? model.value(key) },
                        set: { model.updateDraft(key, $0) }
                    ))
                    .labelsHidden()
                    .frame(width: 62)
                    .multilineTextAlignment(.trailing)
                    .focused($exactFocused)
                    .onSubmit { commit() }
                    .onChange(of: exactFocused) { _, focused in
                        if focused { model.beginEditing(key) } else { commit() }
                    }
                    .onExitCommand { model.cancelEditing(key) }
                    .accessibilityLabel("Exact stop strength")
                    .accessibilityHint("Enter a number from 0.005 to 0.5. Standard is 0.04.")
                }
                if let error = model.error(key) { Text(error).font(.caption).foregroundStyle(.red) }
            }
            .padding(.leading, 36)
            .padding(.trailing, 12)
            .padding(.vertical, 8)
        }
    }

    private func commit() {
        guard let draft = model.draft(Self.key) else { return }
        model.updateDraft(Self.key, SettingsModel.normalizedNumber(draft))
        model.commit(Self.key)
    }
}

/// Uses the same ordered tokens and toggle operation as the viewer’s Zoom menu.
struct StandardZoomStops: View {
    @Environment(SettingsModel.self) private var model
    static let choices: [(stop: ZoomStop, title: String)] = [
        (.fitWidth, "Fit width"), (.fitHeight, "Fit height"), (.percent(100), "100%"),
    ]
    static let key = "zoom-stops"

    var body: some View {
        let value = model.value(Self.key)
        let draft = model.draft(Self.key)
        let config = Self.config(for: value)
        HStack(spacing: 16) {
            ForEach(Self.choices, id: \.stop) { item in
                Toggle(item.title, isOn: Binding(
                    get: { config.hasZoomStop(item.stop) },
                    set: { _ in Self.toggle(item.stop, in: model) }
                ))
                .toggleStyle(.checkbox)
                .accessibilityHint("Pause at this zoom when stops are enabled.")
            }
        }
        .disabled(draft != nil && draft != value)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 36)
        .padding(.vertical, 12)
    }

    static func toggle(_ stop: ZoomStop, in model: SettingsModel) {
        let value = model.value(key)
        guard model.draft(key).map({ $0 == value }) ?? true else { return }
        var config = config(for: value)
        let enabled = !config.hasZoomStop(stop)
        model.cancelEditing(key)
        if let store = model.store as? ConfigSettingsStore, store.enqueueZoomStop(stop, enabled: enabled) { return }
        config.toggleZoomStop(stop)
        guard let updated = config.text(forKey: key) else { return }
        model.set(key, updated)
    }

    private static func config(for value: String) -> Config {
        var config = Config()
        _ = config.set(key, value)
        return config
    }
}
