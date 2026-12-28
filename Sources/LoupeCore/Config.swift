import MouseContract
import FilmstripModel
import Foundation
import SlotModel
import HomeScreenModel

/// `appearance`: light or dark windows and Home (the photo and everything over it stay dark). `system` follows macOS.
public enum AppAppearance: String, Sendable {
    case system, light, dark

    /// Whether the app is forced dark (true), forced light (false) or follows macOS (nil, `system`).
    public var prefersDark: Bool? {
        switch self {
        case .system: return nil
        case .light: return false
        case .dark: return true
        }
    }
}

/// `strip-window`: the thumbnail strip in a window (fullscreen always shows it over the photo).
public enum StripWindowMode: String, Sendable {
    case over, beside, hidden
}

public enum PhotoTransitionStyle: String, Sendable {
    case off, dissolve, slide, morph, dreamy, crossWarp = "cross-warp"
    case opticalFlowSmooth = "optical-flow-smooth", opticalFlowRaw = "optical-flow-raw"
}

public struct PhotoOpticalFlowOptions: Equatable, Sendable {
    public var analysisWidth = 1920
    public var warpPercent = 100
    public var smoothingPercent = 100
    public var adaptiveSmoothing = true
    public var subpixel = true
    public var occlusion = true

    public init() {}
    public static let analysisWidths = [480, 960, 1440, 1920]
    public static let percentRange = 0...200
}

/// `strip-scroll-direction`: which way a two-finger swipe over the strip moves the selection (the kit's
/// `FilmstripScrollDirection`: `natural`, fingers left go to the next files, the default, or `reversed`).
public typealias StripScrollDirection = FilmstripScrollDirection

/// `launch-reveal`: when the photo first appears at a launch that goes back into full screen. `settled` (the default):
/// once the window is in full screen, so the system's animation moves an empty window (the photo popping up in it and
/// growing with it read as a jump, user 2026-10-16); `immediate`: as soon as it is decoded, during the animation.
public enum LaunchReveal: String, Sendable {
    case settled, immediate
}

/// `icon-set`: the set the line icons are drawn from (the kit's `Icons.Set`, by the same names).
public enum IconSet: String, Sendable, CaseIterable {
    case lucide, sf
}

/// `toast-position`: where a toast sits, one of the window's six places. `left`, `center` and `right` are the bottom ones.
public enum ToastPosition: String, Sendable, CaseIterable {
    case topLeft = "top-left", top, topRight = "top-right"
    case bottomLeft = "bottom-left", bottom, bottomRight = "bottom-right"

    public static let left = bottomLeft, center = bottom, right = bottomRight

    public init?(text: String) {
        switch text.lowercased() {
        case "left": self = .bottomLeft
        case "center", "centre": self = .bottom
        case "right": self = .bottomRight
        case let other: self.init(rawValue: other)
        }
    }

    public var isTop: Bool { self == .topLeft || self == .top || self == .topRight }
    /// -1 left, 0 middle, 1 right.
    public var column: Int {
        switch self {
        case .topLeft, .bottomLeft: -1
        case .top, .bottom: 0
        case .topRight, .bottomRight: 1
        }
    }
}

/// `fullscreen-toolbar`: the viewer's toolbar when a window goes full screen. `remember`: as `⌥⌘T` left it.
public enum FullScreenToolbar: String, Sendable {
    case remember, shown, hidden
}

/// Native tabs stay reachable in a stable header, or auto-hide together with the toolbar.
public enum FullScreenTabs: String, Sendable {
    case shown, auto
}

/// `open-in`: where a file that no open tab shows yet goes. `tab` (the default): a new tab in the front viewer window;
/// `window`: a new window; `replace`: the current tab shows it, as before tabs.
public enum OpenIn: String, Sendable {
    case tab, window, replace
}

/// `home-tab`: the Home source a new tab, a new window or a launch without a file shows (Home spec §2.1, Photos style
/// spec §3.1): Recent, Sessions, a folder (`folders`) or Stash. Not written back from the user's moves: every launch
/// opens on Recent unless the file says otherwise (the owner's wish of 2026-10-27).
public enum HomeTab: String, Sendable, Codable {
    case recent, sessions, folders, stash, everything
    case webImages = "web-images"
}

/// `keep-zoom-as`: what a free zoom (a pinch, a wheel, `=` / `-`) keeps when another photo comes or the window changes
/// size (`ViewTransform.carryingZoom`). `share` (the default): the share of the picture in view, so a turned photo of the
/// same pixel count keeps its scale and a resize keeps the framing; `scale`: the scale itself, 80 % stays 80 %, also
/// across a resize and in the folder's saved view; `screen`: the share of the view the picture covers (by area), so the
/// empty space does not change from photo to photo, a photo of another shape cut where needed (smart zoom spec §1). A
/// folder key: `K` cycles it for the folder.
public enum ZoomCarry: String, Codable, Sendable {
    case share, scale, screen
}

/// `step-pan`: where the view lands after a step when the new photo does not fit in the view (smart zoom spec §2), on
/// every step, whether the zoom is kept or not. `subject` (the default): on the photo's subject, until subjects are found
/// the top of a photo taller than the view's shape, else the centre; `keep`: the same place, in proportion; `center`:
/// the middle. A folder key.
public enum StepPan: String, Sendable {
    case subject, keep, center
}

/// `step-zoom`: what a step does to the zoom (owner, 2026-10-28). `keep` (the default): as `keep-zoom-position` and
/// `keep-zoom-as` say; `subject`: every next photo opens framed on its subject at `subject-size`, drawn to its centre by
/// `subject-pull`, whatever was done to the photo before (at Fit until its subjects are found). A folder key.
public enum StepZoom: String, Sendable {
    case keep, subject
}

/// `subject-analysis`: when the photos' subjects are looked for (smart zoom spec §5). `ahead` (the default): the photo
/// on screen and the next few in the step direction, in the background; `on-demand`: only the photo on screen, only
/// while something needs its subject; `off`: no pre-analysis. SmartZoom Off pauses all three policies;
/// enabled SmartZoom interprets `off` as on-demand for its current photo.
/// `zoom-anchor`: the point a gesture zoom keeps in place (smart zoom spec §3.1). `pointer` (the default): the spot
/// under the pointer; `center`: the view's centre; `subject`: the centre of the subject's frame on screen, the pointer
/// until the photo's subjects are in. A folder key.
public enum ZoomAnchor: String, Sendable {
    case pointer, center, subject
}

public enum SubjectAnalysis: String, Sendable {
    case ahead, onDemand = "on-demand", off
}

/// `home-sidebar-indent`: how Home's sidebar indents its folder tree. `compact` (the default): 14 pt for the first
/// three levels, 6 pt past them, with a guide line per level; `even`: 14 pt at every level, no guides.
public enum SidebarIndent: String, Sendable {
    case compact, even
}

/// `folder-cover`: how a folder's or a zip's card on Home shows what is inside (folder covers spec). `grid`: up to four
/// photos 2 × 2; `hero` (the default): a large one on top, up to three small under it; `stack`: three prints piled with a
/// slight turn; `single`: one photo fills the card. A card narrower than 110 pt always shows one photo. Recent's session
/// mosaics follow it too.
public enum FolderCoverLayout: String, Sendable, CaseIterable {
    case grid, hero, stack, single
}

/// `session-restore`: what a launch without a file opens (Home spec §2.6). `none` (the default): Home; `last`: Last
/// Session's windows and tabs.
public enum SessionRestore: String, Sendable {
    case none, last
}

/// `thumbs-ahead`: how far Home prepares thumbnails beyond the cards in view. `folder` (the default): the whole folder
/// and its subfolders' covers; `visible`: only the cards in view and their covers; `off`: what is on screen, no margin.
public enum ThumbsAhead: String, CaseIterable, Sendable {
    case folder, visible, off
}

/// `new-window-fullscreen`: how a new window opened from a full-screen one appears. `follow` (the default): in full
/// screen too, in a Space of its own; `no`: as an ordinary window.
public enum NewWindowFullScreen: String, Sendable {
    case follow, no
}

/// `cache-idle-keep`: what an idle tab's current photo keeps when `cache-idle-trim` lets go of the rest. `full` (the
/// default): the photo as it is, up to full resolution, so coming back needs no read or decode; `preview`: down to
/// its screen-size preview.
public enum CacheIdleKeep: String, Sendable {
    case full, preview
}

/// `folder-scroll-direction`: which way the held-button folder gesture goes. `natural`: fingers left go to the next
/// folder, as the three-finger swipe goes to the next photo, and on a mouse tilt right / side wheel right / ⇧+wheel
/// down does, as the vertical wheel's down (the default since 2026-10-28, the user's); `reversed` (the default from
/// M4a until then): both the other way, fingers right and tilt left / side wheel left / ⇧+wheel up go to the next folder.
public enum FolderScrollDirection: String, Sendable {
    case natural, reversed

    /// The factor that turns a scroll event's deltas into `FolderScrollGesture`'s convention (`dx < 0` is next).
    /// `natural`: precise deltas go by the fingers (`FingerDirection`), a notch by the device's own sign, where
    /// negative is wheel down / tilt right, "next" like the vertical wheel (the opposite of the fingers' sign);
    /// `reversed` turns both.
    public func factor(precise: Bool, invertedFromDevice: Bool) -> Double {
        let fingers = FingerDirection.sign(invertedFromDevice: invertedFromDevice)
        let natural = precise ? fingers : -fingers
        return self == .natural ? natural : -natural
    }
}

/// `app-icon`: the Dock icon while Loupe runs. A name or a path, so pictures can be added without a rebuild:
/// - a name is looked up as ~/.config/loupe/icons/<name>.icns, <name>.png or an Icon Composer <name>.icon (compiled
///   once with Xcode's actool) first (your own; it may also replace a bundled one), then among the icons in the app (Contents/Resources/AppIcons, from Resources/Icons/Alternates);
/// - a value with a `/` or starting with `~` is a path to any image file.
/// Names are case-insensitive; a name or file that is not there keeps the current icon and is reported once.
/// The PNG is shown as it is: give it the rounded square and its margins (an Icon Composer or ictool render).
public enum AppIcon {
    /// The bundle's own icon (Finder shows it too): a clear glass owl's head with a gold beak and a gold monocle,
    /// on plum.
    public static let bundle = "owl"
    /// The pictures in the app besides `owl`: the chrome woman's profile with pixels in her glasses (`profile`, the
    /// bundle icon until 2026-10-15), the hat with a feather under a loupe (`hat`), the white dress over the grate
    /// (oil, and the night scene), and glass and gold on plum: Aphrodite's head in a laurel wreath with a monocle
    /// (`aphrodite`).
    public static let alternates = ["profile", "hat", "grate", "night", "aphrodite"]

    /// Whether `value` names a file rather than an icon.
    public static func isPath(_ value: String) -> Bool { value.contains("/") || value.hasPrefix("~") }

    /// The value as stored: a path as written, a name lowercased; nil when it is neither (empty, or a name with
    /// characters other than letters, digits, `-`, `_` and `.`).
    static func normalized(_ value: String) -> String? {
        if isPath(value) { return value }
        let name = value.lowercased()
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        guard !name.isEmpty, name.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        return name
    }
}

/// What `Config.set` made of a `key=value` pair.
public enum SetResult: Equatable, Sendable {
    /// The value was taken.
    case ok
    /// A known key whose value is not valid; the config is unchanged.
    case badValue
    /// Not a loupe.conf key; the config is unchanged.
    case unknownKey
}

public enum TrackpadHapticPattern: String, Sendable {
    case automatic, generic, alignment
    case levelChange = "level-change"
}

/// Settings from ~/.config/loupe/loupe.conf: mpv-style `key=value`, `#` comments. A missing file or key
/// means the default; the file is only created when a setting is changed from the menu.
public struct Config: Equatable, Sendable {
    public static let defaultZoomStops: [ZoomStop] = [.fitWidth, .fitHeight, .percent(100)]

