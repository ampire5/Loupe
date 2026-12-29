import Foundation
import CoreGraphics

/// Keys are stable across UI languages. An external dictionary supplies the display vocabulary.
public struct LibraryTerm: Codable, Sendable {
    public let en: String
    public let ru: String
    public let group: String
    public let aliases: [String]
    /// Optional editorial priority for the Collections directory.
    public let attention: Double?

    public init(en: String, ru: String, group: String, aliases: [String] = [], attention: Double? = nil) {
        self.en = en
        self.ru = ru
        self.group = group
        self.aliases = aliases
        self.attention = attention
    }

    private static func fold(_ value: String) -> [Substring] {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                      locale: Locale(identifier: "en_US_POSIX"))
            .split { !$0.isLetter && !$0.isNumber }
    }

    public func matches(_ query: String) -> Bool {
        let tokens = Self.fold(query)
        if tokens.isEmpty { return true }
        let words = Self.fold(([en, ru] + aliases).joined(separator: " "))
        return tokens.allSatisfy { token in words.contains { $0.hasPrefix(token) } }
    }

    @concurrent public static func dictionary() async throws -> [String: LibraryTerm] {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/loupe/library-terms.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        return try JSONDecoder().decode([String: LibraryTerm].self, from: Data(contentsOf: url))
    }
}

public struct LibraryFilter: Equatable, Sendable {
    public var labels: Set<String> = []
    public var wholeSet = false
    public var folder: URL?
    public var photo: URL?
    public init() {}
}

public struct LibraryFacet: Identifiable, Sendable, Equatable {
    public let id: String
    public let count: Int
    public let covers: [Int64]
    public internal(set) var offline = 0
}

extension SubjectIndex {
    /// In set mode only person predicates may be satisfied by other photos in the same folder.
    /// Keep every other predicate on one file. Bind user labels as data, including punctuation.
    func facetWhere(_ filter: LibraryFilter, location: ThumbnailLocation?) throws -> (String, [SQLiteValue]) {
        var tests = ["1"]
        var args: [SQLiteValue] = []
        if filter.folder != nil || filter.photo != nil {
            guard let loc = location else { return ("0", []) }
            tests.append("v.key=? AND d.path=?")
            args += [.text(loc.volume), .text(loc.folder)]
            if filter.photo != nil { tests.append("f.name=?"); args.append(.text(loc.name)) }
        }
        let objects = filter.labels.filter { $0.hasPrefix("object:") }
        for key in objects.sorted() {
            let source = LibraryObjects.source(key)
            tests.append("f.id IN (SELECT file_id FROM (\(source.sql)))")
            args += source.args
        }
        let people = filter.labels.filter { filter.wholeSet && $0.hasPrefix("person:") }
        for (folder, keys) in [(false, filter.labels.subtracting(people).subtracting(objects)), (true, people)] where !keys.isEmpty {
            let json = String(decoding: try JSONEncoder().encode(keys), as: UTF8.self)
            let key = folder ? "p.folder" : "s.file_id"
            let join = folder ? "JOIN files p ON p.id=s.file_id" : ""
            tests.append("""
                \(folder ? "f.folder" : "f.id") IN (
                  SELECT \(key) FROM library_scores s \(join)
                  WHERE s.score>=0.5 AND s.label IN (SELECT value FROM json_each(?))
                  GROUP BY \(key) HAVING COUNT(DISTINCT s.label)=?)
                """)
            args += [.text(json), .int(Int64(keys.count))]
        }
        return (tests.joined(separator: " AND "), args)
    }

