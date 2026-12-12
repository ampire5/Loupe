#if DEBUG
import AppKit
import LoupeCore
import LoupeRender
import PDFKit

@MainActor enum PDFReaderBench {
    static func run(_ url: URL) async -> Never {
        let app = NSApplication.shared
        let checksChrome = CommandLine.arguments.contains("--chrome")
        let checksNavigation = CommandLine.arguments.contains("--navigation")
        app.setActivationPolicy(checksChrome || checksNavigation ? .regular : .accessory)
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
