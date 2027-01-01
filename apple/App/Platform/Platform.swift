import SafariServices
import SubaCore
import SubaUI
import SwiftUI
import UIKit

// What the files of `Common` ask of the iPhone. The Mac app has the same names in its own `Platform`.

/// Before something covers a conversation.
@MainActor func closeKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

/// Goes on when the app leaves the screen, for the seconds that iOS allows.
@MainActor func stayingAwake<Value>(_ work: () async throws -> Value) async rethrows -> Value {
    let task = UIApplication.shared.beginBackgroundTask()
    defer { UIApplication.shared.endBackgroundTask(task) }
    return try await work()
}

/// What the user types in a field that is not a sentence.
enum Typing { case name, address, symbols, capitals }

extension View {
    func inlineTitle() -> some View { navigationBarTitleDisplayMode(.inline) }

    @ViewBuilder func typing(_ typing: Typing) -> some View {
        switch typing {
        case .name: textInputAutocapitalization(.never).autocorrectionDisabled()
        case .address: textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
        case .symbols: keyboardType(.numbersAndPunctuation).autocorrectionDisabled().textInputAutocapitalization(.never)
        case .capitals: textInputAutocapitalization(.characters)
        }
    }

    /// What is chosen, in the row of a form, as the pickers of iOS show theirs.
    func pickerValue() -> some View {
        HStack(spacing: 6) {
            self
            Image(systemName: "chevron.up.chevron.down").imageScale(.small).accessibilityHidden(true)
        }
        .foregroundStyle(Palette.link)
    }

    /// What a long press lifts.
    func menuShape(_ shape: some Shape) -> some View { contentShape(.contextMenuPreview, shape) }

    /// Over the whole screen.
    func covers<Item: Identifiable>(item: Binding<Item?>, @ViewBuilder content: @escaping (Item) -> some View) -> some View {
        fullScreenCover(item: item, content: content)
    }
}

extension ToolbarItemPlacement {
    static var trailing: Self { .topBarTrailing }
}

extension SearchFieldPlacement {
    /// Always there, under the title.
    static var underTitle: Self { .navigationBarDrawer(displayMode: .always) }
}

extension Voice {
    static let microphoneSettings = UIApplication.openSettingsURLString
    static let nothingRecorded: LocalizedStringResource = "Touche le micro pour dicter, maintiens-le pour un vocal."
}

extension Owner {
    static func phrase(_ reason: String) -> String { reason }
}

extension Preferences {
    static let canVibrate = true
}

extension Preferences.Theme {
    var style: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }
}

/// The page where a provider signs the user in. In the app: iOS could give the link to the app of the provider, which would not
/// know what to do with it.
@MainActor final class SignInPage {
    private var page: SFSafariViewController?

    func open(_ url: URL) {
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        var top = window?.rootViewController
        while let next = top?.presentedViewController { top = next }
        let page = SFSafariViewController(url: url)
        self.page = page
        top?.present(page, animated: true)
    }

    func close() { page?.dismiss(animated: true) }
}

struct ShareSheet: UIViewControllerRepresentable {
    let urls: [URL]

    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: urls, applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
