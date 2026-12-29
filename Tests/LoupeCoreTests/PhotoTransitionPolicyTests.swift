import Testing
@testable import LoupeCore

struct PhotoTransitionPolicyTests {
    @Test func ringMatchesKeyTimingAndAbsorbsAlternatingGaps() {
        var cadence = PhotoTransitionPolicy.Cadence()
        func turn(_ time: Double) -> Int {
            _ = cadence.record(at: time, direction: 1, ring: true)
            return cadence.durationMS(limit: 600)
        }
        #expect(turn(1) == 600)
        #expect(turn(1.34) == 204)
        #expect(turn(1.68) == 204)
        _ = turn(1.975)
        let late = turn(2.36)
        let early = turn(2.655)
        #expect(late < 204 && early > 204)
        #expect(turn(3.855) == 600)
        #expect(turn(4.195) == 204)
        _ = cadence.record(at: 4.49)
        #expect(cadence.durationMS(limit: 600) == 177)
        #expect(cadence.durationMS(limit: 600, reusableFlow: true) == 210)
    }

    @Test func reversingDirectionStartsAnEffectEvenInsideTheDebounceWindow() {
        var cadence = PhotoTransitionPolicy.Cadence()
        func step(_ time: Double, _ direction: Int) -> Bool { cadence.record(at: time, direction: direction) }
        #expect(!step(1, 1))
        #expect(step(1.06, 1))
        #expect(!step(1.12, -1))
        #expect(cadence.durationMS(limit: 500) == 160)
        #expect(cadence.cameraRapid)
        #expect(step(1.18, -1))
        #expect(!step(1.24, 1))
        #expect(cadence.durationMS(limit: 500) == 160)
    }

    @Test func flowWheelKeepsTimeForTheEffect() {
        var cadence = PhotoTransitionPolicy.Cadence()
        _ = cadence.record(at: 1)
        #expect(cadence.durationMS(limit: 600, reusableFlow: true) == 600)
        _ = cadence.record(at: 1.34)
        #expect(cadence.durationMS(limit: 600, reusableFlow: true) == 255)
        #expect(cadence.durationMS(limit: 600) == 204)
        _ = cadence.record(at: 2.1)
        #expect(cadence.durationMS(limit: 600, reusableFlow: true) == 600)
    }

    @Test func configurableDebounceDoesNotChangeCameraCadence() {
        var cadence = PhotoTransitionPolicy.Cadence()
        func step(_ time: Double) -> Bool { cadence.record(at: time, debounceMS: 100, resumeMS: 300) }
        #expect(!step(0))
        #expect(!step(0.12))
        #expect(cadence.cameraRapid)
        #expect(step(0.2))
        #expect(step(0.46))
        #expect(!cadence.cameraRapid)
        #expect(!step(0.8))
        #expect(step(0.85))
        let disabled = cadence.record(at: 0.86, debounceMS: 0)
        #expect(!disabled)
        #expect(cadence.cameraRapid)
    }

    @Test func rapidBypass() {
        #expect(!PhotoTransitionPolicy.allows(durationMS: 90, repeated: false, scrubbing: false,
                                              reduceMotion: false, rapid: true))
        #expect(PhotoTransitionPolicy.allows(durationMS: 90, repeated: false, scrubbing: false,
                                             reduceMotion: false, rapid: false))
    }
}

extension PhotoTransitionPolicyTests {
    @Test(arguments: [-1, 0, 1, 90, 180]) func duration(_ milliseconds: Int) {
        #expect(PhotoTransitionPolicy.allows(durationMS: milliseconds, repeated: false, scrubbing: false,
                                             reduceMotion: false, rapid: false) == (milliseconds > 0))
    }

    @Test func repeatScrubAndReduceMotionEachBypass() {
        #expect(!PhotoTransitionPolicy.allows(durationMS: 90, repeated: true, scrubbing: false,
                                              reduceMotion: false, rapid: false))
        #expect(!PhotoTransitionPolicy.allows(durationMS: 90, repeated: false, scrubbing: true,
                                              reduceMotion: false, rapid: false))
        #expect(!PhotoTransitionPolicy.allows(durationMS: 90, repeated: false, scrubbing: false,
                                              reduceMotion: true, rapid: false))
    }

    @Test func heldInputIsInstantEvenWhenTheNotchesAreSpacedApart() {
        var cadence = PhotoTransitionPolicy.Cadence()
        for time in [10.0, 10.5, 11.0] {
            let rapid = cadence.record(at: time)
            #expect(!rapid)
            #expect(!PhotoTransitionPolicy.allows(durationMS: 90, repeated: true, scrubbing: false,
                                                  reduceMotion: false, rapid: rapid))
        }
    }

    @Test func aDistinctPressAfterAConsumedReadingRepeatStartsAFreshEffect() {
        var cadence = PhotoTransitionPolicy.Cadence()
        let firstPress = cadence.record(at: 10.00)
        #expect(!firstPress)
        // Reading consumes this repeat before the file gate. Repeat admission still bypasses motion.
        let heldAtEdge = cadence.record(at: 10.20)
        #expect(!PhotoTransitionPolicy.allows(durationMS: 180, repeated: true, scrubbing: false,
                                              reduceMotion: false, rapid: heldAtEdge))
        let freshPress = cadence.record(at: 10.40)
        #expect(PhotoTransitionPolicy.allows(durationMS: 180, repeated: false, scrubbing: false,
                                             reduceMotion: false, rapid: freshPress))
    }

    @Test(arguments: [true, false]) func droppedInputDoesNotExtendBurst(oncePerFrame: Bool) {
        var cadence = PhotoTransitionPolicy.Cadence()
        var gate = StepGate(oncePerFrame: oncePerFrame)
        func request(_ time: Double) -> Bool? {
            var proposed = cadence
            let bypass = proposed.record(at: time)
            guard gate.request(now: time) else { return nil }
            cadence = proposed
            return bypass
        }
        #expect(request(10.0) == false)
        gate.stepped(waitFor: .sharp, now: 10.0)
        #expect(request(10.12) == nil)
        gate.photoShown(.sharp)
        gate.frame()
        #expect(request(10.21) == false)
    }

    @Test func acceptedStepsShareOneRhythmAcrossDevices() {
        var cadence = PhotoTransitionPolicy.Cadence()
        let times = [10.0, 10.19, 10.38, 10.46, 10.65, 10.88, 11.14, 11.32]
        let bypass = times.map { cadence.record(at: $0) }
        #expect(bypass == [false, false, false, true, true, true, false, false])
    }

    @Test func shorterStepsLeaveAStillFrameAndPauseRestoresFullDuration() {
        var cadence = PhotoTransitionPolicy.Cadence()
        _ = cadence.record(at: 1)
        #expect(cadence.durationMS(limit: 500) == 500)
        _ = cadence.record(at: 1.34)
        #expect(cadence.durationMS(limit: 500) == 204)
        #expect(cadence.durationMS(limit: 90) == 90)
        _ = cadence.record(at: 2.5)
        #expect(cadence.durationMS(limit: 500) == 500)
    }

    @Test func clockDiscontinuitiesDoNotStartAnEffectOrMoveTheLastInputBack() {
        var cadence = PhotoTransitionPolicy.Cadence()
        for (time, expected) in [(20.0, false), (.nan, true), (19.0, true), (20.1, true), (20.5, false)] {
            let rapid = cadence.record(at: time)
            #expect(rapid == expected, "time \(time)")
        }
    }
}
