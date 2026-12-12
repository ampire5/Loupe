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
