import AppKit
import LoupeCore
import PDFKit

/// Owns the PDF reader or photo comparison mounted by a viewer window.
@MainActor final class ActiveViewerContent {
    private enum Content {
        case pdf(PDFReaderView)
        case comparison(PhotoComparisonView, ViewerSession)
    }

    private var content: Content?
    private var windowVisible = false
    private var overviewVisible = false
    private var closing = false
    private var closedPDF: SessionSnapshot.Tab?
    private var closedComparison = false

    var pdfReader: PDFReaderView? {
        guard case let .pdf(reader) = content else { return nil }
        return reader
    }

    var comparisonView: PhotoComparisonView? {
        guard case let .comparison(view, _) = content else { return nil }
        return view
    }

    // The registry can take a session snapshot after the window delegate has closed the views.
    var isComparison: Bool { comparisonView != nil || closedComparison }
    var pdfTab: SessionSnapshot.Tab? {
        if let pdfReader { return .file(path: pdfReader.url.path, view: pdfReader.savedView) }
        return closedPDF
    }

    func installPDF(_ url: URL, view: String?, restoring: Bool, positions: FolderPositions, recent: RecentStore?,
                    onTabAction: @escaping (KeyAction) -> Void, onViewChange: @escaping () -> Void,
                    onPreviewChange: @escaping () -> Void, mount: (PDFReaderView) -> Void) {
        guard !closing, content == nil else { return }
        let reader = makePDFReader(url, view: view, positions: positions)
        content = .pdf(reader)
        connectPDF(reader, root: reader, restoring: restoring, recent: recent,
                   onTabAction: onTabAction, onViewChange: onViewChange, onPreviewChange: onPreviewChange)
        reader.makeCompanion = { [weak self, weak reader] url in
            guard let self, let reader, pdfReader === reader, !closing else { return nil }
            let companion = makePDFReader(url, view: nil, positions: positions)
            connectPDF(companion, root: reader, restoring: false, recent: recent,
                       onTabAction: onTabAction, onViewChange: onViewChange, onPreviewChange: onPreviewChange)
            return companion
        }
        reader.setPageCoverageCovered(overviewVisible)
        if !windowVisible { suspendPDF(reader) }
        mount(reader)
    }

    func installComparison(_ files: [URL], session: ViewerSession, history: FileViewHistory?,
                           onClose: @escaping () -> Void, mount: (PhotoComparisonView) -> Void) {
        guard !closing, content == nil, files.count == 2, files[0] != files[1] else { return }
        let view = PhotoComparisonView(files: files, config: Settings.shared.config, visible: windowVisible,
                                       history: history)
        content = .comparison(view, session)
        view.setTabOverviewVisible(overviewVisible)
        view.onClose = { [weak self, weak view] in
            guard let self, let view, comparisonView === view, !closing else { return }
            onClose()
        }
        view.onRetry = { [weak self, weak view, weak session] url in
            guard let self, let view, let session, comparisonView === view, windowVisible, !closing else { return }
            session.retryComparisonPhoto(url) { [weak self, weak view] entry in
                guard let self, let view, comparisonView === view, windowVisible, !closing else { return }
                view.finishRetry(entry, for: url)
            }
        }
        mount(view)
        session.showComparison(files) { [weak self, weak view] entry, url in
            guard let self, let view, comparisonView === view, windowVisible, !closing else { return }
            view.receive(entry, for: url)
        }
    }

    func setWindowVisible(_ visible: Bool) {
        guard (!closing || !visible), visible != windowVisible else { return }
        windowVisible = visible
        switch content {
        case let .pdf(reader):
            if visible {
                reader.resumePreviews()
                reader.restoreLoadFocus()
                reportPDFPage(reader)
            } else {
                suspendPDF(reader)
            }
        case let .comparison(view, session):
            view.setVisible(visible)
            if visible { session.refreshComparisonEntries() }
        case nil:
            break
        }
    }

