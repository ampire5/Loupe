import Testing
@testable import Loupe

@MainActor struct PDFSearchReturnTests {
    @Test func deduplicate() {
        #expect(PDFSearchReturn.record("one", recent: ["two", "one", "three"], limit: 2) == ["one", "two"])
    }

    @Test func newestSpellingWins() {
        #expect(PDFSearchReturn.record("One", recent: ["two", "one"], limit: 3) == ["One", "two"])
    }

    @Test func emptySearchKeepsHistory() {
        #expect(PDFSearchReturn.record("", recent: ["two", "one"], limit: 2) == ["two", "one"])
    }

    @Test func disabledHistoryRetainsNothing() {
        #expect(PDFSearchReturn.record("one", recent: ["two"], limit: 0).isEmpty)
    }
}
