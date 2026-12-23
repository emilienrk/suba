import SubaCore
import SubaUI
import SwiftUI

/// First what is on the iPhone, at once, then what only the server has.
struct SearchResults: View {
    let query: String
    @Environment(Client.self) private var client
    @Environment(Router.self) private var router
    @State private var found: [Found] = []
    @State private var isOver = false

    var body: some View {
        List {
            ForEach(found) { result in
                Button { router.discussions = [.init(id: result.conversation, message: result.message)] } label: { line(result) }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("result")
            }
            if found.isEmpty, isOver {
                Text("Aucune discussion ne contient « \(query) ».")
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
        .task(id: query) {
            isOver = false
            found = (try? client.store.search(query)) ?? []
            // Not at each letter.
            guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
            let others = (try? await client.api.search(query)) ?? []
            guard !Task.isCancelled else { return }
            let known = Set(found.map(\.id))
            found += others.filter { !known.contains($0.id) }
            isOver = true
        }
    }

    private func line(_ result: Found) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(result.title).font(.headline).lineLimit(1)
                Spacer(minLength: 0)
                Text(result.at.short).font(.subheadline).foregroundStyle(Palette.muted)
            }
            if result.locked {
                Label("Verrouillée", systemImage: "lock").font(.subheadline).foregroundStyle(Palette.muted)
            } else if !result.extract.isEmpty {
                Text(verbatim: result.extract.plain).font(.subheadline).foregroundStyle(Palette.muted).lineLimit(2)
            }
        }
        .foregroundStyle(Palette.text)
        .padding(.vertical, 4)
        .contentShape(.rect)
    }
}
