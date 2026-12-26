import Foundation

/// Only cached previews cross this boundary. The worker never opens an original.
package struct PassivePreview: Sendable {
    package let primaryModel: String
    package let primaryHits: [SubjectBoxes.Detection]?
    package let missingProviders: Set<String>
    package let existingScores: [String: [String: Double]]
    package let file: Int64
    package let position: Int
    package let jpeg: Data
    package let boxes: SubjectBoxes?
    package let catalog: String
    package let modified: Double
    package let size: Int64
}

package typealias PreviewClassifier = @Sendable ([PassivePreview]) async throws -> [LibraryScores]

struct PassiveLibrary {
    var enabled = false
    var cropQuality = false
    var analyzeDirector = false
    var requiredProviders = Set<String>()
    var fast: PriorityPreview?
    var focus = [PriorityPreview.Item]()
    var running = [PriorityPreview.Item]()
    var focusDeadline = ContinuousClock.now
    var classifier: PreviewClassifier?
    struct Visit: Sendable {
        let seed: Int64
        let directory: URL
        let location: ThumbnailLocation
    }
    var sequenceSetup = DetectorSetup()
    var passes = [PassiveDetection]()
    var cursor: Int64?
    let maskAnalyzer = ForegroundAnalyzer()
    var maskQueue = [URL]()
    var maskDue = ContinuousClock.now
    var hasWork: Bool { !maskQueue.isEmpty || cursor != nil || !pending.isEmpty || !light.isEmpty }
    var pending = [Visit]()
    var light = [Int64]()
    var worker: Task<Void, Never>?
    var processing = false
    var deadline = ContinuousClock.now
    var revision = 0
    var paused = false
    var last: (window: Int, url: URL)?
    // One preview batch per process, no parallel workers. See collections-rendering.md.
    static let batch = SubjectIndex.batchSize
    static let delay: Duration = .milliseconds(900)
}

extension ThumbnailStore {
    package func disablePassiveLibrary() {
        passive.enabled = false
        resetPassiveJobs()
    }

    package func enablePassiveLibrary(_ classifier: PreviewClassifier?, providers: Set<String> = [], detector: DetectorSetup = .init(),
                                      priority: PriorityPreview? = nil, cropQuality: Bool = false, analyzeDirector:Bool = false) {
        let fast = priority.flatMap { classifier != nil && providers.contains($0.provider) ? $0 : nil }
        let passes = detector.passes.map { PassiveDetection($0, combined: detector.analysisID) }
        if passive.enabled, passive.analyzeDirector == analyzeDirector, passive.cropQuality == cropQuality, passive.fast?.provider == fast?.provider, passive.requiredProviders == providers,
           passive.passes.map(\.key) == passes.map(\.key),
           (passive.classifier == nil) == (classifier == nil) { return }
        passive.worker?.cancel()
        passive.fast = fast
        passive.maskQueue = []
        passive.cropQuality = cropQuality
        passive.analyzeDirector = analyzeDirector
        passive.focus = []
        passive.sequenceSetup = detector
        passive.passes = passes
        passive.cursor = !passes.isEmpty || (classifier != nil && !providers.isEmpty) ? 0 : nil
        passive.deadline = .now + PassiveLibrary.delay
        if !providers.isEmpty { passive.light.removeAll() }
        passive.requiredProviders = providers
        passive.enabled = true
        passive.classifier = classifier
        if fast != nil || cropQuality, let (id, window) = windows.first(where: { $0.value.request.isKey }) {
            passiveRequest(id, window.request, changed:true)
            pump()
        }
        schedulePassive()
    }

    package static let passiveLabelsChanged = Notification.Name("Loupe.passiveLabelsChanged")
    package var libraryRevision: Int { passive.revision }

    package func pausePassiveLibrary(_ pause: Bool) {
        passive.paused = pause
        if pause { passive.worker?.cancel() } else { pump(); schedulePassive() }
    }

