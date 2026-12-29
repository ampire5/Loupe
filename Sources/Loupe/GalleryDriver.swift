import WebKit
import ImageIO

@MainActor class GalleryDriver: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKURLSchemeHandler {
    @concurrent static func html(images: Bool) async throws -> String {
        var file = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Collections/app.js")
        #if DEBUG
        if !FileManager.default.fileExists(atPath: file.path) {
            file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Web/Collections/dist/app.js")
        }
        #endif
        let script = try String(contentsOf: file, encoding: .utf8)
        return """
        <!doctype html><meta charset="utf-8"><meta http-equiv="Content-Security-Policy"
        content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src loupe-art:; base-uri 'none'; form-action 'none'">
        <style>body{margin:0;background:#131418;color:white}</style><body data-page="\(images ? "images" : "collections")"><script>\(script)</script>
        """
    }
    @concurrent static func jpeg(_ image: CGImage) async -> Data? {
        guard !Task.isCancelled else { return nil }
        let data = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.87] as CFDictionary)
        return CGImageDestinationFinalize(out) ? data as Data : nil
    }

    weak var view: WKWebView?

    var ready = false
    var active: Bool { false }
    var images: Bool { false }
    private var load: Task<Void,Never>?
    func reportFailure() {}
    func refresh() {}
    func image(for url: URL) async -> CGImage? { nil }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {}
    func makeView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(self, name: "collection")
        config.setURLSchemeHandler(self, forURLScheme: "loupe-art")
        let view = WKWebView(frame: .zero, configuration: config)
        view.underPageBackgroundColor = .init(srgbRed: 0.075, green: 0.08, blue: 0.095, alpha: 1)
        view.navigationDelegate = self
        start(view)
        return view
    }
    func stop() {
        ready = false
        load?.cancel()
        pending.removeAll()
        for task in running.values { task.cancel() }
        running.removeAll()
    }
    private var pending = [(ObjectIdentifier, WKURLSchemeTask)]()
    private var running = [ObjectIdentifier: Task<Void,Never>]()
    private var restarted = false

    func start(_ web: WKWebView) {
        view = web
        let images = images
        load = Task { [weak self] in
            do {
                let html = try await GalleryDriver.html(images: images)
                try Task.checkCancellation()
                self?.view?.loadHTMLString(html, baseURL: nil)
            } catch { if !Task.isCancelled { self?.reportFailure() } }
        }
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard !restarted else { reportFailure(); return }
        restarted = true; ready = false
        start(webView)
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.request.url?.absoluteString == "about:blank" ? .allow : .cancel)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ready = true
        refresh()
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as? URLError)?.code != .cancelled { reportFailure() }
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as? URLError)?.code != .cancelled { reportFailure() }
    }
    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        let id = ObjectIdentifier(urlSchemeTask)
        if pending.count >= 96 {
            let dropped = pending.removeFirst()
            dropped.1.didFailWithError(URLError(.cancelled))
        }
        pending.append((id,urlSchemeTask))
        pump()
    }
    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        let id = ObjectIdentifier(urlSchemeTask)
        pending.removeAll { $0.0 == id }
        running.removeValue(forKey:id)?.cancel()
        pump()
    }
    func pump() {
        guard active else { return }
        // Keep the thumbnail pipeline bounded even on a fast scroll.
        while running.count < 3, !pending.isEmpty {
            let (id,job) = pending.removeFirst()
            guard let url = job.request.url else { job.didFailWithError(URLError(.badURL)); continue }
            running[id] = Task { [weak self] in
                defer { self?.running[id] = nil; self?.pump() }
                let image = await self?.image(for: url)
                guard !Task.isCancelled else { return }
                guard let image, let data = await GalleryDriver.jpeg(image) else {
                    if !Task.isCancelled { job.didFailWithError(URLError(.resourceUnavailable)) }
                    return
                }
                guard !Task.isCancelled else { return }
                job.didReceive(URLResponse(url:url,mimeType:"image/jpeg",expectedContentLength:data.count,textEncodingName:nil))
                job.didReceive(data)
                job.didFinish()
            }
        }
    }
}
