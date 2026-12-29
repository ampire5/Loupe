import Foundation
import CoreGraphics

/// One indexed folder or archive. Its database key survives changes to the mount point.
public struct LibrarySet: Identifiable, Sendable, Hashable {
    public let id: Int64
    public var favoriteKey: String { volume + "\u{0}" + path }
    public let volume: String
    public let path: String
    public let count: Int
    public let covers: [Int64]
    public let modified: Date
    public let year, month, day: Int
    public let studio: String
    public let title: String

    static func studio(in path: String) -> String {
        let parent = path.split(separator: "/").dropLast()
        guard let name = parent.last else { return "" }
        if name.count == 4, let year = Int(name), (1000...9999).contains(year) {
            return String(parent.dropLast().last ?? "")
        }
        return String(name)
    }

    init(id: Int64, volume: String, path: String, ids: [Int64], modified: Date) {
        self.id = id
        self.volume = volume
        self.path = path
        self.modified = modified
        count = ids.count
        covers = (0..<min(4, ids.count)).map { ids[$0 * (ids.count - 1) / max(1, min(4, ids.count) - 1)] }
        let parts = path.split(separator: "/").map(String.init)
        let name = parts.last ?? path
        let parent = parts.dropLast().last ?? ""
        let parentYear = parent.count == 4 ? Int(parent) : nil
        let datedParent = (1000...9999).contains(parentYear ?? 0)
        studio = Self.studio(in: path)
        let prefix = String(name.prefix(10))
        let fields = prefix.split(separator: "-").compactMap { Int($0) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        if fields.count == 3, prefix.count == 10, prefix.dropFirst(4).first == "-", prefix.dropFirst(7).first == "-",
           let date = calendar.date(from: DateComponents(year: fields[0], month: fields[1], day: fields[2])),
           calendar.component(.month, from: date) == fields[1], calendar.component(.day, from: date) == fields[2] {
            year = fields[0]; month = fields[1]; day = fields[2]
        } else {
            year = datedParent ? (parentYear ?? 0) : 0; month = 0; day = 0
        }
        let ext = (name as NSString).pathExtension.lowercased()
        title = ArchivePath.supportedExtensions.contains(ext) ? (name as NSString).deletingPathExtension : name
    }
}

public struct LibraryMonth: Identifiable, Sendable {
    public var id: Int { month }
    public let month: Int
    public let studios: [Studio]
    public struct Studio: Identifiable, Sendable {
        public var id: String { name }
        public let name: String
        public let sets: [LibrarySet]
    }
}

public struct LibraryMap: Sendable {
    public let ids: [Int64]
    public let names: [String]
    public let hits: [String: [Int]]
    public let folder: URL?
    public internal(set) var scores: [String: [Double]] = [:]

    public func photos(_ indices: [Int]) -> [LibraryGroup] {
        guard let folder else { return [] }
        return indices.compactMap { index in
            guard names.indices.contains(index) else { return nil }
            let url = folder.appendingPathComponent(names[index], isDirectory: false)
            return LibraryGroup(files: [url], title: names[index], total: names.count)
        }
    }
}

public enum LibraryCollection {
    private static func open(_ path: String) throws -> SQLiteConnection {
        try SQLiteConnection(path: path, pragmas: ["busy_timeout=1000"], readOnly: true)
    }

    @concurrent static func readHits(_ path: String, _ filter: LibraryFilter, _ loc: ThumbnailLocation?) async throws -> [ThumbnailLocation: Set<String>] {
        try Task.checkCancellation()
        var hits = [ThumbnailLocation: Set<String>]()
        try SubjectIndex(open(path)).forEachMatch(filter, location: loc) { file in
            guard Playlist.imageExtensions.contains((file.name as NSString).pathExtension.lowercased()) else { return }
            hits[file.sibling(""), default: []].insert(file.name)
        }
        return hits
    }

