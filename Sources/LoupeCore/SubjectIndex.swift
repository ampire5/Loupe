import Foundation

/// Derived tables in Catalog.db. The caller serializes access just as for ThumbnailDatabase.
/// No image files or thumbnail bytes are needed, including for the first import.
public final class SubjectIndex {
    // M4 Max, debug, 3,139 real scans in 289 ms at 32 rows per transaction (~3 ms per batch).
    public static let batchSize = 32
    let db: SQLiteConnection

    init(_ db: SQLiteConnection) { self.db = db }

    /// For offline imports with LoupeBench. Never open or reset the thumbnail database here.
    public convenience init(existingCatalog url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { throw CocoaError(.fileNoSuchFile) }
        let db = try SQLiteConnection(path: url.path, pragmas: ["busy_timeout=2000"])
        var format: String?
        try db.query("SELECT value FROM meta WHERE key='format_version'", []) { format = $0.text(0) }
        guard format == String(ThumbnailDatabase.formatVersion) else { throw CocoaError(.fileReadCorruptFile) }
        try db.transaction { try db.execute(Self.schema) }
        self.init(db)
    }

    // Use the same projection for existing rows and live writes. Keep an empty successful
    // scan distinct from an unanalysed file. Never combine boxes from two models into a match.
    private static func insertScans(where predicate: String) -> String {
        """
        INSERT OR IGNORE INTO subject_scans(file_id,analysis,version,applied,searched)
        SELECT file_id,coalesce(json_extract(payload,'$.analysisID'),''),json_extract(payload,'$.version'),
               json_extract(payload,'$.applied'),json_extract(payload,'$.searched')
        FROM (SELECT file_id,CAST(boxes AS TEXT) payload FROM file_subjects WHERE \(predicate))
        WHERE CASE WHEN json_valid(payload) THEN json_extract(payload,'$.version') = \(SubjectBoxes.version) ELSE 0 END
          AND EXISTS(SELECT 1 FROM files WHERE id=file_id);
        """
    }

    static let reset = """
        DROP TABLE IF EXISTS library_review;
        DROP TABLE IF EXISTS library_visits;
        DROP TABLE IF EXISTS library_scores;
        DROP TABLE IF EXISTS subject_hits;
        DROP TABLE IF EXISTS subject_scans;
        """

    static let schema: String = {
        let vision = SubjectKind.vision.map { kind in
            let key = kind == .face ? "faces" : kind == .person ? "people" : kind == .object ? "objects" : "saliency"
            return "SELECT NEW.id, '\(kind.rawValue)', 1.0, value FROM source, json_each(payload,'$.\(key)')"
        }.joined(separator: " UNION ALL ")
        return """
        \(qualitySchema)
        \(foregroundSchema)
        CREATE TABLE IF NOT EXISTS library_review(
            file_id INTEGER NOT NULL, provider TEXT NOT NULL, label TEXT NOT NULL, present INTEGER NOT NULL,
            PRIMARY KEY(file_id,provider,label));
        CREATE TRIGGER IF NOT EXISTS review_forget AFTER DELETE ON files BEGIN
            DELETE FROM library_review WHERE file_id=OLD.id;
        END;
        CREATE TRIGGER IF NOT EXISTS review_change AFTER UPDATE OF size,mtime ON files
        WHEN NEW.size != OLD.size OR NEW.mtime != OLD.mtime BEGIN
            DELETE FROM library_review WHERE file_id=OLD.id;
        END;
        CREATE TABLE IF NOT EXISTS library_visits(folder INTEGER PRIMARY KEY);
        CREATE TRIGGER IF NOT EXISTS library_visit_forget AFTER DELETE ON folders BEGIN
            DELETE FROM library_visits WHERE folder=OLD.id;
        END;
        CREATE TABLE IF NOT EXISTS library_scores(
            file_id INTEGER NOT NULL, provider TEXT NOT NULL, label TEXT NOT NULL, score REAL NOT NULL,
            PRIMARY KEY(file_id,provider,label));
        CREATE INDEX IF NOT EXISTS library_by_label ON library_scores(label,score,file_id);
        CREATE TRIGGER IF NOT EXISTS library_forget AFTER DELETE ON files BEGIN
            DELETE FROM library_scores WHERE file_id=OLD.id;
        END;
        CREATE TRIGGER IF NOT EXISTS library_change AFTER UPDATE OF size,mtime ON files
        WHEN NEW.size != OLD.size OR NEW.mtime != OLD.mtime BEGIN
            DELETE FROM library_scores WHERE file_id=OLD.id;
        END;
        CREATE TABLE IF NOT EXISTS subject_scans(
            id INTEGER PRIMARY KEY, file_id INTEGER NOT NULL, analysis TEXT NOT NULL,
            version INTEGER NOT NULL, applied INTEGER NOT NULL, searched TEXT NOT NULL,
            UNIQUE(file_id,analysis,version));
        CREATE TABLE IF NOT EXISTS subject_hits(
            scan INTEGER NOT NULL, kind TEXT NOT NULL, score REAL NOT NULL, rect TEXT NOT NULL);
        CREATE INDEX IF NOT EXISTS hits_by_kind ON subject_hits(kind,score,scan);
        CREATE INDEX IF NOT EXISTS hits_by_scan ON subject_hits(scan,kind);
        CREATE TRIGGER IF NOT EXISTS subject_remove AFTER DELETE ON subject_scans BEGIN
            DELETE FROM subject_hits WHERE scan=OLD.id;
        END;
        CREATE TRIGGER IF NOT EXISTS subject_forget AFTER DELETE ON files BEGIN
            DELETE FROM subject_scans WHERE file_id=OLD.id;
        END;
        CREATE TRIGGER IF NOT EXISTS subject_change AFTER UPDATE OF size,mtime ON files
        WHEN NEW.size != OLD.size OR NEW.mtime != OLD.mtime BEGIN
            DELETE FROM subject_scans WHERE file_id=OLD.id;
        END;
        CREATE TRIGGER IF NOT EXISTS subject_project AFTER INSERT ON subject_scans BEGIN
            INSERT INTO subject_hits(scan,kind,score,rect)
            WITH source AS (SELECT CAST(boxes AS TEXT) payload FROM file_subjects WHERE file_id=NEW.file_id)
            SELECT NEW.id,json_extract(value,'$.kind'),json_extract(value,'$.score'),json_extract(value,'$.rect')
            FROM source,json_each(payload,'$.detections')
            UNION ALL \(vision);
        END;
        CREATE TRIGGER IF NOT EXISTS subject_record AFTER INSERT ON file_subjects
        WHEN json_valid(CAST(NEW.boxes AS TEXT)) BEGIN
            DELETE FROM subject_scans WHERE file_id=NEW.file_id
                AND version=json_extract(CAST(NEW.boxes AS TEXT),'$.version')
                AND analysis=coalesce(json_extract(CAST(NEW.boxes AS TEXT),'$.analysisID'),'');
            \(insertScans(where: "file_id=NEW.file_id"))
        END;
        """
    }()