    /// `zoom-stops`: where pinch and right-button zoom halt (spec §8.4), in file order, which decides
    /// which of two near-equal stops wins. A list with no known stop at all means the defaults (a typo
    /// like `fit_width` should not silently turn every stop off).
    public var zoomStops: [ZoomStop] {
        get { Self.resolve(zoomStopTokens).stops }
        set { zoomStopTokens = newValue.map(Self.text(of:)) }
    }
    /// `zoom-stops` as written in the file, unknown tokens included, so a menu toggle adds or removes only
    /// its own token and leaves a typo or a token from a newer Loupe where it was.
    private var zoomStopTokens = defaultZoomStops.map(Config.text(of:))
    public var longImageReading = false
    public var longImageOverlap = 10.0
    public var subjectPanDetents = false
    public var zoomStopMode = ZoomStopMode.adaptive
    /// `zoom-stop-breakaway`: travel in scale doublings to leave an Adaptive stop.
    public var zoomStopBreakaway = ZoomStopGesture.defaultBreakaway
    /// `zoom-stop-haptics`: a trackpad tick when a gesture lands on a stop.
    public var zoomStopHaptics = true
    /// `zoom-animation`: milliseconds a zoom step (key, menu, double click, stop) glides, 0...1000 (`no`: 0, a jump;
    /// `yes`: the default).
    public var zoomAnimationMilliseconds = defaultZoomAnimationMilliseconds
    public static let defaultZoomAnimationMilliseconds = 150
    /// `zoom-rubber-band`: a pinch or right-button zoom past the limits stretches and springs back, instead of stopping.
    public var zoomRubberBand = true
    /// `keep-zoom-position`: a photo switch keeps the zoom mode and centre (folder key, `ZoomRules`).
    public var keepZoomPosition = true
    /// `keep-zoom-as`: what a kept free zoom keeps (`ZoomCarry`; folder key, `ZoomRules`).
    public var keepZoomAs = ZoomCarry.share
    /// `step-pan`: where the view lands after a step (`StepPan`; folder key, `ZoomRules`).
    public var stepPan = StepPan.subject
    /// `step-zoom`: what a step does to the zoom (`StepZoom`; folder key, `ZoomRules`).
    public var stepZoom = StepZoom.keep
    public var smartZoomMode = SmartZoomMode.off
    public var smartZoomGesture = false
    public var smartZoomOptions: [String: [String: String]] = [:]
    /// `subject-pull`: how hard (%, 0…100) framing while browsing draws the view to the subject's centre, against
    /// showing more of the other boxes found (`SubjectFraming.pan`).
    public var subjectPull = 50
    /// `subject-target`: where a subject is looked for, the first kind found wins (`SubjectFraming`).
    public var subjectTarget = SubjectKind.vision
    /// detector.conf (`DetectorSetup`), read with loupe.conf: not a key of its own.
    public var detectorSetup = DetectorSetup()
    /// `detector`: the custom detector is on (a tab's and a folder's key, `⌥C`; not in loupe.conf: detector.conf's
    /// `detector` is the default).
    public var detector = false
    /// `detector-mode`: the custom detector's mode (`⌥G` while it is on); empty: detector.conf's `mode`.
    public var detectorMode = ""
    /// `subject-analysis`: when subjects are looked for (`SubjectAnalysis`).
    public var subjectAnalysis = SubjectAnalysis.ahead
    /// `default-zoom-mode`: the mode a photo opens in when `keep-zoom-position` is off (folder key, `ZoomRules`).
    public var defaultZoomMode = ZoomMode.fit
    /// `fit-upscale`: Fit magnifies a photo smaller than the window (`no`: at most 100 %).
    public var fitUpscale = true
    /// `zoom-anchor`: where a gesture zoom is anchored (`ZoomAnchor`; folder key, `ZoomRules`).
    public var zoomAnchor = ZoomAnchor.pointer
    /// `zoom-anchor-center`: with `zoom-anchor=subject`, a gesture zooming in brings the subject to the view's centre,
    /// there at `subject-size`'s scale (`SubjectCentring`; owner, 2026-10-28).
    public var zoomAnchorCenter = true
    /// `subject-recheck`: with Show Subjects, a zoomed view that rests is looked at again on its own (`SubjectCrop`),
    /// as the subject may change with the crop; off by default (owner, 2026-10-28).
    public var subjectRecheck = false
    /// `subject-size`: how much of the view (%, 20…100) the subject's frame takes under Zoom to Subject.
    public var subjectSize = 60
    /// `rmb-zoom-speed`: multiplier on the right-button zoom's rate (0.25...5); 1 is the M1 rate of 200 pt per
    /// doubling, the default 1.5 needs a third less travel.
    public var rmbZoomSpeed = 1.5
    /// `rmb-zoom-inertia`: the zoom keeps going, slowing down, after the right button is released mid-motion.
    public var rmbZoomInertia = false
    public var trackballRingZoom = false
    public var trackballPanAuto = false
    public var trackballPanSpeed = 0.6
    /// Legacy files only. MouseService now handles roller steps.
    public var trackballRollerStep = 2
    public var trackballZoomSpeed = 3.6
    public var trackballVideoSpeed = 1.0

    /// `thumb-wheel-zoom`: the MX Master's thumb wheel with no button held zooms smoothly at the pointer, right = in
    /// (`ThumbZoom`); `no` leaves it to the system's horizontal scrolling.
    public var thumbWheelZoom = true
    /// `thumb-zoom-speed`: doublings of the scale per turn of the thumb wheel (0.25...8).
    public var thumbZoomSpeed = 2.4
    /// `thumb-zoom-stops`: a `zoom-stops` stop only ticks the mouse (`tick`) or briefly resists the turn (`halt`, default).
    public var thumbZoomStops = ThumbZoomStops.halt
    /// `thumb-zoom-invert`: the thumb wheel's zoom the other way, left = in.
    public var thumbZoomInvert = false
    /// `rubber-band`: panning past a photo's edge stretches it and springs back, instead of stopping dead.
    public var rubberBand = true
    /// `drag-inertia`: a left-button drag released mid-motion keeps gliding, slowing down.
    public var dragInertia = true
    /// `inertia-deceleration`: the glide's velocity multiplier per millisecond (0.99...0.999); closer to 1 glides
    /// further. 0.998 is UIScrollView's normal rate.
    public var inertiaDeceleration = 0.998
    /// `rmb-zoom-invert`: the right-button zoom runs the other way (drag down to zoom in).
    public var rmbZoomInvert = false
    /// `pan-indicators`: the position pills at the picture's edge (`PanIndicatorMode`).
    public var panIndicators = PanIndicatorMode.auto
    /// `pan-indicators-hide`: milliseconds the pills stay after the view stops moving (`auto`), 0...5000.
    public var panIndicatorsHideMilliseconds = 400
    /// `pan-indicators-fade`: milliseconds of the pills' fade, 0...2000.
    public var panIndicatorsFadeMilliseconds = 250
    /// `pan-indicators-on-switch`: a switch to another photo shows the pills like a pan (`auto`); `no` (the default):
    /// only panning and zooming the photo on screen do (M4b spec §5.2).
    public var panIndicatorsOnSwitch = false

    /// `photo-transition`: the effect on a deliberate change between photos.
    public var photoTransition = PhotoTransitionStyle.dissolve
    /// `photo-transition-duration`: milliseconds for the selected effect. Zero makes the change immediate.
    public var photoTransitionDurationMilliseconds = 600
    public var photoTransitionDebounce = 160
    public var photoTransitionResume = 240
    public var photoOpticalFlow = PhotoOpticalFlowOptions()
    public var photoFlowRawSmoothingPercent = 80
    public static let photoTransitionDurationRange = 0...1500

    public var cinematicMotion = Bundle.main.object(forInfoDictionaryKey: "LoupeZoomLab") as? Bool == true
    public var cinematicAttention = false
    public var cinematicCloseUps = false
    public var cinematicStyle = CinematicStyle.cinematic
    public var cinematicEnding = CinematicEnding.automatic
    public var cinematicMoveMilliseconds = 1400
    public var cinematicPauseMilliseconds = 300
    public var cinematicMaxZoom = 2.0
    public var cinematicFinalCrop = 0
    public var cinematicIntensity = 0.8
    public static let cinematicMoveRange = 0...6000
    public static let cinematicPauseRange = 0...3000
    public static let cinematicZoomRange = 1.0...4.0
    public static let cinematicIntensityRange = 0.0...1.0
    public var photoShowDwellSeconds = 3
    public static let photoShowDwellRange = 1...30

    /// `spread`: two pages side by side (folder key; spec 2026-10-23-spread).
    public var spread = false
    /// `spread-shift`: the first page stands alone, pairs start from the second (folder key).
    public var spreadShift = false
    /// `spread-direction`: `rtl` puts the first page of a pair on the right (folder key).
    public var spreadRightToLeft = false
    /// `spread-landscape`: `alone` shows a landscape page by itself, `pair` pairs it like any other (folder key).
    public var spreadLandscapeAlone = true
    public static let spreadWideRatioRange = 1.0...2.0
    /// `spread-wide-ratio`: with `spread-landscape = alone`, a page wider than this times its height stands alone,
    /// 1.0...2.0 (a number or `w:h`; folder key). The default is `SpreadPlan.landscapeAspect`'s, with its reasons.
    public var spreadWideRatio = SpreadPlan.landscapeAspect
    /// The pairing options the spread keys give.
    public var spreadOptions: SpreadOptions {
        SpreadOptions(shift: spreadShift, rightToLeft: spreadRightToLeft, landscapeAlone: spreadLandscapeAlone,
                      wideRatio: spreadWideRatio)
    }

    // The cache settings (spec §3.5). `CacheLimits(config:)` is what the cache reads.
    /// `cache-full`: neighbours kept at full resolution, 0...2.
    public var cacheFull = 1
    /// `cache-previews`: photos kept at least at preview resolution, 1...200.
    public var cachePreviews = 20
    /// `cache-far-previews`: `coarse` (true) or `full`.
    public var cacheFarPreviewsCoarse = true
    /// `cache-files`: neighbours kept as compressed bytes, 0...50.
    public var cacheFiles = 24
    /// `cache-memory`: ceiling over all planned levels and files, in bytes (over the files and ready decodes only when
    /// a discrete card has its own tier, `CacheLimits.graphicsMemory`); by default from the Mac
    /// (`HardwareAdvice.defaultCacheMemory`).
    public var cacheMemory = HardwareAdvice.defaultCacheMemory(.current)
    /// `keep-share`: the percentage of `cache-memory` kept for the windows not in front (their keep sets, spec
    /// window-cache-ownership §1), 0...80.
    public var keepShare = 50
    /// `cache-idle-trim`: minutes without use after which a tab's cache is trimmed, 0...1440 (0: never).
    public var cacheIdleTrimMinutes = 30
    /// `cache-idle-keep`: what an idle tab's current photo keeps when it is trimmed (`CacheIdleKeep`).
    public var cacheIdleKeep = CacheIdleKeep.full
    /// `show-blurry`.
    public var showBlurry = ShowBlurry.always
    /// `switch-preview`: what stands in for a photo navigated to that cannot be shown yet (`SwitchPreview`).
    public var switchPreview = SwitchPreview.thumb
    /// `jxl-threads-current`: libjxl worker threads for the current photo's decode, 1...16; by default one per
    /// performance core (`Machine`).
    public var jxlThreadsCurrent = Machine.jxlThreadsCurrent
    /// `jxl-threads-other`: libjxl worker threads for neighbours and thumbnails, 1...16; by default a quarter of the
    /// cores, 1 or 2 (`HardwareAdvice.defaultJXLThreadsOther`; 2 measured best, docs/bench/2026-10-20-jxl-tuning.md).
    /// Takes effect clamped to a quarter of the cores (`JXLOptions(config:)`); kept here as written.
    public var jxlThreadsOther = HardwareAdvice.defaultJXLThreadsOther(.current)
    /// `jxl-dc-preview`: first looks, coarse previews and thumbnails of JPEG XL from the 1:8 DC image.
    public var jxlDCPreview = true
    /// `wheel-step`: what a notched-wheel step waits for before the next notch may step (`StepGate`).
    public var wheelStep = StepWait.thumb
    /// `key-step`: the same for the keyboard's previous / next (a held key's repeats included).
    public var keyStep = StepWait.thumb
    /// `wheel-direction`: which way a wheel notch steps (`WheelDirection`).
    public var wheelDirection = WheelDirection.content
    /// `cursor-autohide`: milliseconds without mouse movement before the cursor hides over the picture
    /// (mpv's key and unit, 1...600000), or `no` (nil) to keep it visible.
    public var cursorAutohideMilliseconds: Int? = 1000

    // The thumbnail strip and thumbnail cache (M2.5 spec §7).
    /// `strip-window`: how the strip shows in a window; fullscreen always uses `over`.
    public var slots = FolderSlotSettings.defaults
    /// Repeatable `plugin=Name | HTTPS URL` declarations, in file order.
    public var plugins: [SlotPluginConfiguration] = []
    public var stripWindow = StripWindowMode.over
    public static let stripHeightRange = 40...240

    /// A requested strip height (a drag's raw value, say) as a whole number of points inside `stripHeightRange`.
    public static func clampedStripHeight(_ requested: Double) -> Int {
        guard requested.isFinite else { return stripHeightRange.lowerBound }
        return min(max(Int(requested.rounded()), stripHeightRange.lowerBound), stripHeightRange.upperBound)
    }

