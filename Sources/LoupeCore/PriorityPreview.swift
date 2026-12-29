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
        guard passive.fast != nil else { return }
        let index = request.current
        let candidates = [0,1,-1,2,-2].compactMap { offset -> (URL,Int)? in
            let i = index+offset
            guard request.files.indices.contains(i),
                  !request.isHome || !request.visibleOnly || request.visible.contains(i) else { return nil }
            return (request.files[i],i)
        }
        queueFocus(candidates)
    }

    // A delayed forecast must not replace either queue after another
    // viewer takes ownership. Validate once and publish in one actor turn.
    package func prioritizeContext(window: Int, masks: [URL], previews: [URL]) {
        guard !Task.isCancelled, passive.last?.window == window,
              let request = windows[window]?.request, request.isKey, !request.isHome else { return }
        prioritizeMasks(masks)
        prioritizeContextPreviews(previews)
    }

    // Context navigation does not advance the grid cursor. Ask the independent
    // provider about the actual visible sources, including already masked ones.
    // Never use this order for a sequence or a temporal provider.
    func prioritizeContextPreviews(_ urls:[URL]) {
        guard passive.enabled, passive.fast != nil, !Task.isCancelled,
              let owner = passive.last?.window, windows[owner]?.request.isHome == false,
              let lead = urls.first, ids[lead] != nil else { return }
        var seen = Set<URL>()
        let candidates = urls.enumerated().compactMap { index,url -> (URL,Int)? in
            guard seen.insert(url).inserted, url.deletingLastPathComponent() == lead.deletingLastPathComponent() else { return nil }
            return (url,index)
        }
        // Match the measured viewer batch in docs/bench/2026-12-22-montage.md.
        queueFocus(Array(candidates.prefix(5)))
        if !passive.focus.isEmpty { pump(); schedulePassive() }
    }

    private func queueFocus(_ candidates:[(URL,Int)]) {
        guard let fast = passive.fast else { return }
        let old = passive.focus
        passive.focus = []
        guard let lead = candidates.first?.0, let db = database() else {
            if !old.isEmpty { passive.worker?.cancel() }
            return
        }
        let dir = lead.deletingLastPathComponent()
        for (url,position) in candidates {
            guard Playlist.imageExtensions.contains(url.pathExtension.lowercased()),
                  url.deletingLastPathComponent() == dir, let id = ids[url],
                  let stamp = listed[url], !provisional.contains(url) else { continue }
            try? db.subjectIndex.db.query("""
                SELECT value FROM meta WHERE key='catalog_id' AND NOT EXISTS
                (SELECT 1 FROM library_scores WHERE file_id=? AND provider=?)
                """, [.int(id),.text(fast.provider)]) { row in
                // Keep identity stable when a supporting photo becomes the lead.
                let current = passive.running.first { $0.id == id && $0.stamp == stamp && $0.url == url }
                passive.focus.append(current ?? .init(url:url,position:position,id:id,stamp:stamp,catalog:row.text(0)))
            }
        }
        guard old != passive.focus else { return }
        if !passive.measuringPriority && !passive.running.contains(where: { passive.focus.contains($0) }) {
            passive.worker?.cancel()
        }
        if old.first?.url != passive.focus.first?.url { passive.focusDeadline = .now + .milliseconds(200) }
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
