import AppKit
import LoupeCore
import SettingsKit
import SwiftUI

extension SettingsPanel {
    static let webImages = SettingsPage("web-images", "Web Images", symbol: "photo.badge.magnifyingglass", sections: [
        SettingsSection("SearXNG connection", rows: [
            .custom("SearXNG server", searchTexts: { ["Server address", "Test Connection", "Save Address"] }) {
                WebImagesConnection()
            },
        ]),
        SettingsSection("Saved originals", rows: [
            .custom("Save originals to") { WebImagesFolder() },
            .custom("Images per collection") { WebImageBatchSize() },
        ]),
        SettingsSection("Background downloads", rows: [
            .custom("Preload neighboring originals", searchTexts: { ["Original prefetch depth", "Concurrent original downloads"] }) {
                WebImagesPreload()
            },
        ]),
    ])
}

private struct WebImagesConnection: View {
    @State private var address = WebImagesPreferences.server?.absoluteString ?? ""
    @State private var savedAddress = WebImagesPreferences.server?.absoluteString ?? ""
    @State private var status = ""
    @State private var connectionCheck: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Server address", text: $address, prompt: Text(WebImagesPreferences.suggestedServer))
                .accessibilityLabel("SearXNG server address")
                .onSubmit(applyAddress)
                .onChange(of: address) { _, _ in
                    connectionCheck?.cancel()
                    connectionCheck = nil
                    status = ""
                }
            HStack {
                if address != savedAddress { Button("Save Address", action: applyAddress) }
                Button("Test Connection", action: testConnection).disabled(connectionCheck != nil)
            }
            if !status.isEmpty { Text(status).foregroundStyle(.secondary).textSelection(.enabled) }
        }
        .padding(12)
        .onDisappear { connectionCheck?.cancel(); connectionCheck = nil }
    }

    private func applyAddress() {
        let empty = address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let server = SearXNGClient.serverURL(address)
        guard empty || server != nil else {
            status = SearXNGClient.RequestError.invalidServer.localizedDescription
            return
        }
        connectionCheck?.cancel()
        connectionCheck = nil
        WebImagesPreferences.setServer(server)
        savedAddress = address
        status = empty ? "Server address cleared." : "Server saved."
    }

    private func testConnection() {
        guard let server = SearXNGClient.serverURL(address) else {
            status = SearXNGClient.RequestError.invalidServer.localizedDescription
            return
        }
        status = "Checking connection…"
        connectionCheck = Task {
            let client = SearXNGClient(baseURL: server)
            do {
                let engines = try await client.imageEngines()
                _ = try await client.searchImages(query: "fox", selection: .serverDefaults, page: 1)
                guard !Task.isCancelled else { return }
                status = address == savedAddress
                    ? "Connected. SearXNG advertises \(engines.count) image engines."
                    : "Connection successful. Save to use this server."
            } catch {
                guard !Task.isCancelled else { return }
                status = error.localizedDescription
            }
            connectionCheck = nil
        }
    }
}

private struct WebImagesFolder: View {
    @State private var folder = WebImagesPreferences.saveFolder

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text("Save originals to")
                Text(folder?.path(percentEncoded: false) ?? "Choose a folder")
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Button("Choose…", action: chooseFolder)
        }
        .padding(12)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        panel.prompt = "Choose"
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            WebImagesPreferences.setSaveFolder(url)
            folder = url
        }
        if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: finish) }
        else { panel.begin(completionHandler: finish) }
    }
}

private struct WebImagesPreload: View {
    @State private var preloadOriginals = WebImagesPreferences.preloadOriginals
    @State private var originalPrefetchDepth = WebImagesPreferences.originalPrefetchDepth
    @State private var originalPrefetchConcurrency = WebImagesPreferences.originalPrefetchConcurrency

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Preload neighboring originals", isOn: $preloadOriginals)
                .onChange(of: preloadOriginals) { _, enabled in WebImagesPreferences.preloadOriginals = enabled }
            Stepper(value: $originalPrefetchDepth, in: WebImagesPreferences.originalPrefetchDepthRange) {
                Text("Original prefetch depth: \(originalPrefetchDepth) per direction")
            }
            .disabled(!preloadOriginals)
            .onChange(of: originalPrefetchDepth) { _, depth in WebImagesPreferences.originalPrefetchDepth = depth }
            Stepper(value: $originalPrefetchConcurrency, in: WebImagesPreferences.originalPrefetchConcurrencyRange) {
                Text("Concurrent original downloads: \(originalPrefetchConcurrency)")
            }
            .disabled(!preloadOriginals)
            .onChange(of: originalPrefetchConcurrency) { _, concurrency in
                WebImagesPreferences.originalPrefetchConcurrency = concurrency
            }
            Text("Download neighboring originals in the background while viewing an image.")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
    }
}

private struct WebImageBatchSize: View {
    @AppStorage(WebImagesPreferences.batchSizeKey) private var count = WebImagesPreferences.defaultBatchSize

    var body: some View {
        VStack(alignment: .leading) {
            Picker("Images per collection", selection: $count) {
                ForEach(WebImagesPreferences.batchSizes, id: \.self) { Text(String($0)) }
            }.fixedSize()
            Text("Save up to this many search results in a subfolder named after the query. Choose the minimum resolution in Web Images.")
                .foregroundStyle(.secondary)
        }.padding(12)
    }
}
