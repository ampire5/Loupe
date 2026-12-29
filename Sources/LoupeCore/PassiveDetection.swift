import CryptoKit
import Foundation

extension DetectorSetup {
    /// Independent passes let a new second detector reuse an existing primary scan.
    var passes: [DetectorSetup] {
        guard detects else { return [] }
        var primary = self
        primary.supplementalModel = ""
        primary.supplementalLabels = []
        guard usesSupplement else { return [primary] }
        var extra = primary
        extra.model = supplementalModel
        extra.classes = classes.filter { supplementalLabels.contains($0.label) }
        return [primary, extra]
    }
}

struct PassiveDetection: Sendable {
    let setup: DetectorSetup
    let key: String
    let full: String
    let combined: String

    init(_ setup: DetectorSetup, combined: String) {
        self.combined = combined
        self.setup = setup
        full = setup.analysisID
        key = "preview:" + Data(SHA256.hash(data: Data(full.utf8))).base64EncodedString()
    }

    func covered(by scans: Set<String>) -> Bool {
        scans.contains(combined) || scans.contains(key) || scans.contains(full) || scans.contains { $0.hasPrefix(full + "|supplement=") }
    }

    @concurrent static func run(_ passes: [Self], jpeg: Data, prior: SubjectBoxes?) async throws
        -> [(PassiveDetection, [SubjectBoxes.Detection])] {
        try Task.checkCancellation()
        guard let image = ThumbnailMaker.decodeImage(jpeg) else { return [] }
        var people = [CGRect]()
        if passes.contains(where: { $0.setup.lookPeople }) {
            if let prior, prior.applied, prior.searched.contains(.person) { people = prior.people }
            else if let vision = SubjectDetector.boxes(from: image, chain: [.person], shouldContinue: { !Task.isCancelled }) {
                people = vision.people
            } else { return [] }
        }
        var results = [(PassiveDetection, [SubjectBoxes.Detection])]()
        for pass in passes {
            try Task.checkCancellation()
            if let hits = ModelDetector.detections(in: image, people: people, setup: pass.setup,
                                                   shouldContinue: { !Task.isCancelled }) {
                results.append((pass, hits))
            }
        }
        return results
    }
}

extension SubjectIndex {
    func primaryHits(_ file: Int64, pass: PassiveDetection) throws -> [SubjectBoxes.Detection]? {
        var result: [SubjectBoxes.Detection]?
        try db.query("""
            SELECT h.kind,h.score,h.rect FROM subject_scans s LEFT JOIN subject_hits h ON h.scan=s.id
            WHERE s.id=(SELECT id FROM subject_scans WHERE file_id=? AND version=? AND applied=1
                AND analysis IN (?,?) ORDER BY analysis=? DESC LIMIT 1)
            """, [.int(file), .int(Int64(SubjectBoxes.version)), .text(pass.full), .text(pass.key), .text(pass.full)]) { row in
            if result == nil { result = [] }
            guard !row.isNull(0), let kind = SubjectKind(rawValue: row.text(0)), kind.isCustom else { return }
            let rect = try JSONDecoder().decode(CGRect.self, from: Data(row.text(2).utf8))
            result?.append(.init(kind: kind, rect: rect, score: row.double(1)))
        }
        return result
    }

    // A preview can answer object searches, but must never replace full-size framing evidence.
    func savePreview(_ file: ThumbnailStore.File, results: [(PassiveDetection, [SubjectBoxes.Detection])]) throws {
        guard !results.isEmpty else { return }
        try db.transaction {
            var valid = false
            try db.query("""
                SELECT 1 FROM files WHERE id=? AND size=? AND mtime=?
                AND (SELECT value FROM meta WHERE key='catalog_id')=?
                """, [.int(file.id), .int(file.size), .double(file.modified), .text(file.catalog)]) { _ in valid = true }
            guard valid else { return }
            for (pass, hits) in results {
                let kinds = String(decoding: try JSONEncoder().encode(pass.setup.kinds), as: UTF8.self)
                var covered = false
                try db.query("SELECT 1 FROM subject_scans WHERE file_id=? AND analysis=? AND version=?",
                             [.int(file.id), .text(pass.key), .int(Int64(SubjectBoxes.version))]) { _ in covered = true }
                if covered { continue }
                let scan = try db.run("""
                    INSERT INTO subject_scans(file_id,analysis,version,applied,searched) VALUES(?,?,?,1,?)
                    """, [.int(file.id), .text(pass.key), .int(Int64(SubjectBoxes.version)), .text(kinds)])
                // subject_project mirrors the framing row on insert. This scan owns only its own hits.
                try db.run("DELETE FROM subject_hits WHERE scan=?", [.int(scan)])
                for hit in hits {
                    let rect = String(decoding: try JSONEncoder().encode(hit.rect), as: UTF8.self)
                    try db.run("INSERT INTO subject_hits VALUES(?,?,?,?)",
                               [.int(scan), .text(hit.kind.rawValue), .double(hit.score), .text(rect)])
                }
            }
        }
    }
}

