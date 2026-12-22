import Foundation

/// Optional, independent per-image provider. Sequence providers always use the regular pass.
package struct PriorityPreview: Sendable {
    let provider: String
    let classify: PreviewClassifier

    package init(provider: String, classify: @escaping PreviewClassifier) {
        self.provider = provider
        self.classify = classify
    }

    struct Item: Sendable, Equatable {
        let url: URL
        let position: Int
        let id: Int64
        let stamp: FileStamp
        let catalog: String
    }
}

extension ThumbnailStore {
    func focusPreviews(_ request: ThumbnailRequest) {
        guard let fast = passive.fast else { return }
        let index = request.current
        let old = passive.focus
        passive.focus = []
        guard request.files.indices.contains(index), let db = database() else {
            passive.worker?.cancel()
            return
        }
        let dir = request.files[index].deletingLastPathComponent()
        // Measured in docs/bench/2026-12-22-montage.md. Match the camera's prefetch window.
        for offset in [0,1,-1,2,-2] where request.files.indices.contains(index+offset) {
            let url = request.files[index+offset]
            guard Playlist.imageExtensions.contains(url.pathExtension.lowercased()),
                  url.deletingLastPathComponent() == dir, let id = ids[url],
                  let stamp = listed[url], !provisional.contains(url) else { continue }
            try? db.subjectIndex.db.query("""
                SELECT value FROM meta WHERE key='catalog_id' AND NOT EXISTS
                (SELECT 1 FROM library_scores WHERE file_id=? AND provider=?)
                """, [.int(id),.text(fast.provider)]) { row in
                passive.focus.append(.init(url:url,position:index+offset,id:id,stamp:stamp,catalog:row.text(0)))
            }
        }
        if !passive.running.contains(where: { $0.url == request.files[index] && passive.focus.contains($0) }) {
            passive.worker?.cancel()
        }
        if old != passive.focus { passive.focusDeadline = .now + .milliseconds(200) }
    }

    var focusThumbnail: URL? {
        guard !passive.paused, !aheadPaused, passive.enabled, activity == .idle else { return nil }
        return passive.focus.first { item in
            ids[item.url] == item.id && listed[item.url] == item.stamp && !evicted.contains(item.url) && status(item.url) == .pending
                && !jobs.values.contains(where: { $0.url == item.url })
        }?.url
    }

    var focusReady: Bool {
        guard let item = passive.focus.first else { return false }
        return ids[item.url] != item.id || listed[item.url] != item.stamp
            || evicted.contains(item.url) || status(item.url) != .pending
    }

    func classifyFocus(_ db: ThumbnailDatabase) async {
        guard let fast = passive.fast, let first = passive.focus.first else { return }
        var batch = [PassivePreview]()
        var attempted = [PriorityPreview.Item]()
        for item in passive.focus {
            guard ids[item.url] == item.id, listed[item.url] == item.stamp else { attempted.append(item); continue }
            if status(item.url) == .pending && !evicted.contains(item.url) { continue }
            attempted.append(item)
            guard made[item.url] == nil || made[item.url]?.stamp == item.stamp,
                  let jpeg = made[item.url]?.jpeg ?? (try? db.thumbnail(item.id))?.jpeg else { continue }
            batch.append(.init(primaryModel:"",primaryHits:nil,missingProviders:[fast.provider],existingScores:[:],
                               file:item.id,position:item.position,jpeg:jpeg,boxes:nil,catalog:item.catalog,
                               modified:item.stamp.modified.timeIntervalSinceReferenceDate,size:Int64(item.stamp.size)))
        }
        passive.running = attempted
        defer {
            passive.running = []
            if !Task.isCancelled { passive.focus.removeAll { attempted.contains($0) } }
        }
        guard !batch.isEmpty else { return }
        do {
            try await importPreviews(batch, { rows in
                try await fast.classify(rows).filter { $0.provider == fast.provider }
            }, db, folder:first.url.deletingLastPathComponent(), ordered:false)
        } catch {
            if !Task.isCancelled { log?("Priority preview unavailable. Regular analysis will retry.") }
        }
    }
}