    /// `strip-height`: cell height in points, 40...240 (also set by dragging the strip's top edge).
    public var stripHeight = 105
    public static let stripCellMaxRange = 0.5625...1.5
    /// `strip-cell-max`: how wide (width : height) a strip cell may grow when the strip has room, 0.5625 (9:16, never
    /// wider than the narrow cell) ...1.5 (3:2); never wider than the cell's photo. A number or `w:h` in loupe.conf.
    public var stripCellMax = 1.5
    /// `strip-corner-radius`: rounding of the cells' corners in points, 0...16 (0: square).
    public var stripCornerRadius = 8.0
    /// `strip-scroll-direction`: a two-finger swipe over the strip scrubs this way (`FilmstripScroll`).
    public var stripScrollDirection = StripScrollDirection.natural
    /// `strip-hide-delay`: milliseconds before the idle strip hides, 0...10000 (0: as soon as the mouse leaves).
    public var stripHideDelayMilliseconds = 150
    /// `strip-fade-in`: milliseconds of the strip's show animation, 0...2000 (0: it appears at once).
    public var stripFadeInMilliseconds = 250
    /// `strip-fade-out`: milliseconds of the strip's hide animation, 0...2000 (0: it disappears at once).
    public var stripFadeOutMilliseconds = 150
    /// `strip-jump-preview`: show the stretched thumbnail at once on a jump or scrub (`no`: a normal
    /// transition, as `show-blurry` says).
    public var stripJumpPreview = true
    /// `strip-viewing-coverage`: show viewing coverage beside the thumbnails while the strip is open.
    public var stripViewingCoverage = true
    /// `strip-loading-indicator`: a spinner while only the thumbnail is on screen.
    public var stripLoadingIndicator = true
    /// `thumb-size`: pixels on the long side, 256...1024 (part of the thumbnail cache key).
    public var thumbSize = 512
    /// `thumb-cache-size`: limit of the on-disk thumbnail database, in bytes; 0 keeps thumbnails in memory only.
    public var thumbCacheBytes = 2 << 30
    /// `folder-poll`: milliseconds between re-reads of the open folder while the app is active when it has no kqueue
    /// source, 500...60000, or 0 for none (kqueue and activation still re-read it; M2.5 spec §4.5). With kqueue the
    /// poll is a safety net, ten times rarer; `FolderPollSchedule` also stretches it on a slow share.
    public var folderPollMilliseconds = 3000
    /// `folder-view-memory`: `folder` (`yes`): a photo that arrives fresh (Finder, a launch, a folder step) opens in the
    /// zoom mode last used in its folder, and at its position when it has the same size; `photo`: only the folder's
    /// last photo does; `no`: never applied (it is still recorded, so turning it back on restores again).
    public var folderViewMemory = FolderViewMemory.folder
    /// `folder-scroll-gesture`: a horizontal scroll while a mouse button is held (trackpad click + two-finger swipe,
    /// right button + tilt / side wheel) steps to the next or previous folder (`FolderScrollGesture`).
    public var folderScrollGesture = true
    /// `folder-scroll-direction`: which way the fingers go to the next folder (`FolderScrollDirection`).
    public var folderScrollDirection = FolderScrollDirection.natural
    public static let folderScrollThresholdRange = 10.0...400.0
    /// `folder-scroll-threshold`: horizontal travel in points, 10...400, that the held-button scroll needs before it
    /// steps (a notched wheel steps on its first horizontal notch regardless).
    public var folderScrollThreshold = 40.0
    /// `folder-scroll-repeat`: milliseconds, 100...2000, between folder steps while the button stays held (a further
    /// notch, a new swipe), or 0 for one step per press (Task 17d; Build 2.x behaved as 0).
    public var folderScrollRepeatMilliseconds = 350
    /// `archive-folders`: folder steps go into zip files next to folders (Stash spec §2.4).
    public var archiveFolders = true
    /// `folder-toast`: entering another folder (a step, an open from Finder or Stash) says its name in a toast; a
    /// Stash gallery says its title and place in the list.
    public var folderToast = true

    /// `mouse-long-press`: milliseconds a mouse button is held for its `-long` binding, 150...2000 (M4c spec §3.2).
    public var mouseLongPressMilliseconds = 400
    /// `mouse-move-step`: points of vertical mouse travel per step of a `+MOVE` binding, 4...200.
    public var mouseMoveStep = 20.0
    /// `mouse-haptics`: the mouse vibrates at all (`no`: never).
    public var mouseHaptics = true
    /// Trackpad feedback for panels, folder changes and boundaries.
    public var trackpadNavigationHaptics = true
    public var trackpadHapticPattern = TrackpadHapticPattern.automatic
    /// `mx-side-buttons`: how Loupe gets the MX Master's back / forward buttons (`SideButtonsMode`, M4c spec §12.1);
    /// applied at once by a reload.
    public var mxSideButtons = SideButtonsMode.watch
    /// `haptic-strong-strength`: 0…100, the strength of a `haptic-*` value that ends in `strong`.
    public var hapticStrongStrength = 80
    /// The `haptic-*` keys: a semantic pointing-device pattern, optionally strong, `nil` for `none`.
    /// `haptic-zoom-stop`: a right-button zoom or a `zoom-step` meets a zoom stop.
    public var hapticZoomStop: PointerHapticChoice? = PointerHapticChoice(pattern: .subtleCollision)
    /// `haptic-limit`: a right-button zoom or a `zoom-step` reaches its limit, an `add` reaches the end of its range.
    public var hapticLimit: PointerHapticChoice? = PointerHapticChoice(pattern: .sharpCollision)
    /// `haptic-step`: a step of `add`.
    public var hapticStep: PointerHapticChoice? = PointerHapticChoice(pattern: .whisperCollision)
    /// `haptic-long-armed`: a held button whose long press fires on release reaches the long-press deadline (M4c spec §11).
    public var hapticLongArmed: PointerHapticChoice? = PointerHapticChoice(pattern: .dampStateChange)
    /// `haptic-detent`: an `add` step lands on or crosses 25 / 50 / 75 % of the key's range (M4c spec §11).
    public var hapticDetent: PointerHapticChoice? = PointerHapticChoice(pattern: .dampCollision)
    /// `haptic-toggle`: a toggling action (`toggle-*`, `cycle-*`).
    public var hapticToggle: PointerHapticChoice? = PointerHapticChoice(pattern: .sharpStateChange)
    /// `haptic-end`: a previous / next step by the wheel, a key or a mouse button stopped at an end of the folder.
    public var hapticEnd: PointerHapticChoice? = PointerHapticChoice(pattern: .sharpCollision, strong: true)

    /// `config-warnings`: loupe.conf problems are shown in the window as well as on stderr (Task 17c; `no`: stderr only).
    public var configWarnings = true
    /// `toast-duration`: milliseconds a toast (the key's one-line answer) stays before it fades, 500...10000.
    public var toastDurationMilliseconds = 2000

    /// `info-panel-font-size`: the photo viewer's information panel text size in points.
    public var infoPanelFontSize = 12
    public static let infoPanelFontSizeRange = 8...40
    /// `stats-progress`: briefly show folder progress above the photo counter.
    public var statsProgress = true
    /// `stats-progress-opacity`: brightness of the progress bar, 0.02...0.6.
    public var statsProgressOpacity = 0.15
    /// `stats-bar-opacity`: darkness of the text backdrop, 0.3...1.
    public var statsBarOpacity = 0.7
    /// `stats-bar-rows`: 2, the facts over the names, or 1 (the default), everything in one row (the names, the file and
    /// the folder, in the middle).
    public var statsBarRows = 1
    /// `stats-folder-name`: show the open folder's name in the image status.
    public var statsFolderName = true
    /// `toast-position`: where the key's one-line answer sits, one of six places.
    public var toastPosition = ToastPosition.bottom
    /// `stats-bar-with-toolbar`: the stats bar stays while the toolbar is on screen (`no`, the default: it shows only
    /// without it).
    public var statsBarWithToolbar = false
    /// `fullscreen-toolbar`: the viewer's toolbar in full screen (`FullScreenToolbar`).
    public var fullScreenToolbar = FullScreenToolbar.remember
    /// `fullscreen-tabs`: keep the native header stable while tabs are shown, or hide it as one block.
    public var fullScreenTabs = FullScreenTabs.auto
    /// `stats-modified`: the photo's modification date in the stats bar.
    public var statsModified = true
    /// `stats-bar-autohide`: the stats bar fades out by itself after `stats-bar-hide-delay` and comes back with a photo.
    public var statsBarAutohide = false
    /// `stats-bar-hide-delay`: milliseconds the bar stays after a photo came, 500...30000.
    public var statsBarHideDelayMilliseconds = 3000
    /// `stats-icons`: a small symbol in front of each field of the stats bar.
    public var statsIcons = true
    /// `stats-monochrome`: the stats bar in white and grey, without the yellow of the parameters.
    public var statsMonochrome = false
    /// `icon-set`: the line icons, Lucide or SF Symbols (read at launch).
    public var iconSet = IconSet.sf

    /// `background`: the colour around the picture.
    public var background = BackgroundColor.default
    /// `launch-reveal`: the photo waits for the window to settle in full screen at launch (`LaunchReveal`).
    public var launchReveal = LaunchReveal.settled
    /// `open-in`: where a file that no open tab shows goes (`OpenIn`).
    public var openIn = OpenIn.tab
    /// `new-window-fullscreen`: a new window opened from a full-screen one goes to full screen too (`NewWindowFullScreen`).
    public var newWindowFullScreen = NewWindowFullScreen.follow
    /// `playback-autoplay`: start the enabled playback provider when media becomes active and visible.
    public var playbackAutoplay = false
    /// `home-tab`: the source Home opens on (`HomeTab`).
    public var homeTab = HomeTab.recent
    public var categoryLanguage = "en"
    /// `home-start`: Home's start page, where the toolbar's house and ⇧⌘H on Home go (`HomeTab`; `folders`: Places).
    public var homeStart = HomeTab.recent
    /// `home-sidebar`: Home's sidebar shown (⌃⌘S hides it and writes it back).
    public var homeSidebar = true
    /// `home-path-bar`: the path bar under a folder on Home, as Finder's (⌥⌘P writes it back).
    public var homePathBar = true
    /// `home-sidebar-width`: Home's sidebar width in points, 180...1600, shown at most a third of the window (never
    /// held under 400); dragging its edge writes it back.
    public var homeSidebarWidth = 296
    /// `home-sidebar-compact`: a folder holding one folder only shows with it on one row, `a › b › c`.
    public var homeSidebarCompact = true
    /// `home-sidebar-indent`: the sidebar tree's indent (`SidebarIndent`).
    public var homeSidebarIndent = SidebarIndent.compact
    /// `home-sidebar-folders-first`: the sidebar tree lists a folder's subfolders before its archives.
    public var homeSidebarFoldersFirst = true
    /// `home-sidebar-reroot`: the current folder this many levels under its place or deeper starts the sidebar tree
    /// again further down, under one row of the folders left out; 0 (the default) never, else 3...20.
    public var homeSidebarReroot = 0
    /// `browser-card-size`: the wanted photo slot width in the file browser (Home's Folders tab) in points, 60...960.
    public var browserCardSize = 177
    /// `grid-style`: each photo shown whole (the default), or cropped to fill its square tile.
    public var gridStyle = GridStyle.aspect
    /// `grid-names`: file names by the tile's size (`auto`, the default: under the photo with its facts from 160 pt,
    /// a band on hover on smaller tiles), off, on the photo, or under it.
    public var gridNames = GridNames.auto
    public var tabCaptions = true
    public var zenMode = false
    public var showsTabCaptions: Bool { tabCaptions && !zenMode }
    /// `folder-cover`: the layout of a folder's, a zip's or a session's card picture (`FolderCoverLayout`).
    public var folderCover = FolderCoverLayout.hero
    /// `folder-cards`: how Home's browser draws a folder's folders and archives (`CardStyle`: a poster with a band of
    /// facts, a compact card, a list row); the default for every folder, which keeps its own choice in its settings
    /// like its sort (`CardStyle.forFolder`; folder cards spec).
    public var folderCards = CardStyle.posters
    /// `grid-style-memory`: how Home's Square / Aspect toggle is remembered (`GridStyleMemory`): for the tab (the
    /// default; a new tab starts from `grid-style`), for the folder and the ones under it (its settings, like
    /// `folder-cards`), or everywhere (written to `grid-style`). `TabGridStyle` resolves it.
    public var gridStyleMemory = GridStyleMemory.tab
    /// `thumbs-ahead`: how far thumbnails are prepared beyond the cards in view (`ThumbsAhead`); the default is the
    /// whole folder. Background work pauses while photos are browsed.
    public var thumbsAhead = ThumbsAhead.folder
    /// `thumbs-depth`: how many levels of subfolders the "Prepare..." command goes into, 0...3 (0: the folder itself).
    public var thumbsDepth = 1
    /// `thumbs-pill-delay`: seconds of background work before the progress pill shows, 0...60 (capped like the
    /// other duration keys; it becomes a `Duration`, and `Duration.seconds` traps on a huge value).
    public var thumbsPillDelay = 1.0
    public static let thumbsPillDelayRange: ClosedRange<Double> = 0...60

    /// The pill delay as a `Duration`, clamped into `thumbsPillDelayRange` (a non-finite value gives the default 1 s),
    /// so the conversion never traps whatever the stored number.
    public static func pillDelay(seconds: Double) -> Duration {
        guard seconds.isFinite else { return .seconds(1) }
        let s = min(max(seconds, thumbsPillDelayRange.lowerBound), thumbsPillDelayRange.upperBound)
        return .milliseconds(Int((s * 1000).rounded()))
    }
    /// `recent-count`: how many recent folders Home shows, 0...200 (0: no Recent section).
    public var recentCount = 24
    /// `session-restore`: Home or Last Session at a launch without a file (`SessionRestore`).
    public var sessionRestore = SessionRestore.none