extension SubjectIndex {
    /// Read-only composition evidence. Keep the full detector cache separate:
    /// preview scans have no pose data and cannot satisfy a full analysis request.
    func compositionSubjects(_ files:[Int64], full:[Int64:SubjectBoxes], setup:DetectorSetup) throws -> [Int64:SubjectBoxes] {
        let identity = setup.analysisID
        let passes = setup.passes.map { PassiveDetection($0,combined:identity) }
        guard !passes.isEmpty else { return full }
        var result = full
        let missing = files.filter { id in
            guard let b = full[id], b.applied, b.version == SubjectBoxes.version else {
                result[id] = nil
                return true
            }
            if b.analysisID == identity { return false }
            // Retain ordinary Vision rectangles across detector changes.
            if b.analysisID != passes.first?.full { result[id]?.detections = [] }
            return true
        }
        guard !missing.isEmpty else { return result }
        let decoder = JSONDecoder()
        let keys = passes.map(\.key)
        let marks = keys.map { _ in "?" }.joined(separator:",")
        var hits = [Int64:[SubjectBoxes.Detection]]()
        try db.query("""
            SELECT s.file_id,s.analysis,h.kind,h.score,h.rect
            FROM subject_scans s JOIN subject_hits h ON h.scan=s.id
            WHERE s.file_id IN (SELECT value FROM json_each(?)) AND s.version=? AND s.applied=1
            AND s.analysis IN (\(marks)) ORDER BY s.file_id,s.id,h.rowid
            """,[.text(String(decoding:try JSONEncoder().encode(missing),as:UTF8.self)),
                 .int(Int64(SubjectBoxes.version))] + keys.map(SQLiteValue.text)) { row in
            let id = row.int(0)
            if row.text(1) == keys[0], result[id]?.analysisID == passes[0].full { return }
            guard let kind = SubjectKind(rawValue:row.text(2)), kind.isCustom,
                  let rect = try? decoder.decode(CGRect.self,from:Data(row.text(4).utf8)),
                  !rect.isEmpty, CGRect(x:0,y:0,width:1,height:1).intersects(rect) else { return }
            hits[id,default:[]].append(.init(kind:kind,rect:rect,score:row.double(3)))
        }
        for (id,found) in hits {
            var boxes = result[id] ?? SubjectBoxes(faces:[],people:[],objects:[],saliency:[],searched:[],proxySide:0)
            let precise = Set(boxes.detections.map(\.kind))
            boxes.detections += ModelDetector.merged(found.filter { !precise.contains($0.kind) })
            result[id] = boxes
        }
        return result
    }
}

extension ThumbnailStore {
    package func compositionSubjects(_ urls:[URL], setup:DetectorSetup?) -> [URL:SubjectBoxes] {
        guard let setup else { return subjects(urls) }
        let byID = Dictionary(urls.compactMap { url in ids[url].map { ($0,url) } },uniquingKeysWith:{ a,_ in a })
        guard !byID.isEmpty else { return [:] }
        let files = Array(byID.keys)
        let rows = perform("composition subjects") { db in
            let full = try db.subjects(files)
            return try db.subjectIndex.compositionSubjects(files,full:full,setup:setup)
        }
        guard let rows else { return subjects(urls) }
        return Dictionary(uniqueKeysWithValues:rows.compactMap { id,boxes in byID[id].map { ($0,boxes) } })
    }
}
