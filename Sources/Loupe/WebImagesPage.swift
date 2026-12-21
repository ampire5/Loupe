import AppKit
import LoupeCore
import SwiftUI

@MainActor @Observable final class WebImagesPageState {
    var active = false
    var saveRoot = WebImagesPreferences.saveFolder
    var openFolder: ((URL) -> Void)?
    var album: URL?
    var report = ""
    var batch: Task<Void, Never>?

    typealias SaveOriginal = @MainActor (URL, WebImageMinimumResolution, URL) async throws -> WebImageAlbum.Outcome

    func collect(_ sequence: WebImageSearch, count: Int, save: @escaping SaveOriginal = { url, minimum, folder in
        try await WebImageAlbum.shared.collect(url, minimum: minimum, in: folder)
    }) {
        guard let saveRoot, batch == nil, WebImagesPreferences.batchSizes.contains(count) else { return }
        report = "Preparing…"
        batch = Task { [weak self] in
            defer { if !Task.isCancelled { self?.batch = nil } }
            do {
                let folder = try await WebImageAlbum.shared.prepare(root: saveRoot, query: sequence.query)
                try Task.checkCancellation()
                self?.album = folder
                var saved = 0, existing = 0, skipped = 0, pages = 0
                var failure: String?
                for index in 0..<count {
                    try Task.checkCancellation()
                    // Bound automatic pagination even for engines that never report dimensions.
                    while index >= sequence.results.count, pages < 5, let page = sequence.loadNext() {
                        pages += 1
                        await page.value
                        try Task.checkCancellation()
                    }
                    guard index < sequence.results.count else { break }
                    self?.report = "Checking \(index + 1) of \(count) · \(saved) saved"
                    let url = sequence.results[index].originalURL
                    do {
                        switch try await save(url, sequence.minimumResolution, folder) {
                        case .saved: saved += 1
                        case .existing: existing += 1
                        case .rejected: skipped += 1
                        }
                    } catch {
                        try Task.checkCancellation()
                        skipped += 1
                        failure = error.localizedDescription
                    }
                }
                try Task.checkCancellation()
                self?.report = "\(saved) saved · \(existing) existing · \(skipped) skipped" + (failure.map { " · " + $0 } ?? "")
            } catch {
                if !Task.isCancelled { self?.report = error.localizedDescription }
            }
        }
    }

    func stopBatch() {
        guard let batch else { return }
        batch.cancel()
        self.batch = nil
        report = "Stopped · saved files kept"
    }

    var searchFocus = 0
    var server = WebImagesPreferences.server
    var draftQuery = WebImagesPreferences.query
    private(set) var minimumResolution = WebImagesPreferences.minimumResolution
    var selection: WebImageEngineSelection = .serverDefaults
    var engines: [SearXNGImageEngine]?
    var engineError: String?
    var search: WebImageSearch?
    let open: (WebImageResult, WebImageSearch) -> Void

    init(open: @escaping (WebImageResult, WebImageSearch) -> Void) {
        self.open = open
        if let server { selection = WebImagesPreferences.selection(for: server) }
    }

    func refreshServer() {
        if saveRoot != WebImagesPreferences.saveFolder {
            stopBatch()
            saveRoot = WebImagesPreferences.saveFolder
            album = nil
            report = ""
        }
        let current = WebImagesPreferences.server
        guard current != server else { return }
        invalidateSearch()
        server = current
        engines = nil
        engineError = nil
        selection = current.map { WebImagesPreferences.selection(for: $0) } ?? .serverDefaults
    }

    func discoverEngines() async {
        guard let server else { return }
        engineError = nil
        do {
            let result = try await SearXNGClient(baseURL: server).imageEngines()
            guard !Task.isCancelled, server == self.server else { return }
            engines = result
        } catch {
            guard !Task.isCancelled, server == self.server else { return }
            engineError = error.localizedDescription
        }
    }

    func submit() {
        submit(query: draftQuery)
    }

    private func submit(query: String) {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let server else { return }
        let effective: WebImageEngineSelection
        switch selection {
        case .serverDefaults: effective = .serverDefaults
        case .explicit(let saved):
            guard let engines else { return }
            let names = Set(engines.map(\.name))
            let available = saved.filter { names.contains($0) }
            guard !available.isEmpty else { return }
            effective = .explicit(available)
        }
        DebugLog.measureTurn("submit Web Images query")
        invalidateSearch()
        WebImagesPreferences.query = text
        let next = WebImageSearch(client: SearXNGClient(baseURL: server), query: text, selection: effective,
                                  minimumResolution: minimumResolution)
        search = next
        next.loadNext()
    }