    /// `transparency`: what shows through a photo's transparent pixels (`TransparencySettings`, M3b spec §3).
    public var transparency = TransparencyMode.checker
    public static let checkerSizeRange = 2...64
    /// `checker-size`: the checkerboard's cell side in points, 2...64, the same on screen at every zoom.
    public var checkerSize = 8
    /// `checker-colors`: the checkerboard's cells.
    public var checkerColors = CheckerColors.light

    /// `upscale` / `downscale`: the resampling filter when the picture is magnified / reduced on screen (`metalfx` and
    /// `ewa-lanczos` only magnify, so they are `upscale` / `upscale-high` values and a warning as `downscale`). The
    /// magnifying defaults are MetalFX (the user's); a GPU without its spatial scaler draws those frames with
    /// Lanczos-3 (`MetalContext.metalFXFallback`). `ResampleSettings()` keeps its own Lanczos-3 / Mitchell / 300.
    public var upscale = UpscaleFilter.metalfx
    /// `upscale-high` / `upscale-high-from`: the filter from that magnification (percent) up; 0 is off.
    public var upscaleHigh = UpscaleFilter.metalfx
    public var upscaleHighPercent = 200
    public var downscale = ResampleSettings().downscale

    /// `lanczos-antiring`: clamp Lanczos upscaling to the range of its neighbourhood (less ringing, a bit softer).
    public var lanczosAntiring = false

    public var deband = DebandMode.off
    public var debandStrength = 0.5
    public var debandThreshold = 9.0
    public var debandRadius = 24.0
    public var debandIterations = 1
    public var debandTextureProtection = 1.0
    public var grain = GrainStyle.off
    public var grainAmount = 0.65
    public var grainSize = 1.0
    public var grainStage = GrainStage.before

    /// `pixel-art`: zoom in percent from which the picture is drawn nearest-neighbour; 0 is off.
    public var pixelArtPercent = 800

    /// `pyramid-filter`: how the pyramid levels are built; photos uploaded after a change get it. Lanczos-3 by spec §4's
    /// rule: +7 ms of GPU per 147 MP upload, +1.2 to +7 dB at Fit through level >= 1 (docs/bench/2026-10-15-m3a-pyramid.md).
    public var pyramidFilter = PyramidFilter.lanczos3

    /// `exif-orientation`: photos are shown turned and mirrored by their EXIF orientation (`no`: as stored, for every
    /// photo; applies on config reload without reopening the photo).
    public var exifOrientation = true

    // Automatic colour and vibrance (M3c spec §2.4); `ColorSettings(config:)` is what the picture reads.
    /// `auto-color`: each photo is corrected by Apple's automatic adjustments, by how much it needs them.
    public var autoColor = false
    /// `auto-color-method`: `apple` (the chain as it is) or `apple-luma` (curve and shadows on luminance only).
    public var autoColorMethod = AutoColorMethod.apple
    /// `auto-color-strength`: 0...1, the share of the correction mixed into the picture (in linear light).
    public var autoColorStrength = 0.8
    /// `auto-color-filters`: which parts of Apple's chain are applied, at least one; written `curve,shadows,vibrance`.
    public var autoColorFilters = Set(AutoColorFilter.allCases)
    /// `auto-color-vibrance-gain`: 0...4, multiplies the vibrance Apple chose (the result is capped at 1).
    public var autoColorVibranceGain = 1.5
    /// `auto-color-threshold`: 0...255, mean difference below which a photo is left alone; 0 corrects every photo.
    public var autoColorThreshold = 6.0
    /// `auto-color-full`: 0...255, the difference from which a photo gets the whole strength (a line from the threshold;
    /// at or below the threshold every photo that needs it gets the whole strength).
    public var autoColorFull = 12.0
    /// `auto-color-fade`: milliseconds of the transition when a photo's correction appears, 0...2000 (0: at once).
    public var autoColorFadeMilliseconds = 150
    /// `vibrance`: `CIVibrance` on every photo, whatever auto colour does.
    public var vibrance = false
    /// `vibrance-amount`: `CIVibrance.inputAmount`, 0...1.
    public var vibranceAmount = 0.65

    /// `appearance`: light, dark or the system's windows and Home (`AppAppearance`).
    public var appearance = AppAppearance.system
    /// `app-icon`: which icon the Dock shows (see `AppIcon`).
    public var appIcon = AppIcon.bundle
    /// `stash-url`: the Stash server whose WebUI Loupe shows (Stash spec §2.1); nil (empty) = no Stash at all.
    public var stashURL: URL?
    /// `stash-api-key`: Stash's API key when it has a login (empty: none).
    public var stashAPIKey = ""
    /// `stash-path-map`: extra rules `stashPrefix=localPrefix;…` tried before the mounted shares (`StashPathRule.parse`).
    public var stashPathMap = ""
    /// `stash-title`: a gallery with no title of its own is named after its file (`file`), or that name without the
    /// archive extension and with spaces for underscores (`tidy`, default).
    public var stashTitleTidy = true

    public init() {}

    /// ~/.config/loupe; `LOUPE_CONFIG_DIR` (debug, for scripted runs) points elsewhere.
    public static var directory: URL {
        if let dir = ProcessInfo.processInfo.environment["LOUPE_CONFIG_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/loupe", isDirectory: true)
    }

    public static var fileURL: URL { directory.appendingPathComponent("loupe.conf") }

    public static func smartZoomOptionsText(_ profiles: [String: [String: String]]) -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(profiles)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    /// Every key loupe.conf understands, in file order.
    public static let keys = ["zoom-stops", "zoom-stop-mode", "zoom-stop-breakaway", "zoom-stop-haptics",
                              "zoom-animation", "zoom-rubber-band", "keep-zoom-position", "keep-zoom-as", "step-pan", "step-zoom", "subject-target", "subject-size", "subject-pull", "subject-recheck", "subject-analysis", "default-zoom-mode", "fit-upscale",
                              "long-image-reading", "long-image-overlap", "subject-pan-detents",
                              "smart-zoom", "smart-zoom-gesture", "smart-zoom-options", "zoom-anchor", "zoom-anchor-center",
                              "rmb-zoom-speed", "rmb-zoom-inertia",
                              "rubber-band", "drag-inertia", "inertia-deceleration", "rmb-zoom-invert",
                              "pan-indicators", "pan-indicators-hide", "pan-indicators-fade",
                              "pan-indicators-on-switch", "photo-transition", "photo-transition-duration",
                              "photo-transition-debounce", "photo-transition-resume",
                              "photo-flow-analysis", "photo-flow-warp", "photo-flow-smoothing", "photo-flow-raw-smoothing",
                              "photo-flow-adaptive", "photo-flow-subpixel", "photo-flow-occlusion",
                              "cinematic-motion", "cinematic-style", "cinematic-ending", "cinematic-close-ups", "cinematic-attention", "cinematic-move-duration", "cinematic-pause-duration",
                              "cinematic-max-zoom", "cinematic-final-crop", "cinematic-intensity", "photo-slideshow-dwell",
                              "spread", "spread-shift", "spread-direction", "spread-landscape", "spread-wide-ratio",
                              "trackball-pan-auto", "trackball-ring-zoom", "trackball-pan-speed", "trackball-zoom-speed", "trackball-video-speed",
                              "thumb-wheel-zoom", "thumb-zoom-speed", "thumb-zoom-stops", "thumb-zoom-invert",
                              "cache-full", "cache-previews", "cache-far-previews", "cache-files", "cache-memory", "keep-share", "cache-idle-trim", "cache-idle-keep",
                              "jxl-threads-current", "jxl-threads-other", "jxl-dc-preview",
                              "show-blurry", "switch-preview",
                              "wheel-step", "key-step", "wheel-direction", "cursor-autohide", "playback-autoplay", "launch-reveal", "open-in",
                              "new-window-fullscreen", "background",
                              "transparency", "checker-size", "checker-colors",
                              "upscale", "upscale-high", "upscale-high-from", "downscale", "lanczos-antiring", "pixel-art",
                              "pyramid-filter", "exif-orientation",
                              "deband", "deband-strength", "deband-threshold", "deband-radius", "deband-iterations", "deband-texture-protection",
                              "grain", "grain-stage", "grain-amount", "grain-size",
                              "auto-color", "auto-color-method", "auto-color-strength", "auto-color-filters",
                              "auto-color-vibrance-gain", "auto-color-threshold", "auto-color-full", "auto-color-fade",
                              "vibrance", "vibrance-amount",
                              "strip-window", "strip-height", "strip-cell-max", "strip-corner-radius", "strip-scroll-direction",
                              "strip-hide-delay", "strip-fade-in", "strip-fade-out",
                              "strip-jump-preview", "strip-viewing-coverage", "strip-loading-indicator",
                              "thumb-size", "thumb-cache-size", "folder-poll", "folder-view-memory",
                              "folder-scroll-gesture", "folder-scroll-direction", "folder-scroll-threshold", "folder-scroll-repeat",
                              "archive-folders", "folder-toast",
                              "trackpad-navigation-haptics", "trackpad-haptic-pattern",
                              "mouse-long-press", "mouse-move-step", "mouse-haptics",
                              "mx-side-buttons", "haptic-strong-strength",
                              "haptic-zoom-stop", "haptic-limit", "haptic-step", "haptic-toggle", "haptic-end",
                              "haptic-long-armed", "haptic-detent",
                              "slot-left", "slot-right", "slot-bottom",
                              "stash-url", "stash-api-key", "stash-path-map", "stash-title",
                              "appearance", "home-tab", "home-start", "category-language", "home-sidebar", "home-path-bar", "home-sidebar-width", "home-sidebar-compact", "home-sidebar-indent", "home-sidebar-folders-first", "home-sidebar-reroot", "browser-card-size", "grid-style", "grid-names", "tab-captions", "zen-mode", "folder-cover", "folder-cards", "grid-style-memory", "thumbs-ahead", "thumbs-depth", "thumbs-pill-delay", "recent-count", "session-restore",
                              "info-panel-font-size", "config-warnings", "toast-duration",
                              "stats-progress", "stats-progress-opacity", "stats-bar-opacity", "stats-bar-rows", "stats-folder-name", "toast-position", "stats-bar-with-toolbar", "stats-icons", "stats-monochrome", "icon-set",
                              "fullscreen-toolbar", "fullscreen-tabs", "stats-modified", "stats-bar-autohide", "stats-bar-hide-delay",
                              "app-icon"]

    /// The scaling filters a folder may set for itself. `pixel-art` and `pyramid-filter` stay global.
    public static let scalingFolderKeys = ["downscale", "upscale", "upscale-high", "lanczos-antiring"] + EffectFolderKeys.keys(.deband)
    /// The colour and grain keys a folder may set for itself; colour-conversion filters, gain, ramp and fade stay global.
    public static let colorFolderKeys = ["auto-color", "auto-color-method", "auto-color-strength", "vibrance",
                                         "vibrance-amount"] + EffectFolderKeys.keys(.grain)
    /// The zoom keys a folder may set for itself (M4b spec §4.1); `fit-upscale` stays global.
    public static let zoomFolderKeys = ["smart-zoom", "smart-zoom-options", "keep-zoom-position", "keep-zoom-as", "step-pan", "step-zoom", "default-zoom-mode", "zoom-anchor",
                                        "subject-target", "zoom-stop-mode"]
    /// The custom detector's keys, a tab's and a folder's (`⌥C`, `⌥G`), not loupe.conf's: detector.conf holds the rest.
    public static let detectorFolderKeys = ["detector", "detector-mode"]
    /// The two-page keys a folder sets for itself.
    public static let spreadFolderKeys = ["spread", "spread-shift", "spread-direction", "spread-landscape",
                                          "spread-wide-ratio"]
    public static let transitionFolderKeys = keys.filter { $0.hasPrefix("photo-transition") || $0.hasPrefix("photo-flow-") }
    /// The keys a folder may set for itself.
    public static let folderKeys = scalingFolderKeys + colorFolderKeys + zoomFolderKeys + spreadFolderKeys + detectorFolderKeys + transitionFolderKeys
    /// Home's own keys in a folder's settings: its sort (`BrowserSort.settingKey`), how its folders are drawn
    /// (`CardStyle.settingKey`) and Square / Aspect under `grid-style-memory=folder` (`GridStyle.settingKey`). Home
    /// reads them itself; a folder's config neither takes nor refuses them.
    public static let homeFolderKeys = ["browser-sort", "folder-cards", "grid-style"]

    /// This config with a folder's saved `key: text` values on top (only `folderKeys`). `rejected` lists
    /// `key=value` for every entry that is no folder key or whose value `set` refuses, sorted by key; those
    /// entries are skipped. Home's keys (`homeFolderKeys`) are skipped without a word: they are Home's to read.
    public func applying(_ values: [String: String]) -> (config: Config, rejected: [String]) {
        var config = self
        var rejected: [String] = []
        for key in values.keys.sorted() where !Self.homeFolderKeys.contains(key) {
            if key == "metalfx-antiring" || key == "metalfx-antiring-strength" { continue }
            let value = values[key]!
            if !Self.folderKeys.contains(key) || config.set(key, value) != .ok { rejected.append("\(key)=\(value)") }
        }
        return (config, rejected)
    }

