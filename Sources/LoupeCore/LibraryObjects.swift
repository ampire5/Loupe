import Foundation

/// Counts refine an object, while a plain object key means any positive count.
/// The same key is used by the detector index and the optional score provider.
public enum LibraryObjects {
    public static func family(_ key: String) -> String? {
        if key.hasPrefix("object:") { return key }
        let parts = key.split(separator: ":")
        guard let last = parts.last, let n = Int(last), n > 0 else { return nil }
        if parts.count == 2, parts[0] == "visible" { return "object:person" }
        if parts.count == 3, parts[0] == "count" { return "object:" + parts[1] }
        return nil
    }

    public static func attention(_ key: String, terms: [String: LibraryTerm]) -> Double? {
        guard let family = family(key) else { return terms[key]?.attention }
        let kind = family.dropFirst(7)
        let first = kind == "person" ? "visible:1" : "count:\(kind):1"
        return terms[family]?.attention ?? terms[first]?.attention ?? terms[key]?.attention
    }

    public static func title(_ key: String, terms: [String: LibraryTerm], russian: Bool) -> String {
        if let term = terms[key] { return russian ? term.ru : term.en }
        if key.hasPrefix("person:") { return String(key.dropFirst(7)) }
        switch key {
        case "event:sequence-proximity": return russian ? "Эвристика · Объекты рядом" : "Heuristic · Proximity"
        case "event:sequence-interaction": return russian ? "Эвристика · Взаимодействие" : "Heuristic · Interaction"
        case "event:sequence-onset": return russian ? "Эвристика · Начало" : "Heuristic · Onset"
        case "event:sequence-peak": return russian ? "Эвристика · Акцент" : "Heuristic · Peak"
        case "event:sequence-release": return russian ? "Эвристика · Завершение" : "Heuristic · Release"
        default: break
        }
        if key.hasPrefix("event:") { return String(key.dropFirst(6)) }
        guard let family = family(key) else { return key }
        let kind = String(family.dropFirst(7))
        let dictionary = terms[family] ?? terms["count:\(kind):1"]
        let name: String
        if let dictionary {
            name = (russian ? dictionary.ru : dictionary.en).replacingOccurrences(of: #"\s*×\s*1$"#, with: "", options: .regularExpression)
        } else {
            switch kind {
            case "person": name = russian ? "Люди в кадре" : "People in frame"
            case "face": name = russian ? "Лицо" : "Face"
            case "faces": name = russian ? "Несколько лиц" : "Multiple faces"
            case "object": name = russian ? "Объект" : "Object"
            case "saliency": name = russian ? "Область внимания" : "Saliency"
            default: name = kind.replacingOccurrences(of: "-", with: " ").capitalized
            }
        }
        return key == family ? name : name + " × " + String(key.split(separator: ":").last ?? "")
    }

    /// The caller supplies eligible(id) to keep photo and folder queries local.
    /// A photo may have several boxes, providers and count labels for one kind.
    static let scores = """
        SELECT e.id AS file_id, CASE
          WHEN s.label GLOB 'visible:*' THEN 'object:person'
          WHEN s.label GLOB 'count:*' THEN 'object:' || substr(s.label,7,instr(substr(s.label,7),':')-1)
          ELSE s.label END AS label, s.score
        FROM eligible e CROSS JOIN library_scores s ON s.file_id=e.id
        WHERE s.score>=0.5 AND (s.label GLOB 'count:?*:[1-9]*' OR s.label GLOB 'visible:[1-9]*' OR s.label GLOB 'object:?*')
        UNION ALL
        SELECT e.id,'object:' || h.kind,h.score FROM eligible e
        CROSS JOIN subject_scans a ON a.file_id=e.id
        JOIN subject_hits h ON h.scan=a.id
        WHERE a.version=\(SubjectBoxes.version) AND h.score>=0.5 AND h.kind<>'saliency'
        """

    /// Use the label and kind indexes for a single topic instead of projecting
    /// every category for every file. All user-provided names are bound values.
    static func source(_ key: String, labels: [String]? = nil) -> (sql: String, args: [SQLiteValue]) {
        let direct = "SELECT file_id,score FROM library_scores WHERE label=? AND score>=0.5"
        guard key.hasPrefix("object:") else { return (direct, [.text(key)]) }
        let kind = String(key.dropFirst(7))
        let detector = """
            SELECT a.file_id,h.score FROM subject_hits h JOIN subject_scans a ON a.id=h.scan
            WHERE h.kind=? AND h.score>=0.5 AND h.kind<>'saliency' AND a.version=\(SubjectBoxes.version)
            """
        if let labels, let json = try? JSONEncoder().encode(labels) {
            return ("""
                SELECT file_id,score FROM library_scores WHERE label IN (SELECT value FROM json_each(?)) AND score>=0.5
                UNION ALL \(detector)
                """, [.text(String(decoding: json, as: UTF8.self)), .text(kind)])
        }
        let prefix = "count:" + kind + ":"
        let visible = kind == "person" ? "UNION ALL SELECT file_id,score FROM library_scores WHERE label GLOB 'visible:[1-9]*' AND score>=0.5" : ""
        return ("""
            \(direct)
            UNION ALL SELECT file_id,score FROM library_scores
              WHERE label>=? AND label<? AND score>=0.5 AND label GLOB 'count:?*:[1-9]*'
            \(visible)
            UNION ALL \(detector)
            """, [.text(key), .text(prefix + "1"), .text(prefix + ":"), .text(kind)])
    }
}

extension SubjectIndex {
    /// At catalog scope the label index supplies counts and high-scoring
    /// covers without ranking every matching file. See collections-rendering.md.
    func catalogFacets() throws -> [LibraryFacet] {
        var rows = [LibraryFacet]()
        var members = [String: [String]](), covers = [String: [Int64]]()
        try db.query("""
            SELECT s.label,COUNT(DISTINCT s.file_id),
                (SELECT group_concat(file_id) FROM (
                    SELECT DISTINCT file_id FROM library_scores z
                    WHERE z.label=s.label AND z.score>=0.5 ORDER BY score DESC LIMIT 12))
            FROM library_scores s WHERE s.score>=0.5 GROUP BY s.label
            """, []) { row in
            try Task.checkCancellation()
            let key = row.text(0)
            let ids = row.text(2).split(separator: ",").compactMap { Int64($0) }
            if let family = LibraryObjects.family(key) {
                members[family, default: []].append(key)
                if covers[family, default: []].count < 12 {
                    covers[family, default: []].append(contentsOf: ids)
                }
                if key == family { return }
            }
            rows.append(.init(id: key, count: Int(row.int(1)), covers: ids))
        }
        try db.query("""
            SELECT DISTINCT h.kind FROM subject_hits h JOIN subject_scans a ON a.id=h.scan
            WHERE h.score>=0.5 AND h.kind<>'saliency' AND a.version=\(SubjectBoxes.version)
            """, []) { row in
            let key = "object:" + row.text(0)
            if members[key] == nil { members[key] = [] }
        }
        for key in members.keys.sorted() {
            try Task.checkCancellation()
            let source = LibraryObjects.source(key, labels: members[key])
            try db.query("SELECT COUNT(DISTINCT file_id),MIN(file_id) FROM (\(source.sql))", source.args) { row in
                guard row.int(0) > 0 else { return }
                let ids = covers[key] ?? []
                rows.append(.init(id: key, count: Int(row.int(0)), covers: ids.isEmpty ? [row.int(1)] : Array(ids.prefix(12))))
            }
        }
        return rows
    }
}
