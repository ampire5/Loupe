import CoreGraphics
import LoupeCore
import Testing
@testable import LoupeRender

@Suite struct NativeDetailTests {
    private func score(_ sample:(Int,Int)->UInt8) -> Double {
        var bytes = [UInt8]()
        for y in 0..<32 {
            for x in 0..<32 {
                let v = sample(x,y)
                bytes += [v,v,v,255]
            }
        }
        return bytes.withUnsafeBytes { NativeDetail.strength($0.baseAddress!,side:32,stride:128)?.strength } ?? 0.72
    }

    @Test func enlargedTextureDoesNotEarnNativeZoom() {
        func texture(_ x:Int,_ y:Int) -> Int {
            40 + (x*73 % 109) + (y*37 % 83)
        }
        #expect(score { x,y in UInt8(texture(x,y)) } > 0.7)
        for factor in [2,3,4] {
            #expect(score { x,y in UInt8(texture(x/factor,y/factor)) } < 0.45)
            let interpolated = score { x,y in
                let a = x/factor, b = y/factor, u = x%factor, v = y%factor
                let top = texture(a,b)*(factor-u) + texture(a+1,b)*u
                let bottom = texture(a,b+1)*(factor-u) + texture(a+1,b+1)*u
                return UInt8((top*(factor-v) + bottom*v)/(factor*factor))
            }
            #expect(interpolated < 0.45)
        }
    }

    @Test func broadLowContrastEdgesAreDifferentFromFlatFields() {
        #expect(score { x,y in UInt8(100 + (x+y)/2) } < 0.4)
        #expect(score { x,y in UInt8(100 + (x+y)%2) } > 0.7)
        #expect(score { _,_ in 120 } > 0.7)
    }

    @Test func grainAndBlockBoundariesAreNotSharpDetail() {
        var state:UInt32 = 123
        #expect(score { _,_ in
            state = state &* 1664525 &+ 1013904223
            return UInt8(96+(state >> 26))
        } < 0.4)
        #expect(score { x,y in (x/8+y/8)%2 == 0 ? 120 : 142 } < 0.4)
        #expect(score { x,_ in x < 16 ? 60 : 195 } > 0.9)
        let soft = NativeDetail.Patch(strength:0.1,signal:.soft)
        let sharp = NativeDetail.Patch(strength:1,signal:.clear)
        #expect(NativeDetail.consensus([nil,nil,nil,soft,soft]).signal == .sparse)
        #expect(NativeDetail.consensus([nil,nil,soft,soft,sharp]).signal == .soft)
        #expect(NativeDetail.consensus([nil,nil,soft,sharp,sharp]).signal == .clear)
        #expect(score { x,_ in
            if x == 15 { return 30 }
            if x == 16 { return 225 }
            return x < 16 ? 60 : 195
        } < 0.7)
    }

    @Test func chromaNoiseCannotEarnCleanZoomOnAnInFocusEdge() throws {
        var state:UInt32 = 42
        var bytes = [UInt8]()
        for i in 0..<1024 {
            state = state &* 1664525 &+ 1013904223
            let base:UInt8 = i%32 < 16 ? 80 : 170
            let delta = UInt8(state >> 26)
            bytes += [base+delta,base,base-delta,255]
        }
        let patch = try #require(bytes.withUnsafeBytes { NativeDetail.strength($0.baseAddress!,side:32,stride:128) })
        let result = NativeDetail.consensus(Array(repeating:patch,count:5))
        #expect(result.focus > 0.9)
        #expect(result.cleanliness < 0.4)
        #expect(result.signal == .noise)
    }

    @Test func halfResolutionOnlySuppliesSoftnessWhenRequested() async throws {
        let image = try await TiledImage.make(from:TestImages.synthetic(512,512) { x,_ in
            let v = UInt8(120 + 18*sin(Double(x)*Double.pi/40))
            return (v,v,v,255)
        })
        let size = CGSize(width:1024,height:1024)
        let targets = [CGRect(x:0.2,y:0.2,width:0.6,height:0.6)]
        let probe = NativeDetail()
        let original = await probe.losses(image,native:size,targets:targets)
        #expect(original == nil)
        let reduced = await probe.losses(image,native:size,targets:targets,allowReduced:true)
        #expect(reduced?.first?.signal == .soft)
        #expect(reduced?.first?.sampleScale == 0.5)
        #expect(reduced?.first?.cleanConfidence == 0)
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
        #expect(result[0].loss < result[1].loss)
        image.evict(finerThan:1)
        let missing = await NativeDetail.shared.losses(preview,native:size,targets:boxes)
        #expect(missing == nil)
    }
}
