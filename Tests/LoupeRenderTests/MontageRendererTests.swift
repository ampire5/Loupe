import CoreGraphics
import LoupeCore
import Metal
import Testing
@testable import LoupeRender

@Suite struct MontageRendererTests {
    @Test func distinctCropsShareOnePyramidAndFeatherTheirSeam() async throws {
        let image = try await TiledImage.make(from: TestImages.synthetic(120, 60) { x, _ in
            x < 60 ? (0, 0, 255, 255) : (255, 0, 0, 255)
        })
        let panels = [
            MontageTile(rect: CGRect(x: 0, y: 0, width: 50, height: 50),
                        source: CGRect(x: 0.08, y: 0.1, width: 0.33, height: 0.66)),
            MontageTile(rect: CGRect(x: 50, y: 0, width: 50, height: 50),
                        source: CGRect(x: 0.58, y: 0.1, width: 0.33, height: 0.66))
        ]
        let hard = try await render(image, panels: panels, softness: 0)
        let soft = try await render(image, panels: panels, softness: 10)
        // Red and blue keep their channels away from the seam. At the seam both contribute.
        let left = 25 * 100 * 4 + 10 * 4, right = 25 * 100 * 4 + 90 * 4
        let seam = 25 * 100 * 4 + 50 * 4
        #expect(hard[left + 2] == 255 && hard[left] == 0)
        #expect(hard[right] == 255 && hard[right + 2] == 0)
        #expect(hard[seam] == 255 && hard[seam + 2] == 0)
        #expect(soft[seam] > 100 && soft[seam + 2] > 100)
        #expect(soft[seam + 3] == 255)
    }

    @Test func fivePanelsCoverTheDrawableAndUseTheSameImage() async throws {
        let image = try await TiledImage.make(from: TestImages.synthetic(200, 100) {x, _ in
            (UInt8(x), 60, 120, 255)
        })
        let panels = (0..<5).map { i in
            MontageTile(rect: CGRect(x: CGFloat(i) * 20, y: 0, width: 20, height: 50),
                        source: CGRect(x: CGFloat(i) * 0.18, y: 0, width: 0.14, height: 0.75))
        }
        let bytes = try await render(image, panels: panels, softness: 7, curved: true)
        for x in 0..<100 {
            #expect(bytes[(25 * 100 + x) * 4 + 3] == 255)
            #expect(bytes[(25 * 100 + x) * 4 + 2] > 100)
        }
        #expect(bytes[(25 * 100 + 90) * 4] > bytes[(25 * 100 + 10) * 4])
    }

    @Test func sharpMarginsAndInteriorFoldsPreserveColorAndLeaveOtherPanelsAlone() async throws {
        let image = try await TiledImage.make(from: TestImages.synthetic(50,50) { x,y in
            (UInt8(x*4), UInt8(y*4), 220, 255)
        })
        let panels = [0,50].map { x in
            MontageTile(rect:CGRect(x:x,y:0,width:50,height:50), source:CGRect(x:0,y:0,width:1,height:1))
        }
        let plain = try await render(image,panels:panels,softness:0)
        let quad = try await render(image,panels:panels,softness:0,fold:.quad)
        let landed = try await render(image,panels:panels,softness:0,fold:.quad,opacity:0)
        #expect(landed == plain)
        let auto = try await render(image,panels:panels,softness:0,fold:.subject(vertical:true,position:0.6,keepLow:true))
        let reverse = try await render(image,panels:panels,softness:0,fold:.subject(vertical:false,position:0.4,keepLow:false))
        func pixel(_ bytes:[UInt8], _ x:Int, _ y:Int) -> [UInt8] {
            let i = 4*(100*y+x)
            return Array(bytes[i..<(i+4)])
        }
        #expect(pixel(quad,42,38) == pixel(plain,7,11))
        #expect(pixel(quad,92,38) == pixel(plain,92,38))
        #expect(pixel(auto,42,38) == pixel(plain,17,38))
        #expect(pixel(reverse,42,8) == pixel(plain,42,31))
        var shifted = panels
        shifted[0] = MontageTile(rect:panels[0].rect,source:CGRect(x:-0.5,y:0,width:1,height:1))
        let soft = try await render(image,panels:shifted,softness:0)
        let sharp = try await render(image,panels:shifted,softness:0,sharp:true)
        #expect(pixel(sharp,2,20) == pixel(plain,22,20))
        #expect(pixel(soft,2,20) != pixel(sharp,2,20))
        #expect(pixel(soft,40,20) == pixel(sharp,40,20))
        let single = try await render(image,panels:[panels[0]],softness:0,sharp:true,fold:.quad)
        #expect(pixel(single,42,38) == pixel(plain,42,38))
    }

    private func render(_ image: TiledImage, panels: [MontageTile], softness: Double,
                        curved: Bool = false, sharp: Bool = false, fold: MontageFold = .none, opacity: Float = 1) async throws -> [UInt8] {
        let context = MetalContext.shared
        let target = TestImages.renderTarget(100, 50)
        await withCheckedContinuation { continuation in
            context.prepareMontagePipelines(pixelFormat: target.pixelFormat) {
                continuation.resume()
            }
        }
        let renderer = TileRenderer(context: context, pixelFormat: target.pixelFormat)
        let commands = try #require(context.queue.makeCommandBuffer())
        let levels = try #require(renderer.encodeMontage(image: image, orientation: .up, panels: panels,
                                                           softness: softness, curved: curved, sharpReflections: sharp, fold: fold, foldOpacity: opacity,
                                                           into: commands, target: target))
        #expect(levels.count == panels.count)
        commands.commit()
        return try await TestImages.readTexture(target)
    }
}
