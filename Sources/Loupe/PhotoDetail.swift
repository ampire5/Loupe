import LoupeCore

extension ViewTransform {
    /// The resident texture may contain a thumbnail enlarged before upload. Measure both
    /// axes in draw orientation, capped at the source's native resolution above 100%.
    func hasPhotoDetail(finest: Int?, levels: Int, orientedThumbnail: PixelSize?) -> Bool {
        guard let finest, finest <= TileGrid.level(forScale: drawnScale, levelCount: levels) else { return false }
        guard let thumbnail = orientedThumbnail else { return true }
        let scale = min(drawnScale, 1)
        return imageSize.width * scale <= Double(thumbnail.width)
            && imageSize.height * scale <= Double(thumbnail.height)
    }
}
