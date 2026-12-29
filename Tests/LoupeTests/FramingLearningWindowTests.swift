import AppKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import LoupeCore
@testable import Loupe

@Suite(.serialized) @MainActor struct FramingLearningWindowTests {
    func coordinator(store: FramingReferenceStore = .init(directory:
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
        apply: @escaping (FramingProfile, FramingPolicy?) -> Void = { _, _ in }) -> FramingLearningCoordinator {
        let profile = FramingProfile(name: "test", chain: [.face])
        return FramingLearningCoordinator(library: .init(store: store), profile: profile,
            intent: .detail, currentProfile: { profile }, currentPolicy: { nil }, applyTab: apply)
    }
    @Test func nativeWindowHasDirectTrainingControls() {
        let learning = FramingLearningWindow(coordinator: coordinator())
        defer { learning.close() }
        let ids = Set(descendants(learning.window!.contentView!).compactMap { $0.identifier?.rawValue })
        #expect(ids.isSuperset(of: ["learning.save", "learning.save-next", "learning.fit", "learning.cancel",
            "learning.remove", "learning.apply", "learning.undo", "learning.references"]))
    }
    @Test func comparisonAssignmentIsBalancedAndStable() {
        let id = UUID()
        #expect(FramingLearningWindow.candidateFirst(index: 0, run: id) != FramingLearningWindow.candidateFirst(index: 1, run: id))
        #expect(FramingLearningWindow.candidateFirst(index: 0, run: id) == FramingLearningWindow.candidateFirst(index: 0, run: id))
    }
    @Test func submittingAnUnchangedSeriesDoesNotUnreserveLegacyMembers() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FramingReferenceStore(directory: directory)
        let model = coordinator(store: store)
        let view = ViewTransform(imageSize: .init(width: 1600, height: 1200), viewSize: .init(width: 800, height: 600))
        func reference(_ name: String) throws -> FramingReference {
            try .init(source: URL(fileURLWithPath: "/legacy/\(name).jpg"), profile: model.profile, behavior: .auto,
                      input: view, target: view, boxes: .init(faces: [], people: [], objects: [], saliency: []))
        }
        var reserved = try reference("reserved"); reserved.validation = true
        var legacy = FramingDataset(); legacy.references = [try reference("training"), reserved]
        let saved = try await store.restore(legacy, expectedRevision: 0)
        let learning = FramingLearningWindow(coordinator: model)
        defer { learning.close() }
        model.load(); await model.waitForCurrentOperation()
        let table = try #require(descendants(learning.window!.contentView!).first {
            $0.identifier?.rawValue == "learning.references"
        } as? NSTableView)
        let column = try #require(table.tableColumns.first { $0.identifier.rawValue == "series" })
        let field = try #require(learning.tableView(table, viewFor: column, row: 0) as? NSTextField)
        let action = try #require(field.action)
        #expect(NSApplication.shared.sendAction(action, to: field.target, from: field))
        await model.waitForCurrentOperation()
        #expect(try await store.snapshot() == saved)
    }
    @Test func closingCancelsAndCallsOwner() {
        let model = coordinator(), learning = FramingLearningWindow(coordinator: coordinator())
        var closed = false
        learning.didClose = { closed = true }
        learning.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        #expect(closed && !model.running)
    }
    @Test func cropPreviewsClipTheirDrawingToTheirOwnBounds() {
        let learning = FramingLearningWindow(coordinator: coordinator())
        defer { learning.close() }
        let previews = descendants(learning.window!.contentView!).filter { $0.identifier?.rawValue.hasPrefix("learning.preview") == true }
        #expect(previews.count == 3)
        let clipped = previews.allSatisfy { $0.clipsToBounds }
        #expect(clipped)
    }
    @Test func worstChangeOpensAReservedCropWithPairedLossesAndKeepsApplicationExplicit() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FramingReferenceStore(directory: directory)
        var applied = false
        let model = coordinator(store: store, apply: { _, _ in applied = true })
        let source = directory.appendingPathComponent("reserved.png")
        try writePreview(to: source)
        var regression = try sample(source: source, profile: model.profile)
        regression.id = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1))
        regression.group = "reserved"; regression.validation = true
        regression.target = try FramingGeometry(FramingReplay.transform(reference: regression, profile: model.profile))
        var otherRegression = regression
        otherRegression.id = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2))
        otherRegression.source = directory.appendingPathComponent("other-reserved.png")
        try writePreview(to: otherRegression.source)
        var training = regression
        let proposals = FramingCandidates.generate(reference: training, profile: model.profile, limit: 96)
        training.target = try FramingGeometry(#require(proposals.max(by: { $0.scale < $1.scale })))
        training.validation = false
        for i in 0..<3 {
            training.id = UUID()
            training.source = directory.appendingPathComponent("train-\(i).png")
            training.group = "training-\(i)"
            _ = try await store.upsert(training)
        }
        _ = try await store.upsert(regression)
        let saved = try await store.upsert(otherRegression)
        let learning = FramingLearningWindow(coordinator: model)
        defer { learning.close() }
        model.fit(); await model.waitForCurrentOperation()
        let status: NSTextField = try control("status", in: learning)
        #expect(status.stringValue.contains("validation loss 0.000 → "))
        #expect(status.stringValue.contains("across 1 reserved series"))
        let button: NSButton = try control("worst-changes", in: learning)
        #expect(button.isEnabled)
        #expect(NSApplication.shared.sendAction(try #require(button.action), to: button.target, from: button))
        let table: NSTableView = try control("references", in: learning)
        try #require(model.references.indices.contains(table.selectedRow))
        #expect(model.references[table.selectedRow].id == regression.id)
        let details: NSTextView = try control("details", in: learning)
        #expect(details.string.contains("Loss · baseline 0.000 · fit "))
        #expect(details.string.contains("best proposal"))
        let label: NSTextField = try control("crop-title.1", in: learning)
        #expect(label.stringValue == "Baseline")
        let vote = try #require(descendants(learning.window!.contentView!).compactMap { $0 as? NSButton }
            .first { $0.title == "First is better" })
        let firstRow = table.selectedRow
        #expect(NSApplication.shared.sendAction(try #require(button.action), to: button.target, from: button))
        try #require(model.references.indices.contains(table.selectedRow))
        #expect(model.references[table.selectedRow].id == otherRegression.id)
        #expect(label.stringValue == "Baseline")
        table.selectRowIndexes(IndexSet(integer: firstRow), byExtendingSelection: false)
        #expect(label.stringValue == "First")
        for _ in 0..<100 {
            if learning.previewReady { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(learning.previewReady)
        #expect(vote.isEnabled)
        #expect(NSApplication.shared.sendAction(try #require(button.action), to: button.target, from: button))
        #expect(table.selectedRow == firstRow)
        #expect(label.stringValue == "Baseline")
        #expect(!vote.isEnabled)
        let comparison: NSButton = try control("compare-next", in: learning)
        #expect(NSApplication.shared.sendAction(try #require(comparison.action), to: comparison.target, from: comparison))
        #expect(label.stringValue == "First")
        #expect(!applied && model.canApply)
        #expect(try await store.snapshot() == saved)
    }
    @Test func unreservedDatasetStaysExploratoryWithoutAWorstChangesAction() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FramingReferenceStore(directory: directory)
        let model = coordinator(store: store)
        _ = try await store.upsert(sample(source: directory.appendingPathComponent("source.png"), profile: model.profile))
        let learning = FramingLearningWindow(coordinator: model)
        defer { learning.close() }
        model.fit(); await model.waitForCurrentOperation()
        let status: NSTextField = try control("status", in: learning)
        #expect(status.stringValue.contains("Exploratory fit"))
        #expect(!status.stringValue.contains("validation loss"))
        let button: NSButton = try control("worst-changes", in: learning)
        #expect(!button.isEnabled)
    }
    private func sample(source: URL, profile: FramingProfile) throws -> FramingReference {
        let view = ViewTransform(imageSize: .init(width: 1600, height: 1200), viewSize: .init(width: 800, height: 600), mode: .actual(1))
        let boxes = SubjectBoxes(faces: [.init(x: 0.3, y: 0.2, width: 0.2, height: 0.2)], people: [], objects: [], saliency: [])
        return try .init(source: source, profile: profile, behavior: .auto, input: view, target: view, boxes: boxes)
    }
    private func writePreview(to url: URL) throws {
        let context = try #require(CGContext(data: nil, width: 16, height: 12, bitsPerComponent: 8, bytesPerRow: 64,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
    }
    private func control<View: NSView>(_ id: String, in learning: FramingLearningWindow) throws -> View {
        try #require(descendants(learning.window!.contentView!).first { $0.identifier?.rawValue == "learning." + id } as? View)
    }
    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
}
