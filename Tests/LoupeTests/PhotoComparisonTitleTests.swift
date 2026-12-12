import AppKit
import LoupeCore
import Testing
@testable import Loupe

@Suite(.serialized) @MainActor struct PhotoComparisonTitleTests {
    @Test func duplicateNamesKeepTheirOriginVisibleAtMinimumWidth() throws {
        _ = NSApplication.shared
        let name = String(repeating: "Пейзаж🗻", count: 15) + ".jpg"
        let files = [
            URL(fileURLWithPath: "/Photos/Originals/Trip/" + name, isDirectory: false),
            URL(fileURLWithPath: "/Photos/Exports/Trip/" + name, isDirectory: false),
        ]
        let view = PhotoComparisonView(files: files, config: Config(), visible: true)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 320, height: 240),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true
        window.contentView = view
        defer { window.close() }
        view.layoutSubtreeIfNeeded()
        view.focus()

        let left = try #require(window.firstResponder as? NSView)
        #expect(left.accessibilityLabel() == "Originals › Trip › \(name), active photo")
        let header = try #require(left.superview?.subviews.compactMap { $0 as? NSTextField }.first {
            $0.stringValue == "✓  Originals › Trip ›"
        })
        #expect(header.frame.width >= header.intrinsicContentSize.width)

        let switchSide = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .shift,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\t",
            charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
        left.keyDown(with: switchSide)
        let right = try #require(window.firstResponder as? NSView)
        #expect(right !== left)
        #expect(left.accessibilityLabel() == "Originals › Trip › " + name)
        #expect(right.accessibilityLabel() == "Exports › Trip › \(name), active photo")
    }

    @Test func archiveOriginAppearsWhenTheArchiveAndEntryNamesCollide() throws {
        _ = NSApplication.shared
        let originals = URL(fileURLWithPath: "/Photos/Originals/Trip.zip", isDirectory: false)
        let exports = URL(fileURLWithPath: "/Photos/Exports/Trip.zip", isDirectory: false)
        let left = try #require(ArchivePath.url(archive: originals, entry: "Day 1/Photo.jpg"))
        let duplicate = try #require(ArchivePath.url(archive: exports, entry: "Day 1/Photo.jpg"))
        let unique = try #require(ArchivePath.url(archive: exports, entry: "Day 2/Photo.jpg"))

        func labels(_ files: [URL]) -> [String] {
            let view = PhotoComparisonView(files: files, config: Config(), visible: true)
            return view.subviews.flatMap(\.subviews).filter { $0.accessibilityRole() == .image }
                .compactMap { $0.accessibilityLabel() }
        }

        #expect(labels([left, duplicate]) == ["Originals › Trip.zip › Day 1/Photo.jpg, active photo",
                                             "Exports › Trip.zip › Day 1/Photo.jpg"])
        #expect(labels([left, unique]) == ["Trip.zip › Day 1/Photo.jpg, active photo", "Trip.zip › Day 2/Photo.jpg"])
    }

    @Test func narrowOriginsKeepTheDifferentPartOfLongFolderNamesVisible() throws {
        _ = NSApplication.shared
        let prefix = String(repeating: "Общий", count: 15)
        let suffix = String(repeating: "Снимки", count: 15)
        let origins = [prefix + "🗻" + suffix, prefix + "🏝️" + suffix]
        let files = origins.map { URL(fileURLWithPath: "/Photos/\($0)/Album/Photo.jpg", isDirectory: false) }
        let view = PhotoComparisonView(files: files, config: Config(), visible: true)
        // The native controls require about 359 pt in this SDK. Leave them enough room to test the compressed panes.
        let frame = CGRect(x: 0, y: 0, width: 360, height: 240)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true
        let content = NSView(frame: frame)
        window.contentView = content
        view.frame = content.bounds
        view.autoresizingMask = [.width, .height]
        content.addSubview(view)
        defer { window.close() }
        view.layoutSubtreeIfNeeded()

        try #require(view.bounds.width == frame.width)
        let canvases = view.subviews.flatMap(\.subviews).filter { $0.accessibilityRole() == .image }
        try #require(canvases.count == 2)
        for (index, difference) in ["🗻", "🏝️"].enumerated() {
            let canvas = canvases[index]
            let label = try #require(canvas.superview?.subviews.compactMap { $0 as? NSTextField }.first {
                $0.stringValue.contains(difference)
            })
            let end = try #require(label.stringValue.range(of: difference)?.upperBound)
            let distinguishingText = String(label.stringValue[..<end]) + "…"
            let needed = (distinguishingText as NSString).size(withAttributes: [.font: try #require(label.font)]).width
            let available = min(label.frame.width, view.bounds.width / 2 - label.frame.minX)
            #expect(needed <= available)
            #expect(label.toolTip == files[index].path)
            let active = index == 0 ? ", active photo" : ""
            #expect(canvas.accessibilityLabel() == "\(origins[index]) › Album › Photo.jpg\(active)")
        }
    }

    @Test func anOrdinaryFileCanHaveTheSameDisplayNameAsAnArchiveEntry() throws {
        _ = NSApplication.shared
        let file = URL(fileURLWithPath: "/Photos/Trip.zip › Photo.jpg", isDirectory: false)
        let archive = URL(fileURLWithPath: "/Photos/Trip.zip", isDirectory: false)
        let entry = try #require(ArchivePath.url(archive: archive, entry: "Photo.jpg"))
        let view = PhotoComparisonView(files: [file, entry], config: Config(), visible: true)
        let captions = view.subviews.flatMap(\.subviews).filter { $0.accessibilityRole() == .image }
            .compactMap { $0.accessibilityLabel() }
        #expect(captions == ["File › Trip.zip › Photo.jpg, active photo", "Archive › Trip.zip › Photo.jpg"])
    }

    @Test func bothOriginsShortenWhenOnlyOneFullLabelWouldFit() throws {
        _ = NSApplication.shared
        let suffix = String(repeating: "-Travel-Photos", count: 4)
        let origins = ["…aaaX" + suffix, "…aaaaX" + suffix]
        let files = origins.map { URL(fileURLWithPath: "/Photos/\($0)/Photo.jpg", isDirectory: false) }
        let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        let widths = origins.map { path in
            let label = NSTextField(labelWithString: "✓  \(path) ›")
            label.font = font
            return label.intrinsicContentSize.width
        }
        let narrowWidth = widths[0] + widths[1] + 49
        let view = PhotoComparisonView(files: files, config: Config(), visible: true)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: narrowWidth, height: 240),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true
        let content = NSView(frame: .init(x: 0, y: 0, width: narrowWidth, height: 240))
        window.contentView = content
        view.frame = content.bounds
        view.autoresizingMask = [.width, .height]
        content.addSubview(view)
        defer { window.close() }
        view.layoutSubtreeIfNeeded()
        window.setContentSize(.init(width: narrowWidth, height: 240))
        view.layoutSubtreeIfNeeded()

        let labels = view.subviews.flatMap(\.subviews).compactMap { $0 as? NSTextField }.filter {
            $0.stringValue.contains("Travel-Photos")
        }
        try #require(labels.count == 2)
        let labelWidth = (view.bounds.width - 49) / 2
        #expect(widths[0] <= labelWidth && labelWidth < widths[1])
        #expect(labels[0].stringValue.hasPrefix("✓  …aaX"))
        #expect(labels[1].stringValue.hasPrefix("…aaaX"))

        window.setContentSize(.init(width: narrowWidth + 100, height: 240))
        view.layoutSubtreeIfNeeded()
        #expect(labels.map(\.stringValue) == ["✓  \(origins[0]) ›", "\(origins[1]) ›"])
    }
}
