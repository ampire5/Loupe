import Foundation
import Testing
@testable import LoupeCore

struct ContourTests {
    @Test func maskKeepsInstanceGapsAndIgnoresPadding() throws {
        let pixels:[UInt8] = [1,1,0,2,8, 0,0,0,2,8, 0,1,1,2,8]
        let shapes = pixels.withUnsafeBufferPointer {
            SubjectDetector.strips($0.baseAddress!,width:4,height:3,stride:5)
        }
        #expect(shapes.count == 2)
        #expect(shapes[0].count == 2)
        #expect(shapes[0][0].maxX == 0.5)
        #expect(shapes[0][1].minX == 0.25)
        #expect(shapes[1].allSatisfy { $0.minX == 0.75 && $0.maxX == 1 })
        var boxes = SubjectBoxes(faces:[],people:[],objects:[],saliency:[])
        boxes.outlines = shapes
        let data = try JSONEncoder().encode(boxes)
        let read = try JSONDecoder().decode(SubjectBoxes.self,from:data)
        let mapped = SubjectCrop.inPhoto(read,region:CGRect(x:0.25,y:0.25,width:0.5,height:0.5))
        #expect(mapped.outlines?[0][0].maxX == 0.5)
        #expect(mapped.outlines?[1][0].maxX == 0.75)
    }

    @Test func adjacentInstancesKeepTheirOwnCompanions() throws {
        var bits = Data(repeating:0,count:ForegroundMap.plane*2)
        for row in 0..<160 {
            for x in 0..<10 {
                bits[row*20+x] = 255
                bits[ForegroundMap.plane+row*20+x+10] = 255
            }
        }
        let map = try #require(ForegroundMap(bits))
        let face = CGRect(x:0.33,y:0.2,width:0.1,height:0.12)
        let first = CGRect(x:0.27,y:0.35,width:0.18,height:0.17)
        let second = CGRect(x:0.52,y:0.32,width:0.18,height:0.17)
        #expect(map.companions(of:face,among:[second,first]) == [first])
        #expect(map.owner(of:CGRect(x:0.4,y:0.35,width:0.2,height:0.2)) == nil)
        #expect(map.instance(1)?.bands.first?.minX == 0.5)
        #expect(map.needsVerification)
        var support = Data(repeating:255,count:ForegroundMap.plane)
        for row in 0..<160 { support[row*20] = 0 }
        let mask = try #require(ForegroundMap(support))
        let verified = try #require(ForegroundMap(map.verified(by:mask)))
        #expect(verified.count == 2)
        #expect(!verified.contains(CGPoint(x:0.01,y:0.2)))
        #expect(verified.owner(of:first) == 0 && verified.owner(of:second) == 1)
        let oneSide = try #require(map.instance(0))
        #expect(map.verified(by:oneSide) == bits)
    }
}

extension ContourTests {
    @Test func priorityKeepsFirstVisitAndBoundsWork() {
        let files = (0..<80).map { URL(fileURLWithPath:"/example/\($0).jpg") }
        let order = ThumbnailStore.maskOrder([files[17],files[12],files[17]] + files)
        #expect(order.count == PassiveLibrary.batch)
        #expect(Array(order.prefix(3)) == [files[17],files[12],files[0]])
        #expect(Set(order).count == order.count)
    }
}