    public func hasZoomStop(_ stop: ZoomStop) -> Bool { zoomStops.contains(stop) }

    /// Menu checkbox: removes every token for `stop`, or appends one. Other tokens (hand-added
    /// percentages, unknown ones) stay where they are. From the defaults fallback, the defaults are
    /// written out first, so the toggle changes what is in effect.
    public mutating func toggleZoomStop(_ stop: ZoomStop) {
        var tokens = zoomStopTokens
        if Self.resolve(tokens).isFallback { tokens += Self.defaultZoomStops.map(Self.text(of:)) }
        if tokens.contains(where: { Self.zoomStop($0) == stop }) {
            tokens.removeAll { Self.zoomStop($0) == stop }
        } else {
            tokens.append(Self.text(of: stop))
        }
        zoomStopTokens = tokens
    }

    /// The value of `key` as it is written in the file.
    public func text(forKey key: String) -> String? {
        switch key {
        case "zoom-stops": return zoomStopTokens.isEmpty ? "none" : zoomStopTokens.joined(separator: ",")
        case "zoom-stop-mode": return zoomStopMode.rawValue
        case "zoom-stop-breakaway": return formatNumber(zoomStopBreakaway)
        case "zoom-stop-haptics": return zoomStopHaptics ? "yes" : "no"
        case "zoom-animation": return String(zoomAnimationMilliseconds)
        case "zoom-rubber-band": return zoomRubberBand ? "yes" : "no"
        case "keep-zoom-position": return keepZoomPosition ? "yes" : "no"
        case "long-image-reading": return longImageReading ? "yes" : "no"
        case "long-image-overlap": return formatNumber(longImageOverlap)
        case "subject-pan-detents": return subjectPanDetents ? "yes" : "no"
        case "keep-zoom-as": return keepZoomAs.rawValue
        case "step-pan": return stepPan.rawValue
        case "smart-zoom": return smartZoomMode.rawValue
        case "smart-zoom-gesture": return smartZoomGesture ? "yes" : "no"
        case "smart-zoom-options": return Self.smartZoomOptionsText(smartZoomOptions)
        case "step-zoom": return stepZoom.rawValue
        case "subject-pull": return String(subjectPull)
        case "subject-target": return subjectTarget.map(\.rawValue).joined(separator: ",")
        case "subject-analysis": return subjectAnalysis.rawValue
        case "detector": return detector ? "yes" : "no"
        case "detector-mode": return detectorMode
        case "default-zoom-mode": return ZoomRules.text(of: defaultZoomMode)
        case "fit-upscale": return fitUpscale ? "yes" : "no"
        case "zoom-anchor": return zoomAnchor.rawValue
        case "zoom-anchor-center": return zoomAnchorCenter ? "yes" : "no"
        case "subject-recheck": return subjectRecheck ? "yes" : "no"
        case "subject-size": return String(subjectSize)
        case "pan-indicators": return panIndicators.rawValue
        case "pan-indicators-hide": return String(panIndicatorsHideMilliseconds)
        case "pan-indicators-fade": return String(panIndicatorsFadeMilliseconds)
        case "pan-indicators-on-switch": return panIndicatorsOnSwitch ? "yes" : "no"
        case "photo-transition": return photoTransition.rawValue
        case "photo-transition-debounce": return String(photoTransitionDebounce)
        case "photo-transition-resume": return String(photoTransitionResume)
        case "photo-transition-duration": return String(photoTransitionDurationMilliseconds)
        case "photo-flow-analysis": return String(photoOpticalFlow.analysisWidth)
        case "photo-flow-warp": return String(photoOpticalFlow.warpPercent)
        case "photo-flow-smoothing": return String(photoOpticalFlow.smoothingPercent)
        case "photo-flow-raw-smoothing": return String(photoFlowRawSmoothingPercent)
        case "photo-flow-adaptive": return photoOpticalFlow.adaptiveSmoothing ? "yes" : "no"
        case "photo-flow-subpixel": return photoOpticalFlow.subpixel ? "yes" : "no"
        case "photo-flow-occlusion": return photoOpticalFlow.occlusion ? "yes" : "no"
        case "cinematic-motion": return cinematicMotion ? "yes" : "no"
        case "cinematic-attention": return cinematicAttention ? "yes" : "no"
        case "cinematic-close-ups": return cinematicCloseUps ? "yes" : "no"
        case "cinematic-style": return cinematicStyle.rawValue
        case "cinematic-ending": return cinematicEnding.rawValue
        case "cinematic-move-duration": return String(cinematicMoveMilliseconds)
        case "cinematic-pause-duration": return String(cinematicPauseMilliseconds)
        case "cinematic-max-zoom": return formatNumber(cinematicMaxZoom)
        case "cinematic-final-crop": return String(cinematicFinalCrop)
        case "cinematic-intensity": return formatNumber(cinematicIntensity)
        case "photo-slideshow-dwell": return String(photoShowDwellSeconds)
        case "spread": return spread ? "yes" : "no"
        case "spread-shift": return spreadShift ? "yes" : "no"
        case "spread-direction": return spreadRightToLeft ? "rtl" : "ltr"
        case "spread-landscape": return spreadLandscapeAlone ? "alone" : "pair"
        case "spread-wide-ratio": return formatNumber(spreadWideRatio)
        case "toast-duration": return String(toastDurationMilliseconds)
        case "mouse-long-press": return String(mouseLongPressMilliseconds)
        case "mouse-move-step": return formatNumber(mouseMoveStep)
        case "trackpad-haptic-pattern": return trackpadHapticPattern.rawValue
        case "trackpad-navigation-haptics": return trackpadNavigationHaptics ? "yes" : "no"
        case "mouse-haptics": return mouseHaptics ? "yes" : "no"
        case "haptic-zoom-stop": return PointerHapticChoice.text(hapticZoomStop)
        case "haptic-limit": return PointerHapticChoice.text(hapticLimit)
        case "haptic-step": return PointerHapticChoice.text(hapticStep)
        case "haptic-toggle": return PointerHapticChoice.text(hapticToggle)
        case "haptic-end": return PointerHapticChoice.text(hapticEnd)
        case "haptic-long-armed": return PointerHapticChoice.text(hapticLongArmed)
        case "haptic-detent": return PointerHapticChoice.text(hapticDetent)
        case "mx-side-buttons": return mxSideButtons.rawValue
        case "haptic-strong-strength": return String(hapticStrongStrength)
        case "rmb-zoom-speed": return formatNumber(rmbZoomSpeed)
        case "rmb-zoom-inertia": return rmbZoomInertia ? "yes" : "no"
        case "trackball-pan-speed": return formatNumber(trackballPanSpeed)
        case "trackball-roller-step": return String(trackballRollerStep)
        case "trackball-video-speed": return formatNumber(trackballVideoSpeed)
        case "trackball-zoom-speed": return formatNumber(trackballZoomSpeed)
        case "trackball-ring-zoom": return trackballRingZoom ? "yes" : "no"
        case "trackball-pan-auto": return trackballPanAuto ? "yes" : "no"
        case "thumb-wheel-zoom": return thumbWheelZoom ? "yes" : "no"
        case "thumb-zoom-speed": return formatNumber(thumbZoomSpeed)
        case "thumb-zoom-stops": return thumbZoomStops.rawValue
        case "thumb-zoom-invert": return thumbZoomInvert ? "yes" : "no"
        case "rubber-band": return rubberBand ? "yes" : "no"
        case "drag-inertia": return dragInertia ? "yes" : "no"
        case "inertia-deceleration": return formatNumber(inertiaDeceleration)
        case "rmb-zoom-invert": return rmbZoomInvert ? "yes" : "no"
        case "cache-full": return String(cacheFull)
        case "cache-previews": return String(cachePreviews)
        case "cache-far-previews": return cacheFarPreviewsCoarse ? "coarse" : "full"
        case "cache-files": return String(cacheFiles)
        case "cache-memory": return Self.memoryText(cacheMemory)
        case "keep-share": return String(keepShare)
        case "cache-idle-trim": return String(cacheIdleTrimMinutes)
        case "cache-idle-keep": return cacheIdleKeep.rawValue
        case "show-blurry": return showBlurry.rawValue
        case "switch-preview": return switchPreview.rawValue
        case "jxl-threads-current": return String(jxlThreadsCurrent)
        case "jxl-threads-other": return String(jxlThreadsOther)
        case "jxl-dc-preview": return jxlDCPreview ? "yes" : "no"
        case "wheel-step": return wheelStep.rawValue
        case "wheel-direction": return wheelDirection.rawValue
        case "key-step": return keyStep.rawValue
        case "cursor-autohide": return cursorAutohideMilliseconds.map(String.init) ?? "no"
        case "slot-left", "slot-right", "slot-bottom":
            return SlotEdge.allCases.first { $0.key == key }.flatMap { slots[$0] }.map(FolderSlotSettings.text)
        case "strip-window": return stripWindow.rawValue
        case "strip-height": return String(stripHeight)
        case "strip-cell-max": return formatNumber(stripCellMax)
        case "strip-corner-radius": return formatNumber(stripCornerRadius)
        case "strip-scroll-direction": return stripScrollDirection.rawValue
        case "strip-hide-delay": return String(stripHideDelayMilliseconds)
        case "strip-fade-in": return String(stripFadeInMilliseconds)
        case "strip-fade-out": return String(stripFadeOutMilliseconds)
        case "strip-jump-preview": return stripJumpPreview ? "yes" : "no"
        case "strip-viewing-coverage": return stripViewingCoverage ? "yes" : "no"
        case "strip-loading-indicator": return stripLoadingIndicator ? "yes" : "no"
        case "thumb-size": return String(thumbSize)
        case "thumb-cache-size": return Self.memoryText(thumbCacheBytes)
        case "folder-poll": return String(folderPollMilliseconds)
        case "folder-view-memory": return folderViewMemory.text
        case "folder-scroll-gesture": return folderScrollGesture ? "yes" : "no"
        case "folder-scroll-direction": return folderScrollDirection.rawValue
        case "folder-scroll-threshold": return formatNumber(folderScrollThreshold)
        case "folder-scroll-repeat": return String(folderScrollRepeatMilliseconds)
        case "archive-folders": return archiveFolders ? "yes" : "no"
        case "folder-toast": return folderToast ? "yes" : "no"
        case "config-warnings": return configWarnings ? "yes" : "no"
        case "info-panel-font-size": return String(infoPanelFontSize)
        case "stats-progress": return statsProgress ? "yes" : "no"
        case "stats-progress-opacity": return formatNumber(statsProgressOpacity)
        case "stats-bar-opacity": return formatNumber(statsBarOpacity)
        case "stats-bar-rows": return String(statsBarRows)
        case "stats-folder-name": return statsFolderName ? "yes" : "no"
        case "toast-position": return toastPosition.rawValue
        case "stats-bar-with-toolbar": return statsBarWithToolbar ? "yes" : "no"
        case "fullscreen-toolbar": return fullScreenToolbar.rawValue
        case "fullscreen-tabs": return fullScreenTabs.rawValue
        case "stats-modified": return statsModified ? "yes" : "no"
        case "stats-bar-autohide": return statsBarAutohide ? "yes" : "no"
        case "stats-bar-hide-delay": return String(statsBarHideDelayMilliseconds)
        case "stats-icons": return statsIcons ? "yes" : "no"
        case "stats-monochrome": return statsMonochrome ? "yes" : "no"
        case "icon-set": return iconSet.rawValue
        case "background": return background.text
        case "launch-reveal": return launchReveal.rawValue
        case "open-in": return openIn.rawValue
        case "new-window-fullscreen": return newWindowFullScreen.rawValue
        case "playback-autoplay": return playbackAutoplay ? "yes" : "no"
        case "category-language": return categoryLanguage
        case "home-tab": return homeTab.rawValue
        case "home-start": return homeStart.rawValue
        case "home-sidebar": return homeSidebar ? "yes" : "no"
        case "home-path-bar": return homePathBar ? "yes" : "no"
        case "home-sidebar-width": return String(homeSidebarWidth)
        case "home-sidebar-compact": return homeSidebarCompact ? "yes" : "no"
        case "home-sidebar-indent": return homeSidebarIndent.rawValue
        case "home-sidebar-folders-first": return homeSidebarFoldersFirst ? "yes" : "no"
        case "home-sidebar-reroot": return String(homeSidebarReroot)
        case "browser-card-size": return String(browserCardSize)
        case "grid-style": return gridStyle.rawValue
        case "grid-names": return gridNames.rawValue
        case "tab-captions": return String(tabCaptions)
        case "zen-mode": return String(zenMode)
        case "folder-cover": return folderCover.rawValue
        case "folder-cards": return folderCards.rawValue
        case "grid-style-memory": return gridStyleMemory.rawValue
        case "thumbs-ahead": return thumbsAhead.rawValue
        case "thumbs-depth": return String(thumbsDepth)
        case "thumbs-pill-delay": return formatNumber(thumbsPillDelay)
        case "recent-count": return String(recentCount)
        case "session-restore": return sessionRestore.rawValue
        case "transparency": return transparency.rawValue
        case "checker-size": return String(checkerSize)
        case "checker-colors": return checkerColors.text
        case "upscale": return upscale.text
        case "upscale-high": return upscaleHigh.text
        case "upscale-high-from": return String(upscaleHighPercent)
        case "downscale": return downscale.text
        case "lanczos-antiring": return lanczosAntiring ? "yes" : "no"
        case "deband": return deband.rawValue
        case "deband-strength": return formatNumber(debandStrength)
        case "deband-threshold": return formatNumber(debandThreshold)
        case "deband-radius": return formatNumber(debandRadius)
        case "deband-iterations": return String(debandIterations)
        case "deband-texture-protection": return formatNumber(debandTextureProtection)
        case "grain": return grain.rawValue
        case "grain-amount": return formatNumber(grainAmount)
        case "grain-stage": return grainStage.rawValue
        case "grain-size": return formatNumber(grainSize)
        case "pixel-art": return String(pixelArtPercent)
        case "pyramid-filter": return pyramidFilter.rawValue
        case "exif-orientation": return exifOrientation ? "yes" : "no"
        case "auto-color": return autoColor ? "yes" : "no"
        case "auto-color-method": return autoColorMethod.rawValue
        case "auto-color-strength": return formatNumber(autoColorStrength)
        case "auto-color-filters":
            return AutoColorFilter.allCases.filter(autoColorFilters.contains).map(\.rawValue).joined(separator: ",")
        case "auto-color-vibrance-gain": return formatNumber(autoColorVibranceGain)
        case "auto-color-threshold": return formatNumber(autoColorThreshold)
        case "auto-color-full": return formatNumber(autoColorFull)
        case "auto-color-fade": return String(autoColorFadeMilliseconds)
        case "vibrance": return vibrance ? "yes" : "no"
        case "vibrance-amount": return formatNumber(vibranceAmount)
        case "appearance": return appearance.rawValue
        case "app-icon": return appIcon
        case "stash-url": return stashURL?.absoluteString ?? ""
        case "stash-api-key": return stashAPIKey
        case "stash-path-map": return stashPathMap
        case "stash-title": return stashTitleTidy ? "tidy" : "file"
        default: return nil
        }
    }

