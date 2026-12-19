#if DEBUG
import AppKit
import ImageIO
import LoupeCore
import LoupeRender
import PDFKit
import Synchronization

@MainActor enum PDFReaderBench {
    static func run(_ url: URL) async -> Never {
        let app = NSApplication.shared
        let checksChrome = CommandLine.arguments.contains("--chrome")
        let checksNavigation = CommandLine.arguments.contains("--navigation")
        let checksNightProtection = CommandLine.arguments.contains("--night-protection")
        app.setActivationPolicy(checksChrome || checksNavigation || checksNightProtection ? .regular : .accessory)
        if checksChrome {
            let menu = NSMenu()
            let appItem = NSMenuItem()
            appItem.submenu = NSMenu(title: "Loupe PDF Bench")
            appItem.submenu?.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            menu.addItem(appItem)
            app.mainMenu = menu
        }
        let fullscreenPreference = UserDefaults.standard.object(forKey: "fullScreen")
        app.finishLaunching()
        let reader = FileReader(threads: 1)
        let cache = ImageCache(loader: MetalPyramidLoader(), reader: reader)
        let thumbs = ThumbnailStore(directory: nil, reader: reader, thumbSize: 320, limitBytes: 0)
        let settings = FolderSettings(database: nil)
        let recent = RecentStore(database: nil)
        let registry = WindowRegistry()
        registry.makeController = { [unowned registry] in
            let controller = ViewerWindowController(cache: cache, thumbnails: thumbs, thumbnailsReady: nil,
                positions: FolderPositions(database: nil), folderSettings: settings, recent: recent)
            registry.add(controller)
            return controller
        }

        if let argument = CommandLine.arguments.firstIndex(of: "--search-contention"),
           CommandLine.arguments.count > argument + 1 {
            let other = URL(fileURLWithPath: CommandLine.arguments[argument + 1])
            await checkSearchContention(long: url, short: other, registry: registry)
            exit(0)
        }

        if let argument = CommandLine.arguments.firstIndex(of: "--search-return"),
           CommandLine.arguments.count > argument + 1 {
            let other = URL(fileURLWithPath: CommandLine.arguments[argument + 1])
            await checkSearchReturn(url, other, registry: registry)
            await checkNativeTabSearchReturn(url, other, registry: registry)
            exit(0)
        }

        if CommandLine.arguments.contains("--search-continuation") {
            await checkSearchContinuation(url, registry: registry)
            exit(0)
        }

        if CommandLine.arguments.contains("--link-preview") {
            await checkLinkPreviews(url, registry: registry, recent: recent)
            exit(0)
        }

        if let argument = CommandLine.arguments.firstIndex(of: "--location-bookmarks"),
           CommandLine.arguments.count > argument + 1 {
            let shorter = URL(fileURLWithPath: CommandLine.arguments[argument + 1])
            await checkLocationBookmarks(url, replacingWith: shorter)
            exit(0)
        }

        if CommandLine.arguments.contains("--scan-margin-fit") {
            await checkScanMarginFit(url, registry: registry)
            exit(0)
        }

        if checksNightProtection {
            await checkNightProtection(url, registry: registry)
            exit(0)
        }

        let a = registry.makeController!()
        a.window?.setContentSize(CGSize(width: 1000, height: 700))
        a.showWindow(nil)
        a.bringToFront()
        let checksReaderWindow = checksChrome || checksNavigation || CommandLine.arguments.contains("--render-probe")
            || CommandLine.arguments.contains("--spread-controls")
        for round in 1...4 {
            if !checksReaderWindow { provideOrderedFixtureVisibility(a) }
            let start = cpu()
            a.open(url)
            guard let reader = a.pdfReader else { fail("routing") }
            let deadline = ContinuousClock.now + .seconds(15)
            while reader.canvas.document == nil {
                guard ContinuousClock.now < deadline else { fail("open") }
                try? await Task.sleep(for: .milliseconds(10))
            }
            guard let doc = reader.canvas.document else { fail("document") }
            let window = a.window!
            window.displayIfNeeded()
            if round == 1, CommandLine.arguments.contains("--spread-controls") {
                guard doc.pageCount >= 4,
                      let bar = reader.subviews.compactMap({ $0 as? NSStackView }).first,
                      let toggle = bar.arrangedSubviews.first(where: { $0.identifier?.rawValue == "Continuous" }) as? NSButton
                else { fail("missing PDF controls") }
                if toggle.state != .on { toggle.performClick(nil) }
                if !reader.twoPages { reader.perform(.toggleSpread) }
                reader.fitPage()
                window.displayIfNeeded()
                guard reader.canvas.displayMode == .twoUpContinuous,
                      let left = doc.page(at: 0), let right = doc.page(at: 1) else { fail("two-up continuous") }
                let first = reader.canvas.convert(left.bounds(for: .cropBox), from: left)
                let second = reader.canvas.convert(right.bounds(for: .cropBox), from: right)
                let gap = max(first.minX, second.minX) - min(first.maxX, second.maxX)
                guard abs(gap) <= 1 else { fail("uniform spread gap: \(gap)") }
                let height = reader.canvas.frame.height, page = reader.pageIndex
                reader.toggleReadingControls()
                guard bar.isHidden, reader.canvas.frame.height > height, reader.pageIndex == page else { fail("collapse") }
                reader.toggleReadingControls()
                guard !bar.isHidden, reader.canvas.frame.height == height, reader.pageIndex == page else { fail("restore") }
                print("PDF spread and controls passed, gutter", gap)
                exit(0)
            }
            if round == 1, checksChrome {
                let passed = await checkChrome(reader, window: window)
                window.close()
                UserDefaults.standard.set(fullscreenPreference, forKey: "fullScreen")
                exit(passed ? 0 : 1)
            }
            if round == 1, checksNavigation {
                await checkNavigation(reader, window: window)
                exit(0)
            }
            if round == 1, CommandLine.arguments.contains("--render-probe") {
                await probe(reader)
                exit(0)
            }
            print(round, "pages", doc.pageCount, "open ms", (cpu() - start) * 1000)
            provideOrderedFixtureVisibility(a)
            measure(round, "width") { reader.fitWidth(); window.displayIfNeeded() }
            measure(round, "middle") {
                reader.canvas.go(to: doc.page(at: doc.pageCount / 2)!)
                window.displayIfNeeded()
            }
            guard reader.pageIndex == doc.pageCount / 2 else { fail("page navigation") }
            guard let card = recent.entry(for: url), card.kind == .pdf, card.index == reader.pageIndex,
                  card.count == doc.pageCount, recent.shown(limit: 10).count == 1,
                  RecentOpen.plan(card, folderExists: true, fileExists: false) == .file(url)
            else { fail("Recent PDF card") }
            let saved = a.sessionTab()
            measure(round, "fit") { reader.fitPage(); window.displayIfNeeded() }
            measure(round, "return") { reader.canvas.goToFirstPage(nil); window.displayIfNeeded() }
            try? await Task.sleep(for: .milliseconds(150))
            if round == 4 {
                await checkInput(reader, window: window)
                await checkLink(reader, window: window)
                let bar = reader.subviews.compactMap { $0 as? NSStackView }.first!
                guard let toggle = bar.arrangedSubviews.first(where: { $0.identifier?.rawValue == "Continuous" }) as? NSButton,
                      let layout = bar.arrangedSubviews.first(where: { $0.identifier?.rawValue == "Page layout" }) as? NSSegmentedControl
                else { fail("layout controls") }
                reader.actualSize()
                toggle.performClick(nil)
                guard reader.canvas.displayMode == .singlePage, toggle.state == .off else { fail("paged toggle") }
                reader.perform(.toggleSpread)
                guard reader.canvas.displayMode == .twoUp, layout.selectedSegment == 1 else { fail("paired pages") }
                let standardMargins = reader.canvas.pageBreakMargins
                for width in [1000, 770, 520, 440, 320] {
                    window.setContentSize(NSSize(width: width, height: 420))
                    window.displayIfNeeded()
                    let visible = bar.arrangedSubviews.filter { !$0.isHidden }
                    let frames = visible.map { bar.convert($0.bounds, from: $0) }.sorted { $0.minX < $1.minX }
                    guard !toggle.isHidden, frames.allSatisfy({ $0.minX >= -1 && $0.maxX <= bar.bounds.width + 1 }),
                          zip(frames, frames.dropFirst()).allSatisfy({ $0.maxX <= $1.minX }) else {
                        fail("overlapping or clipped toolbar at \(width) pt")
                    }
                }
                toggle.performClick(nil)
                guard reader.canvas.displayMode == .twoUpContinuous, toggle.state == .on else { fail("continuous toggle") }
                let continuousMargins = reader.canvas.pageBreakMargins
                guard continuousMargins.left == 0, continuousMargins.right == 0,
                      continuousMargins.top == standardMargins.top,
                      continuousMargins.bottom == standardMargins.bottom else { fail("continuous spread gutter") }
                reader.perform(.toggleSpread)
                let singleMargins = reader.canvas.pageBreakMargins
                guard singleMargins.left == standardMargins.left, singleMargins.right == standardMargins.right else {
                    fail("single-page gutter restore")
                }
                reader.fitPage()
                reader.perform(.first)
                window.displayIfNeeded()
                guard let search = bar.arrangedSubviews.compactMap({ $0 as? NSSearchField }).first,
                      search.frame.width >= 90, bar.frame.width <= 320 else { fail("compact toolbar") }
                if let term = doc.page(at: 0)?.string?.split(whereSeparator: { !$0.isLetter })
                    .first(where: { $0.count > 3 }) {
                    search.stringValue = String(term)
                    search.sendAction(search.action, to: search.target)
                    while reader.canvas.currentSelection == nil {
                        guard ContinuousClock.now < deadline else { fail("search") }
                        try? await Task.sleep(for: .milliseconds(10))
                    }
                    guard reader.canvas.currentSelection?.string?.lowercased() == String(term).lowercased() else { fail("match") }
                    print("search passed")
                }
                provideOrderedFixtureVisibility(a)
                reader.perform(.next)
                reader.perform(.toggleSpread)
                toggle.performClick(nil)
                reader.toggleTrim()
                reader.setScale(1.75)
                let index = reader.pageIndex
                guard let entry = recent.entry(for: url), let cover = entry.coverURL,
                      await thumbs.cover(cover, maxPixel: 160) != nil,
                      case .file(let recentURL) = RecentOpen.plan(entry, folderExists: true, fileExists: false)
                else { fail("Recent cover and opening plan") }
                a.open(recentURL)
                while a.pdfReader?.canvas.document == nil {
                    guard ContinuousClock.now < deadline else { fail("reopen") }
                    try? await Task.sleep(for: .milliseconds(10))
                }
                guard let reopened = a.pdfReader, reopened.pageIndex == index,
                      reopened.canvas.displayMode == .twoUp, reopened.ignoresMargins,
                      abs(reopened.canvas.scaleFactor - 1.75) < 0.001 else { fail("saved PDF settings") }
                reopened.perform(.fitHeight)
                let clip = reopened.canvas.documentView!.enclosingScrollView!.contentView
                let y = clip.bounds.minY
                reopened.pointer.pan(x: 0, y: 100)
                reopened.pointer.pan(x: 0, y: -200)
                guard abs(clip.bounds.minY - y) < 0.01 else { fail("vertical drift") }
                print("file reopen and fit height passed")
                a.showHome(tab: .folders)
                guard a.pdfReader == nil else { fail("detach") }
                recent.hideAll()
                let restored = registry.makeController!()
                restored.showWindow(nil)
                restored.bringToFront()
                provideOrderedFixtureVisibility(restored)
                restored.restore(.open(saved))
                while restored.pdfReader?.canvas.document == nil {
                    guard ContinuousClock.now < deadline else { fail("restore") }
                    try? await Task.sleep(for: .milliseconds(10))
                }
                guard restored.pdfReader?.pageIndex == doc.pageCount / 2, restored.pdfReader?.fitMode == .fitWidth else { fail("restored position") }
                guard recent.shown(limit: 10).isEmpty else { fail("restore raised Recent") }
                provideOrderedFixtureVisibility(restored)
                restored.pdfReader?.perform(.next)
                guard recent.shown(limit: 10).first?.index == restored.pdfReader?.pageIndex else { fail("Recent after restore") }
                print("Recent cover, progress and restore passed")
                restored.window?.close()
                print("compact toolbar and restore passed")
            }
        }
        a.window?.close()
        exit(0)
    }

    // The ordinary reader benchmark exercises a single ordered fixture window even when
    // an accessory app cannot obtain an unoccluded display. Real window/hidden-tab probes
    // keep using WindowRegistry's actual visibility notifications.
    private static func provideOrderedFixtureVisibility(_ controller: ViewerWindowController) {
        guard let window = controller.window, window.isVisible, !window.isMiniaturized else { return }
        controller.playbackVisibilityChanged(true, active: true)
    }

