import Testing
@testable import Loupe

struct PhotoSurfaceTests {
    @Test func scaledDesktopFitsInOneBoundedSurface() {
        #expect(PhotoTransitionRenderer.fitsSurface(width: 6144, height: 3456))
        #expect(PhotoTransitionRenderer.fitsSurface(width: 3456, height: 6144))
        #expect(!PhotoTransitionRenderer.fitsSurface(width: 6144, height: 3457))
        #expect(!PhotoTransitionRenderer.fitsSurface(width: 6144, height: 0))
    }
}
