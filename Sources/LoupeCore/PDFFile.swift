import CoreGraphics
import Foundation
import HomeScreenModel

public enum PDFFile {
    public static func matches(_ url: URL) -> Bool {
        url.isFileURL && !url.hasDirectoryPath && url.pathExtension.lowercased() == "pdf"
    }

    /// Draw just the first crop box at card resolution on the thumbnail worker.
    static func cover(_ url: URL, maxSide: Int, fileSize: Int) throws -> (Data, ImageInfo) {
        guard maxSide > 0, let document = CGPDFDocument(url as CFURL), document.isUnlocked,
              let page = document.page(at: 1) else { throw DecodeError.unreadable }
        let image = try raster(page, maxSide: maxSide)
        var info = ImageInfo(pixelSize: PixelSize(width: image.width, height: image.height), typeIdentifier: "com.adobe.pdf",
                             isProgressive: false, fileSize: fileSize, colorSpaceName: nil)
        info.facts = FileFacts()
        return (try ThumbnailEncoding.current.encode(image), info)
    }

    public static func raster(_ page: CGPDFPage, maxSide: Int, display: CGColorSpace? = nil, rotation: Int? = nil) throws -> CGImage {
        guard maxSide > 0 else { throw DecodeError.unreadable }
        let box = page.getBoxRect(.cropBox).intersection(page.getBoxRect(.mediaBox))
        guard !box.isEmpty, box.width.isFinite, box.height.isFinite else { throw DecodeError.unreadable }
        let angle = rotation ?? Int(page.rotationAngle)
        let rotated = angle % 180 != 0
        let longest = max(box.width, box.height)
        let width = max(1, Int(((rotated ? box.height : box.width) / longest * CGFloat(maxSide)).rounded()))
        let height = max(1, Int(((rotated ? box.width : box.height) / longest * CGFloat(maxSide)).rounded()))
        // Match the compositor's pixel layout and profile on the worker to avoid a conversion at commit.
        let format = display == nil ? CGImageAlphaInfo.noneSkipLast.rawValue
            : CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: display ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: format) else { throw DecodeError.unreadable }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(rect)
        // getDrawingTransform can center at 1:1 when the destination is larger than the page.
        let size = rotated ? CGSize(width: box.height, height: box.width) : box.size
        context.scaleBy(x: rect.width / size.width, y: rect.height / size.height)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size),
                                                     rotate: Int32(angle) - page.rotationAngle, preserveAspectRatio: true))
        context.drawPDFPage(page)
        guard let image = context.makeImage() else { throw DecodeError.unreadable }
        return image
    }

    /// Top-left normalized bounds. Ignore uniform paper or scan borders, leaving a safety inset.
    public static func contentBounds(_ image: CGImage) -> CGRect {
        let full = CGRect(x: 0, y: 0, width: 1, height: 1)
        let w = min(512, image.width), h = min(512, image.height)
        guard w >= 16, h >= 16,
              let gray = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                   space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
              let data = gray.data?.assumingMemoryBound(to: UInt8.self) else { return full }
        gray.interpolationQuality = .low
        gray.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        func inset(_ start: Int, _ step: Int, _ count: Int, _ stride: Int, _ length: Int) -> CGFloat {
            for line in 0..<(count / 4) {
                let base = start + step * line
                let paper = Int(data[base + length / 2 * stride])
                var deviations = 0
                for i in 0..<length where abs(Int(data[base + i * stride]) - paper) > 16 {
                    deviations += 1
                    if deviations >= 3 { return CGFloat(max(0, line - 3)) / CGFloat(count) }
                }
            }
            return 0
        }
        let left = inset(0, 1, w, w, h), right = inset(w - 1, -1, w, w, h)
        let top = inset(0, w, h, 1, w), bottom = inset((h - 1) * w, -w, h, 1, w)
        return CGRect(x: left, y: top, width: 1 - left - right, height: 1 - top - bottom)
    }
}
