import Foundation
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

        // The seam moves from x=50 to x=70. Scaling individual crops would leave it at 50.
        let size = CGSize(width:100,height:50)
        let canvas = ViewTransform(imageSize:size,viewSize:size,mode:.actual(2))
            .panned(by:CGVector(dx:20,dy:0))
        let moved = try await render(image, panels:panels, softness:0, canvas:canvas)
        #expect(moved[seam + 19*4 + 2] == 255)
        #expect(moved[seam + 20*4] == 255)
        let independent = try await render(image, panels:panels, softness:0, panelImages:[image,image], canvas:canvas)
        #expect(independent[seam + 19*4 + 2] == 255)
        #expect(independent[seam + 20*4] == 255)
    }

    @Test func detectionsPreserveImageOrientation() async throws {
        let image = try await TiledImage.make(from:TestImages.synthetic(100,50) { x,_ in
            x < 50 ? (0,0,255,255) : (255,0,0,255)
        })
        let unit = CGRect(x:0,y:0,width:1,height:1)
        let tile = MontageTile(rect: CGRect(x: 0, y: 0, width: 100, height: 50), source: unit)
        let rotated = try await render(image, panels: [tile], softness: 0, panelImages: [image],
                                       orientations: [.down])
        #expect(rotated[(25*100+10)*4] == 255)
        #expect(rotated[(25*100+90)*4] == 0)
        for mirrored in [false,true] {
            var panel = MontageTile(rect:CGRect(x:0,y:0,width:100,height:50),source:unit)
            panel.mirrorImage = mirrored
            for variant in 0...3 {
                panel.diagnosticCrop = variant & 1 == 1 ? unit : nil
                panel.diagnosticTarget = CGRect(x:0.2,y:0.2,width:0.1,height:0.6)
                panel.subjectPreview = variant & 2 == 2 ? ForegroundMap(Data(repeating:0,count:3200)) : nil
                let bytes = try await render(image,panels:[panel],softness:0,panelImages:[image])
                #expect(bytes[(25*100+10)*4] == (mirrored ? 255 : 0))
                #expect(bytes[(25*100+90)*4] == (mirrored ? 0 : 255))
                if variant & 1 == 1 {
                    let x = mirrored ? 80 : 20
                    #expect(bytes[(25*100+x)*4+1] > 230)
                }
            }
        }
    }

    @Test func phraseUsesTopmostCropWithoutGhosting() async throws {
        let image = try await TiledImage.make(from:TestImages.synthetic(120,60) { x,_ in
            x < 60 ? (0,0,255,255) : (255,0,0,255)
        })
        let base = MontageTile(rect:CGRect(x:0,y:0,width:100,height:50),source:CGRect(x:0,y:0,width:0.4,height:0.4))
        let top = MontageTile(rect:CGRect(x:30,y:0,width:40,height:50),source:CGRect(x:0.6,y:0,width:0.3,height:0.75))
        let bytes = try await render(image,panels:[base,top],softness:10,panelImages:[image,image],layout:60)
        for x in [10,29,30,50,69,70,90] {
            let index = (25*100+x)*4
            #expect(bytes[index] == ((30..<70).contains(x) ? 255 : 0))
            #expect(bytes[index+2] == ((30..<70).contains(x) ? 0 : 255))
        }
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
        let context = try await render(image,panels:shifted,softness:0,panelImages:[image,image],sharp:true)
        let reflected = try await render(image,panels:shifted,softness:0,panelImages:[image,image],mirror:true,sharp:true)
        let diffuse = try await render(image,panels:shifted,softness:0,panelImages:[image,image],mirror:true)
        #expect(reflected == sharp)
        #expect(diffuse == soft)
        #expect(pixel(context,2,20) == pixel(context,17,35))
        #expect(pixel(context,2,20) != pixel(sharp,2,20))
        #expect(pixel(context,40,20) == pixel(sharp,40,20))
        let single = try await render(image,panels:[panels[0]],softness:0,sharp:true,fold:.quad)
        #expect(pixel(single,42,38) == pixel(plain,42,38))
    }

    @Test func independentPyramidsKeepTheirOwnDimensionsAndBindings() async throws {
        let a = try await TiledImage.make(from: TestImages.synthetic(160,40) { _,_ in (0,0,255,255) })
        let b = try await TiledImage.make(from: TestImages.synthetic(40,160) { _,_ in (255,0,0,255) })
        let images = [a,b,a,b,a]
        let tiles = (0..<5).map { i in
            MontageTile(rect: CGRect(x:i*20,y:0,width:20,height:50), source:CGRect(x:0,y:0,width:1,height:1))
        }
        let pixels = try await render(a, panels:tiles, softness:0, panelImages:images)
        for i in 0..<5 {
            let offset = (25*100 + 10 + 20*i)*4
            #expect(pixels[offset] == (i.isMultiple(of:2) ? 0 : 255))
            #expect(pixels[offset+2] == (i.isMultiple(of:2) ? 255 : 0))
        }
        let blended = try await render(a, panels:tiles, softness:5, panelImages:images)
        let seam = (25*100+20)*4
        #expect(blended[seam] > 100 && blended[seam+2] > 100)
    }

    @Test func snapshotRebasesLevelsAndSurvivesEviction() async throws {
        let source = try await TiledImage.make(from:TestImages.synthetic(1025,601) { _,_ in (0,0,255,255) })
        let preview = try #require(source.snapshot(maxEdge:600))
        #expect(preview.grid.imageSize == PixelSize(width:513,height:301))
        #expect(preview.residentViews()[0] === source.residentViews()[1])
        #expect(preview.availableSize.width == 1025)
        #expect(preview.montageSource().image === source)
        source.evict(finerThan:2)
        #expect(preview.montageSource().image === preview)
        #expect(preview.availableSize.width == 513)
        #expect(preview.finestResidentLevel == 0)
        #expect(source.snapshot(maxEdge:600) == nil)
    }

    @Test func eightSourcesAndNonrectangularMasks() async throws {
        let a = try await TiledImage.make(from:TestImages.synthetic(64,64) { _,_ in (0,0,255,255) })
        let b = try await TiledImage.make(from:TestImages.synthetic(64,64) { _,_ in (255,0,0,255) })
        let unit = CGRect(x:0,y:0,width:1,height:1)
        var tiles = [MontageTile]()
        for i in 0..<8 {
            tiles.append(.init(rect:CGRect(x:i%4*25,y:i/4*25,width:25,height:25),source:unit))
        }
        let pixels = try await render(a,panels:tiles,softness:0,panelImages:[a,b,a,b,a,b,a,b])
        for i in 0..<8 {
            let offset = ((12+i/4*25)*100 + 12 + i%4*25)*4
            #expect(pixels[offset] == (i.isMultiple(of:2) ? 0 : 255))
        }
        let background = MontageTile(rect:CGRect(x:0,y:0,width:100,height:50),source:unit)
        let inset = MontageTile(rect:CGRect(x:10,y:10,width:25,height:25),source:unit)
        let overlay = try await render(a,panels:[background,inset],softness:0,panelImages:[a,b],layout:2)
        #expect(overlay[(20*100+20)*4] == 255 && overlay[(20*100+80)*4] == 0)
        let soft = try await render(a,panels:[background,inset],softness:20,panelImages:[a,b],layout:17)
        #expect(soft[(22*100+9)*4] == 0 && soft[(22*100+22)*4] == 255)
        #expect(soft[(22*100+10)*4] > soft[(22*100+34)*4])
        let card = try await render(a,panels:[background,inset],softness:0,panelImages:[a,b],layout:5)
        #expect(card[(10*100+10)*4] == 0 && card[(12*100+12)*4] == 255)
        #expect(card[(22*100+22)*4] == 255 && card[(22*100+35)*4] == 0)
        let lens = try await render(a,panels:[background,inset],softness:0,panelImages:[a,b],layout:4)
        #expect(lens[(22*100+22)*4] == 255 && lens[(11*100+11)*4] == 0)
        let split = [MontageTile(rect:CGRect(x:0,y:0,width:80,height:50),source:unit),
                     MontageTile(rect:CGRect(x:30,y:0,width:70,height:50),source:unit)]
        for mask:Int32 in [40,41] {
            let diagonal = try await render(a,panels:split,softness:0,panelImages:[a,b],layout:mask)
            #expect(diagonal[(5*100+55)*4] == (mask == 40 ? 255 : 0))
            #expect(diagonal[(45*100+55)*4] == (mask == 40 ? 0 : 255))
        }
        var curved = split
        let points = (0...32).map { i in Float(i > 8 && i < 24 ? 0.65 : 0.42) }
        curved[1].boundary = points.withUnsafeBytes { Data($0) }
        let contour = try await render(a,panels:curved,softness:1,panelImages:[a,b],layout:42)
        #expect(contour[(25*100+53)*4] == 0 && contour[(3*100+53)*4] == 255)
        var subject = background
        var bits = Data(repeating:0,count:3200)
        for y in 30..<130 { for x in 5..<15 { bits[y*20+x] = 255 } }
        var debug = background
        debug.subjectPreview = ForegroundMap(bits)
        let preview = try await render(a,panels:[debug],softness:0,panelImages:[a],layout:0)
        #expect(preview[(25*100+50)*4+1] > 0)
        #expect(preview[(25*100+10)*4+1] == 0)
        debug.subjectPreview = nil
        debug.diagnosticCrop = CGRect(x:0.25,y:0.25,width:0.5,height:0.5)
        debug.diagnosticTarget = CGRect(x:0.5,y:0.4,width:0.2,height:0.2)
        let outlined = try await render(a,panels:[debug],softness:0,panelImages:[a],layout:0)
        #expect(outlined[(25*100+50)*4+1] > 230)
        #expect(outlined[(25*100+65)*4+1] == 0)
        debug.subjectPreview = ForegroundMap(bits)
        debug.diagnosticBoxes = [CGRect(x:0.4,y:0.4,width:0.3,height:0.2)]
        let combined = try await render(a,panels:[debug],softness:0,panelImages:[a],layout:0)
        #expect(combined[(25*100+50)*4+1] > 230)
        let leftGreen = combined[(25*100+30)*4+1]
        let rightGreen = combined[(25*100+65)*4+1]
        #expect(leftGreen > rightGreen)
        #expect(rightGreen > 0)
        subject.boundary = bits
        let isolated = try await render(a,panels:[background,subject],softness:2,panelImages:[a,b],layout:37)
        #expect(isolated[(25*100+50)*4] == 255 && isolated[(25*100+10)*4] == 0)
        #expect(isolated[(3*100+50)*4] == 0)
        let cards = [background, MontageTile(rect:CGRect(x:0,y:0,width:40,height:23),source:unit),
                     MontageTile(rect:CGRect(x:0,y:26,width:40,height:24),source:unit)]
        let ellipses = try await render(a,panels:cards,softness:2,panelImages:[a,b,b],layout:38)
        #expect(ellipses[(12*100+20)*4] == 255 && ellipses[(38*100+20)*4] == 255)
        #expect(ellipses[(1*100+1)*4] == 0 && ellipses[(25*100+20)*4] == 0)
        subject = MontageTile(rect:subject.rect,source:CGRect(x:0.01,y:0.01,width:0.15,height:0.15))
        subject.boundary = bits
        let contact = try await render(a,panels:[background,subject],softness:2,panelImages:[a,b],layout:39)
        #expect(contact[(25*100+50)*4] == 255 && contact[(25*100+10)*4] == 0)
        let feathered = try await render(a,panels:cards,softness:8,panelImages:[a,b,b],layout:34)
        #expect(feathered[(12*100+37)*4] > 0 && feathered[(12*100+37)*4] < 255)
        #expect(feathered[(12*100+2)*4] == 255)
        #expect(feathered[(21*100+15)*4] < 255)
        let angled = try await render(a,panels:cards,softness:0,panelImages:[a,b,b],layout:36)
        #expect(angled[(4*100+33)*4] == 255 && angled[(20*100+33)*4] == 0)
        #expect(angled[(35*100+12)*4] == 255 && angled[(24*100+12)*4] == 0)
        for side:Int32 in [3,-3] {
            let arc = try await render(a,panels:[background,background],softness:0,panelImages:[a,b],layout:side)
            #expect(arc[(24*100+50)*4] == 0 && arc[(2*100+50)*4] == 255)
        }
        let diagonal = try await render(a,panels:[background,background],softness:0,panelImages:[a,b],layout:1)
        #expect(diagonal[(5*100+50)*4] == 255 && diagonal[(45*100+50)*4] == 0)
    }

    @Test func independentPanelCorrectionsAndFades() async throws {
        let image = try await TiledImage.make(from:TestImages.synthetic(50,50) { _,_ in (0,0,0,255) })
        let n = ColorCube.dimension
        let white = try #require(ColorLUT.make(ColorCube(values:[Half](repeating:1,count:n*n*n*4))))
        let panels = [0,50].map { x in
            MontageTile(rect:CGRect(x:x,y:0,width:50,height:50),source:CGRect(x:0,y:0,width:1,height:1))
        }
        let left = (25*100+20)*4, right = (25*100+80)*4
        let bytes = try await render(image,panels:panels,softness:0,panelImages:[image,image],
                                     colors:[nil,ColorFrame(lut:white)])
        #expect(bytes[left] == 0 && bytes[right] == 255)
        let fade = try await render(image,panels:panels,softness:0,panelImages:[image,image],
                                    colors:[ColorFrame(lut:white,mix:0.5),nil])
        #expect(fade[left] > 100 && fade[left] < 220 && fade[right] == 0)
    }

    private func render(_ image: TiledImage, panels: [MontageTile], softness: Double, panelImages: [TiledImage]? = nil,
                        orientations: [ImageOrientation]? = nil, colors:[ColorFrame?]? = nil,
                        curved: Bool = false, mirror: Bool = false, sharp: Bool = false, fold: MontageFold = .none, opacity: Float = 1, layout: Int32 = 0, canvas: ViewTransform? = nil) async throws -> [UInt8] {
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
                                                           softness: softness, curved: curved, canvas: canvas, panelImages: panelImages, panelOrientations: orientations, panelColors:colors, mirrorContextMargins:mirror, sharpReflections: sharp, fold: fold, foldOpacity: opacity, layout:layout,
                                                           into: commands, target: target))
        #expect(levels.count == panels.count)
        commands.commit()
        return try await TestImages.readTexture(target)
    }
}
