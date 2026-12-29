import Foundation
import GridMetal
import LoupeRender

typealias Cell55 = GridMetal.GridCell
typealias GridBadgeText = GridMetal.GridBadgeText
typealias PreparedGrid60 = GridMetal.PreparedGrid
typealias CardSurface58 = GridMetal.GridCardSurface
typealias Motion56 = GridMetal.GridTransition

/// The host owns the device and the user's typography preference.
@MainActor final class Atlas55 {
    private let atlas = GridAtlas(device: MetalContext.shared.device)

    func prepare(size: CGSize, scale: CGFloat, cells: [Cell55], text: Bool, coverage: CGRect? = nil) async -> PreparedGrid60? {
        let type = GridTextSize.current
        return await atlas.prepare(size: size, scale: scale, cells: cells, text: text,
            typography: GridTypography(nameSize: type.nameSize, detailSize: type.detailSize, badgeSize: type.badgeSize), coverage: coverage)
    }

    func accept(_ grid: PreparedGrid60) { atlas.accept(grid) }
    func borrow(_ key: String) -> CardSurface58? { atlas.borrow(key) }
    func clear(keepingCaptions: Bool = false) { atlas.clear(keepingCaptions: keepingCaptions) }
}
