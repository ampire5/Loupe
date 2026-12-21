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
        studio = datedParent ? (parts.dropLast(2).last ?? "") : parent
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

    @concurrent static func readFacets(_ path: String, _ filter: LibraryFilter, _ loc: ThumbnailLocation?) async throws -> [LibraryFacet] {
        try Task.checkCancellation()
        return try SubjectIndex(open(path)).facets(filter, location: loc)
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
            SELECT f.id,f.name,s.label,s.score FROM files f JOIN folders d ON d.id=f.folder JOIN volumes v ON v.id=d.volume
            LEFT JOIN library_scores s ON s.file_id=f.id AND s.score>=0.5
            WHERE f.folder=? AND d.path=? AND v.key=?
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
