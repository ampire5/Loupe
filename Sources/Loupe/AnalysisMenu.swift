import SwiftUI
import ImageIO
import LoupeCore

struct AnalysisMenu: View {
    let store: ThumbnailStore
    let set: LibrarySet?
    let contextFolder: URL?
    let russian: Bool
    let refresh: () -> Void
    @AppStorage("DisablePassiveLibrary") private var disabled = false
    @AppStorage("LibraryComputeMode") private var mode = "auto"
    @State private var review: ReviewFolder?
    @State private var failure = ""
    private var app: AppDelegate? { NSApp.delegate as? AppDelegate }
    private var provider: String? { UserDefaults.standard.string(forKey: "LibraryReviewProvider") }
    private func tr(_ en: String, _ ru: String) -> String { russian ? ru : en }

    private struct ReviewFolder: Identifiable {
        let id: URL
        let provider: String
    }

    private func resolve(_ set: LibrarySet, action: @escaping @MainActor (URL) -> Void) {
        Task {
            do {
                guard let url = try await store.collectionMap(set).folder else {
                    failure = tr("Volume offline", "Диск не подключён")
                    return
                }
                action(url)
            } catch { failure = error.localizedDescription }
        }
    }

    var body: some View {
        if let commands = app?.library, LibraryCommands.analyzer != nil || Settings.shared.config.detectorSetup.detects || LibraryCommands.passiveClassifier != nil {
            Menu {
                if commands.job != nil {
                    Button(tr("Stop", "Остановить") + " · " + commands.progress) { commands.stop() }
                } else {
                    Button(tr("Index folders or archives…", "Индексировать папки или архивы…")) { app?.analyzeCollection() }
                    if let set {
                        Button(tr("Reanalyze this set", "Повторить анализ сета")) {
                            resolve(set) { app?.analyzeCollection($0) }
                        }
                    } else if let folder = contextFolder, folder.isFileURL {
                        Button(tr("Reanalyze", "Повторить анализ") + " · " + folder.lastPathComponent) {
                            app?.analyzeCollection(folder)
                        }
                    }
                }
                if let provider {
                    Divider()
                    if let set {
                        Button(tr("Review this set", "Проверить сет") + " · " + provider) {
                            resolve(set) { review = ReviewFolder(id: $0, provider: provider) }
                        }
                    }
                    Button(tr("Review folder or archive…", "Проверить папку или архив…") + "  " + provider) {
                        let panel = NSOpenPanel()
                        LibraryCommands.configureSetPicker(panel)
                        panel.begin { response in
                            if response == .OK, let url = panel.url { review = ReviewFolder(id: url, provider: provider) }
                        }
                    }
                    Divider()
                    Picker(provider, selection: $mode) {
                        Text(tr("Auto · NE in foreground, GPU in background", "Авто · NE в приложении, GPU в фоне")).tag("auto")
                        Text("Neural Engine").tag("ne")
                        Text("GPU").tag("gpu")
                    }
                }
                if LibraryCommands.passiveClassifier != nil || Settings.shared.config.detectorSetup.detects {
                    Toggle(tr("Background analysis", "Фоновая разметка"), isOn: Binding(
                        get: { !disabled }, set: { enabled in
                            disabled = !enabled
                            Task {
                                if enabled {
                                    await store.enablePassiveLibrary(LibraryCommands.passiveClassifier, providers: LibraryCommands.providers, detector: Settings.shared.config.detectorSetup, priority: LibraryCommands.priorityPreview, cropQuality: MissionWorkspace.contextEditorEnabled, analyzeDirector: MissionWorkspace.contextEditorEnabled)
                                } else { await store.disablePassiveLibrary() }
                            }
                        }))
                }
            } label: {
                Label(commands.job == nil ? tr("Analysis", "Анализ") : commands.progress, systemImage: "slider.horizontal.3")
            }
            .fixedSize()
            .onChange(of: commands.finished) { refresh() }
            .sheet(item: $review) { item in
                PredictionReview(store: store, folder: item.id, provider: item.provider, russian: russian)
            }
            .alert(failure, isPresented: Binding(get: { !failure.isEmpty }, set: { if !$0 { failure = "" } })) {}
        }
    }
}

struct PredictionReview: View {
    let store: ThumbnailStore
    let folder: URL
    let provider: String
    let russian: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var photos = [ReviewPhoto]()
    @State private var labels = [String]()
    @State private var label = ""
    @State private var index = 0
    @State private var picture: CGImage?
    @State private var shownID: Int64?
    @State private var failure = ""
    @State private var loading = true
    @State private var saving = false
    @State private var blind = false
    @AppStorage("LibraryReviewThreshold") private var threshold = 0.5
    private func tr(_ en: String, _ ru: String) -> String { russian ? ru : en }

    private func mark(_ present: Bool?) {
        let photo = photos[index], key = label, position = index
        saving = true
        Task {
            defer { saving = false }
            do {
                try await store.markReview(photo, provider: provider, label: key, present: present)
                photos[position].marks[key] = present
            } catch { failure = error.localizedDescription }
        }
    }

    private var summary: String {
        var tp = 0, fp = 0, fn = 0, tn = 0, hits = 0, scored = 0
        for photo in photos {
            guard let score = photo.scores[label] else { continue }
            scored += 1
            let hit = score >= threshold
            if hit { hits += 1 }
            guard let truth = photo.marks[label] else { continue }
            if truth { if hit { tp += 1 } else { fn += 1 } }
            else if hit { fp += 1 } else { tn += 1 }
        }
        func ratio(_ count: Int, _ total: Int) -> String {
            total == 0 ? "—" : (Double(count)/Double(total)).formatted(.percent.precision(.fractionLength(1)))
        }
        return tr("Hits", "Срабатывания") + " \(hits)/\(scored)  ·  " + tr("Reviewed", "Проверено") +
            " \(tp+fp+fn+tn)  ·  " + tr("Precision", "Точность") + " " + ratio(tp,tp+fp) +
            "  ·  " + tr("Recall", "Полнота") + " " + ratio(tp,tp+fn) + "  ·  FP \(fp)  FN \(fn)"
    }

