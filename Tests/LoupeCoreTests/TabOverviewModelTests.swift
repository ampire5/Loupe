import CoreGraphics
import Foundation
import Testing
@testable import LoupeCore

struct TabOverviewModelTests {
    @Test func filterKeepsNativeOrder() {
        #expect(TabOverviewModel.filtered(ids: [4, 2, 7], names: [4: "Sea", 2: "PDF", 7: "seaside"],
                                          query: "sea") == [4, 7])
    }

    @Test func duplicateNamesKeepIdentityAndFolderCanDisambiguate() {
        let names = [8: "Cover.jpg\n/Albums/July in Ålesund", 4: "Cover.jpg\n/Albums/June"]
        #expect(TabOverviewModel.filtered(ids: [8, 4], names: names, query: "cover") == [8, 4])
        #expect(TabOverviewModel.filtered(ids: [8, 4], names: names, query: "  ALESUND\tcover ") == [8])
        #expect(TabOverviewModel.filtered(ids: [8, 4], names: names, query: "cover\nAugust").isEmpty)
    }

    @Test func emptySearchKeepsEveryNativeTab() {
        #expect(TabOverviewModel.filtered(ids: [8, 4, 1], names: [4: "Home"], query: "\t ") == [8, 4, 1])
        #expect(TabOverviewModel.filtered(ids: [], names: [:], query: "Cover").isEmpty)
    }

    @Test func focusSurvivesReorderAndIsRecoveredAfterClose() {
        #expect(TabOverviewModel.focus(in: [2, 8, 4], keeping: nil, current: 8) == 8)
        #expect(TabOverviewModel.focus(in: [4, 8, 2], keeping: 2, current: 8) == 2)
        #expect(TabOverviewModel.focus(in: [4, 8], keeping: 2, current: 8) == 8)
        #expect(TabOverviewModel.focus(in: [4], keeping: 2, current: 8) == 4)
        #expect(TabOverviewModel.focus(in: [], keeping: 2, current: 8) == nil)
    }

    @Test func arrowNavigationUsesGridColumnsAndHandlesShortRows() {
        let ids = [8, 4, 1, 7, 9]
        #expect(TabOverviewModel.move(.right, from: 8, in: ids, columns: 3) == 4)
        #expect(TabOverviewModel.move(.left, from: 8, in: ids, columns: 3) == 8)
        #expect(TabOverviewModel.move(.up, from: 9, in: ids, columns: 3) == 4)
        #expect(TabOverviewModel.move(.up, from: 4, in: ids, columns: 3) == 4)
        #expect(TabOverviewModel.move(.down, from: 1, in: ids, columns: 3) == 9)
        #expect(TabOverviewModel.move(.down, from: 7, in: ids, columns: 3) == 7)
        #expect(TabOverviewModel.move(.down, from: 8, in: ids, columns: 1) == 4)
        #expect(TabOverviewModel.move(.right, from: nil, in: [], columns: 3) == nil)
    }

    @Test func overviewReadsOnlyAlreadyPreparedThumbnails() async throws {
        let url = URL(fileURLWithPath: "/Volumes/Fixtures/album/cover.jpg", isDirectory: false)
        let reader = ThumbReader()
        let locations = Locked(0)
        let store = ThumbnailStore(directory: nil, reader: reader, thumbSize: 64, limitBytes: 0, locate: { _ in
            locations.update { $0 += 1 }
            return nil
        })
        let accessClock = await store.accessClock
        #expect(await store.tabOverviewThumbnail(url, maxPixel: 16, applyingOrientation: true) == nil)
        #expect(await store.accessClock == accessClock)
        let jpeg = TestJPEGs.gradient(width: 48, height: 24)
        let info = try DecoderRegistry.decoder(for: jpeg).probe(jpeg)
        let stamp = reader.stamp(of: url)
        await store.setMade(url, .init(jpeg: jpeg, info: info, stamp: stamp))
        // A retained picture without a live listing stamp cannot establish a file's current revision.
        #expect(await store.tabOverviewThumbnail(url, maxPixel: 16, applyingOrientation: true) == nil)
        let request = ThumbnailRequest(files: [url], current: 0, visible: [0], isKey: true)
        await store.setRequest(window: 1, request, stamps: [url: stamp])
        let preparedClock = await store.accessClock
        let preview = try #require(await store.tabOverviewThumbnail(url, maxPixel: 16, applyingOrientation: true))
        #expect(preview.image.width == 16 && preview.image.height == 8)
        let epoch = TabOverviewThumbnailEpoch()
        let verified = await store.currentTabOverviewThumbnails([url: preview], epoch: epoch)
        #expect(verified.images[url] === preview.image)
        #expect(verified.publication.commitIfCurrent {})
        let replacement = FileStamp(modified: stamp.modified + 1, size: stamp.size)
        #expect(await store.tabOverviewThumbnail(url, maxPixel: 16, applyingOrientation: true,
                                                 expectedStamp: replacement) == nil)
        #expect(locations.get == 0)
        #expect(reader.reads.isEmpty)
        #expect(await store.missed.isEmpty)
        #expect(await store.accessClock == preparedClock)
        await store.setViewerActivity(.current)
        #expect(await store.tabOverviewThumbnail(url, maxPixel: 16, applyingOrientation: true) == nil)
        // Change the source after the actor confirmed the batch and before the view receives a refresh event.
        epoch.invalidate()
        await store.setRequest(window: 1, request, stamps: [url: replacement])
        await store.setMade(url, .init(jpeg: jpeg, info: info, stamp: replacement))
        await store.setViewerActivity(.idle)
        var publishedOldImage = false
        #expect(!verified.publication.commitIfCurrent { publishedOldImage = true })
        #expect(!publishedOldImage)
        #expect(await store.currentTabOverviewThumbnails([url: preview], epoch: epoch).images.isEmpty)
        #expect(await store.tabOverviewThumbnail(url, maxPixel: 16, applyingOrientation: true,
                                                 expectedStamp: stamp) == nil)
        #expect(await store.tabOverviewThumbnail(url, maxPixel: 16, applyingOrientation: true,
                                                 expectedStamp: replacement) != nil)
        #expect(reader.reads.isEmpty)
    }

    @Test func deferredPDFUsesTheCoverOnlyForTheFirstPage() async {
        // Opening without a session view may restore a later page from the per-file record.
        #expect(!(await TabOverviewModel.pendingPDFStartsAtFirstPage(nil)))
        #expect(await TabOverviewModel.pendingPDFStartsAtFirstPage("pdf:0"))
        #expect(await TabOverviewModel.pendingPDFStartsAtFirstPage("pdf:{\"page\":0,\"scale\":1.25}"))
        #expect(!(await TabOverviewModel.pendingPDFStartsAtFirstPage("pdf:1")))
        #expect(!(await TabOverviewModel.pendingPDFStartsAtFirstPage("pdf:{\"page\":12}")))
        #expect(!(await TabOverviewModel.pendingPDFStartsAtFirstPage("pdf:{invalid")))
    }
}
