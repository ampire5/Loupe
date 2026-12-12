import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import Loupe

@MainActor struct PDFLinkPreviewTests {
    @Test func holdConsumesRelease() {
        #expect(!PDFLinkPreview.shouldFollow(sameLink: true, dragged: false, held: true))
        #expect(PDFLinkPreview.shouldFollow(sameLink: true, dragged: false, held: false))
    }

    @Test func dragOrReleaseOverAnotherLinkDoesNotFollow() {
        #expect(!PDFLinkPreview.shouldFollow(sameLink: true, dragged: true, held: false))
        #expect(!PDFLinkPreview.shouldFollow(sameLink: false, dragged: false, held: false))
    }

    @Test func staleDelayCannotClearReplacementOrConsumeItsShortClick() {
        var delay = PDFLinkPreviewDelay()
        let old = UUID()
        let fresh = UUID()
        let oldTask = Task { @MainActor in }
        delay.replace(id: old, task: oldTask)
        delay.replace(id: fresh, task: Task {})
        #expect(oldTask.isCancelled)

        let held = delay.claim(old)
        #expect(PDFLinkPreview.shouldFollow(sameLink: true, dragged: false, held: held))
        #expect(delay.isPending)
        let replacementClaimed = delay.claim(fresh)
        #expect(replacementClaimed)
        #expect(!delay.isPending)
    }

    @Test func cancelledContinuationCannotClaimEvenItsMatchingDelay() async {
        await Task { @MainActor in
            var delay = PDFLinkPreviewDelay()
            let id = UUID()
            delay.replace(id: id, task: Task {})
            // Model a timer that already resumed before its task was cancelled.
            withUnsafeCurrentTask { task -> Void in task?.cancel() }
            let claimed = delay.claim(id)
            #expect(!claimed)
            #expect(delay.isPending)
            delay.cancel()
        }.value
    }

    @Test func resolvesDestinationAndAddressWhilePreservingUnsupportedClickActions() throws {
        let page = PDFPage()
        let point = CGPoint(x: 24, y: 48)
        let link = PDFAnnotation(bounds: CGRect(x: 0, y: 0, width: 40, height: 20), forType: .link, withProperties: nil)
        link.action = PDFActionGoTo(destination: PDFDestination(page: page, at: point))
        guard case .destination(let resolved) = PDFLinkTarget(link) else { Issue.record("Missing destination"); return }
        #expect(resolved.page === page)
        #expect(resolved.point == point)

        let address = try #require(URL(string: "https://example.invalid/footnote"))
        link.action = PDFActionURL(url: address)
        guard case .address(let resolvedAddress, _) = PDFLinkTarget(link) else { Issue.record("Missing address"); return }
        #expect(resolvedAddress == address)
        link.action = PDFActionRemoteGoTo(pageIndex: 2, at: point, fileURL: address)
        guard case .address(let remoteAddress, let original) = PDFLinkTarget(link) else {
            Issue.record("Missing remote destination address")
            return
        }
        #expect(remoteAddress == address)
        #expect(original is PDFActionRemoteGoTo)

        link.action = PDFActionNamed(name: .nextPage)
        let named = try #require(PDFLinkTarget(link))
        #expect(!named.canPreview)
    }

    @Test func cropUsesRotatedCoordinatesAndKeepsTheDestinationInside() {
        let box = CGRect(x: 40, y: 20, width: 612, height: 792)
        let toDisplay = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: -20, ty: 652)
        let point = CGPoint(x: 450, y: 120)
        let crop = PDFLinkPreviewRegion.crop(box: box, to: CGSize(width: 792, height: 612), transform: toDisplay, point: point)
        #expect(crop == CGRect(x: 0, y: 130, width: 320, height: 144))
        #expect(crop.contains(point.applying(toDisplay)))
    }

    @Test func unspecifiedCoordinatesShowTheTopAndSmallPagesStayInBounds() {
        let unspecified = CGPoint(x: kPDFDestinationUnspecifiedValue, y: kPDFDestinationUnspecifiedValue)
        let box = CGRect(x: 0, y: 0, width: 200, height: 400)
        #expect(PDFLinkPreviewRegion.crop(box: box, to: box.size, transform: .identity, point: unspecified)
            == CGRect(x: 0, y: 256, width: 200, height: 144))
    }
}