    func facets(_ filter: LibraryFilter, location: ThumbnailLocation?) throws -> [LibraryFacet] {
        if filter == LibraryFilter() { return try catalogFacets() }
        let (test, args) = try facetWhere(filter, location: location)
        var rows: [LibraryFacet] = []
        let bySet = filter.wholeSet && filter.photo == nil
        let perSet = bySet ? """
            UNION ALL
            SELECT p.label, SUM(m.total), group_concat(p.cover)
            FROM (SELECT folder, COUNT(*) AS total FROM eligible GROUP BY folder) m
            JOIN (SELECT d.folder, s.label, MIN(s.file_id) AS cover
                  FROM library_scores s JOIN files d ON s.file_id=d.id
                  WHERE s.score>=0.5 AND s.label GLOB 'person:*'
                  GROUP BY d.folder, s.label) p ON p.folder=m.folder
            GROUP BY p.label
            """ : ""
        try db.query("""
            WITH eligible AS (
                SELECT f.id, f.folder FROM files f JOIN folders d ON d.id=f.folder
                JOIN volumes v ON v.id=d.volume WHERE \(test)
            ), grouped AS (
                SELECT s.label, f.id, MAX(s.score) AS score FROM library_scores s
                JOIN eligible f ON f.id=s.file_id
                WHERE s.score>=0.5 AND s.label NOT GLOB 'object:?*' \(bySet ? "AND s.label NOT GLOB 'person:*'" : "")
                GROUP BY s.label,f.id
            ), rated AS (
                SELECT label,id,row_number() OVER (PARTITION BY label ORDER BY score DESC,id) AS rank FROM grouped
            )
            SELECT label,count(*),group_concat(CASE WHEN rank<=12 THEN id END) FROM rated GROUP BY label
            UNION ALL
            SELECT label,COUNT(DISTINCT file_id),MIN(file_id) FROM (\(LibraryObjects.scores)) GROUP BY label
            \(perSet)
            """, args) { row in
            try Task.checkCancellation()
            rows.append(.init(id: row.text(0), count: Int(row.int(1)),
                              covers: row.text(2).split(separator: ",").prefix(12).compactMap { Int64($0) }))
        }
        return rows
    }

    /// Stream each match once. Repeating the grouped label subquery for every
    /// page of a broad filter makes the cost grow with the number of pages.
    func forEachMatch(_ filter: LibraryFilter, location: ThumbnailLocation?,
                      visit: (ThumbnailLocation) -> Void) throws {
        guard !filter.labels.isEmpty else { return }
        let (test, args) = try facetWhere(filter, location: location)
        try db.query("""
            SELECT v.key,d.path,f.name FROM files f JOIN folders d ON d.id=f.folder
            JOIN volumes v ON v.id=d.volume WHERE \(test) ORDER BY f.id
            """, args) { r in
            try Task.checkCancellation()
            visit(.init(volume: r.text(0), folder: r.text(1), name: r.text(2)))
        }
    }
}

extension ThumbnailStore {
    func facetLocation(_ f: LibraryFilter) async -> ThumbnailLocation? {
        guard let u = f.photo ?? f.folder?.appendingPathComponent(".scope", isDirectory: false) else { return nil }
        let resolve = locate
        return await Self.offActor { resolve(u) }
    }

    public func libraryFacets(_ filter: LibraryFilter) async throws -> [LibraryFacet] {
        let loc = await facetLocation(filter)
        try Task.checkCancellation()
        guard let db = database() else { return [] }
        let path = db.subjectIndex.db.path
        let facets = try await LibraryCollection.readFacets(path, filter, loc)
        guard database() === db else { throw CancellationError() }
        // Only advertise scrub stops with a local thumbnail. Keep the best file
        // for one fallback cover when the cache has no examples for a label.
        return try facets.map { facet in
            try Task.checkCancellation()
            let cached = try db.hasThumbnail(facet.covers)
            let ids = facet.covers.filter(cached.contains)
            return LibraryFacet(id: facet.id, count: facet.count,
                                covers: ids.isEmpty ? Array(facet.covers.prefix(1)) : ids, offline: facet.offline)
        }
    }

