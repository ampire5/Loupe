import EverythingCore
import EverythingSearchUI
import Foundation
import LoupeCore

/// Only an explicit global sidebar query reaches the configured Everything server.
/// Match against a snapshot of mounted shares without probing individual folders.
enum IndexedFolderSearch {
    private static let api = EverythingAPI()

    enum Failure: LocalizedError {
        case noConnection, noShare

        var errorDescription: String? {
            switch self {
            case .noConnection: "Configure Everything before searching the index."
            case .noShare: "Connect a mapped network share to open indexed folders."
            }
        }
    }

    static func folders(matching text: String, sort: SearchSort = SearchSort()) async throws -> [URL] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        guard await SavedEverythingConnection.isConfigured() else { throw Failure.noConnection }
        try Task.checkCancellation()
        let settings = try await SavedEverythingConnection.load()
        try Task.checkCancellation()
        let page = try await api.search(server: settings.server, login: settings.login, password: settings.password,
                                        query: SearchScope(kind: .folders).expression(for: query),
                                        sort: sort, offset: 0)
        try Task.checkCancellation()
        let urls = resolve(page.results, mappings: settings.mappings, shares: ThumbnailStore.mountedShares())
        if urls.isEmpty && !page.results.isEmpty { throw Failure.noShare }
        return urls
    }

    static func resolve(_ results: [SearchResult], mappings: [PathMapping],
                        shares: [(point: String, remote: String)]) -> [URL] {
        var seen = Set<URL>()
        var urls: [URL] = []
        for result in results where result.type == "folder" {
            if Task.isCancelled { break }
            let path = result.windowsPath
            // Resolve the most specific rule first. A disconnected nested share must not
            // silently fall through to a different mapping of the parent directory.
            guard let rule = PathResolver.resolve(path, mappings: mappings)?.mapping,
                  let mounted = shares.lazy.compactMap({ rule.mounted(at: $0.point, remoteURL: $0.remote) }).first,
                  let local = PathResolver.resolve(path, mappings: [mounted])?.localURL,
                  seen.insert(local).inserted else { continue }
            urls.append(local)
        }
        return urls
    }
}
