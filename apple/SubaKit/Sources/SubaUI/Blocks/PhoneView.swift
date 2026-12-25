import SubaCore
import SwiftUI

/// What an agent asks of the iPhone: a card that says all that will be done, or a line for what is only read.
struct PhoneView: View {
    let request: Block.PhoneRequest
    let block: Block
    let isConnected: Bool
    let approve: () async throws -> Void
    let refuse: () async throws -> Void
    @State private var working: Choice?
    @State private var hasFailed = false
    @ScaledMetric(relativeTo: .callout) private var tile: CGFloat = 44
    @Environment(\.openURL) private var openURL

    private enum Choice { case yes, no }

    /// Those of the iPhone, which a Mac cannot open.
    private var hasSettings: Bool {
        #if os(macOS)
        false
        #else
        true
        #endif
    }

    var body: some View {
        if request.isReading { line } else { card }
    }

    private var line: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: symbol).accessibilityHidden(true)
                Text(request.reading(block.answer, isOpen: block.open))
            }
                .foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 32)
            if block.answer == .notAllowed, hasSettings { settings }
        }
        .font(.subheadline)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: details.count > 1 ? .top : .center, spacing: 12) {
                Image(systemName: symbol)
                    .font(.title3)
                    .frame(width: min(tile, 64), height: min(tile, 64))
                    .background(Palette.field, in: .rect(cornerRadius: 13))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(request.heading).font(.callout.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    ForEach(details.indices, id: \.self) { Text(details[$0]).font(.subheadline).foregroundStyle(Palette.muted) }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if !block.open {
                outcome
            } else {
                #if os(macOS)
                Text("Réponds depuis ton iPhone.", bundle: .module).font(.subheadline).foregroundStyle(Palette.muted)
                #else
                choices
                #endif
            }
        }
        .card()
        .sensoryFeedback(.error, trigger: hasFailed) { $1 }
    }

    private var choices: some View {
        ButtonsLayout {
            Button { choose(.no) } label: { WorkingLabel(texts: [Text("Non", bundle: .module)], isWorking: working == .no) }
                .buttonStyle(BlockButtonStyle())
            Button { choose(.yes) } label: {
                WorkingLabel(texts: [yes, Text("Réessayer", bundle: .module), Text("Il faut une connexion", bundle: .module)],
                             shown: !isConnected ? 2 : hasFailed ? 1 : 0, isWorking: working == .yes)
            }
                .buttonStyle(.main)
                .layoutValue(key: ButtonsLayout.Share.self, value: 2)
        }
        .disabled(!isConnected)
        .allowsHitTesting(working == nil)
    }

    private var yes: Text {
        switch request.action {
        case .addReminder: Text("Ajouter le rappel", bundle: .module)
        case .changeReminder: Text("Modifier le rappel", bundle: .module)
        case .completeReminder: Text("Cocher le rappel", bundle: .module)
        case .deleteReminder: Text("Supprimer le rappel", bundle: .module)
        case .addEvent: Text("Ajouter l'événement", bundle: .module)
        default: Text("Donner ma position", bundle: .module)
        }
    }

    private var outcome: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(request.outcome(block.answer))
                .font(.subheadline)
                .foregroundStyle(isError ? Palette.danger : Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            if block.answer == .notAllowed, hasSettings { settings }
        }
    }

    private var isError: Bool {
        if case .error? = block.answer { true } else { false }
    }

    private var settings: some View {
        Button { openURL(URL(string: "app-settings:")!) } label: {
            Text("Ouvrir les réglages d'iOS", bundle: .module)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Palette.link)
                .frame(minHeight: Touch.size)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private var details: [String] { request.details() }

    private var symbol: String {
        switch request.action {
        case .addReminder, .changeReminder: "bell"
        case .completeReminder: "checkmark.circle"
        case .deleteReminder: "trash"
        case .addEvent, .listEvents: "calendar"
        case .listReminders: "checklist"
        default: "location"
        }
    }

    private func choose(_ choice: Choice) {
        (working, hasFailed) = (choice, false)
        Task {
            do {
                if choice == .yes { try await approve() } else { try await refuse() }
            } catch {
                (working, hasFailed) = (nil, true)
            }
        }
    }
}