    func filterHits(_ filter: LibraryFilter) async throws -> [ThumbnailLocation: Set<String>] {
        let loc = await facetLocation(filter)
        guard let db = database() else { return [:] }
        let hits = try await LibraryCollection.readHits(db.subjectIndex.db.path, filter, loc)
        guard database() === db else { throw CancellationError() }
        return hits
    }

    public func facetCover(_ ids: [Int64], cachedOnly: Bool = false, side: Int = 320) async -> CGImage? {
        guard !Task.isCancelled, let db = database(), let available = try? db.hasThumbnail(ids) else { return nil }
        if let id = ids.first(where: { available.contains($0) }), let image = try? db.thumbnail(id) {
            return await Self.offActor(qos: .utility) { ThumbnailMaker.decodeFillCell(image.jpeg, side: side) }
        }
        guard !cachedOnly, let id = ids.first else { return nil }
        var location: ThumbnailLocation?
        try? db.subjectIndex.db.query("""
            SELECT v.key,d.path,f.name FROM files f JOIN folders d ON d.id=f.folder
            JOIN volumes v ON v.id=d.volume WHERE f.id=?
            """, [.int(id)]) { row in
            location = .init(volume: row.text(0), folder: row.text(1), name: row.text(2))
        }
        guard let loc = location else { return nil }
        let target: URL? = await Self.offActor(qos: .utility) {
            for m in Self.mounts() {
                if loc.volume.hasPrefix("net:") == m.local { continue }
                let root = URL(fileURLWithPath: m.point, isDirectory: true)
                let uuid = m.local ? try? root.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString : nil
                if ThumbnailLocation.volumeKey(mountPoint: m.point, mountFrom: m.from, isLocal: m.local,
                                               volumeUUID: uuid) == loc.volume {
                    return root.appendingPathComponent(loc.folder, isDirectory: true)
                        .appendingPathComponent(loc.name, isDirectory: false)
                }
            }
            return nil
        }
        guard let target, !Task.isCancelled else { return nil }
        return await cover(target, maxPixel: side)
    }
}

extension ThumbnailStore {
    /// Only export the revision just indexed. Providers receive no database handle.
    public func classifierInput(_ url: URL, includePreview: Bool = false, archiveWork: URL? = nil) async throws -> Data? {
        let resolve = locate
        guard let location = await Self.offActor(qos: .utility, { resolve(url) }),
              let db = database(), let row = try db.file(at: location) else { return nil }
        var catalog = ""
        try db.subjectIndex.db.query("SELECT value FROM meta WHERE key='catalog_id'", []) { catalog = $0.text(0) }
        let boxes = try db.subjects([row.id])[row.id]
        let detections: [[String: Any]] = boxes?.detections.map {
            ["kind": $0.kind.rawValue, "score": $0.score, "rect": [$0.rect.midX, $0.rect.midY, $0.rect.width, $0.rect.height]]
        } ?? []
        var record: [String: Any] = [
            "people": boxes?.people.count ?? 0, "faces": boxes?.faces.count ?? 0, "detections": detections,
            "catalog": catalog, "file": row.id, "size": row.stamp.size,
            "modified": row.stamp.modified.timeIntervalSinceReferenceDate, "path": url.path
        ]
        if let archiveWork {
            // The classifier needs a real path. Keep the catalog identity and stamp of the member.
            guard let jpeg = try db.thumbnail(row.id)?.jpeg else { throw CocoaError(.fileReadUnknown) }
            let preview = archiveWork.appendingPathComponent("\(row.id).jpg", isDirectory: false)
            try await Self.writePreview(jpeg, to: preview)
            record["path"] = preview.path
            record["preview"] = true
        } else if includePreview, let jpeg = try db.thumbnail(row.id)?.jpeg {
            record["previewJPEG"] = jpeg.base64EncodedString()
        }
        return try JSONSerialization.data(withJSONObject: record)
    }

    @concurrent private static func writePreview(_ jpeg: Data, to url: URL) async throws {
        try Task.checkCancellation()
        try jpeg.write(to: url)
    }
}