    func setOverviewVisible(_ visible: Bool) {
        guard visible != overviewVisible else { return }
        overviewVisible = visible
        if let pdfReader {
            pdfReader.setPageCoverageCovered(visible)
            if visible {
                pdfReader.cancelMotion()
                pdfReader.cancelSearch()
                pdfReader.comparison?.cancelSearch()
            } else if windowVisible, !closing {
                pdfReader.restoreLoadFocus()
                reportPDFPage(pdfReader)
            }
        }
        comparisonView?.setTabOverviewVisible(visible)
    }

    func windowBecameKey() {
        guard !closing else { return }
        pdfReader?.refreshPreviews()
        pdfReader?.restoreLoadFocus()
    }

    func windowResignedKey() {
        pdfReader?.cancelMotion()
        pdfReader?.cancelNightInspection()
        pdfReader?.dismissNavigationProgress()
    }

    func prepareToClose() {
        guard !closing else { return }
        closing = true
        setWindowVisible(false)
    }

    /// Finalizes the live mode and returns its view for the window to detach.
    func remove() -> NSView? {
        let previous = content
        // Saving the PDF's final reading position can synchronously call back into this owner.
        content = nil
        switch previous {
        case let .pdf(reader):
            reader.close()
            return reader
        case let .comparison(view, session):
            view.stopRendering()
            // Unregistering the closing session releases both images using the pair it last owned.
            if !closing { session.clearComparison() }
            return view
        case nil:
            return nil
        }
    }

    func close() -> NSView? {
        prepareToClose()
        closedComparison = closedComparison || comparisonView != nil
        let view = remove()
        if let reader = view as? PDFReaderView {
            closedPDF = .file(path: reader.url.path, view: reader.savedView)
        }
        return view
    }

    private func suspendPDF(_ reader: PDFReaderView) {
        reader.cancelMotion()
        reader.cancelSearch()
        reader.suspendPreviews()
    }

    private func reportPDFPage(_ reader: PDFReaderView) {
        if let document = reader.canvas.document { reader.onReadingPage?(reader.pageIndex, document.pageCount) }
        if let companion = reader.comparison, let document = companion.canvas.document {
            companion.onReadingPage?(companion.pageIndex, document.pageCount)
        }
    }

    private func makePDFReader(_ url: URL, view: String?, positions: FolderPositions) -> PDFReaderView {
        let store = positions.pdfBookmarks
        let bookmarks = PDFBookmarkPersistence { url in
            let route = store.open(url)
            return .init(load: { try await store.load(route) }, replace: { store.replace($0, on: route) },
                         isCurrent: { store.isCurrent(route) }, recordReading: { view in
                             store.whileCurrent(route) { positions.recordPDF(view, for: url) }
                         }, close: { store.close(route) })
        }
        return PDFReaderView(url: url, view: view ?? positions.pdfView(for: url), positions: positions,
                             bookmarkPersistence: bookmarks)
    }

    private func connectPDF(_ reader: PDFReaderView, root: PDFReaderView, restoring: Bool, recent: RecentStore?,
                            onTabAction: @escaping (KeyAction) -> Void, onViewChange: @escaping () -> Void,
                            onPreviewChange: @escaping () -> Void) {
        let isCurrent = { [weak self, weak root, weak reader] in
            guard let self, let root, let reader, !closing, pdfReader === root else { return false }
            return reader === root || reader === root.comparison
        }
        reader.onTabAction = { [weak self] action in
            guard let self, isCurrent(), windowVisible, !overviewVisible else { return }
            onTabAction(action)
        }
        reader.onTabOverviewPreviewChange = {
            if isCurrent() { onPreviewChange() }
        }
        reader.onViewChange = { _ in
            if isCurrent() { onViewChange() }
        }
        let url = reader.url
        var lastPage: Int?
        var opening = true
        reader.onReadingPage = { [weak self] page, count in
            guard let self, isCurrent(), lastPage != page else { return }
            // A restored tab enters Recent only when the reader moves to a different page.
            if restoring, lastPage == nil {
                lastPage = page
                return
            }
            guard windowVisible, !overviewVisible else {
                if lastPage != nil { lastPage = page }
                return
            }
            lastPage = page
            recent?.readPDF(url, page: page, count: count, opening: opening)
            opening = false
        }
    }
}
