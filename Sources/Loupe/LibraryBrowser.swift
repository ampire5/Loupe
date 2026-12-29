import SwiftUI
import LoupeCore

import HomeScreenKit

enum CollectionRoute: Hashable {
    case home, years, studios, sets, search, people, genres, topic(String), year(Int), studio(String), set(LibrarySet)
}

/// Providers own their search UI and storage. Collections supplies only a suggested topic.
@MainActor struct CollectionProvider: Identifiable {
    let id: String
    let name: String
    let search: ((String?) -> Void)?
    let browseSaved: (() -> Void)?
}

@MainActor @Observable final class CategoryPageState {
    var providers: [CollectionProvider] = []
    var route: CollectionRoute = .home
    var history: [CollectionRoute] = []
    var future: [CollectionRoute] = []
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
    var mapRequested = false
    var filters = SavedCombination()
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
        if visible { state.russian = language() } else { state.search?.cancel(); state.mapRequested = false }
        state.active = visible
    }
}

struct SavedCombination: Codable, Hashable {
    var labels: [String] = []
    var wholeSet = false
    var mode = 0

    mutating func add(_ key: String) {
        if let family = LibraryObjects.family(key) {
            labels.removeAll { LibraryObjects.family($0) == family }
        }
        if !labels.contains(key) { labels.append(key); labels.sort() }
    }
}

struct LibraryBrowser: View {
    let store: ThumbnailStore
    @Bindable var page: CategoryPageState
    private var folder: URL? { page.folder }
    private var russian: Bool { page.russian }
    let show: ([LibraryGroup], LibraryView, String) -> Void

    @AppStorage("CollectionCrop") private var crop = false
    @AppStorage("CollectionTileSize") private var tileSize = 250.0
    @AppStorage("CollectionModificationDates") private var byModification = false
    @AppStorage("CollectionFavoriteSets") private var favoriteData = Data()
    @State private var context: ThumbnailLocation?
    @State private var sets = [LibrarySet]()
    @State private var loadedRevision = -1
    @State private var terms: [String: LibraryTerm] = [:]
    @State private var homeFacets = [LibraryFacet]()
    @State private var homeRevision = -1
    @State private var revision = 0
    @State private var webReload = 0
    @State private var seenRevision: Int?
    @State private var error = ""

    private func tr(_ en: String, _ ru: String) -> String { russian ? ru : en }

    private func title(_ key: String) -> String {
        LibraryObjects.title(key, terms: terms, russian: russian)
    }
    private var favorites: Binding<[String]> {
        Binding(get: { (try? JSONDecoder().decode([String].self, from: favoriteData)) ?? [] },
                set: { if let data = try? JSONEncoder().encode($0) { favoriteData = data } })
    }

    private var routeButtons: some View {
        ForEach([CollectionRoute.home, .people, .genres, .years, .studios, .sets, .search], id: \.self) { route in
            let name = switch route {
            case .people: tr("Cast", "Актёры")
            case .genres: tr("Genres & Objects", "Жанры и объекты")
            case .years: tr("Years", "Годы")
            case .studios: tr("Studios", "Студии")
            case .sets: tr("Sets", "Сеты")
            case .search: tr("Filters", "Фильтры") + (page.filters.labels.isEmpty ? "" : " · \(page.filters.labels.count)")
            default: tr("Collections", "Коллекции")
            }
            Button(name) {
                page.push(route)
            }.buttonStyle(.borderless).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(page.route == route ? Color.mint : .primary)
                .padding(.horizontal, 6)
        }
    }

    private var suggestedTopic: String? {
        if case .topic(let key) = page.route { return title(key) }
        return nil
    }

    private var providerMenu: some View {
        Menu {
            ForEach(page.providers) { provider in
                Section(provider.name) {
                    if let search = provider.search {
                        let label = tr("Search", "Искать") + (suggestedTopic.map { " “" + $0 + "”" } ?? "") + "…"
                        Button(label) { search(suggestedTopic) }
                    }
                    if let browse = provider.browseSaved {
                        Button(tr("Saved images", "Сохранённые изображения"), action: browse)
                    }
                }
            }
        } label: { Label(tr("Sources", "Источники"), systemImage: "externaldrive.connected.to.line.below") }
        .fixedSize()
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
            if !page.providers.isEmpty { providerMenu }
            AnalysisMenu(store: store, set: { if case .set(let item) = page.route { return item }; return nil }(),
                         contextFolder: folder, russian: russian) { revision += 1; webReload += 1 }
            Toggle(isOn: $crop) { Image(systemName: "crop") }
                .toggleStyle(.button).help(tr("Crop to fill", "Обрезать по размеру плитки"))
            Slider(value: $tileSize, in: 128...640) { Text(tr("Tile size", "Размер плиток")) }
                .labelsHidden().frame(width: 100)
            Button {
                page.openError = ""
                webReload += 1
                revision += 1
            } label: { Image(systemName: "arrow.clockwise") }
                .help(tr("Refresh index", "Обновить каталог"))
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            navigation
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
            if !page.openError.isEmpty { Text(page.openError).foregroundStyle(.orange) }
            Divider()
            if !sets.isEmpty {
                CollectionWeb(page: page, store: store, sets: sets, facets: homeFacets, terms: terms,
                              route: page.route, active: page.active, size: tileSize, russian: russian,
                              modified: $byModification, favorites: favorites, show: show,
                              crop: crop, filters: page.filters, scope: page.scope, folder: page.folder,
                              photo: page.photo, focus: page.focus).id(webReload)
            } else {
                Spacer()
                if !error.isEmpty { Text(error).foregroundStyle(.orange) }
                else if loadedRevision != revision { ProgressView() }
                else { Text(tr("Choose File › Indexing to add folders or archives.",
                               "Добавьте папки или архивы через File › Indexing.")) }
                Spacer()
            }
        }
        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.075, green: 0.08, blue: 0.095))
        .task(id: page.active ? folder : nil) {
            guard page.active, let folder else { context = nil; return }
            guard !page.mapRequested else { return }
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
            if page.mapRequested, let folder {
                let location = await store.collectionContext(folder)
                guard !Task.isCancelled, page.mapRequested else { return }
                context = location
            }
            do {
                if loadedRevision != revision {
                    let snapshot = try await store.collectionSets()
                    try Task.checkCancellation()
                    sets = snapshot
                    loadedRevision = revision
                }
                if page.mapRequested {
                    page.mapRequested = false
                    if let context, let set = sets.first(where: { $0.path == context.folder && $0.volume == context.volume }) {
                        page.push(.set(set))
                    } else {
                        page.push(.home)
                        page.openError = tr("Set not indexed. Use File › Indexing.", "Сета нет в каталоге. Выберите File › Indexing.")
                    }
                }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
        .task(id: page.active) {
            guard page.active else { return }
            do { terms = try await LibraryTerm.dictionary() } catch { self.error = error.localizedDescription }
        }
        .task(id: page.active ? revision : nil) {
            guard page.active, homeRevision != revision else { return }
            do {
                let values = try await store.libraryFacets(LibraryFilter())
                try Task.checkCancellation()
                homeFacets = values
                homeRevision = revision
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
        .onDisappear { page.search?.cancel() }
    }
}
