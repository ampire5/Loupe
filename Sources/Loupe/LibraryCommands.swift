import AppKit
import UniformTypeIdentifiers
import LoupeCore

/// Application-wide so that closing a grid never starts another indexing worker.
@MainActor @Observable final class LibraryCommands {
    private(set) var job: Task<Void, Never>?
    private var lookup: Task<Void, Never>?
    private(set) var progress = ""
    static let analysisCompleted = Notification.Name("Loupe.analysisCompleted")
    private(set) var finished = 0
    func stop() {
        if job != nil { progress = "Stopping…" }
        job?.cancel()
    }
    private let recentKey = "LibraryObjectQueries"
    private var recent: [String] { UserDefaults.standard.stringArray(forKey: recentKey) ?? [] }

    func validate(_ item: NSMenuItem) -> Bool {
        if item.tag == 3 {
            item.title = job == nil ? "Stop Indexing" : "Stop Indexing · " + progress
            return job != nil
        }
        return item.tag == 0 || item.tag == 4 || job == nil
    }

    static func configureSetPicker(_ panel: NSOpenPanel) {
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.folder] + ArchivePath.supportedExtensions.compactMap { UTType(filenameExtension: $0) }
    }

    static func indexingOptions(_ panel: NSOpenPanel, analyzer: URL) -> (analysis: NSButton, archives: NSButton) {
        let option = NSButton(checkboxWithTitle: "Update genre tags and counts", target: nil, action: nil)
        option.state = .on
        option.toolTip = "Run the local analyzer on every photo, including previously indexed ones. " + analyzer.path
        let archives = NSButton(checkboxWithTitle: "Include archives directly inside selected folders", target: nil, action: nil)
        archives.state = .off
        let stack = NSStackView(views: [option, archives])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.setFrameSize(stack.fittingSize)
        panel.accessoryView = stack
        panel.isAccessoryViewDisclosed = true
        return (option, archives)
    }

    func handle(_ tag: Int, viewer: ViewerWindowController, store: ThumbnailStore, folder: URL? = nil) {
        guard let window = viewer.window else { return }
        if tag == 4 {
            viewer.showCategories()
            return
        }
        if tag == 3 { stop(); return }
        if tag == 0 {
            lookup?.cancel()
            lookup = Task { [weak viewer] in
                do {
                    var cursor: Int64 = 0
                    while let next = try await store.importSubjectBatch(after: cursor) {
                        if next == cursor { try await Task.sleep(for: .milliseconds(100)) }
                        cursor = next
                    }
                    let counts = try await store.subjectCounts(minimumScore: 0.5)
                    let labels = try await store.libraryLabels(minimum: 0.1)
                    guard let viewer, !Task.isCancelled, window.isVisible else { return }
                    searchSheet(counts: counts, labels: labels, store: store, viewer: viewer, window: window)
                } catch { if !Task.isCancelled { message(error.localizedDescription, window) } }
            }
            return
        }
        guard job == nil else { return }
        let panel = NSOpenPanel()
        if tag != 2 { Self.configureSetPicker(panel) }
        panel.allowsMultipleSelection = tag != 2
        panel.prompt = tag == 1 ? "Index Sets" : "Import"
        panel.message = tag == 1 ? "Analyze photos in selected folders or archives on this Mac. Subfolders are separate sets."
            : "Choose a JSON Lines file of scores for this catalog."
        let tool = Self.analyzer
        let options = tag == 1 ? tool.map { Self.indexingOptions(panel, analyzer: $0) } : nil
        if tag == 5 {
            guard let analyzer = tool else { return }
            panel.prompt = "Analyze"
            panel.message = "Analyze selected folders or archives using the local analyzer at " + analyzer.path
        }
        let setup = viewer.effectiveConfig.detectorSetup
        func start(_ urls: [URL]) {
            guard job == nil else { return }
            let analyzer = tag == 5 || options?.analysis.state == .on ? tool : nil
            let includeArchives = options?.archives.state == .on
            progress = "Starting…"
            job = Task(priority: .utility) { [weak window] in
                self.progress = "Waiting for background analysis…"
                await store.pauseForManualAnalysis()
                do {
                    try Task.checkCancellation()
                    self.progress = "Starting…"
                    let targets = includeArchives ? try await Self.includingArchives(urls) : urls
                    let summary = try await Self.run(targets, importing: tag == 2, store: store, setup: setup, analyzer: analyzer) { count in
                        self.progress = "\(count) processed"
                    }
                    self.finished += 1
                    if let window, window.isVisible { self.message(summary, window) }
                } catch {
                    if let window, window.isVisible, !Task.isCancelled { self.message(error.localizedDescription, window) }
                }
                // Finish the handoff before a new job can pause the worker.
                await store.pausePassiveLibrary(false)
                self.job = nil
                // Cancellation may follow one or more committed batches.
                NotificationCenter.default.post(name: Self.analysisCompleted, object: nil)
            }
        }
        if let folder, tag == 5 { start([folder]) }
        else {
            panel.beginSheetModal(for: window) { result in
                if result == .OK { start(panel.urls) }
            }
        }
    }

    // Only a per-user installation can register this tool. Never take executable paths
    // from a collection, a classifier result or a folder configuration.
    nonisolated static var analyzer: URL? {
        guard let path = UserDefaults.standard.string(forKey: "LibraryAnalyzerExecutable"),
              path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path)
    }

    // A separate local preference is required. A manual indexing tool is never
    // implicitly authorized to run on every visited folder.
    nonisolated static let passiveClassifier: PreviewClassifier? = {
        guard let path = UserDefaults.standard.string(forKey: "LibraryPreviewExecutable"),
              path.hasPrefix("/") else { return nil }
        let tool = URL(fileURLWithPath: path)
        return { batch in try await classifyPreviews(batch, with: tool) }
    }()

    nonisolated static let priorityPreview: PriorityPreview? = {
        guard passiveClassifier != nil,
              let path = UserDefaults.standard.string(forKey: "LibraryPriorityExecutable"),
              path.hasPrefix("/"),
              let provider = UserDefaults.standard.string(forKey: "LibraryPriorityProvider"),
              providers.contains(provider) else { return nil }
        let tool = URL(fileURLWithPath: path)
        return PriorityPreview(provider: provider) { batch in
            try await classifyPreviews(batch, with: tool, priority: true)
        }
    }()

    nonisolated static var providers: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: "LibraryRequiredProviders") ?? [])
    }

    nonisolated static var usesPreviewWorker: Bool {
        passiveClassifier != nil && !UserDefaults.standard.bool(forKey: "DisablePassiveLibrary")
    }

    private static func device() -> String {
        if NSApp.windows.contains(where: { window in
            window.occlusionState.contains(.visible) &&
                (window.windowController as? ViewerWindowController)?.viewerView.isCinematicRouteInProgress == true
        }) { return "pause" }
        switch UserDefaults.standard.string(forKey: "LibraryComputeMode") {
        case "ne": return "ne"
        case "gpu": return "gpu"
        default: return NSApp.isActive ? "ne" : "gpu"
        }
    }

    @concurrent private static func classifyPreviews(_ batch: [PassivePreview], with tool: URL, priority: Bool = false) async throws -> [LibraryScores] {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: work) }
        var manifest = Data()
        for row in batch {
            try Task.checkCancellation()
            let preview = work.appendingPathComponent("\(row.file).jpg")
            try row.jpeg.write(to: preview)
            func hit(_ d: SubjectBoxes.Detection) -> [String: Any] {
                ["kind": d.kind.rawValue, "score": d.score, "rect": [d.rect.midX, d.rect.midY, d.rect.width, d.rect.height]]
            }
            let hits = row.boxes?.detections.map(hit) ?? []
            let record: [String: Any] = [
                "primaryModel": row.primaryModel, "primaryComplete": row.primaryHits != nil,
                "primaryHits": row.primaryHits?.map(hit) ?? [],
                "missingProviders": row.missingProviders.sorted(), "existingScores": row.existingScores,
                "people": row.boxes?.people.count ?? 0, "faces": row.boxes?.faces.count ?? 0,
                "detections": hits, "file": row.file, "position": row.position, "catalog": row.catalog,
                "size": row.size, "modified": row.modified, "preview": true, "path": preview.path
            ]
            manifest.append(try JSONSerialization.data(withJSONObject: record))
            manifest.append(10)
        }
        try manifest.write(to: work.appendingPathComponent("input.jsonl"))
        let result = try await analyze(tool, work: work, priority: priority)
        var scores = [LibraryScores]()
        for try await line in result.lines where !line.isEmpty {
            try Task.checkCancellation()
            guard scores.count < batch.count * 8 else { throw CocoaError(.fileReadCorruptFile) }
            scores.append(try JSONDecoder().decode(LibraryScores.self, from: Data(line.utf8)))
        }
        return scores
    }

    @concurrent static func analyze(_ tool: URL, work: URL, priority: Bool = false) async throws -> URL {
        try Task.checkCancellation()
        let process = Process()
        let output = work.appendingPathComponent("result.jsonl")
        process.executableURL = tool
        process.arguments = [work.appendingPathComponent("input.jsonl").path, output.path]
        process.qualityOfService = .utility
        process.standardOutput = FileHandle.nullDevice
        let token = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                            object: nil, queue: nil) { _ in
            if process.isRunning { process.terminate() }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        try Task.checkCancellation()
        let signal = work.appendingPathComponent("device")
        var mode = priority ? "ne" : await device()
        try Data(mode.utf8).write(to: signal, options: .atomic)
        try Task.checkCancellation()
        let (exit, signalExit) = AsyncStream<Void>.makeStream()
        process.terminationHandler = { _ in signalExit.finish() }
        try process.run()
        // An independent waiter still receives the confirmation if our
        // caller cancels during a sleep or while a device signal is written.
        let terminated = Task(priority: .utility) {
            for await _ in exit {}
        }
        do {
            while process.isRunning {
                try await Task.sleep(for: .milliseconds(priority ? 40 : 200))
                if priority { continue }
                let next = await device()
                if mode != next && process.isRunning {
                    try Data(next.utf8).write(to: signal, options: .atomic)
                    mode = next
                }
            }
        } catch {
            if process.isRunning {
                process.terminate()
            }
            let warning = Task(priority: .utility) {
                try await Task.sleep(for: .seconds(1))
                NSLog("Waiting for the local analyzer to exit. Further analysis is paused.")
            }
            await terminated.value
            warning.cancel()
            throw error
        }
        await terminated.value
        try Task.checkCancellation()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "LibraryAnalyzer", code: Int(process.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: "The local analyzer stopped before completing this folder."])
        }
        return output
    }

    @concurrent static func includingArchives(_ urls: [URL]) async throws -> [URL] {
        var seen = Set<String>(), targets = [URL]()
        for url in urls {
            try Task.checkCancellation()
            guard seen.insert(url.path).inserted else { continue }
            targets.append(url)
            guard try ArchivePath.libraryArchiveStamp(url) == nil else { continue }
            let children = try FileManager.default.contentsOfDirectory(at: url,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
            for child in children where ArchivePath.supportedExtensions.contains(child.pathExtension.lowercased()) {
                try Task.checkCancellation()
                let values = try child.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                // Listings can expand /var into /private/var. Preserve the selected root's spelling.
                let target = url.appendingPathComponent(child.lastPathComponent, isDirectory: false)
                if values.isRegularFile == true, values.isSymbolicLink != true, seen.insert(target.path).inserted {
                    targets.append(target)
                }
            }
        }
        return targets
    }

    @concurrent static func run(_ urls: [URL], importing: Bool, store: ThumbnailStore, setup: DetectorSetup, analyzer: URL? = nil,
                                progress: @MainActor @Sendable (Int) -> Void) async throws -> String {
        var total = 0, changed = 0, failed = 0
        var classified = 0
        var reviewed = 0
        let allowed = providers
        let reviewProvider = UserDefaults.standard.string(forKey: "LibraryReviewProvider")
        for url in urls {
            try Task.checkCancellation()
            if importing {
                var batch: [LibraryScores] = []
                for try await line in url.lines where !line.isEmpty {
                    try Task.checkCancellation()
                    total += 1
                    let record = try JSONDecoder().decode(LibraryScores.self, from: Data(line.utf8))
                    if !allowed.isEmpty && !allowed.contains(record.provider) { continue }
                    batch.append(record)
                    if batch.count == SubjectIndex.batchSize {
                        changed += try await store.libraryScores(batch)
                        batch.removeAll(keepingCapacity: true)
                        await progress(total)
                    }
                }
                changed += try await store.libraryScores(batch)
                return "Imported \(changed) of \(total) results. Unmatched, excluded or outdated records were skipped."
            }
            // Collection maps represent both folders and archives with a trailing slash.
            let source = URL(fileURLWithPath: url.path, isDirectory: false)
            let archive = try ArchivePath.libraryArchiveStamp(source) != nil
            let listing = archive ? try ArchiveReader.shared.listing(of: source) : nil
            let files = try listing?.entries.map(\.url) ?? FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
            let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            var input: FileHandle?
            defer {
                try? input?.close()
                if analyzer != nil { try? FileManager.default.removeItem(at: work) }
            }
            if analyzer != nil {
                try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
                let manifest = work.appendingPathComponent("input.jsonl")
                try Data().write(to: manifest)
                input = try FileHandle(forWritingTo: manifest)
            }
            for file in files.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending })
                where Playlist.imageExtensions.contains(file.pathExtension.lowercased()) {
                try Task.checkCancellation()
                if !archive {
                    let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    guard values?.isRegularFile == true, values?.isSymbolicLink != true else { continue }
                }
                total += 1
                do {
                    if try await store.indexLibraryFile(file, setup: setup) { changed += 1 }
                    let fallback = UserDefaults.standard.bool(forKey: "LibraryAnalyzerPreviewFallback")
                        && !["jpg", "jpeg", "png", "webp"].contains(file.pathExtension.lowercased())
                    if let input {
                        guard let data = try await store.classifierInput(file, includePreview: fallback && !archive,
                                                                         archiveWork: archive ? work : nil)
                        else { failed += 1; continue }
                        try input.write(contentsOf: data + Data([10]))
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { failed += 1 }
                if total % SubjectIndex.batchSize == 0 || total == 1 { await progress(total) }
            }
            if let analyzer, let input {
                let bytes = try input.offset()
                try input.close()
                guard bytes > 0 else { continue }
                await progress(total)
                func checkRevision() throws {
                    if let listing, try ArchivePath.libraryArchiveStamp(source) != listing.stamp {
                        throw CocoaError(.fileReadUnknown)
                    }
                }
                try checkRevision()
                let result = try await analyze(analyzer, work: work)
                try checkRevision()
                var batch: [LibraryScores] = []
                for try await line in result.lines where !line.isEmpty {
                    try Task.checkCancellation()
                    let record = try JSONDecoder().decode(LibraryScores.self, from: Data(line.utf8))
                    if !allowed.isEmpty && !allowed.contains(record.provider) { continue }
                    if record.provider == reviewProvider { reviewed += 1 }
                    batch.append(record)
                    if batch.count == SubjectIndex.batchSize {
                        classified += try await store.libraryScores(batch)
                        batch.removeAll(keepingCapacity: true)
                    }
                }
                classified += try await store.libraryScores(batch)
            }
        }
        if analyzer != nil, let reviewProvider {
            return "\(reviewProvider) · \(reviewed)/\(total) photos scored. Imported \(classified) records across all models. Open Collections › Analysis to review."
        }
        if analyzer != nil { return "Imported \(classified) classifier records for \(total) photos · \(failed) unavailable. Choose File › Collections…" }
        return "\(changed) indexed · \(total - changed - failed) already current · \(failed) unavailable. Choose File › Indexing › Search Objects… to browse."
    }

    private func message(_ text: String, _ window: NSWindow) {
        let alert = NSAlert()
        alert.messageText = "Photo Library"
        alert.informativeText = text
        alert.beginSheetModal(for: window)
    }

    func searchSheet(counts: [SubjectKind: Int], labels: [String: Int], store: ThumbnailStore,
                             viewer: ViewerWindowController, window: NSWindow) {
        let alert = NSAlert()
        alert.messageText = "Search Objects"
        alert.informativeText = "Choose a category or type several separated by commas. All objects must occur in the same photo. Object counts use 50% confidence. Label counts use 10%."
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 374, height: 176))
        let query = NSComboBox(frame: NSRect(x: 0, y: 143, width: 374, height: 27))
        query.placeholderString = "Objects or recent search"
        query.setAccessibilityLabel("Object names")
        query.addItems(withObjectValues: recent)
        let kinds = NSPopUpButton(frame: NSRect(x: 0, y: 107, width: 374, height: 28))
        kinds.addItem(withTitle: "Add an object…")
        for (kind, count) in counts.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            kinds.addItem(withTitle: "\(kind.rawValue)  ·  \(count)")
            kinds.lastItem?.representedObject = kind.rawValue
        }
        kinds.target = self
        kinds.action = #selector(addKind(_:))
        let tags = NSPopUpButton(frame: NSRect(x: 0, y: 73, width: 374, height: 28))
        tags.addItem(withTitle: "Any classifier label")
        for key in labels.keys.sorted() {
            tags.addItem(withTitle: "\(key)  ·  \(labels[key]!)")
            tags.lastItem?.representedObject = key
        }
        tags.isEnabled = !labels.isEmpty
        let threshold = NSPopUpButton(frame: NSRect(x: 0, y: 39, width: 374, height: 28))
        threshold.addItems(withTitles: ["Confidence ≥ 10%", "Confidence ≥ 50%", "Confidence ≥ 80%"])
        threshold.selectItem(at: 1)
        let mode = NSSegmentedControl(labels: ["Photos", "Sets", "Episodes"], trackingMode: .selectOne, target: nil, action: nil)
        mode.frame = NSRect(x: 0, y: 3, width: 374, height: 28)
        mode.selectedSegment = 0
        for control in [query, kinds, tags, threshold, mode] as [NSView] { box.addSubview(control) }
        alert.accessoryView = box
        alert.addButton(withTitle: "Search")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = query
        alert.beginSheetModal(for: window) { [weak self, weak viewer] result in
            guard let self, result == .alertFirstButtonReturn, let viewer,
                  let view = LibraryView(rawValue: mode.selectedSegment) else { return }
            let text = query.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let words = text.split(whereSeparator: { $0 == "," || $0 == "+" || $0.isWhitespace })
            let objects = words.compactMap { SubjectKind(rawValue: String($0)) }
            let label = tags.selectedItem?.representedObject as? String
            guard objects.count == words.count, !objects.isEmpty || label != nil else {
                message("Choose an object or label. To add photos, choose File › Index Photo Folders…", window)
                return
            }
            if !text.isEmpty {
                UserDefaults.standard.set(Array(([text] + recent.filter { $0 != text }).prefix(12)), forKey: recentKey)
            }
            let minimum = [0.1, 0.5, 0.8][threshold.indexOfSelectedItem]
            let title = [text, label ?? ""].filter { !$0.isEmpty }.joined(separator: " + ")
            lookup?.cancel()
            lookup = Task { [weak viewer] in
                do {
                    let results = try await store.librarySearch(kinds: objects, label: label, minimum: minimum, view: view)
                    guard !Task.isCancelled, let viewer, window.isVisible else { return }
                    if results.groups.isEmpty {
                        message(results.offline > 0
                            ? "No matching mount for \(results.offline) photos. Check the drive or network share address."
                            : "No photos match these filters.", window)
                        return
                    }
                    let section = ["Photos", "Sets", "Episodes"][view.rawValue]
                    let suffix = results.offline > 0 ? " · \(results.offline) offline" : ""
                    viewer.showLibrary(results.groups, view: view, title: section + " · " + title + suffix)
                } catch { if !Task.isCancelled { message(error.localizedDescription, window) } }
            }
        }
    }

    @objc private func addKind(_ sender: NSPopUpButton) {
        guard let kind = sender.selectedItem?.representedObject as? String,
              let field = sender.superview?.subviews.compactMap({ $0 as? NSComboBox }).first else { return }
        field.stringValue += (field.stringValue.isEmpty ? "" : ", ") + kind
        sender.selectItem(at: 0)
    }
}