    func resetPassiveJobs() {
        passive.worker?.cancel()
        passive.cursor = nil
        passive.maskQueue = []
        passive.pending.removeAll()
        passive.light.removeAll()
        passive.focus = []
        passive.last = nil
        passive.revision &+= 1
    }

    package func passiveInput() {
        guard passive.enabled else { return }
        passive.deadline = .now + PassiveLibrary.delay
        if passive.processing && passive.running.isEmpty { passive.worker?.cancel() }
    }

    func passiveRequest(_ window: Int, _ request: ThumbnailRequest, changed: Bool) {
        guard passive.enabled, wantsDisk, request.isKey || changed, !request.files.isEmpty else { return }
        let url = request.files[request.files.indices.contains(request.current) ? request.current : 0]
        guard changed || passive.last?.window != window || passive.last?.url != url else { return }
        let foreground = request.isKey || !windows.contains { $0.key != window && $0.value.request.isKey }
        if foreground {
            passiveInput()
            focusPreviews(request)
            passive.last = (window, url)
            if !request.isHome, request.files.indices.contains(request.current) {
                let near = [0,1,-1,2,-2].compactMap { offset -> URL? in
                    let i = request.current+offset
                    return request.files.indices.contains(i) ? request.files[i] : nil
                }
                prioritizeMasks(near)
            }
        }
        guard let id = ids[url], !provisional.contains(url) else { return }
        if changed {
            guard let db = database() else { return }
            _ = try? db.subjectIndex.db.run("""
                INSERT OR IGNORE INTO library_visits(folder)
                SELECT folder FROM files WHERE id=?
                """, [.int(id)])
            passive.revision &+= 1
        }
        if changed || !request.isHome {
            queueObjects(id)
            queuePreviews(id, url: url, foreground: foreground)
        }
        schedulePassive()
    }

    func queueObjects(_ id: Int64) {
        guard passive.requiredProviders.isEmpty else { return }
        passive.light.removeAll { $0 == id }
        if passive.light.count == PassiveLibrary.batch { passive.light.removeFirst() }
        passive.light.append(id)
    }

    func queuePreviews(_ id: Int64, url: URL, foreground: Bool = true) {
        guard passive.cropQuality || passive.classifier != nil || !passive.passes.isEmpty else { return }
        let dir = url.deletingLastPathComponent()
        guard let folder = folders[dir], !folder.provisional, let location = folder.location else { return }
        if !foreground, passive.pending.contains(where: { $0.directory == dir }) { return }
        passive.pending.removeAll { $0.directory == dir }
        if passive.pending.count == PassiveLibrary.batch { passive.pending.removeFirst() }
        let visit = PassiveLibrary.Visit(seed: id, directory: dir, location: location)
        if foreground { passive.pending.append(visit) }
        else { passive.pending.insert(visit, at:0) }
        schedulePassive()
    }

    var maskReady:Bool {
        guard let url = passive.maskQueue.first else { return false }
        if let item = made[url], item.stamp == listed[url] { return true }
        return stored.contains(url) && !uncommitted.contains(url)
    }

    func schedulePassive() {
        guard passive.enabled, wantsDisk, !passive.paused, !aheadPaused, passive.worker == nil,
              activity == .idle, focusReady || maskReady || (passive.focus.isEmpty && jobs.isEmpty && uncommitted.isEmpty && passive.hasWork) else { return }
        passive.worker = Task(priority: .background) { [weak self] in
            await self?.drainPassive()
        }
    }

