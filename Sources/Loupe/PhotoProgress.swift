import Foundation
import LoupeCore

extension PhotoProgress {
    enum UnseenDirection: Sendable {
        case next, previous, first

        var boundaryMessage: String {
            switch self {
            case .next: "No unviewed photos after this one"
            case .previous: "No unviewed photos before this one"
            case .first: "No unviewed photos"
            }
        }

        @concurrent func read(order: [URL], current: Int, nameFilter: String?,
                              history: FileViewHistory, reader: UUID) async -> UnseenRoute.Read? {
            guard let scope = UnseenRoute.Scope(order: order, nameFilter: nameFilter), !Task.isCancelled else { return nil }
            let snapshot = await history.readSnapshot(scope.candidates, reader: reader)
            guard !Task.isCancelled else { return nil }
            return UnseenRoute.Read(scope: scope, after: self == .first ? -1 : current,
                                    backwards: self == .previous, snapshot: snapshot)
        }
    }

    struct FolderRead: Sendable {
        let progress: PhotoProgress
        let epoch: UUID
        let history: FileViewHistory

        var current: PhotoProgress? {
            epoch == history.currentEpoch ? progress : nil
        }
    }

    /// The cover queue supplies complete immediate membership, including an archive's encoded entry names.
    /// A remembered count, thumbnail sample or recursive playlist cannot stand in for that membership.
    @concurrent static func forFolder(_ folder: URL, photoNames: [String]?, history: FileViewHistory) async -> FolderRead? {
        guard let photoNames, !Task.isCancelled else { return nil }
        let order = photoNames.compactMap { name -> URL? in
            guard Playlist.imageExtensions.contains((name as NSString).pathExtension.lowercased()) else { return nil }
            return folder.appendingPathComponent(name, isDirectory: false)
        }
        let snapshot = await history.readSnapshot(order)
        guard !Task.isCancelled, let progress = Self.snapshot(order: order, history: snapshot.result) else { return nil }
        return FolderRead(progress: progress, epoch: snapshot.epoch, history: history)
    }
}
