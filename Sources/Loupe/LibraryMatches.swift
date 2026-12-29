import SwiftUI
import LoupeCore

struct LibraryMatches: View {
    let store: ThumbnailStore
    let folder: URL
    let photo: URL?
    let russian: Bool
    var pinned = false
    var close: (() -> Void)?
    var presence: ((Int) -> Void)?
    var pin: (() -> Void)?
    let explore: (String) -> Void
    let map: () -> Void
    let show: ([LibraryGroup], LibraryView, String) -> Void

    @State private var entireSet = false
    @State private var rows: [LibraryFacet] = []
    @State private var terms: [String: LibraryTerm] = [:]
    private var loading: Bool { loaded != scope }
    @State private var error = ""
    @State private var refreshID = 0
    private struct Facets: Equatable {
        let scope: LibraryFilter
        let revision: Int
    }
    private struct Lookup: Equatable {
        let photo: URL?
        let filter: LibraryFilter?
    }
    @State private var request: LibraryFilter?
    @State private var destination = LibraryView.photos
    @State private var resultTitle = ""

    private var scope: LibraryFilter {
        var filter = LibraryFilter()
        if let frame { filter.photo = frame } else { filter.folder = folder }
        return filter
    }
    @State private var loaded: LibraryFilter?
    private var frame: URL? { entireSet ? nil : photo }
    private func tr(_ en: String, _ ru: String) -> String { russian ? ru : en }
    private func title(_ key: String) -> String {
        LibraryObjects.title(key, terms: terms, russian: russian)
    }

    private func search(_ key: String, inFolder: Bool, view: LibraryView) {
        var filter = LibraryFilter()
        filter.labels = [key]
        if inFolder { filter.folder = folder }
        resultTitle = title(key) + (inFolder ? " · " + folder.lastPathComponent : "")
        destination = view
        error = ""
        request = filter
    }