    /// Writes only `keys` into the file at `url`, keeping everything else in it, and creates the
    /// directory if needed.
    public func write(keys: [String], to url: URL = Config.fileURL) throws {
        // Only a missing file starts empty; any other read failure must not clobber the file.
        let existing = FileManager.default.fileExists(atPath: url.path)
            ? try String(contentsOf: url, encoding: .utf8) : ""
        let values = keys.compactMap { key in text(forKey: key).map { (key: key, value: $0) } }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ConfigText.setting(values, in: existing).write(to: url, atomically: true, encoding: .utf8)
    }

    /// Defaults when the file is missing (not an error); a file that exists but cannot be read is reported.
    public static func load(from url: URL = Config.fileURL, defaults: Config = Config()) -> (Config, [String]) {
        guard FileManager.default.fileExists(atPath: url.path) else { return (defaults, []) }
        do {
            return parse(try String(contentsOf: url, encoding: .utf8), defaults: defaults)
        } catch {
            return (defaults, ["\(url.path): \(error.localizedDescription)"])
        }
    }

    /// Applies one `key=value` setting, as the file or a folder's saved text gives it; the same checks as a line in
    /// loupe.conf. A refused value or an unknown key leaves the config as it was. `zoom-stops` always takes: `parse`
    /// reports its unknown tokens itself.
    public mutating func set(_ key: String, _ value: String) -> SetResult {
        switch key {
        case "zoom-stops":
            zoomStopTokens = Self.zoomStopTokens(value)
        case "zoom-stop-mode":
            if let v = ZoomStopMode(rawValue: value.lowercased()) { zoomStopMode = v } else { return .badValue }
        case "zoom-stop-breakaway":
            guard let v = Double(value), (0.005...0.5).contains(v) else { return .badValue }
            zoomStopBreakaway = v
        case "zoom-stop-haptics":
            if let v = Self.bool(value) { zoomStopHaptics = v } else { return .badValue }
        case "zoom-animation":
            if let v = Int(value) {
                guard (0...1000).contains(v) else { return .badValue }
                zoomAnimationMilliseconds = v
            } else if let on = Self.bool(value) {
                zoomAnimationMilliseconds = on ? Self.defaultZoomAnimationMilliseconds : 0
            } else { return .badValue }
        case "zoom-rubber-band":
            if let v = Self.bool(value) { zoomRubberBand = v } else { return .badValue }
        case "long-image-reading":
            if let v = Self.bool(value) { longImageReading = v } else { return .badValue }
        case "long-image-overlap":
            guard let v = Double(value), (0...90).contains(v) else { return .badValue }
            longImageOverlap = v
        case "subject-pan-detents":
            if let v = Self.bool(value) { subjectPanDetents = v } else { return .badValue }
        case "keep-zoom-position":
            if let v = Self.bool(value) { keepZoomPosition = v } else { return .badValue }
        case "keep-zoom-as":
            if let v = ZoomCarry(rawValue: value.lowercased()) { keepZoomAs = v } else { return .badValue }
        case "step-pan":
            if let v = StepPan(rawValue: value.lowercased()) { stepPan = v } else { return .badValue }
        case "subject-target":
            let kinds = value.split(separator: ",").map { SubjectKind(rawValue: $0.trimmingCharacters(in: .whitespaces).lowercased()) }
            // Vision's kinds only: the custom detector's classes are detector.conf's.
            guard !kinds.isEmpty, !kinds.contains(nil), Set(kinds).count == kinds.count,
                  kinds.allSatisfy({ !$0!.isCustom }) else { return .badValue }
            subjectTarget = kinds.compactMap { $0 }
        case "detector":
            if let v = Self.bool(value) { detector = v } else { return .badValue }
        case "detector-mode":
            detectorMode = value.lowercased()
        case "subject-analysis":
            if let v = SubjectAnalysis(rawValue: value.lowercased()) { subjectAnalysis = v } else { return .badValue }
        case "subject-recheck":
            if let v = Self.bool(value) { subjectRecheck = v } else { return .badValue }
        case "zoom-anchor-center":
            if let v = Self.bool(value) { zoomAnchorCenter = v } else { return .badValue }
        case "zoom-anchor":
            if let v = ZoomAnchor(rawValue: value.lowercased()) { zoomAnchor = v } else { return .badValue }
        case "subject-size":
            guard let v = Int(value), (20...100).contains(v) else { return .badValue }
            subjectSize = v
        case "smart-zoom":
            guard let v = SmartZoomMode(rawValue: value.lowercased()) else { return .badValue }; smartZoomMode = v
        case "smart-zoom-gesture":
            guard let v = Self.bool(value) else { return .badValue }; smartZoomGesture = v
        case "smart-zoom-options":
            guard let data = value.data(using: .utf8),
                  let profiles = try? JSONDecoder().decode([String: [String: String]].self, from: data) else { return .badValue }
            for profile in profiles.values {
                var options = CompositionOptions()
                for (key, value) in profile {
                    if key == "size" {
                        guard let v = DetectorSetup.share(value), v.isFinite, (0.2...1).contains(v) else { return .badValue }
                    } else if key == "chain" {
                        let parts = value.split(separator: ",", omittingEmptySubsequences: false)
                        guard !parts.isEmpty, parts.allSatisfy({ SubjectKind(rawValue: String($0)) != nil }) else { return .badValue }
                    } else if options.set(key, value) != true { return .badValue }
                }
            }
            smartZoomOptions = profiles
        case "step-zoom":
            if let v = StepZoom(rawValue: value.lowercased()) { stepZoom = v } else { return .badValue }
        case "subject-pull":
            guard let v = Int(value), (0...100).contains(v) else { return .badValue }
            subjectPull = v
        case "default-zoom-mode":
            if let v = ZoomRules.parseMode(value) { defaultZoomMode = v } else { return .badValue }
        case "fit-upscale":
            if let v = Self.bool(value) { fitUpscale = v } else { return .badValue }
        case "pan-indicators":
            if let v = PanIndicatorMode(rawValue: value.lowercased()) { panIndicators = v } else { return .badValue }
        case "pan-indicators-hide":
            if let v = Int(value), (0...5000).contains(v) { panIndicatorsHideMilliseconds = v } else { return .badValue }
        case "pan-indicators-fade":
            if let v = Int(value), (0...2000).contains(v) { panIndicatorsFadeMilliseconds = v } else { return .badValue }
        case "pan-indicators-on-switch":
            if let v = Self.bool(value) { panIndicatorsOnSwitch = v } else { return .badValue }
        case "photo-transition":
            guard let style = PhotoTransitionStyle(rawValue: value.lowercased()) else { return .badValue }
            photoTransition = style
        case "photo-transition-debounce", "photo-transition-resume":
            guard let ms = Int(value), (0...1500).contains(ms) else { return .badValue }
            if key == "photo-transition-debounce" { photoTransitionDebounce = ms }
            else { photoTransitionResume = ms }
        case "photo-transition-duration":
            guard let duration = Int(value), Self.photoTransitionDurationRange.contains(duration) else { return .badValue }
            photoTransitionDurationMilliseconds = duration
        case "photo-flow-analysis":
            guard let width = Int(value), PhotoOpticalFlowOptions.analysisWidths.contains(width) else { return .badValue }
            photoOpticalFlow.analysisWidth = width
        case "photo-flow-warp":
            guard let percent = Int(value), PhotoOpticalFlowOptions.percentRange.contains(percent) else { return .badValue }
            photoOpticalFlow.warpPercent = percent
        case "photo-flow-smoothing":
            guard let percent = Int(value), PhotoOpticalFlowOptions.percentRange.contains(percent) else { return .badValue }
            photoOpticalFlow.smoothingPercent = percent
        case "photo-flow-raw-smoothing":
            guard let percent = Int(value), PhotoOpticalFlowOptions.percentRange.contains(percent) else { return .badValue }
            photoFlowRawSmoothingPercent = percent
        case "photo-flow-adaptive":
            guard let enabled = Self.bool(value) else { return .badValue }
            photoOpticalFlow.adaptiveSmoothing = enabled
        case "photo-flow-subpixel":
            guard let enabled = Self.bool(value) else { return .badValue }
            photoOpticalFlow.subpixel = enabled
        case "photo-flow-occlusion":
            guard let enabled = Self.bool(value) else { return .badValue }
            photoOpticalFlow.occlusion = enabled
        case "cinematic-motion":
            guard let enabled = Self.bool(value) else { return .badValue }
            cinematicMotion = enabled
        case "cinematic-attention":
            guard let enabled = Self.bool(value) else { return .badValue }
            cinematicAttention = enabled
        case "cinematic-close-ups":
            guard let enabled = Self.bool(value) else { return .badValue }
            cinematicCloseUps = enabled
        case "cinematic-style":
            guard let style = CinematicStyle(rawValue: value) else { return .badValue }
            cinematicStyle = style
        case "cinematic-ending":
            guard let ending = CinematicEnding(rawValue: value) else { return .badValue }
            cinematicEnding = ending
        case "cinematic-move-duration":
            guard let duration = Int(value), Self.cinematicMoveRange.contains(duration) else { return .badValue }
            cinematicMoveMilliseconds = duration
        case "cinematic-pause-duration":
            guard let duration = Int(value), Self.cinematicPauseRange.contains(duration) else { return .badValue }
            cinematicPauseMilliseconds = duration
        case "cinematic-max-zoom":
            guard let zoom = Double(value), Self.cinematicZoomRange.contains(zoom) else { return .badValue }
            cinematicMaxZoom = zoom
        case "cinematic-final-crop":
            guard let percent = Int(value), (0...100).contains(percent) else { return .badValue }
            cinematicFinalCrop = percent
        case "cinematic-intensity":
            guard let strength = Double(value), Self.cinematicIntensityRange.contains(strength) else { return .badValue }
            cinematicIntensity = strength
        case "photo-slideshow-dwell":
            guard let seconds = Int(value), Self.photoShowDwellRange.contains(seconds) else { return .badValue }
            photoShowDwellSeconds = seconds
        case "spread":
            if let v = Self.bool(value) { spread = v } else { return .badValue }
        case "spread-shift":
            if let v = Self.bool(value) { spreadShift = v } else { return .badValue }
        case "spread-direction":
            switch value.lowercased() {
            case "ltr": spreadRightToLeft = false
            case "rtl": spreadRightToLeft = true
            default: return .badValue
            }
        case "spread-landscape":
            switch value.lowercased() {
            case "alone": spreadLandscapeAlone = true
            case "pair": spreadLandscapeAlone = false
            default: return .badValue
            }
        case "spread-wide-ratio":
            if let v = Self.aspect(value), Self.spreadWideRatioRange.contains(v) { spreadWideRatio = v }
            else { return .badValue }
        case "toast-duration":
            if let v = Int(value), (500...10_000).contains(v) { toastDurationMilliseconds = v } else { return .badValue }
        case "mouse-long-press":
            if let v = Int(value), (150...2000).contains(v) { mouseLongPressMilliseconds = v } else { return .badValue }
        case "mouse-move-step":
            if let v = Double(value), (4...200).contains(v) { mouseMoveStep = v } else { return .badValue }
        case "trackpad-haptic-pattern":
            guard let v = TrackpadHapticPattern(rawValue: value.lowercased()) else { return .badValue }
            trackpadHapticPattern = v
        case "trackpad-navigation-haptics":
            guard let v = Self.bool(value) else { return .badValue }; trackpadNavigationHaptics = v
        case "mouse-haptics":
            if let v = Self.bool(value) { mouseHaptics = v } else { return .badValue }
        case "haptic-zoom-stop":
            if let v = PointerHapticChoice.parse(value) { hapticZoomStop = v } else { return .badValue }
        case "haptic-limit":
            if let v = PointerHapticChoice.parse(value) { hapticLimit = v } else { return .badValue }
        case "haptic-step":
            if let v = PointerHapticChoice.parse(value) { hapticStep = v } else { return .badValue }
        case "haptic-toggle":
            if let v = PointerHapticChoice.parse(value) { hapticToggle = v } else { return .badValue }
        case "haptic-end":
            if let v = PointerHapticChoice.parse(value) { hapticEnd = v } else { return .badValue }
        case "haptic-long-armed":
            if let v = PointerHapticChoice.parse(value) { hapticLongArmed = v } else { return .badValue }
        case "haptic-detent":
            if let v = PointerHapticChoice.parse(value) { hapticDetent = v } else { return .badValue }
        case "mx-side-buttons":
            if let v = SideButtonsMode(rawValue: value.lowercased()) { mxSideButtons = v } else { return .badValue }
        case "haptic-strong-strength":
            if let v = Int(value), (0...100).contains(v) { hapticStrongStrength = v } else { return .badValue }
        case "rmb-zoom-speed":
            if let v = Double(value), (0.25...5).contains(v) { rmbZoomSpeed = v } else { return .badValue }
        case "rmb-zoom-inertia":
            if let v = Self.bool(value) { rmbZoomInertia = v } else { return .badValue }
        case "trackball-pan-speed":
            guard let v = Double(value), (0.1...4).contains(v) else { return .badValue }
            trackballPanSpeed = v
        case "trackball-roller-step":
            guard let v = Int(value), (1...8).contains(v) else { return .badValue }
            trackballRollerStep = v
        case "trackball-video-speed":
            guard let v = Double(value), (0.01...10).contains(v) else { return .badValue }
            trackballVideoSpeed = v
        case "trackball-zoom-speed":
            guard let v = Double(value), (0.25...8).contains(v) else { return .badValue }
            trackballZoomSpeed = v
        case "trackball-ring-zoom":
            if let v = Self.bool(value) { trackballRingZoom = v } else { return .badValue }
        case "trackball-pan-auto":
            if let v = Self.bool(value) { trackballPanAuto = v } else { return .badValue }
        case "thumb-wheel-zoom":
            if let v = Self.bool(value) { thumbWheelZoom = v } else { return .badValue }
        case "thumb-zoom-speed":
            if let v = Double(value), (0.25...8).contains(v) { thumbZoomSpeed = v } else { return .badValue }
        case "thumb-zoom-stops":
            if let v = ThumbZoomStops(rawValue: value.lowercased()) { thumbZoomStops = v } else { return .badValue }
        case "thumb-zoom-invert":
            if let v = Self.bool(value) { thumbZoomInvert = v } else { return .badValue }
        case "rubber-band":
            if let v = Self.bool(value) { rubberBand = v } else { return .badValue }
        case "drag-inertia":
            if let v = Self.bool(value) { dragInertia = v } else { return .badValue }
        case "inertia-deceleration":
            if let v = Double(value), (0.99...0.999).contains(v) { inertiaDeceleration = v } else { return .badValue }
        case "rmb-zoom-invert":
            if let v = Self.bool(value) { rmbZoomInvert = v } else { return .badValue }
        case "cache-full":
            if let v = Int(value), (0...2).contains(v) { cacheFull = v } else { return .badValue }
        case "cache-previews":
            if let v = Int(value), (1...200).contains(v) { cachePreviews = v } else { return .badValue }
        case "cache-far-previews":
            switch value.lowercased() {
            case "coarse": cacheFarPreviewsCoarse = true
            case "full": cacheFarPreviewsCoarse = false
            default: return .badValue
            }
        case "cache-files":
            if let v = Int(value), (0...50).contains(v) { cacheFiles = v } else { return .badValue }
        case "cache-memory":
            if let v = Self.memoryBytes(value) { cacheMemory = v } else { return .badValue }
        case "keep-share":
            if let v = Int(value), (0...80).contains(v) { keepShare = v } else { return .badValue }
        case "cache-idle-trim":
            if let v = Int(value), (0...1440).contains(v) { cacheIdleTrimMinutes = v } else { return .badValue }
        case "cache-idle-keep":
            if let v = CacheIdleKeep(rawValue: value.lowercased()) { cacheIdleKeep = v } else { return .badValue }
        case "show-blurry":
            if let v = ShowBlurry(rawValue: value.lowercased()) { showBlurry = v } else { return .badValue }
        case "switch-preview":
            if let v = SwitchPreview(rawValue: value.lowercased()) { switchPreview = v } else { return .badValue }
        case "jxl-threads-current":
            if let v = Int(value), (1...16).contains(v) { jxlThreadsCurrent = v } else { return .badValue }
        case "jxl-threads-other":
            if let v = Int(value), (1...16).contains(v) { jxlThreadsOther = v } else { return .badValue }
        case "jxl-dc-preview":
            if let v = Self.bool(value) { jxlDCPreview = v } else { return .badValue }
        case "wheel-step":
            if let v = StepWait(text: value) { wheelStep = v } else { return .badValue }
        case "wheel-direction":
            if let v = WheelDirection(text: value) { wheelDirection = v } else { return .badValue }
        case "key-step":
            if let v = StepWait(text: value) { keyStep = v } else { return .badValue }
        case "cursor-autohide":
            if Self.bool(value) == false { cursorAutohideMilliseconds = nil }
            else if let v = Int(value), (1...600_000).contains(v) { cursorAutohideMilliseconds = v }
            else { return .badValue }
        case "plugin":
            guard let plugin = SlotPluginConfiguration(line: value) else { return .badValue }
            if !plugins.contains(where: { $0.slotID == plugin.slotID }) { plugins.append(plugin) }
        case "slot-left", "slot-right", "slot-bottom":
            guard let edge = SlotEdge.allCases.first(where: { $0.key == key }),
                  let setting = FolderSlotSettings.parse(value, edge: edge) else { return .badValue }
            slots[edge] = setting
        case "strip-window":
            let word = value.lowercased()
            if let v = StripWindowMode(rawValue: Self.renamedValues["strip-window"]?[word] ?? word) { stripWindow = v } else { return .badValue }
        case "strip-height":
            if let v = Int(value), Self.stripHeightRange.contains(v) { stripHeight = v } else { return .badValue }
        case "strip-cell-max":
            if let v = Self.aspect(value), Self.stripCellMaxRange.contains(v) { stripCellMax = v } else { return .badValue }
        case "strip-corner-radius":
            if let v = Double(value), (0...16).contains(v) { stripCornerRadius = v } else { return .badValue }
        case "strip-scroll-direction":
            if let v = StripScrollDirection(rawValue: value.lowercased()) { stripScrollDirection = v }
            else { return .badValue }
        case "strip-hide-delay":
            if let v = Int(value), (0...10_000).contains(v) { stripHideDelayMilliseconds = v } else { return .badValue }
        case "strip-fade-in":
            if let v = Int(value), (0...2000).contains(v) { stripFadeInMilliseconds = v } else { return .badValue }
        case "strip-fade-out":
            if let v = Int(value), (0...2000).contains(v) { stripFadeOutMilliseconds = v } else { return .badValue }
        case "strip-jump-preview":
            if let v = Self.bool(value) { stripJumpPreview = v } else { return .badValue }
        case "strip-viewing-coverage":
            if let v = Self.bool(value) { stripViewingCoverage = v } else { return .badValue }
        case "strip-loading-indicator":
            if let v = Self.bool(value) { stripLoadingIndicator = v } else { return .badValue }
        case "thumb-size":
            if let v = Int(value), (256...1024).contains(v) { thumbSize = v } else { return .badValue }
        case "thumb-cache-size":
            // `0` is valid here (memory only), which `memoryBytes` rejects for cache-memory.
            if let v = Int(value), v == 0 { thumbCacheBytes = 0 }
            else if let v = Self.memoryBytes(value) { thumbCacheBytes = v }
            else { return .badValue }
        case "folder-poll":
            if let v = Int(value), v == 0 || (500...60_000).contains(v) { folderPollMilliseconds = v } else { return .badValue }
        case "folder-view-memory":
            if let v = FolderViewMemory(text: value) { folderViewMemory = v } else { return .badValue }
        case "folder-scroll-gesture":
            if let v = Self.bool(value) { folderScrollGesture = v } else { return .badValue }
        case "folder-scroll-direction":
            if let v = FolderScrollDirection(rawValue: value.lowercased()) { folderScrollDirection = v }
            else { return .badValue }
        case "folder-scroll-threshold":
            if let v = Double(value), Self.folderScrollThresholdRange.contains(v) { folderScrollThreshold = v }
            else { return .badValue }
        case "folder-scroll-repeat":
            if let v = Int(value), v == 0 || (100...2000).contains(v) { folderScrollRepeatMilliseconds = v }
            else { return .badValue }
        case "archive-folders":
            if let v = Self.bool(value) { archiveFolders = v } else { return .badValue }
        case "folder-toast":
            if let v = Self.bool(value) { folderToast = v } else { return .badValue }
        case "config-warnings":
            if let v = Self.bool(value) { configWarnings = v } else { return .badValue }
        case "info-panel-font-size":
            guard let v = Int(value), Self.infoPanelFontSizeRange.contains(v) else { return .badValue }
            infoPanelFontSize = v
        case "stats-progress":
            if let v = Self.bool(value) { statsProgress = v } else { return .badValue }
        case "stats-progress-opacity":
            if let v = Double(value), (0.02...0.6).contains(v) { statsProgressOpacity = v } else { return .badValue }
        case "stats-bar-opacity":
            if let v = Double(value), (0.3...1).contains(v) { statsBarOpacity = v } else { return .badValue }
        case "stats-bar-rows":
            if let v = Int(value), (1...2).contains(v) { statsBarRows = v } else { return .badValue }
        case "stats-folder-name":
            if let v = Self.bool(value) { statsFolderName = v } else { return .badValue }
        case "toast-position":
            if let v = ToastPosition(text: value) { toastPosition = v } else { return .badValue }
        case "stats-bar-with-toolbar":
            if let v = Self.bool(value) { statsBarWithToolbar = v } else { return .badValue }
        case "fullscreen-toolbar":
            if let v = FullScreenToolbar(rawValue: value.lowercased()) { fullScreenToolbar = v } else { return .badValue }
        case "fullscreen-tabs":
            if let v = FullScreenTabs(rawValue: value.lowercased()) { fullScreenTabs = v } else { return .badValue }
        case "stats-modified":
            if let v = Self.bool(value) { statsModified = v } else { return .badValue }
        case "stats-bar-autohide":
            if let v = Self.bool(value) { statsBarAutohide = v } else { return .badValue }
        case "stats-bar-hide-delay":
            if let v = Int(value), (500...30_000).contains(v) { statsBarHideDelayMilliseconds = v } else { return .badValue }
        case "stats-icons":
            if let v = Self.bool(value) { statsIcons = v } else { return .badValue }
        case "stats-monochrome":
            if let v = Self.bool(value) { statsMonochrome = v } else { return .badValue }
        case "icon-set":
            if let v = IconSet(rawValue: value.lowercased()) { iconSet = v } else { return .badValue }
        case "background":
            if let v = BackgroundColor(text: value) { background = v } else { return .badValue }
        case "launch-reveal":
            if let v = LaunchReveal(rawValue: value.lowercased()) { launchReveal = v } else { return .badValue }
        case "open-in":
            if let v = OpenIn(rawValue: value.lowercased()) { openIn = v } else { return .badValue }
        case "new-window-fullscreen":
            if let v = NewWindowFullScreen(rawValue: value.lowercased()) { newWindowFullScreen = v } else { return .badValue }
        case "playback-autoplay":
            if let v = Self.bool(value) { playbackAutoplay = v } else { return .badValue }
        case "category-language":
            guard ["en", "ru"].contains(value.lowercased()) else { return .badValue }
            categoryLanguage = value.lowercased()
        case "home-tab":
            if let v = HomeTab(rawValue: value.lowercased()) { homeTab = v } else { return .badValue }
        case "home-start":
            if let v = HomeTab(rawValue: value.lowercased()) { homeStart = v } else { return .badValue }
        case "home-sidebar":
            if let v = Self.bool(value) { homeSidebar = v } else { return .badValue }
        case "home-path-bar":
            if let v = Self.bool(value) { homePathBar = v } else { return .badValue }
        case "home-sidebar-width":
            if let v = Int(value), (180...1600).contains(v) { homeSidebarWidth = v } else { return .badValue }
        case "home-sidebar-compact":
            if let v = Self.bool(value) { homeSidebarCompact = v } else { return .badValue }
        case "home-sidebar-indent":
            if let v = SidebarIndent(rawValue: value.lowercased()) { homeSidebarIndent = v } else { return .badValue }
        case "home-sidebar-folders-first":
            if let v = Self.bool(value) { homeSidebarFoldersFirst = v } else { return .badValue }
        case "home-sidebar-reroot":
            if let v = Int(value), v == 0 || (3...20).contains(v) { homeSidebarReroot = v } else { return .badValue }
        case "browser-card-size":
            if let v = Int(value), (60...960).contains(v) { browserCardSize = v } else { return .badValue }
        case "grid-style":
            if let v = GridStyle(rawValue: value.lowercased()) { gridStyle = v } else { return .badValue }
        case "tab-captions":
            if let v = Self.bool(value) { tabCaptions = v } else { return .badValue }
        case "zen-mode":
            if let v = Self.bool(value) { zenMode = v } else { return .badValue }
        case "grid-names":
            if let v = GridNames(rawValue: value.lowercased()) { gridNames = v } else { return .badValue }
        case "folder-cover":
            if let v = FolderCoverLayout(rawValue: value.lowercased()) { folderCover = v } else { return .badValue }
        case "folder-cards":
            if let v = CardStyle(rawValue: value.lowercased()) { folderCards = v } else { return .badValue }
        case "grid-style-memory":
            if let v = GridStyleMemory(rawValue: value.lowercased()) { gridStyleMemory = v } else { return .badValue }
        case "thumbs-ahead":
            if let v = ThumbsAhead(rawValue: value.lowercased()) { thumbsAhead = v } else { return .badValue }
        case "thumbs-depth":
            if let v = Int(value), (0...3).contains(v) { thumbsDepth = v } else { return .badValue }
        case "thumbs-pill-delay":
            if let v = Double(value), Self.thumbsPillDelayRange.contains(v) { thumbsPillDelay = v } else { return .badValue }
        case "recent-count":
            if let v = Int(value), (0...200).contains(v) { recentCount = v } else { return .badValue }
        case "session-restore":
            if let v = SessionRestore(rawValue: value.lowercased()) { sessionRestore = v } else { return .badValue }
        case "transparency":
            if let v = TransparencyMode(text: value) { transparency = v } else { return .badValue }
        case "checker-size":
            if let v = Int(value), Self.checkerSizeRange.contains(v) { checkerSize = v } else { return .badValue }
        case "checker-colors":
            if let v = CheckerColors(text: value) { checkerColors = v } else { return .badValue }
        case "upscale":
            if let v = UpscaleFilter(text: value) { upscale = v } else { return .badValue }
        case "upscale-high":
            if let v = UpscaleFilter(text: value) { upscaleHigh = v } else { return .badValue }
        case "upscale-high-from":
            if let v = Int(value), v == 0 || (100...6400).contains(v) { upscaleHighPercent = v } else { return .badValue }
        case "downscale":
            if let v = DownscaleFilter(text: value) { downscale = v } else { return .badValue }
        case "lanczos-antiring":
            if let v = Self.bool(value) { lanczosAntiring = v } else { return .badValue }
        case "metalfx-antiring", "metalfx-antiring-strength":
            break // Retired experimental settings: read old files without warnings.
        case "deband":
            if let v = DebandMode(rawValue: value.lowercased()) { deband = v } else { return .badValue }
        case "deband-strength":
            if let v = Double(value), (0...1).contains(v) { debandStrength = v } else { return .badValue }
        case "deband-threshold":
            if let v = Double(value), (0.1...32).contains(v) { debandThreshold = v } else { return .badValue }
        case "deband-radius":
            if let v = Double(value), (1...64).contains(v) { debandRadius = v } else { return .badValue }
        case "deband-iterations":
            if let v = Int(value), (1...4).contains(v) { debandIterations = v } else { return .badValue }
        case "deband-texture-protection":
            if let v = Double(value), (0...1).contains(v) { debandTextureProtection = v } else { return .badValue }
        case "grain":
            if let v = GrainStyle(rawValue: value.lowercased()) { grain = v } else { return .badValue }
        case "grain-stage":
            if let v = GrainStage(rawValue: value.lowercased()) { grainStage = v } else { return .badValue }
        case "grain-amount":
            if let v = Double(value), (0...3).contains(v) { grainAmount = v } else { return .badValue }
        case "grain-size":
            if let v = Double(value), (0.5...4).contains(v) { grainSize = v } else { return .badValue }
        case "pixel-art":
            if let v = Int(value), v == 0 || (100...6400).contains(v) { pixelArtPercent = v } else { return .badValue }
        case "pyramid-filter":
            if let v = PyramidFilter(text: value) { pyramidFilter = v } else { return .badValue }
        case "exif-orientation":
            if let v = Self.bool(value) { exifOrientation = v } else { return .badValue }
        case "auto-color":
            if let v = Self.bool(value) { autoColor = v } else { return .badValue }
        case "auto-color-method":
            if let v = AutoColorMethod(rawValue: value.lowercased()) { autoColorMethod = v } else { return .badValue }
        case "auto-color-strength":
            if let v = Double(value), (0...1).contains(v) { autoColorStrength = v } else { return .badValue }
        case "auto-color-filters":
            if let v = Self.autoColorFilters(value) { autoColorFilters = v } else { return .badValue }
        case "auto-color-vibrance-gain":
            if let v = Double(value), (0...4).contains(v) { autoColorVibranceGain = v } else { return .badValue }
        case "auto-color-threshold":
            if let v = Double(value), (0...255).contains(v) { autoColorThreshold = v } else { return .badValue }
        case "auto-color-full":
            if let v = Double(value), (0...255).contains(v) { autoColorFull = v } else { return .badValue }
        case "auto-color-fade":
            if let v = Int(value), (0...2000).contains(v) { autoColorFadeMilliseconds = v } else { return .badValue }
        case "vibrance":
            if let v = Self.bool(value) { vibrance = v } else { return .badValue }
        case "vibrance-amount":
            if let v = Double(value), (0...1).contains(v) { vibranceAmount = v } else { return .badValue }
        case "appearance":
            if let v = AppAppearance(rawValue: value.lowercased()) { appearance = v } else { return .badValue }
        case "app-icon":
            if let v = AppIcon.normalized(value) { appIcon = v } else { return .badValue }
        case "stash-url":
            if value.isEmpty {
                stashURL = nil
            } else if let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                      url.host?.isEmpty == false {
                stashURL = url
            } else {
                return .badValue
            }
        case "stash-api-key": stashAPIKey = value
        case "stash-path-map": stashPathMap = value
        case "stash-title":
            switch value {
            case "tidy": stashTitleTidy = true
            case "file": stashTitleTidy = false
            default: return .badValue
            }
        default:
            return .unknownKey
        }
        return .ok
    }

