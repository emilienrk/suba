import SubaCore
import SubaUI
import SwiftUI

/// The search in one conversation. What is on the iPhone at once, then further back as its older messages come.
struct ChatSearch: View {
    let model: ChatModel
    @State private var query = ""
    @State private var isSearching = true
    @State private var found: [Found] = []
    @State private var end = End.none
    @Environment(\.dismiss) private var dismiss

    private enum End { case none, beginning, noNetwork }

    var body: some View {
        NavigationStack {
            List {
                ForEach(found) { result in
                    Button { show(result) } label: { line(result) }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                        .accessibilityIdentifier("result")
                }
                if let note {
                    Text(note)
                        .foregroundStyle(Palette.muted)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 30)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Palette.background)
            .navigationTitle("Rechercher")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, isPresented: $isSearching, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Rechercher dans la discussion")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } }
            }
            .task(id: query) { await search() }
        }
    }

    private var note: LocalizedStringKey? {
        switch end {
        case .none: nil
        case .beginning: found.isEmpty ? "Aucun message ne contient « \(query) »." : nil
        case .noNetwork: "Les messages plus anciens ne sont pas sur cet iPhone, et le serveur est injoignable."
        }
    }

    private func search() async {
        end = .none
        look()
        // Not at each letter.
        guard !query.trimmed.isEmpty, (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
        do {
            while try await model.client.sync.loadOlder(model.id) { look() }
            end = .beginning
        } catch {
            if !Task.isCancelled { end = .noNetwork }
        }
    }

    private func look() {
        found = (try? model.client.store.search(query, in: model.id, limit: 200)) ?? []
    }

    private func show(_ result: Found) {
        UIApplication.shared.closeKeyboard()
        dismiss()
        guard let message = result.message else { return }
        Task { await model.reveal(message) }
    }

    private func line(_ result: Found) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(result.at.short).font(.subheadline).foregroundStyle(Palette.muted)
            Text(verbatim: result.extract.plain).lineLimit(3)
        }
        .foregroundStyle(Palette.text)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .contentShape(.rect)
    }
}
