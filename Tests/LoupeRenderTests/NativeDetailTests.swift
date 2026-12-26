import CoreGraphics
import LoupeCore
import Testing
@testable import LoupeRender

@Suite struct NativeDetailTests {
    @Test func grainAndBlockBoundariesAreNotSharpDetail() {
        func score(_ sample:(Int,Int)->UInt8) -> Double {
            var bytes = [UInt8]()
            for y in 0..<32 {
                for x in 0..<32 {
                    let v = sample(x,y)
                    bytes += [v,v,v,255]
                }
            }
            return bytes.withUnsafeBytes { NativeDetail.strength($0.baseAddress!,side:32,stride:128) }
        }
        var state:UInt32 = 123
        #expect(score { _,_ in
            state = state &* 1664525 &+ 1013904223
            return UInt8(96+(state >> 26))
        } < 0.4)
        #expect(score { x,y in (x/8+y/8)%2 == 0 ? 120 : 142 } < 0.4)
        #expect(score { x,_ in x < 16 ? 60 : 195 } > 0.9)
        #expect(score { _,_ in 120 } > 0.7)
        #expect(score { x,_ in
            if x == 15 { return 30 }
            if x == 16 { return 225 }
            return x < 16 ? 60 : 195
        } < 0.7)
    }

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
