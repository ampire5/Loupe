import SwiftUI
import LoupeCore

import HomeScreenKit

@MainActor @Observable final class CategoryPageState {
    @ObservationIgnored var scrollTargets: [CollectionRoute: Int64] = [:]
    var route: CollectionRoute = .home
    var history: [CollectionRoute] = []
    var future: [CollectionRoute] = []
    var webEnabled = !UserDefaults.standard.bool(forKey: "CollectionUseNative")
    var openFrame: (([URL], URL) -> Void)?
    func viewFrame(_ map: LibraryMap, index: Int) {
        guard active, let folder = map.folder, map.names.indices.contains(index) else { return }
        let urls = map.names.map { folder.appendingPathComponent($0, isDirectory: false) }
        openFrame?(urls, urls[index])
    }
    @discardableResult func forward() -> Bool {
        guard let next = future.popLast() else { return false }
        search?.cancel()
        history.append(route)
        route = next
        return true
    }
    var featureID: Int64?
    var openError = ""
    func open(_ item: LibrarySet, using store: ThumbnailStore) {
        search?.cancel()
        openError = ""
        search = Task { [weak self] in
            do {
                let map = try await store.collectionMap(item)
                try Task.checkCancellation()
                guard let self, active else { return }
                guard let folder = map.folder else {
                    openError = russian ? "Диск не подключён" : "Volume offline"
                    return
                }
                openFolder?(folder)
            } catch { if !Task.isCancelled { self?.openError = error.localizedDescription } }
        }
    }
    var openFolder: ((URL) -> Void)?
    func push(_ next: CollectionRoute) {
        guard next != route else { return }
        search?.cancel()
        openError = ""
        future.removeAll()
        history.append(route)
        route = next
    }
    @discardableResult func back() -> Bool {
        guard let prev = history.popLast() else { return false }
        search?.cancel()
        future.append(route)
        route = prev
        return true
    }
    var active = false
    var russian = false
    var folder: URL?
    var photo: URL?
    var scope = 0
    var focus = 0
    var search: Task<Void, Never>?
}

@MainActor final class LibraryPage: NSView {
    static let sourceID = "people-categories"
    static let location = BrowserLocation.source(sourceID)
    let state = CategoryPageState()
    private let language: () -> Bool
    var tabVisible = true { didSet { updateActivity() } }
    var active: Bool { state.active }

    init(store: ThumbnailStore, language: @escaping () -> Bool,
         show: @escaping ([LibraryGroup], LibraryView, String) -> Void) {
        self.language = language
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 0.075, green: 0.08, blue: 0.095, alpha: 1).cgColor
        let content = NSHostingView(rootView: LibraryBrowser(store: store, page: state, show: show))
        content.sizingOptions = []
        content.autoresizingMask = [.width, .height]
        content.frame = bounds
        addSubview(content)
    }

    required init?(coder: NSCoder) { nil }

    func setContext(_ folder: URL, photo: URL?) {
        if state.photo != photo || state.folder != folder { state.scope = 0 }
        state.folder = folder
        state.photo = photo
    }

    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool {
        DispatchQueue.main.async { [weak self] in
            guard let self, active, window?.firstResponder === self else { return }
            state.focus += 1
        }
        return true
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); updateActivity() }
    override func viewDidHide() { super.viewDidHide(); updateActivity() }
    override func viewDidUnhide() { super.viewDidUnhide(); updateActivity() }

    private func updateActivity() {
        let visible = window != nil && tabVisible && !isHiddenOrHasHiddenAncestor
        guard visible != active else { return }
        if visible { state.russian = language() } else { state.search?.cancel() }
        state.active = visible
    }
}

struct CategoryTile: View {
    let facet: LibraryFacet
    let title: String
    let subtitle: String
    let store: ThumbnailStore
    let chosen: Bool
    let featured: Bool
    let size: Double
    let active: Bool
    let combine: () -> Void
    let action: () -> Void
    @State private var image: CGImage?
    @State private var preview: CGImage?
    @State private var index: Int?
    @State private var loaded: [Int64] = []

    private func cover(_ ids: [Int64], cachedOnly: Bool) async -> CGImage? {
        if facet.id.hasPrefix("person:"), let portrait = await store.portraitCover(ids) { return portrait }
        return await store.facetCover(ids, cachedOnly: cachedOnly)
    }

