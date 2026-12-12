import CoreGraphics
import Foundation
import Testing
@testable import LoupeCore

struct PDFMarginGuideTests {
    @Test func preserveInk() {
        let current = CGRect(x: 0.12, y: 0.08, width: 0.74, height: 0.83)
        let neighbor = CGRect(x: 0.10, y: 0.09, width: 0.74, height: 0.85)
        let guide = PDFMarginGuide.enclosing(current: current, similar: [neighbor])

        #expect(guide.contains(current))
        #expect(guide.contains(neighbor))
        #expect(guide == current.union(neighbor))
        #expect(PDFMarginGuide.enclosing(current: neighbor, similar: [current]) == guide)
    }

    @Test func uncertainBoundsUseTheWholeCropBox() {
        let current = CGRect(x: 0.12, y: 0.08, width: 0.74, height: 0.83)
        #expect(PDFMarginGuide.enclosing(current: .null, similar: [current]) == PDFMarginGuide.fullPage)
        #expect(PDFMarginGuide.enclosing(current: current, similar: [.infinite]) == PDFMarginGuide.fullPage)
        #expect(PDFMarginGuide.enclosing(current: current, similar: []) == current)
    }

    @Test(arguments: [false, true])
    func thinMarginalInkSurvivesOnLightAndDarkPaper(_ dark: Bool) throws {
        let image = try scan(dark: dark) { draw in
            text(draw, left: 47)
            draw(CGRect(x: 443, y: 12, width: 2, height: 1))
            draw(CGRect(x: 51, y: 57, width: 68, height: 1))
        }
        let bounds = PDFFile.contentBounds(image)
        #expect(bounds.contains(CGPoint(x: 444.0 / 450, y: 562.0 / 574)))
        #expect(bounds.contains(CGPoint(x: 51.0 / 450, y: 517.0 / 574)))
        #expect(bounds.minX > 0.08)
        #expect(bounds.minY > 0.06)
    }

    @Test func paleMarginPatchExtendsTheGuide() throws {
        let image = try scan(width: 512, height: 512, paper: 1) { context in
            context.setFillColor(gray: 0, alpha: 1)
            for y in stride(from: 105, through: 407, by: 13) {
                context.fill(CGRect(x: 103, y: y, width: 304, height: 4))
            }
            let pale = 251.0 / 255
            context.setFillColor(red: pale, green: pale, blue: pale, alpha: 1)
            context.fill(CGRect(x: 4, y: 412, width: 32, height: 80))
        }
        let bounds = PDFFile.contentBounds(image)
        #expect(bounds.contains(CGPoint(x: 4.5 / 512, y: 20.5 / 512)))
        #expect(bounds.maxX < 0.9)
    }

    @Test func sourcePixelChecksKeepSubsampledRules() throws {
        for x in [40, 41, 43] {
            let image = try scan(width: 2048, height: 2048, paper: 1) { context in
                context.setFillColor(gray: 0, alpha: 1)
                for y in stride(from: 425, through: 1640, by: 41) {
                    context.fill(CGRect(x: 408, y: y, width: 1232, height: 9))
                }
                context.fill(CGRect(x: x, y: 775, width: 1, height: 600))
                context.fill(CGRect(x: 715, y: x, width: 620, height: 1))
            }
            let bounds = PDFFile.contentBounds(image)
            #expect(bounds.contains(CGPoint(x: (CGFloat(x) + 0.5) / 2048, y: 0.5)))
            #expect(bounds.contains(CGPoint(x: 0.5, y: (2047.5 - CGFloat(x)) / 2048)))
            #expect(bounds.maxX < 0.9)
            #expect(bounds.minY > 0.1)
        }
    }

