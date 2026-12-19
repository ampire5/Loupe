import Foundation
import Testing
@testable import Loupe

@MainActor struct FolderCarouselTests {
    @Test func outwardTravelSaturatesWithoutFadingCards() {
        #expect(FolderCarousel.gestureDepth(0, overview: false) == 0)
        #expect(FolderCarousel.gestureDepth(70, overview: false) == 0.5)
        #expect(FolderCarousel.gestureDepth(1000, overview: false) == 1)
        #expect(FolderCarousel.gestureDepth(1000, overview: true) == 1)
        #expect(FolderCarousel.gestureDepth(-70, overview: true) == 0.5)
        #expect(FolderCarousel.gestureDepth(-1000, overview: true) == 0)
    }

    @Test func unavailableNeighborsKeepOriginalGrid() {
        #expect(FolderCarousel.visibleDepth(1, neighborCount: 0) == 0)
        #expect(FolderCarousel.visibleDepth(0.5, neighborCount: 0) == 0)
        #expect(FolderCarousel.visibleDepth(0.5, neighborCount: 1) == 0.5)
        #expect(FolderCarousel.visibleDepth(2, neighborCount: 1) == 1)
    }
}
