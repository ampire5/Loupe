import SwiftUI
import WebKit
import LoupeCore

/// One retained page per submitted query. Only append new metadata. All network
/// requests and navigation remain in the source-ordered native sequence.
struct WebResults: NSViewRepresentable {
    let search: WebImageSearch
    let count: Int
    let loading, more: Bool
    let error: String?
    let warnings: [String]
    let active: Bool
    @Binding var size: WebImageThumbnailSize
    @Binding var captions: Bool
    @Binding var crop: Bool
    let open: (WebImageResult, WebImageSearch) -> Void

    func makeCoordinator() -> Driver { Driver() }
    func makeNSView(context: Context) -> WKWebView { context.coordinator.makeView() }
    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.refresh()
    }
    static func dismantleNSView(_ view: WKWebView, coordinator: Driver) {
        coordinator.stop()
        view.configuration.userContentController.removeScriptMessageHandler(forName: "collection")
        view.navigationDelegate = nil
        view.stopLoading()
    }

    @MainActor final class Driver: GalleryDriver {
        var parent: WebResults?
        private var sent = 0
        private var failed = false
        override var active: Bool { parent?.active == true }
        override var images: Bool { true }
        override func stop() { super.stop(); parent = nil }
        override func reportFailure() {
            guard !failed else { return }; failed = true
            view?.loadHTMLString("<p style='color:gray'>Cannot display images. Submit the search again.</p>", baseURL: nil)
        }
        override func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            sent = 0
            super.webViewWebContentProcessDidTerminate(webView)
        }
        override func refresh() {
            guard !failed, let p = parent, ready, active, let view else { return }
            pump()
            let rows = p.search.results[sent..<p.count].map { r in
                ["title": r.title, "host": r.sourceURL?.host ?? r.originalURL.host ?? "",
                 "engines": r.engines, "preview": r.thumbnailURL != nil,
                 "w": r.resolution?.width ?? 0, "h": r.resolution?.height ?? 0] as [String: Any]
            }
            let data: [String: Any] = ["query": p.search.query, "rows": rows, "start": sent,
                "size": p.size.width, "captions": p.captions, "crop": p.crop, "more": p.more,
                "loading": p.loading, "error": p.error ?? "", "warnings": p.warnings,
                "restricted": p.search.minimumResolution != .any]
            sent = p.count
            view.callAsyncJavaScript("window.results(data)", arguments: ["data":data], in: nil, in: .page) { [weak self] result in
                if case .failure = result, self?.ready == true { self?.reportFailure() }
            }
        }
        override func image(for url: URL) async -> CGImage? {
            guard url.host == "web", let p = parent, let i = Int(url.lastPathComponent),
                  p.search.results.indices.contains(i), let thumb = p.search.results[i].thumbnailURL else { return nil }
            return try? await WebImageFiles.preview(thumb)
        }
        override func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, active, let p = parent,
                  let body = message.body as? [String: Any], let action = body["action"] as? String else { return }
            switch action {
            case "open":
                guard let i = body["value"] as? Int, p.search.results.indices.contains(i) else { return }
                p.open(p.search.results[i], p.search)
            case "more", "retry": p.search.loadNext(retry: action == "retry")
            case "size":
                if let n = body["value"] as? Int, let size = WebImageThumbnailSize.allCases.first(where: { $0.width == CGFloat(n) }) {
                    p.size = size
                }
            case "crop": p.crop.toggle()
            case "captions": p.captions.toggle()
            default: break
            }
        }
    }
}