    func choose(_ next: WebImageEngineSelection) {
        guard let server, selection != next else { return }
        selection = next
        WebImagesPreferences.setSelection(next, for: server)
        invalidateSearch()
    }

    func chooseMinimumResolution(_ next: WebImageMinimumResolution) {
        guard minimumResolution != next else { return }
        minimumResolution = next
        WebImagesPreferences.minimumResolution = next
        if let search { submit(query: search.query) }
    }

    func invalidateSearch() {
        stopBatch()
        album = nil
        report = ""
        search?.cancel()
        search = nil
    }
}

@MainActor final class WebImagesPage: NSView {
    private let state: WebImagesPageState
    var tabVisible = true { didSet { updateActivity() } }

    init(openSettings: @escaping () -> Void, open: @escaping (WebImageResult, WebImageSearch) -> Void) {
        state = WebImagesPageState(open: open)
        super.init(frame: .zero)
        let content = NSHostingView(rootView: WebImagesContent(state: state, openSettings: openSettings))
        content.sizingOptions = []
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        DispatchQueue.main.async { [weak self] in
            guard let self, window?.firstResponder === self, !isHiddenOrHasHiddenAncestor else { return }
            state.searchFocus += 1
        }
        return true
    }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); updateActivity() }
    override func viewDidHide() { super.viewDidHide(); updateActivity() }
    override func viewDidUnhide() { super.viewDidUnhide(); updateActivity() }

    func configureFolderNavigation(_ open: @escaping (URL) -> Void) { state.openFolder = open }

    func suggest(_ query: String) {
        state.invalidateSearch()
        state.draftQuery = query
    }

    func preferencesChanged() { state.refreshServer() }

    private func updateActivity() {
        let active = window != nil && tabVisible && !isHiddenOrHasHiddenAncestor
        guard active != state.active else { return }
        if !active { state.stopBatch(); state.search?.cancel() }
        state.active = active
    }
}

private struct WebImagesContent: View {
    let state: WebImagesPageState
    let openSettings: () -> Void
    @FocusState private var searchFocused: Bool
    @AppStorage(WebImagesPreferences.batchSizeKey) private var batchSize = WebImagesPreferences.defaultBatchSize
    @AppStorage("webImages.crop") private var crop = false
    @State private var discoveryRetry = 0
    @AppStorage("webImages.thumbnailSize") private var thumbnailSize = WebImageThumbnailSize.medium
    @AppStorage("webImages.showCaptions") private var showCaptions = true

    private var selected: [String] {
        if case .explicit(let names) = state.selection { return names }
        return []
    }

    private var unavailable: [String] {
        guard let engines = state.engines else { return [] }
        let known = Set(engines.map(\.name))
        return selected.filter { !known.contains($0) }
    }

    private var canSearch: Bool {
        guard state.server != nil, !state.draftQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return state.selection == .serverDefaults || (state.engines != nil && selected.count > unavailable.count)
    }

    var body: some View {
        if state.server == nil {
            ContentUnavailableView {
                Label("Set Up Web Images", systemImage: "photo.badge.magnifyingglass")
            } description: {
                Text("Connect a SearXNG server to search for images in Loupe.")
            } actions: {
                Button("Open Web Images Settings…", action: openSettings)
            }
        } else {
            searchPage
        }
    }