    @concurrent static func readFacets(_ path: String, _ filter: LibraryFilter, _ loc: ThumbnailLocation?) async throws -> [LibraryFacet] {
        try Task.checkCancellation()
        let db = try open(path)
        var facets = try SubjectIndex(db).facets(filter, location: loc)
        guard filter == LibraryFilter(), !facets.isEmpty else { return facets }
        // Count only absent volumes. Do not probe individual network files.
        let mounts = MountedFiles()
        var missing = [Int64]()
        try db.query("SELECT id,key FROM volumes", []) { row in
            if !mounts.mounted(row.text(1)) { missing.append(row.int(0)) }
        }
        guard !missing.isEmpty else { return facets }
        var offline = [String: Int]()
        let volumes = String(decoding: try JSONEncoder().encode(missing), as: UTF8.self)
        try db.query("""
            WITH eligible AS (
                SELECT f.id FROM folders d JOIN files f ON f.folder=d.id
                WHERE d.volume IN (SELECT value FROM json_each(?))
            )
            SELECT s.label,COUNT(DISTINCT s.file_id) FROM eligible e JOIN library_scores s ON s.file_id=e.id
            WHERE s.score>=0.5 AND s.label NOT GLOB 'object:?*' GROUP BY s.label
            UNION ALL
            SELECT label,COUNT(DISTINCT file_id) FROM (\(LibraryObjects.scores)) GROUP BY label
            """, [.text(volumes)]) { row in
            try Task.checkCancellation()
            offline[row.text(0)] = Int(row.int(1))
        }
        for i in facets.indices { facets[i].offline = offline[facets[i].id] ?? 0 }
        return facets
    }

    @concurrent static func readSets(_ path: String) async throws -> [LibrarySet] {
        let db = try open(path)
        var result = [LibrarySet]()
        var current: Int64?, volume = "", folder = "", ids = [Int64](), modified = -Double.infinity
        func finish() {
            guard let current, !ids.isEmpty else { return }
            result.append(LibrarySet(id: current, volume: volume, path: folder, ids: ids,
                                     modified: Date(timeIntervalSinceReferenceDate: modified)))
        }
        try db.query("""
            SELECT d.id,v.key,d.path,f.id,f.mtime,f.name FROM folders d JOIN volumes v ON v.id=d.volume
            JOIN files f ON f.folder=d.id
            WHERE d.id IN (SELECT folder FROM library_visits)
               OR EXISTS (SELECT 1 FROM files x JOIN library_scores s ON s.file_id=x.id WHERE x.folder=d.id)
               OR EXISTS (SELECT 1 FROM files x JOIN subject_scans a ON a.file_id=x.id
                          JOIN subject_hits h ON h.scan=a.id
                          WHERE x.folder=d.id AND a.version=\(SubjectBoxes.version) AND h.score>=0.5 AND h.kind<>'saliency')
            ORDER BY d.id,f.name
            """, []) { row in
            try Task.checkCancellation()
            let name = row.text(5)
            guard let dot = name.lastIndex(of: "."),
                  Playlist.imageExtensions.contains(name[name.index(after: dot)...].lowercased()) else { return }
            if current != row.int(0) {
                finish()
                ids.removeAll(keepingCapacity: true)
                current = row.int(0); volume = row.text(1); folder = row.text(2); modified = -Double.infinity
            }
            ids.append(row.int(3))
            modified = max(modified, row.double(4))
        }
        finish()
        return result.sorted { ($0.year, $0.month, $0.day, $0.id) > ($1.year, $1.month, $1.day, $1.id) }
    }

