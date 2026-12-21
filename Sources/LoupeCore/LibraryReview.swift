import Foundation

package struct ReviewPhoto: Identifiable, Sendable {
    package let id: Int64
    let catalog: String
    package let url: URL
    package let modified: Double
    package let size: Int64
    package var scores = [String: Double]()
    package var marks = [String: Bool]()
}

extension ThumbnailStore {
    package func reviewPhotos(_ folder: URL, provider: String) async throws -> [ReviewPhoto] {
        guard let location = await collectionContext(folder), let db = database() else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        return try await Self.readReview(db.subjectIndex.db.path, location, folder, provider)
    }

    @concurrent private static func readReview(_ path: String, _ location: ThumbnailLocation,
                                             _ folder: URL, _ provider: String) async throws -> [ReviewPhoto] {
        let db = try SQLiteConnection(path: path, pragmas: [], readOnly: true)
        var photos = [Int64: ReviewPhoto]()
        try db.query("""
            SELECT f.id,f.name,f.size,f.mtime,s.label,s.score,r.present,(SELECT value FROM meta WHERE key='catalog_id')
            FROM files f JOIN folders d ON d.id=f.folder JOIN volumes v ON v.id=d.volume
            LEFT JOIN library_scores s ON s.file_id=f.id AND s.provider=?
            LEFT JOIN library_review r ON r.file_id=f.id AND r.provider=s.provider AND r.label=s.label
            WHERE d.path=? AND v.key=?
            """, [.text(provider), .text(location.folder), .text(location.volume)]) { row in
            try Task.checkCancellation()
            let id = row.int(0), name = row.text(1)
            guard !name.contains("/"), Playlist.imageExtensions.contains((name as NSString).pathExtension.lowercased()) else { return }
            if photos[id] == nil {
                photos[id] = ReviewPhoto(id: id, catalog: row.text(7), url: folder.appendingPathComponent(name),
                                         modified: row.double(3), size: row.int(2))
            }
            guard !row.isNull(4) else { return }
            photos[id]?.scores[row.text(4)] = row.double(5)
            if !row.isNull(6) { photos[id]?.marks[row.text(4)] = row.int(6) != 0 }
        }
        return photos.values.sorted { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }
    }

    package func markReview(_ photo: ReviewPhoto, provider: String, label: String, present: Bool?) throws {
        guard let db = database()?.subjectIndex.db else { throw CocoaError(.fileWriteUnknown) }
        var valid = false
        try db.query("""
            SELECT 1 FROM files WHERE id=? AND size=? AND mtime=? AND (SELECT value FROM meta WHERE key='catalog_id')=?
            """, [.int(photo.id), .int(photo.size), .double(photo.modified), .text(photo.catalog)]) { _ in valid = true }
        guard valid, photo.scores[label] != nil else { throw CocoaError(.fileReadUnknown) }
        if let present {
            try db.run("INSERT OR REPLACE INTO library_review(file_id,provider,label,present) VALUES(?,?,?,?)",
                       [.int(photo.id), .text(provider), .text(label), .int(present ? 1 : 0)])
        } else {
            try db.run("DELETE FROM library_review WHERE file_id=? AND provider=? AND label=?",
                       [.int(photo.id), .text(provider), .text(label)])
        }
    }
}
