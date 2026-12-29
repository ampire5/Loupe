import Foundation

/// Watch only folders that actually reach passive analysis. Triggers also
/// cover imports on other connections. Becoming eligible for mask/crop
/// work changes the inputs. Touching access times does not.
struct PassiveFolder: Equatable, Sendable {
    let folder: Int64
    // Folders may recycle rowids after deletion. Files are AUTOINCREMENT.
    let anchor: Int64
    let version: Int64

    static let schema: String = {
        var sql = """
        CREATE TABLE IF NOT EXISTS passive_inputs(folder INTEGER PRIMARY KEY, anchor INTEGER NOT NULL, version INTEGER NOT NULL);
        CREATE TRIGGER IF NOT EXISTS passive_forget AFTER DELETE ON folders BEGIN
            DELETE FROM passive_inputs WHERE folder=OLD.id;
        END;
        """
        let outputs = ["crop_quality", "foreground_maps"]
        for table in ["files", "file_subjects", "subject_scans", "subject_hits", "library_scores"] + outputs {
            for action in ["INSERT", "DELETE", "UPDATE"] {
                // Fresh output is expected during the pass. Losing a row
                // or changing it in place requires verification again.
                if action == "INSERT", outputs.contains(table) { continue }
                let event = table == "files" && action == "UPDATE" ? "UPDATE OF folder,name,size,mtime,width" : action
                let when = action == "UPDATE" && table == "files"
                    ? "WHEN NEW.folder!=OLD.folder OR NEW.name!=OLD.name OR NEW.size!=OLD.size OR NEW.mtime!=OLD.mtime OR (NEW.width>0 AND coalesce(OLD.width,0)<=0)" : ""
                let refs = action == "UPDATE" ? ["OLD", "NEW"] : [action == "INSERT" ? "NEW" : "OLD"]
                let folders = refs.map { ref in
                    if table == "files" { return "\(ref).folder" }
                    let file = table == "subject_hits" ? "(SELECT file_id FROM subject_scans WHERE id=\(ref).scan)" : "\(ref).file_id"
                    return "(SELECT folder FROM files WHERE id=\(file))"
                }
                sql += """
                CREATE TRIGGER IF NOT EXISTS passive_\(table)_\(action) AFTER \(event) ON \(table) \(when) BEGIN
                    UPDATE passive_inputs SET version=version+1 WHERE folder IN (\(folders.joined(separator: ",")));
                END;
                """
            }
        }
        return sql
    }()

    static func read(_ db: SQLiteConnection, seed: Int64) throws -> Self? {
        var result: Self?
        func lookup() throws {
            try db.query("""
                SELECT f.folder,p.anchor,p.version FROM files f JOIN passive_inputs p ON p.folder=f.folder WHERE f.id=?
                """, [.int(seed)]) { result = Self(folder: $0.int(0), anchor: $0.int(1), version: $0.int(2)) }
        }
        try lookup()
        if result == nil {
            try db.run("INSERT OR IGNORE INTO passive_inputs SELECT folder,id,0 FROM files WHERE id=?", [.int(seed)])
            try lookup()
        }
        return result
    }
}
