import Foundation
import LoupeCore

/// The optional effect for one photo replacement. The renderer can ignore an intent it cannot use.
struct PhotoTransitionIntent: Equatable, Sendable {
    enum Style: Hashable, Sendable {
        case instant, dissolve, slide, morph, dreamy, crossWarp, opticalFlowSmooth, opticalFlowRaw
        var blends: Bool { self != .instant && self != .slide }
        var samplesBoth: Bool { blends && self != .dissolve }
        var opticalFlow: Bool { self == .opticalFlowSmooth || self == .opticalFlowRaw }
    }
    enum Source: String, Sendable { case keyboard, wheel, trackpad, mouseButton, menu, slideshow }

    struct Configuration: Equatable, Sendable {
        var style: Style = .instant
        var durationMS = 0
        var flow = PhotoOpticalFlowOptions()
        var debounceMS = 160
        var resumeMS = 240

        static let initial: Self = {
            #if DEBUG
            // Use with LOUPE_DEBUG to trace the handoff in a real debug window before X2 supplies settings.
            if ProcessInfo.processInfo.environment["LOUPE_PHOTO_TRANSITION_TRACE"] == "1" {
                return Self(style: .dissolve, durationMS: 90)
            }
            #endif
            return Self()
        }()
    }

    /// Captured before input admission. It acquires a generation only once navigation commits.
    struct Step {
        let source: Source
        let configuration: Configuration
        let timestamp: TimeInterval
    }

    enum Event: Sendable {
        case replace(PhotoTransitionIntent)
        case cancel(generation: UInt64)
    }

    let generation: UInt64
    let direction: Int
    let style: Style
    let durationMS: Int
    let timestamp: TimeInterval
    let source: Source
    let from: URL
    let to: URL
    var flow = PhotoOpticalFlowOptions()
}
