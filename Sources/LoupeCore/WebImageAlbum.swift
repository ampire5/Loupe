import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A query is a normal folder, usable offline without the search server or a catalog.
public actor WebImageAlbum {
    public static let shared = WebImageAlbum()

    private func identifier(_ string: String) -> String {
        SHA256.hash(data: Data(string.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
    }

    public func prepare(root: URL, query: String) throws -> URL {
        try Task.checkCancellation()
        let manager = FileManager.default
        guard root.isFileURL, try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw WebImageFiles.FileError.missingDestination
        }
        let text = query.precomposedStringWithCanonicalMapping
        let safe = text.components(separatedBy: CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:")))
            .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        let title = String(safe.unicodeScalars.prefix(40))
        let folder = root.appendingPathComponent((title.isEmpty ? "Images" : title) + " · " + identifier(text), isDirectory: true)
        do { try manager.createDirectory(at: folder, withIntermediateDirectories: false) }
        catch CocoaError.fileWriteFileExists { }
        let attributes = try manager.attributesOfItem(atPath: folder.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else {
            throw WebImageFiles.FileError.missingDestination
        }
        return folder
    }

    public enum Outcome: Sendable { case saved, existing, rejected }

    public func collect(_ url: URL, minimum: WebImageMinimumResolution, in folder: URL) async throws -> Outcome {
        let bytes = try await WebImageFiles.shared.read(url, priority: ReadPriority(0))
        return try store(bytes.data, from: url, minimum: minimum, in: folder)
    }

    func store(_ data: Data, from url: URL, minimum: WebImageMinimumResolution, in folder: URL) throws -> Outcome {
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source), let format = UTType(type as String),
              format.conforms(to: .image), !format.conforms(to: .svg),
              let ext = format.preferredFilenameExtension,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, minimum.includes(PixelSize(width: width, height: height))
        else { return .rejected }
        let name = identifier(url.absoluteString) + "." + ext
        if FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) { return .existing }
        _ = try WebImageFiles.save(data, named: name, to: folder)
        return .saved
    }
}
