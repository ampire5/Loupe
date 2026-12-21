import Foundation

/// Only cached previews cross this boundary. The worker never opens an original.
package struct PassivePreview: Sendable {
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
    var requiredProviders = Set<String>()
    var classifier: PreviewClassifier?
    struct Visit: Sendable {
        let seed: Int64
        let directory: URL
        let location: ThumbnailLocation
    }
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
    static let delay: Duration = .seconds(4)
}

extension ThumbnailStore {
    package func disablePassiveLibrary() {
        passive.enabled = false
        resetPassiveJobs()
    }

    package func enablePassiveLibrary(_ classifier: PreviewClassifier?, providers: Set<String> = []) {
        if !providers.isEmpty { passive.light.removeAll() }
        passive.requiredProviders = providers
        passive.enabled = true
        passive.classifier = classifier
    }

    package var libraryRevision: Int { passive.revision }

    package func pausePassiveLibrary(_ pause: Bool) {
        passive.paused = pause
        if pause { passive.worker?.cancel() } else { schedulePassive() }
    }

    func resetPassiveJobs() {
        passive.worker?.cancel()
        passive.pending.removeAll()
        passive.light.removeAll()
        passive.last = nil
        passive.revision &+= 1
    }

    package func passiveInput() {
        guard passive.enabled else { return }
        passive.deadline = .now + PassiveLibrary.delay
        if passive.processing { passive.worker?.cancel() }
    }

    func passiveRequest(_ window: Int, _ request: ThumbnailRequest, changed: Bool) {
        guard passive.enabled, wantsDisk, request.isKey || changed, !request.files.isEmpty else { return }
        let url = request.files[request.files.indices.contains(request.current) ? request.current : 0]
        guard changed || passive.last?.window != window || passive.last?.url != url else { return }
        passiveInput()
        passive.last = (window, url)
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
        }
        if changed { queuePreviews(id, url: url) }
        schedulePassive()
    }

    func queueObjects(_ id: Int64) {
        guard passive.requiredProviders.isEmpty else { return }
        passive.light.removeAll { $0 == id }
        if passive.light.count == PassiveLibrary.batch { passive.light.removeFirst() }
        passive.light.append(id)
    }

    func queuePreviews(_ id: Int64, url: URL) {
        guard passive.classifier != nil else { return }
        let dir = url.deletingLastPathComponent()
        guard let folder = folders[dir], !folder.provisional, let location = folder.location else { return }
        passive.pending.removeAll { $0.directory == dir }
        if passive.pending.count == PassiveLibrary.batch { passive.pending.removeFirst() }
        passive.pending.append(.init(seed: id, directory: dir, location: location))
        schedulePassive()
    }

    func schedulePassive() {
        guard passive.enabled, wantsDisk, !passive.paused, !aheadPaused, passive.worker == nil,
              activity == .idle, jobs.isEmpty, uncommitted.isEmpty,
              !passive.pending.isEmpty || !passive.light.isEmpty else { return }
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
        while !Task.isCancelled, wantsDisk, !passive.paused, !passive.pending.isEmpty || !passive.light.isEmpty {
            if passive.deadline > .now {
                try? await Task.sleep(until: passive.deadline, clock: .continuous)
                continue
            }
            guard activity == .idle, jobs.isEmpty, uncommitted.isEmpty else { return }
            guard let db = database() else {
                passive.light.removeAll()
                passive.pending.removeAll()
                return
            }
            if let id = passive.light.popLast() {
                try? projectObjects(id, db)
                await Task.yield()
                continue
            }
            guard let visit = passive.pending.last, let classifier = passive.classifier else { return }
            passive.processing = true
            do {
                let files = try await Self.missingPreviews(db.subjectIndex.db.path, seed: visit.seed, providers: passive.requiredProviders)
                var batch = [PassivePreview]()
                for (position, file) in files.enumerated() {
                    await Task.yield()
                    try Task.checkCancellation()
                    guard file.missing else { continue }
                    let jpeg: Data
                    if let cached = try db.thumbnail(file.id)?.jpeg {
                        jpeg = cached
                    } else {
                        guard let made = try await makePassivePreview(file, visit, db) else { continue }
                        jpeg = made
                    }
                    let boxes = try db.subjects([file.id])[file.id]
                    batch.append(PassivePreview(file: file.id, position: position, jpeg: jpeg, boxes: boxes,
                                                catalog: file.catalog, modified: file.modified, size: file.size))
                    if batch.count == PassiveLibrary.batch {
                        try await importPreviews(batch, classifier, db)
                        batch.removeAll()
                    }
                }
                if !batch.isEmpty { try await importPreviews(batch, classifier, db) }
            } catch {
                if Task.isCancelled { return }
                log?("Passive classification stopped for this set")
            }
            passive.pending.removeAll { $0.directory == visit.directory && $0.seed == visit.seed }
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
    }

    @concurrent static func missingPreviews(_ path: String, seed: Int64, providers: Set<String>) async throws -> [File] {
        let db = try SQLiteConnection(path: path, pragmas: [], readOnly: true)
        var files = [File]()
        let required = providers.sorted()
        let placeholders = required.map { _ in "?" }.joined(separator: ",")
        let missing = required.isEmpty
            ? "NOT EXISTS (SELECT 1 FROM library_scores WHERE file_id=f.id AND provider<>'objects-v1')"
            : "(SELECT COUNT(DISTINCT provider) FROM library_scores WHERE file_id=f.id AND provider IN (\(placeholders))) < \(required.count)"
        try db.query("""
            SELECT id,size,mtime,name,(SELECT value FROM meta WHERE key='catalog_id'),
              \(missing)
            FROM files f WHERE folder=(SELECT folder FROM files WHERE id=?)
            """, required.map { .text($0) } + [.int(seed)]) { row in
            try Task.checkCancellation()
            let name = row.text(3)
            guard Playlist.imageExtensions.contains((name as NSString).pathExtension.lowercased()) else { return }
            files.append(File(id: row.int(0), size: row.int(1), modified: row.double(2),
                              catalog: row.text(4), name: name, missing: row.int(5) != 0))
        }
        guard files.contains(where: \.missing) else { return [] }
        return files.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func importPreviews(_ batch: [PassivePreview], _ classify: PreviewClassifier,
                                _ db: ThumbnailDatabase) async throws {
        let results = try await classify(batch)
        let allowed = passive.requiredProviders
        let accepted = allowed.isEmpty ? results : results.filter { allowed.contains($0.provider) }
        let grouped = Dictionary(grouping: accepted, by: \.file)
        for source in batch {
            try Task.checkCancellation()
            guard database() === db, let rows = grouped[source.file], rows.allSatisfy({
                $0.catalog == source.catalog && $0.modified == source.modified && $0.size == source.size
            }) else { continue }
            // All providers for one file commit together, even if navigation interrupts the batch.
            if try db.subjectIndex.importScores(rows, passive: true) > 0 { passive.revision &+= 1 }
            await Task.yield()
        }
    }
}
