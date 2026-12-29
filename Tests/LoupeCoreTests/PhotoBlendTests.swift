import Testing
@testable import LoupeCore

struct PhotoBlendTests {
    @Test func clampAndCut() {
        #expect(PhotoBlend.fraction(elapsedMS: 0, durationMS: 0) == 1)
        #expect(PhotoBlend.fraction(elapsedMS: 120, durationMS: 90) == 1)
        #expect(PhotoBlend.fraction(elapsedMS: 0, durationMS: 90) == 0)
        #expect(PhotoBlend.fraction(elapsedMS: 45, durationMS: 90) == 0.5)
        #expect(PhotoBlend.fraction(elapsedMS: -8, durationMS: 90) == 0)
        #expect(PhotoBlend.fraction(elapsedMS: .nan, durationMS: 90) == 0)
        #expect(PhotoBlend.fraction(elapsedMS: 30, durationMS: .infinity) == 1)
    }

    @Test func slideHasExactEndpointsAndMirrorsDirection() {
        #expect(PhotoBlend.slideShift(width: 11, fraction: 0, direction: 1) == 11)
        #expect(PhotoBlend.slideShift(width: 11, fraction: 0.75, direction: 1) == 3)
        #expect(PhotoBlend.slideShift(width: 11, fraction: 0.75, direction: -1) == -3)
        #expect(PhotoBlend.slideShift(width: 11, fraction: 1, direction: -1) == 0)
        #expect(PhotoBlend.slideShift(width: 11, fraction: 0.5, direction: 0) == 0)
    }
}
