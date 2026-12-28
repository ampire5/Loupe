import AppKit
import HomeChrome
import HomeScreenModel
import LoupeCore
import Testing
@testable import Loupe

@Suite(.serialized) @MainActor struct ViewerToolbarStatusTests {
    @Test func statusKeepsRoundedProCameraGlassAndReadableText() throws {
        _ = NSApplication.shared
        let view = ViewerToolbarStatusView()
        view.update(sample())
        let glass = try #require(view.subviews.compactMap { $0 as? NSVisualEffectView }.first)
        #expect(glass.material == .hudWindow)
        #expect(glass.blendingMode == .withinWindow)
        #expect(!descendants(view).contains { $0 is NSGlassEffectView })
        #expect(glass.layer?.cornerRadius == 12)
        #expect(glass.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        let title = descendants(view).compactMap { $0 as? NSTextField }.first { $0.stringValue == "Portrait_001.jpg" }
        #expect(title?.textColor == ProCameraStyle.primary)
    }

    @Test func upscaleStatusKeepsFolderAndShowsZoomAndEnhancedDimensions() throws {
        _ = NSApplication.shared
        let view = ViewerToolbarStatusView()
        view.frame.size = NSSize(width: 900, height: ViewerToolbarStatusView.height)
        var status = sample()
        status.decodeMilliseconds = 34
        status.upscale = .init(indicator: "Upscale 2×", size: .init(width: 4000, height: 6000), milliseconds: 450)
        view.update(status)
        view.layout()
        let labels = descendants(view).compactMap { $0 as? NSTextField }
        #expect(labels.contains { $0.stringValue == "Studio session" && !$0.isHidden })
        let zoom = try #require(descendants(view).compactMap { $0 as? NSButton }.first { $0.title == "275% · Upscale 2×" })
        #expect(zoom.frame.width >= zoom.cell!.cellSize.width)
        #expect(view.metadataButton.title.hasPrefix("2000×3000 → 4000×6000"))
        #expect(view.metadataButton.toolTip?.contains("Decode 34 ms · Upscale 450 ms") == true)
    }

    private func toolbar() -> ViewerToolbarController {
        ViewerToolbarController(actions: .init(back: {}, step: { _ in }, zoom: { _ in }, colour: { _ in },
            setValue: { _, _ in }, stats: {}, strip: {}, info: {}, smartZoom: {}))
    }

    private func descendants(_ view: NSView) -> [NSView] {
        // NSButton may host private text-rendering views outside its cell's clipping rect.
        [view] + (view is NSControl ? [] : view.subviews.flatMap(descendants))
    }

    private func sample(mode: SmartZoomMode = .off) -> ImageStatus {
        var value = ImageStatus()
        value.title = "Portrait_001.jpg"
        value.folder = URL(fileURLWithPath: "/Demo/Studio session")
        value.photo = value.folder!.appendingPathComponent(value.title)
        value.index = 0; value.count = 141; value.progress = 1.0 / 141
        value.zoomDetails = .init(mode: mode, profile: "balanced", group: "Person · Face", scale: 2.75, keepingZoom: true)
        value.facts = [.init(.position, "1 / 141"), .init(.size, "2000×3000"), .init(.megapixels, "6 MP"),
            .init(.format, "JPEG"), .init(.fileSize, "1.1 MB"), .init(.zoom, "Manual · 275 %"),
            ImageStatus.exposureFact(FileFacts(exposure: 1.0 / 250, aperture: 2.8, iso: 400, focalLength: 50, exposureBias: -0.3))!]
        return value
    }