    /// The mouse's own settings, written by MouseService alone since Loupe became its client: a line with one of these
    /// keys is ignored and reported.
    static let movedToMouseService: Set<String> = ["haptic-strength", "mx-panel-force"]

    /// Parses config text. Lines with unknown keys or invalid values are ignored and reported; so are
    /// unknown `zoom-stops` tokens, while the rest of that list is kept.
    public static func parse(_ text: String, defaults: Config = Config()) -> (Config, [String]) {
        var config = defaults
        var warnings: [String] = []
        for (number, raw) in text.components(separatedBy: .newlines).enumerated() {
            let line = stripComment(raw)
            guard !line.isEmpty else { continue }
            let location = "loupe.conf:\(number + 1)"
            guard let equals = line.firstIndex(of: "=") else {
                warnings.append("\(location): expected key=value")
                continue
            }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if movedToMouseService.contains(key) {
                warnings.append("\(location): \(key): now in MouseService's settings")
                continue
            }
            if retiredKeys.contains(key) {
                warnings.append("\(location): '\(key)' is no longer used")
                continue
            }
            let bad = "\(location): bad option '\(key)=\(value)'"
            switch config.set(key, value) {
            case .ok:
                if let new = renamedValues[key]?[value.lowercased()] {
                    warnings.append("\(location): '\(key)=\(value.lowercased())' is now '\(key)=\(new)'")
                }
                if key == "zoom-stops" {
                    let resolved = resolve(config.zoomStopTokens)
                    warnings += resolved.unknown.map { "\(location): unknown zoom stop '\($0)'" }
                    if resolved.isFallback { warnings.append("\(location): no known zoom stops, using the defaults") }
                }
            case .badValue, .unknownKey:
                warnings.append(bad)
            }
        }
        return (config, warnings)
    }

