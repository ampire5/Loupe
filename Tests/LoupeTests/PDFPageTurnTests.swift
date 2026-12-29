import QuartzCore
import Testing
@testable import Loupe

@MainActor struct PDFPageTurnTests {
    @Test func pageTurnsFollowVerticalReadingOrder() {
        let next = PDFReaderView.pageTurnTransition(forward: true)
        let previous = PDFReaderView.pageTurnTransition(forward: false)
        #expect(next.type == .push && next.subtype == .fromBottom)
        #expect(previous.type == .push && previous.subtype == .fromTop)
    }
}
