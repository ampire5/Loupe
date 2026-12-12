#if DEBUG
import AppKit
import LoupeCore
import LoupeRender
import PDFKit

/// Real-window replay. Both inputs are the neutral mixed-size reading fixture and its same-length replacement.
@MainActor enum PDFPageVisibilityBench {
    private struct Fixture: Sendable {
        let folder: URL
        let primary: URL
        let secondary: URL
        let firstRevision: PDFPageCoverage.Revision
        let secondRevision: PDFPageCoverage.Revision
    }

    static func run(_ original: URL, replacement: URL) async -> Never {
        let fixture: Fixture
        do { fixture = try await Task.detached { try stage(original, replacement: replacement) }.value }
        catch { fail("staging test documents: \(error)") }

        var sampleCount = 0, commitCount = 0
        var longestSample: UInt64 = 0, longestCommit: UInt64 = 0
        PDFPageVisibility.benchSampleCPU = { sampleCount += 1; longestSample = max(longestSample, $0) }
        PDFPageVisibility.benchCommitCPU = { commitCount += 1; longestCommit = max(longestCommit, $0) }
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.finishLaunching()
        let defaults = UserDefaults.standard
        var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments["PDFDisableLinkPreviews"] = false
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        let state = fixture.folder.appendingPathComponent("state", isDirectory: true)
        let positions: FolderPositions
        do {
            positions = try await Task.detached { FolderPositions(database: try StateDatabase(directory: state)) }.value
        } catch { fail("opening the state database: \(error)") }
        let reader = FileReader(threads: 1)
        let cache = ImageCache(loader: MetalPyramidLoader(), reader: reader)
        let thumbnails = ThumbnailStore(directory: nil, reader: reader, thumbSize: 320, limitBytes: 0)
        let registry = WindowRegistry()
        registry.onTabOverviewVisibilityChange = { $0.setTabOverviewVisible($1) }
        let makeController = { (positions: FolderPositions) in
            let controller = ViewerWindowController(cache: cache, thumbnails: thumbnails, thumbnailsReady: nil,
                positions: positions, folderSettings: FolderSettings(database: nil), recent: RecentStore(database: nil))
            registry.add(controller)
            controller.window?.level = .floating
            controller.window?.collectionBehavior.insert(.canJoinAllSpaces)
            return controller
        }
        let controller = makeController(positions)
        guard let window = controller.window else { fail("PDF window") }
        window.setContentSize(NSSize(width: 1080, height: 720))
        window.center()
        controller.showWindow(nil)
        controller.bringToFront()
        await check("visible real window") { window.occlusionState.contains(.visible) }
        controller.open(fixture.primary)
        guard let primary = controller.pdfReader else { fail("primary PDF reader") }
        await check("primary PDF open") { primary.canvas.document != nil }
        guard let document = primary.canvas.document, document.pageCount >= 12 else { fail("primary fixture page count") }
        guard document.page(at: 2)?.rotation == 90 else { fail("primary fixture rotation") }
        func shown() -> IndexSet {
            positions.pdfPageCoverage(for: fixture.primary, revision: fixture.firstRevision)?.pages ?? []
        }
        func secondaryShown() -> IndexSet {
            positions.pdfPageCoverage(for: fixture.secondary, revision: fixture.secondRevision)?.pages ?? []
        }

        action("initial paged layout", window) { configure(primary, mode: .singlePage, page: 0) }
        await check("initial page", diagnostic: {
            let canvas = primary.canvas
            return "shown \(shown()), label \(shownLabel(primary) ?? "missing"), current \(primary.pageIndex), PDFKit visible \(canvas.visiblePages.map(document.index(for:)))"
        }) { shown() == IndexSet([0]) }
        action("jump and return", window) { go(primary, to: 11) }
        await check("direct jump") { shown() == IndexSet([0, 11]) }
        action("rotated spread", window) {
            primary.canvas.displaysAsBook = false
            configure(primary, mode: .twoUp, page: 2)
        }
        await check("both pages of the rotated spread") { shown() == IndexSet([0, 2, 3, 11]) }

        action("continuous fit", window) {
            configure(primary, mode: .singlePageContinuous, page: 5)
            primary.setScale(0.35)
            go(primary, to: 5)
        }
        await check("multiple pages in continuous viewport") {
            shown().contains(5) && (shown().contains(4) || shown().contains(6))
        }
        action("set paged layout for fast navigation", window) {
            configure(primary, mode: .singlePage, page: 0)
        }
        try? await Task.sleep(for: .milliseconds(260))
        let beforeSweep = shown()
        let choices = (1..<11).filter { !beforeSweep.contains($0) }
        guard choices.count >= 2 else { fail("fixture leaves too few pages to replay rapid navigation: \(shown())") }
        action("rapid first page", window) { go(primary, to: choices[0]) }
        try? await Task.sleep(for: .milliseconds(15))
        action("rapid settled page", window) { go(primary, to: choices[1]) }
        await check("rapid navigation counts only settled viewport") {
            shown() == beforeSweep.union(IndexSet([choices[1]]))
        }

        guard let previewTarget = (1..<11).first(where: { !shown().contains($0) }),
              let page = primary.canvas.currentPage, let destination = document.page(at: previewTarget) else {
            fail("link preview fixture")
        }
        let previewOrigin = primary.pageIndex
        let beforePreview = shown()
        let box = page.bounds(for: .cropBox)
        let link = PDFAnnotation(bounds: CGRect(x: box.midX - 10, y: box.midY - 10, width: 20, height: 20),
                                 forType: .link, withProperties: nil)
        link.destination = PDFDestination(page: destination, at: .zero)
        page.addAnnotation(link)
        var nextFocusAttempt = ContinuousClock.now
        await check("link preview fixture can receive keyboard input") {
            if primary.canPreviewLinks { return true }
            if ContinuousClock.now >= nextFocusAttempt {
                controller.bringToFront()
                window.makeKeyAndOrderFront(nil)
                primary.focus()
                nextFocusAttempt = ContinuousClock.now + .seconds(1)
            }
            return false
        }
        action("local link preview", window) { primary.previewVisibleLink() }
        await check("local link preview rendered") { primary.linkPreview.renderedImage != nil }
        try? await Task.sleep(for: .milliseconds(260))
        guard shown() == beforePreview && primary.pageIndex == previewOrigin else { fail("preview advanced coverage") }
        _ = primary.dismissLinkPreviewForEscape()
        page.removeAnnotation(link)

        guard let hiddenTarget = (1..<11).first(where: { !shown().contains($0) }) else { fail("hidden target fixture") }
        let beforeHide = shown()
        action("hide during layout", window) {
            go(primary, to: hiddenTarget)
            window.orderOut(nil)
        }
        try? await Task.sleep(for: .milliseconds(350))
        guard shown() == beforeHide else { fail("hidden viewport advanced coverage: \(shown())") }
        controller.bringToFront()
        await check("shown again") { shown().contains(hiddenTarget) }

        let beforeOverview = shown()
        guard let coveredTarget = (1..<11).first(where: { !beforeOverview.contains($0) }) else { fail("overview fixture") }
        action("open tab overview", window) {
            registry.showTabOverview(in: window)
            go(primary, to: coveredTarget)
        }
        guard registry.tabOverview(in: window) != nil, controller.isTabOverviewVisible else { fail("native tab overview opening") }
        try? await Task.sleep(for: .milliseconds(350))
        guard shown() == beforeOverview else { fail("tab overview advanced coverage") }
        go(primary, to: hiddenTarget)
        registry.dismissTabOverview(in: window, restoreFocus: true)

        action("compare", window) { primary.compareWith(fixture.secondary) }
        await check("comparison document") { primary.comparison?.canvas.document != nil }
        guard let secondary = primary.comparison else { fail("secondary reader") }
        let beforeComparison = shown()
        action("both comparison panes", window) {
            configure(primary, mode: .singlePage, page: 2)
            configure(secondary, mode: .singlePage, page: 2)
        }
        await check("independent comparison progress") {
            shown() == beforeComparison && secondaryShown() == IndexSet([2])
        }
        action("close comparison before layout settles", window) {
            go(secondary, to: 10)
            primary.stopComparison()
            go(primary, to: 2)
        }
        try? await Task.sleep(for: .milliseconds(350))
        guard secondaryShown() == IndexSet([2]) else { fail("closed comparison viewport advanced coverage") }

        let saved = controller.sessionTab()
        let settledFirst = shown()
        window.close()
        let restoredPositions: FolderPositions
        do {
            restoredPositions = try await Task.detached {
                positions.flush()
                return FolderPositions(database: try StateDatabase(directory: state))
            }.value
        } catch { fail("reopening the state database: \(error)") }
        guard restoredPositions.pdfPageCoverage(for: fixture.primary, revision: fixture.firstRevision)?.pages == settledFirst else {
            fail("coverage reopened from the state database")
        }
        let restored = makeController(restoredPositions)
        restored.showWindow(nil)
        restored.bringToFront()
        restored.restore(.open(saved))
        let expectedLabel = "Shown \(settledFirst.count) of \(document.pageCount)"
        await check("restore existing position and coverage") {
            guard let reader = restored.pdfReader, reader.canvas.document != nil else { return false }
            return reader.pageIndex == 2 && shownLabel(reader) == expectedLabel
                && restoredPositions.pdfPageCoverage(for: fixture.primary, revision: fixture.firstRevision)?.pages == settledFirst
        }
        restored.window?.close()

        let revised: PDFPageCoverage.Revision
        do { revised = try await Task.detached { try replace(fixture) }.value }
        catch { fail("replacing test document: \(error)") }
        guard revised != fixture.firstRevision, restoredPositions.pdfPageCoverage(for: fixture.primary, revision: revised) == nil else {
            fail("same-size replacement reused the first revision")
        }
        let reopened = makeController(restoredPositions)
        reopened.showWindow(nil)
        reopened.bringToFront()
        reopened.open(fixture.primary)
        guard let reopenedWindow = reopened.window, let next = reopened.pdfReader else { fail("replacement reader") }
        await check("replacement PDF open") { next.canvas.document != nil }
        action("replacement layout", reopenedWindow) { configure(next, mode: .singlePage, page: 1) }
        await check("replacement starts with fresh coverage") {
            restoredPositions.pdfPageCoverage(for: fixture.primary, revision: revised)?.pages == IndexSet([1])
                && restoredPositions.pdfPageCoverage(for: fixture.primary, revision: fixture.firstRevision) == nil
        }
        action("compare two panes of the same PDF", reopenedWindow) {
            if let screen = reopenedWindow.screen {
                reopenedWindow.setContentSize(NSSize(width: min(1600, screen.visibleFrame.width), height: 720))
                reopenedWindow.center()
            }
            next.compareWith(fixture.primary)
        }
        await check("same-file companion open") { next.comparison?.canvas.document != nil }
        guard let same = next.comparison else { fail("same-file companion") }
        action("same-file panes at the same starting page", reopenedWindow) {
            configure(next, mode: .singlePage, page: 1)
            configure(same, mode: .singlePage, page: 1)
            NSApp.sendAction(NSSelectorFromString("toggleSync"), to: next, from: nil)
        }
        let total = next.canvas.document?.pageCount ?? 0
        await check("both same-file panes show existing coverage") {
            shownLabel(next) == "Shown 1 of \(total)" && shownLabel(same) == "Shown 1 of \(total)"
        }
        action("advance only the second same-file pane", reopenedWindow) { same.navigate(PDFRow(page: 4, label: "")) }
        await check("both labels update when only one pane advances", diagnostic: {
            "pages \(next.pageIndex), \(same.pageIndex), labels \(shownLabel(next) ?? "missing"), \(shownLabel(same) ?? "missing"), window visible \(reopenedWindow.occlusionState.contains(.visible))"
        }) {
            next.pageIndex == 1 && same.pageIndex == 4
                && shownLabel(next) == "Shown 2 of \(total)" && shownLabel(same) == "Shown 2 of \(total)"
        }
        action("close primary before layout settles", reopenedWindow) {
            go(next, to: 7)
            reopenedWindow.close()
        }
        try? await Task.sleep(for: .milliseconds(350))
        guard restoredPositions.pdfPageCoverage(for: fixture.primary, revision: revised)?.pages == IndexSet([1, 4]) else {
            fail("closed primary viewport advanced coverage")
        }
        await Task.detached {
            restoredPositions.flush()
            try? FileManager.default.removeItem(at: fixture.folder)
        }.value
        print("PDF coverage: \(sampleCount) samples, \(commitCount) confirmations, max main CPU \(Double(longestSample) / 1e6) ms sample, \(Double(longestCommit) / 1e6) ms confirm")
        print("PDF page visibility passed · PDFKit spread, continuous, settle, preview, overview, hide, comparison, restore, replacement, close")
        exit(0)
    }

