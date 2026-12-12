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
        let registry = WindowRegistry()
        registry.makeController = { [unowned registry] in
            let controller = ViewerWindowController(cache: cache, thumbnails: thumbs, thumbnailsReady: nil,
                positions: FolderPositions(database: nil), folderSettings: settings, recent: nil)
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
            print(round, "pages", doc.pageCount, "open ms", (cpu() - start) * 1000)
            measure(round, "width") { reader.fitWidth(); window.displayIfNeeded() }
            measure(round, "middle") {
                reader.canvas.go(to: doc.page(at: doc.pageCount / 2)!)
                window.displayIfNeeded()
            }
            guard reader.pageIndex == doc.pageCount / 2 else { fail("page navigation") }
            let saved = a.sessionTab()
            measure(round, "fit") { reader.fitPage(); window.displayIfNeeded() }
            measure(round, "return") { reader.canvas.goToFirstPage(nil); window.displayIfNeeded() }
            try? await Task.sleep(for: .milliseconds(150))
            if round == 4 {
                await checkInput(reader, window: window)
                window.setContentSize(NSSize(width: 320, height: 420))
                window.displayIfNeeded()
                guard let bar = reader.subviews.compactMap({ $0 as? NSStackView }).first,
                      let search = bar.arrangedSubviews.compactMap({ $0 as? NSSearchField }).first,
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
                a.showHome(tab: .folders)
                guard a.pdfReader == nil else { fail("detach") }
                let restored = registry.makeController!()
                restored.showWindow(nil)
                restored.restore(.open(saved))
                while restored.pdfReader?.canvas.document == nil {
                    guard ContinuousClock.now < deadline else { fail("restore") }
                    try? await Task.sleep(for: .milliseconds(10))
                }
                guard restored.pdfReader?.pageIndex == doc.pageCount / 2 else { fail("restored position") }
                restored.window?.close()
                print("compact toolbar and restore passed")
            }
        }
        a.window?.close()
        exit(0)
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
