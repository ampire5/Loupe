import Testing
@testable import LoupeCore

struct PhotoTransitionPolicyTests {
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
            let rapid = cadence.record(at: time, wheel: true)
            #expect(!rapid)
            #expect(!PhotoTransitionPolicy.allows(durationMS: 90, repeated: true, scrubbing: false,
                                                  reduceMotion: false, rapid: rapid))
        }
    }

    @Test func aDistinctPressAfterAConsumedReadingRepeatStartsAFreshEffect() {
        var cadence = PhotoTransitionPolicy.Cadence()
        let firstPress = cadence.record(at: 10.00, wheel: false)
        #expect(!firstPress)
        // Reading consumes this repeat before the file gate. Repeat admission still bypasses motion.
        let heldAtEdge = cadence.record(at: 10.20, wheel: false)
        #expect(!PhotoTransitionPolicy.allows(durationMS: 180, repeated: true, scrubbing: false,
                                              reduceMotion: false, rapid: heldAtEdge))
        let freshPress = cadence.record(at: 10.40, wheel: false)
        #expect(PhotoTransitionPolicy.allows(durationMS: 180, repeated: false, scrubbing: false,
                                             reduceMotion: false, rapid: freshPress))
    }

    @Test(arguments: [true, false]) func droppedWheelInputStillMakesTheNextAdmittedStepRapid(oncePerFrame: Bool) {
        var cadence = PhotoTransitionPolicy.Cadence()
        var gate = StepGate(oncePerFrame: oncePerFrame)
        let isolated = cadence.record(at: 10.00, wheel: true)
        let first = gate.request(now: 10.00)
        #expect(!isolated && first)
        gate.stepped(waitFor: .sharp, now: 10.00)
        let rapidRepeat = cadence.record(at: 10.20, wheel: true)
        let repeatAdmitted = gate.request(now: 10.20)
        #expect(rapidRepeat && !repeatAdmitted)

        gate.photoShown(.sharp)
        gate.frame()
        let rapidReversal = cadence.record(at: 10.40, wheel: true)
        let reversalAdmitted = gate.request(now: 10.40)
        #expect(rapidReversal && reversalAdmitted)
        gate.frame()
        let afterPause = cadence.record(at: 10.80, wheel: true)
        let isolatedAdmitted = gate.request(now: 10.80)
        #expect(!afterPause && isolatedAdmitted)
    }

    @Test func separatePressesAndWheelPushesHaveIndependentCadence() {
        var cadence = PhotoTransitionPolicy.Cadence()
        let firstPress = cadence.record(at: 10.00, wheel: false)
        #expect(!firstPress)
        let secondPress = cadence.record(at: 10.19, wheel: false)
        #expect(!secondPress)
        let thirdPress = cadence.record(at: 10.38, wheel: false)
        #expect(!thirdPress)
        let firstNotch = cadence.record(at: 10.45, wheel: true)
        #expect(!firstNotch)
        let sameBurst = cadence.record(at: 10.50, wheel: true)
        #expect(sameBurst)
        let keyboard = cadence.record(at: 10.55, wheel: false)
        #expect(!keyboard)
        let newBurst = cadence.record(at: 10.60, wheel: true)
        #expect(!newBurst)
    }

    @Test func clockDiscontinuitiesDoNotStartAnEffectOrMoveTheLastInputBack() {
        var cadence = PhotoTransitionPolicy.Cadence()
        for (time, expected) in [(20.0, false), (.nan, true), (19.0, true), (20.1, true), (20.5, false)] {
            let rapid = cadence.record(at: time, wheel: true)
            #expect(rapid == expected, "time \(time)")
        }
    }
}
