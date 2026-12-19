import AppKit
import LoupeCore
import PDFKit

extension NativeFolderWindowBench {
    private enum PDFCheckError: Error { case failed(String) }

    @MainActor static func checkPDF(_ viewer: ViewerWindowController, folder: URL) async throws {
        // Keep a single card in its own directory so the real grid pick is unambiguous.
        let documents = folder.appendingPathComponent("PDF-Window-Bench", isDirectory: true)
        let file = documents.appendingPathComponent("Sample.pdf").quicklyStandardized
        try await Task.detached(priority: .utility) {
            try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
            var box = CGRect(x: 0, y: 0, width: 612, height: 792)
            guard let context = CGContext(file as CFURL, mediaBox: &box, nil) else {
                throw PDFCheckError.failed("Could not create fixture PDF")
            }
            for index in 0..<3 {
                context.beginPDFPage(nil)
                context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
                context.fill(box)
                context.setFillColor(red: CGFloat(index + 1) / 4, green: 0.25, blue: 0.6, alpha: 1)
                context.fill(CGRect(x: 48, y: 72, width: 516, height: 648))
                context.endPDFPage()
            }
            context.closePDF()
        }.value

        func require(_ condition: Bool, _ label: String) throws {
            if !condition { throw PDFCheckError.failed(label) }
        }
        func wait(_ label: String, _ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(8)
            while !condition(), .now < deadline { try await Task.sleep(for: .milliseconds(25)) }
            if !condition(), let host = viewer.directFolder {
                print("PDF bench state", host.location, host.page.total55, host.page.native55?.report as Any,
                      viewer.pdfReader?.pageIndex as Any)
            }
            try require(condition(), "Timeout at \(label)")
        }
        func checkReader(_ label: String, page: Int = 0) async throws {
            try await wait("\(label) mount") { viewer.pdfReader?.url.quicklyStandardized == file }
            guard let reader = viewer.pdfReader, let window = viewer.window else {
                throw PDFCheckError.failed("\(label) missing reader or window")
            }
            try require(!viewer.isShowingHome && reader.window === window && reader.superview != nil
                && !reader.isHiddenOrHasHiddenAncestor && viewer.viewerView.isHidden,
                "\(label): reader not visibly mounted")
            // Check immediately, without allowing the photo transit's timeout to
            // remove a stranded browser cover after the PDF has already mounted.
            try require(viewer.directFolder?.container.coveringViewer == false
                && viewer.directFolder?.container.isHidden == true
                && viewer.zoomTransit.result != "awaiting",
                "\(label): browser still covering PDF")
            try await wait("\(label) document") {
                reader.canvas.document?.pageCount == 3 && reader.canvas.currentPage != nil
                    && reader.canvas.bounds.width > 0 && reader.canvas.bounds.height > 0
                    && reader.pageIndex == page
            }
            try require(viewer.missionSessions?.current.viewer?.quicklyStandardized == file,
                        "Stale photo in PDF tab")
            print("PDF window PASS", label, reader.pageIndex)
            fflush(nil)
        }

        viewer.open(file)
        try await checkReader("direct")
        guard let sessions = viewer.missionSessions, let reader = viewer.pdfReader,
              let page = reader.canvas.document?.page(at: 1) else {
            throw PDFCheckError.failed("Missing mission session or second PDF page")
        }
        reader.canvas.go(to: page)
        try await wait("page navigation") { reader.pageIndex == 1 }
        let originalHeight = reader.canvas.frame.height
        reader.toggleReadingControls()
        try require(reader.canvas.frame.height > originalHeight && reader.pageIndex == 1, "hide PDF controls")
        reader.toggleReadingControls()
        try require(reader.canvas.frame.height == originalHeight && reader.pageIndex == 1, "restore PDF controls")
        let pdfTab = sessions.selected
        let otherTab = viewer.missionAdd(folder, start: true)
        try await wait("start tab") {
            sessions.selected == otherTab && viewer.isShowingHome && viewer.pdfReader == nil
                && viewer.directFolder?.page.showsStart == true
        }
        viewer.missionSelect(pdfTab)
        try await checkReader("tab return", page: 1)

        viewer.browseFolder(nil)
        try await wait("PDF folder grid") {
            guard let host = viewer.directFolder else { return false }
            return viewer.isShowingHome && viewer.pdfReader == nil && host.page.total55 == 1
                && host.page.id55(0) != nil && host.page.native55?.confirmed62 != nil
                && (host.page.native55?.ready ?? 0) > 0
        }
        guard let grid = viewer.directFolder?.page.native55 else {
            throw PDFCheckError.failed("Missing PDF card grid")
        }
        grid.focus()
        grid.testPick()
        try await checkReader("grid", page: 1)
        let photo = folder.appendingPathComponent("photo0.jpg").quicklyStandardized
        viewer.missionSelect(otherTab)
        viewer.open(photo)
        try await wait("photo tab") { viewer.session.playlist?.current.quicklyStandardized == photo }
        viewer.missionSelect(pdfTab)
        try await checkReader("photo to PDF", page: 1)
        viewer.missionSelect(otherTab)
        try await wait("PDF to photo") {
            viewer.pdfReader == nil && !viewer.viewerView.isHidden && !viewer.isShowingHome &&
                viewer.directFolder?.container.isHidden == true && viewer.session.playlist?.current.quicklyStandardized == photo
        }
        print("Viewer switch PASS")
        if let path = ProcessInfo.processInfo.environment["LOUPE_BENCH_PDF"], !path.isEmpty {
            let external = URL(fileURLWithPath: path)
            let start = ContinuousClock.now
            viewer.open(external)
            try await wait("external PDF") {
                guard let reader = viewer.pdfReader, reader.url == external,
                      let document = reader.canvas.document else { return false }
                return document.pageCount > 0 && reader.canvas.currentPage != nil && !reader.canvas.isHiddenOrHasHiddenAncestor
            }
            print("External PDF PASS", viewer.pdfReader?.canvas.document?.pageCount ?? 0, start.duration(to: .now))
        }
    }
}