    private func drainPassive() async {
        defer {
            passive.processing = false
            passive.worker = nil
            schedulePassive()
        }
        while !Task.isCancelled, wantsDisk, !passive.paused, passive.hasWork || !passive.focus.isEmpty {
            if !passive.focus.isEmpty && (focusReady || !maskReady) {
                guard activity == .idle, focusReady else { return }
                if passive.focusDeadline > .now {
                    try? await Task.sleep(until: passive.focusDeadline, clock: .continuous)
                    continue
                }
                guard let db = database() else { passive.focus = []; return }
                await classifyFocus(db)
                continue
            }
            if let url = passive.maskQueue.first {
                if passive.maskDue > .now {
                    try? await Task.sleep(until:passive.maskDue,clock:.continuous)
                    continue
                }
                guard activity == .idle, maskReady || (jobs.isEmpty && uncommitted.isEmpty) else { return }
                guard let db = database() else { passive.maskQueue = []; continue }
                guard let id = ids[url], !provisional.contains(url) else {
                    passive.maskQueue.removeFirst()
                    continue
                }
                passive.processing = true
                let finished = try? await measureForeground(seed:id,db:db,priority:url)
                passive.processing = false
                if Task.isCancelled || finished == false { return }
                if passive.maskQueue.first == url { passive.maskQueue.removeFirst() }
                continue
            }
            if passive.deadline > .now {
                try? await Task.sleep(until: passive.deadline, clock: .continuous)
                continue
            }
            guard activity == .idle, jobs.isEmpty, uncommitted.isEmpty else { return }
            guard let db = database() else {
                passive.cursor = nil
                passive.light.removeAll()
                passive.pending.removeAll()
                return
            }
            if let id = passive.light.popLast() {
                try? projectObjects(id, db)
                await Task.yield()
                continue
            }
            let visit = passive.pending.last
            let classifier = passive.classifier
            passive.processing = true
            var next: Int64?
            do {
                let seed: Int64
                if let visit { seed = visit.seed }
                else if let cursor = passive.cursor {
                    let candidate = try await Self.nextPassiveFolder(db.subjectIndex.db.path, after: cursor)
                    try Task.checkCancellation()
                    guard let candidate else { passive.cursor = nil; return }
                    seed = candidate.seed
                    next = candidate.folder
                } else { return }
                let vectors = visit != nil && passive.analyzeDirector ? directorCache(db) : nil
                let files = try await Self.missingPreviews(db.subjectIndex.db.path, seed: seed,
                    providers: passive.requiredProviders, passes: passive.passes, classify: classifier != nil, includeAnalyzed:vectors != nil)
                try Task.checkCancellation()
                // Start with the viewed batch. Preserve sequence order for temporal classifiers.
                let current = visit == nil ? 0 : (files.firstIndex { $0.id == seed } ?? 0)
                let start = current - current % PassiveLibrary.batch
                var cachedIDs = Set<Int64>()
                var batch = [PassivePreview]()
                var maskBatch = 0
                var changedSubjects = false
                defer {
                    if changedSubjects, let visit {
                        NotificationCenter.default.post(name:Self.passiveLabelsChanged,object:visit.directory)
                    }
                    if maskBatch > 0, let visit {
                        NotificationCenter.default.post(name:Self.personMasksReady,object:visit.directory)
                    }
                }
                for index in files.indices {
                    let position = (start + index) % files.count
                    let file = files[position]
                    await Task.yield()
                    try Task.checkCancellation()
                    guard activity == .idle, jobs.isEmpty, uncommitted.isEmpty else { return }
                    if visit == nil {
                        if position.isMultiple(of: PassiveLibrary.batch) {
                            cachedIDs = try db.hasThumbnail(files[position...].prefix(PassiveLibrary.batch).map(\.id))
                        }
                        guard cachedIDs.contains(file.id) else { continue }
                    }
                    guard file.needsPreview else { continue }
                    let jpeg: Data
                    if let cached = try db.thumbnail(file.id)?.jpeg {
                        jpeg = cached
                    } else {
                        guard let visit, let made = try await makePassivePreview(file, visit, db) else { continue }
                        jpeg = made
                    }
                    // Reuse the current JPEG instead of parking all masks
                    // behind detection, sequence analysis and quality scoring.
                    if let visit, passive.cropQuality {
                        guard try await measureForeground(seed:seed,db:db,preview:(file,jpeg)) else { return }
                        maskBatch += 1
                        if maskBatch == PassiveLibrary.batch {
                            NotificationCenter.default.post(name:Self.personMasksReady,object:visit.directory)
                            maskBatch = 0
                        }
                    }
                    let boxes = try db.subjects([file.id])[file.id]
                    if !file.passes.isEmpty {
                        let results = try await PassiveDetection.run(file.passes, jpeg: jpeg, prior: boxes)
                        try Task.checkCancellation()
                        guard database() === db else { return }
                        try db.subjectIndex.savePreview(file, results: results)
                        if !results.isEmpty { passive.revision &+= 1; changedSubjects = true }
                    }
                    guard file.missing, let classifier else { continue }
                    var existing = [String: [String: Double]]()
                    if !file.missingProviders.isEmpty {
                        try db.subjectIndex.db.query("SELECT provider,label,score FROM library_scores WHERE file_id=?", [.int(file.id)]) {
                            if passive.requiredProviders.contains($0.text(0)) {
                                existing[$0.text(0), default: [:]][$0.text(1)] = $0.double(2)
                            }
                        }
                    }
                    let primary = passive.passes.first
                    let hits = try primary.flatMap { try db.subjectIndex.primaryHits(file.id, pass: $0) }
                    let model = primary.map { URL(fileURLWithPath: $0.setup.model).lastPathComponent } ?? ""
                    batch.append(PassivePreview(primaryModel: model, primaryHits: hits,
                                                missingProviders: file.missingProviders, existingScores: existing,
                                                file: file.id, position: position, jpeg: jpeg, boxes: boxes,
                                                catalog: file.catalog, modified: file.modified, size: file.size))
                    if batch.count == PassiveLibrary.batch {
                        try await importPreviews(batch, classifier, db, folder: visit?.directory)
                        batch.removeAll()
                    }
                }
                if !batch.isEmpty, let classifier { try await importPreviews(batch, classifier, db, folder: visit?.directory) }
                try Task.checkCancellation()
                if !(await CameraAction.rules.value).isEmpty || !passive.passes.isEmpty {
                    let changes = try await SequenceEvidence.changes(path:db.subjectIndex.db.path,seed:seed,setup:passive.sequenceSetup)
                    for offset in stride(from:0,to:changes.count,by:32) {
                        await Task.yield()
                        try Task.checkCancellation()
                        guard activity == .idle, jobs.isEmpty, uncommitted.isEmpty, database() === db else { return }
                        try db.subjectIndex.applySequence(changes[offset...].prefix(32))
                        passive.revision &+= 1
                    }
                    if !changes.isEmpty, let visit {
                        NotificationCenter.default.post(name:Self.passiveLabelsChanged,object:visit.directory)
                    }
                }
                if passive.cropQuality {
                    if visit != nil, try await !measureForeground(seed:seed,db:db) { return }
                    guard try await measureCrops(seed:seed,db:db) else { return }
                }
                // Give indexing, detections and geometry priority over similarity.
                // A completed label scan must not hide a missing grid. Stay within
                // the cache horizon even for folders larger than the cache.
                if let vectors {
                    for offset in files.indices.prefix(4600) {
                        try Task.checkCancellation()
                        await Task.yield()
                        guard activity == .idle, jobs.isEmpty, uncommitted.isEmpty, database() === db else { return }
                        let file = files[(current+offset)%files.count]
                        guard try vectors.read(file.id,file.catalog,file.modified,file.size,check:true) == nil,
                              let jpeg = try db.thumbnail(file.id)?.jpeg else { continue }
                        do {
                            let data = try await DirectorEncoder.shared.encode(jpeg)
                            try Task.checkCancellation()
                            guard database() === db else { return }
                            try vectors.save(file,data)
                            changedSubjects = true
                            passive.revision &+= 1
                        } catch {
                            try Task.checkCancellation()
                            log?("Director features unavailable for this pass: \(error)")
                            break
                        }
                    }
                }
                if let next { passive.cursor = next }
            } catch {
                if Task.isCancelled { return }
                if visit == nil { passive.cursor = next }
                log?("Passive classification stopped for this set")
            }
            if let visit { passive.pending.removeAll { $0.directory == visit.directory && $0.seed == visit.seed } }
            passive.processing = false
        }
    }

