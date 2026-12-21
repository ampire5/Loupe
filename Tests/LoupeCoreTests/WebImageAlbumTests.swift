import Foundation
import Testing
@testable import LoupeCore

@Suite struct WebImageAlbumTests {
    @Test func queryFolderAndOriginals() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let album = WebImageAlbum.shared
        let folder = try await album.prepare(root: root, query: "../fox: red")
        #expect(folder.deletingLastPathComponent().path == root.path)
        #expect(try await album.prepare(root: root, query: "../fox: red") == folder)
        #expect(try await album.prepare(root: root, query: "../fox/ red") != folder)
        let url = URL(string: "https://example.org/photo.exe")!
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        #expect(try await album.store(Data("not an image".utf8), from: url, minimum: .any, in: folder) == .rejected)
        #expect(try await album.store(png, from: url, minimum: .hd, in: folder) == .rejected)
        #expect(try await album.store(png, from: url, minimum: .any, in: folder) == .saved)
        #expect(try await album.store(png, from: url, minimum: .any, in: folder) == .existing)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        #expect(files.count == 1)
        let file = try #require(files.first)
        #expect(file.pathExtension == "png")
        #expect(try Data(contentsOf: file) == png)
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: root)
        await #expect(throws: (any Error).self) { try await album.prepare(root: root, query: "../fox: red") }
    }
}
