import Foundation
import Testing
@testable import Loupe

struct DirectorExampleTests {
    @Test func explicitVotesAreReversibleAndProfileLocal() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName:suite))
        defer { defaults.removePersistentDomain(forName:suite) }
        let book = DirectorExample.Book(profile:"A",defaults:defaults)
        let other = DirectorExample.Book(profile:"B",defaults:defaults)
        let unit = CGRect(x:0,y:0,width:1,height:1)
        let example = DirectorExample(panels:[.init(source:URL(fileURLWithPath:"/cat.jpg"),crop:unit,slot:unit)],
            layout:"Single",theme:"cat",stage:nil,purpose:nil,mode:1,seconds:3)
        #expect(book.toggle(.theme,for:example))
        #expect(book.toggle(.composition,for:example))
        #expect(book.examples.count == 1)
        #expect(other.examples.isEmpty)
        #expect(!book.toggle(.theme,for:example))
        #expect(book.examples.first?.reasons == [.composition])
        #expect(!book.toggle(.composition,for:example))
        #expect(book.examples.isEmpty)
    }

    @Test func aNewRoleOrSlotCanReuseACrop() {
        let plan = SequenceLabPlan(shots:[])
        var beat = SequenceLabPlan.Beat(lead:0,panels:[0,1],seconds:2,chapter:"A")
        let slot = CGRect(x:600,y:0,width:400,height:600)
        func view(_ rect:CGRect) -> SequenceLabPlan.ProjectedView {
            .init(source:1,crop:CGRect(x:0.2,y:0.2,width:0.4,height:0.4),scale:1200,
                  spread:.init(beat,index:1,slot:rect))
        }
        let initial = view(slot)
        #expect(plan.repeats(initial,view(slot.offsetBy(dx:8,dy:0))))
        #expect(!plan.repeats(initial,view(slot.offsetBy(dx:-600,dy:0))))
        beat.panels = [2,1]
        #expect(!plan.repeats(initial,view(slot)))
        beat.panels = [0,1]
        beat.cut = .series("cat")
        #expect(!plan.repeats(initial,view(slot)))
        #expect(plan.repeats(initial,view(slot),samePage:true))
    }
}