    @Test func widePDFKeepsInkLostByTheBackingRender() throws {
        let bytes = NSMutableData()
        let consumer = try #require(CGDataConsumer(data: bytes as CFMutableData))
        var media = CGRect(x: 0, y: 0, width: 8192, height: 8192)
        let context = try #require(CGContext(consumer: consumer, mediaBox: &media, nil))
        context.beginPDFPage(nil)
        context.interpolationQuality = .none
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(media)
        context.setFillColor(gray: 0, alpha: 1)
        for y in stride(from: 1800, through: 6600, by: 140) {
            context.fill(CGRect(x: 1640, y: y, width: 4900, height: 44))
        }
        let rule = Data([0] + [UInt8](repeating: 255, count: 15))
        let provider = try #require(CGDataProvider(data: rule as CFData))
        let image = try #require(CGImage(width: 16, height: 1, bitsPerComponent: 8, bitsPerPixel: 8,
                                       bytesPerRow: 16, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [],
                                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        context.draw(image, in: CGRect(x: 160, y: 3000, width: 16, height: 2200))
        context.endPDFPage()
        context.closePDF()
        let source = try #require(CGDataProvider(data: bytes as CFData))
        let document = try #require(CGPDFDocument(source))
        let page = try #require(document.page(at: 1))
        let preview = try PDFFile.raster(page, maxSide: PDFFile.maximumMarginSampleSide)
        let mark = CGPoint(x: 160.5 / 8192, y: 0.5)
        #expect(!PDFFile.contentBounds(preview).contains(mark))
        #expect(PDFFile.marginSample(on: page, preview: preview, rotation: 0).bounds == PDFMarginGuide.fullPage)
    }

    @Test func ordinaryVectorPDFKeepsItsOwnFit() throws {
        let bytes = NSMutableData()
        let consumer = try #require(CGDataConsumer(data: bytes as CFMutableData))
        var media = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try #require(CGContext(consumer: consumer, mediaBox: &media, nil))
        context.beginPDFPage(nil)
        context.setFillColor(gray: 0, alpha: 1)
        for y in stride(from: 150, through: 650, by: 18) {
            context.fill(CGRect(x: 94, y: y, width: 424, height: 5))
        }
        context.endPDFPage()
        context.closePDF()
        let source = try #require(CGDataProvider(data: bytes as CFData))
        let document = try #require(CGPDFDocument(source))
        let page = try #require(document.page(at: 1))
        let preview = try PDFFile.raster(page, maxSide: PDFFile.maximumMarginSampleSide)
        let result = PDFFile.marginSample(on: page, preview: preview, rotation: 0)
        #expect(result.bounds == PDFFile.contentBounds(preview))
        #expect(result.bounds.minX > 0.1)
        #expect(!result.repeatedBands)
    }

