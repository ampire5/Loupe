import AppKit
import LoupeCore

struct PDFBookmarkPosition: Codable, Equatable, Sendable {
    let page: Int
    let anchor: CGPoint
    let fit: ZoomMode?
    let scale: CGFloat

    func isValid(pageCount: Int) -> Bool {
        guard PDFLocationBookmark.valid(page: page, count: pageCount, anchor: anchor),
              scale.isFinite, scale > 0 else { return false }
        switch fit {
        case .actual, .free: return false
        default: return true
        }
    }
}

struct PDFLocationBookmark: Codable, Equatable, Sendable {
    let id: UUID
    var name: String
    let position: PDFBookmarkPosition

    static func valid(page: Int, count: Int, anchor: CGPoint) -> Bool {
        page >= 0 && page < count && (0...1).contains(anchor.x) && (0...1).contains(anchor.y)
    }
}

/// The route admits updates in memory and serializes them with file moves in the persistence backend.
/// A nil load denotes a document with no bookmark record. Encoded empty lists are authoritative.
struct PDFBookmarkPersistence {
    struct Route {
        let load: @Sendable () async throws -> Data?
        let replace: @MainActor (Data) -> Bool
        let isCurrent: @MainActor () -> Bool
        let recordReading: @MainActor (String) -> Void
        let close: @MainActor () -> Void
    }

    let routeForFile: @MainActor (URL) -> Route
}

private struct StoredPDFBookmarks: Codable, Equatable, Sendable {
    var pages: Set<Int>
    var locations: [PDFLocationBookmark]?
}

private actor PDFBookmarkLoader {
    static let shared = PDFBookmarkLoader()

    func load(_ read: @Sendable () async throws -> Data?) async throws -> StoredPDFBookmarks? {
        try Task.checkCancellation()
        let bytes = try await read()
        try Task.checkCancellation()
        return try bytes.map { try JSONDecoder().decode(StoredPDFBookmarks.self, from: $0) }
    }
}

/// One live set of document bookmarks for all readers using the same FolderPositions and path.
/// A reader's own view supplies the other PDFExtras and keeps its usual reading-position lifecycle.
@MainActor final class PDFDocumentBookmarks {
    private static let catalogs = NSMapTable<FolderPositions, NSMapTable<NSString, PDFDocumentBookmarks>>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)
    private let readers = NSHashTable<PDFReaderView>.weakObjects()
    private let route: PDFBookmarkPersistence.Route?
    private var contents: StoredPDFBookmarks
    private var hydration: Task<Void, Never>?
    private var ready: Bool
    private var closed = false

    var isCurrent: Bool { !closed && (route?.isCurrent() ?? true) }
    var isLoading: Bool { hydration != nil && isCurrent }
    var canEdit: Bool { ready && isCurrent }
    var pages: Set<Int> { canEdit ? contents.pages : [] }
    var locations: [PDFLocationBookmark]? { canEdit ? contents.locations : nil }

    private init(_ extras: PDFExtras?, route: PDFBookmarkPersistence.Route?) {
        self.route = route
        contents = StoredPDFBookmarks(pages: extras?.bookmarks ?? [], locations: extras?.locationBookmarks)
        ready = route == nil
        if let route {
            let read = route.load
            hydration = Task(priority: .utility) { [weak self] in
                do {
                    let stored = try await PDFBookmarkLoader.shared.load(read)
                    guard !Task.isCancelled, let self else { return }
                    finishLoading(stored)
                } catch {
                    guard !Task.isCancelled, let self else { return }
                    hydration = nil
                    notifyReaders()
                }
            }
        }
    }

    isolated deinit { close() }

    static func shared(for url: URL, in positions: FolderPositions?, persistence: PDFBookmarkPersistence? = nil,
                       initial: @autoclosure () -> PDFExtras?) -> PDFDocumentBookmarks {
        guard let positions else {
            return PDFDocumentBookmarks(initial(), route: persistence?.routeForFile(url))
        }
        let catalog: NSMapTable<NSString, PDFDocumentBookmarks>
        if let existing = catalogs.object(forKey: positions) { catalog = existing }
        else {
            catalog = .strongToWeakObjects()
            catalogs.setObject(catalog, forKey: positions)
        }
        let key = url.standardizedFileURL.path as NSString
        if let existing = catalog.object(forKey: key), existing.isCurrent { return existing }
        let bookmarks = PDFDocumentBookmarks(initial(), route: persistence?.routeForFile(url))
        catalog.setObject(bookmarks, forKey: key)
        return bookmarks
    }

    func attach(_ reader: PDFReaderView) { readers.add(reader) }

    func detach(_ reader: PDFReaderView, in positions: FolderPositions?) {
        readers.remove(reader)
        guard readers.allObjects.isEmpty else { return }
        close()
        guard let positions, let catalog = Self.catalogs.object(forKey: positions) else { return }
        let key = reader.url.standardizedFileURL.path as NSString
        if catalog.object(forKey: key) === self { catalog.removeObject(forKey: key) }
    }

    func close() {
        guard !closed else { return }
        closed = true
        hydration?.cancel()
        hydration = nil
        route?.close()
    }

    func copy(into extras: inout PDFExtras) {
        extras.bookmarks = contents.pages
        extras.locationBookmarks = contents.locations
    }

    func recordReading(_ view: String, fallback: () -> Void) {
        guard isCurrent else { return }
        if let route { route.recordReading(view) }
        else { fallback() }
    }

    @discardableResult
    func togglePage(_ page: Int) -> Bool {
        var updated = contents
        if updated.pages.remove(page) == nil { updated.pages.insert(page) }
        return replace(with: updated)
    }

    @discardableResult
    func add(name: String, position: PDFBookmarkPosition) -> Bool {
        guard let name = Self.bookmarkName(name) else { return true }
        let entry = PDFLocationBookmark(id: UUID(), name: name, position: position)
        var updated = contents
        if updated.locations == nil { updated.locations = [entry] }
        else { updated.locations?.append(entry) }
        return replace(with: updated)
    }

    @discardableResult
    func rename(_ id: UUID, to name: String) -> Bool {
        guard let index = contents.locations?.firstIndex(where: { $0.id == id }),
              let name = Self.bookmarkName(name) else { return true }
        var updated = contents
        updated.locations?[index].name = name
        return replace(with: updated)
    }

    @discardableResult
    func delete(_ id: UUID) -> Bool {
        guard let index = contents.locations?.firstIndex(where: { $0.id == id }) else { return true }
        var updated = contents
        updated.locations?.remove(at: index)
        return replace(with: updated)
    }

    private func finishLoading(_ stored: StoredPDFBookmarks?) {
        hydration = nil
        guard isCurrent else { notifyReaders(); return }
        if let stored { contents = stored }
        else if !contents.pages.isEmpty || contents.locations != nil {
            // Migrate an existing legacy list before pdf_views can evict it.
            guard write(contents) else { notifyReaders(); return }
        }
        ready = true
        notifyReaders()
    }

    private func replace(with updated: StoredPDFBookmarks) -> Bool {
        guard canEdit else { return false }
        guard updated != contents else { return true }
        guard write(updated) else { notifyReaders(); return false }
        contents = updated
        notifyReaders()
        return true
    }

    private func write(_ updated: StoredPDFBookmarks) -> Bool {
        guard let route else { return true }
        guard let bytes = try? JSONEncoder().encode(updated) else { return false }
        return route.replace(bytes)
    }

    private static func bookmarkName(_ input: String) -> String? {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    private func notifyReaders() {
        for reader in readers.allObjects { reader.documentBookmarksDidChange() }
    }
}
