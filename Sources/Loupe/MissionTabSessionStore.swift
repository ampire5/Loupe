import Foundation

/// Persistence for the opt-in logical tabs. The owner supplies a path outside native session storage.
@MainActor final class MissionTabSessionStore {
    private typealias Snapshot = MissionTabSessions.Snapshot

    private let url: URL
    private var pending: [Snapshot]?
    private var writer: Task<Void, Never>?

    // Keep startup reads and atomic replacement bounded even if the on-disk file is damaged.
    private nonisolated static let maximumBytes = 8 * 1024 * 1024

    init(url: URL) {
        self.url = url
    }

    func load() async -> MissionTabSessions.Snapshot? {
        await loadWindows().first
    }

    func loadWindows() async -> [MissionTabSessions.Snapshot] {
        await flush()
        return await Task.detached(priority: .userInitiated) { [url] in
            guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: Self.maximumBytes + 1),
                  data.count <= Self.maximumBytes else { return [] }
            return (try? JSONDecoder().decode([Snapshot].self, from: data)) ?? []
        }.value
    }

    func save(_ snapshot: MissionTabSessions.Snapshot) {
        saveWindows([snapshot])
    }

    func saveWindows(_ snapshots: [MissionTabSessions.Snapshot]) {
        pending = snapshots
        guard writer == nil else { return }
        writer = Task(priority: .utility) {
            while let snapshots = pending {
                pending = nil
                await Task.detached(priority: .utility) { [url] in
                    guard let data = try? JSONEncoder().encode(snapshots),
                          data.count <= Self.maximumBytes else { return }
                    do {
                        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                                withIntermediateDirectories: true)
                        try data.write(to: url, options: .atomic)
                    } catch {
                        NSLog("Could not save logical tab sessions (%@)", String(describing: type(of: error)))
                    }
                }.value
            }
            writer = nil
        }
    }

    func flush() async {
        await writer?.value
    }
}