    private static func configure(_ reader: PDFReaderView, mode: PDFDisplayMode, page: Int) {
        reader.canvas.displayMode = mode
        go(reader, to: page)
        reader.fitPage()
    }

    private static func go(_ reader: PDFReaderView, to index: Int) {
        guard let page = reader.canvas.document?.page(at: index) else { fail("page \(index)") }
        reader.canvas.go(to: page)
    }

    private static func shownLabel(_ reader: PDFReaderView) -> String? {
        reader.subviews.compactMap { $0 as? NSStackView }.lazy
            .flatMap(\.arrangedSubviews).compactMap { $0 as? NSTextField }
            .first { $0.identifier?.rawValue == "PDFPageCoverage" }?.stringValue
    }

    private static func action(_ label: String, _ window: NSWindow, _ body: () -> Void) {
        let before = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        body()
        window.displayIfNeeded()
        let duration = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - before) / 1_000_000
        print("\(label): \(String(format: "%.2f", duration)) ms main CPU")
    }

    private static func check(_ label: String, diagnostic: (() -> String)? = nil, _ reached: () -> Bool) async {
        let start = ContinuousClock.now
        while !reached() {
            guard ContinuousClock.now - start < .seconds(5) else {
                fail(diagnostic.map { "\(label): \($0())" } ?? label)
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        print("\(label): \(ContinuousClock.now - start)")
    }

    private nonisolated static func stage(_ original: URL, replacement: URL) throws -> Fixture {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent("loupe-pdf-visibility-\(UUID().uuidString)")
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        let primary = folder.appendingPathComponent("primary.pdf")
        let secondary = folder.appendingPathComponent("secondary.pdf")
        try manager.copyItem(at: original, to: primary)
        try manager.copyItem(at: replacement, to: secondary)
        guard let first = PDFPageCoverage.Revision(primary), let second = PDFPageCoverage.Revision(secondary) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        return Fixture(folder: folder, primary: primary, secondary: secondary, firstRevision: first, secondRevision: second)
    }

    private nonisolated static func replace(_ fixture: Fixture) throws -> PDFPageCoverage.Revision {
        let manager = FileManager.default
        let first = try manager.attributesOfItem(atPath: fixture.primary.path)
        let second = try manager.attributesOfItem(atPath: fixture.secondary.path)
        guard first[.size] as? NSNumber == second[.size] as? NSNumber, let date = first[.modificationDate] as? Date else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let candidate = fixture.folder.appendingPathComponent("replacement.pdf")
        try manager.copyItem(at: fixture.secondary, to: candidate)
        try manager.setAttributes([.modificationDate: date], ofItemAtPath: candidate.path)
        _ = try manager.replaceItemAt(fixture.primary, withItemAt: candidate, options: .usingNewMetadataOnly)
        guard let revised = PDFPageCoverage.Revision(fixture.primary) else { throw CocoaError(.fileReadNoSuchFile) }
        return revised
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("PDF page visibility failed: \(message)\n".utf8))
        exit(1)
    }
}
#endif