    @Test func statusSitsBesideTheDirectZoomControls() throws {
        _ = NSApplication.shared
        let controller = toolbar()
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1100, height: 400),
            styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true
        defer { window.close() }
        window.titleVisibility = .hidden
        controller.attach(to: window)
        window.toolbar = controller.nsToolbar
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        let item = try #require(controller.nsToolbar.items.first { $0.itemIdentifier.rawValue == "viewer.status" })
        let view = try #require(item.view)
        #expect(view.frame.height == 36)
        let labels = descendants(view).compactMap { ($0 as? NSButton)?.accessibilityLabel() }
        #expect(labels.contains("SmartZoom profile"))
        #expect(labels.contains("Subject group"))
        let identifiers = controller.nsToolbar.items.map { $0.itemIdentifier.rawValue }
        let statusIndex = try #require(identifiers.firstIndex(of: "viewer.status"))
        #expect(!identifiers.contains("viewer.info"))
        #expect(!identifiers.contains("viewer.smartModes"))
        #expect(Array(identifiers[..<statusIndex]) == ["viewer.back", "viewer.navigation", "viewer.comparison",
            "viewer.zoom", "viewer.zoomSet", "viewer.zoomModes", "viewer.keepZoom", "viewer.smartZoom"])
    }

    @Test func zoomPopoverCollectsPresetsStepsAndMode() throws {
        let popover = ViewerStatusPopover(kind: .zoom)
        popover.update(index: 0, count: 141, zoom: sample().zoomDetails)
        let buttons = descendants(popover.view).compactMap { $0 as? NSButton }
        for title in ["Fit", "100%", "Zoom Out", "Zoom In", "Keep zoom and position", "SmartZoom Settings…"] {
            #expect(buttons.contains { $0.title == title })
        }
        let mode = try #require(buttons.compactMap { $0 as? NSPopUpButton }.first)
        #expect(mode.titleOfSelectedItem == SmartZoomMode.off.title)
        var received: ViewerStatusAction?
        popover.onAction = { received = $0 }
        mode.selectItem(withTitle: SmartZoomMode.pan.title)
        #expect(mode.sendAction(mode.action, to: mode.target))
        #expect(received == .mode(.pan))
    }

    @Test func summaryReflectsPresetChangesAtTheSameScale() {
        let view = ViewerToolbarStatusView()
        view.update(sample(), zoomMode: .fit)
        #expect(view.zoomButton.title == "Fit · 275%")
        view.update(sample(), zoomMode: .fitWidth)
        view.frame.size = NSSize(width: 140, height: ViewerToolbarStatusView.height)
        view.layout()
        #expect(view.zoomButton.title == "275%")
        #expect(view.zoomButton.accessibilityValue() as? String == "Fit Width · 275%")
        view.frame.size.width = 900
        view.layout()
        #expect(view.zoomButton.title == "Fit Width · 275%")
        view.update(sample(), zoomMode: .actual(2.75))
        #expect(view.zoomButton.title == "275%")
    }

    @Test func narrowLayoutPrioritizesFilenamePositionAndZoom() {
        let view = ViewerToolbarStatusView()
        var value = sample(mode: .frame)
        value.facts.removeAll { $0.kind == .exposure }
        value.facts.append(ImageStatus.exposureFact(FileFacts(exposure: 1.0 / 8000, aperture: 22, iso: 102400, focalLength: 1200, exposureBias: 3))!)
        value.title = String(repeating: "Long neutral photo name ", count: 20)
        value.zoomDetails?.profile = String(repeating: "Profile ", count: 20)
        value.zoomDetails?.group = String(repeating: "Subject group ", count: 20)
        view.update(value)
        let allocatedWidth = view.widthAnchor.constraint(equalToConstant: 280)
        allocatedWidth.isActive = true
        defer { allocatedWidth.isActive = false }
        for width: CGFloat in [140, 180, 220, 240, 270, 280, 320, 400, 430, 549, 550, 640, 800, 1024, 1800] {
            allocatedWidth.constant = width
            view.frame = NSRect(x: 0, y: 0, width: width, height: ViewerToolbarStatusView.height)
            view.layoutSubtreeIfNeeded()
            view.layout()
            #expect(view.frame.height == 36)
            #expect(view.bounds.width == width)
            #expect(view.profileButton.isHidden == (width < 550))
            #expect(view.groupButton.isHidden == (width < 550))
            #expect(!view.positionButton.isHidden)
            for control in descendants(view) where (control is NSButton || control is NSTextField) && !control.isHiddenOrHasHiddenAncestor {
                let rect = view.convert(control.bounds, from: control)
                #expect(rect.minX >= -0.5 && rect.maxX <= width + 0.5, "width \(width): \(control) at \(rect)")
                #expect(rect.width > 0)
                #expect(rect.minY >= -0.5 && rect.maxY <= 36.5)
            }
            let exposure = value.facts.first { $0.kind == .exposure }!.parts
            if width == 1800 {
                #expect(view.metadataButton.frame.width <= 320)
                #expect(view.groupButton.frame.maxX <= view.preferredWidth)
                #expect(view.groupButton.frame.width <= 450)
                #expect(view.zoomButton.frame.minY == view.profileButton.frame.minY)
                #expect(view.groupButton.frame.minX == view.profileButton.frame.minX)
                #expect(view.groupButton.frame.width > view.profileButton.frame.width)
                for label in descendants(view).compactMap({ $0 as? NSTextField }) where !label.isHiddenOrHasHiddenAncestor && exposure.contains(where: { $0.text == label.stringValue }) {
                    #expect(label.frame.width >= label.cell!.cellSize.width)
                }
            }
            let shown = descendants(view).compactMap { ($0 as? NSTextField).flatMap { $0.isHiddenOrHasHiddenAncestor ? nil : $0.stringValue } }
            #expect(shown.contains(value.title), "Current filename at \(width) pt")
            #expect(view.zoomButton.frame.width >= view.zoomButton.cell!.cellSize.width)
            if width == 1800 {
                for part in exposure { #expect(shown.contains(part.text)) }
            } else if width < 550 {
                #expect(!exposure.contains { shown.contains($0.text) })
                let info = descendants(view).compactMap { $0 as? NSButton }.first {
                    !$0.isHiddenOrHasHiddenAncestor && $0.accessibilityLabel() == "Photo information"
                }
                #expect(info?.toolTip?.contains(value.title) == true)
                #expect(info?.toolTip?.contains("ISO") == true)
            }
        }
        for button in [view.metadataButton, view.zoomButton, view.profileButton, view.groupButton] {
            #expect(button.alignment == .left)
        }
        #expect(view.profileButton.title == value.zoomDetails?.profile)
        #expect(view.profileButton.toolTip?.contains(value.zoomDetails!.profile) == true)
    }

    @Test func preferredWidthGrowsForRealTextWithoutStretchingToTheWindow() {
        let view = ViewerToolbarStatusView()
        var value = sample(mode: .frame)
        view.update(value)
        let short = view.preferredWidth
        value.title = "Studio_Portrait_Session_2026_Selected_Photograph_001.jpg"
        value.folder = URL(fileURLWithPath: "/Demo/Portrait session — selected photographs for review")
        value.zoomDetails?.group = "Person · Full body · Standing · Front view"
        view.update(value)
        #expect(view.preferredWidth > short)
        #expect(view.preferredWidth < 1500)
        view.frame = NSRect(x: 0, y: 0, width: view.preferredWidth, height: ViewerToolbarStatusView.height)
        view.layout()
        #expect(view.groupButton.frame.width >= view.groupButton.cell!.cellSize.width)
        let names = [value.title, value.folder!.lastPathComponent]
        for label in descendants(view).compactMap({ $0 as? NSTextField }) where names.contains(label.stringValue) {
            #expect(label.frame.width >= label.cell!.cellSize.width)
        }
    }

    @Test func directorIsVisibleInBothStatsBarModes() throws {
        _ = NSApplication.shared
        let view = StatsBar(frame: .zero)
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1250, height: 80),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        view.translatesAutoresizingMaskIntoConstraints = true
        window.contentView?.addSubview(view)
        let clock = try #require(descendants(view).compactMap { $0 as? CutClockView }.first)
        let output = ProcessInfo.processInfo.environment["LOUPE_STATUS_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0) }
        if let output {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            window.orderFront(nil)
        }
        var status = sample(mode: .frame)
        status.note = "Window · 3/5"
        let caption = DirectorCaption(arc: 2, stage: "Peak", layout: "Triptych", theme: "Portraits",
                                      purpose: "Series", panels: 3, seconds: 3.7)
        let director = DirectorStatus(caption: caption, position: "Window · 3/5",
                                      compact: caption.short + " · 3/5", hint: "Arc 2 · Peak")
        for rows in [1, 2] {
            var config = Config()
            config.statsBarRows = rows
            config.statsMonochrome = rows == 1
            config.statsFolderName = rows == 1
            view.apply(config)
            view.frame = NSRect(x: 0, y: 0, width: 1250, height: StatsBar.height(rows: rows))
            view.update(status, director: director)
            view.updateTransport(.init(playing: true, panels: 3, elapsed: 1.3, span: 3.7, advancing: true))
            view.layoutSubtreeIfNeeded()
            let label = try #require(descendants(view).compactMap { $0 as? NSTextField }.first { $0.stringValue.contains("Peak") })
            #expect(!label.isHidden && label.frame.width > 100)
            #expect(label.stringValue.contains("Studio session") == config.statsFolderName)
            config.statsFolderName = true
            view.apply(config)
            view.layoutSubtreeIfNeeded()
            #expect(label.stringValue.contains("Studio session"))
            #expect(!clock.isHidden && clock.monochrome == config.statsMonochrome)
            #expect(!label.frame.intersects(clock.frame))
            if let output { try snapshot(view, to: output.appendingPathComponent("stats-\(rows).png")) }
        }
    }

    @Test func montageClockReplacesZoomAndGroupUntilReturningToSingle() throws {
        _ = NSApplication.shared
        let view = ViewerToolbarStatusView()
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 950, height: 80),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        view.translatesAutoresizingMaskIntoConstraints = true
        window.contentView?.addSubview(view)
        let clock = try #require(descendants(view).compactMap { $0 as? CutClockView }.first)
        let output = ProcessInfo.processInfo.environment["LOUPE_STATUS_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0) }
        if let output {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            window.orderFront(nil)
        }
        var status = sample(mode: .frame)
        status.note = "Window · 3/5"
        let caption = DirectorCaption(arc: 2, stage: "Peak", layout: "Triptych", theme: "Portraits",
                                      purpose: "Series", panels: 3, seconds: 3.7)
        let director = DirectorStatus(caption: caption, position: "Window · 3/5",
                                      compact: caption.short + " · 3/5", hint: "Arc 2 · Peak")
        for width: CGFloat in [320, 550, 900] {
            view.frame = NSRect(x: 0, y: 0, width: width, height: ViewerToolbarStatusView.height)
            view.update(status, director: director)
            view.updateTransport(.init(playing: true, panels: 3, elapsed: 1.3, span: 3.7, advancing: true))
            view.layout()
            #expect(!clock.isHidden && clock.frame.width > 100)
            #expect(view.metadataButton.title == caption.title)
            let folder = try #require(descendants(view).compactMap { $0 as? NSTextField }.first {
                $0.stringValue.contains("Studio session")
            })
            #expect(!folder.isHidden && folder.frame.width > 80)
            #expect(view.zoomButton.isHidden && view.groupButton.isHidden)
            if let output { try snapshot(view, to: output.appendingPathComponent("transport-\(Int(width)).png")) }
            view.updateTransport(.init(playing: false, panels: 3))
            view.layout()
            #expect(!clock.isHidden && view.zoomButton.isHidden)
            view.updateTransport(.init(playing: false, panels: 1))
            view.layout()
            #expect(clock.isHidden && !view.zoomButton.isHidden)
        }
    }

    @Test func captureFactsDoNotMoveThePositionOrZoomButtons() throws {
        let view = ViewerToolbarStatusView()
        let output = ProcessInfo.processInfo.environment["LOUPE_STATUS_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0) }
        let window: NSWindow?
        if let output {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            let host = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1100, height: 100),
                                styleMask: [.titled], backing: .buffered, defer: false)
            host.isReleasedWhenClosed = false
            host.autorecalculatesKeyViewLoop = true
            view.translatesAutoresizingMaskIntoConstraints = true
            host.contentView?.addSubview(view)
            host.orderFront(nil)
            window = host
        } else {
            window = nil
        }
        defer { window?.close() }
        let (pending, detailed) = captureSamples()

        for width: CGFloat in [549, 550, 551, 710, 800, 1024] {
            view.frame = NSRect(x: 0, y: 0, width: width, height: ViewerToolbarStatusView.height)
            view.update(ImageStatus())
            view.update(pending, zoomMode: .fitWidth)
            view.layout()
            let before = [view.positionButton.frame, view.zoomButton.frame]
            let preferredWidth = view.preferredWidth
            if let output { try snapshot(view, to: output.appendingPathComponent("pending-\(Int(width)).png")) }

            view.update(detailed, zoomMode: .fitWidth)
            view.layout()
            if let output { try snapshot(view, to: output.appendingPathComponent("capture-\(Int(width)).png")) }
            #expect([view.positionButton.frame, view.zoomButton.frame] == before, "Capture data at \(width) pt")
            #expect(view.preferredWidth == preferredWidth, "Native toolbar budget at \(width) pt")
            #expect(view.zoomButton.accessibilityValue() as? String == "Auto · Fit Width · 275%")
            if width == 710 { #expect(view.profileButton.frame.width >= view.profileButton.cell!.cellSize.width) }
        }
    }

    private func captureSamples() -> (pending: ImageStatus, detailed: ImageStatus) {
        var detailed = sample(mode: .frame)
        detailed.facts.removeAll { $0.kind == .size || $0.kind == .format || $0.kind == .fileSize }
        detailed.facts.append(.init(.size, "12384×10240"))
        detailed.facts.append(.init(.format, "16-bit TIFF · Adobe RGB"))
        detailed.facts.append(.init(.fileSize, "761.6 MB"))
        var pending = detailed
        pending.pending = [.exposure]
        pending.facts = pending.facts.filter { $0.kind == .position || $0.kind == .zoom }
        return (pending, detailed)
    }

    private func snapshot(_ view: NSView, to url: URL) throws {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }

    @Test func exposureReturnsAfterMissingMetadataInCollapsedLayout() {
        let view = ViewerToolbarStatusView()
        var value = sample(mode: .frame)
        value.facts.removeAll { $0.kind == .exposure }
        view.update(value)
        view.frame = NSRect(x: 0, y: 0, width: 140, height: ViewerToolbarStatusView.height); view.layout()
        view.update(sample(mode: .frame))
        view.frame = NSRect(x: 0, y: 0, width: 1024, height: ViewerToolbarStatusView.height); view.layout()
        let labels = descendants(view).compactMap { $0 as? NSTextField }.filter { !$0.isHiddenOrHasHiddenAncestor && $0.frame.width > 0 }
        for part in sample().facts.first(where: { $0.kind == .exposure })!.parts {
            #expect(labels.contains { $0.stringValue == part.text })
        }
        var loading = sample()
        loading.facts = []; loading.pending = [.exposure]
        view.update(loading)
        // A new surface must distinguish header loading from confirmed absent EXIF.
        let fresh = ViewerToolbarStatusView(); fresh.update(loading)
        let loadingLabels = descendants(fresh).compactMap { ($0 as? NSTextField)?.stringValue }
        #expect(loadingLabels.contains("Reading EXIF…"))
    }

    @Test func pendingExifIsHeldButAnAbsentExifReplacesIt() {
        let view = ViewerToolbarStatusView()
        var value = sample(mode: .frame)
        view.update(value)
        value.pending = [.exposure]
        value.facts.removeAll { $0.kind == .exposure }
        value.title = "Next photo.jpg"
        view.update(value)
        view.frame = NSRect(x: 0, y: 0, width: 700, height: ViewerToolbarStatusView.height); view.layout()
        var labels = descendants(view).compactMap { ($0 as? NSTextField)?.stringValue }
        #expect(labels.contains("1/250"))
        value.pending = []
        view.update(value); view.layout()
        labels = descendants(view).compactMap { ($0 as? NSTextField).flatMap { $0.isHiddenOrHasHiddenAncestor ? nil : $0.stringValue } }
        #expect(labels.contains("No EXIF"))
        #expect(!labels.contains("1/250"))
    }

    @Test func menusReadCurrentChoicesOnlyWhenOpenedAndRouteActions() {
        let view = ViewerToolbarStatusView()
        var reads = 0, version = 0
        var received: [ViewerStatusAction] = []
        view.onAction = { received.append($0) }
        view.choices = { reads += 1; return .init(profiles: version == 0 ? ["balanced"] : ["scene"]) }
        let count = descendants(view).count
        for _ in 0..<100 { view.update(sample()) }
        #expect(reads == 0 && descendants(view).count == count)
        let menu = view.makeMenu(for: "profile", directorEnabled: true)
        menu.performActionForItem(at: 0)
        #expect(reads == 1 && received == [.profile("balanced")])
        if let index = menu.items.firstIndex(where: { $0.title == "More Like This…" }) {
            menu.performActionForItem(at:index)
        }
        #expect(received.last == .moreLikeThis)
        let disabled = view.makeMenu(for: "profile", directorEnabled: false)
        #expect(disabled.item(withTitle: "Director Inspector") == nil)
        #expect(disabled.item(withTitle: "More Like This…") == nil)
        version = 1
        #expect(view.makeMenu(for: "profile").items.first?.title == "scene")
        #expect(reads == 3)
        view.metadataButton.performClick(nil)
        #expect(received.last == .info)
    }

    @Test func numericInputsRejectNonfiniteFractionalAndOutOfRangeValues() {
        let zoom = ViewerStatusPopover(kind: .zoom)
        zoom.update(index: 0, count: 141, zoom: sample().zoomDetails)
        let position = ViewerStatusPopover(kind: .position)
        position.update(index: 0, count: 141, zoom: nil)
        var actions: [ViewerStatusAction] = []
        zoom.onAction = { actions.append($0) }; position.onAction = { actions.append($0) }
        for invalid in ["nan", "inf", "-1", "0", "6401", "word"] { #expect(!zoom.applyValue(invalid)) }
        for invalid in ["nan", "inf", "-1", "0", "142", "1.5", "1e30"] { #expect(!position.applyValue(invalid)) }
        #expect(actions.isEmpty)
        #expect(zoom.applyValue("275,5"))
        #expect(position.applyValue("42"))
        #expect(actions == [.zoomPercent(275.5), .position(41)])
        position.update(index: 0, count: nil, zoom: nil)
        #expect(!position.applyValue("1"))
    }

    @Test func escapeDismissesNumberEntryWithoutApplyingTheDraft() throws {
        for kind in [ViewerStatusPopover.Kind.zoom, .position] {
            let page = ViewerStatusPopover(kind: kind)
            page.update(index: 3, count: 200, zoom: nil)
            let field = try #require(descendants(page.view).compactMap { $0 as? NSTextField }.first { $0.isEditable })
            let editor = NSTextView()
            editor.string = "42"
            var cancelled = false
            var actions = [ViewerStatusAction]()
            page.onAction = { actions.append($0) }
            page.onCancel = { cancelled = true }
            let handled = page.control(field, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
            #expect(handled && cancelled && actions.isEmpty)
        }
    }

    @Test func photoRangeCanArriveWhileTheTypedNumberIsPreserved() throws {
        let position = ViewerStatusPopover(kind: .position)
        position.update(index: 1, count: nil, zoom: nil)
        let field = try #require(descendants(position.view).compactMap { $0 as? NSTextField }.first { $0.isEditable })
        let go = try #require(descendants(position.view).compactMap { $0 as? NSButton }.first { $0.title == "Go" })
        field.stringValue = "42"
        #expect(!go.isEnabled)
        position.updatePhotoCount(141)
        #expect(go.isEnabled)
        #expect(field.stringValue == "42")
        var action: ViewerStatusAction?
        position.onAction = { action = $0 }
        #expect(position.applyValue(field.stringValue))
        #expect(action == .position(41))
    }

    @Test func expandedStatusKeepsPhotoPositionVisibleWithAShortFilename() {
        let view = ViewerToolbarStatusView()
        view.update(sample())
        view.frame = NSRect(x: 0, y: 0, width: 650, height: ViewerToolbarStatusView.height)
        view.layout()
        #expect(!view.positionButton.isHiddenOrHasHiddenAncestor)
        #expect(view.positionButton.toolTip?.contains("1 / 141") == true)
    }

    @Test func nativeZoomPopoverSelectsTheNumberAndCommitsOnlyOnReturn() async throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 480, height: 280),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true
        defer { window.close() }
        let anchor = NSButton(frame: NSRect(x: 150, y: 180, width: 60, height: 28))
        window.contentView?.addSubview(anchor)
        window.makeKeyAndOrderFront(nil)
        let page = ViewerStatusPopover(kind: .zoom)
        page.update(index: 0, count: 141, zoom: sample().zoomDetails)
        var actions: [ViewerStatusAction] = []
        page.onAction = { actions.append($0) }
        let popover = NSPopover()
        popover.animates = false
        popover.contentViewController = page
        popover.delegate = page
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        defer { popover.close() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(popover.isShown)
        let field = try #require(descendants(page.view).compactMap { $0 as? NSTextField }.first { $0.isEditable })
        let editor = try #require(field.currentEditor())
        #expect(editor.selectedRange == NSRange(location: 0, length: field.stringValue.utf16.count))
        editor.insertText("150")
        popover.close()
        #expect(actions.isEmpty)

        page.update(index: 0, count: 141, zoom: sample().zoomDetails)
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        try await Task.sleep(for: .milliseconds(100))
        let reopenedEditor = try #require(field.currentEditor())
        reopenedEditor.insertText("150")
        reopenedEditor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(actions == [.zoomPercent(150)])
    }

    @Test func emptySessionClearsPriorZoomAndExif() {
        let view = ViewerToolbarStatusView()
        view.update(sample())
        view.update(ImageStatus())
        #expect(view.profileButton.title == "—" && view.groupButton.title == "—")
        #expect(!view.zoomButton.isEnabled && !view.positionButton.isEnabled)
    }

    @Test func nativeToolbarKeepsStatusVisibleAtMinimumWindowWidth() async throws {
        let controller = toolbar()
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 1100, height: 300),
            styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true
        defer { window.close() }
        window.toolbarStyle = .unified
        window.titleVisibility = .hidden
        window.titleVisibility = .hidden
        controller.attach(to: window)
        window.toolbar = controller.nsToolbar
        controller.updateStatus(sample())
        window.orderFront(nil)
        for width: CGFloat in [3000, 2400, 1800, 1024, 800, 640, 400, 320] {
            window.setContentSize(NSSize(width: width, height: 300))
            window.contentView?.superview?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(30))
            let item = try #require(controller.nsToolbar.items.first { $0.itemIdentifier.rawValue == "viewer.status" })
            let view = try #require(item.view as? ViewerToolbarStatusView)
            if ProcessInfo.processInfo.environment["LOUPE_STATUS_LAYOUT"] == "1" {
                print("STATUS_LAYOUT width=\(width) status=\(view.frame) fitting=\(view.fittingSize) intrinsic=\(view.intrinsicContentSize) min=\(item.minSize) max=\(item.maxSize) visible=\(controller.nsToolbar.visibleItems?.map { $0.itemIdentifier.rawValue } ?? [])")
            }
            #expect(view.frame.height == 36)
            #expect(view.frame.width <= width)
            #expect(view.frame.width <= view.preferredWidth + 1)
            #expect(controller.nsToolbar.visibleItems?.contains { $0 === item } == true, "Window width \(width)")
            #expect(view.window === window, "Window width \(width)")
            if width >= 3000 {
                let rect = view.convert(view.bounds, to: nil)
                #expect(abs(rect.midX - width / 2) < 2, "Summary must be centred in a \(width) pt window: \(rect)")
            }
            if width == 1800 {
                #expect(controller.nsToolbar.visibleItems?.contains { $0.itemIdentifier.rawValue == "viewer.vibrance" } == true,
                    "Status must compress before the Vibrance slider disappears at this width")
            }
            if width == 800 {
                let visible = controller.nsToolbar.visibleItems?.map { $0.itemIdentifier.rawValue } ?? []
                #expect(visible.contains("viewer.zoom") && visible.contains("viewer.zoomSet"))
            }
            if width >= 400 {
                #expect(controller.nsToolbar.visibleItems?.contains { $0.itemIdentifier.rawValue == "viewer.back" } == true)
            }
        }
    }

    @Test func nativeToolbarKeepsCommandsInPlaceWhenCaptureArrives() async throws {
        _ = NSApplication.shared
        let controller = toolbar()
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 1100, height: 300),
            styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true
        defer { window.close() }
        window.toolbarStyle = .unified
        window.titleVisibility = .hidden
        controller.attach(to: window)
        window.toolbar = controller.nsToolbar
        window.orderFront(nil)
        let status = try #require(controller.nsToolbar.items.first { $0.itemIdentifier.rawValue == "viewer.status" }?
            .view as? ViewerToolbarStatusView)
        let (pending, detailed) = captureSamples()
        let mainCommands: Set<String> = ["viewer.back", "viewer.navigation", "viewer.zoom", "viewer.zoomSet", "viewer.status"]
        func visibleCommands() -> [NSToolbarItem.Identifier]? {
            controller.nsToolbar.visibleItems?.map(\.itemIdentifier).filter { mainCommands.contains($0.rawValue) }
        }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: appearance)
            for width: CGFloat in [640, 1024, 1800] {
                window.setContentSize(NSSize(width: width, height: 300))
                controller.updateStatus(pending, zoomMode: .fitWidth)
                window.contentView?.superview?.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
                let before = [status.positionButton, status.zoomButton].map { $0.convert($0.bounds, to: nil) }
                let visible = visibleCommands()
                let focus = window.firstResponder

                controller.updateStatus(detailed, zoomMode: .fitWidth)
                window.contentView?.superview?.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
                #expect(visibleCommands() == visible)
                #expect([status.positionButton, status.zoomButton].map { $0.convert($0.bounds, to: nil) } == before)
                #expect(window.firstResponder === focus)
                #expect(status.zoomButton.accessibilityValue() as? String == "Auto · Fit Width · 275%")
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LOUPE_STATUS_BENCH"] == "1"))
    func nativeWindowBenchAndSnapshot() async throws {
        _ = NSApplication.shared
        var initial = sample()
        let start = ThreadCPU.milliseconds()
        let controller = toolbar()
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1280, height: 420),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true
        defer { window.close() }
        window.toolbarStyle = .unified
        window.titleVisibility = .hidden
        window.titleVisibility = .hidden
        controller.attach(to: window)
        window.toolbar = controller.nsToolbar
        window.contentView?.wantsLayer = true
        window.contentView?.layer?.backgroundColor = NSColor(calibratedWhite: 0.17, alpha: 1).cgColor
        controller.updateStatus(initial)
        window.makeKeyAndOrderFront(nil)
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        print(String(format: "STATUS_BENCH open mainCPUms=%.3f", ThreadCPU.milliseconds() - start))
        let view = try #require(controller.nsToolbar.items.first { $0.itemIdentifier.rawValue == "viewer.status" }?.view as? ViewerToolbarStatusView)
        view.choices = { .init(profiles: ["Vision", "balanced", "portrait"], groups: []) }
        if ProcessInfo.processInfo.environment["LOUPE_STATUS_PROFILE"] == "1" {
            try String(getpid()).write(toFile: "/tmp/loupe-status-profile.pid", atomically: true, encoding: .utf8)
            print("STATUS_PROFILE pid=\(getpid())")
            fflush(stdout)
            try await Task.sleep(for: .seconds(2))
        }
        for round in 1...10 {
            let updateStart = ThreadCPU.milliseconds()
            for index in 0..<100 {
                initial.index = index
                initial.title = "Portrait_\(index).jpg"
                initial.facts[0] = .init(.position, "\(index + 1) / 141")
                controller.updateStatus(initial)
                view.layoutSubtreeIfNeeded()
            }
            let updates = (ThreadCPU.milliseconds() - updateStart) / 100
            let resizeStart = ThreadCPU.milliseconds()
            for width: CGFloat in [320, 400, 640, 800, 1024, 1800, 1280] {
                window.setContentSize(NSSize(width: width, height: 420))
                window.contentView?.superview?.layoutSubtreeIfNeeded()
            }
            let resizes = (ThreadCPU.milliseconds() - resizeStart) / 7
            try await Task.sleep(for: .milliseconds(100))
            let menuStart = ThreadCPU.milliseconds()
            _ = view.makeMenu(for: "profile")
            let menuCPU = ThreadCPU.milliseconds() - menuStart
            let popupStart = ThreadCPU.milliseconds()
            NSApp.sendAction(view.zoomButton.action!, to: view.zoomButton.target, from: view.zoomButton)
            window.contentView?.superview?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(60))
            let popupCPU = ThreadCPU.milliseconds() - popupStart
            view.dismissPopover()
            try await Task.sleep(for: .milliseconds(250))
            print(String(format: "STATUS_BENCH round=%d update=%.3f resize=%.3f menu=%.3f popup=%.3f", round, updates, resizes, menuCPU, popupCPU))
        }
        var preview = sample()
        preview.title = "Studio_Portrait_Session_2026_001.jpg"
        preview.folder = URL(fileURLWithPath: "/Demo/Portrait session — selected photographs")
        preview.zoomDetails?.group = "Person · Full body · Standing"
        preview.compactZoom = "275 %"
        preview.facts = preview.facts.map { $0.kind == .zoom ? .init(.zoom, $0.value, tone: .adjusted) : $0 }
        preview.decodeMilliseconds = 84
        preview.index = 58
        preview.progress = 59.0 / 141
        preview.facts = preview.facts.map { $0.kind == .position ? .init(.position, "59 / 141") : $0 }
        controller.updateStatus(preview)
        let backdrop = NSView()
        backdrop.wantsLayer = true
        let gradient = CAGradientLayer()
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        gradient.colors = [NSColor(white: 0.08, alpha: 1).cgColor, NSColor.white.cgColor]
        backdrop.layer?.addSublayer(gradient)
        window.contentView?.addSubview(backdrop)
        let stats = StatsBar()
        backdrop.addSubview(stats)
        var statsConfig = Config()
        statsConfig.statsModified = false
        stats.apply(statsConfig)
        stats.update(preview)
        // Bitmap caching reads model values. Freeze the visible phase of the one-shot animation.
        stats.positionTrack.removeAnimation(forKey: "positionFade")
        stats.positionTrack.opacity = 1

        let snapshots = ProcessInfo.processInfo.environment["LOUPE_STATUS_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory
        try FileManager.default.createDirectory(at: snapshots, withIntermediateDirectories: true)
        func saveSnapshot(_ view: NSView, named name: String) throws {
            try snapshot(view, to: snapshots.appendingPathComponent(name).appendingPathExtension("png"))
        }

        for width in [3000, 2400, 1800, 1280, 640, 320] {
            window.setContentSize(NSSize(width: width, height: 420))
            window.contentView?.superview?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            try saveSnapshot(view, named: "loupe-status-native-\(width)")
            if width == 3000 { try saveSnapshot(view, named: "loupe-status-detail") }
            for rows in [1, 2] {
                statsConfig.statsBarRows = rows
                stats.apply(statsConfig)
                backdrop.frame = NSRect(x: 0, y: 150, width: CGFloat(width), height: StatsBar.height(rows: rows))
                gradient.frame = backdrop.bounds
                stats.frame = backdrop.bounds
                backdrop.layoutSubtreeIfNeeded()
                try saveSnapshot(backdrop, named: "loupe-stats-\(width)-\(rows)")
            }
        }
    }
}
