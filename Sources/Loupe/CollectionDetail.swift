import SwiftUI
import LoupeCore

private struct MapTrack: View {
    let name: String
    let indices: [Int]
    let count: Int
    let tint: Color
    let hover: (Int?, CGPoint) -> Void
    let openFrame: (Int) -> Void
    let open: () -> Void
    @State private var current: Int?

    var body: some View {
        HStack {
                Text(name).lineLimit(1).frame(maxWidth: 185, alignment: .leading)
                GeometryReader { area in
                    let step = area.size.width / CGFloat(max(1, count))
                    Canvas { context, size in
                        for i in indices {
                            let rect = CGRect(x: CGFloat(i) * step, y: 0, width: max(1,step), height: size.height)
                            context.fill(Path(rect), with: .color(tint))
                        }
                        if let current {
                            let bar = CGRect(x: (CGFloat(current) + 0.5) * step - 1, y: 0, width: 2, height: size.height)
                            context.fill(Path(bar), with: .color(.white))
                        }
                    }.background(Color.white.opacity(0.09)).clipShape(RoundedRectangle(cornerRadius: 4))
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            if case .active(let point) = phase, step > 0 {
                                let i = Int(point.x / step)
                                let next = indices.min { abs($0 - i) < abs($1 - i) }
                                current = next
                                let frame = area.frame(in: .named("setMap"))
                                hover(next, CGPoint(x: frame.minX + point.x, y: frame.minY + point.y))
                            } else {
                                current = nil
                                hover(nil, .zero)
                            }
                        }
                        .onTapGesture { point in
                            let i = Int(point.x / max(0.001,step))
                            if let index = indices.min(by: { abs($0-i) < abs($1-i) }) {
                                hover(nil, .zero)
                                openFrame(index)
                            }
                        }
                        .accessibilityLabel(name)
                        .accessibilityAction { if let index = indices.first { openFrame(index) } }
                }.frame(height: 21)
                Button(action: open) {
                    Label(String(indices.count), systemImage: "square.grid.2x2").monospacedDigit()
                }.frame(width: 72, alignment: .trailing)
            }.padding(.vertical, 5)
    }
}

struct CollectionDetail: View {
    let page: CategoryPageState
    let store: ThumbnailStore
    let item: LibrarySet
    @Binding var favorites: [String]
    @Binding var byModification: Bool
    let title: (String) -> String
    let show: ([LibraryGroup], LibraryView, String) -> Void
    let choose: (String) -> Void
    @State private var map: LibraryMap?
    @State private var pointer = CGPoint.zero
    @State private var selected: Int?
    @State private var preview: CGImage?
    @State private var displayed: Int?
    @State private var failure = ""
    private func tr(_ en: String, _ ru: String) -> String { page.russian ? ru : en }

    private var hero: some View {
        CollectionStage(page: page, store: store, item: item, detail: true,
                        offline: map != nil && map?.folder == nil,
                        favorites: $favorites, byModification: $byModification).frame(height: 184)
    }

    @ViewBuilder private func tracks(_ m: LibraryMap) -> some View {
        let labels = m.hits.keys.sorted { a, b in
            if a.hasPrefix("person:") != b.hasPrefix("person:") { return a.hasPrefix("person:") }
            return title(a).localizedStandardCompare(title(b)) == .orderedAscending
        }
        ScrollView(.horizontal, showsIndicators: true) {
            HStack {
                ForEach(labels, id: \.self) { key in
                    Button { choose(key) } label: {
                        HStack(spacing: 6) {
                            if key.hasPrefix("person:") {
                                let ids = (m.hits[key] ?? []).prefix(12).map { m.ids[$0] }
                                ParticipantPortrait(store: store, ids: ids, active: page.active)
                            }
                            Text(title(key)).font(.callout.weight(.medium))
                        }.padding(.horizontal, 11).frame(height: 33)
                            .background(key.hasPrefix("person:") ? item.accent.opacity(0.2) : Color.white.opacity(0.09), in: Capsule())
                    }.buttonStyle(.plain).help(tr("Search the library", "Искать во всей библиотеке"))
                }
            }.padding(.bottom, 7)
        }.frame(height: 42)
        HStack {
            Text(tr("Set map", "Карта сета")).font(.title2.bold())
            Spacer()
            Text(tr("Track — open frame · Count — all matches",
                    "Дорожка — кадр · Число — все совпадения")).font(.callout).foregroundStyle(.secondary)
        }
        ScrollView {
            LazyVStack(spacing: 4) {
                ForEach(labels, id: \.self) { key in
                    let indices = m.hits[key] ?? []
                    MapTrack(name: title(key), indices: indices, count: m.ids.count,
                             tint: key.hasPrefix("person:") ? .orange : .mint,
                             hover: { selected = $0; pointer = $1 }, openFrame: { page.viewFrame(m, index: $0) }) {
                        let groups = m.photos(indices)
                        if !groups.isEmpty { show(groups, .photos, item.title + " · " + title(key)) }
                    }.disabled(m.folder == nil)
                }
            }
        }
    }

    var body: some View {
        VStack(spacing: 13) {
            hero
            if let map { tracks(map) }
            else if !failure.isEmpty { Text(failure).foregroundStyle(.orange); Spacer() }
            else { ProgressView(); Spacer() }
        }
        .frame(maxWidth: 900)
        .coordinateSpace(name: "setMap")
        .overlay {
            GeometryReader { area in
                if let preview, selected == displayed, let displayed {
                    Image(decorative: preview, scale: 1).resizable().scaledToFit()
                        .frame(width: 208, height: 146).background(.black)
                        .overlay(alignment: .bottomTrailing) {
                            Text("#\(displayed + 1)").padding(5).background(.black.opacity(0.8))
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .shadow(radius: 10).position(x: max(106, min(area.size.width - 106, pointer.x)), y: max(75, pointer.y - 94))
                }
            }.allowsHitTesting(false)
        }
        .task(id: page.active) {
            guard page.active else { selected = nil; return }
            do {
                let result = try await store.collectionMap(item)
                try Task.checkCancellation()
                map = result
            } catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
        .task(id: selected) {
            guard let selected, let map, map.ids.indices.contains(selected) else {
                preview = nil
                displayed = nil
                return
            }
            do { try await Task.sleep(for: .milliseconds(55)) } catch { return }
            let image = await store.facetCover([map.ids[selected]])
            if !Task.isCancelled { preview = image; displayed = selected }
        }
    }
}

private struct ParticipantPortrait: View {
    let store: ThumbnailStore
    let ids: [Int64]
    let active: Bool
    @State private var image: CGImage?
    var body: some View {
        Group {
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() }
            else { Image(systemName: "person.fill") }
        }.frame(width: 26, height: 26).clipShape(Circle())
            .task(id: active ? ids : nil) {
                guard active else { return }
                let portrait = await store.portraitCover(ids)
                if !Task.isCancelled { image = portrait }
            }
    }
}
