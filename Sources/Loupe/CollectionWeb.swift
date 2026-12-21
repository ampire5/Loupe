import SwiftUI
import WebKit
import ImageIO
import LoupeCore

private extension LibrarySet {
    /// Hide redundant date and source identifiers in display titles only.
    var displayName: String {
        var text = title[...]
        if month > 0 { text = text.dropFirst(10).drop(while: { $0.isWhitespace }) }
        if text.first == "[", let end = text.firstIndex(of: "]"),
           text[text.startIndex...end].dropFirst().dropLast().allSatisfy(\.isNumber) {
            text = text[text.index(after: end)...].drop(while: { $0.isWhitespace })
        }
        if text.hasSuffix("_photos") { text = text.dropLast(7) }
        return text.isEmpty ? title : String(text)
    }
}

/// Only bundled code and catalog-scoped, opaque image requests cross this boundary.
struct CollectionWeb: NSViewRepresentable {
    let page: CategoryPageState
    let store: ThumbnailStore
    let sets: [LibrarySet]
    let facets: [LibraryFacet]
    let terms: [String: LibraryTerm]
    let route: CollectionRoute
    let active: Bool
    let size: Double
    let russian: Bool
    @Binding var modified: Bool
    @Binding var favorites: [String]
    let show: ([LibraryGroup], LibraryView, String) -> Void
    let select: (String, Bool) -> Void

