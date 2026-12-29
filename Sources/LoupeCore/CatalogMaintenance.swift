import Foundation

package struct CatalogReview: Sendable {
    struct Record: Sendable {
        let id: Int64
        let name: String
        let stamp: FileStamp
    }
    struct Group: Sendable {
        let volume, path: String
        let records: [Record]
    }
    let epoch: Int
    let catalog: String
    var groups = [Group]()
    package var checked = 0
    package var offline = 0
    package var timedOut = 0
    package var unreadable = 0
    package var skipped: Int { offline + timedOut + unreadable }
    package var missing = 0
    package var folders = 0
}

package typealias MaintenanceProgress = @Sendable (Int, Int) async -> Void

extension ThumbnailStore {
    private func maintenanceTurn(_ epoch: Int) async throws {
        while activity == .current { try await Task.sleep(for: idleDelay) }
        try Task.checkCancellation()
        guard databaseEpoch == epoch, case .open = disk else { throw CancellationError() }
    }

    package func reviewCatalog(progress: @escaping MaintenanceProgress = { _,_ in }) async throws -> CatalogReview {
        guard let db = database() else { throw CocoaError(.fileReadNoSuchFile) }
        return try await scanCatalog(db.subjectIndex.db.path, epoch: databaseEpoch, progress: progress)
    }

    // A short read snapshot per folder. No database lock is held across a volume access.
    @concurrent nonisolated func scanCatalog(_ path: String, epoch: Int, progress: @escaping MaintenanceProgress) async throws -> CatalogReview {
        let sql = try SQLiteConnection(path: path, pragmas: ["busy_timeout=1000"], readOnly: true)
        var catalog = ""
        try sql.query("SELECT value FROM meta WHERE key='catalog_id'", []) { catalog = $0.text(0) }
        guard !catalog.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        var review = CatalogReview(epoch: epoch, catalog: catalog)
        var folders = [(id: Int64, volume: String, path: String)]()
        try sql.query("""
            SELECT d.id,v.key,d.path FROM folders d JOIN volumes v ON d.volume=v.id
            WHERE EXISTS(SELECT 1 FROM files f WHERE f.folder=d.id) ORDER BY d.volume,d.id
            """, []) { row in
            try Task.checkCancellation()
            folders.append((row.int(0), row.text(1), row.text(2)))
        }
        let mounts = MountedFiles()
        var failures = [String: Int]()
        var update = ContinuousClock.now
        typealias Reply = (CatalogReview.Group, ThreadAnswer<Set<String>?>.Outcome)
        try await withThrowingTaskGroup(of: Reply.self) { tasks in
            var index = 0
            var running = 0
            while index < folders.count || running > 0 {
                while index < folders.count && running < Self.maintenanceWidth {
                    try await maintenanceTurn(epoch)
                    let folder = folders[index]
                    index += 1
                    var rows = [CatalogReview.Record]()
                    try sql.query("SELECT id,name,size,mtime FROM files WHERE folder=?", [.int(folder.id)]) { r in
                        try Task.checkCancellation()
                        rows.append(.init(id: r.int(0), name: r.text(1),
                                          stamp: FileStamp(modified: Date(timeIntervalSinceReferenceDate: r.double(3)), size: Int(r.int(2)))))
                    }
                    if ContinuousClock.now >= update {
                        await progress(index, folders.count)
                        update = .now + .milliseconds(150)
                    }
                    review.folders += 1
                    guard mounts.mounted(folder.volume) else {
                        review.offline += rows.count
                        continue
                    }
                    if failures[folder.volume, default: 0] >= Self.coverOfflineTimeouts {
                        review.timedOut += rows.count
                        continue
                    }
                    let group = CatalogReview.Group(volume: folder.volume, path: folder.path, records: rows)
                    tasks.addTask(priority: .utility) {
                        (group, await self.probe(group, mounts: mounts, confirming: false))
                    }
                    running += 1
                }
                guard let (group, answer) = try await tasks.next() else { break }
                running -= 1
                if case .timedOut = answer { failures[group.volume, default: 0] += 1 }
                guard case .value(let missing?, true) = answer else {
                    switch answer {
                    case .timedOut, .busy: review.timedOut += group.records.count
                    default: review.unreadable += group.records.count
                    }
                    continue
                }
                failures[group.volume] = 0
                review.checked += group.records.count
                if !missing.isEmpty {
                    let gone = group.records.filter { missing.contains($0.name) }
                    review.missing += gone.count
                    review.groups.append(.init(volume: group.volume, path: group.path, records: gone))
                }
            }
        }
        try await maintenanceTurn(epoch)
        return review
    }

    private nonisolated func probe(_ group: CatalogReview.Group, mounts: MountedFiles, confirming: Bool)
        async -> ThreadAnswer<Set<String>?>.Outcome {
        let network = group.volume.hasPrefix("net:")
        return await Self.onThread(maintenanceThreads, lane: CoverLane(network: network, resolving: false),
                                   timeout: network ? Self.coverListingTimeout : Self.coverLocalListingTimeout) { _ in
            let date = group.records.first?.stamp.modified
            let same = group.records.allSatisfy { $0.stamp.modified == date }
            return mounts.missing(volume: group.volume, path: group.path, names: group.records.map(\.name),
                                  archiveDate: same ? date?.timeIntervalSinceReferenceDate : nil, confirming: confirming)
        }
    }

    package func applyCatalogReview(_ review: CatalogReview, remove: Bool,
                                    progress: MaintenanceProgress = { _,_ in }) async throws -> Int {
        try await maintenanceTurn(review.epoch)
        guard let db = database(), db.matchesCatalog(review.catalog) else { throw CancellationError() }
        var removed = 0
        defer {
            if removed > 0 {
                passive.revision &+= 1
                invalidateTabOverviewThumbnails()
                replan()
            }
        }
        if remove {
            let mounts = await Self.offActor(qos: .utility) { MountedFiles() }
            var stalled = Set<String>()
            for (index, group) in review.groups.enumerated() {
                try await maintenanceTurn(review.epoch)
                await progress(index, review.groups.count)
                guard !stalled.contains(group.volume) else { continue }
                let answer = await probe(group, mounts: mounts, confirming: true)
                if case .timedOut = answer { stalled.insert(group.volume) }
                guard case .value(let missing?, true) = answer else { continue }
                for chunk in stride(from: 0, to: group.records.count, by: SubjectIndex.batchSize) {
                    try await maintenanceTurn(review.epoch)
                    let rows = group.records[chunk..<min(chunk + SubjectIndex.batchSize, group.records.count)]
                    let confirmed = rows.filter { missing.contains($0.name) }
                    guard !confirmed.isEmpty else { continue }
                    let result = try db.removeMissing(group, rows: confirmed, catalogID: review.catalog)
                    removed += result.ids.count
                    storedBytes = max(0, storedBytes - result.bytes)
                    if !result.ids.isEmpty {
                        for (url, id) in ids where result.ids.contains(id) {
                            ids[url] = nil
                            stored.remove(url)
                            uncommitted.remove(url)
                            forget(url)
                        }
                    }
                    await Task.yield()
                }
            }
        }
        try await maintenanceTurn(review.epoch)
        try db.optimizeCatalog()
        while try db.reclaimCatalogPages() {
            await Task.yield()
            try await maintenanceTurn(review.epoch)
        }
        return removed
    }

    public func cleanUp() async {
        do { _ = try await applyCatalogReview(reviewCatalog(), remove: true) }
        catch { log?("Catalog maintenance interrupted") }
    }
}
