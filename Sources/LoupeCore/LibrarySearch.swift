import Foundation

/// One optional classifier response. A catalog ID and the revision are both needed
/// because file IDs can be reused after the user clears the cache.
public struct LibraryScores: Codable, Sendable {
    public let catalog: String
    public let file: Int64
    public let size: Int64
    public let modified: Double // seconds since 2001, as stored in the catalog
    public let provider: String
    public let scores: [String: Double]
}

extension SubjectIndex {
    func importScores(_ records: [LibraryScores], passive: Bool = false) throws -> Int {
        var accepted = 0
        try db.transaction {
            for r in records {
                try Task.checkCancellation()
                guard !r.provider.isEmpty, !r.scores.isEmpty, r.scores.allSatisfy({
                    !$0.key.isEmpty && $0.key.count <= 128 && (0...1).contains($0.value)
                }) else { continue }
                var valid = false
                try db.query("""
                    SELECT 1 FROM files WHERE id=? AND size=? AND mtime=?
                    AND (SELECT value FROM meta WHERE key='catalog_id')=?
                    """, [.int(r.file), .int(r.size), .double(r.modified), .text(r.catalog)]) { _ in valid = true }
                guard valid else { continue }
                if passive {
                    var present = false
                    try db.query("SELECT 1 FROM library_scores WHERE file_id=? AND provider=? LIMIT 1",
                                 [.int(r.file), .text(r.provider)]) { _ in present = true }
                    if present { continue }
                }
                try db.run("DELETE FROM library_scores WHERE file_id=? AND provider=?", [.int(r.file), .text(r.provider)])
                for (name, score) in r.scores {
                    try db.run("INSERT INTO library_scores VALUES(?,?,?,?)",
                               [.int(r.file), .text(r.provider), .text(name), .double(score)])
                }
                accepted += 1
            }
        }
        return accepted
    }

    func labels(minimum: Double) throws -> [String: Int] {
        var counts: [String: Int] = [:]
        try db.query("""
            SELECT label, count(DISTINCT file_id) FROM library_scores WHERE score>=? GROUP BY label
            """, [.double(minimum)]) { counts[$0.text(0)] = Int($0.int(1)) }
        return counts
    }

    func page(kinds: [SubjectKind], label: String?, minimum: Double, after: Int64, limit: Int) throws -> [Match] {
        guard let label else { return try matches(all: kinds, minimumScore: minimum, after: after, limit: limit) }
        let keys = Set(kinds.flatMap(\.parts).map(\.rawValue))
        let json = String(decoding: try JSONEncoder().encode(keys), as: UTF8.self)
        var found: [Match] = []
        try db.query("""
            SELECT f.id,v.key,d.path,f.name FROM files f
            JOIN folders d ON d.id=f.folder JOIN volumes v ON v.id=d.volume
            WHERE f.id>? AND f.id IN (SELECT file_id FROM library_scores WHERE label=? AND score>=?)
            AND (?=0 OR EXISTS (SELECT 1 FROM subject_scans s JOIN subject_hits h ON s.id=h.scan
            WHERE s.file_id=f.id AND s.version=? AND h.score>=? AND h.kind IN (SELECT value FROM json_each(?))
            GROUP BY s.id HAVING count(DISTINCT h.kind)=?))
            ORDER BY f.id LIMIT ?
            """, [.int(after), .text(label), .double(minimum), .int(Int64(keys.count)),
                  .int(Int64(SubjectBoxes.version)), .double(minimum), .text(json), .int(Int64(keys.count)),
                  .int(Int64(limit))]) { r in
            found.append(.init(id: r.int(0), location: .init(volume: r.text(1), folder: r.text(2), name: r.text(3))))
        }
        return found
    }
}

public enum LibraryView: Int, Sendable { case photos, sets, episodes }

public struct LibraryGroup: Sendable {
    public let files: [URL]
    public let title: String
    public let total: Int

