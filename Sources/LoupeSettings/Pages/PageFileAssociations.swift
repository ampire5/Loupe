import SettingsKit
import SwiftUI

extension SettingsPanel {
    // The page and Settings search can both present the controls. Share one prompt sequence.
    private static let associationModel = FileAssociations.live()

    static let fileAssociations = SettingsPage("file-associations", "File Associations", symbol: "doc.badge.gearshape", sections: [
        SettingsSection("Default applications", rows: [
            .custom("File Associations", searchTexts: {
                ["File Associations", "Set All", "Default apps"] + AssociationFormat.all.flatMap { [$0.title, $0.extensions] }
            }) { FileAssociationsView(model: associationModel) }
        ])
    ])
}

private struct FileAssociationsView: View {
    let model: FileAssociations

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            HStack {
                Button("Set All to Loupe…") { Task { await model.set(AssociationFormat.all) } }
                    .disabled(model.busy || !AssociationFormat.all.contains(where: model.canSet))
                Button("Refresh") { Task { await model.refresh() } }.disabled(model.busy)
            }
            Text("macOS may ask you to confirm each change.").foregroundStyle(.secondary)
            if !model.status.isEmpty { Text(model.status).accessibilityAddTraits(.updatesFrequently) }
            ForEach(model.failures, id: \.self) { Text($0).foregroundStyle(.secondary).textSelection(.enabled) }
            group("Images", formats: AssociationFormat.images)
            group("Documents", formats: AssociationFormat.documents)
            group("Comic books", formats: AssociationFormat.comics)
            group("Video", formats: AssociationFormat.videos)
        }
        .padding(12)
        .task { await model.refresh() }
    }

    private func group(_ title: String, formats: [AssociationFormat]) -> some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(formats) { format in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(format.title)
                        Text(format.extensions).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    let handler = model.handlers[format.id]
                    Text(handler?.displayName ?? "Checking…")
                        .foregroundStyle(.secondary)
                        .help(handler?.applicationPath ?? "")
                    Button("Set to Loupe…") { Task { await model.set([format]) } }
                        .disabled(model.busy || !model.canSet(format))
                        .accessibilityLabel("Set Loupe as default for \(format.title)")
                }
            }
        }
        .padding(.top, 8)
    }
}
