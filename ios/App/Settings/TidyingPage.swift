import SubaCore
import SubaUI
import SwiftUI

/// Archiving, the automatic conversations, the room used and the export.
struct TidyingPage: View {
    @Environment(Client.self) private var client
    @AppStorage(Preferences.automaticApart) private var automaticApart = true
    @State private var status = Remote<ServerStatus>()
    /// What was just chosen, until the server says the same.
    @State private var wanted: Int??
    @State private var errand = Errand()
    @State private var export = Errand()
    @State private var archive: Archive?

    private struct Archive: Identifiable { let url: URL; var id: URL { url } }

    private static let size = ByteCountFormatStyle(style: .file, spellsOutZero: false)
    private static let choices = [7, 14, 30, 90, 180, 365]

    var body: some View {
        SettingsForm {
            Section {
                Picker("Archiver après", selection: Binding { wanted ?? client.settings?.archiveAfterDays } set: { archive(after: $0) }) {
                    Text("Jamais").tag(Int?.none)
                    ForEach(Set(Self.choices + [client.settings?.archiveAfterDays].compactMap(\.self)).sorted(), id: \.self) {
                        Text("\($0) jours").tag(Int?($0))
                    }
                }
                .disabled(client.settings == nil || client.isOffline || errand.isRunning)
                Toggle("Ranger les résumés automatiques à part", isOn: $automaticApart)
            } footer: {
                Text("Une discussion sans message depuis ce délai quitte la liste, sauf si elle est épinglée. La recherche la trouve toujours, et elle revient dès que tu y écris.\n\nLes résumés automatiques sont les discussions nées d’une tâche ou d’un webhook.").foregroundStyle(Palette.muted)
            }
            Section("Place prise sur le serveur") {
                RemoteRow(remote: status, retry: load)
                if let status = status.value {
                    LabeledContent("Discussions", value: Int64(status.database), format: Self.size)
                    LabeledContent("Fichiers", value: Int64(status.files), format: Self.size)
                    LabeledContent("Encore libre", value: Int64(status.free), format: Self.size)
                }
            }
            Section {
                Button { save() } label: {
                    HStack {
                        Label("Tout exporter", systemImage: "square.and.arrow.up")
                        Spacer()
                        if export.isRunning { ProgressView() }
                    }
                }
                .disabled(export.isRunning || client.isOffline)
            } footer: {
                Text(export.isRunning ? "Le serveur prépare l’archive. Garde l’app ouverte." : "Discussions, fichiers, mémoire et consignes, dans une archive. Les secrets n’y sont pas.").foregroundStyle(Palette.muted)
            }
        }
        .navigationTitle("Rangement")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: client.isConnected) { await load() }
        .onChange(of: client.settings) { wanted = nil }
        .sheet(item: $archive, onDismiss: Self.clean) { ShareSheet(url: $0.url) }
        .alert(errand)
        .alert(export)
    }

    private func load() async { await status.load { try await client.api.status() } }

    private func archive(after days: Int?) {
        wanted = .some(days)
        errand.run {
            do { try await client.changeSettings(archiveAfterDays: days) } catch { wanted = nil; throw error }
        }
    }

    // MARK: The archive

    private static let folder = URL.temporaryDirectory.appending(path: "Export", directoryHint: .isDirectory)

    /// Everything is in there: it does not stay on the iPhone once it is shared.
    private static func clean() { try? FileManager.default.removeItem(at: folder) }

    private func save() {
        export.run {
            Self.clean()
            let received = try await client.api.export()
            try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
            let day = Date.now.formatted(.iso8601.year().month().day()), url = Self.folder.appending(path: "suba-\(day).tar.gz")
            try FileManager.default.moveItem(at: received, to: url)
            archive = Archive(url: url)
        }
    }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