    private static func checkNightProtection(_ url: URL, registry: WindowRegistry) async {
        func wait(_ label: String, _ condition: () -> Bool) async {
            let deadline = ContinuousClock.now + .seconds(5)
            while !condition() {
                guard ContinuousClock.now < deadline else { fail(label) }
                try? await Task.sleep(for: .milliseconds(10))
            }
        }

        func makeVisibleKey(_ window: NSWindow, _ label: String) async {
            for _ in 0..<3 {
                if window.isKeyWindow, window.occlusionState.contains(.visible) { break }
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
                CATransaction.flush()
                try? await Task.sleep(for: .milliseconds(150))
            }
            print(label, "key", window.isKeyWindow, "occlusion", window.occlusionState.rawValue)
            await wait(label) { window.isKeyWindow && window.occlusionState.contains(.visible) }
        }

        let controller = registry.makeController!()
        guard let window = controller.window, let screen = window.screen ?? NSScreen.main else { fail("night display") }
        let visible = screen.visibleFrame
        let width = min(900, visible.width / 2)
        let height = min(700, visible.height)
        window.tabbingMode = .disallowed
        controller.showWindow(nil)
        window.setFrame(CGRect(x: visible.minX, y: visible.maxY - height, width: width, height: height), display: true)
        controller.bringToFront()
        controller.open(url)
        await makeVisibleKey(window, "protected PDF foreground")
        guard let reader = controller.pdfReader else { fail("night reader") }
        await wait("night document") { reader.canvas.document != nil }
        guard let doc = reader.canvas.document, doc.pageCount == 6 else { fail("expected six-page night fixture") }

        func filtered(_ reader: PDFReaderView) -> Bool {
            reader.canvas.documentView?.enclosingScrollView?.contentView.contentFilters.isEmpty == false
        }

        func hasBacking() -> Bool {
            reader.canvas.documentView?.layer?.sublayers?.contains { host in
                host.sublayers?.contains { $0.sublayers?.contains { $0.name == "Loupe page preview" } == true } == true
            } == true
        }

        func show(_ index: Int) {
            reader.navigate(PDFRow(page: index, label: ""))
            reader.fitPage()
            window.displayIfNeeded()
        }

        func pixels(_ points: [CGPoint]) async -> [SIMD3<UInt8>] {
            guard let page = reader.canvas.currentPage else { fail("night page") }
            let windowPoints = points.map { reader.canvas.convert(reader.canvas.convert($0, from: page), to: nil) }
            window.displayIfNeeded()
            CATransaction.flush()
            try? await Task.sleep(for: .milliseconds(100))
            guard let captured = await nightPixels(windowPoints, windowNumber: window.windowNumber, size: window.frame.size)
            else { fail("WindowServer pixel samples") }
            return captured
        }

        func delta(_ lhs: [SIMD3<UInt8>], _ rhs: [SIMD3<UInt8>]) -> Int {
            zip(lhs, rhs).reduce(0) { maximum, pair in
                max(maximum, abs(Int(pair.0.x) - Int(pair.1.x)),
                    abs(Int(pair.0.y) - Int(pair.1.y)), abs(Int(pair.0.z) - Int(pair.1.z)))
            }
        }

        reader.canvas.displayMode = .singlePage
        show(0)
        let textPoints = [CGPoint(x: 525, y: 680), CGPoint(x: 130, y: 580), CGPoint(x: 226, y: 494)]
        let originalText = await pixels(textPoints)
        reader.setPaperColor(.dark)
        let darkText = await pixels(textPoints)
        print("night pixel baseline original", originalText, "dark", darkText)
        guard Int(originalText[0].x) - Int(darkText[0].x) >= 70,
              delta([originalText[2]], [darkText[2]]) <= 8 else { fail("legacy dark paper baseline") }

        show(1)
        let photoPoints = [CGPoint(x: 510, y: 680), CGPoint(x: 92, y: 325), CGPoint(x: 320, y: 350),
                           CGPoint(x: 412, y: 300)]
        let darkMixed = await pixels(photoPoints)
        reader.setPaperColor(.original)
        let originalMixed = await pixels(photoPoints)
        let transformedPhoto = delta(Array(originalMixed.dropFirst()), Array(darkMixed.dropFirst()))
        print("night pixel mixed original", originalMixed, "dark", darkMixed)
        guard transformedPhoto >= 20 else { fail("legacy dark changed grayscale photo by \(transformedPhoto)") }

        await makeVisibleKey(window, "protected PDF key at activation")
        measure(1, "protect photos") { reader.setPaperColor(.protected) }
        guard !filtered(reader) else { fail("protected mixed page inverted on activation") }
        guard reader.nightInspectionPendingForBench else { fail("first night inspection was not admitted") }
        reader.cancelNightInspection()
        await wait("night admission cancelled") { !reader.nightInspectionPendingForBench }
        guard reader.inspectedNightPageForBench(1) == nil else { fail("cancelled inspection delivered after losing admission") }

        reader.refreshPreviews()
        guard PDFNightProtection.runningForBench else { fail("night inspection did not reacquire admission") }
        PDFPreviews.pressure(.warning)
        await wait("memory pressure cancels classifier task") { !PDFNightProtection.runningForBench }
        guard reader.inspectedNightPageForBench(1) == nil, !filtered(reader) else { fail("pressure delivered a night result") }
        let start = ContinuousClock.now
        PDFPreviews.pressure(.normal)
        await wait("mixed page metadata") { reader.inspectedNightPageForBench(1) == .photo }
        print("night classifier admission cancelled and restored after memory pressure", start.duration(to: .now))
        let protectedMixed = await pixels(photoPoints)
        let photoDelta = delta(originalMixed, protectedMixed)
        guard photoDelta <= 3 else { fail("protected mixed page pixel delta \(photoDelta)") }
        print("mixed page original/unprotected photo delta", transformedPhoto, "protected delta", photoDelta)

        show(2)
        await wait("scan metadata") { reader.inspectedNightPageForBench(2) == .photo }
        guard !filtered(reader) else { fail("grayscale scan was inverted") }
        let scanPoints = [CGPoint(x: 110, y: 290), CGPoint(x: 440, y: 615)]
        let protectedScan = await pixels(scanPoints)
        reader.setPaperColor(.original)
        let originalScan = await pixels(scanPoints)
        guard delta(protectedScan, originalScan) <= 3 else { fail("protected scan pixels") }
        reader.setPaperColor(.protected)

        show(0)
        await wait("text page dark") { filtered(reader) && reader.inspectedNightPageForBench(0) == .plain }
        let protectedText = await pixels(textPoints)
        guard delta(darkText, protectedText) <= 3 else { fail("protected text changed dark-paper colors") }
        reader.refreshPreviews()
        await wait("protected text preview under tiles") { reader.hasPreview(0) && hasBacking() }
        let withBacking = await pixels(textPoints)
        reader.clearNightBackingForBench()
        guard !hasBacking(), filtered(reader) else { fail("native tiles retain the clip filter") }
        let withoutBacking = await pixels(textPoints)
        guard delta(withBacking, withoutBacking) <= 3 else { fail("preview and native tiles disagree on paper colors") }
        print("protected text backing/tile sample delta", delta(withBacking, withoutBacking))

        reader.canvas.displaysAsBook = false
        reader.perform(.toggleSpread)
        show(0)
        await wait("mixed spread visible") { reader.canvas.visiblePages.count == 2 }
        guard !filtered(reader) else { fail("dark filter leaked into mixed spread") }
        let spreadOriginal = await pixels(textPoints)
        guard delta(originalText, spreadOriginal) <= 3 else { fail("mixed spread text did not retain original paper") }
        reader.perform(.toggleSpread)
        show(3)
        await wait("vector page dark") { filtered(reader) && reader.inspectedNightPageForBench(3) == .plain }
        reader.setScale(reader.canvas.scaleFactor * 1.7)
        await wait("vector page dark after zoom") { filtered(reader) }
        reader.rotatePage()
        await wait("vector page dark after rotation") { filtered(reader) }
        window.setContentSize(NSSize(width: width * 0.83, height: height * 0.86))
        window.displayIfNeeded()
        await wait("vector page dark after resize") { filtered(reader) }

        show(4)
        await wait("form fallback") { reader.inspectedNightPageForBench(4) == .uncertain && !filtered(reader) }
        reader.suspendPreviews()
        await wait("protection suspends") { !reader.nightInspectionPendingForBench }
        reader.resumePreviews()
        show(0)
        await wait("text after resume") { filtered(reader) }

        let secondController = registry.makeController!()
        guard let secondWindow = secondController.window else { fail("second reader window") }
        let secondURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        do {
            try await Task.detached(priority: .utility) { try FileManager.default.copyItem(at: url, to: secondURL) }.value
        } catch { fail("second reader copy \(error)") }
        defer { try? FileManager.default.removeItem(at: secondURL) }
        let secondFrame = CGRect(x: visible.midX, y: visible.maxY - height, width: width, height: height)
        secondWindow.tabbingMode = .disallowed
        secondController.showWindow(nil)
        secondWindow.setFrame(secondFrame, display: true)
        secondController.bringToFront()
        secondController.open(secondURL)
        guard let second = secondController.pdfReader else { fail("second night reader") }
        await wait("second night document") { second.canvas.document != nil }
        await wait("both reader windows visible") {
            !window.frame.intersects(secondWindow.frame) && window.occlusionState.contains(.visible)
                && secondWindow.occlusionState.contains(.visible)
        }
        guard second.paperColor == .original, !filtered(second), filtered(reader) else {
            print("reader-local filter states", reader.paperColor, filtered(reader), window.occlusionState.rawValue,
                  second.paperColor, filtered(second), secondWindow.occlusionState.rawValue)
            fail("reader-local filter")
        }
        print("reader isolation states", reader.paperColor, filtered(reader), window.occlusionState.rawValue,
              second.paperColor, filtered(second), secondWindow.occlusionState.rawValue)
        second.setPaperColor(.dark)
        guard filtered(second), filtered(reader), reader.paperColor == .protected else { fail("independent reader modes") }
        secondWindow.close()
        controller.bringToFront()

        if let argument = CommandLine.arguments.firstIndex(of: "--night-photo"),
           CommandLine.arguments.count > argument + 1 {
            let photoURL = URL(fileURLWithPath: CommandLine.arguments[argument + 1])
            let photoController = registry.makeController!()
            guard let photoWindow = photoController.window else { fail("photo isolation window") }
            photoWindow.tabbingMode = .disallowed
            photoWindow.level = .floating
            photoWindow.collectionBehavior.insert(.canJoinAllSpaces)
            photoController.showWindow(nil)
            photoWindow.setFrame(secondFrame, display: true)
            let view = photoController.viewerView
            let presented = Mutex(false)
            let expected = photoURL.standardizedFileURL
            view.setPhotoTransitionBenchPresentation { frame, outcome in
                if frame.owner?.standardizedFileURL == expected, frame.visible,
                   case .presented(let at) = outcome, at > 0 {
                    presented.withLock { $0 = true }
                }
            }
            photoController.bringToFront()
            photoController.open(photoURL)
            await wait("photo beside PDF positively presented") { presented.withLock { $0 } }
            view.setPhotoTransitionBenchPresentation(nil)
            // Opening the photo can apply the window's initial geometry. Place it after the first real frame.
            photoWindow.setFrame(secondFrame, display: true)
            photoWindow.contentView?.layoutSubtreeIfNeeded()
            photoWindow.displayIfNeeded()
            controller.bringToFront()
            await makeVisibleKey(window, "PDF key with photo alongside")
            photoWindow.orderFrontRegardless()
            reader.setPaperColor(.original)
            print("PDF/photo frames and occlusion", window.frame, photoWindow.frame,
                  window.occlusionState.rawValue, photoWindow.occlusionState.rawValue, "photo bounds", view.bounds)
            await wait("PDF and photo side by side") {
                !window.frame.intersects(photoWindow.frame) && window.occlusionState.contains(.visible)
                    && photoWindow.occlusionState.contains(.visible) && view.bounds.width > 140
            }
            let offsets: [CGFloat] = [-70, 0, 70]
            let points = offsets.map { view.convert(CGPoint(x: view.bounds.midX + $0, y: view.bounds.midY), to: nil) }
            try? await Task.sleep(for: .milliseconds(150))
            guard let original = await nightPixels(points, windowNumber: photoWindow.windowNumber, size: photoWindow.frame.size)
            else { fail("unfiltered photo window capture at \(points)") }
            reader.setPaperColor(.protected)
            await wait("protected PDF beside photo") { filtered(reader) }
            guard let alongside = await nightPixels(points, windowNumber: photoWindow.windowNumber, size: photoWindow.frame.size),
                  delta(original, alongside) <= 3,
                  original.contains(where: { max($0.x, $0.y, $0.z) > 40 }) else { fail("photo window colors changed") }
            let signed = zip(original, alongside).map { before, after in
                SIMD3(Int(after.x) - Int(before.x), Int(after.y) - Int(before.y), Int(after.z) - Int(before.z))
            }
            print("photo window Original/Protect signed RGB deltas", signed, "max absolute", delta(original, alongside),
                  "PDF/photo occlusion", window.occlusionState.rawValue, photoWindow.occlusionState.rawValue)
            photoWindow.close()
        }

        let export = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let baseline = export.appendingPathComponent("original.png")
        let protected = export.appendingPathComponent("protected.png")
        do {
            try FileManager.default.createDirectory(at: export, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: export) }
            reader.setPaperColor(.original)
            try await PDFTools.shared.export(reader.source, pages: IndexSet(integer: 1), to: baseline, png: true)
            reader.setPaperColor(.protected)
            try await PDFTools.shared.export(reader.source, pages: IndexSet(integer: 1), to: protected, png: true)
            let samePixels = try await Task.detached(priority: .utility) {
                try Data(contentsOf: baseline) == Data(contentsOf: protected)
            }.value
            guard samePixels else { fail("protected mode affected PNG export") }
        } catch { fail("night export \(error)") }
        guard let state = try? JSONSerialization.jsonObject(with: Data(reader.savedView.dropFirst(4).utf8)) as? [String: Any],
              state["protectPhotos"] as? Bool == true,
              (state["extras"] as? [String: Any])?["night"] as? Bool == true else { fail("save protected mode") }
        let reopened = PDFReaderView(url: url, view: reader.savedView)
        guard reopened.paperColor == .protected else { fail("restore protected mode") }
        reopened.close()
        window.close()
        print("PDF night protection passed: text, ramp, grayscale, scan, mixed spread, Form, zoom, rotation, resize, suspension, second reader and export")
    }

    private static func nightPixels(_ points: [CGPoint], windowNumber: Int, size: CGSize) async -> [SIMD3<UInt8>]? {
        await Task.detached(priority: .utility) {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
            defer { try? FileManager.default.removeItem(at: url) }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-x", "-o", "-l", String(windowNumber), url.path]
            guard (try? process.run()) != nil else { return nil }
            process.waitUntilExit()
            guard process.terminationStatus == 0,
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  let color = CGColorSpace(name: CGColorSpace.sRGB),
                  size.width > 0, size.height > 0 else { return nil }
            let sx = CGFloat(image.width) / size.width, sy = CGFloat(image.height) / size.height
            var values: [SIMD3<UInt8>] = []
            for point in points {
                let x = floor(point.x * sx), y = CGFloat(image.height - 1) - floor(point.y * sy)
                guard x >= 0, y >= 0, x < CGFloat(image.width), y < CGFloat(image.height),
                      let pixel = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else { return nil }
                var bytes = [UInt8](repeating: 0, count: 4)
                let okay = bytes.withUnsafeMutableBytes { raw -> Bool in
                    guard let ctx = CGContext(data: raw.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                              bytesPerRow: 4, space: color,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
                    ctx.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                    return true
                }
                guard okay else { return nil }
                values.append(SIMD3(bytes[0], bytes[1], bytes[2]))
            }
            return values
        }.value
    }

    private static func checkScanMarginFit(_ url: URL, registry: WindowRegistry) async {
        let owner = registry.makeController!()
        guard let window = owner.window, let screen = NSScreen.main else { fail("scan margin window") }
        window.tabbingMode = .disallowed
        window.setContentSize(NSSize(width: 940, height: 690))
        owner.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        PDFPreviews.pressure(.warning)
        owner.open(url)
        guard let reader = owner.pdfReader else { fail("scan margin routing") }
        await waitFor("open scan fixture") { reader.canvas.document != nil && window.isKeyWindow }
        let canvas = reader.canvas
        guard let document = canvas.document, document.pageCount == 10,
              let controls = reader.subviews.compactMap({ $0 as? NSStackView }).first,
              let continuous = controls.arrangedSubviews.first(where: { $0.identifier?.rawValue == "Continuous" }) as? NSButton
        else { fail("mixed raster scan fixture") }
        if reader.twoPages { reader.perform(.toggleSpread) }
        if continuous.state == .on { continuous.performClick(nil) }
        if reader.ignoresMargins { reader.toggleTrim() }
        window.displayIfNeeded()
        print("scan margins display", screen.frame.size, "window", window.contentLayoutRect.size,
              "backing scale", window.backingScaleFactor)

        func show(_ index: Int) {
            guard let page = document.page(at: index) else { fail("scan fixture page \(index)") }
            canvas.go(to: page)
            window.displayIfNeeded()
            guard reader.pageIndex == index else { fail("scan turn to page \(index)") }
        }
        func warm(_ index: Int) async {
            let neighbors = max(0, index - 1)...min(document.pageCount - 1, index + 1)
            reader.refreshPreviews()
            await waitFor("margin samples around page \(index)") { neighbors.allSatisfy { reader.hasMarginSample($0) } }
        }
        func sameScale(_ lhs: CGFloat, _ rhs: CGFloat) -> Bool { abs(lhs - rhs) < 0.0001 }
        // Untrimmed PDFKit geometry can round the full page up by one document point.
        func sameFullPageFit(_ lhs: CGFloat, _ rhs: CGFloat) -> Bool { abs(lhs / rhs - 1) < 0.003 }

        show(1)
        reader.fitWidth()
        window.displayIfNeeded()
        let untrimmed = canvas.scaleFactor
        let paper = PDFMarginGuide.fullPage
        reader.toggleTrim()
        window.displayIfNeeded()
        let fullWidth = canvas.scaleFactor
        print("cold scan fit", fullWidth, "original", untrimmed)
        guard sameFullPageFit(untrimmed, fullWidth), reader.fittedMarginBounds(1) == paper else {
            fail("cold fit must use full crop")
        }
        PDFPreviews.pressure(.normal)
        let sampleStart = ContinuousClock.now
        await warm(1)
        print("cold scan sample availability", sampleStart.duration(to: .now))
        window.displayIfNeeded()
        guard sameScale(canvas.scaleFactor, fullWidth), reader.fittedMarginBounds(1) == paper else {
            fail("late sample changed cold fit")
        }
        measure(1, "explicit scan fit once samples are ready") { reader.fitWidth(); window.displayIfNeeded() }
        guard canvas.scaleFactor > fullWidth * 1.10,
              reader.fittedMarginBounds(1).contains(CGPoint(x: 45.0 / 436, y: 556.0 / 610)) else {
            fail("warm fit or lower footnote")
        }

        var forward: [Int: CGFloat] = [:]
        for index in 0..<document.pageCount {
            measure(1, "forward scan page \(index + 1)") { show(index) }
            await warm(index)
            measure(1, "scan fit page \(index + 1)") { reader.fitWidth(); window.displayIfNeeded() }
            forward[index] = canvas.scaleFactor
            let crop = reader.fittedMarginBounds(index)
            print("scan page", index + 1, "scale", canvas.scaleFactor, "crop", crop)
            if index == 0 || index == 6 {
                guard crop == paper else { fail("uncertain cover or sparse scan") }
            }
            if index == 3 {
                guard crop.contains(CGPoint(x: 432.0 / 436, y: 595.0 / 610)) else { fail("edge page number") }
            }
        }
        for pair in [(1, 2), (4, 5), (8, 9)] {
            let first = forward[pair.0]!, second = forward[pair.1]!
            guard abs(first / second - 1) < 0.04, min(first, second) > fullWidth * 1.10 else {
                fail("fit width changed between similar scans \(pair)")
            }
        }

        func turn(_ action: KeyAction, to index: Int, round: Int) {
            measure(round, "warm scan \(action == .next ? "next" : "previous") to page \(index + 1)") {
                guard reader.perform(action) else { fail("bound scan turn") }
                window.displayIfNeeded()
            }
            guard reader.pageIndex == index, reader.fitMode == .fitWidth, sameScale(canvas.scaleFactor, forward[index]!)
            else { fail("warm scan turn fit at page \(index + 1)") }
        }
        for index in (0..<(document.pageCount - 1)).reversed() { turn(.previous, to: index, round: 2) }
        for index in 1..<document.pageCount { turn(.next, to: index, round: 2) }

        PDFPreviews.pressure(.warning)
        guard !reader.hasPreview(reader.pageIndex), reader.hasMarginSample(reader.pageIndex) else {
            fail("raster eviction also evicted the margin guide")
        }
        for index in (0..<(document.pageCount - 1)).reversed() { turn(.previous, to: index, round: 3) }
        for index in 1..<document.pageCount { turn(.next, to: index, round: 3) }
        show(2)
        canvas.goBack(nil)
        window.displayIfNeeded()
        guard reader.pageIndex == 9, sameScale(canvas.scaleFactor, forward[9]!) else { fail("PDFKit Back after raster eviction") }

        show(8)
        reader.setScale(3)
        reader.pointer.pan(x: -10, y: 30)
        let center = CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY)
        let page = document.page(at: 8)!
        let anchor = canvas.convert(center, to: page)
        PDFPreviews.pressure(.normal)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        reader.resumePreviews()
        window.displayIfNeeded()
        guard reader.pageIndex == 8 else { fail("manual zoom changed the current scan") }
        await waitFor("backing after manual zoom") { reader.hasPreview(8) }
        let after = canvas.convert(center, to: page)
        guard sameScale(canvas.scaleFactor, 3), hypot(after.x - anchor.x, after.y - anchor.y) < 0.5 else {
            fail("late raster changed manual zoom or anchor")
        }

        reader.rotatePage()
        reader.fitWidth()
        let rotated = canvas.scaleFactor
        guard reader.fittedMarginBounds(8) == paper else { fail("reused the previous rotation's guide") }
        await warm(8)
        guard sameScale(canvas.scaleFactor, rotated), reader.fittedMarginBounds(8) == paper else {
            fail("late rotated guide changed fit")
        }
        reader.toggleTrim()
        guard !reader.ignoresMargins, sameFullPageFit(canvas.scaleFactor, rotated) else {
            fail("original fit when trim is off")
        }
        print("scan margin fit passed: cold and warm fits, ink, light and dark paper, rotation, raster eviction, Back, manual zoom")
        window.close()
    }

    /// Replays two real PDF windows with the neutral search fixtures.
    private static func checkSearchReturn(_ first: URL, _ second: URL, registry: WindowRegistry) async {
        let owners = [registry.makeController!(), registry.makeController!()]
        guard let screen = NSScreen.main else { fail("search return screen") }
        let visible = screen.visibleFrame
        let width = min(1000, floor(visible.width / 2))
        let height = min(700, visible.height)
        func window(_ index: Int) -> NSWindow { owners[index].window! }
        func show(_ index: Int) {
            owners[index].showWindow(nil)
            owners[index].bringToFront()
            window(index).orderFrontRegardless()
        }
        var readers: [PDFReaderView] = []
        var fields: [NSSearchField] = []
        var toggles: [NSButton] = []
        func searchControls(_ reader: PDFReaderView) -> (NSSearchField, NSButton) {
            guard let bar = reader.subviews.compactMap({ $0 as? NSStackView }).first,
                  let field = bar.arrangedSubviews.compactMap({ $0 as? NSSearchField }).first,
                  let toggle = bar.arrangedSubviews.first(where: { $0.identifier?.rawValue == "Continuous" }) as? NSButton
            else { fail("search return controls") }
            return (field, toggle)
        }
        for (index, url) in [first, second].enumerated() {
            let host = window(index)
            host.tabbingMode = .disallowed
            host.setFrame(CGRect(x: visible.minX + CGFloat(index) * width, y: visible.maxY - height,
                                 width: width, height: height), display: false)
            show(index)
            owners[index].open(url)
            guard let reader = owners[index].pdfReader else { fail("search return routing") }
            await waitFor("search return PDF open") { reader.canvas.document != nil }
            host.displayIfNeeded()
            let (field, toggle) = searchControls(reader)
            readers.append(reader)
            fields.append(field)
            toggles.append(toggle)
        }
        print("search return display", screen.frame.size, "initial width", width, "height", height)

        let samples: [(scale: CGFloat?, spread: Bool, paged: Bool, width: CGFloat, panel: Bool, rotate: Bool)] = [
            (1.75, false, false, 840, false, false), (3, true, false, 800, true, false),
            (3, true, true, 320, false, false), (3, false, false, 320, true, false),
            (nil, false, false, 320, true, false), (nil, false, false, 320, false, true)
        ]
        let terms = [("page 3, line 1.", "page 3, line 2."), ("page 3, line 3.", "page 3, line 4.")]
        let controlLine = "line 13."
        let absent = "neutral-fixture-no-match-18431"
        func submit(_ term: String, in index: Int) {
            let field = fields[index]
            field.stringValue = term
            guard field.sendAction(field.action, to: field.target) else { fail("search field action") }
        }
        func center(_ canvas: PDFView) -> CGPoint { CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY) }
        func visibleReadingArea(_ reader: PDFReaderView) -> CGRect {
            let canvas = reader.canvas
            guard !reader.navigation.isHidden, reader.navigation.layer?.animation(forKey: "hiding") == nil else { return canvas.bounds }
            let panel = canvas.convert(reader.navigation.bounds, from: reader.navigation).intersection(canvas.bounds)
            guard !panel.isEmpty else { return canvas.bounds }
            return canvas.bounds.divided(atDistance: panel.maxX - canvas.bounds.minX, from: .minXEdge).remainder
        }
        func key(_ type: NSEvent.EventType, _ code: UInt16, _ characters: String, in window: NSWindow) -> NSEvent {
            NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        }
        func menuHas(_ title: String, in index: Int) -> Bool {
            fields[index].searchMenuTemplate?.item(withTitle: title) != nil
        }
        func menuAction(_ title: String, in index: Int) {
            guard let item = fields[index].searchMenuTemplate?.item(withTitle: title), let action = item.action,
                  NSApp.sendAction(action, to: item.target, from: item) else { fail("recent item action") }
        }

        for (offset, sample) in samples.enumerated() {
            let round = offset + 1
            var origins: [(page: PDFPage, point: CGPoint, line: CGRect, mode: PDFDisplayMode)] = []
            for index in readers.indices {
                show(index)
                let host = window(index), reader = readers[index], canvas = reader.canvas
                let doc = canvas.document!
                guard let page = doc.page(at: 0), let text = page.string else { fail("search return fixture") }
                let range = (text as NSString).range(of: controlLine)
                guard range.location != NSNotFound, let selection = page.selection(for: range) else { fail("control line fixture") }
                let line = selection.bounds(for: page)
                host.setContentSize(NSSize(width: width, height: height - 32))
                if reader.twoPages != sample.spread { reader.perform(.toggleSpread) }
                if canvas.displaysRTL != sample.spread { reader.toggleRTL() }
                if canvas.displaysAsBook { reader.perform(.shiftSpread) }
                if (toggles[index].state == .off) != sample.paged { toggles[index].performClick(nil) }
                if sample.panel { reader.showNavigation(.bookmarks) }
                else if !reader.navigation.isHidden { reader.toggleSidebar() }
                canvas.go(to: page)
                if sample.rotate { reader.rotatePage() }
                if let scale = sample.scale { reader.setScale(scale) }
                else {
                    if !reader.ignoresMargins { reader.toggleTrim() }
                    reader.fitWidth()
                }
                host.displayIfNeeded()
                if !sample.panel { await waitFor("initial sidebar hidden") { reader.navigation.isHidden } }
                let projected = canvas.convert(CGPoint(x: line.midX, y: line.midY), from: page)
                let mid = center(canvas)
                reader.pointer.pan(x: mid.x - projected.x, y: mid.y - projected.y)
                host.displayIfNeeded()
                guard canvas.page(for: center(canvas), nearest: true) === page,
                      canvas.bounds.intersects(canvas.convert(line, from: page)) else { fail("initial control line round \(round)") }
                let point = canvas.convert(center(canvas), to: page)
                origins.append((page, point, line, canvas.displayMode))
                let firstTerm = terms[index].0
                let otherTerm = terms[1 - index].0
                reader.dismissNavigationProgress()
                let start = ContinuousClock.now
                measure(round, "find PDF \(index + 1)") { submit(firstTerm, in: index) }
                await waitFor("first match before return") { canvas.currentSelection?.string == firstTerm }
                if round == 1 {
                    guard let scrubber = reader.subviews.first(where: { $0 is PDFScrubber }), !scrubber.isHidden
                    else { fail("cross-page search match did not reveal the scrubber") }
                }
                print(round, "first visible match PDF", index + 1, start.duration(to: .now))
                guard reader.canReturnToReading, menuHas(firstTerm, in: index), !menuHas(otherTerm, in: index) else {
                    fail("per-document recent entries")
                }
                if index == 0 {
                    submit(absent, in: 0)
                    try? await Task.sleep(for: .milliseconds(15))
                    host.orderOut(nil)
                    await waitFor("first PDF hidden with pending search") { !host.occlusionState.contains(.visible) }
                }
            }

            for index in readers.indices.reversed() {
                show(index)
                let host = window(index), reader = readers[index], canvas = reader.canvas
                let field = fields[index], origin = origins[index]
                await waitFor("PDF revealed") { host.occlusionState.contains(.visible) }
                let (firstTerm, term) = terms[index]
                guard menuHas(absent, in: index) == (index == 0) else { fail("recent ownership after switching") }
                submit(term, in: index)
                await waitFor("second query match") { canvas.currentSelection?.string == term }
                if index == 0 {
                    menuAction(firstTerm, in: index)
                    await waitFor("recent search match") { canvas.currentSelection?.string == firstTerm }
                } else {
                    let selection = canvas.currentSelection
                    submit(term.uppercased(), in: index)
                    await waitFor("repeated match") { canvas.currentSelection?.string == term && canvas.currentSelection !== selection }
                }
                await waitFor("results are published") { !reader.navigation.results.isEmpty }
                let table = reader.navigation.table
                table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
                guard let action = table.action, NSApp.sendAction(action, to: table.target, from: table) else {
                    fail("select search result")
                }
                if index == 1 {
                    guard menuHas(term.uppercased(), in: index), !menuHas(term, in: index) else { fail("case-insensitive recents") }
                    menuAction("Clear Recent Searches", in: index)
                    guard !menuHas(term.uppercased(), in: index), menuHas("No Recent Searches", in: index) else { fail("clear recents") }
                }
                field.selectText(nil)
                let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: host.windowNumber, context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}",
                    isARepeat: false, keyCode: 53)!
                guard field.currentEditor() != nil, reader.handle(escape), field.currentEditor() == nil,
                      reader.canReturnToReading else { fail("Escape leaves reading return available") }
                // A manual move and changed presentation do not replace the first reading point.
                reader.pointer.pan(x: 0, y: 120)
                reader.setScale(1.35)
                if round == 3 { reader.perform(.toggleSpread); reader.toggleRTL() }
                guard let button = reader.navigation.subviews.compactMap({ $0 as? NSButton })
                    .first(where: { $0.title == "Return to Reading" && !$0.isHidden }), let action = button.action
                else { fail("Results return button") }
                host.setContentSize(NSSize(width: min(sample.width, width), height: height - 32))
                host.displayIfNeeded()
                submit(term, in: index)
                if round == 1 {
                    guard host.makeFirstResponder(button), host.firstResponder === button else { fail("focus Results return button") }
                    let savedDefault = host.defaultButtonCell
                    defer { host.defaultButtonCell = savedDefault }
                    let useReturn = index == 1
                    if useReturn { host.defaultButtonCell = button.cell as? NSButtonCell }
                    let activation: (UInt16, String) = useReturn ? (36, "\r") : (49, " ")
                    host.postEvent(key(.keyUp, activation.0, activation.1, in: host), atStart: true)
                    host.sendEvent(key(.keyDown, activation.0, activation.1, in: host))
                    guard !reader.canReturnToReading, owners[index].pdfReader === reader else {
                        fail("keyboard activates the focused Results return button")
                    }
                    print("Results return keyboard", useReturn ? "Return" : "Space")
                    host.displayIfNeeded()
                } else {
                    measure(round, "return PDF \(index + 1)") {
                        guard NSApp.sendAction(action, to: button.target, from: button) else { fail("Results return action") }
                        host.displayIfNeeded()
                    }
                }
                guard !reader.canReturnToReading, canvas.currentSelection == nil, reader.navigation.results.isEmpty else {
                    fail("return did not stop search")
                }
                func readingPoint() -> CGPoint {
                    let viewport = visibleReadingArea(reader)
                    return canvas.convert(CGPoint(x: viewport.midX, y: viewport.midY), to: origin.page)
                }
                let immediate = readingPoint()
                try? await Task.sleep(for: .milliseconds(180))
                let restored = readingPoint()
                let lineVisible = visibleReadingArea(reader).contains(canvas.convert(origin.line, from: origin.page))
                let parksSidebar = sample.panel && sample.scale == nil && sample.width < 540
                let dx = abs(restored.x - origin.point.x), dy = abs(restored.y - origin.point.y)
                let pixelTolerance = 1.001 / host.backingScaleFactor
                let drift = hypot(restored.x - immediate.x, restored.y - immediate.y) * canvas.scaleFactor
                print(round, "anchor PDF", index + 1, "width", canvas.bounds.width, "error", dx, dy, "line visible", lineVisible)
                guard canvas.visiblePages.contains(origin.page), lineVisible,
                      canvas.displayMode == origin.mode, canvas.displaysRTL == sample.spread,
                      canvas.currentSelection == nil, reader.navigation.results.isEmpty, drift <= pixelTolerance,
                      reader.navigation.isHidden == (!sample.panel || parksSidebar) else { fail("search return state round \(round)") }
                if sample.panel, reader.navigation.mode != .bookmarks { fail("return did not restore the sidebar mode") }
                if let scale = sample.scale {
                    guard abs(canvas.scaleFactor - scale) < 0.001, reader.fitMode == nil, dx < 2, dy < 2 else {
                        fail("manual-scale anchor round \(round)")
                    }
                } else {
                    guard reader.fitMode == .fitWidth,
                          let clip = canvas.documentView?.enclosingScrollView?.contentView else { fail("returned Fit Width") }
                    let point = clip.convert(canvas.convert(origin.point, from: origin.page), from: canvas)
                    let middle = clip.convert(center(canvas), from: canvas)
                    // A first page can fit completely after shrinking. Allow clip constraints and backing-pixel rounding.
                    let proposed = clip.bounds.offsetBy(dx: 0, dy: point.y - middle.y)
                    let residual = abs(clip.constrainBoundsRect(proposed).minY - clip.bounds.minY) * canvas.scaleFactor
                    guard residual <= pixelTolerance else { fail("Fit Width missed a reachable reading point") }
                    print(round, "Fit Width residual PDF", index + 1, residual * host.backingScaleFactor, "backing px")
                }
                if parksSidebar {
                    host.setContentSize(NSSize(width: width, height: height - 32))
                    host.displayIfNeeded()
                    guard !reader.navigation.isHidden, reader.navigation.mode == .bookmarks,
                          !reader.navigation.frame.intersects(reader.canvas.frame) else { fail("parked sidebar returns pinned") }
                    host.setContentSize(NSSize(width: 320, height: height - 32))
                    host.displayIfNeeded()
                    await waitFor("docked sidebar parks again on resize") { reader.navigation.isHidden }
                    let saved = owners[index].sessionTab()
                    owners[index].showHome(tab: .folders)
                    owners[index].restore(.open(saved))
                    // Home can impose a wider minimum before the new PDF mounts.
                    let compact = CGRect(origin: host.contentRect(forFrameRect: host.frame).origin,
                                         size: NSSize(width: 320, height: height - 32))
                    host.setFrame(host.frameRect(forContentRect: compact), display: true)
                    await waitFor("compact session PDF opened") { owners[index].pdfReader?.canvas.document != nil }
                    guard let reopened = owners[index].pdfReader, let page = reopened.canvas.document?.page(at: 0),
                          abs(reopened.canvas.bounds.width - 320) < 1,
                          reopened.navigation.isHidden, reopened.fitMode == .fitWidth,
                          visibleReadingArea(reopened).contains(reopened.canvas.convert(origin.line, from: page))
                    else { fail("compact session pin does not cover the restored line") }
                    print("compact PDF session restore", reopened.canvas.bounds.width, "pt with visible line")
                    host.setContentSize(NSSize(width: width, height: height - 32))
                    host.displayIfNeeded()
                    guard !reopened.navigation.isHidden, reopened.navigation.mode == .pages,
                          !reopened.navigation.frame.intersects(reopened.canvas.frame)
                    else { fail("session sidebar preference restores Pages when there is room") }
                    host.setContentSize(NSSize(width: 320, height: height - 32))
                    host.displayIfNeeded()
                    await waitFor("restored docked sidebar parks again on resize") { reopened.navigation.isHidden }
                    reopened.toggleSidebar()
                    guard !reopened.navigation.isHidden, reopened.navigation.mode == .pages else { fail("explicit sidebar show") }
                    reopened.toggleSidebar()
                    await waitFor("explicit sidebar hide") { reopened.navigation.isHidden }
                    host.setContentSize(NSSize(width: width, height: height - 32))
                    host.displayIfNeeded()
                    guard reopened.navigation.isHidden else { fail("explicit sidebar hide cancels pin preference") }
                    readers[index] = reopened
                    (fields[index], toggles[index]) = searchControls(reopened)
                }
                if round == 1 {
                    guard reader.followHistory(forward: false), reader.followHistory(forward: true),
                          canvas.visiblePages.contains(origin.page) else { fail("PDF Back and Forward after return") }
                }
                // Repeated finds must not persist either the terms or the return context.
                guard !reader.savedView.contains(firstTerm), !reader.savedView.contains(term),
                      !reader.savedView.contains(absent) else { fail("query entered view state") }
                if !parksSidebar { menuAction("Clear Recent Searches", in: index) }
            }
        }
        for index in readers.indices {
            let old = readers[index], owner = owners[index]
            show(index)
            window(index).setContentSize(NSSize(width: width, height: height - 32))
            guard let page = old.canvas.document?.page(at: 1) else { fail("session PDF fixture") }
            old.setScale(2)
            old.canvas.go(to: page)
            window(index).displayIfNeeded()
            guard old.pageIndex == 1 else { fail("session PDF starting page") }
            let saved = owner.sessionTab()
            old.fitPage()
            old.canvas.goToLastPage(nil)
            submit(absent, in: index)
            owner.showHome(tab: .folders)
            guard old.canvas.document == nil, !old.canReturnToReading, !menuHas(absent, in: index) else { fail("closed search owner") }
            owner.restore(.open(saved))
            await waitFor("session PDF opened") { owner.pdfReader?.canvas.document != nil }
            guard let restored = owner.pdfReader, restored !== old, restored.pageIndex == 1,
                  abs(restored.canvas.scaleFactor - 2) < 0.001, restored.fitMode == nil,
                  !restored.canReturnToReading else { fail("session PDF view priority") }
            owner.showHome(tab: .folders)
            owner.restore(.open(.file(path: old.url.path, view: "pdf:1")))
            await waitFor("legacy PDF opened") { owner.pdfReader?.canvas.document != nil }
            guard owner.pdfReader?.pageIndex == 1 else { fail("legacy PDF page") }
            window(index).close()
        }
        print("search return passed in two PDF windows, including Escape, recents and session restore")
    }

    /// Uses the normal registry open route to put an unopened PDF in a fresh native tab group.
    private static func checkNativeTabSearchReturn(_ long: URL, _ short: URL, registry: WindowRegistry) async {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        registry.onTabOverviewVisibilityChange = { $0.setTabOverviewVisible($1) }
        registry.tabOverviewSources = { $0.tabOverviewSources(rank: $1) }
        let first = registry.makeController!()
        guard let firstWindow = first.window else { fail("missing first PDF tab window") }
        firstWindow.tabbingMode = .disallowed
        firstWindow.setContentSize(NSSize(width: 1000, height: 700))
        firstWindow.center()
        first.showWindow(nil)
        firstWindow.tabbingMode = .preferred
        first.bringToFront()
        first.open(long)
        await waitFor("first PDF tab opens and is visible") {
            first.pdfReader?.canvas.document != nil && firstWindow.occlusionState.contains(.visible)
        }
        guard let firstReader = first.pdfReader else { fail("missing first PDF tab reader") }

        func searchField(_ reader: PDFReaderView) -> NSSearchField {
            guard let bar = reader.subviews.compactMap({ $0 as? NSStackView }).first,
                  let field = bar.arrangedSubviews.compactMap({ $0 as? NSSearchField }).first
            else { fail("missing PDF tab search field") }
            return field
        }
        func find(_ term: String, in field: NSSearchField) {
            field.stringValue = term
            guard field.sendAction(field.action, to: field.target) else { fail("PDF tab search action") }
        }
        func hasRecent(_ term: String, in field: NSSearchField) -> Bool {
            field.searchMenuTemplate?.item(withTitle: term) != nil
        }

        let firstField = searchField(firstReader)
        let absent = "neutral-tab-search-with-no-match"
        let secondTerm = "page 3, line 1."
        find(absent, in: firstField)
        guard firstReader.canReturnToReading else { fail("first tab cannot start searching") }

        registry.open(.file(short), force: .tab, from: first)
        await waitFor("short PDF opened in selected native tab") {
            guard let group = firstWindow.tabGroup, group.windows.count == 2,
                  let selected = group.selectedWindow, selected !== firstWindow else { return false }
            return registry.controllers.contains {
                $0.window === selected && $0.pdfReader?.canvas.document != nil && selected.occlusionState.contains(.visible)
            }
        }
        guard let secondWindow = firstWindow.tabGroup?.selectedWindow, secondWindow !== firstWindow,
              let second = registry.controllers.first(where: { $0.window === secondWindow }),
              let secondReader = second.pdfReader, let secondOrigin = secondReader.canvas.currentPage else {
            fail("missing short PDF tab")
        }
        func anchor(_ canvas: PDFView, on page: PDFPage) -> CGPoint {
            canvas.convert(CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), to: page)
        }
        let secondStart = anchor(secondReader.canvas, on: secondOrigin)
        let secondField = searchField(secondReader)
        find(secondTerm, in: secondField)
        await waitFor("short tab's first search match") { secondReader.canvas.currentSelection?.string == secondTerm }
        guard !hasRecent(absent, in: secondField), !hasRecent(secondTerm, in: firstField) else {
            fail("PDF tabs shared query history")
        }

        first.bringToFront()
        await waitFor("long PDF tab returned to front") {
            firstWindow.tabGroup?.selectedWindow === firstWindow && firstWindow.occlusionState.contains(.visible)
        }
        guard firstReader.canReturnToReading && hasRecent(absent, in: firstField) else { fail("first tab lost its return") }
        find(absent + "-again", in: firstField)
        registry.showTabOverview(in: firstWindow)
        guard registry.canCloseFocusedTabInOverview(in: firstWindow) == true,
              registry.closeFocusedTabInOverview(in: firstWindow) else { fail("close searching PDF in overview") }
        await waitFor("closed PDF retired and remaining tab visible") {
            !registry.hasViewer(first) && firstReader.canvas.document == nil && secondWindow.occlusionState.contains(.visible)
        }
        try? await Task.sleep(for: .milliseconds(50))
        guard firstReader.navigation.results.isEmpty, !firstReader.canReturnToReading,
              !hasRecent(absent, in: firstField), secondReader.canReturnToReading, hasRecent(secondTerm, in: secondField) else {
            fail("close affected the wrong search owner")
        }
        secondReader.returnToReading()
        let restored = anchor(secondReader.canvas, on: secondOrigin)
        guard secondReader.canvas.visiblePages.contains(secondOrigin), !secondReader.canReturnToReading,
              hypot(secondStart.x - restored.x, secondStart.y - restored.y) < 2 else {
            fail("remaining PDF tab lost its reading point")
        }
        secondWindow.close()
        print("search return and close during search passed in a native PDF tab group")
    }

    private static func checkSearchContinuation(_ url: URL, registry: WindowRegistry) async {
        let control = registry.makeController!()
        guard let window = control.window, let visible = NSScreen.main?.visibleFrame else { fail("continuation window") }
        let width = min(1000, floor(visible.width / 2))
        let height = min(700, visible.height)
        window.tabbingMode = .disallowed
        window.setFrame(CGRect(x: visible.minX, y: visible.maxY - height, width: width, height: height), display: false)
        func showWindow() {
            control.showWindow(nil)
            control.bringToFront()
            window.orderFrontRegardless()
            window.displayIfNeeded()
        }
        showWindow()
        await waitFor("initial visible PDF window") { window.occlusionState.contains(.visible) }
        control.open(url)
        guard let reader = control.pdfReader else { fail("continuation PDF routing") }
        await waitFor("continuation PDF open") { reader.canvas.document != nil }
        window.displayIfNeeded()
        guard let bar = reader.subviews.compactMap({ $0 as? NSStackView }).first,
              let field = bar.arrangedSubviews.compactMap({ $0 as? NSSearchField }).first else { fail("find field") }
        reader.showNavigation(.results)
        field.stringValue = "needle"
        field.sendAction(field.action, to: field.target)
        await waitFor("first 10,000 rows") {
            reader.navigation.results.count == 10_000 && reader.navigation.nextResults != nil
        }
        guard let first = reader.navigation.results.first,
              let last = reader.navigation.results.last, let end = last.range else { fail("first result batch") }
        func originalBatchIsVisible() -> Bool {
            let navigation = reader.navigation
            return navigation.results.count == 10_000 && navigation.results.first?.page == first.page
                && navigation.results.first?.range == first.range && navigation.results.last?.range == end
                && navigation.nextResults != nil
        }

        field.selectText(nil)
        guard field.currentEditor() != nil, let escape = NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53),
            reader.handle(escape), originalBatchIsVisible() else { fail("Escape discarded the result batch") }

        let selection = reader.canvas.currentSelection
        field.sendAction(field.action, to: field.target)
        await waitFor("find same query after Escape") {
            reader.canvas.currentSelection != nil && reader.canvas.currentSelection !== selection
        }
        guard originalBatchIsVisible() else { fail("Find replaced the published result batch") }

        window.orderOut(nil)
        await waitFor("PDF window hidden") { !window.occlusionState.contains(.visible) }
        guard originalBatchIsVisible() else { fail("hiding discarded the result batch") }
        showWindow()
        await waitFor("PDF window visible") { window.occlusionState.contains(.visible) }
        guard originalBatchIsVisible() else { fail("revealing changed the result batch") }

        reader.navigation.nextResults?()
        await waitFor("continued result batch") {
            reader.navigation.results.count == 1 && reader.navigation.nextResults == nil
        }
        guard let only = reader.navigation.results.first, let range = only.range,
              only.page == last.page, range.location > end.location else { fail("first omitted match") }
        print("search continuation passed: Escape, same-term Find, hide, reveal, row 10,001")
        window.close()
    }

    private static func waitFor(_ description: String, until ready: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(15)
        while !ready() {
            guard ContinuousClock.now < deadline else { fail(description) }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private static func checkSearchContention(long: URL, short: URL, registry: WindowRegistry) async {
        let control = registry.makeController!()
        let other = registry.makeController!()
        guard let screen = NSScreen.main, let firstWindow = control.window, let secondWindow = other.window else {
            fail("two-window search setup")
        }
        let visible = screen.visibleFrame
        let width = min(1000, floor(visible.width / 2))
        let height = min(700, visible.height)
        func showWindow(_ owner: ViewerWindowController, _ window: NSWindow, column: Int) {
            window.tabbingMode = .disallowed
            window.setFrame(CGRect(x: visible.minX + Double(column) * width, y: visible.maxY - height,
                                   width: width, height: height), display: false)
            owner.showWindow(nil)
            owner.bringToFront()
            window.orderFrontRegardless()
        }
        func bothVisible() -> Bool {
            firstWindow.occlusionState.contains(.visible) && secondWindow.occlusionState.contains(.visible)
        }
        print("search contention pid", ProcessInfo.processInfo.processIdentifier)
        for round in 1...4 {
            showWindow(control, firstWindow, column: 0)
            showWindow(other, secondWindow, column: 1)
            await waitFor("two visible PDF windows") { bothVisible() }
            if round == 1 { print("search contention window frames", firstWindow.frame, secondWindow.frame) }
            control.open(long)
            guard let reader = control.pdfReader else { fail("long PDF routing") }
            let deadline = ContinuousClock.now + .seconds(60)
            while reader.canvas.document == nil {
                guard ContinuousClock.now < deadline else { fail("long PDF open") }
                try? await Task.sleep(for: .milliseconds(5))
            }
            firstWindow.displayIfNeeded()
            if !firstWindow.occlusionState.contains(.visible) { showWindow(control, firstWindow, column: 0) }
            if !secondWindow.occlusionState.contains(.visible) { showWindow(other, secondWindow, column: 1) }
            await waitFor("visible long PDF before Find") { bothVisible() }
            guard let toolbar = reader.subviews.compactMap({ $0 as? NSStackView }).first,
                  let field = toolbar.arrangedSubviews.compactMap({ $0 as? NSSearchField }).first else {
                fail("visible search windows")
            }
            field.stringValue = "LOUPE-Zero-Matches-9834853"
            field.sendAction(field.action, to: field.target)
            // Submit the competing open after Find has entered its worker.
            try? await Task.sleep(for: .milliseconds(15))
            let started = ContinuousClock.now
            let cpuStart = cpu()
            other.open(short)
            let openActionCPU = (cpu() - cpuStart) * 1000
            guard let second = other.pdfReader else { fail("short PDF routing") }
            var opened: Duration?
            var match: Duration?
            var list: Duration?
            var searchFinished: Duration?
            var shortTerm = ""
            repeat {
                if opened == nil, let document = second.canvas.document {
                    if !secondWindow.occlusionState.contains(.visible) { showWindow(other, secondWindow, column: 1) }
                    await waitFor("visible short PDF before Find") { bothVisible() }
                    secondWindow.displayIfNeeded()
                    opened = started.duration(to: .now)
                    guard let secondToolbar = second.subviews.compactMap({ $0 as? NSStackView }).first,
                          let secondField = secondToolbar.arrangedSubviews.compactMap({ $0 as? NSSearchField }).first,
                          let term = document.page(at: 0)?.string?.split(whereSeparator: { !$0.isLetter })
                            .first(where: { $0.count > 3 }) else { fail("short PDF search fixture") }
                    shortTerm = String(term)
                    secondField.stringValue = shortTerm
                    secondField.sendAction(secondField.action, to: secondField.target)
                }
                if match == nil, second.canvas.currentSelection?.string?.lowercased() == shortTerm.lowercased(),
                   !shortTerm.isEmpty {
                    match = started.duration(to: .now)
                }
                if list == nil, let result = second.navigation.results.first,
                   result.label.lowercased().contains(shortTerm.lowercased()) {
                    list = started.duration(to: .now)
                }
                if searchFinished == nil, toolbar.arrangedSubviews.compactMap({ $0 as? NSTextField })
                    .contains(where: { !$0.isHidden && $0.stringValue == "No matches" }) {
                    searchFinished = started.duration(to: .now)
                }
                guard ContinuousClock.now < deadline else {
                    fail("contention round \(round) open=\(opened != nil), match=\(match != nil), "
                        + "list=\(list != nil), miss=\(searchFinished != nil), visible=\(firstWindow.occlusionState.contains(.visible))/"
                        + "\(secondWindow.occlusionState.contains(.visible))")
                }
                try? await Task.sleep(for: .milliseconds(5))
            } while opened == nil || match == nil || list == nil || searchFinished == nil
            print("search contention round", round, "pages", reader.canvas.document?.pageCount ?? 0,
                  "short open", opened!, "short match", match!, "short list", list!,
                  "missing search", searchFinished!, "open action CPU ms", openActionCPU)
            guard opened! < searchFinished!, match! < searchFinished!, list! < searchFinished! else {
                fail("short PDF work waited for the other window's search")
            }

            // Close the owner while a fresh missing search has been submitted.
            field.stringValue = "LOUPE-Zero-Matches-Second-9834853"
            field.sendAction(field.action, to: field.target)
            control.showHome(tab: .folders)
            guard control.pdfReader == nil, reader.canvas.document == nil,
                  reader.navigation.results.isEmpty else { fail("search owner release") }
            try? await Task.sleep(for: .milliseconds(30))
            guard reader.canvas.currentSelection == nil, reader.navigation.results.isEmpty else {
                fail("late search answer after close")
            }
            other.showHome(tab: .folders)
        }
        firstWindow.close()
        secondWindow.close()
    }

    /// An in-memory link keeps the workload independent of the source file's annotations.
    private static func checkLink(_ reader: PDFReaderView, window: NSWindow) async {
        let canvas = reader.canvas
        guard let doc = canvas.document, let first = doc.page(at: 0), let target = doc.page(at: doc.pageCount / 2)
        else { fail("link fixture") }
        reader.perform(.first)
        window.displayIfNeeded()
        let box = first.bounds(for: .cropBox)
        let rect = CGRect(x: box.midX - 40, y: box.midY - 12, width: 80, height: 24)
        let link = PDFAnnotation(bounds: rect, forType: .link, withProperties: nil)
        let destination = target.bounds(for: .cropBox)
        link.action = PDFActionGoTo(destination: PDFDestination(page: target, at: CGPoint(x: destination.minX, y: destination.maxY)))
        first.addAnnotation(link)
        defer { first.removeAnnotation(link) }
        let center = canvas.convert(CGPoint(x: rect.midX, y: rect.midY), from: first)
        let location = canvas.convert(center, to: nil)
        let start = ProcessInfo.processInfo.systemUptime
        func event(_ type: NSEvent.EventType, _ offset: Double, _ dt: Double) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: CGPoint(x: location.x + offset, y: location.y), modifierFlags: [],
                timestamp: start + dt, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        guard reader.handle(event(.leftMouseDown, 0, 0)) else { fail("link press not handled by reader") }
        window.sendEvent(event(.leftMouseDragged, 10, 0.02))
        window.sendEvent(event(.leftMouseUp, 10, 0.04))
        guard reader.pageIndex == 0 else { fail("drag activated link") }
        window.sendEvent(event(.leftMouseDown, 0, 0.08))
        window.sendEvent(event(.leftMouseUp, 1, 0.12))
        window.displayIfNeeded()
        guard reader.pageIndex == doc.pageCount / 2 else { fail("internal link landed on \(reader.pageIndex)") }
        guard canvas.canGoBack else { fail("missing back history") }
        guard let toolbar = reader.subviews.compactMap({ $0 as? NSStackView }).first,
              let history = toolbar.arrangedSubviews.first(where: { $0.identifier?.rawValue == "Reading history" })
                as? NSSegmentedControl else { fail("history buttons") }
        func historyStep(_ i: Int) async {
            guard history.isEnabled(forSegment: i) else { fail("disabled history") }
            let point = history.convert(CGPoint(x: history.bounds.width * (i == 0 ? 0.25 : 0.75),
                                                y: history.bounds.midY), to: nil)
            func press(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            }
            window.postEvent(press(.leftMouseUp), atStart: true)
            window.sendEvent(press(.leftMouseDown))
            let deadline = ContinuousClock.now + .seconds(1)
            let expected = i == 0 ? 0 : doc.pageCount / 2
            while reader.pageIndex != expected && ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        await historyStep(0)
        guard reader.pageIndex == 0 else { fail("link back") }
        await historyStep(1)
        guard reader.pageIndex == doc.pageCount / 2 else { fail("link forward") }
        await historyStep(0)
        guard reader.pageIndex == 0 else { fail("second back") }
        print("PDF link, drag and back passed")

        // Also exercise a saved internal destination when the document has a linked contents page.
        for index in 0..<min(doc.pageCount, 6) {
            guard let page = doc.page(at: index) else { continue }
            for item in page.annotations where item !== link && item.type == "Link" {
                guard let destination = (item.action as? PDFActionGoTo)?.destination ?? item.destination,
                      let target = destination.page, target !== page else { continue }
                canvas.go(to: page)
                window.displayIfNeeded()
                let p = CGPoint(x: item.bounds.midX, y: item.bounds.midY)
                let point = canvas.convert(p, from: page)
                guard canvas.bounds.contains(point), page.annotation(at: p) === item else { continue }
                let location = canvas.convert(point, to: nil)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let click = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                    guard reader.handle(click) else { fail("embedded link input") }
                }
                guard canvas.visiblePages.contains(target) else { fail("embedded destination") }
                print("Embedded link passed", index + 1, "to", doc.index(for: target) + 1)
                reader.perform(.first)
                return
            }
        }
    }

    private static func checkLinkPreviews(_ url: URL, registry: WindowRegistry, recent: RecentStore) async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("loupe-link-preview-\(UUID())")
        let fixture = folder.appendingPathComponent("Reader Sample.pdf")
        let moved = folder.appendingPathComponent("Moved Sample.pdf")
        func onDisk(_ body: @escaping @Sendable () throws -> Void) async {
            let result: Result<Void, Error> = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async { continuation.resume(returning: Result(catching: body)) }
            }
            if case .failure(let error) = result { fail("preview fixture: \(error)") }
        }
        await onDisk {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try FileManager.default.copyItem(at: url, to: fixture)
        }
        let defaults = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        func disablePreviews(_ value: Bool) {
            var prefs = defaults
            prefs["PDFDisableLinkPreviews"] = value
            UserDefaults.standard.setVolatileDomain(prefs, forName: UserDefaults.argumentDomain)
        }
        disablePreviews(false)
        defer { UserDefaults.standard.setVolatileDomain(defaults, forName: UserDefaults.argumentDomain) }
        registry.onTabOverviewVisibilityChange = { $0.setTabOverviewVisible($1) }
        let controller = registry.makeController!()
        guard let window = controller.window else { fail("link preview window") }
        window.tabbingMode = .disallowed
        window.setContentSize(NSSize(width: 1000, height: 700))
        window.center()
        // The benchmark sends hover locations directly. Leave the physical pointer outside its window.
        if let screen = window.screen ?? NSScreen.main {
            let frame = screen.visibleFrame, size = window.frame.size
            let origins = [
                CGPoint(x: frame.minX, y: frame.minY), CGPoint(x: frame.maxX - size.width, y: frame.minY),
                CGPoint(x: frame.minX, y: frame.maxY - size.height),
                CGPoint(x: frame.maxX - size.width, y: frame.maxY - size.height),
            ]
            if let origin = origins.first(where: { !CGRect(origin: $0, size: size).contains(NSEvent.mouseLocation) }) {
                window.setFrameOrigin(origin)
            }
        }
        controller.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        controller.bringToFront()
        controller.open(fixture)
        await waitFor("key preview reader") { controller.pdfReader?.canvas.document != nil && window.isKeyWindow }
        guard let reader = controller.pdfReader, let document = reader.canvas.document,
              document.pageCount >= 3, let first = document.page(at: 0), let target = document.page(at: 1),
              let clip = reader.canvas.documentView?.enclosingScrollView?.contentView else { fail("preview document") }
        window.displayIfNeeded()
        await checkLink(reader, window: window)

        let canvas = reader.canvas
        if reader.twoPages { reader.perform(.toggleSpread) }
        reader.perform(.first)
        reader.setScale(3)
        window.displayIfNeeded()
        let originalRotation = target.rotation
        target.rotation = (originalRotation + 90) % 360
        let viewport = canvas.convert(clip.bounds, from: clip).intersection(canvas.convert(first.bounds(for: .cropBox), from: first))
        guard !viewport.isEmpty else { fail("300% preview viewport") }
        let line = canvas.convert(CGPoint(x: viewport.midX, y: viewport.midY), to: first)
        let bounds = CGRect(x: line.x - 25, y: line.y - 7, width: 50, height: 14)
        let link = PDFAnnotation(bounds: bounds, forType: .link, withProperties: nil)
        let destinationBounds = target.bounds(for: .cropBox)
        let footnote = CGPoint(x: destinationBounds.midX, y: destinationBounds.midY)
        let destination = PDFActionGoTo(destination: PDFDestination(page: target, at: footnote))
        link.action = destination
        first.addAnnotation(link)
        let preview = reader.linkPreview
        let clock = ContinuousClock()
        let deviceScale = min(2, window.backingScaleFactor)
        func mouse(_ type: NSEvent.EventType, offset: CGFloat = 0, flags: NSEvent.ModifierFlags = []) -> NSEvent {
            let center = canvas.convert(canvas.convert(line, from: first), to: nil)
            return NSEvent.mouseEvent(with: type, location: CGPoint(x: center.x + offset, y: center.y), modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        func hover(offset: CGFloat = 0) {
            reader.pointer.hover(at: mouse(.mouseMoved, offset: offset).locationInWindow, pressedButtons: 0)
        }
        func key(_ text: String, _ code: UInt16, flags: NSEvent.ModifierFlags = [], repeated: Bool = false) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: text, charactersIgnoringModifiers: text, isARepeat: repeated, keyCode: code)!
        }
        func escape(repeated: Bool = false) {
            window.sendEvent(key("\u{1b}", 53, repeated: repeated))
        }
        @MainActor final class FocusChanges { var losses = 0 }
        let focus = FocusChanges()
        let focusObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
            object: window, queue: .main) { _ in MainActor.assumeIsolated { focus.losses += 1 } }
        defer { NotificationCenter.default.removeObserver(focusObserver) }
        var stableFocus = focus.losses
        func ensureKey() async {
            let deadline = clock.now + .seconds(15)
            while clock.now < deadline {
                if !window.isKeyWindow {
                    NSApp.activate(ignoringOtherApps: true)
                    window.makeKeyAndOrderFront(nil)
                }
                await waitFor("key preview reader restored") {
                    controller.pdfReader?.canPreviewLinks == true && NSEvent.pressedMouseButtons == 0
                }
                guard stableFocus != focus.losses else { return }
                let recovering = focus.losses
                try? await Task.sleep(for: .milliseconds(180))
                if recovering == focus.losses && controller.pdfReader?.canPreviewLinks == true
                    && NSEvent.pressedMouseButtons == 0 {
                    stableFocus = recovering
                    return
                }
            }
            fail("preview reader did not regain stable key focus")
        }
        @discardableResult
        func showPreview(_ description: String, input: () -> Void, until ready: () -> Bool) async -> Duration {
            for attempt in 1...3 {
                await ensureKey()
                let keyGeneration = focus.losses
                let start = clock.now
                input()
                let deadline = start + .seconds(5)
                while focus.losses == keyGeneration && !ready() {
                    guard clock.now < deadline else {
                        fail("\(description), key \(window.isKeyWindow), visible \(window.occlusionState.contains(.visible)), "
                            + "pressed buttons \(NSEvent.pressedMouseButtons), preview active \(preview.isActive), "
                            + "preview card \(preview.shownText != nil)")
                    }
                    try? await Task.sleep(for: .milliseconds(5))
                }
                if focus.losses == keyGeneration { return clock.now - start }
                // A desktop focus change correctly cancels the real gesture. Replay only an interrupted sample.
                print("\(description) sample \(attempt) interrupted by key-window loss")
            }
            fail("\(description) repeatedly lost the key window")
        }
        struct ReadingSnapshot: Equatable {
            let page: Int
            let zoom: CGFloat
            let bounds: CGRect
            let savedView: String
            let back: Bool
            let forward: Bool
            let recent: RecentEntry?
        }
        func reading() -> ReadingSnapshot {
            ReadingSnapshot(page: reader.pageIndex, zoom: canvas.scaleFactor, bounds: clip.bounds, savedView: reader.savedView,
                back: canvas.canGoBack, forward: canvas.canGoForward, recent: recent.entry(for: fixture))
        }
        try? await Task.sleep(for: .milliseconds(160)) // Settle the ordinary reading-anchor write from setup.
        let before = reading()
        guard before.page == 0, before.zoom == 3, before.recent != nil else { fail("preview baseline") }
        for round in 1...4 {
            let hoverTime = await showPreview("rotated footnote preview", input: {
                measure(round, "link hover dispatch") { hover() }
            }, until: { preview.renderedImage != nil })
            let image = preview.renderedImage!
            guard image.width == Int(320 * deviceScale), image.height == Int(144 * deviceScale), reading() == before
            else { fail("rotated hover geometry or reading state") }
            print(round, "rotated hover ready", hoverTime)
            hover(offset: 1)
            guard preview.renderedImage === image else { fail("rerendered on same-link mouse move") }
            hover(offset: 100)
            guard !preview.isActive else { fail("hover left the source annotation") }

            let holdTime = await showPreview("held footnote preview", input: {
                measure(round, "link press dispatch") { window.sendEvent(mouse(.leftMouseDown)) }
            }, until: { preview.renderedImage != nil })
            guard preview.renderedImage?.width == Int(600 * deviceScale), reading() == before else { fail("held footnote state") }
            print(round, "rotated hold ready", holdTime)
            measure(round, "link release dispatch") { window.sendEvent(mouse(.leftMouseUp)) }
            guard !preview.isActive, reading() == before else { fail("held mouseUp changed page, history, clip or Recent") }
        }
        guard !reader.handle(mouse(.leftMouseDown, flags: .option)) else { fail("Option-drag on link intercepted") }
        link.action = PDFActionGoTo(destination: PDFDestination(page: first, at: line))
        await showPreview("same-page preview", input: {
            hover()
        }, until: { preview.renderedImage != nil })
        guard reading() == before else { fail("same-page preview moved the line") }
        escape()
        escape(repeated: true)
        guard controller.pdfReader === reader, !preview.isActive else { fail("Escape closed reader or left preview") }
        window.sendEvent(mouse(.leftMouseDown))
        escape()
        window.sendEvent(mouse(.leftMouseUp))
        guard controller.pdfReader === reader, !preview.isActive, reading() == before else { fail("Escape during pending hold") }

        guard let toolbar = reader.subviews.compactMap({ $0 as? NSStackView }).first,
              let findField = toolbar.arrangedSubviews.compactMap({ $0 as? NSSearchField }).first,
              let pageField = toolbar.arrangedSubviews.compactMap({ $0 as? NSTextField })
                .first(where: { $0.isEditable && !($0 is NSSearchField) }) else { fail("PDF reading fields") }
        await showPreview("hover before opening Find", input: { hover() }) { preview.renderedImage != nil }
        window.sendEvent(key("f", 3, flags: .command))
        guard findField.currentEditor() != nil, !preview.isActive else { fail("opening Find retained the hover preview") }
        hover()
        reader.previewVisibleLink()
        guard findField.currentEditor() != nil, !preview.isActive else { fail("preview while Find owns the editor") }
        escape()
        guard findField.currentEditor() == nil, controller.pdfReader === reader, reading() == before else {
            fail("Escape did not leave Find focused on the same PDF location")
        }

        let external = URL(string: "https://example.invalid/footnote")!
        link.action = PDFActionURL(url: external)
        await showPreview("address-only hover", input: {
            hover()
        }, until: { preview.shownText == external.absoluteString })
        guard preview.renderedImage == nil else { fail("external hover loaded an image") }
        await showPreview("address-only hold", input: {
            window.sendEvent(mouse(.leftMouseDown))
        }, until: { preview.shownText == external.absoluteString })
        window.sendEvent(mouse(.leftMouseUp))
        guard !preview.isActive, reading() == before else { fail("external hold navigated") }
        link.action = destination

        await showPreview("held preview before key-window loss", input: {
            window.sendEvent(mouse(.leftMouseDown))
        }, until: { preview.shownText != nil })
        let otherWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 220, height: 120),
                                   styleMask: [.titled], backing: .buffered, defer: false)
        otherWindow.isReleasedWhenClosed = false
        otherWindow.center()
        otherWindow.makeKeyAndOrderFront(nil)
        await waitFor("key window moved away from PDF") { otherWindow.isKeyWindow && !window.isKeyWindow }
        guard !preview.isActive else { fail("resigning key kept the preview") }
        otherWindow.close()
        await ensureKey()
        window.sendEvent(mouse(.leftMouseUp))
        guard reading() == before else { fail("resigning key released a held Link as click") }

        await showPreview("keyboard link preview", input: reader.previewVisibleLink) { preview.renderedImage != nil }
        guard reading() == before else { fail("keyboard preview changed the reading location") }
        registry.showTabOverview(in: window)
        guard let overview = registry.tabOverview(in: window), !preview.isActive,
              overview.allowsFirstResponder(window.firstResponder) else { fail("Tab Overview preview cancellation or focus") }
        escape()
        guard registry.tabOverview(in: window) == nil else { fail("Tab Overview Escape") }
        reader.previewVisibleLink()
        guard preview.isActive else { fail("keyboard preview start") }
        reader.suspendPreviews()
        guard !preview.isActive else { fail("tab hide cancellation") }
        reader.resumePreviews()
        await showPreview("held preview before a scale change", input: {
            window.sendEvent(mouse(.leftMouseDown))
        }, until: { preview.shownText != nil })
        reader.setScale(2.5)
        window.sendEvent(mouse(.leftMouseUp))
        guard !preview.isActive, reader.pageIndex == 0 else { fail("scale change released as click") }
        reader.setScale(3)
        reader.previewVisibleLink()
        guard preview.isActive else { fail("preview before resizing") }
        window.setContentSize(NSSize(width: 320, height: 640))
        window.displayIfNeeded()
        guard !preview.isActive else { fail("resize kept the old preview") }
        guard let bar = reader.subviews.compactMap({ $0 as? NSStackView }).first,
              let more = bar.arrangedSubviews.compactMap({ $0 as? NSButton }).first(where: { $0.toolTip == "Reading options" }),
              !more.isHidden, more.frame.maxX < bar.bounds.width else { fail("compact Reading Options control") }
        let space = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)!
        guard window.makeFirstResponder(more), window.firstResponder === more, !reader.handle(space) else {
            fail("compact Reading Options keyboard focus")
        }
        reader.focus()
        window.setContentSize(NSSize(width: 1000, height: 700))
        window.displayIfNeeded()
        reader.perform(.first)
        reader.fitPage()
        window.displayIfNeeded()

        await ensureKey()
        let pressOrigin = reader.pageIndex
        window.sendEvent(mouse(.leftMouseDown))
        guard reader.pointer.isLinkHoldPending else { fail("page editing setup did not arm a visible link hold") }
        window.sendEvent(key("l", 37, flags: .command))
        guard pageField.currentEditor() != nil else { fail("Command-L did not enter the page editor") }
        hover()
        guard !preview.isActive, !reader.pointer.isLinkHoldPending else { fail("page editor kept the link preview pending") }
        window.sendEvent(mouse(.leftMouseUp))
        guard pageField.currentEditor() != nil else { fail("the cancelled link release left the page editor") }
        guard reader.pageIndex == pressOrigin else { fail("the cancelled link release followed the link") }
        escape()
        guard pageField.currentEditor() == nil, controller.pdfReader === reader else { fail("Escape did not leave the page editor") }

        await showPreview("hover before editing the page number", input: { hover() }) { preview.renderedImage != nil }
        pageField.selectText(nil)
        guard pageField.currentEditor() != nil else { fail("page field did not acquire its editor") }
        guard !preview.isActive else { fail("page editor retained the hover preview") }
        hover()
        guard !preview.isActive, !reader.handle(key("\r", 36)) else { fail("preview took the page field's Return") }
        escape()
        guard pageField.currentEditor() == nil, controller.pdfReader === reader else { fail("Escape did not leave the page editor") }
        print("PDF preview yielded to Find and page editing, including Escape and Return")

        await onDisk { try FileManager.default.moveItem(at: fixture, to: moved) }
        await showPreview("missing preview source", input: reader.previewVisibleLink) {
            preview.shownText == "Preview unavailable"
        }
        guard preview.renderedImage == nil, reader.pageIndex == 0 else { fail("missing source changed the reader") }
        escape()
        await onDisk { try FileManager.default.copyItem(at: moved, to: fixture) }
        await showPreview("same-path replacement rejected by the original owner", input: reader.previewVisibleLink) {
            preview.shownText == "Preview unavailable"
        }
        controller.open(fixture)
        guard controller.pdfReader !== reader, !preview.isActive else { fail("same-path reopen left the old owner active") }
        await waitFor("replaced PDF opened") { controller.pdfReader?.canvas.document != nil }
        await ensureKey()
        guard let nextReader = controller.pdfReader, let nextPage = nextReader.canvas.document?.page(at: 0) else { fail("replacement reader") }
        nextReader.perform(.first)
        nextReader.fitPage()
        window.displayIfNeeded()
        let recycled = PDFAnnotation(bounds: bounds, forType: .link, withProperties: nil)
        guard let last = nextReader.canvas.document?.page(at: 2) else { fail("disabled link destination") }
        recycled.action = PDFActionGoTo(destination: PDFDestination(page: last, at: .zero))
        nextPage.addAnnotation(recycled)
        disablePreviews(true)
        nextReader.previewVisibleLink()
        guard !nextReader.linkPreview.isActive else { fail("disabled preview") }
        nextReader.dismissNavigationProgress()
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let canvas = nextReader.canvas
            let point = canvas.convert(canvas.convert(line, from: nextPage), to: nil)
            window.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1)!)
        }
        guard nextReader.pageIndex == 2 else { fail("disabled preview changed ordinary click") }
        guard let scrubber = nextReader.subviews.first(where: { $0 is PDFScrubber }), !scrubber.isHidden
        else { fail("link destination did not reveal the scrubber") }
        nextReader.perform(.first)
        window.displayIfNeeded()
        disablePreviews(false)
        nextReader.previewVisibleLink()
        guard nextReader.linkPreview.isActive else { fail("replacement preview start") }
        window.close()
        try? await Task.sleep(for: .milliseconds(100))
        guard !nextReader.linkPreview.isActive, nextReader.linkPreview.renderedImage == nil else { fail("late answer after close") }
        first.removeAnnotation(link)
        target.rotation = originalRotation
        await onDisk { try FileManager.default.removeItem(at: folder) }
        print("PDF preview passed: 300%, rotation, same page, hold, address, revision, key loss, tab overview, compact toolbar and close")
    }

    private static func checkLocationBookmarks(_ fixture: URL, replacingWith shorter: URL) async {
        let defaults = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        var preferences = defaults
        preferences["PDFDisableAnimation"] = true
        preferences["PDFDisableLinkPreviews"] = false
        UserDefaults.standard.setVolatileDomain(preferences, forName: UserDefaults.argumentDomain)
        defer { UserDefaults.standard.setVolatileDomain(defaults, forName: UserDefaults.argumentDomain) }
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("loupe-bookmarks-\(UUID())", isDirectory: true)
        let file = folder.appendingPathComponent("reading.pdf")
        let moved = folder.appendingPathComponent("renamed.pdf")
        let positions: FolderPositions
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
            try files.copyItem(at: fixture, to: file)
            positions = FolderPositions(database: try StateDatabase(directory: folder))
        } catch { fail("initialize bookmark fixture: \(error)") }
        defer { try? files.removeItem(at: folder) }

        func open(_ url: URL, view: String?, positions: FolderPositions) async -> (NSWindow, PDFReaderView) {
            let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 1000, height: 720),
                                  styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let reader = PDFReaderView(url: url, view: view, positions: positions)
            window.contentView = reader
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.displayIfNeeded()
            let deadline = ContinuousClock.now + .seconds(8)
            while reader.canvas.document == nil || !window.isKeyWindow {
                guard ContinuousClock.now < deadline else { fail("open key bookmark reader") }
                try? await Task.sleep(for: .milliseconds(10))
            }
            window.displayIfNeeded()
            return (window, reader)
        }

        func name(_ text: String, on window: NSWindow, accepting: Bool = true) async {
            guard let sheet = window.attachedSheet else { fail("bookmark name sheet") }
            func field(in view: NSView) -> NSTextField? {
                if let field = view as? NSTextField, field.isEditable { return field }
                return view.subviews.lazy.compactMap(field(in:)).first
            }
            guard let content = sheet.contentView, let input = field(in: content) else { fail("bookmark name field") }
            input.abortEditing()
            input.stringValue = text
            window.endSheet(sheet, returnCode: accepting ? .alertFirstButtonReturn : .alertSecondButtonReturn)
            let deadline = ContinuousClock.now + .seconds(4)
            while window.attachedSheet != nil || (window.contentView as? PDFReaderView)?.isEditingBookmark == true {
                guard ContinuousClock.now < deadline else { fail("dismiss bookmark name sheet") }
                try? await Task.sleep(for: .milliseconds(10))
            }
        }

        func readingPoint(_ reader: PDFReaderView, on page: PDFPage) -> CGPoint {
            let canvas = reader.canvas
            return canvas.convert(CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), to: page)
        }

        func moveTo(_ anchor: CGPoint, in reader: PDFReaderView, page: PDFPage) -> CGPoint {
            let canvas = reader.canvas
            let box = page.bounds(for: .cropBox)
            let point = canvas.convert(CGPoint(x: box.minX + box.width * anchor.x, y: box.minY + box.height * anchor.y), from: page)
            reader.pointer.pan(x: canvas.bounds.midX - point.x, y: canvas.bounds.midY - point.y)
            return readingPoint(reader, on: page)
        }

        let (firstWindow, first) = await open(file, view: "pdf:1", positions: positions)
        guard first.pageIndex == 1, let document = first.canvas.document, document.pageCount >= 6,
              let page = document.page(at: 4) else { fail("numeric view or mixed fixture") }
        if first.twoPages { first.perform(.toggleSpread) }
        first.navigate(PDFRow(page: 4, label: ""))
        first.rotatePage()
        let rotation = page.rotation
        first.toggleNight()
        if !first.canvas.displaysRTL { first.toggleRTL() }
        first.showNavigation(.bookmarks)
        firstWindow.displayIfNeeded()
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: firstWindow.windowNumber, context: nil, characters: "d", charactersIgnoringModifiers: "d",
            isARepeat: false, keyCode: 2)!
        guard first.handle(key), first.bookmarks == [4] else { fail("quick page bookmark") }
        first.setScale(3)
        let earlierSession = first.savedView
        let pointA = moveTo(CGPoint(x: 0.43, y: 0.45), in: first, page: page)
        let previewLink = PDFAnnotation(bounds: CGRect(x: pointA.x - 6, y: pointA.y - 6, width: 12, height: 12),
                                        forType: .link, withProperties: nil)
        previewLink.action = PDFActionURL(url: URL(string: "https://example.test/")!)
        page.addAnnotation(previewLink)
        first.previewVisibleLink()
        guard first.linkPreview.isActive else { fail("preview before bookmark name sheet") }
        measure(1, "add location sheet") { first.addLocationBookmark() }
        first.previewVisibleLink()
        guard !first.linkPreview.isActive else { fail("link preview entered bookmark name sheet") }
        await name("Section", on: firstWindow)
        let pointB = moveTo(CGPoint(x: 0.59, y: 0.57), in: first, page: page)
        measure(2, "add location sheet") { first.addLocationBookmark() }
        await name("Section", on: firstWindow)
        guard first.locationBookmarks.count == 2, first.navigation.table.numberOfRows == 3,
              hypot(pointA.x - pointB.x, pointA.y - pointB.y) > 40 else { fail("two locations on a page") }
        let locations = first.locationBookmarks
        let sessionWithBoth = first.savedView
        guard locations[0].id != locations[1].id, locations.allSatisfy({ $0.name == "Section" && $0.position.page == 4 }) else {
            fail("same-name bookmark identity")
        }
        first.addLocationBookmark()
        await name("Canceled", on: firstWindow, accepting: false)
        guard first.locationBookmarks == locations else { fail("cancel bookmark naming") }
        first.addLocationBookmark()
        guard firstWindow.attachedSheet != nil else { fail("open sheet before suspending reader") }
        first.suspendPreviews()
        first.resumePreviews()
        guard firstWindow.attachedSheet == nil, first.locationBookmarks == locations else { fail("suspend bookmark editor") }

        func verify(_ point: CGPoint, reader: PDFReaderView, page: PDFPage, label: String) {
            let actual = readingPoint(reader, on: page)
            let error = hypot(actual.x - point.x, actual.y - point.y)
            print(label, "scale", reader.canvas.scaleFactor, "page-space error", error)
            guard abs(reader.canvas.scaleFactor - 3) < 0.001, error < 1 else { fail(label) }
        }

        firstWindow.setContentSize(NSSize(width: 825, height: 645))
        firstWindow.displayIfNeeded()
        let origin = moveTo(CGPoint(x: 0.53, y: 0.38), in: first, page: page)
        for round in 1...3 {
            measure(round, "jump to location") { first.navigateToLocationBookmark(locations[0].id) }
            verify(pointA, reader: first, page: page, label: "first resized location")
            let table = first.navigation.table
            table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
            guard firstWindow.makeFirstResponder(table) else { fail("focus bookmark list") }
            let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: firstWindow.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36)!
            guard first.handle(enter) else { fail("open selected bookmark using Return") }
            verify(pointB, reader: first, page: page, label: "second resized location")
            measure(round, "return from location") { first.returnFromBookmark() }
            verify(origin, reader: first, page: page, label: "bookmark return")
        }

        if !first.ignoresMargins { first.toggleTrim() }
        first.fitWidth()
        let previousFitScale = first.canvas.scaleFactor
        let fittedPoint = moveTo(CGPoint(x: 0.45, y: 0.58), in: first, page: page)
        first.addLocationBookmark()
        await name("Width", on: firstWindow)
        guard let width = first.locationBookmarks.last, width.position.fit == .fitWidth else { fail("capture Fit Width") }
        firstWindow.setContentSize(NSSize(width: 940, height: 645))
        firstWindow.displayIfNeeded()
        first.navigateToLocationBookmark(width.id)
        let fittedY = first.canvas.convert(fittedPoint, from: page).y
        guard first.fitMode == .fitWidth, abs(first.canvas.scaleFactor - previousFitScale) > 0.01,
              abs(fittedY - first.canvas.bounds.midY) < 1.1 else { fail("Fit Width after resize") }
        let bookmarkScale = first.canvas.scaleFactor
        try? await Task.sleep(for: .milliseconds(180))
        let settledY = first.canvas.convert(fittedPoint, from: page).y
        guard abs(first.canvas.scaleFactor - bookmarkScale) < 0.0001, abs(settledY - fittedY) < 1.1
        else { fail("late fit moved a named bookmark") }
        first.returnFromBookmark()
        first.deleteLocationBookmark(width.id)
        first.navigation.table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)

        first.setScale(3)
        first.compareWith(file)
        let companionDeadline = ContinuousClock.now + .seconds(8)
        while first.comparison?.canvas.document == nil {
            guard ContinuousClock.now < companionDeadline else { fail("load same-document comparison") }
            try? await Task.sleep(for: .milliseconds(10))
        }
        guard let companion = first.comparison else { fail("mount same-document comparison") }
        firstWindow.displayIfNeeded()
        first.toggleSync()
        first.navigate(PDFRow(page: 4, label: ""))
        first.setScale(3)

        func verifyPrimaryReading(_ context: String) {
            guard let raw = positions.pdfView(for: file),
                  let fields = (try? JSONSerialization.jsonObject(with: Data(raw.dropFirst(4).utf8))) as? [String: Any],
                  fields["page"] as? Int == 4, fields["scale"] as? Double == 3 else { fail(context) }
        }

        verifyPrimaryReading("comparison mount overwrote primary reading")
        companion.navigate(PDFRow(page: 1, label: ""))
        companion.setScale(2)
        guard companion.pageIndex == 1 else { fail("isolated companion reading page") }
        try? await Task.sleep(for: .milliseconds(160))
        verifyPrimaryReading("companion page or zoom overwrote primary reading")
        companion.toggleBookmark()
        guard first.bookmarks == [1, 4], let quick = positions.pdfView(for: file),
              let quickFields = (try? JSONSerialization.jsonObject(with: Data(quick.dropFirst(4).utf8))) as? [String: Any],
              let quickExtras = quickFields["extras"] as? [String: Any],
              Set(quickExtras["bookmarks"] as? [Int] ?? []) == [1, 4] else { fail("companion quick bookmark") }
        companion.addLocationBookmark()
        await name("Comparison location", on: firstWindow)
        guard let comparisonMark = first.locationBookmarks.last, comparisonMark.name == "Comparison location",
              let named = positions.pdfView(for: file), named.contains(comparisonMark.id.uuidString) else {
            fail("persist companion location")
        }
        verifyPrimaryReading("companion bookmark edit overwrote primary reading")
        companion.deleteLocationBookmark(comparisonMark.id)
        companion.toggleBookmark()
        first.stopComparison()
        firstWindow.displayIfNeeded()
        verifyPrimaryReading("companion close overwrote primary reading")
        guard first.locationBookmarks == locations, first.bookmarks == [4] else { fail("shared comparison bookmarks") }
        first.navigation.table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)

        let (secondWindow, second) = await open(file, view: earlierSession, positions: positions)
        second.showNavigation(.bookmarks)
        guard second.locationBookmarks == locations, second.bookmarks == [4],
              second.pageIndex == 4, second.canvas.displaysRTL else { fail("stale session or two-window authority") }
        second.toggleBookmark()
        guard first.navigation.table.selectedRow == 1 else { fail("bookmark selection followed a row index") }
        second.toggleBookmark()
        second.renameLocationBookmark(locations[0].id)
        await name("Renamed section", on: secondWindow)
        guard first.locationBookmarks.first?.name == "Renamed section" else { fail("cross-window rename") }
        second.deleteLocationBookmark(locations[1].id)
        second.close()
        secondWindow.close()
        guard first.locationBookmarks.map(\.id) == [locations[0].id] else { fail("cross-window delete") }

        first.close()
        firstWindow.close()
        do {
            try files.moveItem(at: file, to: moved)
            positions.movePaths(from: file, to: moved)
            positions.flush()
        } catch { fail("move bookmark fixture: \(error)") }

        let reloaded: FolderPositions
        do { reloaded = FolderPositions(database: try StateDatabase(directory: folder)) }
        catch { fail("reload bookmark database: \(error)") }
        guard reloaded.pdfView(for: file) == nil else { fail("old path survived move") }
        let (reopenedWindow, reopened) = await open(moved, view: sessionWithBoth, positions: reloaded)
        guard reopened.locationBookmarks.map(\.id) == [locations[0].id], reopened.bookmarks == [4],
              reopened.locationBookmarks.first?.name == "Renamed section", reopened.canvas.displaysRTL,
              let reopenedPage = reopened.canvas.document?.page(at: 4), reopenedPage.rotation == rotation,
              let raw = reloaded.pdfView(for: moved),
              let saved = (try? JSONSerialization.jsonObject(with: Data(raw.dropFirst(4).utf8))) as? [String: Any],
              let extras = saved["extras"] as? [String: Any], extras["night"] as? Bool == true,
              extras["pinned"] as? Bool == true else { fail("persisted bookmark authority and old view fields") }
        reopened.navigateToLocationBookmark(locations[0].id)
        verify(pointA, reader: reopened, page: reopenedPage, label: "restarted location")
        reopened.rotatePage()
        reopened.navigateToLocationBookmark(locations[0].id)
        verify(pointA, reader: reopened, page: reopenedPage, label: "location after another rotation")
        reopened.close()
        reopenedWindow.close()

        do {
            try files.removeItem(at: moved)
            try files.copyItem(at: shorter, to: moved)
        } catch { fail("replace bookmark fixture: \(error)") }
        let (shortWindow, shortened) = await open(moved, view: sessionWithBoth, positions: reloaded)
        shortened.showNavigation(.bookmarks)
        guard let count = shortened.canvas.document?.pageCount, count <= 4,
              shortened.locationBookmarks.isEmpty, shortened.navigation.table.numberOfRows == 0 else {
            fail("out-of-range bookmarks on a shorter replacement")
        }
        let oldPage = shortened.pageIndex
        shortened.navigateToLocationBookmark(locations[0].id)
        guard shortened.pageIndex == oldPage, !shortened.canReturnFromBookmark else { fail("invalid bookmark jump") }
        shortened.close()
        shortWindow.close()
        do {
            try files.removeItem(at: moved)
            try files.copyItem(at: fixture, to: moved)
        } catch { fail("restore bookmark fixture: \(error)") }
        let (lastWindow, last) = await open(moved, view: sessionWithBoth, positions: reloaded)
        guard last.locationBookmarks.map(\.id) == [locations[0].id] else { fail("shorter document erased saved locations") }
        last.deleteLocationBookmark(locations[0].id)
        last.close()
        lastWindow.close()
        reloaded.flush()
        let (emptyWindow, empty) = await open(moved, view: sessionWithBoth, positions: reloaded)
        guard empty.locationBookmarks.isEmpty, empty.bookmarks == [4] else { fail("stale session resurrected deleted locations") }
        empty.close()
        emptyWindow.close()
        reloaded.flush()
        print("PDF location bookmarks passed: same-page points, fit, resize, rotation, RTL, old session, comparison, second window, move and reopen")
    }

    private static func checkChrome(_ reader: PDFReaderView, window: NSWindow) async -> Bool {
        guard let scrub = reader.subviews.compactMap({ $0 as? PDFScrubber }).first,
              let bar = reader.subviews.compactMap({ $0 as? NSStackView }).first else { fail("PDF chrome") }
        var passed = true
        func check(_ condition: Bool, _ label: String) {
            print(condition ? "PASS" : "FAIL", label)
            if !condition { passed = false }
        }
        func move(_ view: NSView, _ point: CGPoint) {
            let event = NSEvent.mouseEvent(with: .mouseMoved, location: view.convert(point, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 0, pressure: 0)!
            view.mouseMoved(with: event)
        }
        func letDraw() async { try? await Task.sleep(for: .milliseconds(350)) }
        func sidebarImages() -> Int {
            var count = 0
            reader.navigation.table.enumerateAvailableRowViews { row, _ in
                if let cell = row.view(atColumn: 0) as? NSView,
                   cell.subviews.contains(where: { ($0 as? NSImageView)?.image != nil }) {
                    count += 1
                }
            }
            return count
        }
        func scrubToFirstPage() async -> Bool {
            let deadline = ContinuousClock.now + .seconds(1)
            repeat {
                // Another app can take focus while the benchmark is awaiting the thumbnail.
                if scrub.isHidden { reader.navigate(PDFRow(page: reader.pageIndex == 1 ? 2 : 1, label: "")) }
                move(scrub, CGPoint(x: 6, y: 8))
                try? await Task.sleep(for: .milliseconds(20))
                if reader.subviews.contains(where: { view in
                    view.subviews.contains { ($0 as? NSImageView)?.image != nil }
                }) { return true }
            } while ContinuousClock.now < deadline
            return false
        }

        await activate(window)
        reader.perform(.first)
        let worker = PDFNavigationWorker.shared
        check(scrub.isHidden, "scrubber is hidden on open")
        move(reader, CGPoint(x: reader.bounds.midX, y: 6))
        check(scrub.isHidden, "bottom hover leaves scrubber hidden")
        for i in 1...4 {
            await activate(window)
            let before = await worker.thumbnailDraws
            measure(i, "overlay sidebar") {
                reader.showNavigation(.pages, pinned: false)
                window.displayIfNeeded()
            }
            check(!reader.navigation.isHidden, "sidebar revealed")
            await letDraw()
            let draws = await worker.thumbnailDraws - before
            print("sidebar thumbnail draws", draws)
            check(i == 1 ? draws > 0 : draws == 0, "sidebar thumbnail reuse \(i)")
            check(sidebarImages() > 0, "sidebar displays page images")
            let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}",
                isARepeat: false, keyCode: 53)!
            if !reader.navigation.isHidden { _ = reader.handle(escape) }
            await letDraw()
            check(reader.navigation.isHidden, "sidebar closed")
        }
        let bytes = await worker.thumbnailBytes
        let total = await worker.thumbnailDraws
        print("mean thumbnail bytes", total > 0 ? bytes / total : 0)
        await activate(window)
        if let page = reader.canvas.document?.page(at: 1) {
            reader.canvas.go(to: page)
            check(scrub.isHidden, "native page-position change leaves scrubber hidden")
        }
        let beforeStep = reader.pageIndex
        reader.perform(.next)
        check(reader.pageIndex != beforeStep && !scrub.isHidden, "page step reveals scrubber")
        let before = await worker.thumbnailDraws
        check(await scrubToFirstPage(), "scrubber displays the cached image")
        check(await worker.thumbnailDraws == before, "scrubber reuses sidebar thumbnail")
        let exit = NSEvent.enterExitEvent(with: .mouseExited, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, trackingNumber: 1, userData: nil)!
        scrub.mouseExited(with: exit)
        try? await Task.sleep(for: .seconds(2))
        check(scrub.isHidden, "scrubber hides after navigation")
        await activate(window)
        reader.navigate(PDFRow(page: 4, label: ""))
        check(reader.pageIndex == 4 && !scrub.isHidden, "page jump reveals scrubber")
        reader.navigate(PDFRow(page: 0, label: ""))
        let beforeRotation = await worker.thumbnailDraws
        reader.rotatePage()
        let showsRotated = await scrubToFirstPage()
        let rotationDraws = await worker.thumbnailDraws - beforeRotation
        check(showsRotated && rotationDraws == 1, "rotated page draws a fresh thumbnail")

        window.toggleFullScreen(nil)
        let deadline = ContinuousClock.now + .seconds(5)
        while !window.styleMask.contains(.fullScreen) && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        try? await Task.sleep(for: .seconds(1))
        check(window.styleMask.contains(.fullScreen), "entered full screen")
        move(reader, CGPoint(x: reader.bounds.midX, y: reader.bounds.midY))
        await letDraw()
        check(!bar.isHidden && reader.canvas.frame.maxY <= bar.frame.minY + 1,
              "full-screen toolbar stays in its own row")
        if let search = bar.arrangedSubviews.compactMap({ $0 as? NSSearchField }).first {
            let center = CGPoint(x: search.bounds.midX, y: search.bounds.midY)
            let hit = reader.hitTest(search.convert(center, to: reader.superview))
            check(hit === search || hit?.isDescendant(of: search) == true, "full-screen toolbar receives pointer hits")
        }
        if window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
            let exitDeadline = ContinuousClock.now + .seconds(5)
            while window.styleMask.contains(.fullScreen) && ContinuousClock.now < exitDeadline {
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        return passed
    }

    private static func activate(_ window: NSWindow) async {
        let deadline = ContinuousClock.now + .seconds(1)
        while !window.isKeyWindow && ContinuousClock.now < deadline {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .milliseconds(30))
        }
    }

    private static func checkNavigation(_ reader: PDFReaderView, window: NSWindow) async {
        guard let doc = reader.canvas.document else { fail("navigation document") }
        let deadline = ContinuousClock.now + .seconds(120)
        for i in 1...4 {
            measure(i, "sidebar") {
                reader.showNavigation(.pages)
                window.displayIfNeeded()
            }
            guard reader.navigation.table.numberOfRows == doc.pageCount else { fail("thumbnails") }
            try? await Task.sleep(for: .milliseconds(350))
            guard reader.canvas.frame.minX >= reader.navigation.frame.maxX else { fail("sidebar overlaps document") }
            measure(i, "outline") { reader.showNavigation(.contents); window.displayIfNeeded() }
            try? await Task.sleep(for: .milliseconds(60))
            print("contents", reader.navigation.table.numberOfRows)
            reader.toggleBookmark()
            reader.showNavigation(.bookmarks)
            guard reader.navigation.table.numberOfRows == 1 else { fail("bookmark") }
            reader.toggleBookmark()
            reader.toggleSidebar()
            try? await Task.sleep(for: .milliseconds(190))
        }
        let bar = reader.subviews.compactMap { $0 as? NSStackView }.first!
        let search = bar.arrangedSubviews.compactMap { $0 as? NSSearchField }.first!
        if let term = doc.page(at: 0)?.string?.split(whereSeparator: { !$0.isLetter }).first(where: { $0.count > 3 }) {
            search.stringValue = String(term)
            search.sendAction(search.action, to: search.target)
            while reader.navigation.results.isEmpty {
                guard ContinuousClock.now < deadline else { fail("search results") }
                try? await Task.sleep(for: .milliseconds(10))
            }
            guard reader.navigation.mode == .results, let result = reader.navigation.results.first,
                  result.label.lowercased().contains(String(term).lowercased()) else { fail("search snippet") }
            reader.navigate(result)
            reader.cancelSearch()
            reader.toggleSidebar()
        }
        guard let scrub = reader.subviews.compactMap({ $0 as? PDFScrubber }).first else { fail("scrubber") }
        await activate(window)
        reader.navigate(PDFRow(page: reader.pageIndex == 1 ? 2 : 1, label: ""))
        guard !scrub.isHidden else { fail("scrubber after a jump") }
        func scrubEvent(_ type: NSEvent.EventType, _ fraction: CGFloat) -> NSEvent {
            let point = scrub.convert(CGPoint(x: 6 + fraction * (scrub.bounds.width - 12), y: 8), to: nil)
            return NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        scrub.mouseDown(with: scrubEvent(.leftMouseDown, 0))
        scrub.mouseDragged(with: scrubEvent(.leftMouseDragged, 0.5))
        scrub.mouseUp(with: scrubEvent(.leftMouseUp, 0.5))
        guard reader.pageIndex == doc.pageCount / 2 else { fail("scrub commit") }
        reader.navigate(PDFRow(page: 2, label: ""))
        reader.toggleBookmark()
        reader.rotatePage()
        reader.toggleNight()
        window.displayIfNeeded()
        try? await Task.sleep(for: .milliseconds(180))
        reader.toggleNight()
        let source = reader.source
        let box = doc.page(at: 2)!.bounds(for: .cropBox)
        do {
            let tools = PDFTools.shared
            let region = try await tools.image(source, page: 2, region: box.insetBy(dx: 30, dy: 30))
            guard region.width > 100 else { fail("region") }
            let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: target) }
            let pdf = target.appendingPathComponent("pages.pdf")
            try await tools.export(source, pages: [0, 2], to: pdf, png: false)
            guard let copy = PDFDocument(url: pdf), copy.pageCount == 2, copy.page(at: 1)?.string == doc.page(at: 2)?.string,
                  copy.page(at: 1)?.rotation == doc.page(at: 2)?.rotation else { fail("rotated PDF export") }
            try await tools.export(source, pages: [0, 2], to: target, png: true)
            guard try FileManager.default.contentsOfDirectory(atPath: target.path).count == 3 else { fail("PNG export") }
            if CommandLine.arguments.contains("--ocr") {
                let recognized = try await tools.recognize(source, page: 2)
                print("OCR characters", recognized.count)
            }
        } catch { fail("tools \(error)") }
        reader.compareWith(reader.url)
        window.displayIfNeeded()
        while reader.comparison?.canvas.document == nil {
            guard ContinuousClock.now < deadline else { fail("compare") }
            try? await Task.sleep(for: .milliseconds(10))
        }
        guard reader.canvas.frame.maxX <= reader.comparison!.frame.minX else { fail("comparison layout") }
        reader.navigate(PDFRow(page: 5, label: ""))
        try? await Task.sleep(for: .milliseconds(250))
        guard reader.comparison?.pageIndex == 5 else { fail("sync \(reader.comparison?.pageIndex ?? -1)") }
        reader.stopComparison()
        reader.setScale(2)
        reader.pointer.pan(x: -40, y: 120)
        try? await Task.sleep(for: .milliseconds(200))
        func center(_ canvas: PDFView) -> CGPoint {
            canvas.convert(CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), to: canvas.currentPage!)
        }
        let before = center(reader.canvas)
        let reopened = PDFReaderView(url: reader.url, view: reader.savedView)
        reopened.frame = reader.bounds
        reader.addSubview(reopened)
        while reopened.canvas.document == nil {
            guard ContinuousClock.now < deadline else { fail("anchor load") }
            try? await Task.sleep(for: .milliseconds(10))
        }
        try? await Task.sleep(for: .milliseconds(200))
        let after = center(reopened.canvas)
        print("anchor", before, after, reopened.pageIndex, reader.pageIndex)
        guard reopened.bookmarks == [2], reopened.canvas.document?.page(at: 2)?.rotation == doc.page(at: 2)?.rotation,
              hypot(before.x - after.x, before.y - after.y) < 1 else { fail("precise restore") }
        reopened.close()
        reopened.removeFromSuperview()
        print("PDF navigation and tools passed")
    }

    private static func probe(_ reader: PDFReaderView) async {
        let canvas = reader.canvas
        try? await Task.sleep(for: .milliseconds(500))
        let view = canvas.documentView!
        let clip = view.enclosingScrollView!.contentView
        for _ in 0..<2 {
            reader.fitWidth()
            canvas.layoutSubtreeIfNeeded()
            let x = clip.bounds.minX
            reader.pointer.pan(x: 90, y: 0)
            reader.pointer.pan(x: -180, y: 0)
            guard abs(clip.bounds.minX - x) < 0.01 else { fail("horizontal drift") }
            print("fit width", reader.twoPages, clip.bounds.width, view.frame.width)
            reader.perform(.toggleSpread)
        }
        var cost = 0.0, ready = 0, backing = 0, zoomed = 0
        func hasBacking() -> Bool {
            view.layer?.sublayers?.contains { host in
                host.sublayers?.contains { $0.sublayers?.contains { $0.name == "Loupe page preview" } == true } == true && host.frame.intersects(clip.bounds)
            } == true
        }
        for _ in 0..<18 {
            if reader.hasPreview(reader.pageIndex + 1) { ready += 1 }
            let start = cpu()
            reader.fitPage()
            reader.perform(.next)
            canvas.window?.displayIfNeeded()
            cost += (cpu() - start) * 1000
            try? await Task.sleep(for: .milliseconds(5))
            if hasBacking() { backing += 1 }
            try? await Task.sleep(for: .milliseconds(140))
            reader.setScale(2)
            try? await Task.sleep(for: .milliseconds(110))
            reader.setScale(3)
            try? await Task.sleep(for: .milliseconds(5))
            if hasBacking() { zoomed += 1 }
            try? await Task.sleep(for: .milliseconds(95))
        }
        print("fit + next mean CPU ms", cost / 18, "prefetched", ready, "attached", backing, "zoomed", zoomed)
    }

    private static func checkInput(_ reader: PDFReaderView, window: NSWindow) async {
        let canvas = reader.canvas
        guard let clip = canvas.documentView?.enclosingScrollView?.contentView else { fail("scroll view") }
        func key(_ text: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
            window.sendEvent(event)
            window.displayIfNeeded()
        }
        let paired = reader.twoPages
        key("d", 2)
        guard reader.twoPages != paired else { fail("D") }
        key("d", 2)
        guard reader.twoPages == paired else { fail("D again") }
        if paired { key("d", 2) }
        key("d", 2)
        reader.perform(.first)
        key(" ", 49)
        guard reader.pageIndex == (canvas.displaysAsBook ? 1 : 2) else { fail("spread step \(reader.pageIndex)") }
        reader.perform(.first)
        key("d", 2)
        key("w", 13)
        let width = canvas.scaleFactor
        key("h", 4)
        let height = canvas.scaleFactor
        key("x", 7)
        guard abs(canvas.scaleFactor - max(width, height)) < 0.001 else { fail("fill") }
        key("0", 29)
        guard abs(canvas.scaleFactor - min(width, height)) < 0.001 else { fail("fit") }
        key(" ", 49)
        guard reader.pageIndex == 1 else { fail("space") }
        let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -1, wheel2: 0, wheel3: 0)!
        // A synthetic scroll has no window, so supply the same coordinates as a window event.
        let point = canvas.convert(CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), to: nil)
        wheel.location = CGPoint(x: point.x, y: NSScreen.screens[0].frame.maxY - point.y)
        let notch = NSEvent(cgEvent: wheel)!
        guard reader.handle(notch), reader.pageIndex == 2 else { fail("wheel step \(reader.pageIndex) at \(notch.locationInWindow)") }
        key("2", 19)
        guard abs(canvas.scaleFactor - 2) < 0.001 else { fail("actual 200") }
        let center = canvas.convert(CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), to: nil)
        let start = ProcessInfo.processInfo.systemUptime
        func mouse(_ type: NSEvent.EventType, _ y: Double, _ dt: Double, flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: CGPoint(x: center.x, y: center.y + y), modifierFlags: flags,
                timestamp: start + dt, windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                clickCount: 1, pressure: 1)!
        }
        func position() -> CGFloat { clip.convert(CGPoint.zero, to: nil).y }
        for (number, code) in [("1", UInt16(18)), ("4", 21), ("2", 19)] {
            key(number, code)
            let before = position()
            window.sendEvent(mouse(.leftMouseDown, 0, 0))
            window.sendEvent(mouse(.leftMouseDragged, 14, 0.015))
            window.sendEvent(mouse(.leftMouseDragged, 38, 0.030))
            window.sendEvent(mouse(.leftMouseUp, 38, 0.032))
            let released = position()
            guard abs(released - before - 38) <= 1, canvas.currentSelection == nil else {
                fail("pan from \(before) to \(released)")
            }
            try? await Task.sleep(for: .milliseconds(100))
            let moved = position()
            if Settings.shared.config.dragInertia {
                guard moved > released + 1 else { fail("inertia") }
            }
            window.sendEvent(mouse(.leftMouseDown, 38, 0.14))
            window.sendEvent(mouse(.leftMouseUp, 38, 0.15))
            try? await Task.sleep(for: .milliseconds(70))
            guard moved == position() else { fail("catch coast") }
            print("PDF scale", number, "drag", released - before, "glide", moved - released)
        }
        guard !reader.handle(mouse(.leftMouseDown, 0, 0.24, flags: .option)) else { fail("selection override") }
        window.sendEvent(mouse(.rightMouseDown, 0, 0.3))
        window.sendEvent(mouse(.rightMouseDragged, 55, 0.35))
        window.sendEvent(mouse(.rightMouseUp, 55, 0.36))
        guard abs(canvas.scaleFactor - 2) > 0.1 else { fail("right drag") }
        key("0", 29)
        reader.perform(.first)
        let wasPaired = reader.twoPages
        key("f", 3, .command)
        guard !reader.handle(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: start, windowNumber: window.windowNumber, context: nil, characters: "d",
            charactersIgnoringModifiers: "d", isARepeat: false, keyCode: 2)!), reader.twoPages == wasPaired else {
            fail("typing in search")
        }
        reader.focus()
        print("PDF input passed")
    }

    private static func measure(_ round: Int, _ action: String, _ body: () -> Void) {
        let before = cpu()
        body()
        print("\(round)\t\(action)\t\(String(format: "%.3f", (cpu() - before) * 1000))")
    }

    private static func cpu() -> Double {
        var time = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
        return Double(time.tv_sec) + Double(time.tv_nsec) / 1e9
    }

    private static func fail(_ description: String) -> Never {
        print("PDF: FAIL (\(description))")
        exit(1)
    }
}
#endif
