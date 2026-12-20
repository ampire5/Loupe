import SwiftUI
import LoupeCore

enum CollectionRoute: Hashable {
    case home, years, studios, sets, search, year(Int), studio(String), set(LibrarySet)
}

struct SetCover: View {
    let store: ThumbnailStore
    let item: LibrarySet
    let active: Bool
    @State private var image: CGImage?
    var body: some View {
        Rectangle().fill(.teal.opacity(0.13))
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else { Image(systemName: "photo.stack").font(.largeTitle).foregroundStyle(.secondary) }
            }
            .clipped().task(id: active ? item : nil) {
                guard active else { return }
                let picture = await store.collectionCover(item)
                if !Task.isCancelled {
                    image = picture
                    #if DEBUG
                    if picture != nil { CollectionComparison.picture() }
                    #endif
                }
            }
    }
}

struct SetCard: View {
    let store: ThumbnailStore
    let item: LibrarySet
    let active: Bool
    let title: String
    let caption: String
    var large = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                SetCover(store: store, item: item, active: active)
                    .aspectRatio(large ? 1.95 : 1.46, contentMode: .fit)
                    .overlay(alignment: .bottomLeading) {
                        if large {
                            ZStack(alignment: .bottomLeading) {
                                LinearGradient(colors: [.clear, .black.opacity(0.9)], startPoint: .top, endPoint: .bottom)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(title).font(.largeTitle.bold()).lineLimit(1).minimumScaleFactor(0.5)
                                    Text(caption).foregroundStyle(.white.opacity(0.9))
                                }.foregroundStyle(.white).padding(15)
                            }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: large ? 18 : 12, style: .continuous))
                if !large {
                    Text(title).font(.headline).lineLimit(1).truncationMode(.middle)
                    Text(caption).foregroundStyle(.secondary).lineLimit(1).font(.callout)
                }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).help(title + " · " + caption)
    }
}

struct CollectionShelf: View {
    let page: CategoryPageState
    let store: ThumbnailStore
    let sets: [LibrarySet]
    let size: Double
    @Binding var byModification: Bool
    @Binding var favoriteIDs: [String]
    let facets: [LibraryFacet]
    let label: (String) -> String
    let search: (Int) -> Void
    let select: (String, Bool) -> Void
    @State private var find = ""
    @State private var position: Int64?
    private var focused: Bool {
        switch page.route {
        case .studio, .year: true
        default: false
        }
    }
    private func tr(_ en: String, _ ru: String) -> String { page.russian ? ru : en }
    private var columns: [GridItem] { [GridItem(.adaptive(minimum: size), spacing: 15)] }
    private func year(_ item: LibrarySet) -> Int {
        byModification ? Calendar.current.component(.year, from: item.modified) : item.year
    }
    private func yearTitle(_ year: Int) -> String { year == 0 ? tr("Undated", "Без даты") : String(year) }
    private func dateTitle(_ s: LibrarySet) -> String {
        if byModification { return s.modified.formatted(date: .abbreviated, time: .omitted) }
        if s.month == 0 { return yearTitle(s.year) }
        return String(format: "%02d.%02d.%04d", s.day, s.month, s.year)
    }
    private func studioTitle(_ name: String) -> String { name.isEmpty ? tr("Other", "Без студии") : name }
    private func summary(_ count: Int) -> String { tr("Sets · \(count)", "Сеты · \(count)") }

