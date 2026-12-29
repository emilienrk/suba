import SubaCore
import SubaUI
import SwiftUI

/// The update of the engines, then of Suba: each step as it goes, up to the moment when the server is back.
struct UpdateSection: View {
    @Binding var status: ServerStatus?
    @Environment(Client.self) private var client
    @State private var isAsking = false
    @State private var isUpdating = false
    /// The server was about to restart when it was last heard: its silence is expected.
    @State private var isRestarting = false
    @State private var errand = Errand()

    private var update: ServerStatus.Update? { status?.update }
    private var results: [ServerStatus.Update.Result] { update?.results ?? [] }

    var body: some View {
        Section {
            if isUpdating { progress } else { rest }
        } header: {
            Text("Mises à jour")
        } footer: {
            if isUpdating { Text("Quelques minutes. Tu peux quitter cette page.").foregroundStyle(Palette.muted) }
        }
        .animation(.easeOut(duration: 0.2), value: isUpdating)
        .onChange(of: update?.isUnderWay, initial: true) { if update?.isUnderWay == true { isUpdating = true } }
        .task(id: isUpdating) { await follow() }
        .sensoryFeedback(.success, trigger: isUpdating) { was, now in was && !now && Preferences.hasHaptics }
        .alert(errand)
    }

    // MARK: Nothing under way

    @ViewBuilder private var rest: some View {
        if update?.at != nil || !results.isEmpty { summary }
        ForEach(results.filter { $0.isNews }, id: \.name) { ResultRow(result: $0) }
        Button { isAsking = true } label: { Label("Mettre à jour", systemImage: "arrow.down.circle") }
            .disabled(errand.isRunning || client.isOffline)
            .confirmationDialog("Mettre à jour le serveur ?", isPresented: $isAsking, titleVisibility: .visible) {
                Button("Mettre à jour") {
                    errand.run {
                        try await client.api.update()
                        status?.update.results = []
                        // Its steps, at once.
                        if let known = try? await client.api.status(), known.update.isUnderWay { status = known }
                        isUpdating = true
                    }
                }
            } message: {
                Text("Les moteurs d’abord, puis Suba, qui attend que tes agents aient fini avant de redémarrer.")
            }
    }

    private var summary: some View {
        let isBad = results.contains { $0.problem != .none }, hasNews = results.contains { $0.before != $0.after }
        return Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(isBad ? "Tout n’a pas pu être mis à jour" : hasNews ? "Mis à jour" : "Tout est à jour").fontWeight(.medium)
                if let at = update?.at { Text(at.moment().capitalizedFirst).font(.footnote).foregroundStyle(Palette.muted) }
            }
        } icon: {
            Image(systemName: isBad ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").foregroundStyle(isBad ? Palette.danger : Palette.live)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("last-update")
    }

    // MARK: Under way

    @ViewBuilder private var progress: some View {
        let step = update?.step ?? "", steps = update?.steps ?? []
        ForEach(steps.isEmpty ? results.map(\.name) : steps, id: \.self) { name in
            if name != step, let result = results.first(where: { $0.name == name }) {
                ResultRow(result: result)
            } else {
                StepRow(name: Self.name(name), words: name == step ? "Mise à jour…" : nil)
            }
        }
        // An older server does not say where it is.
        if steps.isEmpty { StepRow(name: String(localized: "Mise à jour"), words: "En cours…") }
        if isRestarting || step == "waiting" || step == "restarting" {
            StepRow(name: String(localized: "Redémarrage"), words: step == "waiting" && client.isConnected ? "Attend que tes agents aient fini" : "Le serveur revient dans un instant")
        } else if steps.contains("suba") {
            StepRow(name: String(localized: "Redémarrage, s’il le faut"), words: nil)
        }
    }

    static func name(_ step: String) -> String { step == "suba" ? "Suba" : Backend.name(step) }

    private func follow() async {
        while isUpdating, (try? await Task.sleep(for: .seconds(1))) != nil {
            guard let known = try? await client.api.status() else { continue }
            guard !Task.isCancelled else { return }
            status = known
            isRestarting = ["waiting", "restarting"].contains(known.update.step ?? "")
            if !known.update.isUnderWay { isUpdating = false }
        }
    }
}

/// A step that is under way, or to come when it says nothing.
private struct StepRow: View {
    let name: String
    let words: LocalizedStringKey?

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name).foregroundStyle(words == nil ? Palette.muted : Palette.text)
                if let words { Text(words).font(.footnote).foregroundStyle(Palette.muted) }
            }
        } icon: {
            if words == nil { Image(systemName: "circle.dotted").foregroundStyle(Palette.muted) } else { ProgressView().controlSize(.small) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("step")
    }
}

private struct ResultRow: View {
    let result: ServerStatus.Update.Result

    var body: some View {
        let name = UpdateSection.name(result.name)
        Label {
            VStack(alignment: .leading, spacing: 3) {
                LabeledContent(name) {
                    Text(result.before == result.after ? result.after : "\(result.before) → \(result.after)").monospacedDigit()
                }
                if let problem = result.problem.words { Text(problem).font(.subheadline).foregroundStyle(Palette.danger) }
                if !result.detail.isEmpty { Text("Ce que dit \(name) : \(result.detail)").font(.footnote).foregroundStyle(Palette.muted).textSelection(.enabled) }
            }
        } icon: {
            Image(systemName: result.problem == .none ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(result.problem == .none ? Palette.live : Palette.danger)
        }
    }
}

extension ServerStatus.Update.Result {
    /// Worth a line once it is over.
    fileprivate var isNews: Bool { before != after || problem != .none }
}

extension ServerStatus.Update.Result.Problem {
    fileprivate var words: LocalizedStringKey? {
        switch self {
        case .none: nil
        case .outdated: "Trop ancien pour se mettre à jour seul"
        case .failed: "La mise à jour a échoué"
        case .silent: "Ne répond plus depuis la mise à jour"
        case .broken: "Répond mal depuis la mise à jour"
        case .unknown: "Un problème"
        }
    }
}
