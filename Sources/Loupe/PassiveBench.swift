#if DEBUG
import AppKit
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
        if CommandLine.arguments.contains("--two-only") {
            guard let classifier = LibraryCommands.passiveClassifier else { throw Failure.coverage }
            let reader = FileReader(threads: 1)
            let store = ThumbnailStore(directory: root, reader: reader, thumbSize: 512, limitBytes: 200 << 20)
            var stamps = [URL: FileStamp]()
            for url in files { stamps[url] = try await reader.stamp(url, priority: 0) }
            await store.enablePassiveLibrary(classifier)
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
            await store.setRequest(window: 1, nil, stamps: [:])
            let start = ContinuousClock.now
            print("LEFT", try count(thumbs,"thumbs"), files.count)
            fflush(stdout)
            while try count(db, "library_scores") < files.count, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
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