    var body: some View {
        let samples = Array(facet.covers.prefix(7))
        let shape = RoundedRectangle(cornerRadius: featured ? 17 : 12, style: .continuous)
        Button {
            if NSEvent.modifierFlags.contains(.shift) { combine() } else { action() }
        } label: {
            GeometryReader { geo in
                ZStack(alignment: .bottomLeading) {
                    Color.teal.opacity(0.13)
                    if let picture = preview ?? image {
                        Image(decorative: picture, scale: 1).resizable().scaledToFill()
                            .frame(width: geo.size.width, height: geo.size.height).clipped()
                    } else {
                        Image(systemName: facet.id.hasPrefix("person:") ? "person.crop.circle" : "photo.stack")
                            .font(.largeTitle).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    LinearGradient(colors: [.clear, .black.opacity(0.88)], startPoint: .init(x: 0.5, y: 0.22), endPoint: .bottom)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(featured ? .title.bold() : .headline).lineLimit(2)
                        Text(subtitle).font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.85))
                        if samples.count > 1 {
                            HStack(spacing: 3) {
                                ForEach(samples.indices, id: \.self) { i in
                                    Capsule().fill(.white.opacity(index == i ? 1 : 0.32)).frame(height: 3)
                                }
                            }.padding(.top, 5)
                        }
                    }.foregroundStyle(.white).padding(featured ? 18 : 12)
                }
                .clipShape(shape)
                .overlay { shape.strokeBorder(chosen ? Color.accentColor : .white.opacity(index == nil ? 0.09 : 0.6), lineWidth: chosen ? 3 : 1) }
                .contentShape(shape)
                .onContinuousHover { phase in
                    if case .active(let pt) = phase, samples.count > 1 {
                        index = min(samples.count - 1, max(0, Int(pt.x / max(1, geo.size.width) * CGFloat(samples.count))))
                    } else { index = nil }
                }
            }.frame(height: featured ? max(180, size) : size * 0.77)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title + " · " + subtitle)
        .overlay(alignment: .topTrailing) {
            Button(action: combine) {
                Image(systemName: chosen ? "checkmark.circle.fill" : "plus.circle.fill")
                    .font(.title2).foregroundStyle(.white, chosen ? Color.accentColor : .black.opacity(0.75))
                    .frame(width: 32, height: 32)
            }.buttonStyle(.plain).padding(4)
            .help(chosen ? "Remove filter" : "Add filter ⇧")
        }
        .task(id: active ? facet.covers : nil) {
            index = nil
            guard active, loaded != facet.covers else { return }
            image = nil
            loaded = []
            let cover = await cover(facet.covers, cachedOnly: false)
            if !Task.isCancelled, let cover { image = cover; loaded = facet.covers }
        }
        .task(id: index) {
            guard let index, samples.indices.contains(index), active else { preview = nil; return }
            do { try await Task.sleep(for: .milliseconds(65)) } catch { return }
            let cover = await cover([samples[index]], cachedOnly: true)
            if !Task.isCancelled { preview = cover }
        }
    }
}

private struct SavedCombination: Codable, Hashable {
    let labels: [String]
    let wholeSet: Bool
    let mode: Int
}

private struct CategoryRequest: Equatable {
    let filter: LibraryFilter
    let revision: Int
}

struct LibraryBrowser: View {
    let store: ThumbnailStore
    @Bindable var page: CategoryPageState
    private var folder: URL? { page.folder }
    private var photo: URL? { page.photo }
    private var russian: Bool { page.russian }
    private var scope: Int { page.scope }
    let show: ([LibraryGroup], LibraryView, String) -> Void

    @AppStorage("LibrarySavedCombinations") private var savedData = Data()
    @AppStorage("CollectionTileSize") private var tileSize = 195.0
    @AppStorage("CollectionModificationDates") private var byModification = false
    @AppStorage("CollectionFavoriteSets") private var favoriteData = Data()
    @State private var context: ThumbnailLocation?
    @State private var sets = [LibrarySet]()
    @State private var loadedRevision = -1
    @State private var lastFacets: CategoryRequest?
    @State private var query = ""
    @State private var chosen: [String] = []
    @State private var terms: [String: LibraryTerm] = [:]
    @State private var homeFacets = [LibraryFacet]()
    @State private var homeRevision = -1
    @State private var facets: [LibraryFacet] = []
    @State private var revision = 0
    @State private var seenRevision: Int?
    @State private var section = 0
    @State private var mode = 0
    @State private var wholeSet = false
    @State private var loading = true
    @State private var busy = false
    @State private var error = ""

