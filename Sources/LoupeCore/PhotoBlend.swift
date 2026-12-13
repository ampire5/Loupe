/// Presentation-time progress for a single photo replacement.
package enum PhotoBlend {
    package static func fraction(elapsedMS: Double, durationMS: Double) -> Double {
        guard durationMS.isFinite, durationMS > 0 else { return 1 }
        guard !elapsedMS.isNaN else { return 0 }
        return min(1, max(0, elapsedMS / durationMS))
    }

    /// The incoming viewport starts just beyond the corresponding edge and ends at its ordinary position.
    package static func slideShift(width: Int, fraction: Double, direction: Int) -> Int {
        guard width > 0, fraction.isFinite, direction != 0 else { return 0 }
        let remaining = 1 - min(1, max(0, fraction))
        if remaining == 1 { return width * direction.signum() }
        return Int((Double(width) * remaining).rounded()) * direction.signum()
    }
}
