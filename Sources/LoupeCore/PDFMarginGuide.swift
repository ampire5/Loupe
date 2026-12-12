import Foundation

package enum PDFMarginGuide {
    package static let fullPage = CGRect(x: 0, y: 0, width: 1, height: 1)

    /// Bounds use the upright image's top-left normalized crop coordinates.
    package static func enclosing(current: CGRect, similar: [CGRect]) -> CGRect {
        guard isValid(current) else { return fullPage }
        var result = current
        for neighbor in similar {
            guard isValid(neighbor) else { return fullPage }
            result = result.union(neighbor)
        }
        return result
    }

    private static func isValid(_ rect: CGRect) -> Bool {
        !rect.isEmpty && rect.origin.x.isFinite && rect.origin.y.isFinite &&
            rect.size.width.isFinite && rect.size.height.isFinite &&
            rect.size.width > 0 && rect.size.height > 0 && fullPage.contains(rect)
    }

    package struct Sample: Sendable {
        package let bounds: CGRect
        let repeatedBands: Bool

        package static let fullPage = Self(bounds: PDFMarginGuide.fullPage, repeatedBands: false)

        package func isSimilar(to other: Self) -> Bool {
            guard repeatedBands, other.repeatedBands else { return false }
            // Compare each side against the current page. An outlying page number or shifted scan
            // stays in its own fit without widening the text on adjacent pages.
            let tolerance: CGFloat = 0.06
            return abs(bounds.minX - other.bounds.minX) <= tolerance &&
                abs(bounds.maxX - other.bounds.maxX) <= tolerance &&
                abs(bounds.minY - other.bounds.minY) <= tolerance &&
                abs(bounds.maxY - other.bounds.maxY) <= tolerance
        }
    }
}
