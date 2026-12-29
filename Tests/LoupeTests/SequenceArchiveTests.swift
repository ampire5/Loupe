#if DEBUG
import AppKit
import ImageIO
import LoupeCore
import LoupeRender
import Testing
@testable import Loupe

struct SequenceArchiveTests {
    @Test func coldZIPPanelReachesRequestedResolution() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:folder) }
        let file = folder.appendingPathComponent("page.png")
        let context = try #require(CGContext(data:nil,width:2400,height:600,bitsPerComponent:8,
            bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue))
        let destination = try #require(CGImageDestinationCreateWithURL(file as CFURL,"public.png" as CFString,1,nil))
        CGImageDestinationAddImage(destination,try #require(context.makeImage()),nil)
        try #require(CGImageDestinationFinalize(destination))
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath:"/usr/bin/zip")
        zip.currentDirectoryURL = folder
        zip.arguments = ["-q","pages.zip","page.png"]
        try zip.run()
        zip.waitUntilExit()
        try #require(zip.terminationStatus == 0)
        let entry = try #require(ArchivePath.url(archive:folder.appendingPathComponent("pages.zip"),entry:"page.png"))
        for url in [file,entry] {
            for edge in [512,2400] {
                let image = await SequenceLab.motionTexture(url,edge:edge)
                #expect(image?.grid.imageSize.width == edge)
            }
        }
        let preview = try #require(await SequenceLab.motionTexture(entry,edge:512))
        let archive = folder.appendingPathComponent("restored.zip")
        let missing = try #require(ArchivePath.url(archive:archive,entry:"page.png"))
        try await checkFallback(missing,preview:preview,restore:nil)
        try await checkFallback(missing,preview:preview,restore:folder.appendingPathComponent("pages.zip"))
    }

    @MainActor private func checkFallback(_ missing:URL,preview:TiledImage,restore:URL?) async throws {
        _ = NSApplication.shared
        let thumbs = ThumbnailStore(directory:nil,reader:FileReader(threads:1),thumbSize:320,limitBytes:0)
        let session = ViewerSession(cache:ImageCache(loader:MetalPyramidLoader()),thumbnails:thumbs,
                                    positions:FolderPositions(database:nil))
        let view = ViewerView(session:session,resampling:ResampleSettings(config:Config()),directorEnabled:true)
        let canvas = SequenceLab(frame:NSRect(x:0,y:0,width:2400,height:600))
        defer { canvas.close(); view.teardown(); session.close() }
        session.resizeViewport(to:canvas.bounds.size)
        let width = try await canvas.auditStagePreview(view,url:missing,preview:preview) {
            #expect(canvas.auditReady)
            if let restore { try FileManager.default.copyItem(at:restore,to:missing.deletingLastPathComponent()) }
        }
        #expect(canvas.auditPending == 0)
        #expect(width == (restore == nil ? 512 : 2400))
        #expect(canvas.auditReady)
        #expect(canvas.auditFrame?.panels.count == 1)
    }
}
#endif
