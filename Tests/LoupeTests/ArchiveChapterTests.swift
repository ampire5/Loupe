import Foundation
import HomeScreenModel
import Testing
@testable import Loupe

struct ArchiveChapterTests {
    @Test func siblingsIncludeArchivesAndFoldersButNotPhotos() {
        let entries = [("A", BrowserEntry.Kind.folder), ("B.zip", .archive), ("C.cbz", .archive),
                       ("D.jpg", .file), ("E.cbr", .archive)].map { name, kind in
            BrowserEntry(url: URL(fileURLWithPath: "/example/" + name, isDirectory: kind == .folder),
                         name: name, kind: kind)
        }
        #expect(NativeFolderPresentation.chapterContainers(entries, archives: true).map(\.name) == ["A", "B.zip", "C.cbz", "E.cbr"])
        #expect(NativeFolderPresentation.chapterContainers(entries, archives: false).map(\.name) == ["A"])
    }
}
