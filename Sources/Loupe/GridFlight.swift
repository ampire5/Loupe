/// Unit progress goes from the grid (0) to the viewer (1). Reverse from
/// the last presented fraction, including a partially completed return.
struct GridFlight: Sendable {
    let from: Double
    let to: Double

    func progress(elapsed: Double) -> Double {
        let duration = max(0.06, (to == 1 ? 0.29 : 0.26) * abs(to - from).squareRoot())
        guard elapsed > 0 else { return from }
        guard elapsed < duration else { return to }
        let t = elapsed / duration
        return from + (to - from) * (t * t * (3 - 2 * t))
    }
}