    // One background read at a time. Keep only the folder identity when a window
    // closes. A remounted volume or a changed file must never inherit another photo's labels.
    private func makePassivePreview(_ file: File, _ visit: PassiveLibrary.Visit,
                                    _ db: ThumbnailDatabase) async throws -> Data? {
        guard file.name != ".", file.name != "..", !file.name.contains("/"), file.size > 0 else { return nil }
        let url = visit.directory.appendingPathComponent(file.name, isDirectory: false)
        let location = ThumbnailLocation(volume: visit.location.volume, folder: visit.location.folder, name: file.name)
        let resolve = locate
        guard await Self.offActor(qos: .background, { resolve(url) }) == location else { return nil }
        try Task.checkCancellation()
        let stamp = FileStamp(modified: Date(timeIntervalSinceReferenceDate: file.modified), size: Int(file.size))
        let recipe = Recipe(url: url, listedStamp: stamp, maxSide: thumbSize, reader: reader,
            decodeLimit: decodeLimit, decoder: decoder, cachedBytes: cachedBytes,
            readEnded: {}, readAgain: {}, rank: Self.coverReadPriority)
        var timing = Timing()
        let outcome = await Self.generate(recipe, &timing)
        try Task.checkCancellation()
        guard case .made(let jpeg, let info, let readStamp) = outcome, readStamp == stamp,
              database() === db, let row = try db.file(at: location), row.id == file.id, row.stamp == stamp else { return nil }
        if let existing = try db.thumbnail(file.id) { return existing.jpeg }
        try db.put([(file.id, stamp, jpeg, info)])
        storedBytes += jpeg.count
        if ids[url] == file.id {
            stored.insert(url)
            evicted.remove(url)
            onThumbnail?(url)
        }
        if storedBytes > limitBytes { enforceLimit() }
        return jpeg
    }

