import AppKit
import SubaCore
import SwiftUI

// What the files of `Common` ask of the Mac. The iPhone app has the same names in its own `Platform`.

/// There is no keyboard to put away.
@MainActor func closeKeyboard() {}

/// A Mac does not suspend its apps.
@MainActor func stayingAwake<Value>(_ work: () async throws -> Value) async rethrows -> Value { try await work() }

/// What the user types in a field that is not a sentence.
enum Typing { case name, address, symbols, capitals }

extension View {
    func inlineTitle() -> some View { self }
    func typing(_ typing: Typing) -> some View { autocorrectionDisabled() }
    func menuShape(_ shape: some Shape) -> some View { self }

    /// What is chosen, in the row of a form, as the pickers of macOS show theirs.
    func pickerValue() -> some View {
        HStack(spacing: 10) {
            self
            Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold)).frame(width: 20, height: 20).background(.quaternary, in: .circle)
                .padding(.trailing, 3)
                .accessibilityHidden(true)
        }
    }

    func covers<Item: Identifiable>(item: Binding<Item?>, @ViewBuilder content: @escaping (Item) -> some View) -> some View {
        sheet(item: item, content: content)
    }
}

extension ToolbarItemPlacement {
    static var trailing: Self { .primaryAction }
}

extension SearchFieldPlacement {
    static var underTitle: Self { .automatic }
}

extension Voice {
    static let microphoneSettings = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
    static let nothingRecorded: LocalizedStringResource = "Rien n’a été enregistré."
}

extension Owner {
    /// macOS puts it in a sentence: « Suba » souhaite ouvrir…
    static func phrase(_ reason: String) -> String { reason.prefix(1).lowercased() + reason.dropFirst() }
}

extension Preferences {
    static let canVibrate = false
}

extension Preferences.Theme {
    /// Null: that of the Mac.
    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

/// The page where a provider signs the user in: their browser already knows them.
@MainActor final class SignInPage {
    func open(_ url: URL) { NSWorkspace.shared.open(url) }
    func close() {}
}
