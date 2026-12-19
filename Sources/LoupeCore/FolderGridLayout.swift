import Foundation

public struct FolderGridLayout: Equatable, Sendable {
    public enum FolderStyle: String, Sendable {
        case posters, cards, list
    }

    public enum CaptionPlacement: String, Sendable {
        case off, below, photo, auto
    }

    public struct Preferences: Equatable, Sendable {
        public var photoTarget: CGFloat
        public var folderTarget: CGFloat
        public var linked: Bool
        public var folderStyle: FolderStyle
        public var square: Bool
        public var independentFolderCoverAspect: Bool
        public var captionPlacement: CaptionPlacement
        public var metadata: Bool
        public var namesBelowFrom: CGFloat

        public init(
            photoTarget: CGFloat = 177, folderTarget: CGFloat = 195, linked: Bool = true,
            folderStyle: FolderStyle = .posters, square: Bool = false, independentFolderCoverAspect: Bool = false,
            captionPlacement: CaptionPlacement = .below, metadata: Bool = false,
            namesBelowFrom: CGFloat = 160
        ) {
            self.photoTarget = photoTarget
            self.folderTarget = folderTarget
            self.linked = linked
            self.folderStyle = folderStyle
            self.square = square
            self.independentFolderCoverAspect = independentFolderCoverAspect
            self.captionPlacement = captionPlacement
            self.metadata = metadata
            self.namesBelowFrom = namesBelowFrom
        }
    }

    public struct Metrics: Equatable, Sendable {
        public let columns: Int
        public let width: CGFloat
        public let media: CGFloat
        public let row: CGFloat
        public let overlay: Bool
    }

    public static let gap: CGFloat = 12
    public static let squareGap: CGFloat = 4
    public let photos: Metrics
    public let folders: Metrics
    public let pad: CGFloat
    public let top: CGFloat = 10
    public let photoY: CGFloat
    public let extent: CGFloat

    /// Coordinates are relative to the scroll viewport. Pass the window width as
    /// referenceWidth when the sidebar narrows the viewport.
    public init(
        viewportSize: CGSize, totalCount: Int, folderCount: Int, folded: Bool,
        preferences: Preferences, referenceWidth: CGFloat? = nil
    ) {
        let viewportWidth = viewportSize.width.isFinite ? max(0, viewportSize.width) : 0
        let viewportHeight = viewportSize.height.isFinite ? max(0, viewportSize.height) : 0
        let windowWidth = referenceWidth.flatMap { $0.isFinite ? $0 : nil } ?? viewportWidth
        let margin = min(40, max(16, windowWidth * 0.025))
        pad = margin.rounded()
        let available = max(0, viewportWidth - 2 * margin).rounded()
        let photoTarget = Self.target(preferences.photoTarget, min: 60, normal: 177, max: 480)
        let folderTarget = preferences.linked
            ? photoTarget : Self.target(preferences.folderTarget, min: 110, normal: 195, max: 310)
        photos = Self.measurePosters(available: available, target: photoTarget, preferences: preferences, photo: true)
        let folderMetrics: Metrics
        switch preferences.folderStyle {
        case .posters:
            var folderPreferences = preferences
            if preferences.independentFolderCoverAspect { folderPreferences.square = false }
            folderMetrics = Self.measurePosters(available: available, target: folderTarget, preferences: folderPreferences)
        case .cards, .list:
            let normal: CGFloat = preferences.linked ? 177 : 195
            let minimum: CGFloat = preferences.linked ? 60 : 110
            let maximum: CGFloat = preferences.linked ? 480 : 310
            let scale = (folderTarget - normal) / (folderTarget < normal ? normal - minimum : maximum - normal)
            func metric(_ small: CGFloat, _ regular: CGFloat, _ large: CGFloat) -> CGFloat {
                (regular + scale * (scale < 0 ? regular - small : large - regular)).rounded()
            }
            if preferences.folderStyle == .list {
                folderMetrics = Metrics(columns: 1, width: max(1, available), media: metric(24, 32, 44),
                                        row: metric(34, 44, 56), overlay: false)
            } else {
                let (columns, width) = Self.columnsAndWidth(available: available, target: metric(260, 300, 360))
                let height = metric(80, 92, 110)
                folderMetrics = Metrics(columns: columns, width: width, media: height - 16,
                                        row: height + Self.gap, overlay: false)
            }
        }
        let total = max(0, totalCount)
        let folderCount = min(total, max(0, folderCount))
        let folderRows = folded ? 0 : Self.rows(folderCount, columns: folderMetrics.columns)
        let photoRows = Self.rows(total - folderCount, columns: photos.columns)
        // Native55 adds room for the folder item count when only captions are enabled.
        let folderExtra: CGFloat = preferences.captionPlacement != .off && !preferences.metadata ? 17 : 0
        folders = Metrics(columns: folderMetrics.columns, width: folderMetrics.width, media: folderMetrics.media,
                          row: folderMetrics.row + folderExtra, overlay: folderMetrics.overlay)
        let webPhotoY = CGFloat(folderRows) * folderMetrics.row + (photoRows > 0 ? 32 : 0)
        let folderInset = CGFloat(folderRows) * folderExtra
        photoY = webPhotoY + folderInset
        let webExtent = top + webPhotoY + CGFloat(photoRows) * photos.row + margin
        extent = max(viewportHeight, webExtent.rounded()) + folderInset
    }

    private static func rows(_ count: Int, columns: Int) -> Int {
        count / columns + (count % columns == 0 ? 0 : 1)
    }

    private static func target(_ value: CGFloat, min minimum: CGFloat, normal: CGFloat, max maximum: CGFloat) -> CGFloat {
        value.isFinite ? min(maximum, max(minimum, value)) : normal
    }

    private static func columnsAndWidth(available: CGFloat, target: CGFloat, gap: CGFloat = Self.gap) -> (Int, CGFloat) {
        let count = floor((available + gap) / (target + gap))
        let columns = max(1, Int(min(count, CGFloat(Int.max / 2))))
        let width = max(1, (available - CGFloat(columns - 1) * gap) / CGFloat(columns))
        return (columns, width)
    }

    private static func measurePosters(available: CGFloat, target: CGFloat, preferences: Preferences, photo: Bool = false) -> Metrics {
        let compact = photo && preferences.square
        let (columns, width) = columnsAndWidth(available: available, target: target, gap: compact ? squareGap : gap)
        let media = width / (preferences.square ? 1 : 1.5)
        let placement = preferences.captionPlacement
        let overlay = placement == .photo || (placement == .auto && (photo ? preferences.square : width < preferences.namesBelowFrom))
        let caption: CGFloat = placement != .off && !overlay ? 18 : 0
        let detail: CGFloat = preferences.metadata && !(photo && preferences.square && placement != .below) ? 17 : 0
        return Metrics(columns: columns, width: width, media: media, row: media + (compact && caption == 0 ? squareGap : 6 + caption + detail + 16),
                       overlay: overlay)
    }
}
