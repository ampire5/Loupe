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
        let box = page.getBoxRect(.cropBox).intersection(page.getBoxRect(.mediaBox))
        guard !box.isEmpty, box.width.isFinite, box.height.isFinite else { throw DecodeError.unreadable }
        let rotated = page.rotationAngle % 180 != 0
        let longest = max(box.width, box.height)
        let width = max(1, Int(((rotated ? box.height : box.width) / longest * CGFloat(maxSide)).rounded()))
        let height = max(1, Int(((rotated ? box.width : box.height) / longest * CGFloat(maxSide)).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw DecodeError.unreadable }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(rect)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: rect, rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        guard let image = context.makeImage() else { throw DecodeError.unreadable }
        var info = ImageInfo(pixelSize: PixelSize(width: width, height: height), typeIdentifier: "com.adobe.pdf",
                             isProgressive: false, fileSize: fileSize, colorSpaceName: nil)
        info.facts = FileFacts()
        return (try ThumbnailEncoding.current.encode(image), info)
    }
}
