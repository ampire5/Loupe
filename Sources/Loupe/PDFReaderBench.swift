#if DEBUG
import AppKit
import LoupeCore
import LoupeRender
import PDFKit

@MainActor enum PDFReaderBench {
    static func run(_ url: URL) async -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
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

        if CommandLine.arguments.contains("--search-continuation") {
            await checkSearchContinuation(url, registry: registry)
            exit(0)
        }

        let a = registry.makeController!()
        a.window?.setContentSize(CGSize(width: 1000, height: 700))
        a.showWindow(nil)
        a.bringToFront()
        for round in 1...4 {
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
            if round == 1, CommandLine.arguments.contains("--navigation") {
                await checkNavigation(reader, window: window)
                exit(0)
            }
            if round == 1, CommandLine.arguments.contains("--render-probe") {
                await probe(reader)
                exit(0)
            }
            print(round, "pages", doc.pageCount, "open ms", (cpu() - start) * 1000)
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
                reader.perform(.toggleSpread)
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
                restored.restore(.open(saved))
                while restored.pdfReader?.canvas.document == nil {
                    guard ContinuousClock.now < deadline else { fail("restore") }
                    try? await Task.sleep(for: .milliseconds(10))
                }
                guard restored.pdfReader?.pageIndex == doc.pageCount / 2, restored.pdfReader?.fitMode == .fitWidth else { fail("restored position") }
                guard recent.shown(limit: 10).isEmpty else { fail("restore raised Recent") }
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