    private func section(_ name: String, people: Bool = false, objects: Bool = false) -> some View {
        let items = rows.filter { row in
            let group = terms[row.id]?.group
            if row.id.hasPrefix("person:") || group == "people" { return people }
            if LibraryObjects.family(row.id) != nil || group == "objects" || group == "counts" { return objects }
            return !people && !objects
        }
        return Group {
            if !items.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: people ? "person.2.fill" : objects ? "cube.fill" : "tag.fill")
                    Text(name).font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(String(items.count)).font(.caption.monospacedDigit())
                }.foregroundStyle(people ? Color.mint : Color.cyan)
                    .padding(.top, 4)
                ForEach(items) { row in
                    HStack {
                        Button { explore(row.id) } label: {
                            HStack {
                                Text(title(row.id)).lineLimit(2).multilineTextAlignment(.leading)
                                Spacer()
                                if frame == nil { Text(String(row.count)).monospacedDigit() }
                                Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.secondary)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .help(tr("Find sets in Collections", "Найти сеты в коллекциях"))
                        Menu {
                            Button(tr("Photos in this set", "Фото в этом сете")) { search(row.id, inFolder: true, view: .photos) }
                            Button(tr("All photos", "Все фото")) { search(row.id, inFolder: false, view: .photos) }
                            Button(tr("All sets", "Все сеты")) { search(row.id, inFolder: false, view: .sets) }
                        } label: { Image(systemName: "ellipsis.circle") }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel(tr("Find", "Найти") + " " + title(row.id))
                    }
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 9))
                }
            }
        }
    }

    private var heading: some View {
        HStack(spacing: 9) {
            Image(systemName: "rectangle.stack.fill").foregroundStyle(.mint)
                .frame(width: 30, height: 30)
                .background(.mint.opacity(0.13), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 2) {
                Text(tr("Collections", "Коллекции")).font(.headline)
                Text((frame ?? folder).lastPathComponent).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
            if close != nil { Image(systemName: "line.3.horizontal").foregroundStyle(.secondary) }
        }
        .contentShape(Rectangle())
    }

    #if DEBUG
    var observeLabels: ((Bool) -> Void)?
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if close != nil {
                    heading.overlay { LabelHandle() }
                        .help(tr("Drag to move", "Перетащите, чтобы переместить"))
                } else { heading }
                if let pin {
                    let label = pinned ? tr("Unpin and close", "Открепить и закрыть") : tr("Pin while browsing", "Закрепить при просмотре")
                    Button(action: pin) { Image(systemName: pinned ? "pin.fill" : "pin") }
                        .foregroundStyle(pinned ? Color.mint : Color.primary).help(label).accessibilityLabel(label)
                }
                if let close {
                    Button(action: close) { Image(systemName: "xmark") }
                        .accessibilityLabel(tr("Close", "Закрыть"))
                }
            }.buttonStyle(.borderless)
            if photo != nil {
                Picker("", selection: $entireSet) {
                    Text(tr("Photo", "Фото")).tag(false)
                    Text(tr("Set", "Сет")).tag(true)
                }.labelsHidden().pickerStyle(.segmented)
            }
            if !loading && rows.isEmpty && error.isEmpty {
                Text(tr("No labels found. Use File › Indexing to analyze this set.",
                        "Меток нет. Запустить анализ можно через File › Indexing.")).foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    if !rows.isEmpty {
                        section(tr("People", "Люди"), people: true)
                        section(tr("Genres and events", "Жанры и события"))
                        section(tr("Objects", "Объекты"), objects: true)
                    }
                }
            }
            .allowsHitTesting(!loading)
            .accessibilityHidden(loading)
            .overlay { if loaded == nil { ProgressView().controlSize(.small) } }
            if !error.isEmpty { Text(error).foregroundStyle(.orange).lineLimit(3) }
            Divider()
            HStack {
                Button(tr("Set map", "Карта сета"), systemImage: "timeline.selection", action: map)
                Spacer()
                if request != nil { ProgressView().controlSize(.small) }
                else {
                    AnalysisMenu(store: store, set: nil, contextFolder: folder, russian: russian) {
                        refreshID &+= 1
                    }
                    .menuStyle(.borderlessButton)
                }
            }
        }.padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .background(Color(red: 0.075, green: 0.086, blue: 0.11).opacity(0.96), in: RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.14)) }
        .environment(\.colorScheme, .dark)
        #if DEBUG
        .onChange(of: !rows.isEmpty, initial: true) { _, visible in observeLabels?(visible) }
        #endif
        .disabled(request != nil)
        .onReceive(NotificationCenter.default.publisher(for: ThumbnailStore.passiveLabelsChanged)
            .receive(on: DispatchQueue.main)) { event in
                if (event.object as? URL)?.standardizedFileURL.path == folder.standardizedFileURL.path {
                    refreshID &+= 1
                }
            }
        .task(id: Facets(scope: scope, revision: refreshID)) {
            error = ""
            let filter = scope
            do {
                if pinned || presence != nil { try await Task.sleep(for: .milliseconds(100)) }
                let values = try await store.libraryFacets(filter)
                let dictionary = loaded == nil ? (try? await LibraryTerm.dictionary()) : nil
                try Task.checkCancellation()
                if let dictionary { terms = dictionary }
                rows = values.sorted { $0.count == $1.count ? title($0.id).localizedStandardCompare(title($1.id)) == .orderedAscending : $0.count > $1.count }
            } catch {
                guard !Task.isCancelled else { return }
                rows = []
                self.error = error.localizedDescription
            }
            loaded = filter
            presence?(max(rows.count, entireSet && photo != nil ? 1 : 0))
        }
        .onChange(of: photo) { request = nil }
        .task(id: Lookup(photo: photo, filter: request)) {
            guard let request else { return }
            do {
                let result = try await store.librarySearch(kinds: [], label: nil, minimum: 0.5, view: destination, filter: request)
                try Task.checkCancellation()
                if result.groups.isEmpty { error = result.offline > 0 ? tr("Matching photos are on disconnected volumes.", "Фото на отключённых томах.") : tr("No matching photos.", "Нет подходящих фото.") }
                else { show(result.groups, destination, resultTitle) }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            if !Task.isCancelled { self.request = nil }
        }
    }
}

/// Window coordinates stay stable while the hosting view moves beneath the pointer.
final class LabelDragView: NSView {
    override var mouseDownCanMoveWindow: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
}

private struct LabelHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> LabelDragView { LabelDragView() }
    func updateNSView(_ view: LabelDragView, context: Context) {}
}