    func makeCoordinator() -> Driver { Driver() }
    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(context.coordinator, name: "collection")
        config.setURLSchemeHandler(context.coordinator, forURLScheme: "loupe-art")
        let view = WKWebView(frame: .zero, configuration: config)
        view.underPageBackgroundColor = .init(srgbRed: 0.075, green: 0.08, blue: 0.095, alpha: 1)
        view.navigationDelegate = context.coordinator
        context.coordinator.start(view)
        return view
    }
    func updateNSView(_ view: WKWebView, context: Context) { context.coordinator.update(self) }
    static func dismantleNSView(_ view: WKWebView, coordinator: Driver) {
        coordinator.stop()
        view.configuration.userContentController.removeScriptMessageHandler(forName: "collection")
        view.navigationDelegate = nil
        view.stopLoading()
    }

    private struct Card: Encodable {
        let id: Int64
        let name, studio: String
        let count, year, month, day: Int
    }
    private struct Tag: Encodable {
        let key, name: String
        let count: Int
        let group: String
    }
    private struct Overview: Encodable {
        let cards: [Card]
        let labels: [Tag]
    }
    @concurrent private static func overview(_ sets: [LibrarySet], _ tags: [Tag], _ modified: Bool) async throws -> String {
        let calendar = Calendar.current
        let cards = try sets.map { s in
            try Task.checkCancellation()
            let d = calendar.dateComponents([.year, .month, .day], from: s.modified)
            return Card(id: s.id, name: s.displayName, studio: s.studio, count: s.count,
                        year: modified ? d.year ?? 0 : s.year, month: modified ? d.month ?? 0 : s.month,
                        day: modified ? d.day ?? 0 : s.day)
        }
        return String(decoding: try JSONEncoder().encode(Overview(cards: cards, labels: tags)), as: UTF8.self)
    }
    @concurrent private static func html() async throws -> String {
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
        <style>body{margin:0;background:#131418;color:white}</style><body><script>\(script)</script>
        """
    }
    @concurrent private static func jpeg(_ image: CGImage) async -> Data? {
        guard !Task.isCancelled else { return nil }
        let data = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.87] as CFDictionary)
        return CGImageDestinationFinalize(out) ? data as Data : nil
    }

    @MainActor final class Driver: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKURLSchemeHandler {
        private weak var view: WKWebView?
        private var parent: CollectionWeb?
        private var sets = [Int64: LibrarySet]()
        private var facets = [String: LibraryFacet]()
        private var detail: (Int64, LibraryMap)?
        private var ready = false
        private var needsData = true
        private var loadedModified: Bool?
        private var saved = [String]()
        private var load: Task<Void,Never>?
        private var send: Task<Void,Never>?
        private var render: Task<Void,Never>?
        private var pending = [(ObjectIdentifier, WKURLSchemeTask)]()
        private var running = [ObjectIdentifier: Task<Void,Never>]()
        private var restarted = false

        func start(_ web: WKWebView) {
            view = web
            load = Task { [weak self] in
                do {
                    let html = try await CollectionWeb.html()
                    try Task.checkCancellation()
                    self?.view?.loadHTMLString(html, baseURL: nil)
                } catch { if !Task.isCancelled { self?.reportFailure() } }
            }
        }
        private func reportFailure() {
            ready = false
            guard let page = parent?.page else { return }
            page.openError = page.russian ? "Коллекции недоступны. Обновите каталог." : "Collections unavailable. Refresh the catalog."
        }
        func stop() {
            ready = false
            load?.cancel(); render?.cancel(); send?.cancel()
            pending.removeAll()
            for task in running.values { task.cancel() }
            running.removeAll()
            parent = nil
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            guard !restarted else { reportFailure(); return }
            restarted = true; ready = false; needsData = true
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
        func update(_ value: CollectionWeb) {
            let old = parent
            parent = value
            let dataChanged = old?.sets != value.sets || old?.facets.count != value.facets.count ||
                old?.terms.count != value.terms.count || old?.russian != value.russian || loadedModified != value.modified
            let changes = saved != value.favorites
            saved = value.favorites
            loadedModified = value.modified
            if dataChanged { needsData = true }
            if !value.active { render?.cancel(); return }
            pump()
            if dataChanged || old?.route != value.route || old?.active != true || changes { refresh() }
            else if ready, old?.size != value.size { view?.evaluateJavaScript("window.resizeTiles?.(\(value.size))") }
        }
        private func title(_ key: String) -> String {
            if let term = parent?.terms[key] { return parent?.russian == true ? term.ru : term.en }
            return key.hasPrefix("person:") ? String(key.dropFirst(7)) : key
        }
        private func group(_ key: String) -> String {
            if key.hasPrefix("person:") { return "people" }
            if key.hasPrefix("visible:") || key.hasPrefix("count:") { return "counts" }
            if key.hasPrefix("event:") { return "events" }
            return parent?.terms[key]?.group ?? "stories"
        }
        private func refresh() {
            guard let p = parent, ready, p.active else { return }
            if needsData {
                send?.cancel()
                sets = Dictionary(uniqueKeysWithValues: p.sets.map { ($0.id, $0) })
                facets = Dictionary(uniqueKeysWithValues: p.facets.map { ($0.id, $0) })
                let tags = p.facets.compactMap { facet -> Tag? in
                    let section = group(facet.id)
                    guard !["counts", "cast", "lab"].contains(section) else { return nil }
                    return Tag(key: facet.id, name: title(facet.id), count: facet.count, group: section)
                }
                send = Task { [weak self] in
                    do {
                        let json = try await CollectionWeb.overview(p.sets, tags, p.modified)
                        try Task.checkCancellation()
                        guard let self, let view else { return }
                        _ = try await view.callAsyncJavaScript("window.catalog(JSON.parse(json))", arguments: ["json":json], in:nil, contentWorld:.page)
                        try Task.checkCancellation()
                        needsData = false
                        refresh()
                    } catch { if !Task.isCancelled { self?.reportFailure() } }
                }
                return
            }
            render?.cancel()
            render = Task { [weak self] in
                guard let self, let view else { return }
                let name: String
                var args: [String:Any] = ["ru":p.russian, "size":p.size, "modified":p.modified,
                    "saved":p.sets.filter { saved.contains($0.favoriteKey) }.map(\.id)]
                do {
                    switch p.route {
                    case .home: name = "home"
                    case .sets: name = "sets"
                    case .studios: name = "studios"
                    case .years: name = "years"
                    case .studio(let studio): name = "studio"; args["value"] = studio
                    case .year(let year): name = "year"; args["value"] = year
                    case .set(let item):
                        name = "detail"
                        args["value"] = item.id
                        let m = try await p.store.collectionMap(item)
                        try Task.checkCancellation()
                        detail = (item.id, m)
                        args["offline"] = m.folder == nil
                        args["length"] = m.ids.count
                        args["tracks"] = m.hits.map {
                            ["key": $0.key, "name": title($0.key), "group": group($0.key),
                             "hits": $0.value, "scores": m.scores[$0.key] ?? []] as [String: Any]
                        }
                    case .search: return
                    }
                    args["name"] = name
                    try Task.checkCancellation()
                    _ = try await view.callAsyncJavaScript("window.route(data)", arguments:["data":args], in:nil, contentWorld:.page)
                } catch { if !Task.isCancelled { p.page.openError = error.localizedDescription } }
            }
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let p = parent, p.active,
                  let data = message.body as? [String:Any], let action = data["action"] as? String else { return }
            let key = data["key"] as? String ?? ""
            let id = (data["id"] as? NSNumber)?.int64Value ?? -1
            let item = sets[id]
            switch action {
            case "year": if let item { p.page.push(.year(p.modified ? Calendar.current.component(.year, from: item.modified) : item.year)) }
            case "studio": if let item { p.page.push(.studio(item.studio)) }
            case "set": if let item { p.page.push(.set(item)) }
            case "years": p.page.push(.years)
            case "studios": p.page.push(.studios)
            case "sets": p.page.push(.sets)
            case "modified": p.modified.toggle(); update(p)
            case "open": if let item { p.page.open(item, using:p.store) }
            case "heart":
                if let item {
                    var values = p.favorites
                    if values.contains(item.favoriteKey) { values.removeAll { $0 == item.favoriteKey } }
                    else { values.append(item.favoriteKey) }
                    p.favorites = values
                    update(p)
                }
            case "search": p.page.push(.search)
            case "filter", "add":
                if facets[key] != nil || detail?.1.hits[key] != nil { p.select(key, action == "add") }
            case "frame":
                guard let item, p.route == .set(item), let (current, m) = detail, current == id,
                      let index = data["index"] as? Int, m.ids.indices.contains(index) else { return }
                p.page.viewFrame(m, index: index)
            case "photo", "subset":
                guard let item, p.route == .set(item), let (current,m) = detail, current == id, let indices = m.hits[key] else { return }
                if action == "photo", let index = data["index"] as? Int, indices.contains(index) {
                    p.page.viewFrame(m, index:index)
                } else if action == "subset", m.folder != nil {
                    p.show(m.photos(indices), .photos, item.displayName + " · " + title(key))
                }
            default: break
            }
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
        private func pump() {
            guard let p = parent, p.active else { return }
            // Keep the thumbnail pipeline bounded even on a fast scroll.
            while running.count < 3, !pending.isEmpty {
                let (id,job) = pending.removeFirst()
                guard let url = job.request.url else { job.didFailWithError(URLError(.badURL)); continue }
                let parts = url.pathComponents.dropFirst().map { $0 }
                let set = Int64(parts.first ?? "").flatMap { sets[$0] }
                let track = detail
                let label = url.query.flatMap { $0.removingPercentEncoding }
                let tag = label.flatMap { facets[$0] }
                running[id] = Task { [weak self] in
                    defer { self?.running[id] = nil; self?.pump() }
                    let image: CGImage?
                    switch url.host {
                    case "card": image = if let set { await p.store.collectionCover(set) } else { nil }
                    case "art": image = if let set { await p.store.facetCover(set.covers) } else { nil }
                    case "frame":
                        if let (key,m) = track, key == set?.id, parts.count == 2, let index = Int(parts[1]), m.ids.indices.contains(index) {
                            image = await p.store.facetCover([m.ids[index]])
                        } else { image = nil }
                    case "tag":
                        if let tag {
                            if tag.id.hasPrefix("person:"), let face = await p.store.portraitCover(tag.covers) { image = face }
                            else { image = await p.store.facetCover(tag.covers) }
                        } else { image = nil }
                    default: image = nil
                    }
                    guard !Task.isCancelled else { return }
                    guard let image, let data = await CollectionWeb.jpeg(image) else {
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
}