    public static func months(_ sets: [LibrarySet], byModification: Bool) -> [LibraryMonth] {
        let calendar = Calendar.current
        return Dictionary(grouping: sets) { byModification ? calendar.component(.month, from: $0.modified) : $0.month }
            .map { month, rows in
                let groups = Dictionary(grouping: rows, by: \.studio).map { name, items in
                    LibraryMonth.Studio(name: name, sets: items.sorted {
                        if byModification && $0.modified != $1.modified { return $0.modified > $1.modified }
                        return ($0.day, $0.id) > ($1.day, $1.id)
                    })
                }
                return LibraryMonth(month: month, studios: groups.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
            }.sorted { $0.month > $1.month }
    }

    @concurrent static func readMap(_ path: String, set: LibrarySet) async throws -> LibraryMap {
        let db = try open(path)
        var files = [Int64: String](), labels = [String: [Int64: Double]]()
        try db.query("""
            WITH eligible AS (
                SELECT f.id,f.name FROM files f JOIN folders d ON d.id=f.folder JOIN volumes v ON v.id=d.volume
                WHERE f.folder=? AND d.path=? AND v.key=?
            )
            SELECT e.id,e.name,s.label,s.score FROM eligible e
            LEFT JOIN library_scores s ON s.file_id=e.id AND s.score>=0.5
            UNION ALL
            SELECT o.file_id,e.name,o.label,o.score FROM (\(LibraryObjects.scores)) o JOIN eligible e ON e.id=o.file_id
            """, [.int(set.id), .text(set.path), .text(set.volume)]) { row in
            try Task.checkCancellation()
            let name = row.text(1)
            guard Playlist.imageExtensions.contains((name as NSString).pathExtension.lowercased()) else { return }
            files[row.int(0)] = name
            if !row.isNull(2) {
                let key = row.text(2), file = row.int(0)
                let best = max(labels[key]?[file] ?? 0, row.double(3))
                labels[key, default: [:]][file] = best
            }
        }
        let ordered = files.sorted { $0.value.localizedStandardCompare($1.value) == .orderedAscending }
        let positions = Dictionary(uniqueKeysWithValues: ordered.enumerated().map { ($1.key, $0) })
        var hits = [String: [Int]](), scores = [String: [Double]]()
        for (key, matches) in labels {
            try Task.checkCancellation()
            let indices = matches.keys.compactMap { positions[$0] }.sorted()
            hits[key] = indices
            scores[key] = indices.map { matches[ordered[$0].key] ?? 0 }
        }
        var folder: URL?
        for m in ThumbnailStore.mounts() where set.volume.hasPrefix("net:") != m.local {
            let root = URL(fileURLWithPath: m.point, isDirectory: true)
            let uuid = m.local ? try? root.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString : nil
            if ThumbnailLocation.volumeKey(mountPoint: m.point, mountFrom: m.from, isLocal: m.local, volumeUUID: uuid) == set.volume {
                folder = root.appendingPathComponent(set.path, isDirectory: true)
                break
            }
        }
        return LibraryMap(ids: ordered.map(\.key), names: ordered.map(\.value), hits: hits, folder: folder, scores: scores)
    }
}

extension ThumbnailStore {
    public func collectionContext(_ folder: URL) async -> ThumbnailLocation? {
        let resolve = locate
        return await Self.offActor { resolve(folder.appendingPathComponent(".scope", isDirectory: false)) }
    }

    public func collectionSets() async throws -> [LibrarySet] {
        guard let db = database() else { return [] }
        return try await LibraryCollection.readSets(db.subjectIndex.db.path)
    }

    public func collectionMap(_ set: LibrarySet) async throws -> LibraryMap {
        guard let db = database() else { throw CocoaError(.fileReadUnknown) }
        return try await LibraryCollection.readMap(db.subjectIndex.db.path, set: set)
    }

    public func portraitCover(_ ids: [Int64]) async -> CGImage? {
        guard !Task.isCancelled, let db = database(), let boxes = try? db.subjects(ids) else { return nil }
        for id in ids {
            guard let faces = boxes[id]?.faces, faces.count == 1, let rect = faces.first,
                  let data = try? db.thumbnail(id)?.jpeg else { continue }
            return await Self.offActor(qos: .utility) {
                guard let image = ThumbnailMaker.decodeImage(data) else { return nil }
                let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
                let face = rect.applying(.init(scaleX: bounds.width, y: bounds.height))
                let side = max(face.width, face.height) * 1.38
                let region = CGRect(x: face.midX - side / 2, y: face.midY - side / 2, width: side, height: side)
                return image.cropping(to: region.intersection(bounds))
            }
        }
        return nil
    }

