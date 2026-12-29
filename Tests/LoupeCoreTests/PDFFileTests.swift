import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import LoupeCore

struct PDFFileTests {
    @Test func independentDocumentsShareAFolderWithPhotos() {
        let a = URL(fileURLWithPath: "/books/a.PDF", isDirectory: false)
        let b = URL(fileURLWithPath: "/books/b.pdf", isDirectory: false)
        let photo = URL(fileURLWithPath: "/books/cover.jpg", isDirectory: false)
        #expect(OpenRouter.firstPerFolder([.file(a), .file(b), .file(photo), .file(a)]) == [.file(a), .file(b), .file(photo)])
        let tab = TabFacts(tab: 1, window: 2, current: a, folder: OpenRouter.folder(of: a), stashGallery: nil, lastActive: 1)
        #expect(OpenRouter.route(.file(a), tabs: [tab], front: 1, openIn: .tab) == .focus(tab: 1, open: nil))
        #expect(OpenRouter.route(.file(b), tabs: [tab], front: 1, openIn: .tab) == .newTab(besideTab: 1))
        #expect(Playlist(files: [a, b, photo], current: photo).files == [photo])
        #expect(!PDFFile.matches(URL(fileURLWithPath: "/books/a.pdf", isDirectory: true)))
    }

    @Test func fileViewListsPDFAndDrawsFirstPageOnly() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Book.PDF")
        var box = CGRect(x: 0, y: 0, width: 200, height: 400)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.fill(box)
        context.endPDFPage()
        context.closePDF()
        for entries in [try BrowserListingSource.names(folder, archives: false, stat: true),
                        try BrowserListingSource.full(folder, archives: false)] {
            #expect(entries.count == 1)
            #expect(entries.first?.badge == "PDF")
            #expect((entries.first?.size ?? 0) > 0)
        }
        let (data, info) = try PDFFile.cover(url, maxSide: 128, fileSize: 123)
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let cover = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(cover.width == 64 && cover.height == 128)
        #expect(info.fileSize == 123 && info.typeIdentifier == "com.adobe.pdf")
        try Data("invalid".utf8).write(to: url, options: .atomic)
        #expect(throws: DecodeError.self) { try PDFFile.cover(url, maxSide: 128, fileSize: 7) }
    }
}

@Test func pageContentInsetsUseInkAndLeaveBlankPaperAlone() throws {
    let c = try #require(CGContext(data: nil, width: 400, height: 500, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    c.setFillColor(gray: 1, alpha: 1)
    c.fill(CGRect(x: 0, y: 0, width: 400, height: 500))
    let blank = try #require(c.makeImage())
    #expect(PDFFile.contentBounds(blank) == CGRect(x: 0, y: 0, width: 1, height: 1))
    c.setFillColor(gray: 0, alpha: 1)
    c.fill(CGRect(x: 40, y: 50, width: 300, height: 375))
    let image = try #require(c.makeImage())
    let rect = PDFFile.contentBounds(image)
    #expect(abs(rect.minX - 0.1) < 0.01)
    #expect(abs(rect.minY - 0.15) < 0.01)
    #expect(abs(rect.maxX - 0.85) < 0.01)
    #expect(abs(rect.maxY - 0.9) < 0.01)
}

@Test func wholePageRasterEnlargesContentWithThePaper() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).pdf")
    defer { try? FileManager.default.removeItem(at: url) }
    var box = CGRect(x: 0, y: 0, width: 100, height: 150)
    let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
    context.beginPDFPage(nil)
    context.fill(box.insetBy(dx: 10, dy: 15))
    context.endPDFPage()
    context.closePDF()
    let doc = try #require(CGPDFDocument(url as CFURL))
    let page = try #require(doc.page(at: 1))
    let image = try PDFFile.raster(page, maxSide: 600, display: CGColorSpaceCreateDeviceRGB())
    let content = PDFFile.contentBounds(image)
    #expect(abs(content.width - 0.8) < 0.025)
    #expect(abs(content.height - 0.8) < 0.025)
}
