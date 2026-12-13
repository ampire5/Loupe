import Testing
@testable import LoupeCore

struct NightPagePolicyTests {
    @Test func unknownKeepsOriginal() {
        #expect(NightPagePolicy.keepOriginal(protected: true, containsPhoto: false, certain: false))
        #expect(!NightPagePolicy.keepOriginal(protected: true, containsPhoto: false, certain: true))
    }

    @Test func photosKeepTheirOriginalColorsOnlyWhenRequested() {
        #expect(NightPagePolicy.keepOriginal(protected: true, containsPhoto: true, certain: true))
        #expect(!NightPagePolicy.keepOriginal(protected: false, containsPhoto: true, certain: true))
        #expect(!NightPagePolicy.keepOriginal(protected: false, containsPhoto: false, certain: false))
    }
}
