import SwiftUI
import WebKit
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
    let crop: Bool
    let filters: SavedCombination
    let scope: Int
    let folder, photo: URL?
    let focus: Int

    func makeCoordinator() -> Driver { Driver() }
    func makeNSView(context: Context) -> WKWebView {
        context.coordinator.makeView()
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
        let count, offline: Int
        let group: String
        let aliases: [String]
        let family: String?
        let attention: Double?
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
    /// Apply the studio and order before paging. The viewer and Open Grid
    /// consume the same ordered rows, including matches beyond the first page.
    enum Order: String, Sendable {
        case mix, studio, title, hits

        @concurrent func arrange(_ rows: [LibraryGroup], studio: String?) async throws
            -> (rows: [LibraryGroup], studios: [(String, Int)]) {
            var buckets = [String: [Int]]()
            for i in rows.indices {
                try Task.checkCancellation()
                buckets[rows[i].studio, default: []].append(i)
            }
            let names = buckets.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            let studios = names.map { ($0, buckets[$0]?.count ?? 0) }
            var indices = (studio.map { [$0] } ?? names).compactMap { buckets[$0] }
            var ordered = [LibraryGroup]()
            if self == .mix && indices.count > 1 {
                ordered.reserveCapacity(rows.count)
                var round = 0
                while !indices.isEmpty {
                    try Task.checkCancellation()
                    for bucket in indices { ordered.append(rows[bucket[round]]) }
                    round += 1
                    indices.removeAll { $0.count == round }
                }
            } else {
                ordered = indices.flatMap { $0.map { rows[$0] } }
                if self == .title || self == .hits {
                    try ordered.sort {
                        try Task.checkCancellation()
                        if self == .hits { return $0.files.count > $1.files.count }
                        return $0.title.localizedStandardCompare($1.title) == .orderedAscending
                    }
                }
            }
            return (ordered, studios)
        }
    }

    @MainActor final class Driver: GalleryDriver {
        override var active: Bool { parent?.active == true }
        private var parent: CollectionWeb?
        private var sets = [Int64: LibrarySet]()
        private var facets = [String: LibraryFacet]()
        private var lastCounts: (filter: LibraryFilter, counts: [String: Int])?
        private var matches = [LibraryGroup]()
        private var raw: (filter: LibraryFilter, mode: LibraryView, rows: [LibraryGroup], offline: Int)?
        private var resultOrder: Order = .mix
        private var resultStudio: String?
        private var resultStudios = [(String, Int)]()
        private var resultStart = 0
        private var generation = 0
        private let defaultsKey = "LibrarySavedCombinations"
        private var bookmarks: [SavedCombination] {
            get { (try? JSONDecoder().decode([SavedCombination].self, from: UserDefaults.standard.data(forKey: defaultsKey) ?? Data())) ?? [] }
            set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: defaultsKey) }
        }
        private var topic: (String, LibraryTopic)?
        private var detail: (Int64, LibraryMap)?
        private var needsData = true
        private var loadedModified: Bool?
        private var saved = [String]()
        private var send: Task<Void,Never>?
        private var render: Task<Void,Never>?
        override func reportFailure() {
            ready = false
            guard let page = parent?.page else { return }
            page.openError = page.russian ? "Коллекции недоступны. Обновите каталог." : "Collections unavailable. Refresh the catalog."
        }
        override func stop() {
            super.stop()
            render?.cancel()
            send?.cancel()
            parent = nil
        }
        override func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            needsData = true
            super.webViewWebContentProcessDidTerminate(webView)
        }
        func update(_ value: CollectionWeb) {
            let old = parent
            parent = value
            let dataChanged = old?.sets != value.sets || old?.facets != value.facets ||
                old?.terms.count != value.terms.count || old?.russian != value.russian || loadedModified != value.modified
            let changes = saved != value.favorites
            saved = value.favorites
            loadedModified = value.modified
            if dataChanged { needsData = true; lastCounts = nil; raw = nil }
            if value.route != .search { raw = nil }
            if old?.filters != value.filters || old?.scope != value.scope {
                resultStart = 0
                if value.filters.labels.isEmpty { resultStudio = nil }
                if value.filters.mode == 0 && resultOrder == .hits { resultOrder = .mix }
            }
            if !value.active { render?.cancel(); return }
            pump()
            if ready, value.route == .search, old?.focus != value.focus {
                view?.evaluateJavaScript("document.querySelector('.filters input')?.focus()")
            }
            if ready, old?.crop != value.crop { view?.evaluateJavaScript("window.cropTiles?.(\(value.crop))") }
            if dataChanged || old?.filters != value.filters || old?.scope != value.scope ||
                old?.folder != value.folder || old?.photo != value.photo || old?.route != value.route || old?.active != true || changes { refresh() }
            else if ready, old?.size != value.size { view?.evaluateJavaScript("window.resizeTiles?.(\(value.size))") }
        }
        private func title(_ key: String) -> String {
            LibraryObjects.title(key, terms: parent?.terms ?? [:], russian: parent?.russian == true)
        }
        private func group(_ key: String) -> String {
            if key.hasPrefix("person:") { return "people" }
            if key.hasPrefix("object:") { return "objects" }
            if key.hasPrefix("visible:") || key.hasPrefix("count:") { return "counts" }
            if key.hasPrefix("event:") { return "events" }
            return parent?.terms[key]?.group ?? "stories"
        }
        override func refresh() {
            guard let p = parent, ready, p.active else { return }
            if needsData {
                send?.cancel()
                sets = Dictionary(uniqueKeysWithValues: p.sets.map { ($0.id, $0) })
                facets = Dictionary(uniqueKeysWithValues: p.facets.map { ($0.id, $0) })
                let tags = p.facets.compactMap { facet -> Tag? in
                    let section = group(facet.id)
                    let term = p.terms[facet.id]
                    return Tag(key: facet.id, name: title(facet.id), count: facet.count, offline: facet.offline, group: section,
                               aliases: term.map { [$0.en, $0.ru] + $0.aliases } ?? [facet.id],
                               family: LibraryObjects.family(facet.id),
                               attention: LibraryObjects.attention(facet.id, terms: p.terms))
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
            generation += 1
            matches = []
            render = Task { [weak self] in
                guard let self, let view, !Task.isCancelled else { return }
                let name: String
                var args: [String:Any] = ["ru":p.russian, "crop":p.crop, "size":p.size, "modified":p.modified,
                    "saved":p.sets.filter { saved.contains($0.favoriteKey) }.map(\.id)]
                do {
                    if let current = topic?.0, p.route != .topic(current) { topic = nil }
                    switch p.route {
                    case .people: name = "people"
                    case .genres: name = "genres"
                    case .topic(let key):
                        name = "topic"
                        let results = try await p.store.collectionTopic(key, sets: p.sets)
                        try Task.checkCancellation()
                        topic = (key, results)
                        args["value"] = key
                        args["title"] = title(key)
                        args["group"] = group(key)
                        args["albums"] = results.albums.map { id, album in
                            ["id": id, "count": album.ids.count, "offline": album.offline] as [String: Any]
                        }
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
                        if let photo = p.page.photo, let folder = m.folder,
                           photo.deletingLastPathComponent().quicklyStandardized.path == folder.quicklyStandardized.path,
                           let index = m.names.firstIndex(of: photo.lastPathComponent) {
                            args["frame"] = index
                        }
                        args["tracks"] = m.hits.map {
                            ["key": $0.key, "name": title($0.key), "group": group($0.key),
                             "hits": $0.value, "scores": m.scores[$0.key] ?? []] as [String: Any]
                        }
                    case .search:
                        name = "search"
                        args["labels"] = p.filters.labels
                        args["names"] = p.filters.labels.map(title)
                        args["mode"] = p.filters.mode
                        args["whole"] = p.filters.wholeSet
                        args["scope"] = p.scope
                        args["folder"] = p.folder != nil
                        args["photo"] = p.photo != nil
                        args["generation"] = generation
                        let saved = bookmarks
                        args["pinned"] = saved.contains(p.filters)
                        args["bookmarks"] = saved.map { ["name": $0.labels.map(title).joined(separator: " + "), "mode": $0.mode, "whole": $0.wholeSet] as [String:Any] }
                    }
                    args["name"] = name
                    try Task.checkCancellation()
                    _ = try await view.callAsyncJavaScript("window.route(data)", arguments:["data":args], in:nil, contentWorld:.page)
                    try Task.checkCancellation()
                    if p.route == .search { try await runFilter(p, view) }
                } catch { if !Task.isCancelled { p.page.openError = error.localizedDescription } }
            }
        }

        override func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let p = parent, p.active,
                  let data = message.body as? [String:Any], let action = data["action"] as? String else { return }
            let key = data["key"] as? String ?? ""
            let id = (data["id"] as? NSNumber)?.int64Value ?? -1
            let item = sets[id]
            switch action {
            case "year": if let item { p.page.push(.year(p.modified ? Calendar.current.component(.year, from: item.modified) : item.year)) }
            case "studio": if let item { p.page.push(.studio(item.studio)) }
            case "set": if let item { p.page.push(.set(item)) }
            case "people": p.page.push(.people)
            case "genres": p.page.push(.genres)
            case "topic":
                if facets[key] != nil || detail?.1.hits[key] != nil { p.page.push(.topic(key)) }
            case "match":
                guard let item, p.route == .topic(key), topic?.0 == key,
                      let album = topic?.1.albums[id], !album.offline,
                      let index = data["index"] as? Int, album.ids.indices.contains(index) else { return }
                let file = album.ids[index]
                p.page.search?.cancel()
                p.page.search = Task {
                    do {
                        let map = try await p.store.collectionMap(item)
                        try Task.checkCancellation()
                        guard p.page.active, p.page.route == .topic(key) else { return }
                        guard let frame = map.ids.firstIndex(of: file), map.folder != nil else {
                            p.page.openError = p.russian ? "Фото недоступно. Обновите каталог." : "Photo unavailable. Refresh the index."
                            return
                        }
                        let matches = map.photos(map.hits[key] ?? []).compactMap { $0.files.first }
                        let selected = map.photos([frame]).first?.files.first
                        guard let selected, matches.contains(selected) else { return }
                        p.page.openFrame?(matches, selected)
                    } catch { if !Task.isCancelled { p.page.openError = error.localizedDescription } }
                }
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
                guard facets[key] != nil || detail?.1.hits[key] != nil else { return }
                p.page.scope = 0
                p.page.filters.add(key)
                p.page.push(.search)
            case "edit":
                guard p.route == .search, p.page.route == .search else { return }
                edit(p, key, data)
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


        private func runFilter(_ p: CollectionWeb, _ web: WKWebView) async throws {
            var f = LibraryFilter()
            f.labels = Set(p.filters.labels)
            f.wholeSet = p.filters.wholeSet && p.scope != 2
            if p.scope == 1 { f.folder = p.folder }
            if p.scope == 2 { f.photo = p.photo }
            var data: [String:Any] = ["generation":generation]
            if f != LibraryFilter() {
                if lastCounts?.filter != f {
                    let options = try await p.store.libraryFacets(f)
                    try Task.checkCancellation()
                    lastCounts = (f, Dictionary(uniqueKeysWithValues: options.map { ($0.id, $0.count) }))
                }
                data["counts"] = lastCounts?.counts
            }
            if !f.labels.isEmpty, let mode = LibraryView(rawValue:p.filters.mode) {
                if raw?.filter != f || raw?.mode != mode {
                    let result = try await p.store.librarySearch(kinds: [], label: nil, minimum: 0.5, view: mode, filter: f)
                    try Task.checkCancellation()
                    raw = (f, mode, result.groups, result.offline)
                }
                guard let raw else { return }
                let result = try await resultOrder.arrange(raw.rows, studio: resultStudio)
                try Task.checkCancellation()
                matches = result.rows
                resultStudios = result.studios
                data["offline"] = raw.offline
                data["studios"] = result.studios.map { ["name": $0.0, "count": $0.1] as [String:Any] }
                data["studio"] = resultStudio
                data["order"] = resultOrder.rawValue
            } else {
                raw = nil
                resultStudios = []
            }
            try await sendPage(matches.indices.contains(resultStart) ? resultStart : 0, web, data: data)
        }

        private func sendPage(_ start: Int, _ web: WKWebView, data: [String:Any]) async throws {
            resultStart = start
            var payload = data
            payload["total"] = matches.count
            payload["start"] = start
            payload["rows"] = matches.dropFirst(start).prefix(48).map { group in
                ["studio":group.studio, "title":group.title, "count":group.files.count, "last":group.files.last?.lastPathComponent ?? ""] as [String:Any]
            }
            _ = try await web.callAsyncJavaScript("window.filtered(data)", arguments:["data":payload], in:nil, contentWorld:.page)
        }

        private func edit(_ p: CollectionWeb, _ key: String, _ data: [String:Any]) {
            let i = data["value"] as? Int ?? -1
            var f = p.page.filters
            switch key {
            case "label":
                guard let label = data["value"] as? String else { return }
                if f.labels.contains(label) { f.labels.removeAll { $0 == label } }
                else if facets[label] != nil { f.add(label) }
                if p.page.scope == 2 { p.page.scope = 1 }
            case "mode": if LibraryView(rawValue:i) != nil { f.mode = i }
            case "whole": f.wholeSet.toggle()
            case "scope":
                if i == 0 || (i == 1 && p.folder != nil) || (i == 2 && p.photo != nil) { p.page.scope = i }
            case "clear": f.labels = []; p.page.scope = 0; resultStudio = nil
            case "save":
                guard !f.labels.isEmpty else { return }
                bookmarks = bookmarks.contains(f) ? bookmarks.filter { $0 != f } : [f] + bookmarks
                refresh()
            case "restore":
                let saved = bookmarks
                guard saved.indices.contains(i), LibraryView(rawValue:saved[i].mode) != nil else { return }
                f = saved[i]; p.page.scope = 0; resultStudio = nil
            case "order", "studio":
                guard data["generation"] as? Int == generation else { return }
                if key == "order" {
                    guard let name = data["value"] as? String, let order = Order(rawValue: name) else { return }
                    resultOrder = order
                } else {
                    guard i == -1 || resultStudios.indices.contains(i) else { return }
                    resultStudio = i == -1 ? nil : resultStudios[i].0
                }
                resultStart = 0
                refresh()
                return
            case "page", "open", "show":
                guard data["generation"] as? Int == generation, f == p.filters, p.page.scope == p.scope,
                      let mode = LibraryView(rawValue:f.mode), !matches.isEmpty else { return }
                if key == "show" { p.show(matches, mode, f.labels.map(title).joined(separator: " + ")); return }
                guard matches.indices.contains(i) else { return }
                if key == "page", let view {
                    render?.cancel()
                    render = Task { try? await sendPage(i, view, data:["generation":generation]) }
                } else if let first = matches[i].files.first {
                    p.page.openFrame?(mode == .photos ? matches.compactMap { $0.files.first } : matches[i].files, first)
                }
            default: return
            }
            if !f.labels.contains(where: { $0.hasPrefix("person:") }) { f.wholeSet = false }
            p.page.filters = f
        }

        override func image(for url: URL) async -> CGImage? {
            guard let p = parent else { return nil }
            let parts = url.pathComponents.dropFirst().map { $0 }
            let set = Int64(parts.first ?? "").flatMap { sets[$0] }
            let track = detail
            let label = url.query.flatMap { $0.removingPercentEncoding }
            let tag = label.flatMap { facets[$0] }
            let album = label == topic?.0 ? set.flatMap { topic?.1.albums[$0.id] } : nil
            let image: CGImage?
            switch url.host {
            case "card": image = if let set { await p.store.collectionCover(set) } else { nil }
            case "art": image = if let set { await p.store.facetCover(set.covers, side: 640) } else { nil }
            case "frame":
                if let (key,m) = track, key == set?.id, parts.count == 2, let index = Int(parts[1]), m.ids.indices.contains(index) {
                    image = await p.store.facetCover([m.ids[index]])
                } else { image = nil }
            case "result":
                guard parts.count == 2, Int(parts[0]) == generation, let i = Int(parts[1]),
                      matches.indices.contains(i), let file = matches[i].files.first else { return nil }
                image = await p.store.cover(file, maxPixel: 640)
            case "tag", "tagfit":
                image = if let tag { await p.store.labelCover(tag, portrait: url.host == "tag") } else { nil }
            case "match":
                if let album, parts.count == 2, let index = Int(parts[1]), album.ids.indices.contains(index) {
                    image = await p.store.facetCover([album.ids[index]], cachedOnly: album.offline, side: 640)
                } else { image = nil }
            default: image = nil
            }
            return image
        }
    }
}