    public func collectionCover(_ set: LibrarySet) async -> CGImage? {
        guard let db = database() else { return nil }
        let data = set.covers.compactMap { try? db.thumbnail($0)?.jpeg }
        if data.isEmpty { return await facetCover(set.covers) }
        return await Self.offActor(qos: .utility) {
            AdaptiveFolderCover.make(data.compactMap(ThumbnailMaker.decodeImage), size: CGSize(width: 460, height: 315))
        }
    }
}

/// A label can outlive a mount. Keep offline membership and cached artwork
/// browsable, resolving a live path only when the viewer opens a frame.
public struct LibraryTopic: Sendable {
    public struct Album: Sendable {
        public let ids: [Int64]
        public let offline: Bool
    }
    public let albums: [Int64: Album]
}

extension LibraryCollection {
    @concurrent static func readTopic(_ path: String, label: String, sets: [LibrarySet]) async throws -> LibraryTopic {
        let db = try open(path)
        let mounted = MountedFiles()
        let known = Dictionary(uniqueKeysWithValues: sets.map { ($0.id, $0) })
        let source = LibraryObjects.source(label)
        var files = [Int64: [(Int64, String)]]()
        try db.query("""
            SELECT f.folder,f.id,f.name,d.path,v.key FROM files f
            JOIN folders d ON d.id=f.folder JOIN volumes v ON v.id=d.volume
            WHERE f.id IN (SELECT file_id FROM (\(source.sql)))
            """, source.args) { row in
            try Task.checkCancellation()
            guard let set = known[row.int(0)], set.path == row.text(3), set.volume == row.text(4) else { return }
            let name = row.text(2)
            guard Playlist.imageExtensions.contains((name as NSString).pathExtension.lowercased()) else { return }
            files[set.id, default: []].append((row.int(1), name))
        }
        var albums = [Int64: LibraryTopic.Album]()
        for (id, rows) in files {
            try Task.checkCancellation()
            guard let set = known[id] else { continue }
            let ids = rows.sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }.map(\.0)
            albums[id] = .init(ids: ids, offline: !mounted.mounted(set.volume))
        }
        return LibraryTopic(albums: albums)
    }

    /// Only called on a cache miss among the highest-scoring candidates.
    @concurrent static func alternatives(_ path: String, label: String) async throws -> (cached: [Int64], mounted: [Int64]) {
        let db = try open(path)
        let cache = (path as NSString).deletingLastPathComponent + "/Thumbs.db"
        try db.run("ATTACH DATABASE ? AS artwork", [.text(cache)])
        let mounts = MountedFiles()
        let source = LibraryObjects.source(label)
        var cached = [Int64](), live = [Int64]()
        // A fully offline catalog cannot supply a live fallback. Avoid
        // walking every score after the cached quota has already filled.
        var hasMount = false
        try db.queryWhile("SELECT key FROM volumes", []) {
            hasMount = mounts.mounted($0.text(0))
            return !hasMount
        }
        var hasArtwork = false
        try db.query("SELECT 1 FROM artwork.thumbs LIMIT 1", []) { _ in hasArtwork = true }
        guard hasMount || hasArtwork else { return ([], []) }
        try db.queryWhile("""
            SELECT f.id,v.key,t.file_id FROM (\(source.sql)) s JOIN files f ON f.id=s.file_id
            JOIN folders d ON d.id=f.folder JOIN volumes v ON v.id=d.volume
            LEFT JOIN artwork.thumbs t ON t.file_id=f.id
            ORDER BY s.score DESC
            """, source.args) { row in
            try Task.checkCancellation()
            let id = row.int(0)
            if !row.isNull(2), cached.count < 12, !cached.contains(id) { cached.append(id) }
            if hasMount, live.count < 3, mounts.mounted(row.text(1)), !live.contains(id) { live.append(id) }
            return (hasArtwork && cached.count < 12) || (hasMount && live.count < 3)
        }
        return (cached, live)
    }
}

extension ThumbnailStore {
    public func collectionTopic(_ label: String, sets: [LibrarySet]) async throws -> LibraryTopic {
        guard let db = database() else { throw CocoaError(.fileReadUnknown) }
        return try await LibraryCollection.readTopic(db.subjectIndex.db.path, label: label, sets: sets)
    }

    public func labelCover(_ facet: LibraryFacet, portrait: Bool = true) async -> CGImage? {
        let person = portrait && facet.id.hasPrefix("person:")
        if person, let face = await portraitCover(facet.covers) { return face }
        if let image = await facetCover(facet.covers, cachedOnly: true) { return image }
        guard !Task.isCancelled, let db = database(),
              let options = try? await LibraryCollection.alternatives(db.subjectIndex.db.path, label: facet.id),
              database() === db else { return nil }
        if person, let face = await portraitCover(options.cached) { return face }
        if let image = await facetCover(options.cached, cachedOnly: true) { return image }
        for id in options.mounted {
            guard !Task.isCancelled else { return nil }
            if let image = await facetCover([id]) { return image }
        }
        return nil
    }
}
