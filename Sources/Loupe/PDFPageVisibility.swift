import AppKit
import LoupeCore
import PDFKit

/// One pane's settled PDFKit viewport. Geometry is sampled twice across a quiet interval because PDFKit
/// can announce a new page before the old layers and scroll geometry have been replaced.
@MainActor final class PDFPageVisibility {
    private struct Snapshot: Equatable {
        let document: ObjectIdentifier
        let owner: PDFPageCoverage.Owner
        let revision: PDFPageCoverage.Revision
        let generation: UInt64
        let pages: IndexSet
    }

    private struct Attachment {
        let document: ObjectIdentifier
        let owner: PDFPageCoverage.Owner
        let revision: PDFPageCoverage.Revision
        let count: Int
        let positions: FolderPositions
        let viewport: () -> CGRect?
        let onCoverage: (PDFPageCoverage?) -> Void
    }

    private weak var canvas: PDFView?
    private var attachment: Attachment?
    private var presented = true
    private var generation: UInt64 = 0
    private var pending: Task<Void, Never>?
    private var saved: PDFPageCoverage?
    private static let panes = NSHashTable<PDFPageVisibility>.weakObjects()
    // Allow the reader’s 160 ms page-turn animation to finish before accepting the next viewport.
    private static let settleTime: Duration = .milliseconds(180)
    #if DEBUG
    static var benchSampleCPU: ((UInt64) -> Void)?
    static var benchCommitCPU: ((UInt64) -> Void)?
    #endif

    func attach(to canvas: PDFView, url: URL, revision: PDFPageCoverage.Revision, positions: FolderPositions,
                viewport: @escaping () -> CGRect?, onCoverage: @escaping (PDFPageCoverage?) -> Void) {
        detach()
        guard let document = canvas.document, !document.isLocked, document.pageCount > 0 else { return }
        let count = document.pageCount
        let registration = positions.beginPDFPageCoverage(for: url, revision: revision, count: count)
        attachment = Attachment(document: ObjectIdentifier(document), owner: registration.owner, revision: revision,
                                count: count, positions: positions, viewport: viewport, onCoverage: onCoverage)
        self.canvas = canvas
        saved = registration.saved
        Self.panes.add(self)
        onCoverage(saved)
        // Opening a replacement retires other panes tracking the prior revision of that path.
        refreshPeers(in: positions)
        layoutChanged()
    }

    func detach() {
        cancelSample()
        if let attachment { attachment.positions.endPDFPageCoverage(attachment.owner) }
        Self.panes.remove(self)
        attachment = nil
        canvas = nil
        saved = nil
    }

    func setPresented(_ presented: Bool) {
        guard self.presented != presented else { return }
        self.presented = presented
        if presented { layoutChanged() } else { cancelSample() }
    }

    func layoutChanged() {
        guard presented, attachment != nil else { return }
        generation &+= 1
        guard pending == nil else { return }
        pending = Task { [weak self] in
            guard let initialGeneration = self?.generation else { return }
            var generation = initialGeneration
            var candidate = self?.sample()
            var retryLayout = true
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.settleTime)
                guard !Task.isCancelled, let currentGeneration = self?.generation else { return }
                let settled = self?.sample()
                if currentGeneration != generation {
                    generation = currentGeneration
                    candidate = settled
                    retryLayout = true
                    continue
                }
                if settled == candidate {
                    self?.finish(settled)
                    return
                }
                guard retryLayout, settled != nil else {
                    self?.finish(nil)
                    return
                }
                // AppKit sometimes resolves a pending layout without a second viewport notification.
                retryLayout = false
                candidate = settled
            }
        }
    }

    private func cancelSample() {
        generation &+= 1
        pending?.cancel()
        pending = nil
    }

    private func sample() -> Snapshot? {
        #if DEBUG
        let measure = Self.benchSampleCPU
        let started = measure == nil ? 0 : clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        defer { if let measure { measure(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - started) } }
        #endif
        guard presented, let attachment, let canvas, let document = canvas.document,
              ObjectIdentifier(document) == attachment.document, document.pageCount == attachment.count,
              canvas.currentPage != nil, let clip = canvas.documentView?.enclosingScrollView?.contentView,
              let window = canvas.window, window.isVisible, !window.isMiniaturized,
              window.occlusionState.contains(.visible), !canvas.isHiddenOrHasHiddenAncestor,
              let viewport = attachment.viewport() else { return nil }
        if let tabs = window.tabGroup, tabs.windows.count > 1, tabs.selectedWindow !== window { return nil }
        let clipped = canvas.convert(clip.bounds, from: clip)
        let bounds = canvas.visibleRect.intersection(viewport).intersection(clipped)
        guard !bounds.isEmpty else { return nil }
        let visibleOnScreens = NSScreen.screens.compactMap { screen -> CGRect? in
            let rect = canvas.convert(window.convertFromScreen(screen.frame), from: nil).intersection(bounds)
            return rect.isEmpty ? nil : rect
        }
        guard !visibleOnScreens.isEmpty else { return nil }
        let pixel = 1 / max(1, window.backingScaleFactor)
        var pages = IndexSet()
        for page in canvas.visiblePages {
            let index = document.index(for: page)
            guard (0..<attachment.count).contains(index) else { continue }
            let rect = canvas.convert(page.bounds(for: canvas.displayBox), from: page)
            if visibleOnScreens.contains(where: {
                let overlap = rect.intersection($0)
                return overlap.width >= pixel && overlap.height >= pixel
            }) {
                pages.insert(index)
            }
        }
        guard !pages.isEmpty else { return nil }
        return Snapshot(document: attachment.document, owner: attachment.owner, revision: attachment.revision,
                        generation: generation, pages: pages)
    }

    private func finish(_ snapshot: Snapshot?) {
        #if DEBUG
        let measure = Self.benchCommitCPU
        let started = measure == nil ? 0 : clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        defer { if let measure { measure(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - started) } }
        #endif
        pending = nil
        guard let snapshot, let attachment, generation == snapshot.generation,
              snapshot.document == attachment.document, snapshot.owner == attachment.owner,
              snapshot.revision == attachment.revision,
              let coverage = attachment.positions.recordPDFPages(snapshot.pages, for: snapshot.owner),
              saved != coverage else { return }
        saved = coverage
        attachment.onCoverage(coverage)
        refreshPeers(in: attachment.positions)
    }

    private func refreshPeers(in positions: FolderPositions) {
        for pane in Self.panes.allObjects where pane !== self {
            guard let attachment = pane.attachment, attachment.positions === positions else { continue }
            let coverage = positions.pdfPageCoverage(for: attachment.owner)
            guard coverage != pane.saved else { continue }
            pane.saved = coverage
            attachment.onCoverage(coverage)
        }
    }
}