    private func projectObjects(_ id: Int64, _ db: ThumbnailDatabase) throws {
        guard let boxes = try db.subjects([id])[id] else { return }
        let sql = db.subjectIndex.db
        var scores = [String: Double]()
        for d in boxes.detections where d.score >= 0.5 {
            let key = "object:" + d.kind.rawValue
            scores[key] = max(scores[key] ?? 0, d.score)
        }
        if !boxes.faces.isEmpty { scores["object:face"] = 1 }
        if boxes.faces.count > 1 { scores["object:faces"] = 1 }
        if !boxes.people.isEmpty { scores["object:person"] = 1 }
        try sql.transaction {
            try sql.run("DELETE FROM library_scores WHERE file_id=? AND provider='objects-v1'", [.int(id)])
            for (label, score) in scores {
                try sql.run("INSERT INTO library_scores VALUES(?,'objects-v1',?,?)",
                            [.int(id), .text(label), .double(score)])
            }
        }
        passive.revision &+= 1
    }

    struct File: Sendable {
        let id, size: Int64
        let modified: Double
        let catalog, name: String
        let missing: Bool
        let missingProviders: Set<String>
        let passes: [PassiveDetection]
        // A completed label provider says nothing about missing object scans.
        var needsPreview:Bool { missing || !passes.isEmpty }
    }