    @FocusState private var focused: Bool

    private func tr(_ en: String, _ ru: String) -> String { russian ? ru : en }

    private var sections: [(String, String)] {
        [("people", tr("People", "Люди")), ("stories", tr("Actions", "Действия")),
         ("episodes", tr("Scene context", "Контекст эпизода")), ("poses", tr("Poses", "Позы")),
         ("counts", tr("Visible people", "Фигуры в кадре")), ("cast", tr("Set participants", "Участники сета")),
         ("camera", tr("Camera", "Ракурс и план")), ("events", tr("Events", "События")), ("objects", tr("Objects", "Объекты")),
         ("themes", tr("Genres & themes", "Жанры и темы")), ("other", tr("Other", "Другие")),
         ("lab", tr("Experiments", "Эксперименты"))]
    }

    private func term(_ key: String) -> LibraryTerm {
        if let value = terms[key] { return value }
        let person = key.hasPrefix("person:")
        let name = person ? String(key.dropFirst(7)) : key
        return LibraryTerm(en: name, ru: name, group: person ? "people" : "other")
    }
    private func title(_ key: String) -> String { let t = term(key); return russian ? t.ru : t.en }
    private var hasPerson: Bool { chosen.contains { $0.hasPrefix("person:") } }
    private var filter: LibraryFilter {
        var f = LibraryFilter()
        f.labels = Set(chosen)
        f.wholeSet = wholeSet && scope != 2
        if scope == 1 { f.folder = folder }
        if scope == 2 { f.photo = photo }
        return f
    }
    private func choose(_ key: String) {
        if chosen.contains(key) { chosen.removeAll { $0 == key } }
        else { chosen.append(key) }
        if scope == 2 { page.scope = 1 }
        error = ""
        query = ""
    }

    private var bookmarks: some View {
        let saved = (try? JSONDecoder().decode([SavedCombination].self, from: savedData)) ?? []
        let current = SavedCombination(labels: chosen.sorted(), wholeSet: hasPerson && filter.wholeSet, mode: mode)
        let pinned = saved.contains(current)
        return HStack(spacing: 6) {
            if !chosen.isEmpty {
                Button {
                    let next = pinned ? saved.filter { $0 != current } : [current] + saved
                    if let data = try? JSONEncoder().encode(next) { savedData = data }
                } label: {
                    Image(systemName: pinned ? "bookmark.fill" : "bookmark")
                        .foregroundStyle(pinned ? Color.orange : Color.primary)
                }.help(pinned ? tr("Remove saved search", "Удалить из сохранённых") : tr("Save search", "Сохранить поиск"))
            }
            if !saved.isEmpty {
                Menu {
                    ForEach(saved, id: \.self) { entry in
                        let suffix = entry.wholeSet ? tr(" · in set", " · в сете") : ""
                        let kind = [tr("Photos", "Фото"), tr("Sets", "Сеты"), tr("Episodes", "Эпизоды")]
                        Button(entry.labels.map(title).joined(separator: " + ") + suffix + " · " + (kind.indices.contains(entry.mode) ? kind[entry.mode] : "")) {
                            chosen = entry.labels
                            wholeSet = entry.wholeSet
                            mode = entry.mode
                            page.scope = 0
                            section = 0
                            query = ""
                            error = ""
                        }
                    }
                } label: { Image(systemName: "book.closed") }
                    .menuStyle(.borderlessButton).fixedSize().help(tr("Saved searches", "Сохранённые запросы"))
            }
        }
    }

    private var searchField: some View {
        TextField(tr("Search names, terms or aliases in English or Russian",
                             "Имя, категория или синоним на русском или английском"), text: $query)
                    .textFieldStyle(.roundedBorder).focused($focused)
    }

