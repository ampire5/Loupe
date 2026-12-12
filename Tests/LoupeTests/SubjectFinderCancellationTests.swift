import CoreGraphics
import Foundation
import LoupeCore
import LoupeRender
import Testing
@testable import Loupe

private actor CatalogGate {
    var calls = 0
    private var waiting: CheckedContinuation<Void, Never>?
    func read() async {
        calls += 1
        if calls == 1 { await withCheckedContinuation { waiting = $0 } }
    }
    func release() { waiting?.resume(); waiting = nil }
}

@MainActor struct SubjectFinderCancellationTests {
    private func image(side: Int = 16) async throws -> TiledImage {
        let row = DecodedImage.bytesPerRow(width: side)
        let buffer = try PageAlignedBuffer(minimumLength: row * side)
        memset(buffer.bytes, 255, buffer.length)
        return try await TiledImage.make(from: DecodedImage(pixelSize: .init(width: side, height: side),
            bytesPerRow: row, buffer: buffer, colorSpace: CGColorSpaceCreateDeviceRGB()))
    }

    @Test func disablingAnalysisDiscardsRunningResultAndReenableDoesNotJoinIt() async throws {
        let image = try await image()
        let url = URL(fileURLWithPath: "/subjects-\(UUID().uuidString).jpg")
        let setup = DetectorSetup()
        var boxes = SubjectBoxes(faces: [], people: [], objects: [], saliency: [], searched: SubjectKind.vision)
        boxes.analysisID = setup.analysisID
        boxes.applied = false
        boxes.proxySide = 1536
        let cached = boxes
        let gate = CatalogGate()
        let finder = SubjectFinder(stored: { _ in await gate.read(); return cached }, keep: { _, _ in
            Issue.record("Catalog result should not be written again")
        })
        var cancelledDelivered = false, freshDelivered = false
        finder.request(url, image: image, orientation: .up, applied: false, setup: setup, ahead: false) { _ in
            cancelledDelivered = true
        }
        for _ in 0..<200 {
            if await gate.calls == 1 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await gate.calls == 1)
        finder.keepOnly([]) // Manual: abandon both pending work and the running request.
        finder.request(url, image: image, orientation: .up, applied: false, setup: setup, ahead: false) { _ in
            freshDelivered = true
        }
        await gate.release()
        for _ in 0..<200 {
            if freshDelivered { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(freshDelivered)
        #expect(!cancelledDelivered)
        #expect(await gate.calls == 2, "Reenabled analysis must not join the cancelled request")
    }

    @Test func samePathReplacementKeepsLandmarksOwnedByTheDecodedImage() async throws {
        let original = try await image(), replacement = try await image(side: 128)
        let url = URL(fileURLWithPath: "/subjects-\(UUID().uuidString).jpg")
        let setup = DetectorSetup()
        let oldFace = CGRect(x: 0.1, y: 0.1, width: 0.1, height: 0.1)
        var old = SubjectBoxes(faces: [oldFace], people: [], objects: [], saliency: [], searched: SubjectKind.vision)
        old.analysisID = setup.analysisID
        old.applied = false
        old.proxySide = 1536
        let oldBoxes = old
        let gate = CatalogGate()
        let finder = SubjectFinder(stored: { _ in
            await gate.read()
            return oldBoxes
        }, keep: { _, _ in Issue.record("Exact pan boxes must stay with their decoded image") })
        var shown: SubjectBoxes?
        var delivered = false
        finder.request(url, image: original, orientation: .up, applied: false, setup: setup, ahead: false) { _ in }
        for _ in 0..<200 {
            if await gate.calls == 1 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await gate.calls == 1)
        finder.request(url, image: replacement, orientation: .up, applied: false, setup: setup, ahead: false,
                       exactImage: true) { shown = $0; delivered = true }
        #expect(SubjectFinder.boxes(for: url, matching: replacement, applied: false, setup: setup) == nil)
        await gate.release()
        for _ in 0..<200 {
            if delivered { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(delivered)
        #expect(await gate.calls == 1, "A verified request must bypass the stale path-only catalog")
        let exact = try #require(shown)
        #expect(exact.faces != [oldFace])
        #expect(SubjectFinder.boxes(for: url, matching: replacement, applied: false, setup: setup) == exact)
        #expect(SubjectFinder.boxes(for: url, matching: original, applied: false, setup: setup) == nil)
    }
}
