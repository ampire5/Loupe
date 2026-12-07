import Foundation
import HomeScreenModel

/// Where Return on a photo takes the folder browser (file browser spec §4.4): the photo's folder (an archive entry's:
/// the archive) with the photo selected.
public enum BrowseTarget {
    public static func location(for photo: URL) -> (location: BrowserLocation, select: String) {
        if let album = PhotosLocation.album(in: photo) {
            return (.source(PhotosLocation.collection(album)), photo.absoluteString)
        }
        let photo = photo.standardizedFileURL
        return (.folder(photo.deletingLastPathComponent()), photo.path)
    }

    /// A listing can return a different spelling for the path used to open the viewer's photo.
    package static func fileCardKey(for url: URL) -> String? {
        let path = url.quicklyStandardized.path
        return path == url.path ? nil : path
    }

    /// Earlier session snapshots saved the literal listing path. Normalize old photo-card IDs while preserving
    /// folder, archive and source-card IDs.
    package static func restoredCardID(_ id: String) -> String {
        guard id.hasPrefix("/private/") else { return id }
        let url = URL(fileURLWithPath: id, isDirectory: false)
        return Playlist.mediaExtensions.contains(url.pathExtension.lowercased()) ? url.quicklyStandardized.path : id
    }
}