    private var sectionPicker: some View {
        Picker("", selection: $section) {
                    Text(tr("All", "Все")).tag(0)
                    Text(tr("People", "Люди")).tag(1)
                    Text(tr("Categories", "Категории")).tag(2)
                    Text(tr("Participants", "Участники")).tag(3)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
    }

    private var toolbar: some View {
        VStack(spacing: 11) {
            HStack {
                Text(tr("People & Categories", "Люди и категории")).font(.title.bold()).lineLimit(1).minimumScaleFactor(0.7)
                Spacer()
                Picker("", selection: $page.scope) {
                    Text(tr("Library", "Библиотека")).tag(0)
                    if folder != nil { Text(tr("This set", "Этот сет")).tag(1) }
                    if photo != nil { Text(tr("On this photo", "На фото")).tag(2) }
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                .disabled(folder == nil)
                bookmarks
            }
            ViewThatFits(in: .horizontal) {
                HStack { searchField.frame(minWidth: 215); sectionPicker }
                VStack { searchField; sectionPicker }
            }
            if !chosen.isEmpty {
                HStack {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(chosen, id: \.self) { key in
                                Button { choose(key) } label: { Label(title(key), systemImage: "xmark.circle.fill") }
                                    .buttonStyle(.bordered)
                            }
                        }
                    }
                    Button(tr("Clear", "Сбросить")) { chosen = []; query = ""; error = "" }
                }
                .frame(height: 30)
            }
            Text(tr("Click to open results · + or Shift-click to combine",
                    "Клик — открыть результаты · + или Shift-клик — добавить условие"))
                .foregroundStyle(.secondary).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
            if scope != 2 {
                Picker("", selection: $wholeSet) {
                    Text(tr("Face in photo", "Лицо на фото")).tag(false)
                    Text(tr("Person in set", "Человек в сете")).tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 390)
            }
            Text(scope == 2 ? tr("Pick a tag from this photo to explore its set.", "Выберите метку фото, чтобы найти её в сете.") :
                filter.wholeSet ? tr("People may appear elsewhere in the set. Other tags must match the same photo.",
                                      "Люди могут быть на других снимках сета. Остальные метки совпадают на одном фото.") :
                tr("All filters apply to one photo. Names are suggestions. Counts reflect the current filters.",
                   "Все условия на одном фото. Имена предположительные. Счётчики учитывают выбранные фильтры."))
                .foregroundStyle(.secondary).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func tile(_ f: LibraryFacet, featured: Bool = false) -> some View {
        CategoryTile(facet: f, title: title(f.id),
                     subtitle: tr("\(f.count) photos", "Фото · \(f.count)"),
                     store: store, chosen: chosen.contains(f.id), featured: featured, size: tileSize,
                     active: page.active, combine: { choose(f.id) }) { quick(f.id) }
    }

    private var gallery: some View {
        let keys = Set(sections.map { $0.0 })
        let grouped = Dictionary(grouping: facets.filter { facet in
            let value = term(facet.id)
            return value.matches(query) || (sections.first { $0.0 == value.group }?.1.localizedCaseInsensitiveContains(query) == true)
        }) { facet in
            let k = term(facet.id).group
            return keys.contains(k) ? k : "other"
        }
        let available = sections.filter { key, _ in
            grouped[key] != nil && (section == 0 || (section == 1 && key == "people") ||
                (section == 2 && key != "people") || (section == 3 && ["counts", "cast"].contains(key)))
        }
        let highlights = available.filter { !["people", "counts", "cast", "lab"].contains($0.0) }
            .compactMap { grouped[$0.0]?.max { $0.count < $1.count } }.prefix(2)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 13) {
                if section == 0, query.isEmpty, chosen.isEmpty, !highlights.isEmpty {
                    HStack(spacing: 14) {
                        ForEach(highlights) { f in tile(f, featured: true) }
                    }
                }
                ForEach(available, id: \.0) { item in
                    HStack(alignment: .firstTextBaseline) {
                        Text(item.1).font(.title2.bold())
                        Text("\(grouped[item.0]?.count ?? 0)").foregroundStyle(.secondary)
                    }.padding(.top, 8)
                    let tiles = (grouped[item.0] ?? []).sorted { a, b in
                        if item.0 == "counts" || item.0 == "cast" { return a.id < b.id }
                        return a.count == b.count ? a.id < b.id : a.count > b.count
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: tileSize), spacing: 13)], spacing: 16) {
                        ForEach(tiles) { f in
                            tile(f)
                        }
                    }
                }
                if available.isEmpty && !loading {
                    Text(tr("No matching labels. Clear a filter or import classifier results.",
                            "Нет подходящих меток. Снимите фильтр или импортируйте разметку."))
                        .foregroundStyle(.secondary).padding(.vertical, 30)
                }
            }.padding(.bottom, 10)
        }
    }

    private func quick(_ key: String) {
        guard !busy else { return }
        submit(extra: key)
    }

    private func submit(extra: String? = nil) {
        guard !busy, let view = LibraryView(rawValue: mode) else { return }
        let previous = filter
        var request = previous
        var labels = chosen
        if let extra {
            if request.labels.insert(extra).inserted { labels.append(extra) }
            if scope == 2 { request.photo = nil; request.folder = folder }
        }
        let f = request
        let name = labels.map(title).joined(separator: " + ") + (f.wholeSet && labels.contains(where: { $0.hasPrefix("person:") }) ? tr(" · in set", " · в сете") : "")
        error = ""
        busy = true
        page.search = Task {
            defer { busy = false; page.search = nil }
            do {
                let result = try await store.librarySearch(kinds: [], label: nil, minimum: 0.5, view: view, filter: f)
                try Task.checkCancellation()
                guard page.active, previous == filter else { return }
                if result.groups.isEmpty {
                    error = tr("No matches on mounted volumes.", "Нет совпадений на подключённых томах.")
                } else {
                    show(result.groups, view, name)
                }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private var searchBody: some View {
        VStack(spacing: 12) {
            toolbar
            Divider()
            gallery.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
            HStack {
                Picker("", selection: $mode) {
                    Text(tr("Photos", "Фото")).tag(0)
                    Text(tr("Sets", "Сеты")).tag(1)
                    Text(tr("Episodes", "Эпизоды")).tag(2)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                if loading || busy { ProgressView().controlSize(.small) }

                Button(tr("Show results", "Показать")) { submit() }
                    .keyboardShortcut(page.active ? .defaultAction : nil).disabled(!page.active || chosen.isEmpty || loading || busy)
            }
        }
    }

    private var favorites: Binding<[String]> {
        Binding(get: { (try? JSONDecoder().decode([String].self, from: favoriteData)) ?? [] },
                set: { if let data = try? JSONEncoder().encode($0) { favoriteData = data } })
    }

    private func openSearch(_ tab: Int) {
        section = tab
        query = ""
        page.push(.search)
    }

    private var facetRequest: CategoryRequest? {
        guard page.active else { return nil }
        if page.route == .home { return CategoryRequest(filter: LibraryFilter(), revision: revision) }
        if page.route == .search { return CategoryRequest(filter: filter, revision: revision) }
        return nil
    }

    private var routeButtons: some View {
        ForEach([CollectionRoute.home, .years, .studios, .sets, .search], id: \.self) { route in
            let name = switch route {
            case .years: tr("Years", "Годы")
            case .studios: tr("Studios", "Студии")
            case .sets: tr("Sets", "Сеты")
            case .search: tr("People & Categories", "Люди и категории")
            default: tr("Collections", "Коллекции")
            }
            Button(name) {
                page.push(route)
            }.buttonStyle(.borderless).font(.headline)
                .foregroundStyle(page.route == route ? Color.mint : .primary)
                .padding(.horizontal, 6)
        }
    }

    private var navigation: some View {
        HStack {
            if !page.history.isEmpty {
                Button { page.back() } label: { Image(systemName: "chevron.left") }.help(tr("Back", "Назад"))
            }
            if !page.future.isEmpty {
                Button { page.forward() } label: { Image(systemName: "chevron.right") }.help(tr("Forward", "Вперёд"))
            }
            ViewThatFits(in: .horizontal) {
                HStack { routeButtons }.fixedSize()
                Menu(tr("Collections", "Коллекции")) { routeButtons }.fixedSize()
            }.frame(height: 32)
            Spacer(minLength: 0)
            if let context, let set = sets.first(where: { $0.path == context.folder && $0.volume == context.volume }),
               page.route != .set(set) {
                Button { page.push(.set(set)) } label: { Image(systemName: "timeline.selection") }
                    .help(tr("Map of the current set", "Карта текущего сета"))
            }
            Menu {
                Button(page.webEnabled ? "✓ Svelte" : "Svelte") {
                    page.webEnabled = true
                    UserDefaults.standard.set(false, forKey: "CollectionUseNative")
                }
                Button(page.webEnabled ? "SwiftUI" : "✓ SwiftUI") {
                    page.webEnabled = false
                    UserDefaults.standard.set(true, forKey: "CollectionUseNative")
                }
            } label: { Image(systemName: "rectangle.2.swap") }
                .fixedSize().help(tr("Catalog renderer", "Движок каталога"))
            Slider(value: $tileSize, in: 128...300) { Text(tr("Tile size", "Размер плиток")) }
                .labelsHidden().frame(width: 100)
            Button { revision += 1 } label: { Image(systemName: "arrow.clockwise") }
                .help(tr("Refresh index", "Обновить каталог"))
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            navigation
            if page.route != .search && !chosen.isEmpty {
                HStack {
                    Button(chosen.map(title).joined(separator: " + ")) { openSearch(0) }.lineLimit(1)
                    Spacer()
                    Button(tr("Clear", "Сбросить")) { chosen.removeAll() }
                    Button(tr("Show results", "Показать")) { submit() }.disabled(busy)
                }
            }
            if page.route != .search && !error.isEmpty { Text(error).foregroundStyle(.orange) }
            if !page.openError.isEmpty { Text(page.openError).foregroundStyle(.orange) }
            Divider()
            if page.route == .search {
                searchBody
            } else if page.webEnabled, !sets.isEmpty {
                CollectionWeb(page: page, store: store, sets: sets, facets: homeFacets, terms: terms,
                              route: page.route, active: page.active, size: tileSize, russian: russian,
                              modified: $byModification, favorites: favorites, show: show,
                              select: { key, combine in
                    if combine { choose(key); openSearch(0) }
                    else { quick(key) }
                })
            } else if case .set(let item) = page.route {
                CollectionDetail(page: page, store: store, item: item, favorites: favorites, byModification: $byModification,
                                 title: title, show: show, choose: { key in
                    page.scope = 0; quick(key)
                }).id(item.id)
            } else if sets.isEmpty {
                Spacer()
                if !error.isEmpty { Text(error).foregroundStyle(.orange) }
                else if loadedRevision != revision { ProgressView() }
                else { Text(tr("No indexed sets yet. Import labels from the File menu.",
                               "Нет размеченных сетов. Импортируйте разметку через меню File.")) }
                Spacer()
            } else {
                CollectionShelf(page: page, store: store, sets: sets, size: tileSize,
                                byModification: $byModification, favoriteIDs: favorites,
                                facets: homeFacets, label: title, search: openSearch, select: { key, combine in
                        if combine { choose(key); openSearch(0) }
                        else { quick(key) }
                    })
            }
        }
        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.075, green: 0.08, blue: 0.095))
        .task(id: page.active ? folder : nil) {
            guard page.active, let folder else { context = nil; return }
            let value = await store.collectionContext(folder)
            if !Task.isCancelled { context = value }
        }
        .task(id: page.active ? revision : nil) {
            guard page.active else { return }
            let latest = await store.libraryRevision
            guard !Task.isCancelled else { return }
            if seenRevision != nil, seenRevision != latest {
                seenRevision = latest
                revision += 1
                return
            }
            seenRevision = latest
            guard loadedRevision != revision else { return }
            do {
                let snapshot = try await store.collectionSets()
                try Task.checkCancellation()
                sets = snapshot
                loadedRevision = revision
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
        .onChange(of: page.route) { _, route in
            focused = route == .search
        }
        .onChange(of: page.focus) { focused = page.route == .search }
        .task(id: page.active) {
            guard page.active else { focused = false; return }
            focused = page.route == .search
            do { terms = try await LibraryTerm.dictionary() } catch { self.error = error.localizedDescription }
        }
        .task(id: facetRequest) {
            guard let key = facetRequest else { return }
            guard key != lastFacets else { loading = false; return }
            loading = true
            let request = key.filter
            do {
                let values: [LibraryFacet]
                if request == LibraryFilter(), homeRevision == revision { values = homeFacets }
                else { values = try await store.libraryFacets(request) }
                try Task.checkCancellation()
                if request == LibraryFilter() {
                    homeFacets = values
                    homeRevision = revision
                }
                facets = values
                lastFacets = key
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            if !Task.isCancelled { loading = false }
        }
        .onDisappear { page.search?.cancel() }
    }
}
