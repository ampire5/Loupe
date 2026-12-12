import AppKit
import Observation
import UniformTypeIdentifiers

struct AssociationFormat: Identifiable, Sendable {
    let id: String
    let title: String
    let extensions: String

    init(_ id: String, _ title: String, _ extensions: String) {
        self.id = id
        self.title = title
        self.extensions = extensions
    }

    static let images = [
        Self("public.jpeg", "JPEG", ".jpg, .jpeg, .jpe"), Self("public.png", "PNG", ".png"),
        Self("public.heic", "HEIC", ".heic"), Self("public.heif", "HEIF", ".heif"),
        Self("public.avif", "AVIF", ".avif"), Self("public.jpeg-xl", "JPEG XL", ".jxl"),
        Self("org.webmproject.webp", "WebP", ".webp"), Self("public.tiff", "TIFF", ".tif, .tiff"),
        Self("com.compuserve.gif", "GIF", ".gif"), Self("com.microsoft.bmp", "BMP", ".bmp")
    ]
    static let comics = [
        Self("public.cbz-archive", "CBZ", ".cbz"), Self("public.cbr-archive", "CBR", ".cbr")
    ]
    static let videos = [
        Self("public.mpeg-4", "MPEG-4", ".mp4"), Self("com.apple.m4v-video", "M4V", ".m4v"),
        Self("com.apple.quicktime-movie", "QuickTime", ".mov"), Self("org.matroska.mkv", "Matroska", ".mkv"),
        Self("org.webmproject.webm", "WebM", ".webm"), Self("public.avi", "AVI", ".avi"),
        Self("public.avchd-mpeg-2-transport-stream", "AVCHD", ".mts, .m2ts"),
        Self("public.mpeg-2-transport-stream", "MPEG transport stream", ".ts"),
        Self("public.mpeg", "MPEG", ".mpg, .mpeg"), Self("com.microsoft.windows-media-wmv", "Windows Media", ".wmv"),
        Self("com.adobe.flash.video", "Flash Video", ".flv"), Self("public.3gpp", "3GPP", ".3gp")
    ]
    static let documents = [Self("com.adobe.pdf", "PDF", ".pdf")]
    static let all = images + comics + videos + documents
}

enum AssociationHandler: Equatable, Sendable {
    case unavailable
    case none
    case application(URL)

    var applicationPath: String? {
        guard case .application(let url) = self else { return nil }
        return url.path
    }

    var displayName: String {
        switch self {
        case .unavailable: "Format unavailable on this Mac"
        case .none: "No default app"
        case .application(let url): url.deletingPathExtension().lastPathComponent
        }
    }
}

@MainActor @Observable
final class FileAssociations {
    typealias Lookup = @Sendable (String) async -> AssociationHandler
    typealias Assign = @MainActor (String) async throws -> Void
    private let lookup: Lookup
    private let assign: Assign
    private let app: AssociationHandler
    private(set) var handlers: [String: AssociationHandler] = [:]
    private(set) var busy = false
    private(set) var status = ""
    private(set) var failures: [String] = []

    init(appURL: URL, lookup: @escaping Lookup, assign: @escaping Assign) {
        app = .application(appURL.standardizedFileURL)
        self.lookup = lookup
        self.assign = assign
    }

    static func live() -> FileAssociations {
        let appURL = Bundle.main.bundleURL.standardizedFileURL
        return FileAssociations(appURL: appURL, lookup: { id in
            await Task.detached(priority: .userInitiated) {
                guard let type = UTType(id), type.isDeclared else { return AssociationHandler.unavailable }
                guard let url = NSWorkspace.shared.urlForApplication(toOpen: type) else { return .none }
                return .application(url.standardizedFileURL)
            }.value
        }, assign: { id in
            guard let type = UTType(id) else { throw CocoaError(.featureUnsupported) }
            try await NSWorkspace.shared.setDefaultApplication(at: appURL, toOpen: type)
        })
    }

    func canSet(_ format: AssociationFormat) -> Bool {
        guard let handler = handlers[format.id] else { return false }
        return handler != app && handler != .unavailable
    }

    func refresh() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        var snapshot: [String: AssociationHandler] = [:]
        for format in AssociationFormat.all { snapshot[format.id] = await lookup(format.id) }
        handlers = snapshot
    }

    func set(_ formats: [AssociationFormat]) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        failures = []
        var changed = 0, existing = 0, unavailable = 0
        var stoppedAt: String?
        for format in formats {
            let id = format.id
            let before = await lookup(id)
            handlers[id] = before
            if before == app { existing += 1; continue }
            if before == .unavailable { unavailable += 1; continue }
            status = "Setting the default for \(format.title)…"
            var error: NSError?
            do { try await assign(id) } catch let failure { error = failure as NSError }
            let after = await lookup(id)
            handlers[id] = after
            let cancelled = error.map {
                ($0.domain == NSCocoaErrorDomain && $0.code == NSUserCancelledError)
                    || ($0.domain == NSOSStatusErrorDomain && $0.code == -128)
            } ?? false
            if after == app {
                changed += 1
            } else if !cancelled {
                let detail: String
                if let error { detail = error.localizedDescription }
                else if case .application(let url) = after { detail = "macOS still uses \(url.path)." }
                else { detail = after.displayName }
                failures.append("\(format.title) — \(detail)")
            }
            if cancelled { stoppedAt = format.title; break }
        }
        var parts = ["\(changed) changed", "\(existing) already set"]
        if unavailable > 0 { parts.append("\(unavailable) unavailable") }
        if !failures.isEmpty { parts.append("\(failures.count) failed") }
        status = (stoppedAt.map { "Cancelled at \($0). " } ?? "") + parts.joined(separator: ", ") + "."
    }
}
