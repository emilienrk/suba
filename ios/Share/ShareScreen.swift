import SubaCore
import SubaUI
import SwiftUI

struct ShareScreen: View {
    let model: ShareModel?
    /// True once it is sent.
    let end: (Bool) -> Void

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.background)
                .navigationTitle("Envoyer à un agent")
                .navigationBarTitleDisplayMode(.inline)
        }
        .tint(Palette.link)
        .interactiveDismissDisabled(model?.state == .sending)
        .onChange(of: model?.state) { if model?.state == .sent { end(true) } }
    }

    @ViewBuilder private var content: some View {
        if let model {
            switch model.state {
            case .writing, .sending, .sent: ShareForm(model: model) { model.giveUp(); end(false) }
            case .waiting:
                outcome("Pas de connexion", "wifi.slash", Text("Ton message partira tout seul dès que ton serveur répondra.")) { end(true) }
            case .refused(let reason):
                outcome("Suba n’a pas pu l’envoyer", "exclamationmark.triangle", Text(verbatim: reason)) { end(false) }
            }
        } else {
            outcome("Suba n’est pas prêt", "iphone", Text("Ouvre l’app Suba et relie cet iPhone à ton serveur, puis reviens ici.")) { end(false) }
        }
    }

    private func outcome(_ title: LocalizedStringKey, _ symbol: String, _ details: Text, _ close: @escaping () -> Void) -> some View {
        ContentUnavailableView(title, systemImage: symbol, description: details)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK", action: close) } }
    }
}

private struct ShareForm: View {
    @Bindable var model: ShareModel
    @Environment(\.dynamicTypeSize) private var typeSize
    let cancel: () -> Void

    private var isSending: Bool { model.state != .writing }

    var body: some View {
        Form {
            Group {
                Section {
                    if let text = model.text { Text(verbatim: text).font(.subheadline).foregroundStyle(Palette.muted).lineLimit(4) }
                    ForEach(model.items) { item in FileRow(item: item) { model.remove(item) } }
                    TextField("Ajoute un mot", text: $model.words, axis: .vertical).lineLimit(1...6).accessibilityIdentifier("words")
                }
                Section("Dans une nouvelle discussion") {
                    ForEach(model.snapshot.agents) { agent in
                        choice(.agent(agent.id), agent.avatar, agent.name, agent.description)
                    }
                }
                if !model.snapshot.conversations.isEmpty {
                    Section("Dans une discussion récente") {
                        ForEach(model.snapshot.conversations) { conversation in
                            let agent = model.snapshot.agents.first { $0.id == conversation.agent }
                            choice(.conversation(conversation.id), agent?.avatar, conversation.title, agent?.name ?? "")
                        }
                    }
                }
            }
            .listRowBackground(Palette.card)
        }
        .scrollContentBackground(.hidden)
        .foregroundStyle(Palette.text, Palette.muted)
        .disabled(isSending)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Annuler", action: cancel).disabled(isSending) }
            ToolbarItem(placement: .confirmationAction) {
                if isSending {
                    ProgressView().accessibilityLabel(Text("Envoi…"))
                } else {
                    Button("Envoyer") { Task { await model.send() } }.disabled(!model.canSend)
                }
            }
        }
    }

    private func choice(_ destination: ShareModel.Destination, _ avatar: Agent.Avatar?, _ title: String, _ details: String) -> some View {
        Button { model.destination = destination } label: {
            HStack(spacing: 12) {
                AvatarView(avatar, size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: title)
                    if !details.isEmpty { Text(verbatim: details).font(.footnote).foregroundStyle(Palette.muted) }
                }
                .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                Spacer(minLength: 0)
                if model.destination == destination {
                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Palette.link).accessibilityHidden(true)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(model.destination == destination ? .isSelected : [])
    }
}

private struct FileRow: View {
    let item: ShareModel.Item
    @Environment(\.dynamicTypeSize) private var typeSize
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Group {
                switch item.state {
                case .preparing: ProgressView()
                case .ready(let attachment): Image(systemName: attachment.file.kind.symbol).foregroundStyle(Palette.muted)
                case .failed: Image(systemName: "exclamationmark.triangle").foregroundStyle(Palette.danger)
                }
            }
            .frame(minWidth: 28)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: item.name).truncationMode(.middle)
                details.font(.footnote).monospacedDigit().foregroundStyle(Palette.muted)
            }
            .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
            Spacer(minLength: 0)
            Button("Retirer \(item.name)", systemImage: "xmark.circle.fill", action: remove)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(Palette.muted)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("file")
    }

    private var details: Text {
        switch item.state {
        case .preparing(let fraction): Text("Préparation, \(fraction.formatted(.percent.precision(.fractionLength(0))))")
        case .ready(let attachment): Text(verbatim: Int64(attachment.file.size).formatted(.byteCount(style: .file)))
        case .failed(let problem): Text(verbatim: problem.words)
        }
    }
}