    /// One bounded transaction. Resume with the returned cursor, nil at end. Safe to restart.
    public func importBatch(after cursor: Int64, limit: Int) throws -> Int64? {
        guard limit > 0 else { return nil }
        var end: Int64?
        try db.transaction {
            try db.query("SELECT file_id FROM file_subjects WHERE file_id > ? ORDER BY file_id LIMIT ?",
                         [.int(cursor), .int(Int64(limit))]) { end = $0.int(0) }
            if let end {
                try db.run(Self.insertScans(where: "file_id > ? AND file_id <= ?"), [.int(cursor), .int(end)])
            }
        }
        return end
    }

    public func counts(minimumScore: Double) throws -> [SubjectKind: Int] {
        var result: [SubjectKind: Int] = [:]
        try db.query("""
            SELECT h.kind,count(DISTINCT s.file_id) FROM subject_hits h JOIN subject_scans s ON s.id=h.scan
            WHERE s.version=? AND h.score>=? GROUP BY h.kind
            """, [.int(Int64(SubjectBoxes.version)), .double(minimumScore)]) { row in
            if let kind = SubjectKind(rawValue: row.text(0)) { result[kind] = Int(row.int(1)) }
        }
        return result
    }

    public struct Match: Sendable {
        public let id: Int64
        public let location: ThumbnailLocation
    }

    /// All requested categories must occur together in a single analysis. Page by file ID.
    public func matches(all kinds: [SubjectKind], minimumScore: Double, after cursor: Int64,
                        limit: Int) throws -> [Match] {
        let names = Set(kinds.flatMap(\.parts).map(\.rawValue))
        guard !names.isEmpty, limit > 0 else { return [] }
        let json = String(decoding: try JSONEncoder().encode(names), as: UTF8.self)
        var result: [Match] = []
        try db.query("""
            WITH matched AS (
                SELECT s.file_id FROM subject_hits h JOIN subject_scans s ON s.id=h.scan
                WHERE h.kind IN (SELECT value FROM json_each(?)) AND h.score>=? AND s.version=? AND s.file_id>?
                GROUP BY s.id HAVING count(DISTINCT h.kind)=?
            )
            SELECT DISTINCT f.id,v.key,d.path,f.name FROM matched m JOIN files f ON f.id=m.file_id
            JOIN folders d ON d.id=f.folder JOIN volumes v ON v.id=d.volume ORDER BY f.id LIMIT ?
            """, [.text(json), .double(minimumScore), .int(Int64(SubjectBoxes.version)), .int(cursor),
                  .int(Int64(names.count)), .int(Int64(limit))]) { row in
            result.append(Match(id: row.int(0), location: .init(volume: row.text(1), folder: row.text(2), name: row.text(3))))
        }
        return result
    }
}

extension ThumbnailStore {
    /// A caller preparing Library can yield between pages and resume from its last cursor.
    /// An unchanged cursor means pause until the current viewer load ends.
    /// The viewer never starts a catalog scan just to display a photo.
    public func importSubjectBatch(after cursor: Int64) throws -> Int64? {
        try Task.checkCancellation()
        guard activity != .current else { return cursor }
        return try database()?.subjectIndex.importBatch(after: cursor, limit: SubjectIndex.batchSize)
    }

    public func subjectCounts(minimumScore: Double) throws -> [SubjectKind: Int] {
        try Task.checkCancellation()
        return try database()?.subjectIndex.counts(minimumScore: minimumScore) ?? [:]
    }

    public func subjectMatches(all kinds: [SubjectKind], minimumScore: Double, after cursor: Int64,
                               limit: Int) throws -> [SubjectIndex.Match] {
        try Task.checkCancellation()
        return try database()?.subjectIndex.matches(all: kinds, minimumScore: minimumScore,
                                                    after: cursor, limit: limit) ?? []
    }
}
