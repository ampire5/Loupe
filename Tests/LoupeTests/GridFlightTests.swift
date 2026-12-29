import Testing
@testable import Loupe

struct GridFlightTests {
    @Test func reverseAndResumeStartAtTheVisibleFraction() {
        for p in [0.0, 0.03, 0.33, 0.88, 1.0] {
            for target in [0.0, 1.0] {
                let flight = GridFlight(from: p, to: target)
                #expect(flight.progress(elapsed: -0.01) == p)
                #expect(flight.progress(elapsed: 0) == p)
                #expect(flight.progress(elapsed: 1) == target)
                let frames = (0...45).map { flight.progress(elapsed: Double($0) / 120) }
                #expect(frames.allSatisfy { (0...1).contains($0) })
                #expect(zip(frames, frames.dropFirst()).allSatisfy { target == 1 ? $0 <= $1 : $0 >= $1 })
            }
        }
    }

    @Test func neverReplaysTheFullDurationForASmallReversal() {
        #expect(GridFlight(from: 0.96, to: 1).progress(elapsed: 0.08) == 1)
        #expect(GridFlight(from: 0.04, to: 0).progress(elapsed: 0.08) == 0)
        #expect(GridFlight(from: 0, to: 1).progress(elapsed: 0.145) == 0.5)
    }
}
