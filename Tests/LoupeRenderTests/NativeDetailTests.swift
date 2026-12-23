import CoreGraphics
import LoupeCore
import Testing
@testable import LoupeRender

@Suite struct NativeDetailTests {
    @Test func readsAcrossTileBoundariesAndRejectsAnEvictedNativeLevel() async throws {
        let image = try await TiledImage.make(from:TestImages.synthetic(1024,512) { x,_ in
            let ramp = sin(Double(x)*Double.pi/16)
            let v = UInt8(120+90*(x < 512 ? (ramp < 0 ? -1 : 1) : ramp))
            return (v,v,v,255)
        })
        let boxes = [CGRect(x:0.1,y:0.1,width:0.32,height:0.8),CGRect(x:0.55,y:0.1,width:0.4,height:0.8)]
        let size = CGSize(width:1024,height:512)
        let preview = try #require(image.snapshot(maxEdge:512))
        let values = await NativeDetail.shared.losses(preview,native:size,targets:boxes)
        let result = try #require(values)
        #expect(result[0] < result[1])
        image.evict(finerThan:1)
        let missing = await NativeDetail.shared.losses(preview,native:size,targets:boxes)
        #expect(missing == nil)
    }
}