    /// The source order determines adjacency. An unanalysed photo is a real gap.
    static func groups(folder: URL, names: [String], matches: Set<String>, view: LibraryView) -> [Self] {
        let sorted = names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        var result: [Self] = [], current: [URL] = []
        func finish() {
            guard let first = current.first else { return }
            let name = switch view {
            case .sets: folder.lastPathComponent
            case .photos: first.lastPathComponent
            case .episodes: folder.lastPathComponent + " · " + first.lastPathComponent
            }
            result.append(Self(files: current, title: name, total: sorted.count))
            current = []
        }
        for name in sorted {
            if matches.contains(name) {
                current.append(folder.appendingPathComponent(name, isDirectory: false))
                if view == .photos { finish() }
            } else if view == .episodes { finish() }
        }
        finish()
        return result
    }
}

extension ThumbnailStore {
    public func libraryScores(_ rows: [LibraryScores]) throws -> Int {
        guard let db = database() else { throw CocoaError(.fileWriteUnknown) }
        let count = try db.subjectIndex.importScores(rows)
        if count > 0 { passive.revision &+= 1 }
        return count
    }

    public func libraryLabels(minimum: Double) throws -> [String: Int] {
        try database()?.subjectIndex.labels(minimum: minimum) ?? [:]
    }

    private func libraryPage(kinds: [SubjectKind], label: String?, minimum: Double, after: Int64) throws -> [SubjectIndex.Match] {
        try Task.checkCancellation()
        guard let db = database() else { throw CocoaError(.fileReadNoSuchFile) }
        return try db.subjectIndex.page(kinds: kinds, label: label, minimum: minimum, after: after, limit: 256)
    }

    private func libraryNames(_ folder: ThumbnailLocation) throws -> [String] {
        guard let db = database() else { return [] }
        return try db.catalogRows(in: folder, names: nil).keys.filter {
            Playlist.imageExtensions.contains(($0 as NSString).pathExtension.lowercased())
        }
    }

    /// Resolve the stable volume key off the store and main actors. No per-hit network calls.
    @concurrent public func librarySearch(kinds: [SubjectKind], label: String?, minimum: Double,
                                         view: LibraryView, filter: LibraryFilter? = nil) async throws -> (groups: [LibraryGroup], offline: Int) {
        var hits: [ThumbnailLocation: Set<String>] = [:], cursor: Int64 = 0
        let scope: ThumbnailLocation?
        if let filter { scope = await facetLocation(filter) } else { scope = nil }
        while true {
            let page: [SubjectIndex.Match]
            if let filter {
                page = try await facetPage(filter, location: scope, after: cursor)
            } else {
                page = try await libraryPage(kinds: kinds, label: label, minimum: minimum, after: cursor)
            }
            guard let last = page.last else { break }
            for hit in page {
                let loc = hit.location
                if filter != nil && !Playlist.imageExtensions.contains((loc.name as NSString).pathExtension.lowercased()) { continue }
                hits[loc.sibling(""), default: []].insert(loc.name)
            }
            cursor = last.id
            await Task.yield()
        }
        let needed = Set(hits.keys.map(\.volume))
        var roots: [String: URL] = [:]
        for m in Self.mounts() {
            let url = URL(fileURLWithPath: m.point, isDirectory: true)
            if m.local && !needed.contains(where: { !$0.hasPrefix("net:") }) { continue }
            let uuid = m.local ? try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString : nil
            let key = ThumbnailLocation.volumeKey(mountPoint: m.point, mountFrom: m.from,
                                                  isLocal: m.local, volumeUUID: uuid)
            if needed.contains(key) { roots[key] = url }
        }
        var groups: [LibraryGroup] = [], offline = 0
        for (location, matches) in hits {
            try Task.checkCancellation()
            guard let root = roots[location.volume] else { offline += matches.count; continue }
            let dir = root.appendingPathComponent(location.folder, isDirectory: true)
            let names = view == .photos ? Array(matches) : try await libraryNames(location)
            groups += LibraryGroup.groups(folder: dir, names: names, matches: matches, view: view)
        }
        groups.sort { $0.files[0].path.localizedStandardCompare($1.files[0].path) == .orderedAscending }
        return (groups, offline)
    }
}
