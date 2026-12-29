import CoreGraphics
import Foundation
import HomeScreenModel

public enum PDFFile {
    public static func matches(_ url: URL) -> Bool {
        url.isFileURL && !url.hasDirectoryPath && url.pathExtension.lowercased() == "pdf"
    }

    /// Draw just the first crop box at card resolution on the thumbnail worker.
    static func cover(_ url: URL, maxSide: Int, fileSize: Int) throws -> (Data, ImageInfo) {
        // Even the header (%PDF-x.y) and EOF marker alone need 13 bytes.
        // CoreGraphics can crash under Rosetta when opening a truncated file.
        guard maxSide > 0, fileSize >= 13,
              let document = CGPDFDocument(url as CFURL), document.isUnlocked,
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

    private enum MarginSource {
        case vector
        case alignedScan(CGSize)
    }

    /// Keep a bounded record of image placement while parsing ordinary page operators.
    private struct ScanPlacement {
        let crop: CGRect
        var transform = CGAffineTransform.identity
        var saved: [CGAffineTransform] = []
        var imageSize: CGSize?
        var usesVectorDrawing = false
        var certain = true
        var operators = 0

        mutating func reject(_ scanner: CGPDFScannerRef) {
            certain = false
            CGPDFScannerStop(scanner)
        }

        mutating func visit(_ scanner: CGPDFScannerRef) -> Bool {
            operators += 1
            guard operators <= 4_096, !Task.isCancelled else {
                reject(scanner)
                return false
            }
            return true
        }

        static func source(on page: CGPDFPage, crop: CGRect) -> MarginSource? {
            guard let table = CGPDFOperatorTableCreate() else { return nil }
            defer { CGPDFOperatorTableRelease(table) }
            CGPDFOperatorTableSetCallback(table, "q") { scanner, info in
                let state = info!.assumingMemoryBound(to: ScanPlacement.self)
                guard state.pointee.visit(scanner) else { return }
                guard state.pointee.saved.count < 16 else { state.pointee.reject(scanner); return }
                state.pointee.saved.append(state.pointee.transform)
            }
            CGPDFOperatorTableSetCallback(table, "Q") { scanner, info in
                let state = info!.assumingMemoryBound(to: ScanPlacement.self)
                guard state.pointee.visit(scanner) else { return }
                guard let restored = state.pointee.saved.popLast() else { state.pointee.reject(scanner); return }
                state.pointee.transform = restored
            }
            CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
                let state = info!.assumingMemoryBound(to: ScanPlacement.self)
                guard state.pointee.visit(scanner) else { return }
                var a: CGFloat = 0, b: CGFloat = 0, c: CGFloat = 0, d: CGFloat = 0, x: CGFloat = 0, y: CGFloat = 0
                guard CGPDFScannerPopNumber(scanner, &y), CGPDFScannerPopNumber(scanner, &x),
                      CGPDFScannerPopNumber(scanner, &d), CGPDFScannerPopNumber(scanner, &c),
                      CGPDFScannerPopNumber(scanner, &b), CGPDFScannerPopNumber(scanner, &a) else {
                    state.pointee.reject(scanner)
                    return
                }
                state.pointee.transform = CGAffineTransform(a: a, b: b, c: c, d: d, tx: x, ty: y)
                    .concatenating(state.pointee.transform)
            }
            CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
                let state = info!.assumingMemoryBound(to: ScanPlacement.self)
                guard state.pointee.visit(scanner) else { return }
                if !state.pointee.readImage(scanner) { state.pointee.reject(scanner) }
            }
            // Inline images and named patterns may draw pixels that a page-sized raster misses.
            CGPDFOperatorTableSetCallback(table, "BI") { scanner, info in
                info!.assumingMemoryBound(to: ScanPlacement.self).pointee.reject(scanner)
            }
            for op in ["scn", "SCN"] {
                CGPDFOperatorTableSetCallback(table, op) { scanner, info in
                    let state = info!.assumingMemoryBound(to: ScanPlacement.self)
                    guard state.pointee.visit(scanner) else { return }
                    var pattern: UnsafePointer<CChar>?
                    if CGPDFScannerPopName(scanner, &pattern) { state.pointee.reject(scanner) }
                }
            }
            for op in ["W", "W*", "S", "s", "f", "F", "f*", "B", "B*", "b", "b*", "sh", "BT"] {
                CGPDFOperatorTableSetCallback(table, op) { scanner, info in
                    let state = info!.assumingMemoryBound(to: ScanPlacement.self)
                    if state.pointee.visit(scanner) { state.pointee.usesVectorDrawing = true }
                }
            }
            CGPDFOperatorTableSetCallback(table, "gs") { scanner, info in
                let state = info!.assumingMemoryBound(to: ScanPlacement.self)
                guard state.pointee.visit(scanner) else { return }
                guard let resource = ScanPlacement.resourceDictionary(scanner, category: "ExtGState"),
                      !CGPDFDictionaryGetObject(resource, "SMask", nil) else {
                    state.pointee.reject(scanner)
                    return
                }
                // A graphics state may blend or transfer the image's samples.
                state.pointee.usesVectorDrawing = true
            }
            CGPDFOperatorTableSetCallback(table, "Tf") { scanner, info in
                let state = info!.assumingMemoryBound(to: ScanPlacement.self)
                guard state.pointee.visit(scanner) else { return }
                var size: CGFloat = 0
                var subtype: UnsafePointer<CChar>?
                guard CGPDFScannerPopNumber(scanner, &size), let font = ScanPlacement.resourceDictionary(scanner, category: "Font"),
                      CGPDFDictionaryGetName(font, "Subtype", &subtype), let subtype, String(cString: subtype) != "Type3" else {
                    state.pointee.reject(scanner)
                    return
                }
            }
            for op in ["w", "J", "j", "M", "d", "ri", "i", "m", "l", "c", "v", "y", "h", "re", "n", "ET",
                       "Tc", "Tw", "Tz", "TL", "Tr", "Ts", "Td", "TD", "Tm", "T*", "Tj", "TJ", "'", #"""#,
                       "CS", "cs", "SC", "sc", "G", "g", "RG", "rg", "K", "k", "MP", "DP", "BMC", "BDC", "EMC", "BX", "EX"] {
                CGPDFOperatorTableSetCallback(table, op) { scanner, info in
                    _ = info!.assumingMemoryBound(to: ScanPlacement.self).pointee.visit(scanner)
                }
            }
            let content = CGPDFContentStreamCreateWithPage(page)
            defer { CGPDFContentStreamRelease(content) }
            var placement = Self(crop: crop)
            return withUnsafeMutablePointer(to: &placement) { state in
                let scanner = CGPDFScannerCreate(content, table, state)
                defer { CGPDFScannerRelease(scanner) }
                guard CGPDFScannerScan(scanner), state.pointee.certain, state.pointee.saved.isEmpty else { return nil }
                guard let size = state.pointee.imageSize else { return .vector }
                return state.pointee.usesVectorDrawing ? nil : .alignedScan(size)
            }
        }

