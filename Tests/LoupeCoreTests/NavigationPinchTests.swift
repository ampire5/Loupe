import Foundation
import Testing
import LoupeCore

struct NavigationPinchTests {
    @Test func commitsExactlyOnceAtReleaseInEitherDirection() {
        for (magnification, direction) in [(-0.8, NavigationPinch.Direction.inward), (2.0, .outward)] {
            var pinch = NavigationPinch()
            #expect(pinch.update(magnification, began: true, ended: false, cancelled: false) == nil)
            #expect(pinch.isActive)
            #expect(pinch.update(0, began: false, ended: true, cancelled: false) == direction)
            #expect(!pinch.isActive)
            #expect(pinch.update(magnification, began: false, ended: true, cancelled: false) == nil)
            #expect(pinch.update(magnification, began: false, ended: false, cancelled: false) == nil)
        }
    }

    @Test func commitDistanceAndEventPartition() {
        for sign in [-1.0, 1.0] {
            let direction: NavigationPinch.Direction = sign < 0 ? .inward : .outward
            var combined = NavigationPinch()
            let exact = exp2(sign * 0.29) - 1
            #expect(combined.update(exact, began: true, ended: true, cancelled: false) == direction)

            var divided = NavigationPinch()
            let step = exp2(sign * 0.29 / 8) - 1
            for index in 0..<7 {
                #expect(divided.update(step, began: index == 0, ended: false, cancelled: false) == nil)
            }
            #expect(divided.update(step, began: false, ended: true, cancelled: false) == direction)

            let below = exp2(sign * 0.289) - 1
            #expect(combined.update(below, began: true, ended: true, cancelled: false) == nil)
        }
    }

    @Test func reversingUnwindsTravelEvenAfterCrossingTheThreshold() {
        var pinch = NavigationPinch()
        #expect(pinch.update(-0.5, began: true, ended: false, cancelled: false) == nil)
        #expect(pinch.update(1, began: false, ended: false, cancelled: false) == nil)
        #expect(pinch.update(0, began: false, ended: true, cancelled: false) == nil)

        #expect(pinch.update(1, began: true, ended: false, cancelled: false) == nil)
        #expect(pinch.update(-0.75, began: false, ended: true, cancelled: false) == .inward)
    }

    @Test func cancellationAndFreshGesture() {
        var pinch = NavigationPinch()
        #expect(pinch.update(1, began: true, ended: false, cancelled: false) == nil)
        #expect(pinch.update(1, began: false, ended: true, cancelled: true) == nil)
        #expect(!pinch.isActive)
        #expect(pinch.update(-0.5, began: false, ended: true, cancelled: false) == nil)
        #expect(pinch.update(-0.5, began: true, ended: false, cancelled: false) == nil)
        pinch.cancel()
        #expect(!pinch.isActive)
        #expect(pinch.update(0, began: false, ended: true, cancelled: false) == nil)
        #expect(pinch.update(0.5, began: true, ended: true, cancelled: false) == .outward)
    }

    @Test func invalidSamplesDoNotAccumulateAndLifecycleStillCompletes() {
        var pinch = NavigationPinch()
        #expect(pinch.update(.nan, began: true, ended: false, cancelled: false) == nil)
        for value in [Double.infinity, -Double.infinity, -1, -2] {
            #expect(pinch.update(value, began: false, ended: false, cancelled: false) == nil)
        }
        #expect(pinch.isActive)
        #expect(pinch.update(0, began: false, ended: true, cancelled: false) == nil)
        #expect(!pinch.isActive)
        #expect(pinch.update(-0.5, began: true, ended: false, cancelled: false) == nil)
        #expect(pinch.update(.nan, began: false, ended: true, cancelled: false) == .inward)
        #expect(!pinch.isActive)
    }
}
