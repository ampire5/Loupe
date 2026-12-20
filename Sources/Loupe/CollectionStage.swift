import SwiftUI
import LoupeCore

extension LibrarySet {
    var accent: Color {
        let tones: [Color] = [Color(red: 0.57, green: 0.88, blue: 0.9),
                              Color(red: 1, green: 0.81, blue: 0.58),
                              Color(red: 0.87, green: 0.77, blue: 1),
                              Color(red: 1, green: 0.71, blue: 0.76)]
        let index = studio.utf8.reduce(0) { ($0 * 31 + Int($1)) % 997 }
        return tones[index % tones.count]
    }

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

struct CollectionStage: View {
    let page: CategoryPageState
    let store: ThumbnailStore
    let item: LibrarySet
    let detail: Bool
    var preview: CGImage?
    var number: Int?
    var offline = false
    @Binding var favorites: [String]
    @Binding var byModification: Bool
    @State private var artwork: CGImage?
    private var saved: Bool { favorites.contains(item.favoriteKey) }
    private let ink = Color(red: 0.057, green: 0.084, blue: 0.136)
    private func tr(_ en: String, _ ru: String) -> String { page.russian ? ru : en }

    private var facts: some View {
        HStack(spacing: 10) {
            if !item.studio.isEmpty {
                Button { page.push(.studio(item.studio)) } label: {
                    Text(item.studio).lineLimit(1).font(.headline)
                }.buttonStyle(.plain).foregroundStyle(item.accent)
            }
            if item.year != 0 {
                Button {
                    byModification = false
                    page.push(.year(item.year))
                } label: {
                    Text(item.month == 0 ? String(item.year) :
                        String(format: "%02d.%02d.%04d",item.day,item.month,item.year))
                }.buttonStyle(.plain).foregroundStyle(.white.opacity(0.92))
            }
            Text("\(item.count) " + tr("photos", "фото")).foregroundStyle(.white.opacity(0.82))
        }.font(.callout.weight(.medium)).lineLimit(1)
    }

    private var actions: some View {
        HStack(spacing: 10) {
            Button {
                page.open(item, using: store)
            } label: {
                Label(offline ? tr("Offline", "Диск отключён") : tr("Open full set", "Открыть весь сет"),
                      systemImage: "square.grid.2x2.fill")
                    .font(.headline).padding(.horizontal, 14).frame(height: 33)
                    .background(item.accent, in: Capsule()).foregroundStyle(ink)
            }.disabled(offline)
            if !detail {
                Button { page.push(.set(item)) } label: {
                    Label(tr("Set map", "Карта сета"), systemImage: "chart.bar.xaxis")
                        .padding(.horizontal, 12).frame(height: 33).background(.white.opacity(0.16), in: Capsule())
                }
            }
            Button {
                if saved { favorites.removeAll { $0 == item.favoriteKey } }
                else { favorites.append(item.favoriteKey) }
            } label: {
                Image(systemName: saved ? "heart.fill" : "heart").foregroundStyle(saved ? Color.pink : .white)
                    .frame(width: 33, height: 33).background(.white.opacity(0.16), in: Circle())
            }.help(tr("Save set", "Избранные сеты"))
        }.buttonStyle(.plain).fixedSize()
    }

    var body: some View {
        GeometryReader { area in
            let compact = area.size.width < 670
            ZStack(alignment: .leading) {
                ink
                if let art = preview ?? artwork {
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        if preview != nil {
                            Image(decorative: art, scale: 1).resizable().scaledToFit()
                                .frame(width: area.size.width * 0.43, height: area.size.height)
                        } else {
                            Image(decorative: art, scale: 1).resizable().scaledToFill()
                                .frame(width: area.size.width * 0.68, height: area.size.height).clipped()
                        }
                    }
                }
                if preview == nil {
                    LinearGradient(stops: [.init(color: ink, location: 0.31),
                                           .init(color: ink.opacity(0.84), location: 0.49),
                                           .init(color: ink.opacity(0.08), location: 0.85)],
                                   startPoint: .leading, endPoint: .trailing)
                    LinearGradient(colors: [.clear, .black.opacity(0.42)], startPoint: .top, endPoint: .bottom)
                }
                VStack(alignment: .leading, spacing: detail ? 10 : 15) {
                    facts
                    Text(item.displayName).font(.system(size: compact ? 24 : (detail ? 31 : 40), weight: .bold))
                        .tracking(-0.7).lineLimit(detail ? 2 : 3).minimumScaleFactor(0.68)
                        .help(item.title)
                    actions
                }.padding(.horizontal, compact ? 13 : 25)
                    .frame(width: area.size.width * (compact ? 0.75 : 0.58), alignment: .leading)
                if let number, preview != nil {
                    Text("#\(number)").font(.headline.monospacedDigit()).padding(7)
                        .background(.black.opacity(0.85), in: Capsule()).padding(10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                }
            }.foregroundStyle(.white).clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .task(id: page.active ? item : nil) {
            guard page.active else { return }
            artwork = nil
            let next = await store.facetCover(item.covers)
            if !Task.isCancelled {
                artwork = next
                #if DEBUG
                if next != nil { CollectionComparison.picture() }
                #endif
            }
        }
    }
}

struct CollectionReel: View {
    let page: CategoryPageState
    let store: ThumbnailStore
    let sets: [LibrarySet]
    @Binding var favorites: [String]
    @Binding var byModification: Bool

    var body: some View {
        let picks = Dictionary(grouping: sets, by: \.studio).compactMap { _, items in
            items.max { ($0.count, $0.id) < ($1.count, $1.id) }
        }.sorted { ($0.count, $0.id) > ($1.count, $1.id) }
        if let active = picks.first(where: { $0.id == page.featureID }) ?? picks.first {
            CollectionStage(page: page, store: store, item: active, detail: false,
                            favorites: $favorites, byModification: $byModification)
                .frame(height: 264)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(picks) { pick in
                        Button { page.featureID = pick.id } label: {
                            SetCover(store: store, item: pick, active: page.active)
                                .frame(width: 153, height: 78)
                                .overlay(alignment: .bottomLeading) {
                                    LinearGradient(colors: [.clear, .black.opacity(0.92)], startPoint: .top, endPoint: .bottom)
                                    Text(pick.studio.isEmpty ? pick.displayName : pick.studio)
                                        .font(.callout.bold()).lineLimit(1).foregroundStyle(.white).padding(8)
                                }.clipShape(RoundedRectangle(cornerRadius: 10))
                                .overlay { RoundedRectangle(cornerRadius: 10)
                                        .strokeBorder(pick.id == active.id ? pick.accent : .white.opacity(0.14),
                                                      lineWidth: pick.id == active.id ? 3 : 1) }
                        }.buttonStyle(.plain).help(pick.title)
                    }
                }
            }.frame(height: 78)
        }
    }
}
