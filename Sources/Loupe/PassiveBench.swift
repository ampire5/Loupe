#if DEBUG
import AppKit
import SwiftUI
import LoupeCore
import LoupeRender

@MainActor enum PassiveBench {
    enum Failure: Error { case timeout, coverage, navigation }
    static func run(_ manifest: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent("Set", isDirectory: true)
        let files = try await Task.detached(priority: .utility) {
            let paths = try JSONDecoder().decode([String].self, from: Data(contentsOf: URL(fileURLWithPath: manifest)))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return try paths.prefix(48).enumerated().map { index, path in
                let dest = folder.appendingPathComponent(String(format: "%03d.jpg", index))
                try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: dest)
                return dest
            }
        }.value
        defer { try? FileManager.default.removeItem(at: root) }
        if CommandLine.arguments.contains("--review") {
            guard let tool = LibraryCommands.analyzer,
                  let provider = UserDefaults.standard.string(forKey: "LibraryReviewProvider") else { throw Failure.coverage }
            let store = ThumbnailStore(directory: root, reader: FileReader(threads: 1), thumbSize: 512, limitBytes: 200 << 20)
            let panel = NSOpenPanel()
            LibraryCommands.configureSetPicker(panel)
            let options = LibraryCommands.indexingOptions(panel, analyzer: tool)
            guard panel.canChooseDirectories, panel.canChooseFiles, panel.accessoryView != nil, options.archives.state == .off,
                  options.analysis.state == .on else { throw Failure.coverage }
            options.analysis.performClick(nil)
            guard options.analysis.state == .off else { throw Failure.coverage }
            let source: URL
            if CommandLine.arguments.contains("--archive") {
                source = try await Task.detached(priority: .utility) {
                    let archive = root.appendingPathComponent("Review.zip", isDirectory: false)
                    let zip = Process()
                    zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
                    zip.currentDirectoryURL = root
                    zip.arguments = ["-qr", archive.path, "Set"]
                    try zip.run()
                    zip.waitUntilExit()
                    guard zip.terminationStatus == 0 else { throw Failure.coverage }
                    return archive
                }.value
                let expanded = try await LibraryCommands.includingArchives([root, source])
                guard expanded.map(\.path) == [root.path, source.path] else { throw Failure.coverage }
            } else { source = folder }
            var target = source
            for mode in ["ne", "gpu"] {
                var arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
                arguments["LibraryComputeMode"] = mode
                UserDefaults.standard.removeVolatileDomain(forName: UserDefaults.argumentDomain)
                UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
                print(try await LibraryCommands.run([target], importing: false, store: store, setup: DetectorSetup(),
                                                    analyzer: tool) { _ in })
                guard let set = try await store.collectionSets().first,
                      let mapped = try await store.collectionMap(set).folder else { throw Failure.coverage }
                target = mapped
                let rows = try await store.reviewPhotos(target, provider: provider)
                guard rows.count == files.count, rows.allSatisfy({ !$0.scores.isEmpty }),
                      let first = rows.first, let key = first.scores.keys.sorted().first else { throw Failure.coverage }
                guard await PredictionReview.image(first) != nil else { throw Failure.coverage }
                if mode == "ne" {
                    try await store.markReview(first, provider: provider, label: key, present: true)
                } else {
                    guard first.marks[key] == true else { throw Failure.coverage }
                }
                print("REVIEW", mode, rows.count, first.scores.count)
            }
            for _ in 0..<3 {
                let start = ThreadCPU.milliseconds()
                let page = PredictionReview(store: store, folder: target, provider: provider, russian: true)
                let window = NSWindow(contentViewController: NSHostingController(rootView: page))
                window.isReleasedWhenClosed = false
                window.makeKeyAndOrderFront(nil)
                window.contentView?.layoutSubtreeIfNeeded()
                print("REVIEW window CPU ms", ThreadCPU.milliseconds()-start)
                try await Task.sleep(for: .milliseconds(500))
                window.close()
            }
            return
        }
        if CommandLine.arguments.contains("--two-only") {
            guard let classifier = LibraryCommands.passiveClassifier else { throw Failure.coverage }
            let reader = FileReader(threads: 1)
            let store = ThumbnailStore(directory: root, reader: reader, thumbSize: 512, limitBytes: 200 << 20)
            var stamps = [URL: FileStamp]()
            for url in files { stamps[url] = try await reader.stamp(url, priority: 0) }
            await store.pausePassiveLibrary(true)
            await store.enablePassiveLibrary(classifier, providers: LibraryCommands.providers, priority: LibraryCommands.priorityPreview)
            let request = ThumbnailRequest(files: files, current: 0, visible: [0,1], isKey: true, isHome: true, visibleOnly: true)
            await store.setRequest(window: 1, request, stamps: stamps)
            let deadline = ContinuousClock.now + .seconds(120)
            let db = try SQLiteConnection(path: root.appendingPathComponent("Catalog.db").path, pragmas: [], readOnly: true)
            let thumbs = try SQLiteConnection(path: root.appendingPathComponent("Thumbs.db").path, pragmas: [], readOnly: true)
            func count(_ db: SQLiteConnection, _ table: String) throws -> Int {
                var result = 0
                try db.query("SELECT COUNT(DISTINCT file_id) FROM " + table, []) { result = Int($0.int(0)) }
                return result
            }
            while try count(thumbs, "thumbs") < 2, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
            guard try count(thumbs, "thumbs") == 2 else { throw Failure.coverage }
            let focused = CommandLine.arguments.contains("--focus-preview")
            if !focused { await store.setRequest(window: 1, nil, stamps: [:]) }
            await store.pausePassiveLibrary(false)
            let start = ContinuousClock.now
            print("LEFT", try count(thumbs,"thumbs"), files.count)
            fflush(stdout)
            if focused {
                while try count(db,"library_scores") == 0, ContinuousClock.now < deadline {
                    try await Task.sleep(for:.milliseconds(20))
                }
                print("FIRST",try count(db,"library_scores"),ContinuousClock.now-start)
            }
            while try count(db, "library_scores") < files.count, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
            }
            for provider in LibraryCommands.providers {
                var covered = 0
                try db.query("SELECT COUNT(DISTINCT file_id) FROM library_scores WHERE provider=?", [.text(provider)]) {
                    covered = Int($0.int(0))
                }
                print("PROVIDER", covered, files.count)
                guard covered == files.count else { throw Failure.coverage }
            }
            print("COMPLETE",try count(thumbs,"thumbs"),try count(db,"library_scores"),ContinuousClock.now-start)
            guard try count(thumbs,"thumbs") == files.count, try count(db,"library_scores") == files.count else { throw Failure.coverage }
            return
        }
        let registry = WindowRegistry()
        registry.isQuitting = true
        for (round, enabled) in [false,true,true,false,true,false,false,true].enumerated() {
            let reader = FileReader(threads: 1)
            let cache = ImageCache(loader: MetalPyramidLoader(), reader: reader)
            let directory = root.appendingPathComponent(String(round), isDirectory: true)
            let store = ThumbnailStore(directory: directory, reader: reader, thumbSize: 512, limitBytes: 200 << 20)
            let (stream, sink) = AsyncStream.makeStream(of: CacheActivity.self)
            await cache.setOnActivity { sink.yield($0) }
            let activity = Task { for await state in stream { await store.setViewerActivity(state) } }
            defer { activity.cancel(); sink.finish() }
            let (starts, events) = AsyncStream.makeStream(of: Bool.self)
            if enabled, let classifier = LibraryCommands.passiveClassifier {
                await store.enablePassiveLibrary { rows in
                    events.yield(true)
                    do { return try await classifier(rows) }
                    catch {
                        if Task.isCancelled { events.yield(false) }
                        throw error
                    }
                }
            }
            let viewer = ViewerWindowController(cache: cache, thumbnails: store, thumbnailsReady: nil,
                positions: FolderPositions(database: nil), folderSettings: FolderSettings(database: nil), recent: nil)
            registry.add(viewer)
            let window = viewer.window!
            window.setContentSize(NSSize(width: 1180, height: 770))
            window.makeKeyAndOrderFront(nil)
            defer { window.close() }
            let session = viewer.session
            session.isKeyWindow = true
            session.setActivity(active: true, visible: true, lastActive: 1)
            func wait(_ condition: () -> Bool) async throws {
                let end = ContinuousClock.now + .seconds(15)
                while !condition() {
                    guard ContinuousClock.now < end else { throw Failure.timeout }
                    try await Task.sleep(for: .milliseconds(1))
                }
            }
            func cpu() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID))/1e6 }
            func now() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
            let start = now()
            viewer.open(files[0])
            try await wait { session.entry?.url == files[0] && session.playlist?.files.count == files.count }
            let first = now() - start
            var wall = [Double](), action = [Double]()
            for f in files.dropFirst() {
                try await Task.sleep(for: .milliseconds(45))
                let t = now(), c = cpu()
                guard session.go(by: 1) else { throw Failure.navigation }
                action.append(cpu()-c)
                try await wait { session.entry?.url == f && session.entry?.failure == nil }
                wall.append(now()-t)
            }
            let sets = try await store.collectionSets()
            print("ROUND", round, enabled, "first", first, "set", sets.first?.count ?? 0, "wall",wall, "cpu",action)
            fflush(stdout)
            guard enabled ? sets.first?.count == files.count : sets.isEmpty else { throw Failure.coverage }
            if round == 7 {
                var iterator = starts.makeAsyncIterator()
                guard await iterator.next() == true else { throw Failure.coverage }
                try await Task.sleep(for: .seconds(1))
                let restart = now()
                guard session.go(by: -1) else { throw Failure.navigation }
                try await wait { session.entry?.url == files[files.count-2] }
                print("RESUME", now()-restart)
                guard await iterator.next() == false else { throw Failure.coverage }
                print("CANCEL", now()-restart)
                let end = ContinuousClock.now + .seconds(75)
                repeat {
                    try await Task.sleep(for: .seconds(1))
                    let map = try await store.collectionMap(sets[0])
                    let covered = Set(map.hits.values.flatMap { $0 }).count
                    let labels = map.hits.keys.filter { !$0.hasPrefix("object:") }
                    if !labels.isEmpty { print("IDLE", covered, labels.count, map.hits.keys.filter { $0.hasPrefix("person:") }.count) }
                    if covered == files.count && !labels.isEmpty { break }
                } while ContinuousClock.now < end
                let db = try SQLiteConnection(path: directory.appendingPathComponent("Catalog.db").path, pragmas: [], readOnly: true)
                var n = 0
                try db.query("SELECT count(DISTINCT file_id) FROM library_scores WHERE provider<>'objects-v1'", []) { n = Int($0.int(0)) }
                print("CLASSIFIED", n)
                guard n == files.count else { throw Failure.coverage }
            }
            await store.pausePassiveLibrary(true)
        }
    }
}
#endif