    // Only revisit catalogued sets. No directory enumeration or mounting offline volumes.
    @concurrent static func nextPassiveFolder(_ path: String, after cursor: Int64) async throws -> (folder: Int64, seed: Int64)? {
        let db = try SQLiteConnection(path: path, pragmas: [], readOnly: true)
        var result: (Int64, Int64)?
        try db.query("""
            SELECT folder,id FROM files f WHERE folder>? AND (
              EXISTS(SELECT 1 FROM library_visits WHERE folder=f.folder) OR
              EXISTS(SELECT 1 FROM library_scores WHERE file_id=f.id) OR
              EXISTS(SELECT 1 FROM file_subjects WHERE file_id=f.id))
            ORDER BY folder LIMIT 1
            """, [.int(cursor)]) { result = ($0.int(0), $0.int(1)) }
        return result
    }

    @concurrent static func missingPreviews(_ path: String, seed: Int64, providers: Set<String>,
                                            passes: [PassiveDetection] = [], classify: Bool = true, includeAnalyzed:Bool = false) async throws -> [File] {
        let db = try SQLiteConnection(path: path, pragmas: [], readOnly: true)
        var files = [File]()
        let required = String(decoding: try JSONEncoder().encode(providers), as: UTF8.self)
        try db.query("""
            SELECT id,size,mtime,name,(SELECT value FROM meta WHERE key='catalog_id'),
              (SELECT json_group_array(value) FROM json_each(?) p WHERE NOT EXISTS(
                  SELECT 1 FROM library_scores WHERE file_id=f.id AND provider=p.value)),
              (SELECT json_group_array(analysis) FROM subject_scans WHERE file_id=f.id
                AND version=\(SubjectBoxes.version) AND applied=1),
              CASE WHEN ?='[]' THEN NOT EXISTS(SELECT 1 FROM library_scores
                  WHERE file_id=f.id AND provider NOT IN ('objects-v1','sequence-v1')) ELSE 0 END
            FROM files f WHERE folder=(SELECT folder FROM files WHERE id=?)
            """, [.text(required), .text(required), .int(seed)]) { row in
            try Task.checkCancellation()
            let name = row.text(3)
            guard Playlist.imageExtensions.contains((name as NSString).pathExtension.lowercased()) else { return }
            let missing = try JSONDecoder().decode(Set<String>.self, from: Data(row.text(5).utf8))
            let scans = try JSONDecoder().decode(Set<String>.self, from: Data(row.text(6).utf8))
            let needed = passes.filter { !$0.covered(by: scans) }
            files.append(File(id: row.int(0), size: row.int(1), modified: row.double(2),
                              catalog: row.text(4), name: name,
                              missing: classify && (row.int(7) != 0 || !missing.isEmpty),
                              missingProviders: missing, passes: needed))
        }
        guard includeAnalyzed || files.contains(where: { $0.missing || !$0.passes.isEmpty }) else { return [] }
        return files.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func importPreviews(_ batch: [PassivePreview], _ classify: PreviewClassifier,
                                _ db: ThumbnailDatabase, folder: URL?, ordered: Bool = true) async throws {
        try Task.checkCancellation()
        let results = try await classify(ordered ? batch.sorted { $0.position < $1.position } : batch)
        var updated = false
        defer {
            if updated, let folder {
                NotificationCenter.default.post(name: Self.passiveLabelsChanged, object: folder)
            }
        }
        let allowed = passive.requiredProviders
        let accepted = allowed.isEmpty ? results : results.filter { allowed.contains($0.provider) }
        let grouped = Dictionary(grouping: accepted, by: \.file)
        for source in batch {
            try Task.checkCancellation()
            guard database() === db, let rows = grouped[source.file], rows.allSatisfy({
                $0.catalog == source.catalog && $0.modified == source.modified && $0.size == source.size
            }) else { continue }
            // All providers for one file commit together, even if navigation interrupts the batch.
            if try db.subjectIndex.importScores(rows, passive: true) > 0 { passive.revision &+= 1; updated = true }
            await Task.yield()
        }
    }
}
