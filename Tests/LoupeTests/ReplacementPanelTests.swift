import AppKit
import LoupeCore
import Testing
@testable import Loupe

@MainActor @Suite(.serialized) struct ReplacementPanelTests {
    @Test func stoppedRetriesRetainOnlyOutstandingFailures() throws {
        _ = NSApplication.shared
        let parent = NSWindow()
        let folder = URL(fileURLWithPath: "/tmp", isDirectory: true)
        let panel = ReplacementPanel(folder: folder, beside: parent)
        defer { panel.window.close() }
        let files = ["one.jpg", "two.jpg", "three.jpg", "four.jpg"].map {
            SavedUpscale(source: folder.appendingPathComponent($0), stamp: .init(modified: .distantPast, size: 1))
        }
        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap { descendants($0) }
        }
        let content = try #require(panel.window.contentView)
        func click(_ title: String) throws {
            let button = try #require(descendants(content).compactMap { $0 as? NSButton }.first { $0.title == title })
            button.performClick(nil)
        }
        var retries: [SavedUpscale] = []
        var remaining: [SavedUpscale] = []
        panel.onRetry = { retries = $0 }
        panel.onContinue = { remaining = $0 }
        panel.pending = files[...]
        panel.begin(verb: "Replacing", total: files.count)
        for file in files.prefix(2) {
            panel.recordReplacement(.failure(CocoaError(.fileReadCorruptFile)), for: file, retry: false)
        }
        try click("Stop After Current File")
        #expect(panel.stopRequested)
        panel.finish()
        try click("Show Errors")
        let errors = try #require(descendants(content).compactMap { $0 as? NSTextView }.first)
        #expect(errors.string.contains("one.jpg") && errors.string.contains("two.jpg"))
        try click("Retry Failed")
        #expect(Set(retries) == Set(files.prefix(2)))
        try click("Continue Remaining")
        #expect(remaining == Array(files.suffix(2)))
        panel.begin(verb: "Replacing", total: retries.count)
        #expect(!panel.stopRequested)
        panel.recordReplacement(.failure(CocoaError(.fileReadCorruptFile)), for: files[0], retry: true)
        try click("Stop After Current File")
        panel.finish()
        try click("Retry Failed")
        #expect(Set(retries) == Set(files.prefix(2)))
        try click("Continue Remaining")
        #expect(remaining == Array(files.suffix(2)))
        #expect(descendants(content).compactMap { $0 as? NSTextField }.contains {
            $0.stringValue == "Replaced 0 originals · 2 failed · 2 remaining"
        })
    }
}
