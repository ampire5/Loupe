import CoreGraphics
import Foundation
import ImageIO

/// A small, full-bleed mosaic for native folder covers. The input order is preserved.
/// Every candidate tiles the entire available rectangle and keeps each row or column
/// proportional to the intrinsic image shapes. Select the arrangement with the
/// least cropping, giving vertical cropping extra cost.
public enum AdaptiveFolderCover {
    public static func cells(aspects: [CGFloat], in bounds: CGRect) -> [CGRect] {
        let ratios = aspects.prefix(4).map { $0.isFinite && $0 > 0 ? $0 : 1 }
        guard !ratios.isEmpty, bounds.width > 0, bounds.height > 0 else { return [] }
        var best: [CGRect] = []
        var bestCost = CGFloat.infinity
        for transposed in [false, true] {
            let shapes = transposed ? ratios.map { 1 / $0 } : ratios
            let width = transposed ? bounds.height : bounds.width
            let height = transposed ? bounds.width : bounds.height
            // At most eight contiguous partitions of four samples.
            for partition in 0..<(1 << (shapes.count - 1)) {
                var rows: [[CGFloat]] = [[]]
                for (index, shape) in shapes.enumerated() {
                    rows[rows.count - 1].append(shape)
                    if partition & (1 << index) != 0 { rows.append([]) }
                }
                let sums = rows.map { $0.reduce(0, +) }
                let totalHeight = sums.reduce(CGFloat.zero) { $0 + 1 / $1 }
                var y: CGFloat = 0
                var cells: [CGRect] = []
                for (row, sum) in zip(rows, sums) {
                    let rowHeight = height / (sum * totalHeight)
                    var x: CGFloat = 0
                    for shape in row {
                        let cellWidth = width * shape / sum
                        let rect = transposed
                            ? CGRect(x: y, y: x, width: rowHeight, height: cellWidth)
                            : CGRect(x: x, y: y, width: cellWidth, height: rowHeight)
                        cells.append(rect.offsetBy(dx: bounds.minX, dy: bounds.minY))
                        x += cellWidth
                    }
                    y += rowHeight
                }
                let cost = zip(cells, ratios).reduce(CGFloat.zero) { cost, pair in
                    let (cell, ratio) = pair
                    let mismatch = cell.width / cell.height / ratio
                    let crop = 1 - min(mismatch, 1 / mismatch)
                    return cost + crop * crop * (mismatch > 1 ? 2 : 1)
                }
                if cost < bestCost { best = cells; bestCost = cost }
            }
        }
        return best
    }

    public static func aspect(ofJPEG data: Data) -> CGFloat {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              height.doubleValue > 0 else { return 1 }
        return CGFloat(width.doubleValue / height.doubleValue)
    }

    // Keep the primary (selected) photo. Extra images must improve the
    // crop enough to justify the smaller subjects in a compact tab.
    public static func tabIndices(aspects: [CGFloat], size: CGSize) -> [Int] {
        let values = Array(aspects.prefix(4))
        guard !values.isEmpty, size.width > 0, size.height > 0 else { return [] }
        var best = [0], score = CGFloat.infinity
        for mask in stride(from: 1, to: 1 << values.count, by: 2) {
            let indices = values.indices.filter { mask & (1 << $0) != 0 }
            // A short, wide tab can fit all four portraits in one row.
            let ratios = indices.map { values[$0] }
            let slots = cells(aspects: ratios, in: CGRect(origin: .zero, size: size))
            var loss = CGFloat(indices.count-1) * 0.065
            for (slot, ratio) in zip(slots, ratios) {
                let relative = slot.width / slot.height / ratio
                loss += (1 - min(relative, 1 / relative)) * (relative > 1 ? 1.6 : 1) / CGFloat(indices.count)
            }
            if loss < score { best = indices; score = loss }
        }
        return best
    }

    public static func tab(_ images: [CGImage], size: CGSize) -> CGImage? {
        let ratios = images.map { CGFloat($0.width) / CGFloat($0.height) }
        return make(tabIndices(aspects: ratios, size: size).map { images[$0] }, size: size)
    }

    public static func make(_ images: [CGImage], size: CGSize, scale: CGFloat = 1) -> CGImage? {
        guard !images.isEmpty, size.width >= 1, size.height >= 1, scale > 0 else { return nil }
        let width = Int((size.width * scale).rounded())
        let height = Int((size.height * scale).rounded())
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let slots = cells(aspects: images.map { CGFloat($0.width) / CGFloat($0.height) }, in: bounds)
        context.interpolationQuality = .high
        for (image, slot) in zip(images, slots) {
            // Round shared boundaries to pixels to avoid hairline gaps.
            let rect = CGRect(x: slot.minX.rounded(), y: (bounds.height - slot.maxY).rounded(),
                              width: slot.maxX.rounded() - slot.minX.rounded(),
                              height: slot.maxY.rounded() - slot.minY.rounded())
            let factor = max(rect.width / CGFloat(image.width), rect.height / CGFloat(image.height))
            let drawn = CGSize(width: CGFloat(image.width) * factor, height: CGFloat(image.height) * factor)
            context.saveGState()
            context.clip(to: rect)
            context.draw(image, in: CGRect(x: rect.midX - drawn.width / 2, y: rect.midY - drawn.height / 2,
                                           width: drawn.width, height: drawn.height))
            context.restoreGState()
        }
        return context.makeImage()
    }
}
