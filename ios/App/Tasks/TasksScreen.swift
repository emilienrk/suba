import SubaCore
import SubaUI
import SwiftUI

/// The scheduled tasks. They are made in a conversation, and changed here.
struct TasksScreen: View {
    @Environment(Client.self) private var client

    var body: some View {
        NavigationStack {
            Group {
                if client.tasks.isEmpty {
                    ContentUnavailableView("Aucune tâche", systemImage: "clock", description: Text(Self.advice))
                        .foregroundStyle(Palette.text, Palette.muted).frame(maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            // Those of the server come last.
                            ForEach(client.tasks.filter { !$0.builtin } + client.tasks.filter(\.builtin)) { TaskCard(task: $0) }
                            Text(Self.advice).font(.subheadline).foregroundStyle(Palette.muted).padding(.horizontal, 4).padding(.top, 8)
                        }
                        .padding(16)
                    }
                }
            }
            .background { Palette.background.ignoresSafeArea() }
            .switches()
            .offlineBanner(client)
            .navigationTitle("Tâches")
            .toolbarTitleDisplayMode(.inlineLarge)
        }
    }

    private static let advice: LocalizedStringKey = "Pour en créer une, demande-la dans une discussion : « tous les lundis à 9 h, liste mes rendez-vous »."
}

private struct TaskCard: View {
    let task: ScheduledTask
    @Environment(Client.self) private var client
    @Environment(Router.self) private var router
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var errand = Errand()
    @State private var isScheduling = false
    @State private var isDeleting = false
    @State private var isNew = false

    private var agent: Agent? { task.agent.flatMap(client.agent) ?? client.agents.first }
    private var isRunning: Bool { task.last.result == .running && !client.isOffline }

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            Button(action: open) { words.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect) }
                .buttonStyle(.plain)
                .accessibilityHint("Ouvre sa discussion")
                .accessibilityIdentifier("task")
            ServerToggle(isOn: task.nextRun != nil) { isOn in
                var changes = TaskChanges()
                changes.paused = !isOn
                try await client.api.changeTask(task.id, changes)
            } label: { Text(task.title) }
            .labelsHidden()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Palette.card, in: .rect(cornerRadius: 20))
        .contentShape(.contextMenuPreview, .rect(cornerRadius: 20))
        .contextMenu { menu }
        .sheet(isPresented: $isScheduling) { ScheduleSheet(task: task) }
        .confirmationDialog("Supprimer « \(task.title) » ?", isPresented: $isDeleting, titleVisibility: .visible) {
            Button("Supprimer", role: .destructive) { errand.run { try await client.api.deleteTask(task.id) } }
        } message: {
            Text("Sa discussion reste.")
        }
        .confirmationDialog("Pas encore de discussion", isPresented: $isNew, titleVisibility: .visible) {
            Button("Lancer maintenant", action: run)
        } message: {
            Text("« \(task.title) » en aura une dès qu’elle aura quelque chose à dire.")
        }
        .alert(errand)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(task.title).font(.headline)
            Text("\(task.schedule(for: .now)) · \(who)").font(.subheadline).foregroundStyle(Palette.muted)
            if let last { Text(last).font(.footnote).foregroundStyle(isRunning ? Palette.live : task.last.result.isBad ? Palette.danger : Palette.muted) }
            Text(next).font(.footnote).foregroundStyle(Palette.muted)
        }
        .foregroundStyle(Palette.text)
        .multilineTextAlignment(.leading)
    }

    private var who: String {
        if task.builtin { return "Suba" }
        return task.command.isEmpty ? agent?.name ?? "" : String(localized: "script")
    }

    /// Null before the first run.
    private var last: String? {
        guard let result = task.last.result, let date = task.last.startedAt else { return nil }
        let when = date.moment()
        switch result {
        case .running: return isRunning ? String(localized: "Travaille en ce moment") : String(localized: "Lancée \(when)")
        case .succeeded where task.last.message == nil: return String(localized: "Terminée \(when), rien à dire")
        case .succeeded: return task.rings ? String(localized: "Envoyée \(when)") : String(localized: "Envoyée \(when), sans sonner")
        case .failed: return String(localized: "A échoué \(when)")
        case .stopped: return String(localized: "Arrêtée \(when)")
        case .interrupted: return String(localized: "Coupée \(when) par un redémarrage du serveur")
        case .unknown: return String(localized: "Lancée \(when)")
        }
    }

    private var next: String {
        guard let date = task.nextRun else { return String(localized: "En pause") }
        return date <= .now ? String(localized: "Sur le point de partir") : String(localized: "Prochaine fois \(date.moment())")
    }

    @ViewBuilder private var menu: some View {
        Button("Lancer maintenant", systemImage: "play", action: run).disabled(isRunning || client.isOffline)
        if !task.builtin {
            Button("Changer l’horaire", systemImage: "clock") { isScheduling = true }.disabled(client.isOffline)
            Button(task.rings ? "Ne plus sonner" : "Sonner", systemImage: task.rings ? "bell.slash" : "bell") { change { $0.ring = !task.rings } }
                .disabled(client.isOffline)
            Menu("Changer d’agent", systemImage: "person.crop.circle") {
                choice(nil, String(localized: "Par défaut"))
                ForEach(client.agents) { choice($0.id, $0.name) }
            }
            Divider()
            Button("Supprimer", systemImage: "trash", role: .destructive) { isDeleting = true }.disabled(client.isOffline)
        }
    }

    private func choice(_ agent: String?, _ name: String) -> some View {
        // Not a `Picker` nor a `Toggle`: iOS 27.3 disables them in the submenu of a long press.
        Button { change { $0.agent = .some(agent) } } label: {
            if task.agent == agent { Label(name, systemImage: "checkmark") } else { Text(name) }
        }
    }

    private func open() {
        if let conversation = task.conversation { router.open(conversation: conversation) } else { isNew = true }
    }

    private func run() {
        errand.run([.conflict: String(localized: "Elle travaille déjà.")]) { try await client.api.runTask(task.id) }
    }

    private func change(_ edit: (inout TaskChanges) -> Void) {
        var changes = TaskChanges()
        edit(&changes)
        errand.run { [changes] in try await client.api.changeTask(task.id, changes) }
    }
}

extension ScheduledTask {
    /// The server's own have an English name.
    fileprivate var title: String { builtin && id == "updates" ? String(localized: "Mises à jour des moteurs") : name }

    /// A date without a time zone is the server's: `nextRun` is the exact moment.
    fileprivate func schedule(for now: Date) -> String {
        if once, let nextRun { return Schedule.once(nextRun).words() }
        return Schedule(schedule).words()
    }
}

extension ScheduledTask.Run.Result? {
    fileprivate var isBad: Bool { self == .failed || self == .interrupted }
}
