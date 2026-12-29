import SubaCore
import SwiftUI

/// The value only lives in the field, and only leaves by `save`. The field is emptied as soon as it is given.
struct SecretView: View {
    let secret: Block.Secret
    let block: Block
    let isConnected: Bool
    let save: (String) async throws -> Void
    @State private var value = ""
    @State private var isSaving = false
    @State private var hasFailed = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let kind = secret.kind ?? .variable
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: kind.icon).accessibilityHidden(true)
                Text(verbatim: secret.name)
            }
                .font(.callout.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            if block.open {
                Group {
                    (secret.why.isEmpty ? Text("L'agent a besoin de ce secret.", bundle: .module) : Text(secret.why))
                        .fixedSize(horizontal: false, vertical: true)
                    SteadyText(texts: [
                        Text("Ce secret sera partagé avec cet agent, hors de la discussion. Un terminal peut en lire le contenu.", bundle: .module),
                        Text("Il faut une connexion : sa valeur n'est jamais gardée sur \(ThisDevice.the).", bundle: .module),
                        Text("Échec de l’enregistrement. Vérifie le secret et réessaie.", bundle: .module).foregroundStyle(Palette.danger),
                    ], shown: !isConnected ? 1 : hasFailed ? 2 : 0)
                }
                .font(.subheadline)
                .foregroundStyle(Palette.muted)
                let layout = typeSize.isAccessibilitySize || kind != .variable ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
                layout {
                    SecretInput(kind: kind, value: $value, submit: give)
                        .font(.callout)
                        .modifier(TypingBox())
                    Button(action: give) { WorkingLabel(texts: [Text("Enregistrer", bundle: .module)], isWorking: isSaving) }
                        .buttonStyle(.main)
                        .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: false)
                        .disabled(!isConnected || value.isEmpty || isSaving)
                }
                .padding(.top, 4)
            } else {
                let isSaved = block.answer != nil
                (isSaved ? Text("Secret enregistré pour cet agent.", bundle: .module) : Text("Sans réponse", bundle: .module))
                    .font(.subheadline)
                    .foregroundStyle(isSaved ? Palette.live : Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .card()
        .onDisappear { value = "" }
        .onChange(of: value) { if !$1.isEmpty { hasFailed = false } }
        .sensoryFeedback(.error, trigger: hasFailed) { $1 }
    }

    private func give() {
        guard isConnected, !isSaving, !value.isEmpty else { return }
        let given = value
        (value, isSaving) = ("", true)
        Task {
            do { try await save(given) } catch { (isSaving, hasFailed) = (false, true) }
        }
    }
}

extension ButtonStyle where Self == BlockButtonStyle {
    static var main: BlockButtonStyle { .main }
}
