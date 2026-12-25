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
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "key.horizontal").accessibilityHidden(true)
                Text(verbatim: secret.name)
            }
                .font(.callout.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            if block.open {
                Group {
                    (secret.why.isEmpty ? Text("L'agent a besoin de ce secret.", bundle: .module) : Text(secret.why))
                        .fixedSize(horizontal: false, vertical: true)
                    SteadyText(texts: [
                        Text("Sa valeur va droit dans le .env du serveur, jamais dans la discussion.", bundle: .module),
                        Text("Il faut une connexion : sa valeur n'est jamais gardée sur \(ThisDevice.the).", bundle: .module),
                        Text("Pas enregistrée. Colle-la encore une fois.", bundle: .module).foregroundStyle(Palette.danger),
                    ], shown: !isConnected ? 1 : hasFailed ? 2 : 0)
                }
                .font(.subheadline)
                .foregroundStyle(Palette.muted)
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
                layout {
                    SecureField(text: $value, prompt: Text("Coller la valeur", bundle: .module).foregroundStyle(Palette.muted)) {
                        Text("Valeur du secret", bundle: .module)
                    }
                    .font(.callout)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit(give)
                    .privacySensitive()
                    .modifier(TypingBox())
                    Button(action: give) { WorkingLabel(texts: [Text("Enregistrer", bundle: .module)], isWorking: isSaving) }
                        .buttonStyle(.main)
                        .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: false)
                        .disabled(!isConnected || value.isEmpty && !isSaving)
                }
                .padding(.top, 4)
            } else {
                let isSaved = block.answer != nil
                (isSaved ? Text("Enregistré. L'agent peut l'utiliser sans le lire.", bundle: .module) : Text("Sans réponse", bundle: .module))
                    .font(.subheadline)
                    .foregroundStyle(isSaved ? Palette.live : Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .card()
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
