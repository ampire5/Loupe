#if DEBUG
import AppKit
import LoupeCore
import LoupeRender
import Testing
@testable import Loupe

@MainActor struct StoryLoadingTests {
    @Test func profileAndPanels() async throws {
        _ = NSApplication.shared
        let thumbs = ThumbnailStore(directory:nil,reader:FileReader(threads:1),thumbSize:320,limitBytes:0)
        let session = ViewerSession(cache:ImageCache(loader:MetalPyramidLoader()),thumbnails:thumbs,
                                    positions:FolderPositions(database:nil))
        let view = ViewerView(session:session,resampling:ResampleSettings(config:Config()),directorEnabled:true)
        defer { view.teardown(); session.close() }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:dir) }
        let files = ["first","second","third"].map { dir.appendingPathComponent($0+".png") }
        let ctx = try #require(CGContext(data:nil,width:300,height:200,bitsPerComponent:8,bytesPerRow:0,
                space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue))
        for file in files {
            let out = try #require(CGImageDestinationCreateWithURL(file as CFURL,"public.png" as CFString,1,nil))
            CGImageDestinationAddImage(out,try #require(ctx.makeImage()),nil)
            try #require(CGImageDestinationFinalize(out))
        }
        session.openSource(files,current:files[0])
        view.setPhotoContext(2,remember:false)
        let canvas = try #require(view.subviews.compactMap { $0 as? SequenceLab }.first)
        func drain() async throws {
            // Loading can hand off once to a separate timeline task.
            for _ in 0..<3 { await canvas.auditIndexing?.value }
            try #require(!canvas.auditLoading)
            try #require(canvas.auditIndexing == nil)
            try #require(canvas.review != nil)
        }
        try await drain()
        view.montageOptions.context.toggle()
        try await drain()
        var next = view.montageOptions
        next.context.toggle()
        next.panels = next.panels == 3 ? 2 : 3
        view.montageOptions = next
        try await drain()
        view.montageOptions.panels = 1
        try await drain()
        // An existing lead should be selected synchronously, without another edit.
        session.selectContextLead(1)
        canvas.sync(session.playlist)
        #expect(canvas.auditIndexing == nil)
        let before = canvas.auditPosition
        canvas.step(-1)
        #expect(canvas.auditPosition < before)
        view.montageOptions.context.toggle()
        session.openSource(Array(files.prefix(2)),current:files[0],refreshing:true)
        canvas.sync(session.playlist)
        view.montageOptions.panels = 2
        try await drain()
        let start = canvas.auditPosition
        canvas.step(1)
        #expect(canvas.auditPosition > start)
        view.photoTransitionConfiguration = .init(style:.dissolve,durationMS:500)
        view.wheelStep(down:false,at:10)
        view.wheelStep(down:true,at:10.3)
        #expect(canvas.stepDurationMS == 180)
        view.wheelStep(down:false,at:10.4)
        #expect(canvas.stepDurationMS == 160)
        view.wheelStep(down:true,at:10.5,repeated:true)
        #expect(canvas.stepDurationMS == 0)
        view.wheelStep(down:false,at:12)
        #expect(canvas.stepDurationMS == 500)
        view.debugPerform(.next)
        #expect(canvas.stepDurationMS != nil)
        #expect(!canvas.playing)
    }
}
#endif
