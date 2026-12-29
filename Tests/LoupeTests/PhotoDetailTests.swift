import Foundation
import LoupeCore
import Testing
@testable import Loupe

struct PhotoDetailTests {
    private func view(_ scale: Double) -> ViewTransform {
        ViewTransform(imageSize: CGSize(width: 1024, height: 512),
                      viewSize: CGSize(width: 512, height: 256), mode: .actual(scale))
    }

    @Test func enlargedThumbnailMustCoverBothAxes() {
        let fit = view(0.5)
        for size in [PixelSize(width: 511, height: 256), PixelSize(width: 512, height: 255)] {
            #expect(!fit.hasPhotoDetail(finest: 1, levels: 4, orientedThumbnail: size))
        }
        #expect(fit.hasPhotoDetail(finest: 1, levels: 4, orientedThumbnail: PixelSize(width: 512, height: 256)))
        #expect(view(2).hasPhotoDetail(finest: 0, levels: 4, orientedThumbnail: PixelSize(width: 1024, height: 512)))
    }

    @Test func missingCoarseAndRefinedLevels() {
        let fit = view(0.5)
        #expect(!fit.hasPhotoDetail(finest: nil, levels: 4, orientedThumbnail: nil))
        #expect(!fit.hasPhotoDetail(finest: 2, levels: 4, orientedThumbnail: nil))
        #expect(fit.hasPhotoDetail(finest: 1, levels: 4, orientedThumbnail: nil))
        #expect(fit.hasPhotoDetail(finest: 0, levels: 4, orientedThumbnail: nil))
    }
}
