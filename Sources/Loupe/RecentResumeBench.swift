#if DEBUG
import AppKit
import LoupeCore
import LoupeRender
import PDFKit

@MainActor enum RecentResumeBench {
    private struct Failure: Error, CustomStringConvertible { let description: String }

    static func run(first: URL, last: URL, pdf: URL) async -> Never {
        do {
            try await checks(first: first, last: last, pdf: pdf)
            print("recent resume bench passed")
            exit(0)
        } catch {
            fputs("recent resume bench failed: \(error)\n", stderr)
            exit(1)
        }
    }

    private static func check(_ condition: Bool, _ label: String) throws {
        if !condition { throw Failure(description: label) }
    }

    private static func wait(_ label: String, _ ready: () async -> Bool) async throws {
        let start = ContinuousClock.now
        while !(await ready()) {
            try check(ContinuousClock.now - start < .seconds(15), label)
            try await Task.sleep(for: .milliseconds(15))
        }
        print("\(label)\t\(ContinuousClock.now - start)")
    }

    private static func measure(_ label: String, _ action: () -> Void) {
        let before = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        action()
        let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - before
        print("\(label)\t\(Double(cpu) / 1e6) ms main CPU")
    }

    private static func checks(first: URL, last: URL, pdf: URL) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("loupe-recent-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("Photos", isDirectory: true)
        let files = (1...101).map { folder.appendingPathComponent(String(format: "%03d.png", $0)) }
        let document = root.appendingPathComponent("Reading.pdf")
        let setup = try await Task.detached {
            let filesOnDisk = FileManager.default
            try filesOnDisk.createDirectory(at: folder, withIntermediateDirectories: true)
            for i in 0..<100 { try filesOnDisk.copyItem(at: i == 99 ? last : first, to: files[i]) }
            try filesOnDisk.copyItem(at: pdf, to: document)
            guard let revision = PDFPageCoverage.Revision(document), let pageCount = PDFDocument(url: document)?.pageCount,
                  pageCount >= 7 else { throw Failure(description: "PDF fixture needs at least seven pages") }
            let database = try StateDatabase(directory: root.appendingPathComponent("State", isDirectory: true))
            return (FolderPositions(database: database), RecentStore(database: database), revision, pageCount)
        }.value
        let (positions, recent, revision, pageCount) = setup
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let reader = FileReader(threads: 1)
        let cache = ImageCache(loader: MetalPyramidLoader(), reader: reader)
        let thumbnails = ThumbnailStore(directory: nil, reader: reader, thumbSize: 320, limitBytes: 0)
        let registry = WindowRegistry()
        registry.positions = positions
        let settings = FolderSettings(database: nil)
        func makeController() throws -> ViewerWindowController {
            let controller = ViewerWindowController(cache: cache, thumbnails: thumbnails, thumbnailsReady: nil,
                                                    positions: positions, folderSettings: settings, recent: recent)
            registry.add(controller)
            guard let window = controller.window else { throw Failure(description: "missing Recent window") }
            window.tabbingMode = .disallowed
            window.setContentSize(NSSize(width: 1050, height: 720))
            window.level = .floating
            window.collectionBehavior.insert(.canJoinAllSpaces)
            window.center()
            window.makeKeyAndOrderFront(nil)
            return controller
        }
        let controller = try makeController()
        guard let window = controller.window else { throw Failure(description: "missing primary window") }
        app.activate(ignoringOtherApps: true)
        defer { window.close() }

        let history = positions.fileViews
        controller.open(files[0])
        try await wait("first presentation and known order") {
            guard controller.session.coverageOrderIsKnown, controller.session.playlist?.files.count == 100 else { return false }
            return await history.lastViewed([files[0]])[files[0]] != nil
        }
        controller.session.goLast()
        try await wait("last presentation") { await history.lastViewed([files[99]])[files[99]] != nil }
        let pdfOwner = positions.beginPDFPageCoverage(for: document, revision: revision, count: pageCount).owner
        positions.recordPDFPages(IndexSet([1, 3]), for: pdfOwner)
        defer { positions.endPDFPageCoverage(pdfOwner) }
        recent.readPDF(document, page: 5, count: pageCount, opening: true)

        measure("open Recent") { controller.showHome(tab: .recent) }
        controller.selectRecentItemForBench(folder)
        try await wait("position 100/100, viewed 2/100, 98 left") {
            guard let summary = controller.recentSummaryForBench(folder) else { return false }
            return summary.current == 100 && summary.positionTotal == 100 && summary.viewed == 2 && summary.remaining == 98
                && controller.recentDetailForBench == summary.detailLine
        }
        measure("open the saved photo") { controller.openRecentItemForBench() }
        try await wait("ordinary activation resumes 100") {
            !controller.isShowingHome && controller.session.playlist?.current == files[99]
        }
        controller.showHome(tab: .recent)
        controller.selectRecentItemForBench(document)
        try await wait("PDF position and PDF coverage separate") {
            guard let summary = controller.recentSummaryForBench(document) else { return false }
            return summary.kind == .pdf && summary.current == 6 && summary.viewed == 2 && summary.coverageTotal == pageCount
                && controller.recentDetailForBench == summary.detailLine
        }
        recent.readPDF(document, page: 6, count: pageCount, opening: false)
        positions.recordPDFPages(IndexSet(integer: 6), for: pdfOwner)
        try await wait("an open Recent updates its PDF position and coverage") {
            guard let summary = controller.recentSummaryForBench(document) else { return false }
            return summary.current == 7 && summary.viewed == 3 && controller.recentDetailForBench == summary.detailLine
        }

        let recentController = try makeController()
        guard let recentWindow = recentController.window, let visibleFrame = window.screen?.visibleFrame else {
            throw Failure(description: "missing second visible window")
        }
        defer { recentWindow.close() }
        let width = min(1050, visibleFrame.width / 2)
        window.setFrame(CGRect(x: visibleFrame.minX, y: visibleFrame.midY - 360, width: width, height: 720), display: true)
        recentWindow.setFrame(CGRect(x: visibleFrame.maxX - width, y: visibleFrame.midY - 360, width: width, height: 720), display: true)
        window.orderFrontRegardless()
        recentWindow.makeKeyAndOrderFront(nil)
        measure("open Recent in the second window") { recentController.showHome(tab: .recent) }
        recentController.selectRecentItemForBench(folder)
        try await wait("both Recent windows resolve the same photo and PDF cards") {
            window.occlusionState.contains(.visible) && recentWindow.occlusionState.contains(.visible)
                && controller.recentSummaryForBench(folder)?.coverageTotal == 100
                && recentController.recentSummaryForBench(folder)?.coverageTotal == 100
                && controller.recentSummaryForBench(document)?.viewed == 3
                && recentController.recentSummaryForBench(document)?.viewed == 3
        }
        controller.showHome(tab: .folders, revealCurrentPhoto: true)
        try await wait("active File View lists the folder and enables directory events") {
            controller.recentFileViewCountForBench(folder) == 100 && controller.recentFileViewWatchReadyForBench(folder)
        }
        try await Task.detached {
            try FileManager.default.copyItem(at: first, to: files[100])
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2)], ofItemAtPath: files[100].path)
        }.value
        try await wait("File View observes the newly added photo") { controller.recentFileViewCountForBench(folder) == 101 }
        do {
            try await wait("live older-mtime arrival, two viewed, 99 left") {
                guard let summary = recentController.recentSummaryForBench(folder) else { return false }
                return summary.coverageTotal == 101 && summary.viewed == 2 && summary.remaining == 99 && summary.newPhotos == 1
                    && recentController.recentDetailForBench == summary.detailLine
            }
        } catch {
            let card = recentController.recentSummaryForBench(folder)?.detailLine ?? "no card summary"
            let details = recentController.recentDetailForBench ?? "no selected details"
            if let entry = recent.entry(for: folder), let state = recent.resumeState(for: entry) {
                let model = await ResumeSummary.photos(state, history: history, reader: UUID())?.summary.detailLine
                print("Recent after arrival  stored \(model ?? "unknown")  card \(card)  selection \(details)")
            }
            throw error
        }
        try await Task.detached { try FileManager.default.removeItem(at: files[49]) }.value
        try await wait("live deletion keeps coverage and known arrivals") {
            guard let summary = recentController.recentSummaryForBench(folder) else { return false }
            return summary.coverageTotal == 100 && summary.viewed == 2 && summary.remaining == 98 && summary.newPhotos == 1
        }
        var invoked = false
        measure("Continue from First Unseen") { invoked = recentController.continueRecentItemForBench() }
        try check(invoked, "unseen menu action unavailable")
        try await wait("the separate action opens 002") { recentController.session.playlist?.current == files[1] }
        try await wait("002 is presented") { await history.lastViewed([files[1]])[files[1]] != nil }
        try await wait("the viewer stores the complete position for 002") {
            let entry = recent.entry(for: folder)
            return entry?.file == files[1].lastPathComponent && entry?.index == 1 && entry?.count == 100
        }

        try await Task.detached {
            try FileManager.default.moveItem(at: folder, to: root.appendingPathComponent("Disconnected"))
        }.value
        recentController.showHome(tab: .recent)
        recentController.selectRecentItemForBench(folder)
        do {
            try await wait("unavailable folder keeps a stale position") {
                guard let summary = recentController.recentSummaryForBench(folder) else { return false }
                return summary.current == 2 && summary.positionTotal == 100 && summary.isStale
            }
        } catch {
            let card = recentController.recentSummaryForBench(folder)?.detailLine ?? "no card summary"
            print("Recent after source removal  card \(card)")
            throw error
        }
        recent.hide(folder.standardizedFileURL.path)
        recentController.showHome(tab: .recent)
        try await wait("removed item does not return") {
            recent.entry(for: folder)?.hidden == true && recentController.recentSummaryForBench(folder) == nil
        }
        try await Task.detached {
            positions.flush()
            recent.flush()
            try FileManager.default.removeItem(at: root)
        }.value
    }
}
#endif
