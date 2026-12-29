import SubaCore
import SwiftUI
import UniformTypeIdentifiers

extension SecretKind {
    public var title: String {
        switch self {
        case .variable: String(localized: "Variable", bundle: .module)
        case .text: String(localized: "Texte multiligne", bundle: .module)
        case .file: String(localized: "Fichier", bundle: .module)
        }
    }

    public var icon: String {
        switch self {
        case .variable: "key.horizontal"
        case .text: "text.alignleft"
        case .file: "doc.badge.lock"
        }
    }
}

public struct SecretInput: View {
    private let kind: SecretKind
    @Binding private var value: String
    private let submit: () -> Void
    @State private var choosing = false
    @State private var filename = ""
    @State private var failed = false

    public init(kind: SecretKind, value: Binding<String>, submit: @escaping () -> Void = {}) {
        self.kind = kind
        _value = value
        self.submit = submit
    }

    public var body: some View {
        Group {
            switch kind {
            case .variable:
                SecureField(text: $value, prompt: Text("Coller la valeur", bundle: .module)) {
                    Text("Valeur du secret", bundle: .module)
                }
                .submitLabel(.done)
                .onSubmit(submit)
            case .text:
                VStack(alignment: .leading, spacing: 6) {
                    Text("Texte multiligne · 32 Kio maximum", bundle: .module).font(.caption)
                    TextEditor(text: $value)
                        .font(.callout.monospaced())
                        .frame(minHeight: 96, maxHeight: 160)
                        .accessibilityLabel(Text("Texte du secret", bundle: .module))
                        .writingToolsBehavior(.disabled)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                }
            case .file:
                VStack(alignment: .leading, spacing: 6) {
                    Button { choosing = true } label: {
                        Label {
                            if value.isEmpty { Text("Choisir un fichier", bundle: .module) }
                            else { Text(verbatim: filename).lineLimit(1).truncationMode(.middle) }
                        } icon: { Image(systemName: value.isEmpty ? "doc.badge.plus" : "checkmark.circle") }
                    }
                    .buttonStyle(.bordered)
                    if failed {
                        Text("Fichier illisible, vide ou trop volumineux.", bundle: .module).foregroundStyle(Palette.danger)
                    }
                    Text("512 Kio maximum. La variable contiendra le chemin du fichier temporaire.", bundle: .module)
                        .font(.caption).foregroundStyle(Palette.muted)
                }
                .fileImporter(isPresented: $choosing, allowedContentTypes: [.data]) { result in
                    do {
                        let url = try result.get()
                        value = try Self.read(url).base64EncodedString()
                        filename = url.lastPathComponent
                        failed = false
                    } catch {
                        value = ""
                        failed = true
                    }
                }
            }
        }
        .autocorrectionDisabled()
        .privacySensitive()
        .accessibilityIdentifier("value")
    }

    private static func read(_ url: URL) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let limit = 512 * 1024
        guard let data = try file.read(upToCount: limit + 1), !data.isEmpty, data.count <= limit else {
            throw CocoaError(.fileReadTooLarge)
        }
        return data
    }
}