    /// `fit-width, fit-height,100%` → its trimmed tokens; empty or `none` is no tokens (no stops).
    private static func zoomStopTokens(_ value: String) -> [String] {
        let tokens = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return tokens.map { $0.lowercased() } == ["none"] ? [] : tokens
    }

    /// The stops `tokens` stand for. Tokens but none known (`isFallback`) means the defaults.
    private static func resolve(_ tokens: [String]) -> (stops: [ZoomStop], unknown: [String], isFallback: Bool) {
        var stops: [ZoomStop] = [], unknown: [String] = []
        for token in tokens {
            if let stop = zoomStop(token) { stops.append(stop) } else { unknown.append(token) }
        }
        if stops.isEmpty && !tokens.isEmpty { return (defaultZoomStops, unknown, true) }
        return (stops, unknown, false)
    }

    private static func zoomStop(_ token: String) -> ZoomStop? {
        switch token.lowercased() {
        case "fit-width": return .fitWidth
        case "fit-height": return .fitHeight
        default:
            guard token.hasSuffix("%"),
                  let p = Double(token.dropLast().trimmingCharacters(in: .whitespaces)), p.isFinite, p > 0 else { return nil }
            return .percent(p)
        }
    }

    private static func text(of stop: ZoomStop) -> String {
        switch stop {
        case .fitWidth: return "fit-width"
        case .fitHeight: return "fit-height"
        case .percent(let p): return formatNumber(p) + "%"
        }
    }

    /// `curve, Shadows` → its parts; nil when the list is empty or has a name that is not a part.
    private static func autoColorFilters(_ value: String) -> Set<AutoColorFilter>? {
        let names = value.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        let filters = names.compactMap(AutoColorFilter.init(rawValue:))
        return filters.count == names.count ? Set(filters) : nil
    }

    /// `512M`, `3G` (either case) or plain bytes → bytes; zero, negative, fractional or overflowing is nil.
    static func memoryBytes(_ value: String) -> Int? {
        var digits = value.lowercased()
        var unit = 1
        if digits.hasSuffix("g") { unit = 1 << 30; digits.removeLast() }
        else if digits.hasSuffix("m") { unit = 1 << 20; digits.removeLast() }
        guard let n = Int(digits), n > 0 else { return nil }
        let (bytes, overflow) = n.multipliedReportingOverflow(by: unit)
        return overflow ? nil : bytes
    }

    /// The shortest exact spelling of a byte count, so a value read as `3G` is written back as `3G`
    /// (and `0` stays `0`).
    public static func memoryText(_ bytes: Int) -> String {
        if bytes == 0 { return "0" }
        if bytes % (1 << 30) == 0 { return "\(bytes >> 30)G" }
        if bytes % (1 << 20) == 0 { return "\(bytes >> 20)M" }
        return String(bytes)
    }

    /// Keys loupe.conf may still hold from earlier versions: each line gets one warning and its value is ignored.
    public static let retiredKeys: Set<String> = ["strip-aspect", "strip-magnify", "strip-magnify-reach",
                                                  "strip-magnify-limit",
                                                  // The glass of the stats bar and the full-screen progress toast, which a
                                                  // dark strip and the stats bar itself took the place of.
                                                  "stats-toast", "stats-toast-position", "stats-toast-opacity",
                                                  "stats-toast-clear", "stats-bar-clear", "stats-bar-position",
                                                  // A zoom at the pointer moving a picture narrower than the window off
                                                  // its middle (owner, 2026-10-28: it stood in an unnatural place).
                                                  "zoom-at-pointer"]

    /// Values loupe.conf may still hold from earlier versions, by key: old word to new word. `set` reads the old word,
    /// `parse` warns about it.
    public static let renamedValues: [String: [String: String]] = [
        "strip-window": ["overlay": "over", "bar": "beside", "off": "hidden"],
    ]

    /// `1.5` or `3:2` (both sides positive) → width / height; nil for anything else or a non-finite result.
    private static func aspect(_ value: String) -> Double? {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        let result: Double?
        switch parts.count {
        case 1: result = Double(value)
        case 2:
            guard let w = Double(parts[0].trimmingCharacters(in: .whitespaces)),
                  let h = Double(parts[1].trimmingCharacters(in: .whitespaces)), w > 0, h > 0 else { return nil }
            result = w / h
        default: result = nil
        }
        guard let result, result.isFinite else { return nil }
        return result
    }

    static func bool(_ value: String) -> Bool? {
        switch value.lowercased() {
        case "yes", "true", "1": return true
        case "no", "false", "0": return false
        default: return nil
        }
    }
}
