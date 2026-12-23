import Foundation

/// Temporal evidence is independent of the user's viewing speed and crop preferences.
package enum SequenceEvidence {
    package enum Phase:String,Sendable { case onset = "Onset", peak = "Peak", release = "Release" }
    package struct Run {
        package let range:ClosedRange<Int>
        package let peak:Int
        package let strength:Double
    }

    /// Bridge a single miss. A held signal gets one peak near its leading edge.
    package static func runs(count:Int, continuous:(Int)->Bool, confidence:(Int)->Double) -> [Run] {
        var result = [Run]()
        var start = 0, best = 0, last = 0, hits = 0
        func finish() {
            if hits >= 2 {
                result.append(Run(range:start...last,peak:best,
                                  strength:confidence(best)+min(0.12,Double(hits)*0.02)))
            }
            hits = 0
        }
        for i in 0..<count {
            if Task.isCancelled { return [] }
            if hits > 0 && (i-last > 2 || !continuous(i)) { finish() }
            guard confidence(i) > 0 else { continue }
            if hits == 0 { start = i; best = i }
            if i-start <= 2 && confidence(i) > confidence(best) { best = i }
            hits += 1
            last = i
        }
        finish()
        return result
    }

    struct Change:Sendable {
        let id:Int64, size:Int64, modified:Double, catalog:String
        let scores:[String:Double]
    }

    // Read a whole folder in natural order even when every preview was already classified.
    @concurrent static func changes(path:String,seed:Int64,setup:DetectorSetup) async throws -> [Change] {
        let rules = await CameraAction.rules.value
        let db = try SQLiteConnection(path:path,pragmas:[],readOnly:true)
        let index = SubjectIndex(db)
        let framing = DetectorFraming(setup)
        var files = [(id:Int64,size:Int64,modified:Double,name:String)]()
        var catalog = ""
        try db.query("SELECT value FROM meta WHERE key='catalog_id'",[]) { catalog = $0.text(0) }
        try db.query("SELECT id,size,mtime,name FROM files WHERE folder=(SELECT folder FROM files WHERE id=?)",[.int(seed)]) { row in
            try Task.checkCancellation()
            let name = row.text(3)
            if Playlist.imageExtensions.contains((name as NSString).pathExtension.lowercased()) {
                files.append((row.int(0),row.int(1),row.double(2),name))
            }
        }
        files.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        var saved = [Int64:[String:Double]](), next = saved
        var confidence = Array(repeating:0.0,count:files.count)
        for start in stride(from:0,to:files.count,by:32) {
            try Task.checkCancellation()
            let batch = files[start...].prefix(32)
            let ids = batch.map(\.id)
            let json = String(decoding:try JSONEncoder().encode(ids),as:UTF8.self)
            var cues = [Int64:[CameraAction]]()
            try db.query("""
                SELECT file_id,provider,label,score FROM library_scores
                WHERE file_id IN (SELECT value FROM json_each(?)) AND score>=0.5
                """,[.text(json)]) { r in
                let id = r.int(0), provider = r.text(1), label = r.text(2)
                if provider == "sequence-v1" { saved[id,default:[:]][label] = r.double(3) }
                else if let rule = rules.first(where:{ $0.provider == provider && $0.label == label }) {
                    cues[id,default:[]] += CameraAction.cues(rule,score:r.double(3))
                }
            }

            var full = [Int64:SubjectBoxes]()
            try db.query("SELECT file_id,boxes FROM file_subjects WHERE file_id IN (SELECT value FROM json_each(?))",[.text(json)]) {
                full[$0.int(0)] = try? JSONDecoder().decode(SubjectBoxes.self,from:$0.blob(1))
            }
            let boxes = try index.compositionSubjects(ids,full:full,setup:setup)
            for i in batch.indices {
                let id = files[i].id
                if let box = boxes[id], box.applied, box.version == SubjectBoxes.version, !box.detections.isEmpty {
                    let scene = MontageEdit.analyze(boxes:box,plans:[],options:CompositionOptions(),pose:false,framing:framing)
                    if scene.interactions.contains(where:{ $0.members.count >= 2 }) {
                        next[id,default:[:]]["event:sequence-proximity"] = 1
                    }
                }
                for cue in cues[id] ?? [] {
                    if cue.signalsAccent { confidence[i] = max(confidence[i],cue.confidence) }
                    if let box = boxes[id], box.applied, box.version == SubjectBoxes.version, let grounded = cue.grounded(in:box,framing:framing), grounded.members.count >= 2 {
                        next[id,default:[:]]["event:sequence-interaction"] = 1
                    }
                }
            }
            await Task.yield()
        }
        for run in runs(count:files.count,continuous:{ _ in true },confidence:{ confidence[$0] }) {
            for i in run.range {
                let phase = i == run.peak ? "peak" : i < run.peak ? "onset" : "release"
                next[files[i].id,default:[:]]["event:sequence-"+phase] = 1
            }
        }
        return files.compactMap { file in
            guard saved[file.id] != next[file.id] else { return nil }
            return Change(id:file.id,size:file.size,modified:file.modified,catalog:catalog,scores:next[file.id] ?? [:])
        }
    }
}

extension SubjectIndex {
    func applySequence(_ changes:ArraySlice<SequenceEvidence.Change>) throws {
        try db.transaction {
            for c in changes {
                try Task.checkCancellation()
                var valid = false
                try db.query("""
                    SELECT 1 FROM files WHERE id=? AND size=? AND mtime=?
                    AND (SELECT value FROM meta WHERE key='catalog_id')=?
                    """,[.int(c.id),.int(c.size),.double(c.modified),.text(c.catalog)]) { _ in valid = true }
                guard valid else { continue }
                try db.run("DELETE FROM library_scores WHERE file_id=? AND provider='sequence-v1'",[.int(c.id)])
                for (key,value) in c.scores {
                    try db.run("INSERT INTO library_scores VALUES(?,'sequence-v1',?,?)",[.int(c.id),.text(key),.double(value)])
                }
            }
        }
    }
}