    @concurrent static func image(_ photo: ReviewPhoto) async -> CGImage? {
        if ArchivePath.isArchiveEntryOnDisk(photo.url) {
            guard !Task.isCancelled, let bytes = try? ArchiveReader.shared.read(photo.url),
                  bytes.stamp.size == Int(photo.size), bytes.stamp.modified.timeIntervalSinceReferenceDate == photo.modified,
                  !Task.isCancelled, let thumb = try? ThumbnailMaker.make(from: bytes.data,
                    decoder: DecoderRegistry.decoder(for: bytes.data).forRole(.thumbnail), maxSide: 1440) else { return nil }
            return ThumbnailMaker.decodeImage(thumb.jpeg)
        }
        guard let info = try? photo.url.resourceValues(forKeys: [.fileSizeKey,.contentModificationDateKey]),
              info.fileSize == Int(photo.size), info.contentModificationDate?.timeIntervalSinceReferenceDate == photo.modified
              else { return nil }
        if let source = CGImageSourceCreateWithURL(photo.url as CFURL, nil),
           let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1440, kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary) { return image }
        guard !Task.isCancelled, let data = try? Data(contentsOf: photo.url, options: .mappedIfSafe),
              let thumb = try? ThumbnailMaker.make(from: data, decoder: DecoderRegistry.decoder(for: data).forRole(.thumbnail),
                                                   maxSide: 1440) else { return nil }
        return ThumbnailMaker.decodeImage(thumb.jpeg)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(provider).font(.headline)
                Text(folder.lastPathComponent).lineLimit(1)
                Spacer()
                Toggle(tr("Hide scores", "Скрыть оценки"), isOn: $blind)
                Button(tr("Done","Готово")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if loading { ProgressView() }
            else if labels.isEmpty {
                Text(tr("No scores yet. Analyze this folder first.", "Оценок нет. Сначала запустите анализ этой папки."))
            } else {
                let photo = photos[index]
                HStack {
                    Text(tr("Threshold", "Порог"))
                    Slider(value: $threshold, in: 0...1, step: 0.01).frame(width: 160)
                    Text(threshold, format: .percent).monospacedDigit()
                    Spacer()
                    Text(summary).font(.caption)
                }
                HStack {
                    ZStack {
                        Color.black
                        if let picture, shownID == photo.id {
                            Image(decorative: picture, scale: 1).resizable().scaledToFit()
                        } else { Text(tr("Preview unavailable", "Нет превью")).foregroundStyle(.white) }
                    }
                    .task(id: photo.id) {
                        picture = nil
                        let value = await Self.image(photo)
                        if !Task.isCancelled { picture = value; shownID = photo.id }
                    }
                    VStack(alignment: .leading) {
                        ScrollView { ForEach(labels, id: \.self) { key in
                            Button { label = key } label: {
                                HStack {
                                    Image(systemName: label == key ? "largecircle.fill.circle" : "circle")
                                    Text(key)
                                    Spacer()
                                    if let mark = photo.marks[key] {
                                        Image(systemName: mark ? "checkmark" : "xmark")
                                    }
                                    if !blind, let score = photo.scores[key] {
                                        Text(score, format: .percent.precision(.fractionLength(1)))
                                            .foregroundStyle(score >= threshold ? Color.accentColor : .secondary)
                                    } else { Text("—") }
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                        }
                        Divider()
                        Text(tr("Is this label present?", "Метка есть на фото?"))
                        HStack {
                            Button(tr("Yes","Да")) { mark(true) }.tint(photo.marks[label] == true ? .green : .secondary)
                            Button(tr("No","Нет")) { mark(false) }.tint(photo.marks[label] == false ? .red : .secondary)
                            Button(tr("Clear","Сброс")) { mark(nil) }
                        }.buttonStyle(.borderedProminent).disabled(saving || shownID != photo.id || picture == nil || photo.scores[label] == nil)
                    }.frame(width: 232)
                }
                HStack {
                    Button("←") { index -= 1 }.keyboardShortcut(.leftArrow, modifiers: []).disabled(index == 0)
                    Text("\(index+1) / \(photos.count)").monospacedDigit()
                    Button("→") { index += 1 }.keyboardShortcut(.rightArrow, modifiers: []).disabled(index+1 == photos.count)
                    Text(photo.url.lastPathComponent).lineLimit(1)
                    Spacer()
                    Button(tr("Next unreviewed", "Без отметки")) {
                        for step in 1...photos.count {
                            let i = (index+step) % photos.count
                            if photos[i].marks[label] == nil, photos[i].scores[label] != nil { index = i; break }
                        }
                    }
                    Button(tr("Next hit", "Следующее срабатывание")) {
                        for step in 1...photos.count {
                            let i = (index+step) % photos.count
                            if let score = photos[i].scores[label], score >= threshold { index = i; break }
                        }
                    }
                    .disabled(blind)
                }
            }
            if !failure.isEmpty { Text(failure).foregroundStyle(.red) }
        }
        .padding(20).frame(width: 880, height: 560)
        .task {
            defer { loading = false }
            do {
                photos = try await store.reviewPhotos(folder, provider: provider)
                labels = Set(photos.flatMap { $0.scores.keys }).sorted()
                label = labels.first ?? ""
            } catch { failure = error.localizedDescription }
        }
    }
}
