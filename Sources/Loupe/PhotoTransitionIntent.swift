import Foundation
import LoupeCore
import os

/// The optional effect for one photo replacement. The renderer can ignore an intent it cannot use.
struct PhotoTransitionIntent: Equatable, Sendable {
    enum Style: Hashable, Sendable {
        case instant, dissolve, slide, morph, dreamy, crossWarp, opticalFlowSmooth, opticalFlowRaw
        var blends: Bool { self != .instant && self != .slide }
        var samplesBoth: Bool { blends && self != .dissolve }
        var opticalFlow: Bool { self == .opticalFlowSmooth || self == .opticalFlowRaw }
    }
    enum Source: String, Sendable { case keyboard, wheel, ring, trackpad, mouseButton, menu, slideshow }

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
        var scrub: PhotoScrub? = nil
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
    var fromSubmission = false
    var scrub: PhotoScrub? = nil
}

/// The pointer controls progress until release. The render thread anchors playback on its next
/// presentation timestamp, without replaying time spent waiting for the incoming photo.
final class PhotoScrub: Sendable, Equatable {
    struct Sample: Equatable, Sendable {
        let fraction: Double
        let held: Bool

        var finished: Bool { !held && fraction >= 1 }
    }

    private struct State {
        var fraction: Double
        var held = true
        var releasedAt: TimeInterval?
    }

    private let state: OSAllocatedUnfairLock<State>

    init(fraction: Double) {
        state = OSAllocatedUnfairLock(initialState: State(fraction: Self.clamped(fraction)))
    }

    static func == (lhs: PhotoScrub, rhs: PhotoScrub) -> Bool { lhs === rhs }

    var fraction: Double { state.withLock { $0.fraction } }
    var isHeld: Bool { state.withLock { $0.held } }

    func set(_ fraction: Double) {
        guard fraction.isFinite else { return }
        state.withLock { s in
            s.fraction = Self.clamped(fraction)
            s.held = true
            s.releasedAt = nil
        }
    }

    func release() {
        state.withLock { s in
            guard s.held else { return }
            s.held = false
            s.releasedAt = nil
        }
    }

    func sample(at time: TimeInterval, durationMS: Double) -> Sample {
        state.withLock { s in
            if s.held { return Sample(fraction: s.fraction, held: true) }
            if s.releasedAt == nil { s.releasedAt = time }
            let elapsed = max(0, time - (s.releasedAt ?? time))
            let progress = s.fraction + PhotoBlend.fraction(elapsedMS: elapsed * 1000, durationMS: durationMS)
            return Sample(fraction: Self.clamped(progress), held: false)
        }
    }

    private static func clamped(_ value: Double) -> Double {
        value.isFinite ? min(1, max(0, value)) : 0
    }
}