    @Test func alignedLetterScanChecksNativePixelsBeforeTrimming() throws {
        let width = 4096, height = 2048
        var pixels = Data(repeating: 255, count: width * height)
        pixels.withUnsafeMutableBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for y in 440..<1630 where y % 35 < 7 {
                for x in 600..<2500 { bytes[y * width + x] = 0 }
            }
            for y in 810..<1350 { bytes[y * width + 41] = 0 }
        }
        let document = try scanPDF(pixels: pixels, width: width, height: height)
        let page = try #require(document.page(at: 1))
        let preview = try PDFFile.raster(page, maxSide: PDFFile.maximumMarginSampleSide)
        let mark = CGPoint(x: 41.5 / CGFloat(width), y: 0.5)
        #expect(!PDFFile.contentBounds(preview).contains(mark))
        let result = PDFFile.marginSample(on: page, preview: preview, rotation: 0)
        #expect(result.bounds.contains(mark))
        #expect(result.bounds.maxX < 0.85)
        #expect(result.bounds.minY > 0.15)
    }

    /// Keep the PDF drawing operations exact so this really exercises the aligned scan route.
    private func scanPDF(pixels: Data, width: Int, height: Int) throws -> CGPDFDocument {
        let drawing = "q 612 0 0 792 0 0 cm /Scan Do Q"
        let objects = [
            Data("<< /Type /Catalog /Pages 2 0 R >>".utf8),
            Data("<< /Type /Pages /Count 1 /Kids [3 0 R] >>".utf8),
            Data(("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R "
                  + "/Resources << /XObject << /Scan 5 0 R >> >> >>").utf8),
            Data("<< /Length \(drawing.utf8.count) >>\nstream\n\(drawing)\nendstream".utf8),
            Data(("<< /Type /XObject /Subtype /Image /ColorSpace /DeviceGray /BitsPerComponent 8 "
                  + "/Width \(width) /Height \(height) /Length \(pixels.count) >>\nstream\n").utf8)
                + pixels + Data("\nendstream".utf8)
        ]
        var pdf = Data("%PDF-1.6\n".utf8)
        var offsets = [0]
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.count)
            pdf.append(Data("\(index + 1) 0 obj\n".utf8))
            pdf.append(object)
            pdf.append(Data("\nendobj\n".utf8))
        }
        let crossReference = pdf.count
        pdf.append(Data("xref\n0 \(offsets.count)\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() {
            pdf.append(Data(String(format: "%010d 00000 n \n", offset).utf8))
        }
        pdf.append(Data("trailer\n<< /Size \(offsets.count) /Root 1 0 R >>\nstartxref\n\(crossReference)\n%%EOF\n".utf8))
        let source = try #require(CGDataProvider(data: pdf as CFData))
        return try #require(CGPDFDocument(source))
    }

    @Test func sparseMarksAndAmbiguousPaperFallBackToFullPage() throws {
        let sparse = try scan { $0(CGRect(x: 380, y: 15, width: 10, height: 4)) }
        let border = try scan { $0(CGRect(x: 0, y: 0, width: 450, height: 574)) }
        #expect(PDFFile.contentBounds(sparse) == PDFMarginGuide.fullPage)
        #expect(PDFFile.contentBounds(border) == PDFMarginGuide.fullPage)
    }

    @Test func similarTextCanShareBoundsAcrossDifferentPaperColors() throws {
        let first = try scan { text($0, left: 48) }
        let second = try scan(dark: true) { text($0, left: 52) }
        let current = PDFFile.marginSample(first, verticalTextBands: false)
        let nearby = PDFFile.marginSample(second, verticalTextBands: false)
        #expect(current.isSimilar(to: nearby))
        #expect(nearby.isSimilar(to: current))
    }

    @Test func diagramWithSimilarOutlineAndOutlyingInkDoNotGuideText() throws {
        let first = try scan { text($0, left: 48) }
        let diagram = try scan { $0(CGRect(x: 48, y: 79, width: 326, height: 430)) }
        let marginNote = try scan { draw in
            text(draw, left: 48)
            draw(CGRect(x: 435, y: 14, width: 9, height: 4))
        }
        let current = PDFFile.marginSample(first, verticalTextBands: false)
        #expect(!current.isSimilar(to: PDFFile.marginSample(diagram, verticalTextBands: false)))
        #expect(!current.isSimilar(to: PDFFile.marginSample(marginNote, verticalTextBands: false)))
    }

    private func scan(dark: Bool = false, draw: ((CGRect) -> Void) -> Void) throws -> CGImage {
        try scan(width: 450, height: 574, paper: dark ? 0.11 : 0.96) { context in
            context.setFillColor(gray: dark ? 0.90 : 0.13, alpha: 1)
            draw { context.fill($0) }
        }
    }

    private func scan(width: Int, height: Int, paper: CGFloat, draw: (CGContext) -> Void) throws -> CGImage {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: paper, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        draw(context)
        return try #require(context.makeImage())
    }

    private func text(_ draw: (CGRect) -> Void, left: Int) {
        for y in stride(from: 79, through: 505, by: 11) {
            draw(CGRect(x: left, y: y, width: 326, height: 3))
        }
    }
}