        private static func resourceDictionary(_ scanner: CGPDFScannerRef, category: String) -> CGPDFDictionaryRef? {
            var name: UnsafePointer<CChar>?
            var dictionary: CGPDFDictionaryRef?
            guard CGPDFScannerPopName(scanner, &name), let name,
                  let object = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), category, name),
                  CGPDFObjectGetValue(object, .dictionary, &dictionary) else { return nil }
            return dictionary
        }

        private mutating func readImage(_ scanner: CGPDFScannerRef) -> Bool {
            var name: UnsafePointer<CChar>?
            var stream: CGPDFStreamRef?
            var subtype: UnsafePointer<CChar>?
            var width: CGPDFInteger = 0, height: CGPDFInteger = 0, depth: CGPDFInteger = 0
            var imageMask: CGPDFBoolean = 0
            let expected = CGAffineTransform(a: crop.width, b: 0, c: 0, d: crop.height, tx: crop.minX, ty: crop.minY)
            guard imageSize == nil, transform == expected, CGPDFScannerPopName(scanner, &name), let name,
                  let object = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), "XObject", name),
                  CGPDFObjectGetValue(object, .stream, &stream), let stream,
                  let image = CGPDFStreamGetDictionary(stream),
                  CGPDFDictionaryGetName(image, "Subtype", &subtype), let subtype, String(cString: subtype) == "Image",
                  !CGPDFDictionaryGetObject(image, "SMask", nil), !CGPDFDictionaryGetObject(image, "Mask", nil),
                  !CGPDFDictionaryGetBoolean(image, "ImageMask", &imageMask) || imageMask == 0,
                  !CGPDFDictionaryGetObject(image, "SMaskInData", nil),
                  CGPDFDictionaryGetInteger(image, "BitsPerComponent", &depth), [1, 2, 4, 8].contains(depth),
                  CGPDFDictionaryGetInteger(image, "Width", &width), CGPDFDictionaryGetInteger(image, "Height", &height),
                  width > 0, height > 0 else { return false }
            imageSize = CGSize(width: width, height: height)
            return true
        }
    }

    package static func marginSample(on page: CGPDFPage, preview: CGImage, rotation: Int) -> PDFMarginGuide.Sample {
        let crop = page.getBoxRect(.cropBox)
        let pointLimit = CGFloat(maximumMarginSampleSide)
        guard crop == crop.intersection(page.getBoxRect(.mediaBox)),
              crop.width <= pointLimit, crop.height <= pointLimit,
              let dictionary = page.dictionary,
              !CGPDFDictionaryGetObject(dictionary, "Annots", nil),
              !CGPDFDictionaryGetObject(dictionary, "UserUnit", nil),
              let source = ScanPlacement.source(on: page, crop: crop) else { return .fullPage }
        let turned = rotation % 180 != 0
        guard case let .alignedScan(size) = source else {
            // Keep the existing fit for ordinary vector pages. Only verified scans may guide neighbors.
            let own = marginSample(preview, verticalTextBands: turned)
            return PDFMarginGuide.Sample(bounds: own.bounds, repeatedBands: false)
        }
        // Verify a full-width 300-dpi scan in tiles. The source decode stays bounded relative
        // to the preview's size, and a document cannot make us allocate a larger output raster.
        let sourceLimit = CGFloat(min(4096, 2 * max(preview.width, preview.height)))
        guard size.width <= sourceLimit, size.height <= sourceLimit else { return .fullPage }
        let imageSize = turned ? CGSize(width: size.height, height: size.width) : size
        let pageSize = turned ? CGSize(width: crop.height, height: crop.width) : crop.size
        let drawing = page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: pageSize),
                                               rotate: Int32(rotation) - page.rotationAngle, preserveAspectRatio: true)
        return marginSample(preview, verticalTextBands: turned) { bounds, paper, context in
            verifiedMarginBounds(bounds, width: Int(imageSize.width), height: Int(imageSize.height),
                                 paperRGB: paper, using: context) { tile, target in
                context.saveGState()
                context.clip(to: target)
                let x = -tile.minX, y = target.maxY - imageSize.height + tile.minY
                context.translateBy(x: x, y: y)
                context.scaleBy(x: imageSize.width / pageSize.width, y: imageSize.height / pageSize.height)
                context.concatenate(drawing)
                context.drawPDFPage(page)
                context.restoreGState()
                return true
            }
        }
    }

    /// Top-left normalized bounds, with a safety inset around the detected content.
    public static func contentBounds(_ image: CGImage) -> CGRect {
        marginSample(image, verticalTextBands: false).bounds
    }

    package static let maximumMarginSampleSide = 2048

    static func marginSample(_ image: CGImage, verticalTextBands: Bool,
                             verifySource: ((CGRect, UInt32, CGContext) -> CGRect)? = nil) -> PDFMarginGuide.Sample {
        guard max(image.width, image.height) <= maximumMarginSampleSide else { return .fullPage }
        let w = min(512, image.width), h = min(512, image.height)
        let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)
        guard w >= 16, h >= 16, let space,
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: space, bitmapInfo: format),
              let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return .fullPage }
        context.interpolationQuality = .low
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        // Estimate paper near the crop edges, where even a dense page usually leaves a margin.
        // Test the whole page against that color so a contrasting rule or mark can extend the fit.
        let rim = max(4, min(w, h) / 20)
        var reds = [Int](repeating: 0, count: 256), greens = reds, blues = reds
        var sampled = 0
        for y in stride(from: 0, to: h, by: 4) {
            for x in stride(from: 0, to: w, by: 4) where
                x < rim || x >= w - rim || y < rim || y >= h - rim {
                let pixel = data + (y * w + x) * 4
                reds[Int(pixel[0])] += 1
                greens[Int(pixel[1])] += 1
                blues[Int(pixel[2])] += 1
                sampled += 1
            }
        }
        func median(_ histogram: [Int]) -> Int {
            var count = 0
            for (shade, amount) in histogram.enumerated() {
                count += amount
                if count > sampled / 2 { return shade }
            }
            return 255
        }
        let red = median(reds), green = median(greens), blue = median(blues)
        let rows = verticalTextBands ? w : h, columns = verticalTextBands ? h : w
        let rowStride = verticalTextBands ? 4 : w * 4, columnStride = verticalTextBands ? w * 4 : 4
        var firstRow = rows, lastRow = -1, firstColumn = columns, lastColumn = -1
        var paper = 0, strongInk = 0, bandLength = 0, textBands = 0
        for row in 0..<rows {
            var rowInk = 0
            let rowStart = data + row * rowStride
            for column in 0..<columns {
                let pixel = rowStart + column * columnStride
                let departure = max(abs(Int(pixel[0]) - red), abs(Int(pixel[1]) - green), abs(Int(pixel[2]) - blue))
                if departure != 0 {
                    firstRow = min(firstRow, row)
                    lastRow = row
                    firstColumn = min(firstColumn, column)
                    lastColumn = max(lastColumn, column)
                }
                if departure > 16 { rowInk += 1 } else { paper += 1 }
            }
            strongInk += rowInk
            if rowInk >= max(2, columns / 25) { bandLength += 1 }
            else if bandLength > 0 {
                if bandLength <= max(2, rows / 24) { textBands += 1 }
                bandLength = 0
            }
        }
        guard paper >= w * h / 4, strongInk >= max(12, w * h / 1000),
              lastRow - firstRow >= rows / 3, lastColumn - firstColumn >= columns / 3 else { return .fullPage }

        // Include safety pixels and retain at least the central half on both axes.
        let minX = verticalTextBands ? firstRow : firstColumn, maxX = verticalTextBands ? lastRow : lastColumn
        let minY = verticalTextBands ? firstColumn : firstRow, maxY = verticalTextBands ? lastColumn : lastRow
        let left = min(0.25, CGFloat(max(0, minX - 3)) / CGFloat(w))
        let top = min(0.25, CGFloat(max(0, minY - 3)) / CGFloat(h))
        let right = max(0.75, CGFloat(min(w, maxX + 4)) / CGFloat(w))
        let bottom = max(0.75, CGFloat(min(h, maxY + 4)) / CGFloat(h))
        let estimate = CGRect(x: left, y: top, width: right - left, height: bottom - top)
        let paperRGB = UInt32(red) << 24 | UInt32(green) << 16 | UInt32(blue) << 8
        let bounds: CGRect
        if let verifySource {
            bounds = verifySource(estimate, paperRGB, context)
        } else if w == image.width, h == image.height {
            bounds = estimate
        } else {
            bounds = verifiedMarginBounds(estimate, width: image.width, height: image.height,
                                          paperRGB: paperRGB, using: context) { tile, target in
                guard let image = image.cropping(to: tile) else { return false }
                context.draw(image, in: target)
                return true
            }
        }
        return PDFMarginGuide.Sample(bounds: bounds, repeatedBands: textBands >= 5)
    }

    /// Check only the strips we would remove, at the input raster's resolution. Reuse the
    /// small analysis buffer one tile at a time. Any unexplained pixel keeps that entire side.
    private static func verifiedMarginBounds(_ bounds: CGRect, width w: Int, height h: Int, paperRGB: UInt32,
                                             using context: CGContext, draw: (CGRect, CGRect) -> Bool) -> CGRect {
        guard let pixels = context.data?.assumingMemoryBound(to: UInt32.self) else { return PDFMarginGuide.fullPage }
        context.interpolationQuality = .none
        let mask = UInt32(bigEndian: 0xffffff00), paper = UInt32(bigEndian: paperRGB)
        let rowLength = context.bytesPerRow / MemoryLayout<UInt32>.stride
        func isPaper(x: Int, y: Int, width: Int, height: Int) -> Bool {
            let endX = x + width, endY = y + height
            for top in stride(from: y, to: endY, by: context.height) {
                for left in stride(from: x, to: endX, by: context.width) {
                    if Task.isCancelled { return false }
                    let w = min(context.width, endX - left), h = min(context.height, endY - top)
                    let tile = CGRect(x: left, y: top, width: w, height: h)
                    let target = CGRect(x: 0, y: context.height - h, width: w, height: h)
                    context.fill(target)
                    guard draw(tile, target) else { return false }
                    for row in 0..<h {
                        let start = pixels + row * rowLength
                        for column in 0..<w where start[column] & mask != paper { return false }
                    }
                }
            }
            return true
        }

        let l = Int(ceil(bounds.minX * CGFloat(w))), r = Int(floor(bounds.maxX * CGFloat(w)))
        let t = Int(ceil(bounds.minY * CGFloat(h))), b = Int(floor(bounds.maxY * CGFloat(h)))
        let left = isPaper(x: 0, y: 0, width: l, height: h) ? bounds.minX : 0
        let right = isPaper(x: r, y: 0, width: w - r, height: h) ? bounds.maxX : 1
        let top = isPaper(x: 0, y: 0, width: w, height: t) ? bounds.minY : 0
        let bottom = isPaper(x: 0, y: b, width: w, height: h - b) ? bounds.maxY : 1
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }
}