    private func cards(_ items: [LibrarySet]) -> some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
            ForEach(items) { s in
                SetCard(store: store, item: s, active: page.active, title: s.displayName,
                        caption: "\(dateTitle(s))  ·  \(s.count) " + tr("photos", "фото") + "  ·  " + studioTitle(s.studio)) {
                    page.scrollTargets[page.route] = s.id
                    page.push(.set(s))
                }
                .contextMenu {
                    Button(tr("Open set", "Открыть сет")) { page.push(.set(s)) }
                    Button(tr("More from this studio", "Ещё от этой студии")) { page.push(.studio(s.studio)) }
                }
            }
        }.scrollTargetLayout()
    }

    private func years(_ items: [LibrarySet]) -> some View {
        let grouped = Dictionary(grouping: items, by: year)
        return LazyVGrid(columns: columns, spacing: 15) {
            ForEach(grouped.keys.sorted(by: >), id: \.self) { key in
                if let rows = grouped[key], let first = rows.first {
                    SetCard(store: store, item: first, active: page.active, title: yearTitle(key), caption: summary(rows.count), large: true) {
                        page.push(.year(key))
                    }
                }
            }
        }
    }

    private func studios(_ items: [LibrarySet], limit: Int? = nil) -> some View {
        let grouped = Dictionary(grouping: items, by: \.studio)
        let keys = grouped.keys.sorted { a,b in
            let x = grouped[a]?.count ?? 0, y = grouped[b]?.count ?? 0
            return x == y ? a < b : x > y
        }
        return LazyVGrid(columns: columns, spacing: 16) {
            ForEach(Array(keys.prefix(limit ?? keys.count)), id: \.self) { key in
                if let rows = grouped[key], let best = rows.max(by: { $0.count < $1.count }) {
                    SetCard(store: store, item: best, active: page.active, title: studioTitle(key), caption: summary(rows.count)) {
                        page.push(.studio(key))
                    }
                }
            }
        }
    }

    private func heading(_ name: String, to route: CollectionRoute) -> some View {
        Button { page.push(route) } label: {
            HStack { Text(name).font(.title2.bold()); Image(systemName: "chevron.right").foregroundStyle(.mint) }
        }.buttonStyle(.plain).padding(.top, 10)
    }

    @ViewBuilder private func highlights(people: Bool) -> some View {
        let examples = facets.filter { $0.id.hasPrefix("person:") == people }.sorted { $0.count > $1.count }.prefix(12)
        if !examples.isEmpty {
            Button { search(people ? 1 : 2) } label: {
                HStack {
                    Text(people ? tr("People", "Люди") : tr("Categories", "Категории")).font(.title2.bold())
                    Image(systemName: "chevron.right").foregroundStyle(.mint)
                }
            }.buttonStyle(.plain)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(examples) { f in
                        CategoryTile(facet: f, title: label(f.id), subtitle: tr("\(f.count) photos", "Фото · \(f.count)"),
                                     store: store, chosen: false, featured: false, size: size, active: page.active, combine: { select(f.id, true) }) {
                            select(f.id, false)
                        }.frame(width: people ? size * 0.76 : size)
                    }
                }
            }.frame(height: size * 0.77)
        }
    }

    @ViewBuilder private var home: some View {
        let favorites = sets.filter { favoriteIDs.contains($0.favoriteKey) }
        let preferred = Set(favorites.map(\.studio))
        let more = sets.filter { preferred.contains($0.studio) && !favoriteIDs.contains($0.favoriteKey) }
        CollectionReel(page: page, store: store, sets: sets, favorites: $favoriteIDs, byModification: $byModification)
        HStack {
            Button(tr("People", "Люди"), systemImage: "person.2") { search(1) }
            Button(tr("Categories", "Категории"), systemImage: "square.grid.2x2") { search(2) }
            Button(tr("Participants", "Участники"), systemImage: "person.3") { search(3) }
        }.controlSize(.large)
        if !favorites.isEmpty {
            Text(tr("Saved sets", "Избранные сеты")).font(.title2.bold())
            cards(favorites)
            if !more.isEmpty {
                Text(tr("More from saved studios", "Ещё от студий из избранного")).font(.title2.bold())
                cards(Array(more.prefix(5)))
            }
        }
        highlights(people: true)
        highlights(people: false)
        heading(tr("Studios", "Студии"), to: .studios)
        studios(sets, limit: 8)
        heading(tr("By year", "По годам"), to: .years)
        years(sets)
    }

    @ViewBuilder private func feed(_ key: Int) -> some View {
        let items = sets.filter { year($0) == key }
        let groups = LibraryCollection.months(items, byModification: byModification)
        Text(yearTitle(key) + "  ·  " + summary(items.count)).font(.title.bold())
        ForEach(groups) { group in
            Section {
                ForEach(group.studios) { studio in
                    Text(studioTitle(studio.name) + "  ·  \(studio.sets.count)").font(.title3.bold())
                    cards(studio.sets)
                }
            } header: {
                let locale = Locale(identifier: page.russian ? "ru_RU" : "en_US")
                let month = group.month == 0 ? tr("Month unknown", "Без месяца") :
                    Calendar(identifier: .gregorian).localizedMonth(group.month, locale: locale)
                Text(month + "   " + yearTitle(key)).font(.title2.bold()).foregroundStyle(.mint)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 10)
                    .background(Color(red: 0.075, green: 0.08, blue: 0.095))
            }
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text(tr("Photo sets", "Фотосеты")).font(.title2.bold())
                Text(String(sets.count)).foregroundStyle(.secondary)
                Spacer()
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(tr("Set, studio or year", "Сет, студия или год"), text: $find)
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                if !find.isEmpty {
                    Button { find = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16, pinnedViews: [.sectionHeaders]) {
                    if !find.isEmpty {
                        let words = find.split(whereSeparator: \.isWhitespace)
                        let matches = sets.filter { set in
                            let text = set.title + " " + set.studio + " " + yearTitle(set.year)
                            return words.allSatisfy { text.localizedStandardContains(String($0)) }
                        }
                        Text(summary(matches.count)).foregroundStyle(.secondary)
                        cards(matches)
                    } else {
                switch page.route {
                case .home: home
                case .years:
                    Picker(tr("Date source", "Источник даты"), selection: $byModification) {
                        Text(tr("Set date", "Дата сета")).tag(false)
                        Text(tr("Modified", "Изменено")).tag(true)
                    }.pickerStyle(.segmented).fixedSize()
                    years(sets)
                case .studios: studios(sets)
                case .year(let key): feed(key)
                case .studio(let name):
                    Text(studioTitle(name)).font(.title.bold())
                    cards(sets.filter { $0.studio == name })
                case .sets: cards(sets)
                default: EmptyView()
                }
                    }
                }.padding(.bottom, 24)
            }.scrollPosition(id: $position, anchor: .top)
        }
            .frame(maxWidth: focused ? 1160 : .infinity)
            .onAppear { position = page.scrollTargets[page.route] }
            .onChange(of: page.route) { _, route in
                find = ""
                position = page.scrollTargets[route]
            }
    }
}

private extension Calendar {
    func localizedMonth(_ month: Int, locale: Locale) -> String {
        var calendar = self
        calendar.locale = locale
        return calendar.standaloneMonthSymbols[month - 1].capitalized(with: locale)
    }
}