    private var searchPage: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                TextField("Search images", text: Bindable(state).draftQuery)
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
                .onChange(of: state.searchFocus) { _, _ in searchFocused = true }
                .onSubmit { if canSearch { state.submit() } }
                engineMenu
                resolutionMenu
                viewMenu
                Button("Search", action: state.submit).disabled(!canSearch)
            }
            .padding(12)
            if let error = state.engineError {
                HStack {
                    Text(error).foregroundStyle(.secondary)
                    Button("Retry Engines") { discoveryRetry += 1 }
                }.padding(.horizontal, 12)
            }
            if !unavailable.isEmpty {
                Text("Unavailable engines: \(unavailable.joined(separator: ", "))")
                    .foregroundStyle(.secondary).padding(.horizontal, 12)
            }
            Divider()
            if let search = state.search {
                collectionBar(search)
                results(search).id(search.id)
            } else {
                ContentUnavailableView("Search for images", systemImage: "photo")
            }
        }
        .task(id: Discovery(server: state.active ? state.server : nil, retry: discoveryRetry)) {
            guard state.active, state.engines == nil else { return }
            await state.discoverEngines()
        }
    }

    private func collectionBar(_ search: WebImageSearch) -> some View {
        HStack {
            if state.saveRoot == nil {
                Button("Choose Collection Folder…", action: openSettings)
            } else if state.batch != nil {
                Button("Stop") { state.stopBatch() }
            } else {
                Button("Save up to \(batchSize)") { state.collect(search, count: batchSize) }
                    .disabled(search.results.isEmpty)
                    .help("Save the first matching results for “\(search.query)”")
            }
            if !state.report.isEmpty {
                Text(state.report).lineLimit(1).foregroundStyle(.secondary).help(state.report)
            }
            Spacer()
            if let folder = state.album {
                Button("Open Collection") { state.openFolder?(folder) }
            }
            Button(action: openSettings) { Image(systemName: "gearshape") }.help("Web Images Settings")
        }.padding(.horizontal, 12).padding(.top, 8)
    }

    private struct Discovery: Equatable {
        var server: URL?
        var retry: Int
    }

    private var engineMenu: some View {
        Menu {
            Toggle("Server Defaults", isOn: Binding(get: { state.selection == .serverDefaults },
                                                     set: { enabled, _ in if enabled { state.choose(.serverDefaults) } }))
            if let engines = state.engines, !engines.isEmpty {
                Divider()
                ForEach(engines, id: \.name) { engine in
                    Toggle(engine.name, isOn: Binding(get: { selected.contains(engine.name) }, set: { enabled, _ in
                        var names = selected.filter { $0 != engine.name }
                        if enabled { names.append(engine.name) }
                        state.choose(names.isEmpty ? .serverDefaults : .explicit(names))
                    }))
                }
            }
        } label: {
            Text(state.selection == .serverDefaults ? "Server Defaults" : "Engines (\(selected.count))")
        }
        .fixedSize()
    }

    private var resolutionMenu: some View {
        Menu {
            Picker("Minimum resolution", selection: Binding(get: { state.minimumResolution },
                                                            set: { value, _ in state.chooseMinimumResolution(value) })) {
                ForEach(WebImageMinimumResolution.allCases, id: \.self) { resolution in
                    Text(resolution.title).tag(resolution)
                }
            }
        } label: {
            Text(state.minimumResolution == .any ? "Resolution" : state.minimumResolution.title)
        }
        .fixedSize()
        .accessibilityLabel("Minimum resolution")
        .accessibilityValue(state.minimumResolution.title)
    }

    private var viewMenu: some View {
        Menu("View") {
            Picker("Thumbnail size", selection: $thumbnailSize) {
                ForEach(WebImageThumbnailSize.allCases, id: \.self) { size in
                    Text(size.title).tag(size)
                }
            }
            Toggle("Crop to Fill", isOn: $crop)
            Toggle("Show Captions", isOn: $showCaptions)
        }
        .fixedSize()
        .accessibilityLabel("Image grid options")
    }

    private func results(_ search: WebImageSearch) -> some View {
        WebResults(search: search, count: search.results.count, loading: search.loading,
                   more: search.hasMore, error: search.error, warnings: search.engineErrors,
                   active: state.active, size: $thumbnailSize, captions: $showCaptions,
                   crop: $crop, open: state.open)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: state.active) { _, active in
            if active, !search.hasLoadedPage { search.loadNext() }
        }
    }
}

private extension WebImageMinimumResolution {
    var title: String {
        switch self {
        case .any: "Any resolution"
        case .hd: "720p or larger"
        case .fullHD: "1080p or larger"
        case .ultraHD: "4K or larger"
        }
    }
}

enum WebImageThumbnailSize: String, CaseIterable {
    case small, medium, large, huge, extraLarge

    var width: CGFloat {
        switch self {
        case .small: 100
        case .medium: 155
        case .large: 240
        case .huge: 360
        case .extraLarge: 640
        }
    }

    var title: String { self == .extraLarge ? "XXL" : rawValue.capitalized }
}
